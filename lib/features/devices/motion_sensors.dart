import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:zerotrust_fitness/features/devices/ble_link.dart';
import 'package:zerotrust_fitness/features/devices/device_store.dart';
import 'package:zerotrust_fitness/features/devices/motion_parsers.dart';

/// What the bike and run sensors say right now.
@immutable
class MotionState {
  const MotionState({
    this.connected = const {},
    this.searching = const {},
    this.cadenceRpm,
    this.wheelSpeedMps,
    this.watts,
    this.stepsPerMinute,
    this.runSpeedMps,
  });

  /// Addresses of the sensors that are connected.
  final Set<String> connected;

  /// Addresses of the sensors being looked for.
  final Set<String> searching;

  /// Pedal turns per minute.
  final int? cadenceRpm;

  /// Speed from the wheel sensor.
  final double? wheelSpeedMps;
  final int? watts;

  /// Steps per minute from a foot pod.
  final int? stepsPerMinute;
  final double? runSpeedMps;

  bool get anyConnected => connected.isNotEmpty;
  bool get anyWanted => connected.isNotEmpty || searching.isNotEmpty;

  @override
  bool operator ==(Object other) =>
      other is MotionState &&
      setEquals(other.connected, connected) &&
      setEquals(other.searching, searching) &&
      other.cadenceRpm == cadenceRpm &&
      other.wheelSpeedMps == wheelSpeedMps &&
      other.watts == watts &&
      other.stepsPerMinute == stepsPerMinute &&
      other.runSpeedMps == runSpeedMps;

  @override
  int get hashCode => Object.hash(
        Object.hashAllUnordered(connected),
        Object.hashAllUnordered(searching),
        cadenceRpm,
        wheelSpeedMps,
        watts,
        stepsPerMinute,
        runSpeedMps,
      );
}

class _Live {
  _Live(this.device);

  SavedDevice device;
  final wheel = RevolutionRate();
  final crank = RevolutionRate();
  int? watts;
  DateTime? wattsAt;
  RunningReading? run;
  DateTime? runAt;
  bool connected = false;

  /// Connected and sending values.
  bool listening = false;
  final subs = <StreamSubscription<Object?>>[];
}

/// Keeps every remembered bike sensor and foot pod connected while a
/// screen needs them (a bike often has a separate speed and cadence
/// sensor, so several connect at once), and sums them up for a workout.
///
/// Standard profiles straight from the sensor: no vendor app, no cloud.
class MotionSensors {
  MotionSensors({
    BleLink link = const UniversalBleLink(),
    DeviceStore store = const DeviceStore(),
    DateTime Function() clock = DateTime.now,
    this.retryAfter = const Duration(seconds: 5),
    this.sampleEvery = const Duration(seconds: 1),
  })  : _link = link,
        _store = store,
        _clock = clock;

  static final MotionSensors instance = MotionSensors();

  /// A reading older than this is no longer shown.
  static const _stale = Duration(seconds: 5);

  final BleLink _link;
  final DeviceStore _store;
  final DateTime Function() _clock;
  final Duration retryAfter;
  final Duration sampleEvery;

  final ValueNotifier<MotionState> state = ValueNotifier(const MotionState());

  final Set<String> _holders = {};
  final Map<String, _Live> _live = {};
  int _generation = 0;
  Completer<void> _cancelled = Completer<void>();
  Timer? _timer;

  MotionRecorder? _recorder;
  bool Function()? _recordingActive;

  bool get isRecording => _recorder != null;

  void acquire(String holder) {
    final first = _holders.isEmpty;
    _holders.add(holder);
    if (first) _restart();
  }

  void release(String holder) {
    if (!_holders.remove(holder) || _holders.isNotEmpty) return;
    _stop();
  }

  /// Call after a sensor is added, changed or forgotten.
  void refresh() {
    if (_holders.isNotEmpty) _restart();
  }

  /// Starts adding up the readings for a workout; keeps a recording that
  /// is already running. [isActive] says whether the workout is moving.
  void beginRecording({bool Function()? isActive}) {
    _recordingActive = isActive ?? _recordingActive;
    _recorder ??= MotionRecorder();
  }

  /// Ends the recording; null when no sensor for this kind of workout
  /// sent anything. [onFoot]: a run, walk or hike (steps from the foot
  /// pod) rather than a ride (pedal turns, power, the wheel).
  MotionSummary? endRecording({bool onFoot = false}) {
    final recorder = _recorder;
    _recorder = null;
    _recordingActive = null;
    if (recorder == null) return null;
    final summary = recorder.finish(onFoot: onFoot);
    return summary.isEmpty ? null : summary;
  }

  void _restart() {
    final generation = ++_generation;
    _cancelled.complete();
    _cancelled = Completer<void>();
    _timer?.cancel();
    _timer = Timer.periodic(sampleEvery, (_) => _tick());
    unawaited(_teardown().then((_) => _start(generation)));
  }

  void _stop() {
    _generation++;
    _cancelled.complete();
    _cancelled = Completer<void>();
    _timer?.cancel();
    _timer = null;
    state.value = const MotionState();
    unawaited(_teardown());
  }

  Future<void> _teardown() async {
    final all = _live.values.toList();
    _live.clear();
    for (final l in all) {
      await _close(l);
    }
  }

