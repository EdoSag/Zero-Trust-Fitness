import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zero_trust_core/zero_trust_core.dart';
import 'package:zerotrust_fitness/core/storage/fitness_vault.dart';
import 'package:zerotrust_fitness/features/devices/ble_link.dart';
import 'package:zerotrust_fitness/features/devices/ble_parsers.dart';
import 'package:zerotrust_fitness/features/devices/device_store.dart';
import 'package:zerotrust_fitness/features/devices/heart_rate_monitor.dart';
import 'package:zerotrust_fitness/features/devices/motion_sensors.dart';
import 'package:zerotrust_fitness/features/health/domain/heart_points_engine.dart';
import 'package:zerotrust_fitness/l10n/l10n.dart';
import 'package:zerotrust_fitness/main.dart' show fitnessAppConfig;
import 'package:zerotrust_fitness/pages/devices_page.dart';

import 'phone_layout.dart';
import 'support.dart';

/// A radio with one strap ("Polar H10") in range.
class FakeLink implements BleLink {
  BleReadiness ready = BleReadiness.ready;
  bool reachable = true;
  bool hasBattery = true;

  /// When set, connecting waits for it.
  Completer<void>? connectGate;
  final connects = <String>[];
  final disconnects = <String>[];
  final asked = <bool>[];
  StreamController<bool> _connection = StreamController<bool>.broadcast();
  StreamController<List<int>> _values = StreamController<List<int>>.broadcast();
  final scanResults = StreamController<BleSighting>.broadcast();
  List<String> scannedFor = const [];

  void send(List<int> value) => _values.add(value);

  /// The strap goes out of range.
  void drop() => _connection.add(false);

  @override
  Future<BleReadiness> readiness({bool ask = false}) async {
    asked.add(ask);
    return ready;
  }

  @override
  Stream<BleSighting> scan({List<String> services = const []}) {
    scannedFor = services;
    return scanResults.stream;
  }

  @override
  Future<void> connect(String id) async {
    connects.add(id);
    await connectGate?.future;
    if (!reachable) throw StateError('out of range');
    _connection.add(true);
  }

  @override
  Future<void> disconnect(String id) async => disconnects.add(id);

  @override
  Stream<bool> connection(String id) => _connection.stream;

  @override
  Future<Set<String>> services(String id) async => {
        BleUuids.heartRateService,
        if (hasBattery) BleUuids.batteryService,
      };

  @override
  Future<Stream<List<int>>> subscribe(
          String id, String service, String characteristic,
          {bool indicate = false}) async =>
      _values.stream;

  @override
  Future<List<int>> read(
          String id, String service, String characteristic) async =>
      [87];

  void dispose() {
    _connection.close();
    _values.close();
    scanResults.close();
  }

  void reset() {
    _connection = StreamController<bool>.broadcast();
    _values = StreamController<List<int>>.broadcast();
  }
}

const _strap =
    SavedDevice(id: 'AA:BB', name: 'Polar H10', kind: DeviceKind.heartRate);

Future<void> _settle() => Future<void>.delayed(const Duration(milliseconds: 20));

