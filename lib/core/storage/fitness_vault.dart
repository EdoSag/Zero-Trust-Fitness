import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:zero_trust_core/zero_trust_core.dart';
import 'package:zerotrust_fitness/features/devices/body_composition.dart';
import 'package:zerotrust_fitness/heart_point_calculator.dart';

/// Writes an item so it is synced to the account's other devices. In the app
/// this is the core's [SyncController]; tests write straight to a store.
abstract interface class FitnessItemWriter {
  Future<void> save(String itemId, Map<String, Object?> json);
  Future<void> delete(String itemId);
}

class SyncControllerWriter implements FitnessItemWriter {
  const SyncControllerWriter(this._sync);
  final SyncController _sync;

  @override
  Future<void> save(String itemId, Map<String, Object?> json) =>
      _sync.save(itemId, json);

  @override
  Future<void> delete(String itemId) => _sync.delete(itemId);
}

/// A logged workout: manual, GPS, or (from older versions) a Health Connect
/// record. [data] keeps the same fields earlier versions stored (`type`,
/// `duration`, `intensity`, `timestamp`, `distance_m`, `route`, ...).
class FitnessWorkout {
  const FitnessWorkout({required this.id, required this.data});
  final String id;
  final Map<String, dynamic> data;
}

class FitnessTemplate {
  const FitnessTemplate({
    required this.id,
    required this.name,
    required this.activityType,
    required this.data,
    required this.createdAt,
  });
  final String id;
  final String name;
  final String activityType;
  final Map<String, dynamic> data;
  final DateTime createdAt;
}

/// A metric the person entered by hand on one day, as the journal shows it.
class ManualEntry {
  const ManualEntry({
    required this.dateKey,
    required this.metricKey,
    required this.value,
    required this.updatedAt,
  });
  final String dateKey;
  final String metricKey;
  final num value;
  final DateTime updatedAt;
}

/// A meal or snack the person logged. [kcal] and the macros are optional:
/// many people only want to note what they ate.
class FitnessMeal {
  const FitnessMeal({
    required this.id,
    required this.name,
    required this.mealType,
    required this.at,
    this.kcal,
    this.proteinG,
    this.carbsG,
    this.fatG,
  });

  final String id;
  final String name;

  /// `breakfast`, `lunch`, `dinner` or `snack`.
  final String mealType;
  final DateTime at;
  final num? kcal;
  final num? proteinG;
  final num? carbsG;
  final num? fatG;

  String get dateKey => FitnessVault.dateKeyOf(at);

  Map<String, dynamic> toJson() => {
        'name': name,
        'meal': mealType,
        'at': at.toUtc().toIso8601String(),
        if (kcal != null) 'kcal': kcal,
        if (proteinG != null) 'protein_g': proteinG,
        if (carbsG != null) 'carbs_g': carbsG,
        if (fatG != null) 'fat_g': fatG,
      };

  static FitnessMeal fromJson(String id, Map<String, dynamic> json) =>
      FitnessMeal(
        id: id,
        name: json['name']?.toString() ?? '',
        mealType: json['meal']?.toString() ?? 'snack',
        at: DateTime.tryParse(json['at']?.toString() ?? '')?.toUtc() ??
            DateTime.utc(2000),
        kcal: json['kcal'] as num?,
        proteinG: json['protein_g'] as num?,
        carbsG: json['carbs_g'] as num?,
        fatG: json['fat_g'] as num?,
      );
}

class _Day {
  const _Day(this.dateKey, this.metrics, this.updatedAt);
  final String dateKey;
  final Map<String, num> metrics;
  final DateTime updatedAt;
}

class _Achievement {
  const _Achievement(this.achievementId, this.unlockedAt);
  final String achievementId;
  final DateTime unlockedAt;
}

class _Goal {
  const _Goal(this.metricKey, this.targetValue, this.period, this.updatedAt);
  final String metricKey;
  final num targetValue;
  final String period;
  final DateTime updatedAt;
}

/// Everything Fitness keeps, as items in the core's encrypted local store,
/// each synced on its own to the account's other devices (`vault_items`).
///
/// Item kinds: `workout`, `day` (one per calendar day: the metrics map with
/// its Health Connect / manual split), `achievement`, `goal`, `template`.
///
/// Item ids are visible to the server, so ids that would say something
/// (a date, a goal's metric, a medal) are an HMAC of that name under a key
/// derived from the app key: the same on every device of the account, and
/// meaningless to anyone else.
class FitnessVault {
  FitnessVault({
    required this.store,
    required FitnessItemWriter writer,
    required List<int> idKey,
  })  : _writer = writer,
        _idKey = SecretKey(List<int>.of(idKey));

  final LocalItemStore store;
  final FitnessItemWriter _writer;
  final SecretKey _idKey;

  static const String idKeyInfo = 'zt/fitness/item-id/v1';

  /// Heart Points the person typed in for a day, kept apart from the
  /// manual share (which also holds logged workouts' points), so rescoring
  /// workouts against Health Connect never drops them.
  static const String enteredHeartPointsKey = 'heart_points_entered';

