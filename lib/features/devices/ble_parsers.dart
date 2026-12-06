/// What standard Bluetooth sensors send, turned into numbers.
///
/// Pure Dart (no Flutter or plugin imports), so it is tested with plain
/// byte lists. The layouts are the ones in the Bluetooth SIG profiles.
library;

import 'package:zerotrust_fitness/features/health/domain/heart_points_engine.dart';

/// The full form of a 16-bit Bluetooth SIG UUID, lower case.
String sigUuid(int short) =>
    '0000${short.toRadixString(16).padLeft(4, '0')}-0000-1000-8000-00805f9b34fb';

/// Standard services and characteristics the app reads.
abstract final class BleUuids {
  static final heartRateService = sigUuid(0x180D);
  static final heartRateMeasurement = sigUuid(0x2A37);
  static final batteryService = sigUuid(0x180F);
  static final batteryLevel = sigUuid(0x2A19);
}

/// One Heart Rate Measurement (0x2A37) notification.
class HeartRateReading {
  const HeartRateReading({
    required this.bpm,
    this.contact,
    this.rrMs = const [],
  });

  final int bpm;

  /// Whether the sensor touches the skin; null when it doesn't report that.
  final bool? contact;

  /// Time between beats, in milliseconds (sensors that send it).
  final List<int> rrMs;
}

/// Reads a Heart Rate Measurement value, or null when it is cut short or
/// the sensor says it has no skin contact (the number is then noise).
HeartRateReading? parseHeartRateMeasurement(List<int> v) {
  if (v.length < 2) return null;
  final flags = v[0];
  final wide = flags & 0x01 != 0;
  final contactSupported = flags & 0x04 != 0;
  final contactDetected = flags & 0x02 != 0;
  var i = 1;
  final int bpm;
  if (wide) {
    if (v.length < 3) return null;
    bpm = v[1] | (v[2] << 8);
    i = 3;
  } else {
    bpm = v[1];
    i = 2;
  }
  if (flags & 0x08 != 0) i += 2; // Energy expended: not used.
  final rr = <int>[];
  if (flags & 0x10 != 0) {
    while (i + 1 < v.length) {
      final raw = v[i] | (v[i + 1] << 8); // 1/1024 s
      rr.add((raw * 1000 / 1024).round());
      i += 2;
    }
  }
  if (contactSupported && !contactDetected) return null;
  if (bpm <= 0 || bpm > 250) return null;
  return HeartRateReading(
    bpm: bpm,
    contact: contactSupported ? contactDetected : null,
    rrMs: rr,
  );
}

/// Battery Level (0x2A19): one byte, 0-100.
int? parseBatteryLevel(List<int> v) {
  if (v.isEmpty) return null;
  final level = v[0];
  return level > 100 ? null : level;
}

/// A workout's heart rate, as it is saved with the workout.
class HeartRateSummary {
  const HeartRateSummary({
    required this.average,
    required this.max,
    required this.byMinute,
    required this.heartPoints,
  });

  final int average;
  final int max;

  /// Average beats per minute for each minute since the start; 0 where the
  /// sensor sent nothing.
  final List<int> byMinute;

  /// Heart Points for the workout from the measured heart rate.
  final int heartPoints;
}

/// Sums up the heart rate [samples] of a workout that ran from [start] to
/// [end]. Returns null when the sensor sent nothing in that time.
///
/// Each minute is scored on its average heart rate (one spike doesn't earn
/// a minute). [paused] are the readings taken while the workout was paused:
/// they count like any other reading. The moving minutes the sensor missed
/// ([activeMinutes] less the minutes with a reading taken while moving) are
/// scored at [fallback], the level the app would have guessed for the
/// activity.
HeartRateSummary? summarizeHeartRate(
  Iterable<HeartRateSample> samples, {
  Iterable<HeartRateSample> paused = const [],
  required DateTime start,
  required DateTime end,
  required int activeMinutes,
  IntensityLevel fallback = IntensityLevel.none,
  int age = HeartPointsEngine.defaultAge,
  double? restingBpm,
}) {
  if (!end.isAfter(start)) return null;
  final minutes = ((end.difference(start).inSeconds + 59) ~/ 60).clamp(1, 24 * 60);
  final sums = List<double>.filled(minutes, 0);
  final counts = List<int>.filled(minutes, 0);
  var total = 0.0;
  var count = 0;
  var max = 0.0;
  final moving = List<bool>.filled(minutes, false);
  void take(HeartRateSample s, {required bool active}) {
    if (s.time.isBefore(start) || s.time.isAfter(end)) return;
    final m = (s.time.difference(start).inSeconds ~/ 60).clamp(0, minutes - 1);
    sums[m] += s.bpm;
    counts[m]++;
    total += s.bpm;
    count++;
    if (s.bpm > max) max = s.bpm;
    if (active) moving[m] = true;
  }

  for (final s in samples) {
    take(s, active: true);
  }
  for (final s in paused) {
    take(s, active: false);
  }
  if (count == 0) return null;

  var points = 0;
  final byMinute = <int>[];
  for (var m = 0; m < minutes; m++) {
    if (counts[m] == 0) {
      byMinute.add(0);
      continue;
    }
    final avg = sums[m] / counts[m];
    byMinute.add(avg.round());
    points += HeartPointsEngine.heartRateIntensity(
      avg,
      age: age,
      restingBpm: restingBpm,
    ).points;
  }
  final measuredMoving = moving.where((m) => m).length;
  final missed = (activeMinutes - measuredMoving).clamp(0, minutes);
  points += missed * fallback.points;

  return HeartRateSummary(
    average: (total / count).round(),
    max: max.round(),
    byMinute: byMinute,
    heartPoints: points,
  );
}