void main() {
  group('Heart Rate Measurement', () {
    test('8-bit value', () {
      expect(parseHeartRateMeasurement([0x00, 72])!.bpm, 72);
    });

    test('16-bit value', () {
      expect(parseHeartRateMeasurement([0x01, 0x2C, 0x01]), isNull); // 300: noise
      expect(parseHeartRateMeasurement([0x01, 0xB4, 0x00])!.bpm, 180);
    });

    test('beat intervals after the energy field', () {
      // Flags: contact supported + detected, energy, RR.
      final r = parseHeartRateMeasurement(
          [0x1E, 60, 0x10, 0x00, 0x00, 0x04, 0x00, 0x02])!;
      expect(r.bpm, 60);
      expect(r.contact, isTrue);
      expect(r.rrMs, [1000, 500]);
    });

    test('no skin contact, a cut value and nonsense give nothing', () {
      expect(parseHeartRateMeasurement([0x04, 80]), isNull);
      expect(parseHeartRateMeasurement([0x01, 80]), isNull);
      expect(parseHeartRateMeasurement([0x00]), isNull);
      expect(parseHeartRateMeasurement([0x00, 0]), isNull);
    });

    test('battery level', () {
      expect(parseBatteryLevel([87]), 87);
      expect(parseBatteryLevel([255]), isNull);
      expect(parseBatteryLevel([]), isNull);
    });

    test('full uuids', () {
      expect(BleUuids.heartRateService, '0000180d-0000-1000-8000-00805f9b34fb');
      expect(
          BleUuids.heartRateMeasurement, '00002a37-0000-1000-8000-00805f9b34fb');
    });
  });

  group('workout heart rate summary', () {
    final start = DateTime(2026, 12, 3, 7);
    // Age 30, no resting rate: moderate from 120 bpm, vigorous from 144.
    List<HeartRateSample> minute(int m, double bpm) => [
          for (var s = 0; s < 60; s += 10)
            HeartRateSample(start.add(Duration(minutes: m, seconds: s)), bpm),
        ];

    test('average, max and points by the minute average', () {
      final s = summarizeHeartRate(
        [...minute(0, 100), ...minute(1, 130), ...minute(2, 160)],
        start: start,
        end: start.add(const Duration(minutes: 3)),
        activeMinutes: 3,
      )!;
      expect(s.average, 130);
      expect(s.max, 160);
      expect(s.byMinute, [100, 130, 160]);
      expect(s.heartPoints, 0 + 1 + 2);
    });

    test('one spike does not earn the minute', () {
      final s = summarizeHeartRate(
        [
          ...minute(0, 90),
          HeartRateSample(start.add(const Duration(seconds: 5)), 190),
        ],
        start: start,
        end: start.add(const Duration(minutes: 1)),
        activeMinutes: 1,
      )!;
      expect(s.max, 190);
      expect(s.heartPoints, 0);
    });

    test('minutes the sensor missed get the activity guess, moving time only',
        () {
      final s = summarizeHeartRate(
        minute(0, 150),
        start: start,
        end: start.add(const Duration(minutes: 10)),
        // Auto-pause: only 4 of the 10 minutes were moving.
        activeMinutes: 4,
        fallback: IntensityLevel.vigorous,
      )!;
      expect(s.byMinute.length, 10);
      expect(s.byMinute.skip(1), everyElement(0));
      expect(s.heartPoints, 2 + 3 * 2);
    });

    test('readings while paused do not use up the moving minutes', () {
      // Four moving minutes with no reading, then six paused at rest.
      final s = summarizeHeartRate(
        const [],
        paused: [for (var m = 4; m < 10; m++) ...minute(m, 90)],
        start: start,
        end: start.add(const Duration(minutes: 10)),
        activeMinutes: 4,
        fallback: IntensityLevel.vigorous,
      )!;
      expect(s.heartPoints, 8);
      expect(s.average, 90);
    });

    test('nothing recorded gives no summary', () {
      expect(
        summarizeHeartRate(const [],
            start: start,
            end: start.add(const Duration(minutes: 5)),
            activeMinutes: 5),
        isNull,
      );
    });
  });

  group('HeartRateMonitor', () {
    late FakeLink link;
    late DateTime now;
    late HeartRateMonitor monitor;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      link = FakeLink();
      now = DateTime(2026, 12, 3, 7);
      monitor = HeartRateMonitor(
        link: link,
        clock: () => now,
        retryAfter: const Duration(milliseconds: 30),
      );
    });

    tearDown(() async {
      monitor.release('test');
      await _settle();
      link.dispose();
    });

    test('with no sensor added it never touches the radio', () async {
      monitor.acquire('test');
      await _settle();
      expect(monitor.state.value.status, HeartRateLinkStatus.idle);
      expect(link.asked, isEmpty);
      expect(link.connects, isEmpty);
    });

    test('connects, shows the heart rate and the battery', () async {
      await const DeviceStore().add(_strap);
      monitor.acquire('test');
      await _settle();
      expect(monitor.state.value.status, HeartRateLinkStatus.connected);
      expect(monitor.state.value.deviceName, 'Polar H10');
      expect(monitor.state.value.battery, 87);
      // Looking for the sensor never raises a permission prompt.
      expect(link.asked, everyElement(isFalse));

      link.send([0x00, 142]);
      await _settle();
      expect(monitor.state.value.bpm, 142);

      // Strap taken off: no number rather than a stale one.
      link.send([0x04, 142]);
      await _settle();
      expect(monitor.state.value.bpm, isNull);
      expect(monitor.state.value.connected, isTrue);
    });

    test('reconnects by itself after the sensor drops', () async {
      await const DeviceStore().add(_strap);
      monitor.acquire('test');
      await _settle();
      link.drop();
      await _settle();
      expect(monitor.state.value.status, HeartRateLinkStatus.searching);
      expect(monitor.state.value.bpm, isNull);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(monitor.state.value.status, HeartRateLinkStatus.connected);
      expect(link.connects.length, 2);
    });

    test('keeps trying a sensor that is out of range', () async {
      await const DeviceStore().add(_strap);
      link.reachable = false;
      monitor.acquire('test');
      await _settle();
      expect(monitor.state.value.status, HeartRateLinkStatus.searching);
      link.reachable = true;
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(monitor.state.value.status, HeartRateLinkStatus.connected);
    });

    test('Bluetooth off or not allowed: idle, no connect', () async {
      await const DeviceStore().add(_strap);
      link.ready = BleReadiness.denied;
      monitor.acquire('test');
      await _settle();
      expect(monitor.state.value.status, HeartRateLinkStatus.idle);
      expect(link.connects, isEmpty);
    });

    test('lets go of the sensor when the last screen leaves', () async {
      await const DeviceStore().add(_strap);
      monitor.acquire('workout');
      monitor.acquire('devices');
      await _settle();
      monitor.release('devices');
      await _settle();
      expect(monitor.state.value.connected, isTrue);
      monitor.release('workout');
      await _settle();
      expect(monitor.state.value.status, HeartRateLinkStatus.idle);
      expect(link.disconnects, ['AA:BB']);
    });

    test('let go while still connecting: disconnected once it connects',
        () async {
      await const DeviceStore().add(_strap);
      link.connectGate = Completer<void>();
      monitor.acquire('test');
      await _settle();
      monitor.release('test');
      await _settle();
      expect(link.disconnects, isEmpty);
      link.connectGate!.complete();
      await _settle();
      expect(link.disconnects, ['AA:BB']);
      expect(monitor.state.value.status, HeartRateLinkStatus.idle);
    });

    test('readings while the workout is paused are kept apart', () async {
      await const DeviceStore().add(_strap);
      monitor.acquire('test');
      await _settle();
      var moving = false;
      monitor.beginRecording(isActive: () => moving);
      link.send([0x00, 90]); // Paused at the start.
      await _settle();
      now = now.add(const Duration(minutes: 1));
      final s = monitor.endRecording(
          activeMinutes: 1, fallback: IntensityLevel.vigorous)!;
      expect(s.average, 90);
      expect(s.heartPoints, 2); // The moving minute had no reading.
    });

    test('forgetting the sensor disconnects it', () async {
      await const DeviceStore().add(_strap);
      monitor.acquire('test');
      await _settle();
      await const DeviceStore().remove('AA:BB');
      monitor.refresh();
      await _settle();
      expect(monitor.state.value.status, HeartRateLinkStatus.idle);
      expect(link.disconnects, ['AA:BB']);
    });

    test('records a workout: average, max and points', () async {
      await const DeviceStore().add(_strap);
      monitor.acquire('test');
      await _settle();
      link.send([0x00, 99]); // Before Start: not part of the workout.
      await _settle();

      monitor.beginRecording();
      expect(monitor.isRecording, isTrue);
      for (final bpm in [150, 150, 170]) {
        link.send([0x00, bpm]);
        await _settle();
        now = now.add(const Duration(minutes: 1));
      }
      final s = monitor.endRecording(activeMinutes: 3)!;
      expect(s.average, 157);
      expect(s.max, 170);
      expect(s.heartPoints, 6);
      expect(monitor.isRecording, isFalse);
      expect(monitor.endRecording(activeMinutes: 3), isNull);
    });

    test('a workout without readings has no summary', () async {
      monitor.beginRecording();
      now = now.add(const Duration(minutes: 20));
      expect(
        monitor.endRecording(
            activeMinutes: 20, fallback: IntensityLevel.vigorous),
        isNull,
      );
    });
  });

  group('device list', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('adds, replaces by address, removes; survives a damaged value',
        () async {
      const store = DeviceStore();
      expect(await store.load(), isEmpty);
      await store.add(_strap);
      await store.add(const SavedDevice(
          id: 'AA:BB', name: 'Renamed', kind: DeviceKind.heartRate));
      expect((await store.load()).single.name, 'Renamed');
      expect(await store.remove('AA:BB'), isEmpty);

      SharedPreferences.setMockInitialValues(
          {'bluetooth_devices': '[{"id":"x","kind":"toaster"}, 5'});
      expect(await store.load(), isEmpty);
    });
  });

  group('Heart Points of a workout measured by a sensor', () {
    test('the measured points win over the guess, and follow edits', () async {
      final vault = testVault();
      final day = FitnessVault.dateKeyOf(DateTime(2026, 12, 3, 7));
      final id = await vault.logWorkout({
        'type': 'Running',
        'duration': 30,
        'intensity': 7, // The guess would be 60.
        'timestamp': DateTime(2026, 12, 3, 7).toIso8601String(),
        'avg_hr': 131,
        'max_hr': 160,
        'hr_points': 41,
      });
      final saved = (await vault.fetchWorkouts()).singleWhere((w) => w.id == id);
      expect(FitnessVault.workoutHeartPoints(saved.data), 41);
      final metrics = (await vault.fetchDailyMetrics())
          .singleWhere((d) => d['date_key'] == day)['metrics'] as Map;
      expect(metrics['heart_points'], 41);

      // Renaming the workout keeps the measured points.
      await vault.logWorkout({'type': 'Hiking'}, id: id);
      final again = (await vault.fetchWorkouts()).singleWhere((w) => w.id == id);
      expect(FitnessVault.workoutHeartPoints(again.data), 41);
      expect(again.data['avg_hr'], 131);
    });
  });

  group('Devices page', () {
    late FakeLink link;
    late HeartRateMonitor monitor;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      link = FakeLink();
      monitor = HeartRateMonitor(
          link: link, retryAfter: const Duration(milliseconds: 30));
    });

    Widget page(String language) => ProviderScope(
          overrides: [
            // For the vault controller, which keeps the app unlocked while
            // the Bluetooth permission prompt is open.
            ztAppConfigProvider.overrideWithValue(fitnessAppConfig),
            ztPreferencesStoreProvider.overrideWithValue(
              InMemoryPreferencesStore(),
            ),
          ],
          child: MaterialApp(
            theme: appTheme,
            locale: Locale(language),
            localizationsDelegates: const [
              AppL10n.delegate,
              ...ZtLanguages.delegates,
            ],
            supportedLocales: ZtLanguages.supported,
            home: DevicesPage(
              monitor: monitor,
              motion: MotionSensors(link: link),
              link: link,
            ),
          ),
        );

    Future<void> pumpFor(WidgetTester tester, [int ms = 100]) async {
      await tester.runAsync(
          () => Future<void>.delayed(Duration(milliseconds: ms)));
      // Not pumpAndSettle: the scan sheet's spinner never settles.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
    }

    for (final language in ['en', 'he']) {
      testWidgets('add a strap, see it live, forget it ($language)',
          (tester) async {
        await usePhoneScreen(tester);
        await tester.pumpWidget(page(language));
        await pumpFor(tester);
        final l = lookupAppL10n(Locale(language));

        expect(find.text(l.devicesEmpty), findsOneWidget);
        final add = find.widgetWithText(FilledButton, l.devicesAdd);
        expectTappableOnScreen(tester, add);
        await tester.tap(add);
        await pumpFor(tester);

        // The prompt is asked for here, on the person's tap.
        expect(link.asked.last, isTrue);
        // One scan for every kind of device: told apart by what they
        // advertise.
        expect(link.scannedFor, isEmpty);
        expect(find.text(l.devicesLookingAll), findsOneWidget);
        link.scanResults.add(BleSighting(
            id: 'AA:BB',
            name: 'Polar H10',
            rssi: -55,
            services: [BleUuids.heartRateService]));
        // A later packet without the name keeps the name.
        link.scanResults.add(const BleSighting(id: 'AA:BB', name: '', rssi: -57));
        await pumpFor(tester);
        final found = find.text('Polar H10');
        expectTappableOnScreen(tester, found);
        await tester.tap(found);
        await pumpFor(tester, 150);

        expect((await const DeviceStore().load()).single, _strap);
        link.send([0x00, 64]);
        await pumpFor(tester);
        expect(find.textContaining(l.devicesConnected), findsOneWidget);
        expect(find.textContaining(l.devicesBpm(64)), findsOneWidget);
        expect(find.textContaining('87%'), findsOneWidget);

        final forget = find.byTooltip(l.devicesForget);
        expectTappableOnScreen(tester, forget);
        await tester.tap(forget);
        await pumpFor(tester);
        await tester.tap(find.widgetWithText(FilledButton, l.devicesForget));
        await pumpFor(tester);
        expect(await const DeviceStore().load(), isEmpty);
        expect(find.text(l.devicesEmpty), findsOneWidget);
        expect(link.disconnects, ['AA:BB']);

        await tester.pumpWidget(const SizedBox());
        await pumpFor(tester);
        link.dispose();
      });
    }

    testWidgets('Bluetooth off says so and does not scan', (tester) async {
      await usePhoneScreen(tester);
      link.ready = BleReadiness.off;
      await tester.pumpWidget(page('en'));
      await pumpFor(tester);
      final l = lookupAppL10n(const Locale('en'));
      await tester.tap(find.widgetWithText(FilledButton, l.devicesAdd));
      await pumpFor(tester);
      expect(find.text(l.devicesBluetoothOff), findsOneWidget);
      expect(find.text(l.devicesLookingAll), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await pumpFor(tester);
      link.dispose();
    });
  });
}