  /// The typed-in Heart Points of a day's metrics (0 for days saved before
  /// they were tracked).
  static num enteredHeartPoints(Map<String, num> metrics) =>
      metrics[enteredHeartPointsKey] ?? 0;

  /// The id key for an unlocked vault's app key.
  static Future<Uint8List> deriveIdKey(List<int> appKey) =>
      Kdf.hkdf(appKey, idKeyInfo);

  /// Changes from this device or from sync, when the store reports them.
  Stream<Set<String>> get changes => switch (store) {
        final ZtLocalStore s => s.changes,
        _ => const Stream.empty(),
      };

  // Metrics that accumulate across sources (HC total + manual additions).
  static const _sumAdditiveKeys = <String>{
    'steps',
    'heart_points',
    'water_l',
    'nutrition_entries',
  };

  // Sleep metrics: per-night, so we take max(HC, manual) to avoid double-count.
  static const _sleepKeys = <String>{
    'sleep_asleep_min',
    'sleep_light_min',
    'sleep_deep_min',
    'sleep_rem_min',
  };

  // When the night began and ended, and time awake in it: Health Connect
  // only, stored as they are (no hand-entered share to keep apart).
  static const _sleepDetailKeys = <String>{
    'sleep_awake_min',
    'sleep_bed_at',
    'sleep_wake_at',
  };

  // ---------------------------------------------------------------------------
  // Collections
  // ---------------------------------------------------------------------------

  static final workouts = ZtCollection<FitnessWorkout>(
    kind: 'workout',
    fromJson: (id, json, _) => FitnessWorkout(
      id: id,
      data: {
        for (final e in json.entries)
          if (e.key != ZtCollection.kindKey && e.key != ZtCollection.versionKey)
            e.key: e.value,
      },
    ),
    toJson: (w) => {...w.data},
    idOf: (w) => w.id,
  );

  static final _days = ZtCollection<_Day>(
    kind: 'day',
    fromJson: (id, json, updatedAt) => _Day(
      json['date'] as String,
      parseMetrics(json['metrics']),
      updatedAt,
    ),
    toJson: (d) => {'date': d.dateKey, 'metrics': d.metrics},
    idOf: (d) => throw UnsupportedError('day ids are derived'),
  );

  static final _achievements = ZtCollection<_Achievement>(
    kind: 'achievement',
    fromJson: (id, json, _) => _Achievement(
      json['achievementId'] as String,
      DateTime.tryParse(json['unlockedAt'] as String? ?? '')?.toUtc() ??
          DateTime.utc(2000),
    ),
    toJson: (a) => {
      'achievementId': a.achievementId,
      'unlockedAt': a.unlockedAt.toUtc().toIso8601String(),
    },
    idOf: (a) => throw UnsupportedError('achievement ids are derived'),
  );

  static final _goals = ZtCollection<_Goal>(
    kind: 'goal',
    fromJson: (id, json, updatedAt) => _Goal(
      json['metricKey'] as String,
      (json['targetValue'] as num?) ?? 0,
      json['period'] as String? ?? 'daily',
      updatedAt,
    ),
    toJson: (g) => {
      'metricKey': g.metricKey,
      'targetValue': g.targetValue,
      'period': g.period,
    },
    idOf: (g) => throw UnsupportedError('goal ids are derived'),
  );

  static final templates = ZtCollection<FitnessTemplate>(
    kind: 'template',
    fromJson: (id, json, _) => FitnessTemplate(
      id: id,
      name: json['name'] as String? ?? '',
      activityType: json['activityType'] as String? ?? '',
      data: _asStringMap(json['data']),
      createdAt:
          DateTime.tryParse(json['createdAt'] as String? ?? '')?.toUtc() ??
              DateTime.utc(2000),
    ),
    toJson: (t) => {
      'name': t.name,
      'activityType': t.activityType,
      'data': t.data,
      'createdAt': t.createdAt.toUtc().toIso8601String(),
    },
    idOf: (t) => t.id,
  );

  static final _profile = ZtCollection<BodyProfile>(
    kind: 'profile',
    fromJson: (id, json, _) => BodyProfile.fromJson(json),
    toJson: (p) => p.toJson(),
    idOf: (p) => throw UnsupportedError('the profile id is derived'),
  );

  static final meals = ZtCollection<FitnessMeal>(
    kind: 'meal',
    fromJson: (id, json, _) =>
        FitnessMeal.fromJson(id, Map<String, dynamic>.from(json)),
    toJson: (m) => m.toJson(),
    idOf: (m) => m.id,
  );

  /// Saves [value] in [collection] under [id], keeping fields a newer app
  /// version added, and refusing to overwrite an item a newer version wrote.
  Future<void> _put<T>(ZtCollection<T> collection, String id, T value) async {
    final previous = (await store.get(id))?.json;
    final owned = previous != null && collection.owns(previous);
    if (owned) {
      final v = ZtCollection.versionOf(previous);
      if (v > collection.version) throw ItemFromNewerVersion(id, v);
    }
    await _writer.save(
        id, collection.encode(value, previous: owned ? previous : null));
  }

