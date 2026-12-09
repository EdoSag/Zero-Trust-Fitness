/// What standard Bluetooth bike and run sensors send, turned into numbers.
///
/// Pure Dart, tested with plain byte lists. The layouts are the ones in
/// the Bluetooth SIG profiles: Cycling Speed and Cadence, Cycling Power,
/// Running Speed and Cadence.
library;

import 'package:zerotrust_fitness/features/devices/ble_parsers.dart';

abstract final class MotionUuids {
  static final cyclingSpeedCadenceService = sigUuid(0x1816);
  static final cscMeasurement = sigUuid(0x2A5B);
  static final cyclingPowerService = sigUuid(0x1818);
  static final cyclingPowerMeasurement = sigUuid(0x2A63);
  static final runningSpeedCadenceService = sigUuid(0x1814);
  static final rscMeasurement = sigUuid(0x2A53);
}

/// A running count of turns and the sensor's clock at the last turn.
class RevolutionCount {
  const RevolutionCount({
    required this.revolutions,
    required this.eventTicks,
    required this.ticksPerSecond,
    required this.revolutionBits,
  });

  final int revolutions;

  /// The sensor's 16-bit clock when the last turn finished.
  final int eventTicks;
  final int ticksPerSecond;

  /// How wide the counter is (it wraps around): 32 for wheels, 16 for
  /// cranks.
  final int revolutionBits;
}

/// One CSC Measurement (0x2A5B) notification.
class CscReading {
  const CscReading({this.wheel, this.crank});

  final RevolutionCount? wheel;
  final RevolutionCount? crank;
}

int _u16(List<int> v, int i) => v[i] | (v[i + 1] << 8);
int _u32(List<int> v, int i) =>
    v[i] | (v[i + 1] << 8) | (v[i + 2] << 16) | (v[i + 3] << 24);

CscReading? parseCscMeasurement(List<int> v) {
  if (v.isEmpty) return null;
  final flags = v[0];
  var i = 1;
  RevolutionCount? wheel, crank;
  if (flags & 0x01 != 0) {
    if (v.length < i + 6) return null;
    wheel = RevolutionCount(
      revolutions: _u32(v, i),
      eventTicks: _u16(v, i + 4),
      ticksPerSecond: 1024,
      revolutionBits: 32,
    );
    i += 6;
  }
  if (flags & 0x02 != 0) {
    if (v.length < i + 4) return null;
    crank = RevolutionCount(
      revolutions: _u16(v, i),
      eventTicks: _u16(v, i + 2),
      ticksPerSecond: 1024,
      revolutionBits: 16,
    );
  }
  if (wheel == null && crank == null) return null;
  return CscReading(wheel: wheel, crank: crank);
}

/// One Cycling Power Measurement (0x2A63) notification.
class CyclingPowerReading {
  const CyclingPowerReading({required this.watts, this.wheel, this.crank});

  final int watts;
  final RevolutionCount? wheel;
  final RevolutionCount? crank;
}

CyclingPowerReading? parseCyclingPowerMeasurement(List<int> v) {
  if (v.length < 4) return null;
  final flags = _u16(v, 0);
  var watts = _u16(v, 2);
  if (watts >= 0x8000) watts -= 0x10000;
  if (watts < 0 || watts > 3000) return null;
  var i = 4;
  if (flags & 0x01 != 0) i += 1; // Pedal power balance.
  if (flags & 0x04 != 0) i += 2; // Accumulated torque.
  RevolutionCount? wheel, crank;
  if (flags & 0x10 != 0 && v.length >= i + 6) {
    wheel = RevolutionCount(
      revolutions: _u32(v, i),
      eventTicks: _u16(v, i + 4),
      ticksPerSecond: 2048, // Power meters tick twice as fast.
      revolutionBits: 32,
    );
    i += 6;
  } else if (flags & 0x10 != 0) {
    return CyclingPowerReading(watts: watts);
  }
  if (flags & 0x20 != 0 && v.length >= i + 4) {
    crank = RevolutionCount(
      revolutions: _u16(v, i),
      eventTicks: _u16(v, i + 2),
      ticksPerSecond: 1024,
      revolutionBits: 16,
    );
  }
  return CyclingPowerReading(watts: watts, wheel: wheel, crank: crank);
}

/// One RSC Measurement (0x2A53) notification, from a foot pod.
class RunningReading {
  const RunningReading({
    required this.speedMps,
    required this.stepsPerMinute,
    this.strideMeters,
    this.totalMeters,
    required this.running,
  });

  final double speedMps;

  /// Both feet. Foot pods count one foot (strides); this is twice that,
  /// the number running watches show.
  final int stepsPerMinute;
  final double? strideMeters;
  final double? totalMeters;

  /// False when the pod says the person is walking.
  final bool running;
}

RunningReading? parseRscMeasurement(List<int> v) {
  if (v.length < 4) return null;
  final flags = v[0];
  var i = 4;
  double? stride, total;
  if (flags & 0x01 != 0) {
    if (v.length < i + 2) return null;
    stride = _u16(v, i) / 100;
    i += 2;
  }
  if (flags & 0x02 != 0) {
    if (v.length < i + 4) return null;
    total = _u32(v, i) / 10;
  }
  return RunningReading(
    speedMps: _u16(v, 1) / 256,
    stepsPerMinute: v[3] * 2,
    strideMeters: stride,
    totalMeters: total,
    running: flags & 0x04 != 0,
  );
}

/// Turns the running counts of a wheel or a crank into turns per minute.
///
/// Sensors send the same count again while nothing turns, so a rate is
/// only known between two notifications with a new turn. After [stillAfter]
/// without one, the rate is 0 (coasting or stopped).
class RevolutionRate {
  RevolutionRate({this.stillAfter = const Duration(seconds: 3)});

