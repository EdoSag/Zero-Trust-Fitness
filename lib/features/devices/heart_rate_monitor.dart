import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:zerotrust_fitness/features/devices/ble_link.dart';
import 'package:zerotrust_fitness/features/devices/ble_parsers.dart';
import 'package:zerotrust_fitness/features/devices/device_store.dart';
import 'package:zerotrust_fitness/features/health/domain/heart_points_engine.dart';

enum HeartRateLinkStatus {
  /// Not looking: no sensor added, Bluetooth off or not allowed, or nothing
  /// on screen needs it.
  idle,

  /// Trying to reach a remembered sensor.
  searching,
  connected,
}

@immutable
class HeartRateState {
  const HeartRateState({
    this.status = HeartRateLinkStatus.idle,
    this.deviceId,
    this.deviceName,
    this.bpm,
    this.battery,
  });

  final HeartRateLinkStatus status;
  final String? deviceId;
  final String? deviceName;

  /// The latest reading; null until the sensor sends one (or while it has
  /// no skin contact).
  final int? bpm;

  /// Battery percent, when the sensor reports it.
  final int? battery;

  bool get connected => status == HeartRateLinkStatus.connected;

  @override
  bool operator ==(Object other) =>
      other is HeartRateState &&
      other.status == status &&
      other.deviceId == deviceId &&
      other.deviceName == deviceName &&
      other.bpm == bpm &&
      other.battery == battery;

  @override
  int get hashCode => Object.hash(status, deviceId, deviceName, bpm, battery);
}

/// Keeps a remembered heart rate sensor (chest strap, arm band, a watch
/// broadcasting heart rate) connected while a screen needs it, and records
/// its readings during a workout.
///
/// It reads the standard Heart Rate profile straight from the sensor: no
/// vendor app, no cloud. Readings stay in memory until the workout is
/// saved into the encrypted vault.
class HeartRateMonitor {
  HeartRateMonitor({
    BleLink link = const UniversalBleLink(),
    DeviceStore store = const DeviceStore(),
    DateTime Function() clock = DateTime.now,
    this.retryAfter = const Duration(seconds: 5),
  })  : _link = link,
        _store = store,
        _clock = clock;

  static final HeartRateMonitor instance = HeartRateMonitor();

  final BleLink _link;
  final DeviceStore _store;
  final DateTime Function() _clock;

  /// How long to wait before trying a dropped or unreachable sensor again.
  final Duration retryAfter;

  final ValueNotifier<HeartRateState> state =
      ValueNotifier(const HeartRateState());

  final Set<String> _holders = {};
  int _generation = 0;
  Completer<void> _cancelled = Completer<void>();
  String? _connectedId;
  StreamSubscription<List<int>>? _values;
  StreamSubscription<bool>? _connection;

  List<HeartRateSample>? _recording;
  List<HeartRateSample>? _recordingPaused;
  bool Function()? _recordingActive;
  DateTime? _recordingStart;

  bool get isRecording => _recording != null;

  /// Starts looking for the remembered sensor on behalf of [holder] (a
  /// screen). The sensor stays connected until every holder lets go.
  void acquire(String holder) {
    final first = _holders.isEmpty;
    _holders.add(holder);
    if (first) _restart();
  }

  void release(String holder) {
    if (!_holders.remove(holder) || _holders.isNotEmpty) return;
    _stop();
  }

  /// Call after a sensor is added or forgotten.
  void refresh() {
    if (_holders.isNotEmpty) _restart();
  }

  /// Starts keeping readings for a workout. Keeps an earlier recording
  /// that is still running. [isActive] says whether the workout is moving
  /// (not paused) right now.
  void beginRecording({bool Function()? isActive}) {
    _recordingActive = isActive ?? _recordingActive;
    if (_recording != null) return;
    _recording = [];
    _recordingPaused = [];
    _recordingStart = _clock();
  }

  /// Ends the recording and sums it up; null when nothing was recorded.
  /// See [summarizeHeartRate] for [activeMinutes] and [fallback].
  HeartRateSummary? endRecording({
    required int activeMinutes,
    IntensityLevel fallback = IntensityLevel.none,
  }) {
    final samples = _recording;
    final paused = _recordingPaused ?? const <HeartRateSample>[];
    final start = _recordingStart;
    _recording = null;
    _recordingPaused = null;
    _recordingActive = null;
    _recordingStart = null;
    if (samples == null || start == null) return null;
    return summarizeHeartRate(
      samples,
      paused: paused,
      start: start,
      end: _clock(),
      activeMinutes: activeMinutes,
      fallback: fallback,
    );
  }