  // ---------------------------------------------------------------------------
  // Ids
  // ---------------------------------------------------------------------------

  /// The opaque item id for a [name] such as `day:2026-11-09`.
  Future<String> idFor(String name) => idWith(_idKey, name);

  /// The opaque item id for [name] under [idKey] (see [deriveIdKey]).
  static Future<String> idWith(SecretKey idKey, String name) async {
    final mac =
        await Hmac.sha256().calculateMac(utf8.encode(name), secretKey: idKey);
    return _hex(mac.bytes.sublist(0, 16));
  }

  /// The name the id of an item that is one per name (a day, a medal, a
  /// goal) is made from, read back from its [json]; null for other items.
  static String? idNameOf(Map<String, Object?> json) {
    String? field(String key) => switch (json[key]) {
          final String v when v.isNotEmpty => v,
          _ => null,
        };
    final name = switch (json[ZtCollection.kindKey]) {
      'day' => field('date'),
      'achievement' => field('achievementId'),
      'goal' => field('metricKey'),
      _ => null,
    };
    return name == null ? null : '${json[ZtCollection.kindKey]}:$name';
  }

  /// A fresh random id, for items with no natural name.
  static String newId() => _hex(Kdf.randomBytes(16));

  /// The id a workout imported from an earlier version gets: the same on
  /// every device for the same workout, so two devices importing it (or the
  /// cloud backup and the phone's own copy) don't make two.
  Future<String> legacyWorkoutId(Map<String, dynamic> data) {
    final type = data['type']?.toString() ?? '';
    final at = (data['timestamp'] ?? data['date'] ?? '').toString();
    // Old Health Connect records have no duration and can share a start
    // time, so their value is part of what makes them distinct.
    final value = data.containsKey('duration') ? '' : '${data['value']}';
    return idFor('workout:$type|$at|$value');
  }

  // ---------------------------------------------------------------------------
  // Workouts
  // ---------------------------------------------------------------------------

  /// Newest first.
  Future<List<FitnessWorkout>> fetchWorkouts() async {
    final list = await workouts.list(store);
    list.sort((a, b) => _workoutTime(b).compareTo(_workoutTime(a)));
    return list;
  }

  static DateTime _workoutTime(FitnessWorkout w) =>
      DateTime.tryParse((w.data['timestamp'] ?? w.data['date'] ?? '').toString())
          ?.toUtc() ??
      DateTime.utc(1970);

  Future<FitnessWorkout?> getWorkout(String id) => workouts.get(store, id);

  /// Saves a new workout, or replaces the one with [id].
  Future<String> saveWorkout(Map<String, dynamic> data, {String? id}) async {
    final itemId = id ?? newId();
    await _put(workouts, itemId, FitnessWorkout(id: itemId, data: data));
    return itemId;
  }

  Future<void> deleteWorkout(String id) => _writer.delete(id);

  /// The Heart Points a workout added to its day: what it recorded, or for
  /// workouts saved before that was recorded, what the app credited then
  /// (manual and GPS workouts were scored from duration and intensity;
  /// Health Connect and imported workouts added nothing).
  static int workoutHeartPoints(Map<String, dynamic> data) {
    final recorded = data['heart_points'];
    if (recorded is num) return recorded.toInt();
    if (data['source'] != null) return 0;
    final duration = data['duration'];
    if (duration is! num) return 0;
    return HeartPointCalculator.calculateFromManualWorkout(
      activityType: data['type']?.toString() ?? '',
      durationMinutes: duration.toInt(),
      intensity: (data['intensity'] as num?)?.toInt() ?? 5,
    );
  }

  /// The local calendar day (`yyyy-MM-dd`) a workout belongs to.
  static String? workoutDateKey(Map<String, dynamic> data) {
    final at = DateTime.tryParse(
        (data['timestamp'] ?? data['date'] ?? '').toString());
    return at == null ? null : dateKeyOf(at);
  }

  static String dateKeyOf(DateTime at) {
    final d = at.toLocal();
    return '${d.year.toString().padLeft(4, '0')}-'
        '${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
  }

  /// Saves a manual or GPS workout and keeps its day's Heart Points in step:
  /// a new workout adds its points, an edit moves them (new duration,
  /// intensity or day), so editing never counts a workout twice.
  ///
  /// When editing, fields the edit doesn't touch (a GPS route, splits, the
  /// source) are kept.
  Future<String> logWorkout(Map<String, dynamic> data, {String? id}) async {
    final previous = id == null ? null : await workouts.get(store, id);
    final merged = <String, dynamic>{...?previous?.data, ...data};
    merged.remove('heart_points');
    // `hr_points`: Heart Points measured by a heart rate sensor during the
    // workout. They win over the guess from duration and intensity.
    final measured = merged['hr_points'];
    final points = merged['source'] != null
        ? 0
        : measured is num
            ? measured.toInt()
            : HeartPointCalculator.calculateFromManualWorkout(
                activityType: merged['type']?.toString() ?? '',
                durationMinutes: (merged['duration'] as num?)?.toInt() ?? 0,
                intensity: (merged['intensity'] as num?)?.toInt() ?? 5,
              );
    merged['heart_points'] = points;
    final itemId = await saveWorkout(merged, id: id);

    if (previous != null) {
      final oldDay = workoutDateKey(previous.data);
      final oldPoints = workoutHeartPoints(previous.data);
      if (oldDay != null && oldPoints > 0) {
        await _adjustManual(oldDay, 'heart_points', -oldPoints);
      }
    }
    final day = workoutDateKey(merged);
    if (day != null && points > 0) {
      await _adjustManual(day, 'heart_points', points);
    }
    return itemId;
  }