  final Duration stillAfter;

  RevolutionCount? _last;
  DateTime? _lastTurnAt;
  double? _rpm;

  /// Turns since the first notification (for distance from a wheel).
  int total = 0;

  /// Turns per minute now, or null before the first two notifications.
  double? get rpm => _rpm;

  void add(RevolutionCount c, DateTime now) {
    final last = _last;
    _last = c;
    if (last == null) {
      _lastTurnAt = now;
      return;
    }
    final revMask = c.revolutionBits >= 32 ? 0xFFFFFFFF : 0xFFFF;
    final turns = (c.revolutions - last.revolutions) & revMask;
    final ticks = (c.eventTicks - last.eventTicks) & 0xFFFF;
    // A sensor that was reset counts from 0 again: not a billion turns.
    if (turns == 0 || ticks == 0 || turns > 1000) {
      final since = _lastTurnAt;
      if (since == null || now.difference(since) >= stillAfter) _rpm = 0;
      return;
    }
    final rpm = turns * 60 * c.ticksPerSecond / ticks;
    // Above anything a leg or a wheel does: a glitch.
    if (rpm > 4000) return;
    total += turns;
    _rpm = rpm;
    _lastTurnAt = now;
  }

  /// Call on a timer too: a sensor that goes quiet has stopped turning.
  void tick(DateTime now) {
    final since = _lastTurnAt;
    if (_rpm != null && since != null && now.difference(since) >= stillAfter) {
      _rpm = 0;
    }
  }
}

/// A workout's bike or run sensor numbers, as saved with the workout.
class MotionSummary {
  const MotionSummary({
    this.avgCadence,
    this.maxCadence,
    this.cadenceUnit,
    this.avgPower,
    this.maxPower,
    this.sensorDistanceM,
  });

  /// Averages are over the time the workout was moving and the sensor was
  /// turning (coasting doesn't pull the cadence down).
  final int? avgCadence;
  final int? maxCadence;

  /// `rpm` (pedal turns) or `spm` (steps).
  final String? cadenceUnit;

  /// Zero watts counts: coasting is part of a ride's average power.
  final int? avgPower;
  final int? maxPower;

  /// Distance from the wheel sensor or the foot pod.
  final double? sensorDistanceM;

  bool get isEmpty =>
      avgCadence == null && avgPower == null && sensorDistanceM == null;

  Map<String, Object> toWorkoutFields() => {
        if (avgCadence case final c?) 'avg_cadence': c,
        if (maxCadence case final c?) 'max_cadence': c,
        if (avgCadence != null && cadenceUnit != null)
          'cadence_unit': cadenceUnit!,
        if (avgPower case final p?) 'avg_power': p,
        if (maxPower case final p?) 'max_power': p,
        if (sensorDistanceM case final d?)
          'sensor_distance_m': double.parse(d.toStringAsFixed(1)),
      };
}

/// A time-weighted average and maximum.
class _Tally {
  double sum = 0, seconds = 0, max = 0;

  void add(double value, double dt) {
    sum += value * dt;
    seconds += dt;
    if (value > max) max = value;
  }

  bool get any => seconds > 0;
  int get average => (sum / seconds).round();
}

/// Adds up sensor readings during a workout. Each value is weighted by
/// the time until the next one, so a sensor that sends four times a second
/// doesn't outweigh one that sends once.
///
/// Pedal turns and steps are kept apart (a bike sensor and a foot pod can
/// both be connected): the workout gets the ones that fit its activity.
class MotionRecorder {
  final _pedal = _Tally(), _steps = _Tally(), _power = _Tally();
  double _wheelDistance = 0, _runDistance = 0;
  DateTime? _last;

  /// Takes the readings that held since the last call. [active] is false
  /// while the workout is paused.
  void sample(
    DateTime now, {
    required bool active,
    double? cadenceRpm,
    double? stepsPerMinute,
    int? watts,
    double? wheelSpeedMps,
    double? runSpeedMps,
  }) {
    final last = _last;
    _last = now;
    if (last == null || !active) return;
    final dt = now.difference(last).inMilliseconds / 1000;
    if (dt <= 0 || dt > 10) return; // A gap: the sensor was away.
    if (cadenceRpm != null && cadenceRpm > 0) _pedal.add(cadenceRpm, dt);
    if (stepsPerMinute != null && stepsPerMinute > 0) {
      _steps.add(stepsPerMinute, dt);
    }
    if (watts != null) _power.add(watts.toDouble(), dt);
    if (wheelSpeedMps != null && wheelSpeedMps > 0) {
      _wheelDistance += wheelSpeedMps * dt;
    }
    if (runSpeedMps != null && runSpeedMps > 0) {
      _runDistance += runSpeedMps * dt;
    }
  }

  /// The summary for a workout on foot ([onFoot]: steps and the foot
  /// pod's distance) or on wheels (pedal turns, power, the wheel's
  /// distance). A sensor of the other kind that happened to be connected
  /// is left out.
  MotionSummary finish({bool onFoot = false}) {
    final cadence = onFoot ? _steps : _pedal;
    final distance = onFoot ? _runDistance : _wheelDistance;
    return MotionSummary(
      avgCadence: cadence.any ? cadence.average : null,
      maxCadence: cadence.any ? cadence.max.round() : null,
      cadenceUnit: onFoot ? 'spm' : 'rpm',
      avgPower: !onFoot && _power.any ? _power.average : null,
      maxPower: !onFoot && _power.any ? _power.max.round() : null,
      sensorDistanceM: distance > 0 ? distance : null,
    );
  }
}