  Future<void> _close(_Live l) async {
    for (final s in l.subs) {
      await s.cancel();
    }
    l.subs.clear();
    l.listening = false;
    if (l.connected) {
      l.connected = false;
      try {
        await _link.disconnect(l.device.id);
      } catch (_) {}
    }
  }

  bool _current(int generation) => generation == _generation;

  Future<void> _pause(int generation) async {
    if (!_current(generation)) return;
    final done = Completer<void>();
    void finish() {
      if (!done.isCompleted) done.complete();
    }

    final timer = Timer(retryAfter, finish);
    unawaited(_cancelled.future.then((_) => finish()));
    await done.future;
    timer.cancel();
  }

  Future<void> _start(int generation) async {
    final sensors = [
      for (final d in await _store.load())
        if (d.kind.isMotion) d,
    ];
    if (!_current(generation)) return;
    for (final s in sensors) {
      _live[s.id] = _Live(s);
      unawaited(_runDevice(_live[s.id]!, generation));
    }
    _publish();
  }

  Future<void> _runDevice(_Live l, int generation) async {
    while (_current(generation)) {
      if (await _link.readiness() == BleReadiness.ready) {
        if (!_current(generation)) return;
        await _session(l, generation);
        if (!_current(generation)) return;
        await _close(l);
        l.watts = null;
        l.run = null;
        _publish();
      }
      await _pause(generation);
    }
  }

  Future<void> _session(_Live l, int generation) async {
    final id = l.device.id;
    final gone = Completer<void>();
    void drop() {
      if (!gone.isCompleted) gone.complete();
    }

    try {
      l.subs.add(_link.connection(id).listen(
        (up) {
          if (!up) drop();
        },
        onError: (_) => drop(),
        onDone: drop,
      ));
      await _link.connect(id);
      if (!_current(generation)) {
        try {
          await _link.disconnect(id);
        } catch (_) {}
        return;
      }
      l.connected = true;
      final services = await _link.services(id);
      var any = false;
      Future<void> listen(
        String service,
        String characteristic,
        void Function(List<int>) onValue,
      ) async {
        if (!services.contains(service)) return;
        final values = await _link.subscribe(id, service, characteristic);
        l.subs.add(values.listen(
          (v) {
            if (!_current(generation)) return;
            onValue(v);
            _publish();
          },
          onError: (_) => drop(),
        ));
        any = true;
      }

      await listen(
        MotionUuids.cyclingSpeedCadenceService,
        MotionUuids.cscMeasurement,
        (v) {
          final r = parseCscMeasurement(v);
          if (r == null) return;
          final now = _clock();
          if (r.wheel case final w?) l.wheel.add(w, now);
          if (r.crank case final c?) l.crank.add(c, now);
        },
      );
      await listen(
        MotionUuids.cyclingPowerService,
        MotionUuids.cyclingPowerMeasurement,
        (v) {
          final r = parseCyclingPowerMeasurement(v);
          if (r == null) return;
          final now = _clock();
          l.watts = r.watts;
          l.wattsAt = now;
          // A sensor with both services sends its turns twice: take them
          // from the speed and cadence service only.
          if (!services.contains(MotionUuids.cyclingSpeedCadenceService)) {
            if (r.wheel case final w?) l.wheel.add(w, now);
            if (r.crank case final c?) l.crank.add(c, now);
          }
        },
      );
      await listen(
        MotionUuids.runningSpeedCadenceService,
        MotionUuids.rscMeasurement,
        (v) {
          final r = parseRscMeasurement(v);
          if (r == null) return;
          l.run = r;
          l.runAt = _clock();
        },
      );
      if (!any || !_current(generation)) return;
      l.listening = true;
      _publish();
    } catch (_) {
      return;
    }
    await Future.any([gone.future, _cancelled.future]);
  }

  void _tick() {
    final now = _clock();
    for (final l in _live.values) {
      l.wheel.tick(now);
      l.crank.tick(now);
      if (l.wattsAt case final at? when now.difference(at) > _stale) {
        l.watts = null;
      }
      if (l.runAt case final at? when now.difference(at) > _stale) {
        l.run = null;
      }
    }
    _publish();
    final s = state.value;
    _recorder?.sample(
      now,
      active: _recordingActive?.call() ?? true,
      cadenceRpm: s.cadenceRpm?.toDouble(),
      stepsPerMinute: s.stepsPerMinute?.toDouble(),
      watts: s.watts,
      wheelSpeedMps: s.wheelSpeedMps,
      runSpeedMps: s.runSpeedMps,
    );
  }

  void _publish() {
    int? cadence, watts, steps;
    double? wheelSpeed, runSpeed;
    final connected = <String>{};
    final searching = <String>{};
    for (final l in _live.values) {
      if (!l.listening) {
        searching.add(l.device.id);
        continue;
      }
      connected.add(l.device.id);
      if (l.crank.rpm case final rpm?) cadence ??= rpm.round();
      if (l.wheel.rpm case final rpm?) {
        final mm = l.device.wheelMm ?? SavedDevice.defaultWheelMm;
        wheelSpeed ??= rpm / 60 * mm / 1000;
      }
      watts ??= l.watts;
      if (l.run case final r?) {
        steps ??= r.stepsPerMinute;
        runSpeed ??= r.speedMps;
      }
    }
    state.value = MotionState(
      connected: connected,
      searching: searching,
      cadenceRpm: cadence,
      wheelSpeedMps: wheelSpeed,
      watts: watts,
      stepsPerMinute: steps,
      runSpeedMps: runSpeed,
    );
  }
}