  /// Deletes a workout and takes back the Heart Points it added to its day.
  Future<void> removeWorkout(String id) async {
    final existing = await workouts.get(store, id);
    await _writer.delete(id);
    if (existing == null) return;
    final day = workoutDateKey(existing.data);
    final points = workoutHeartPoints(existing.data);
    if (day != null && points > 0) {
      await _adjustManual(day, 'heart_points', -points);
    }
  }

  /// Adds [delta] to the manual share of a sum-additive metric, never going
  /// below zero.
  Future<void> _adjustManual(String dateKey, String key, num delta) async {
    final existing = await _metricsFor(dateKey);
    final manual = existing['${key}_manual'] ?? 0;
    final next = manual + delta;
    await setManualMetricValue(
        dateKey: dateKey, metricKey: key, value: next < 0 ? 0 : next);
  }

  // ---------------------------------------------------------------------------
  // Water and food
  // ---------------------------------------------------------------------------

  /// Adds [liters] of water to a day (negative takes some off, never below
  /// what Health Connect reported). Returns the day's new total.
  Future<num> addWater(String dateKey, num liters) async {
    await _adjustManual(dateKey, 'water_l', liters);
    return (await _metricsFor(dateKey))['water_l'] ?? 0;
  }

  /// The water a day holds: total, the part Health Connect reported and the
  /// part logged here.
  Future<({num total, num health, num logged})> waterFor(
      String dateKey) async {
    final m = await _metricsFor(dateKey);
    final logged = m['water_l_manual'] ?? 0;
    final total = m['water_l'] ?? 0;
    return (
      total: total,
      health: m['water_l_hc'] ?? (total - logged),
      logged: logged,
    );
  }

  /// Meals, newest first; only [dateKey]'s when given.
  Future<List<FitnessMeal>> fetchMeals({String? dateKey}) async {
    final list = await meals.list(store);
    final filtered = dateKey == null
        ? list
        : list.where((m) => m.dateKey == dateKey).toList();
    filtered.sort((a, b) => b.at.compareTo(a.at));
    return filtered;
  }

  /// Logs a new meal, or replaces the one with the same id, and keeps the
  /// day's food-entry count (what Today shows) in step.
  Future<String> logMeal(FitnessMeal meal) async {
    final previous = await meals.get(store, meal.id);
    await _put(meals, meal.id, meal);
    if (previous != null) {
      await _adjustManual(previous.dateKey, 'nutrition_entries', -1);
    }
    await _adjustManual(meal.dateKey, 'nutrition_entries', 1);
    return meal.id;
  }

  /// Saves a meal from a backup as it is; the backup's days already count it.
  Future<void> restoreMeal(FitnessMeal meal) => _put(meals, meal.id, meal);

  Future<void> removeMeal(String id) async {
    final existing = await meals.get(store, id);
    await _writer.delete(id);
    if (existing != null) {
      await _adjustManual(existing.dateKey, 'nutrition_entries', -1);
    }
  }

  /// The id a meal from a backup gets, so restoring twice adds it once.
  Future<String> mealIdFor(FitnessMeal meal) =>
      idFor('meal:${meal.at.toUtc().toIso8601String()}|${meal.name}');

  // ---------------------------------------------------------------------------
  // Journal
  // ---------------------------------------------------------------------------

  /// Metrics the person typed in, one entry per day and metric (several
  /// entries of an additive metric on one day are kept as their sum).
  ///
  /// Heart Points that only come from logged workouts are left out: they
  /// belong to those workouts, and editing the workout moves them.
  Future<List<ManualEntry>> fetchManualEntries() async {
    final workoutPoints = <String, int>{};
    for (final w in await workouts.list(store)) {
      final day = workoutDateKey(w.data);
      if (day == null) continue;
      workoutPoints[day] =
          (workoutPoints[day] ?? 0) + workoutHeartPoints(w.data);
    }
    final entries = <ManualEntry>[];
    for (final d in await _days.list(store)) {
      for (final e in d.metrics.entries) {
        if (!e.key.endsWith('_manual')) continue;
        final key = e.key.substring(0, e.key.length - '_manual'.length);
        var value = e.value;
        if (key == 'heart_points') {
          // Days saved by this version say what was typed in; older days
          // only have the total, so the workouts' share is taken off it.
          value = d.metrics[enteredHeartPointsKey] ??
              value - (workoutPoints[d.dateKey] ?? 0);
        }
        if (value <= 0) continue;
        entries.add(ManualEntry(
          dateKey: d.dateKey,
          metricKey: key,
          value: value,
          updatedAt: d.updatedAt,
        ));
      }
    }
    entries.sort((a, b) {
      final byDay = b.dateKey.compareTo(a.dateKey);
      return byDay != 0 ? byDay : a.metricKey.compareTo(b.metricKey);
    });
    return entries;
  }