  void _restart() {
    final generation = ++_generation;
    _cancelled.complete();
    _cancelled = Completer<void>();
    unawaited(_teardown().then((_) => _run(generation)));
  }

  void _stop() {
    _generation++;
    _cancelled.complete();
    _cancelled = Completer<void>();
    state.value = const HeartRateState();
    unawaited(_teardown());
  }

  Future<void> _teardown() async {
    await _values?.cancel();
    await _connection?.cancel();
    _values = null;
    _connection = null;
    final id = _connectedId;
    _connectedId = null;
    if (id != null) {
      try {
        await _link.disconnect(id);
      } catch (_) {}
    }
  }

  bool _current(int generation) => generation == _generation;

  /// Waits [retryAfter], or less when this run is replaced or stopped.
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

  Future<void> _run(int generation) async {
    while (_current(generation)) {
      final sensors = [
        for (final d in await _store.load())
          if (d.kind == DeviceKind.heartRate) d,
      ];
      if (!_current(generation)) return;
      if (sensors.isEmpty) {
        state.value = const HeartRateState();
        return; // refresh() starts again once one is added.
      }
      if (await _link.readiness() != BleReadiness.ready) {
        if (!_current(generation)) return;
        state.value = const HeartRateState();
        await _pause(generation);
        continue;
      }
      for (final sensor in sensors) {
        if (!_current(generation)) return;
        state.value = HeartRateState(
          status: HeartRateLinkStatus.searching,
          deviceId: sensor.id,
          deviceName: sensor.name,
        );
        final dropped = await _session(sensor, generation);
        if (!_current(generation)) return;
        await _teardown();
        if (dropped) break; // It was connected: try the same one first.
      }
      if (!_current(generation)) return;
      state.value = HeartRateState(
        status: HeartRateLinkStatus.searching,
        deviceId: state.value.deviceId,
        deviceName: state.value.deviceName,
      );
      await _pause(generation);
    }
  }

  /// Connects to [sensor] and listens until it drops. Returns whether it
  /// got as far as connected.
  Future<bool> _session(SavedDevice sensor, int generation) async {
    final gone = Completer<void>();
    void drop() {
      if (!gone.isCompleted) gone.complete();
    }

    try {
      _connection = _link.connection(sensor.id).listen(
        (up) {
          if (!up) drop();
        },
        onError: (_) => drop(),
        onDone: drop,
      );
      await _link.connect(sensor.id);
      if (!_current(generation)) {
        // Let go or forgotten while it was still connecting: the teardown
        // ran before there was anything to disconnect.
        try {
          await _link.disconnect(sensor.id);
        } catch (_) {}
        return false;
      }
      _connectedId = sensor.id;
      final services = await _link.services(sensor.id);
      if (!services.contains(BleUuids.heartRateService)) return false;
      final values = await _link.subscribe(
        sensor.id,
        BleUuids.heartRateService,
        BleUuids.heartRateMeasurement,
      );
      if (!_current(generation)) return false;
      state.value = HeartRateState(
        status: HeartRateLinkStatus.connected,
        deviceId: sensor.id,
        deviceName: sensor.name,
      );
      _values = values.listen(
        (v) => _onMeasurement(v, generation),
        onError: (_) => drop(),
      );
      if (services.contains(BleUuids.batteryService)) {
        unawaited(_readBattery(sensor.id, generation));
      }
    } catch (_) {
      return false;
    }
    await Future.any([gone.future, _cancelled.future]);
    return true;
  }

  void _onMeasurement(List<int> value, int generation) {
    if (!_current(generation)) return;
    final reading = parseHeartRateMeasurement(value);
    final now = state.value;
    state.value = HeartRateState(
      status: now.status,
      deviceId: now.deviceId,
      deviceName: now.deviceName,
      bpm: reading?.bpm,
      battery: now.battery,
    );
    if (reading != null && _recording != null) {
      final sample = HeartRateSample(_clock(), reading.bpm.toDouble());
      (_recordingActive?.call() ?? true ? _recording : _recordingPaused)!
          .add(sample);
    }
  }

  Future<void> _readBattery(String id, int generation) async {
    try {
      final level = parseBatteryLevel(
        await _link.read(id, BleUuids.batteryService, BleUuids.batteryLevel),
      );
      if (!_current(generation) || level == null) return;
      final now = state.value;
      if (!now.connected) return;
      state.value = HeartRateState(
        status: now.status,
        deviceId: now.deviceId,
        deviceName: now.deviceName,
        bpm: now.bpm,
        battery: level,
      );
    } catch (_) {}
  }
}
