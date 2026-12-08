import 'package:flutter/foundation.dart';
import 'package:health/health.dart';
class HealthService {
  HealthService._();

  factory HealthService() => _instance;

  static final HealthService _instance = HealthService._();
  final Health _health = Health();

  /// Days before today included by [fetchLatestData].
  static const int defaultLookbackDays = 2;

  final List<HealthDataType> types = [
    HealthDataType.STEPS,
    HealthDataType.HEART_RATE,
    HealthDataType.EXERCISE_TIME,
    HealthDataType.WORKOUT,
    HealthDataType.SLEEP_ASLEEP,
    HealthDataType.SLEEP_LIGHT,
    HealthDataType.SLEEP_DEEP,
    HealthDataType.SLEEP_REM,
    // Same Health Connect permission as the stages above (Sleep): awake
    // time, and whole sessions from trackers that record no stages.
    HealthDataType.SLEEP_AWAKE,
    if (defaultTargetPlatform == TargetPlatform.android)
      HealthDataType.SLEEP_SESSION,
    HealthDataType.RESTING_HEART_RATE,
    HealthDataType.RESPIRATORY_RATE,
    HealthDataType.BLOOD_OXYGEN,
    HealthDataType.WEIGHT,
    HealthDataType.BODY_MASS_INDEX,
    HealthDataType.BODY_FAT_PERCENTAGE,
    HealthDataType.WATER,
    HealthDataType.NUTRITION,
    HealthDataType.BLOOD_PRESSURE_SYSTOLIC,
    HealthDataType.BLOOD_PRESSURE_DIASTOLIC,
    HealthDataType.BLOOD_GLUCOSE,
  ];

  Future<bool> requestPermissions() async {
    // In 13.x, types and permissions must match in length if permissions are provided
    final permissions = types.map((_) => HealthDataAccess.READ).toList();
    return await _health.requestAuthorization(types, permissions: permissions);
  }

  Future<List<HealthDataPoint>> fetchLatestData({
    List<HealthDataType>? requestedTypes,
    int lookbackDays = defaultLookbackDays,
  }) async {
    final now = DateTime.now();
    final startTime = DateTime(
      now.year,
      now.month,
      now.day,
    ).subtract(Duration(days: lookbackDays < 1 ? 1 : lookbackDays));
    final dataTypes = requestedTypes ?? types;
    if (dataTypes.isEmpty) {
      return const <HealthDataPoint>[];
    }

    final points = await _health.getHealthDataFromTypes(
      types: dataTypes,
      startTime: startTime,
      endTime: now,
    );
    return withoutOwnRecords(points);
  }

  /// Sleep for the sleep page: [days] back from today, of the sleep types
  /// in [readable] (those Health Connect lets this app read).
  Future<List<HealthDataPoint>> fetchSleep({
    required List<HealthDataType> readable,
    int days = 30,
  }) async {
    final sleepTypes = [
      for (final t in readable)
        if (sleepTypeSet.contains(t)) t,
    ];
    if (sleepTypes.isEmpty) return const [];
    final now = DateTime.now();
    final points = await _health.getHealthDataFromTypes(
      types: sleepTypes,
      // From the evening before the first day.
      startTime: DateTime(now.year, now.month, now.day - days, 12),
      endTime: now,
    );
    return withoutOwnRecords(points);
  }

  static const sleepTypeSet = {
    HealthDataType.SLEEP_ASLEEP,
    HealthDataType.SLEEP_LIGHT,
    HealthDataType.SLEEP_DEEP,
    HealthDataType.SLEEP_REM,
    HealthDataType.SLEEP_AWAKE,
    HealthDataType.SLEEP_SESSION,
  };

  /// Water records of the last [days] days, this app's own included, for
  /// [waterByDay].
  Future<List<HealthDataPoint>> fetchWaterHistory({int days = 30}) async {
    final now = DateTime.now();
    return _health.getHealthDataFromTypes(
      types: const [HealthDataType.WATER],
      startTime: DateTime(now.year, now.month, now.day - days),
      endTime: now,
    );
  }

  /// This app's package / bundle id, as Health Connect and HealthKit report
  /// the source of records it wrote.
  static const ownSourceId = 'dev.sagron.zerotrustfitness';

  /// Whether this app wrote [p]. Health Connect names the writing app in
  /// the source id for workouts only; for every other record (water) the
  /// id is empty and the package is in the source name.
  static bool isOwnRecord(HealthDataPoint p) =>
      p.sourceId == ownSourceId || p.sourceName == ownSourceId;

  /// Drops records this app wrote (workouts and water copied by Health
  /// write-back): the vault already has them, so reading them back would
  /// count them twice.
  static List<HealthDataPoint> withoutOwnRecords(
          List<HealthDataPoint> points) =>
      [
        for (final p in points)
          if (!isOwnRecord(p)) p,
      ];

  /// Litres of water per local day (`yyyy-MM-dd`) among [points], split
  /// into what this app wrote and what other apps wrote.
  static Map<String, ({double own, double other})> waterByDay(
      Iterable<HealthDataPoint> points) {
    final days = <String, ({double own, double other})>{};
    for (final p in points) {
      if (p.type != HealthDataType.WATER) continue;
      final value = p.value;
      if (value is! NumericHealthValue) continue;
      final liters = value.numericValue.toDouble();
      final d = p.dateFrom.toLocal();
      final key = '${d.year.toString().padLeft(4, '0')}-'
          '${d.month.toString().padLeft(2, '0')}-'
          '${d.day.toString().padLeft(2, '0')}';
      final have = days[key] ?? (own: 0.0, other: 0.0);
      days[key] = isOwnRecord(p)
          ? (own: have.own + liters, other: have.other)
          : (own: have.own, other: have.other + liters);
    }
    return days;
  }

  /// When the latest water among [points] was drunk; null when they hold
  /// none.
  static DateTime? lastWaterAt(Iterable<HealthDataPoint> points) {
    DateTime? last;
    for (final p in points) {
      if (p.type != HealthDataType.WATER) continue;
      final value = p.value;
      if (value is NumericHealthValue && value.numericValue <= 0) continue;
      if (last == null || p.dateTo.isAfter(last)) last = p.dateTo;
    }
    return last;
  }

  /// This checks if Health Connect is installed/available on Android.
  /// On iOS, it will generally return true as HealthKit is a system service.
  Future<bool> isHealthConnectAvailable() async {
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      return true;
    }
    if (defaultTargetPlatform != TargetPlatform.android) {
      return true;
    }

    try {
      final status = await _health.getHealthConnectSdkStatus();
      return status == HealthConnectSdkStatus.sdkAvailable;
    } catch (_) {
      // On Android, failure here should be treated as unavailable.
      return false;
    }
  }
}