  /// Changes a manual entry to [value]; Health Connect's share stays.
  Future<void> editManualEntry(ManualEntry entry, num value) async {
    var stored = value;
    if (entry.metricKey == 'heart_points') {
      // Keep the share that belongs to the day's workouts.
      final manual =
          (await _metricsFor(entry.dateKey))['heart_points_manual'] ?? 0;
      stored = manual - entry.value + value;
    }
    await setManualMetricValue(
        dateKey: entry.dateKey,
        metricKey: entry.metricKey,
        value: stored < 0 ? 0 : stored);
    if (entry.metricKey == 'heart_points') {
      final metrics = Map<String, num>.from(await _metricsFor(entry.dateKey));
      metrics[enteredHeartPointsKey] = value;
      await _putDay(entry.dateKey, metrics);
    }
  }

  Future<void> deleteManualEntry(ManualEntry entry) =>
      editManualEntry(entry, 0);

  /// Adds days from another app's history (a Google Fit export): totals
  /// that add up (steps, Heart Points) only ever raise a day, so a day that
  /// Health Connect or this app already counted isn't counted twice; other
  /// readings (weight) fill days that have none.
  Future<void> importDayTotals(String dateKey, Map<String, num> metrics) async {
    final existing = await _metricsFor(dateKey);
    final merged = Map<String, num>.from(existing);
    var changed = false;
    for (final e in metrics.entries) {
      if (e.value == 0) continue;
      if (_sumAdditiveKeys.contains(e.key)) {
        // The export's total already includes whatever was entered by hand
        // that day, so it is compared with the day's whole total, and only
        // the missing part is added (as the other-source share).
        final shown = existing[e.key] ?? 0;
        if (e.value <= shown) continue;
        final manual = existing['${e.key}_manual'] ?? 0;
        merged['${e.key}_hc'] = e.value - manual;
        merged['${e.key}_manual'] = manual;
        merged[e.key] = e.value;
        changed = true;
        continue;
      }
      if ((existing[e.key] ?? 0) != 0) continue;
      merged[e.key] = e.value;
      changed = true;
    }
    if (changed) await _putDay(dateKey, merged);
  }

  Future<bool> hasItem(String id) async {
    final item = await store.get(id);
    return item != null && !item.deleted;
  }

  // ---------------------------------------------------------------------------
  // Daily metrics
  // ---------------------------------------------------------------------------

  Future<_Day?> _getDay(String dateKey) async {
    final item = await store.get(await idFor('day:$dateKey'));
    return item == null ? null : _days.decode(item);
  }

  Future<Map<String, num>> _metricsFor(String dateKey) async =>
      (await _getDay(dateKey))?.metrics ?? <String, num>{};

  /// Saves the day only when its metrics changed, so a Health Connect
  /// refresh that found nothing new doesn't sync a new version.
  Future<void> _putDay(String dateKey, Map<String, num> metrics) async {
    final normalized = _normalizeMetrics(metrics);
    final existing = await _getDay(dateKey);
    if (existing != null && _sameMetrics(existing.metrics, normalized)) return;
    await _put(_days, await idFor('day:$dateKey'),
        _Day(dateKey, normalized, DateTime.now().toUtc()));
  }

  /// Adds a day's metrics from the previous version to a day that already
  /// exists here (logged while the import was still running, say): keys
  /// the day doesn't have yet are filled in, values it has are kept. A day
  /// that isn't here, or was deleted, is left to the importer.
  Future<void> fillDayFromLegacy(String dateKey, Map<String, num> legacy) async {
    final item = await store.get(await idFor('day:$dateKey'));
    if (item == null || item.deleted || item.json == null) return;
    final existing = _days.decode(item)?.metrics;
    if (existing == null) return;
    final missing = {
      for (final e in legacy.entries)
        if (!existing.containsKey(e.key)) e.key: e.value,
    };
    if (missing.isEmpty) return;
    await _putDay(dateKey, {...existing, ...missing});
  }

  /// One row per day, newest first, in the shape screens used before:
  /// `date_key`, `metrics`, `steps`, `heart_points`, `updated_at`.
  Future<List<Map<String, dynamic>>> fetchDailyMetrics() async {
    final days = await _days.list(store);
    days.sort((a, b) => b.dateKey.compareTo(a.dateKey));
    return [
      for (final d in days)
        <String, dynamic>{
          'date_key': d.dateKey,
          'metrics': d.metrics,
          'steps': _metricAsInt(d.metrics, 'steps'),
          'heart_points': _metricAsInt(d.metrics, 'heart_points'),
          'updated_at': d.updatedAt.toIso8601String(),
        },
    ];
  }

  Future<void> upsertDailyMetrics({
    required String dateKey,
    required Map<String, num> metrics,
  }) =>
      _putDay(dateKey, metrics);

  /// Merges manually-entered values into a day.
  /// Uses shadow keys (`_hc` / `_manual`) so that a subsequent
  /// [syncFromHealthConnect] call can preserve manual additions.
  Future<void> mergeDailyMetrics({
    required String dateKey,
    required Map<String, num> incoming,
  }) async {
    final existing = await _metricsFor(dateKey);
    final merged = Map<String, num>.from(existing);

    for (final entry in incoming.entries) {
      final key = entry.key;
      final value = entry.value;
      if (key.endsWith('_hc') || key.endsWith('_manual')) continue;

      if (_sumAdditiveKeys.contains(key)) {
        // Migration: if no shadow key yet, treat existing display value as HC base.
        final hcBase = existing.containsKey('${key}_hc')
            ? existing['${key}_hc'] ?? 0
            : existing[key] ?? 0;
        final prevManual = existing['${key}_manual'] ?? 0;
        merged['${key}_hc'] = hcBase;
        merged['${key}_manual'] = prevManual + value;
        merged[key] = hcBase + prevManual + value;
        if (key == 'heart_points') {
          merged[enteredHeartPointsKey] =
              (existing[enteredHeartPointsKey] ?? 0) + value;
        }
      } else if (_sleepKeys.contains(key)) {
        // Sleep is per-night: manual override replaces previous manual entry.
        final hcBase = existing.containsKey('${key}_hc')
            ? existing['${key}_hc'] ?? 0
            : existing[key] ?? 0;
        merged['${key}_hc'] = hcBase;
        merged['${key}_manual'] = value;
        // Display: take the larger value to avoid double-counting.
        merged[key] = hcBase >= value ? hcBase : value;
      } else {
        // Vitals / body: latest manual reading wins; HC reading takes priority
        // if available.
        if (value != 0) {
          merged['${key}_manual'] = value;
          final hcVal = existing['${key}_hc'] ?? 0;
          merged[key] = hcVal != 0 ? hcVal : value;
        }
      }
    }

    await _putDay(dateKey, merged);
  }

  /// Syncs Health Connect data into the vault while preserving manual entries.
  ///
  /// For each metric key the vault stores three values:
  ///   `{key}`         – displayed combined value
  ///   `{key}_hc`      – last value reported by Health Connect
  ///   `{key}_manual`  – manually-entered contribution (never touched by HC)
  ///
  /// [manualContributions] lets the caller override specific manual values
  /// (e.g. after deduplicating heart points against HC workout timestamps).
  Future<void> syncFromHealthConnect({
    required String dateKey,
    required Map<String, num> hcMetrics,
    Map<String, num> manualContributions = const {},
  }) async {
    final existing = await _metricsFor(dateKey);
    final merged = Map<String, num>.from(existing);

    // Sum-additive: display = HC + manual (manual offset never erased by HC).
    for (final key in _sumAdditiveKeys) {
      final hcValue = hcMetrics[key] ?? 0;
      final manualValue = manualContributions.containsKey(key)
          ? manualContributions[key]!
          : existing['${key}_manual'] ?? 0;
      merged['${key}_hc'] = hcValue;
      merged['${key}_manual'] = manualValue;
      merged[key] = hcValue + manualValue;
    }

    // Sleep: display = max(HC, manual) — same night, avoid double-count.
    for (final key in _sleepKeys) {
      final hcValue = hcMetrics[key] ?? 0;
      final manualValue = existing['${key}_manual'] ?? 0;
      merged['${key}_hc'] = hcValue;
      merged[key] = hcValue >= manualValue ? hcValue : manualValue;
    }

    for (final key in _sleepDetailKeys) {
      if (hcMetrics[key] case final v?) merged[key] = v;
    }

    // Vitals / body: HC wins if non-zero; otherwise preserve whatever is
    // already stored (previous HC reading or manual entry).
    for (final entry in hcMetrics.entries) {
      final key = entry.key;
      if (_sumAdditiveKeys.contains(key) ||
          _sleepKeys.contains(key) ||
          _sleepDetailKeys.contains(key)) {
        continue;
      }
      if (key.endsWith('_hc') || key.endsWith('_manual')) continue;
      final hcValue = entry.value;
      merged['${key}_hc'] = hcValue;
      if (hcValue != 0) {
        merged[key] = hcValue;
      } else {
        // HC has nothing today. Keep existing non-zero display value (from a prior
        // HC sync or manual entry). Only apply manual fallback if display is empty.
        final existingDisplay = merged[key] ?? 0;
        if (existingDisplay == 0) {
          final manualFallback = existing['${key}_manual'] ?? 0;
          if (manualFallback != 0) merged[key] = manualFallback;
        }
      }
    }

    await _putDay(dateKey, merged);
  }

  /// Raises the Health Connect share of sum-additive metrics (steps, heart
  /// points, ...) for a past day that was recomputed from a later fetch.
  ///
  /// Unlike [syncFromHealthConnect] this touches only the keys in [hcMetrics],
  /// keeps manual contributions, and never lowers a stored value, so a partial
  /// fetch or revoked permission can't wipe history.
  Future<void> raiseHealthConnectTotals({
    required String dateKey,
    required Map<String, num> hcMetrics,
  }) async {
    final existing = await _metricsFor(dateKey);
    final merged = Map<String, num>.from(existing);
    var changed = false;
    for (final entry in hcMetrics.entries) {
      final key = entry.key;
      if (!_sumAdditiveKeys.contains(key)) continue;
      final manual = existing['${key}_manual'] ?? 0;
      // Rows written before the hc/manual split hold only a display value.
      final storedHc = existing['${key}_hc'] ?? ((existing[key] ?? 0) - manual);
      if (entry.value <= storedHc) continue;
      merged['${key}_hc'] = entry.value;
      merged['${key}_manual'] = manual;
      merged[key] = entry.value + manual;
      changed = true;
    }
    if (!changed) return;
    await _putDay(dateKey, merged);
  }

  /// Takes this app's own water back out of a day's Health Connect share.
  ///
  /// Water logged here and copied to Health Connect was read back as if
  /// another app had reported it, so such days counted it twice. [own] and
  /// [other] are the litres Health Connect holds for the day from this app
  /// and from other apps. The share is lowered to [other] only when what it
  /// holds above that is no more than [own], so a day whose records another
  /// app has since removed is left alone. Returns whether the day changed.
  Future<bool> dropOwnWaterFromHealth({
    required String dateKey,
    required num own,
    required num other,
  }) async {
    const tolerance = 0.0005;
    if (own < tolerance) return false;
    final existing = await _metricsFor(dateKey);
    final storedHc = existing['water_l_hc'];
    if (storedHc == null) return false;
    final extra = storedHc - other;
    if (extra < tolerance || extra > own + tolerance) return false;
    final manual = existing['water_l_manual'] ?? 0;
    final merged = Map<String, num>.from(existing)
      ..['water_l_hc'] = other
      ..['water_l_manual'] = manual
      ..['water_l'] = other + manual;
    await _putDay(dateKey, merged);
    return true;
  }

  /// Sleep Health Connect reports for a past night (from a later read than
  /// the one that saved the day). Like [raiseHealthConnectTotals] it only
  /// raises: a shorter read (data deleted, permission revoked) never lowers
  /// a stored night, and sleep entered by hand is kept. When the night grows,
  /// its bedtime, wake-up time and awake minutes are replaced with the new
  /// read's.
  Future<void> raiseSleepFromHealth({
    required String dateKey,
    required Map<String, num> sleep,
  }) async {
    final existing = await _metricsFor(dateKey);
    final merged = Map<String, num>.from(existing);
    var raised = false;
    for (final key in _sleepKeys) {
      final value = sleep[key] ?? 0;
      final storedHc = existing['${key}_hc'] ?? 0;
      if (value <= storedHc) continue;
      final manual = existing['${key}_manual'] ?? 0;
      // Rows from before the hc/manual split hold a display value only.
      final legacy = existing.containsKey('${key}_hc') ? 0 : existing[key] ?? 0;
      merged['${key}_hc'] = value;
      merged[key] = [value, manual, legacy].reduce((a, b) => a > b ? a : b);
      raised = true;
    }
    if (!raised) return;
    for (final key in _sleepDetailKeys) {
      if (sleep[key] case final v?) merged[key] = v;
    }
    await _putDay(dateKey, merged);
  }

  /// Replaces the manual contribution for a single metric key on a given day
  /// and recomputes the combined display value using the same merge rules as
  /// [mergeDailyMetrics] / [syncFromHealthConnect].
  Future<void> setManualMetricValue({
    required String dateKey,
    required String metricKey,
    required num value,
  }) async {
    final existing = await _metricsFor(dateKey);
    final merged = Map<String, num>.from(existing);

    if (_sumAdditiveKeys.contains(metricKey)) {
      final hcBase = existing.containsKey('${metricKey}_hc')
          ? existing['${metricKey}_hc'] ?? 0
          : existing[metricKey] ?? 0;
      merged['${metricKey}_hc'] = hcBase;
      merged['${metricKey}_manual'] = value;
      merged[metricKey] = hcBase + value;
    } else if (_sleepKeys.contains(metricKey)) {
      final hcBase = existing.containsKey('${metricKey}_hc')
          ? existing['${metricKey}_hc'] ?? 0
          : existing[metricKey] ?? 0;
      merged['${metricKey}_hc'] = hcBase;
      merged['${metricKey}_manual'] = value;
      merged[metricKey] = hcBase >= value ? hcBase : value;
    } else {
      merged['${metricKey}_manual'] = value;
      final hcVal = existing['${metricKey}_hc'] ?? 0;
      merged[metricKey] = hcVal != 0 ? hcVal : value;
    }

    await _putDay(dateKey, merged);
  }

  // ---------------------------------------------------------------------------
  // Achievements
  // ---------------------------------------------------------------------------

  /// `id` and `unlocked_at` (ISO 8601), as before.
  Future<List<Map<String, dynamic>>> fetchAchievements() async => [
        for (final a in await _achievements.list(store))
          <String, dynamic>{
            'id': a.achievementId,
            'unlocked_at': a.unlockedAt.toIso8601String(),
          },
      ];

  Future<bool> hasAchievement(String id) async {
    final item = await store.get(await idFor('achievement:$id'));
    return item != null && _achievements.decode(item) != null;
  }

  Future<void> insertAchievementIfAbsent(String id, DateTime unlockedAt) async {
    if (await hasAchievement(id)) return;
    await _put(_achievements, await idFor('achievement:$id'),
        _Achievement(id, unlockedAt.toUtc()));
  }

  // ---------------------------------------------------------------------------
  // Goals
  // ---------------------------------------------------------------------------

  Future<void> upsertGoal({
    required String metricKey,
    required num targetValue,
    required String period,
  }) async =>
      _put(_goals, await idFor('goal:$metricKey'),
          _Goal(metricKey, targetValue, period, DateTime.now().toUtc()));

  /// `metric_key`, `target_value`, `period`, `updated_at`, as before.
  Future<List<Map<String, dynamic>>> fetchGoals() async => [
        for (final g in await _goals.list(store))
          <String, dynamic>{
            'metric_key': g.metricKey,
            'target_value': g.targetValue,
            'period': g.period,
            'updated_at': g.updatedAt.toIso8601String(),
          },
      ];

  Future<void> deleteGoal(String metricKey) async =>
      _writer.delete(await idFor('goal:$metricKey'));

  // ---------------------------------------------------------------------------
  // Body profile (height, birth year, sex: for BMI and body composition)
  // ---------------------------------------------------------------------------

  Future<BodyProfile> fetchBodyProfile() async =>
      await _profile.get(store, await idFor('profile')) ??
      const BodyProfile();

  Future<void> saveBodyProfile(BodyProfile profile) async =>
      _put(_profile, await idFor('profile'), profile);

  // ---------------------------------------------------------------------------
  // Templates
  // ---------------------------------------------------------------------------

  /// Newest first.
  Future<List<FitnessTemplate>> fetchTemplates() async {
    final list = await templates.list(store);
    list.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return list;
  }

  Future<String> saveTemplate({
    String? id,
    required String name,
    required String activityType,
    required Map<String, dynamic> data,
    DateTime? createdAt,
  }) async {
    final itemId = id ?? newId();
    final existing = id == null ? null : await templates.get(store, id);
    await _put(
      templates,
      itemId,
      FitnessTemplate(
        id: itemId,
        name: name,
        activityType: activityType,
        data: data,
        createdAt:
            createdAt ?? existing?.createdAt ?? DateTime.now().toUtc(),
      ),
    );
    return itemId;
  }

  Future<void> deleteTemplate(String id) => _writer.delete(id);

  // ---------------------------------------------------------------------------
  // Whole-vault operations
  // ---------------------------------------------------------------------------

  /// Item counts per kind, for the privacy dashboard.
  Future<Map<String, int>> countsByKind() async {
    final counts = <String, int>{
      'workout': 0,
      'day': 0,
      'achievement': 0,
      'goal': 0,
      'template': 0,
      'meal': 0,
    };
    for (final item in await store.all()) {
      if (item.deleted) continue;
      final kind = item.json?[ZtCollection.kindKey];
      if (kind is String) counts[kind] = (counts[kind] ?? 0) + 1;
    }
    return counts;
  }

  /// Deletes workouts, days, meals and medals on every device (goals and
  /// templates are settings, and stay).
  Future<void> clearActivityData() async {
    for (final item in await store.all()) {
      if (item.deleted) continue;
      final kind = item.json?[ZtCollection.kindKey];
      if (kind == 'workout' ||
          kind == 'day' ||
          kind == 'meal' ||
          kind == 'achievement') {
        await _writer.delete(item.itemId);
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------

  static Map<String, num> parseMetrics(Object? raw) {
    if (raw is String) {
      try {
        raw = jsonDecode(raw);
      } catch (_) {
        return <String, num>{};
      }
    }
    if (raw is! Map) return <String, num>{};
    final metrics = <String, num>{};
    raw.forEach((key, value) {
      final parsed = _parseNum(value);
      if (parsed != null) metrics[key.toString()] = parsed;
    });
    return metrics;
  }

  static num? _parseNum(dynamic value) {
    if (value is num) return value;
    if (value is String) return num.tryParse(value);
    return null;
  }

  static Map<String, num> _normalizeMetrics(Map<String, num> metrics) {
    final normalized = <String, num>{};
    metrics.forEach((key, value) {
      if (!value.isFinite) return;
      final intValue = value.toInt();
      normalized[key] = value == intValue ? intValue : value.toDouble();
    });
    return normalized;
  }

  static bool _sameMetrics(Map<String, num> a, Map<String, num> b) {
    if (a.length != b.length) return false;
    for (final e in a.entries) {
      if (b[e.key] != e.value) return false;
    }
    return true;
  }

  static int _metricAsInt(Map<String, num> metrics, String key) =>
      metrics[key]?.toInt() ?? 0;

  static Map<String, dynamic> _asStringMap(Object? raw) => raw is Map
      ? raw.map((k, v) => MapEntry(k.toString(), v))
      : <String, dynamic>{};

  static String _hex(List<int> bytes) =>
      bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}
