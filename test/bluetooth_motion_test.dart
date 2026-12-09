import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zero_trust_core/zero_trust_core.dart';
import 'package:zerotrust_fitness/components/manual_ingestion_bottom_sheet.dart';
import 'package:zerotrust_fitness/core/storage/fitness_vault.dart';
import 'package:zerotrust_fitness/features/devices/ble_link.dart';
import 'package:zerotrust_fitness/features/devices/ble_parsers.dart';
import 'package:zerotrust_fitness/features/devices/device_store.dart';
import 'package:zerotrust_fitness/features/devices/heart_rate_monitor.dart';
import 'package:zerotrust_fitness/features/devices/motion_parsers.dart';
import 'package:zerotrust_fitness/features/devices/motion_sensors.dart';
import 'package:zerotrust_fitness/features/devices/scale_reader.dart';
import 'package:zerotrust_fitness/l10n/l10n.dart';
import 'package:zerotrust_fitness/main.dart' show fitnessAppConfig;
import 'package:zerotrust_fitness/pages/devices_page.dart';
import 'package:zerotrust_fitness/pages/gps_workout_page.dart';

import 'phone_layout.dart';
import 'support.dart';

List<int> _le16(int v) => [v & 0xFF, (v >> 8) & 0xFF];
List<int> _le32(int v) =>
    [v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF];

/// A CSC Measurement with whichever of wheel and crank is given.
List<int> csc({(int, int)? wheel, (int, int)? crank}) => [
      (wheel != null ? 1 : 0) | (crank != null ? 2 : 0),
      if (wheel != null) ..._le32(wheel.$1),
      if (wheel != null) ..._le16(wheel.$2),
      if (crank != null) ..._le16(crank.$1),
      if (crank != null) ..._le16(crank.$2),
    ];

/// Many devices at once, each with its own services and values.
class FakeMotionLink implements BleLink {
  BleReadiness ready = BleReadiness.ready;
  final adverts = StreamController<BleSighting>.broadcast();
  final gatt = <String, Set<String>>{};
  final connects = <String>[];
  final disconnects = <String>[];
  final unreachable = <String>{};
  final _connections = <String, StreamController<bool>>{};
  final _values = <String, StreamController<List<int>>>{};

  void send(String id, String characteristic, List<int> v) =>
      _values['$id|$characteristic']?.add(v);

  void drop(String id) => _connections[id]?.add(false);

  @override
  Future<BleReadiness> readiness({bool ask = false}) async => ready;

  @override
  Stream<BleSighting> scan({List<String> services = const []}) =>
      adverts.stream;

  @override
  Future<void> connect(String id) async {
    connects.add(id);
    if (unreachable.contains(id)) throw StateError('out of range');
  }

  @override
  Future<void> disconnect(String id) async => disconnects.add(id);

  @override
  Stream<bool> connection(String id) => _connections
      .putIfAbsent(id, () => StreamController<bool>.broadcast())
      .stream;

  @override
  Future<Set<String>> services(String id) async => gatt[id] ?? const {};

  @override
  Future<Stream<List<int>>> subscribe(
          String id, String service, String characteristic,
          {bool indicate = false}) async =>
      _values
          .putIfAbsent('$id|$characteristic',
              () => StreamController<List<int>>.broadcast())
          .stream;

  @override
  Future<List<int>> read(
          String id, String service, String characteristic) async =>
      const [];
}

const _cadence =
    SavedDevice(id: 'CAD', name: 'Cadence 2', kind: DeviceKind.bikeSensor);
const _speed = SavedDevice(
    id: 'SPD', name: 'Speed 2', kind: DeviceKind.bikeSensor, wheelMm: 2000);
const _pod = SavedDevice(id: 'POD', name: 'Stryd', kind: DeviceKind.footPod);

Future<void> _settle() => Future<void>.delayed(const Duration(milliseconds: 20));

void main() {
  group('bike and run sensor values', () {
    test('speed and cadence: wheel and crank counts', () {
      final r = parseCscMeasurement(
          csc(wheel: (70000, 1024), crank: (300, 2048)))!;
      expect(r.wheel!.revolutions, 70000);
      expect(r.wheel!.eventTicks, 1024);
      expect(r.wheel!.revolutionBits, 32);
      expect(r.crank!.revolutions, 300);
      expect(r.crank!.eventTicks, 2048);
    });

    test('a cadence-only sensor, and cut or empty values', () {
      final r = parseCscMeasurement(csc(crank: (12, 500)))!;
      expect(r.wheel, isNull);
      expect(r.crank!.revolutions, 12);
      expect(parseCscMeasurement([0x03, 1, 2, 3]), isNull);
      expect(parseCscMeasurement([0x00]), isNull);
      expect(parseCscMeasurement([]), isNull);
    });

    test('power: watts, and the crank count past the skipped fields', () {
      // Flags: pedal balance (0x01), torque (0x04), crank data (0x20).
      final v = [
        ..._le16(0x25),
        ..._le16(215),
        50, // Balance.
        ..._le16(999), // Torque.
        ..._le16(40),
        ..._le16(1024),
      ];
      final r = parseCyclingPowerMeasurement(v)!;
      expect(r.watts, 215);
      expect(r.crank!.revolutions, 40);
      expect(r.crank!.eventTicks, 1024);
      expect(r.wheel, isNull);
    });

    test('power: the wheel clock ticks 2048 times a second', () {
      final v = [
        ..._le16(0x10),
        ..._le16(180),
        ..._le32(5),
        ..._le16(4096),
      ];
      final r = parseCyclingPowerMeasurement(v)!;
      expect(r.wheel!.ticksPerSecond, 2048);
      expect(r.wheel!.revolutions, 5);
    });

    test('power: plain watts, nonsense is dropped', () {
      expect(parseCyclingPowerMeasurement([0, 0, 0, 0])!.watts, 0);
      expect(parseCyclingPowerMeasurement([0, 0, ..._le16(0xFFF0)]), isNull);
      expect(parseCyclingPowerMeasurement([0, 0, 1]), isNull);
    });

    test('foot pod: speed, steps for both feet, stride and distance', () {
      // 3 m/s, 86 strides a minute, 1.05 m stride, 1234.5 m, running.
      final r = parseRscMeasurement([
        0x07,
        ..._le16(768),
        86,
        ..._le16(105),
        ..._le32(12345),
      ])!;
      expect(r.speedMps, closeTo(3.0, 1e-9));
      expect(r.stepsPerMinute, 172);
      expect(r.strideMeters, closeTo(1.05, 1e-9));
      expect(r.totalMeters, closeTo(1234.5, 1e-9));
      expect(r.running, isTrue);
      expect(parseRscMeasurement([0x00, 0, 1, 60])!.running, isFalse);
      expect(parseRscMeasurement([0x00, 0]), isNull);
    });

    test('the kind of a device, from what it advertises', () {
      BleSighting ad(List<String> services) =>
          BleSighting(id: 'X', name: '', services: services);
      expect(deviceKindOf(ad([MotionUuids.cyclingSpeedCadenceService])),
          DeviceKind.bikeSensor);
      expect(deviceKindOf(ad([MotionUuids.cyclingPowerService])),
          DeviceKind.bikeSensor);
      expect(deviceKindOf(ad([MotionUuids.runningSpeedCadenceService])),
          DeviceKind.footPod);
      expect(deviceKindOf(ad([BleUuids.heartRateService])),
          DeviceKind.heartRate);
      // A strap that also counts steps is added as a heart rate sensor.
      expect(
        deviceKindOf(ad([
          MotionUuids.runningSpeedCadenceService,
          BleUuids.heartRateService,
        ])),
        DeviceKind.heartRate,
      );
      expect(deviceKindOf(ad(const [])), isNull);
    });

    test('uuids', () {
      expect(MotionUuids.cyclingSpeedCadenceService,
          '00001816-0000-1000-8000-00805f9b34fb');
      expect(MotionUuids.cscMeasurement,
          '00002a5b-0000-1000-8000-00805f9b34fb');
      expect(MotionUuids.cyclingPowerService,
          '00001818-0000-1000-8000-00805f9b34fb');
      expect(MotionUuids.cyclingPowerMeasurement,
          '00002a63-0000-1000-8000-00805f9b34fb');
      expect(MotionUuids.runningSpeedCadenceService,
          '00001814-0000-1000-8000-00805f9b34fb');
      expect(MotionUuids.rscMeasurement,
          '00002a53-0000-1000-8000-00805f9b34fb');
    });
  });

  group('turns per minute', () {
    RevolutionCount crank(int revs, int ticks) => RevolutionCount(
        revolutions: revs,
        eventTicks: ticks,
        ticksPerSecond: 1024,
        revolutionBits: 16);
    final t0 = DateTime(2026, 12, 9, 8);

    test('from two counts', () {
      final rate = RevolutionRate();
      rate.add(crank(10, 1000), t0);
      expect(rate.rpm, isNull);
      // 3 turns in 2 seconds.
      rate.add(crank(13, 1000 + 2048), t0.add(const Duration(seconds: 2)));
      expect(rate.rpm, closeTo(90, 1e-9));
      expect(rate.total, 3);
    });

    test('the count and the clock wrap around', () {
      final rate = RevolutionRate();
      rate.add(crank(65535, 65000), t0);
      // 2 turns; the clock went 65000 -> 488 (1024 ticks).
      rate.add(crank(1, 488), t0.add(const Duration(seconds: 1)));
      expect(rate.rpm, closeTo(120, 1e-9));
    });

    test('the same count again is coasting: 0 after three seconds', () {
      final rate = RevolutionRate();
      rate.add(crank(10, 0), t0);
      rate.add(crank(12, 1024), t0.add(const Duration(seconds: 1)));
      expect(rate.rpm, closeTo(120, 1e-9));
      rate.add(crank(12, 1024), t0.add(const Duration(seconds: 2)));
      expect(rate.rpm, closeTo(120, 1e-9));
      rate.add(crank(12, 1024), t0.add(const Duration(seconds: 4)));
      expect(rate.rpm, 0);
      // Pedalling again.
      rate.add(crank(13, 2048), t0.add(const Duration(seconds: 5)));
      expect(rate.rpm, closeTo(60, 1e-9));
    });

    test('a sensor that goes quiet has stopped', () {
      final rate = RevolutionRate();
      rate.add(crank(10, 0), t0);
      rate.add(crank(12, 1024), t0.add(const Duration(seconds: 1)));
      rate.tick(t0.add(const Duration(seconds: 2)));
      expect(rate.rpm, closeTo(120, 1e-9));
      rate.tick(t0.add(const Duration(seconds: 5)));
      expect(rate.rpm, 0);
    });

    test('a reset sensor is not a million turns', () {
      final rate = RevolutionRate();
      rate.add(crank(5000, 0), t0);
      rate.add(crank(3, 1024), t0.add(const Duration(seconds: 1)));
      expect(rate.total, 0);
    });
  });

  group('workout summary', () {
    final t0 = DateTime(2026, 12, 9, 8);
    DateTime at(int s) => t0.add(Duration(seconds: s));

    test('averages by time; coasting leaves cadence alone, counts for power',
        () {
      final r = MotionRecorder();
      r.sample(at(0), active: true);
      for (var s = 1; s <= 10; s++) {
        r.sample(at(s),
            active: true, cadenceRpm: 90, watts: 200, wheelSpeedMps: 8);
      }
      for (var s = 11; s <= 20; s++) {
        r.sample(at(s),
            active: true, cadenceRpm: 0, watts: 0, wheelSpeedMps: 8);
      }
      final m = r.finish();
      expect(m.avgCadence, 90);
      expect(m.maxCadence, 90);
      expect(m.cadenceUnit, 'rpm');
      expect(m.avgPower, 100);
      expect(m.maxPower, 200);
      expect(m.sensorDistanceM, closeTo(160, 1e-9));
      expect(m.toWorkoutFields(), {
        'avg_cadence': 90,
        'max_cadence': 90,
        'cadence_unit': 'rpm',
        'avg_power': 100,
        'max_power': 200,
        'sensor_distance_m': 160.0,
      });
    });

    test('a ride and a run are kept apart when both sensors are on', () {
      final r = MotionRecorder();
      r.sample(at(0), active: true);
      for (var s = 1; s <= 10; s++) {
        // The foot pod is moving; the bike's sensors are still.
        r.sample(at(s),
            active: true,
            cadenceRpm: s <= 5 ? 90 : 0,
            stepsPerMinute: 180,
            watts: 150,
            wheelSpeedMps: 0,
            runSpeedMps: 3);
      }
      final run = r.finish(onFoot: true);
      expect(run.avgCadence, 180);
      expect(run.cadenceUnit, 'spm');
      expect(run.avgPower, isNull);
      expect(run.sensorDistanceM, closeTo(30, 1e-9));
      final ride = r.finish();
      expect(ride.avgCadence, 90);
      expect(ride.cadenceUnit, 'rpm');
      expect(ride.avgPower, 150);
      expect(ride.sensorDistanceM, isNull);
    });

    test('paused time and gaps are left out', () {
      final r = MotionRecorder();
      r.sample(at(0), active: true);
      r.sample(at(1), active: true, watts: 100);
      r.sample(at(2), active: false, watts: 900);
      // The sensor was away for a minute.
      r.sample(at(62), active: true, watts: 900);
      r.sample(at(63), active: true, watts: 300);
      final m = r.finish();
      expect(m.avgPower, 200);
      expect(m.maxPower, 300);
    });

    test('nothing recorded is empty', () {
      final r = MotionRecorder()..sample(at(0), active: true);
      expect(r.finish().isEmpty, isTrue);
      expect(r.finish().toWorkoutFields(), isEmpty);
    });
  });

  group('MotionSensors', () {
    late FakeMotionLink link;
    late DateTime now;
    late MotionSensors sensors;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      link = FakeMotionLink();
      now = DateTime(2026, 12, 9, 8);
      sensors = MotionSensors(
        link: link,
        clock: () => now,
        retryAfter: const Duration(milliseconds: 30),
        sampleEvery: const Duration(milliseconds: 10),
      );
    });

    tearDown(() async {
      sensors.release('test');
      await _settle();
    });

    test('with no sensor added it never touches the radio', () async {
      sensors.acquire('test');
      await _settle();
      expect(link.connects, isEmpty);
      expect(sensors.state.value, const MotionState());
    });

    test('a separate speed and cadence sensor connect at the same time',
        () async {
      await const DeviceStore().add(_cadence);
      await const DeviceStore().add(_speed);
      link.gatt['CAD'] = {MotionUuids.cyclingSpeedCadenceService};
      link.gatt['SPD'] = {MotionUuids.cyclingSpeedCadenceService};
      sensors.acquire('test');
      await _settle();
      expect(link.connects.toSet(), {'CAD', 'SPD'});
      expect(sensors.state.value.connected, {'CAD', 'SPD'});

      link.send('CAD', MotionUuids.cscMeasurement, csc(crank: (10, 0)));
      link.send('SPD', MotionUuids.cscMeasurement, csc(wheel: (100, 0)));
      await _settle();
      now = now.add(const Duration(seconds: 1));
      // 1.5 pedal turns and 4 wheel turns a second.
      link.send('CAD', MotionUuids.cscMeasurement, csc(crank: (13, 2048)));
      link.send('SPD', MotionUuids.cscMeasurement, csc(wheel: (104, 1024)));
      await _settle();
      expect(sensors.state.value.cadenceRpm, 90);
      // 4 turns of a 2000 mm wheel a second.
      expect(sensors.state.value.wheelSpeedMps, closeTo(8.0, 1e-9));
    });

    test('a power meter: watts, and cadence from its crank count', () async {
      await const DeviceStore().add(_cadence);
      link.gatt['CAD'] = {MotionUuids.cyclingPowerService};
      sensors.acquire('test');
      await _settle();
      List<int> power(int watts, int revs, int ticks) =>
          [..._le16(0x20), ..._le16(watts), ..._le16(revs), ..._le16(ticks)];
      link.send('CAD', MotionUuids.cyclingPowerMeasurement, power(180, 5, 0));
      await _settle();
      now = now.add(const Duration(seconds: 1));
      link.send(
          'CAD', MotionUuids.cyclingPowerMeasurement, power(220, 6, 1024));
      await _settle();
      expect(sensors.state.value.watts, 220);
      expect(sensors.state.value.cadenceRpm, 60);
    });

    test('a foot pod: steps a minute and speed', () async {
      await const DeviceStore().add(_pod);
      link.gatt['POD'] = {MotionUuids.runningSpeedCadenceService};
      sensors.acquire('test');
      await _settle();
      link.send('POD', MotionUuids.rscMeasurement, [0x04, ..._le16(768), 88]);
      await _settle();
      expect(sensors.state.value.stepsPerMinute, 176);
      expect(sensors.state.value.runSpeedMps, closeTo(3.0, 1e-9));
    });

    test('one sensor out of range does not hold the other back; it is '
        'tried again', () async {
      await const DeviceStore().add(_cadence);
      await const DeviceStore().add(_pod);
      link.gatt['POD'] = {MotionUuids.runningSpeedCadenceService};
      link.unreachable.add('CAD');
      sensors.acquire('test');
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(sensors.state.value.connected, {'POD'});
      expect(sensors.state.value.searching, {'CAD'});
      expect(link.connects.where((c) => c == 'CAD').length, greaterThan(1));
      expect(link.connects.where((c) => c == 'POD').length, 1);
    });

    test('reconnects after a drop, and lets go when the screen leaves',
        () async {
      await const DeviceStore().add(_pod);
      link.gatt['POD'] = {MotionUuids.runningSpeedCadenceService};
      sensors.acquire('test');
      await _settle();
      link.drop('POD');
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(link.connects.length, 2);
      expect(sensors.state.value.connected, {'POD'});
      sensors.release('test');
      await _settle();
      expect(link.disconnects.last, 'POD');
      expect(sensors.state.value, const MotionState());
    });

    test('Bluetooth off: no connect', () async {
      await const DeviceStore().add(_pod);
      link.ready = BleReadiness.off;
      sensors.acquire('test');
      await _settle();
      expect(link.connects, isEmpty);
      expect(sensors.state.value.connected, isEmpty);
    });

    test('records a workout: cadence and power while moving', () async {
      await const DeviceStore().add(_cadence);
      link.gatt['CAD'] = {
        MotionUuids.cyclingSpeedCadenceService,
        MotionUuids.cyclingPowerService,
      };
      var moving = true;
      sensors.acquire('test');
      await _settle();
      sensors.beginRecording(isActive: () => moving);
      link.send('CAD', MotionUuids.cscMeasurement, csc(crank: (10, 0)));
      await _settle();
      now = now.add(const Duration(seconds: 1));
      link.send('CAD', MotionUuids.cscMeasurement, csc(crank: (12, 1536)));
      link.send('CAD', MotionUuids.cyclingPowerMeasurement,
          [..._le16(0), ..._le16(250)]);
      await _settle();
      now = now.add(const Duration(seconds: 1));
      await _settle();
      moving = false;
      now = now.add(const Duration(seconds: 1));
      link.send('CAD', MotionUuids.cyclingPowerMeasurement,
          [..._le16(0), ..._le16(900)]);
      await _settle();
      now = now.add(const Duration(seconds: 1));
      await _settle();
      final summary = sensors.endRecording()!;
      expect(summary.avgCadence, 80);
      expect(summary.cadenceUnit, 'rpm');
      expect(summary.avgPower, 250);
      expect(summary.maxPower, 250);
      expect(sensors.endRecording(), isNull);
    });

    test('the wheel size is kept with the sensor', () async {
      await const DeviceStore().add(_cadence);
      await const DeviceStore().add(_speed);
      await const DeviceStore().update(_cadence.withWheel(2290));
      final saved = await const DeviceStore().load();
      // Still in the order they were added.
      expect([for (final d in saved) d.id], ['CAD', 'SPD']);
      expect(saved.first.wheelMm, 2290);
      expect(saved.last.wheelMm, 2000);
    });
  });

  group('screens', () {
    late FakeMotionLink link;
    late FitnessVault vault;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      link = FakeMotionLink();
      vault = testVault();
    });

    Widget app(String language, Widget home) => ProviderScope(
          overrides: [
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
            home: home,
          ),
        );

    Future<void> pumpFor(WidgetTester tester, [int ms = 100]) async {
      await tester.runAsync(
          () => Future<void>.delayed(Duration(milliseconds: ms)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
    }

    for (final language in ['en', 'he']) {
      testWidgets(
          'one Add button finds a bike sensor, shows it live, sets the '
          'wheel ($language)', (tester) async {
        await usePhoneScreen(tester);
        link.gatt['CAD'] = {MotionUuids.cyclingSpeedCadenceService};
        final motion = MotionSensors(
          link: link,
          retryAfter: const Duration(milliseconds: 30),
          sampleEvery: const Duration(milliseconds: 20),
        );
        await tester.pumpWidget(app(
          language,
          DevicesPage(
            monitor: HeartRateMonitor(link: link),
            motion: motion,
            link: link,
          ),
        ));
        await pumpFor(tester);
        final l = lookupAppL10n(Locale(language));
        expect(find.text(l.devicesEmpty), findsOneWidget);

        final add = find.widgetWithText(FilledButton, l.devicesAdd);
        expectTappableOnScreen(tester, add);
        await tester.tap(add);
        await pumpFor(tester);
        expect(find.text(l.devicesLookingAll), findsOneWidget);
        link.adverts.add(BleSighting(
          id: 'CAD',
          name: 'Cadence 2',
          rssi: -60,
          services: [MotionUuids.cyclingSpeedCadenceService],
        ));
        link.adverts.add(BleSighting(
          id: 'POD',
          name: 'Stryd',
          rssi: -70,
          services: [MotionUuids.runningSpeedCadenceService],
        ));
        await pumpFor(tester);
        // Each one says what it is.
        expect(find.text(l.devicesBikeSensor), findsOneWidget);
        expect(find.text(l.devicesFootPod), findsOneWidget);
        final found = find.text('Cadence 2');
        expectTappableOnScreen(tester, found);
        await tester.tap(found);
        await pumpFor(tester, 150);
        expect((await const DeviceStore().load()).single.kind,
            DeviceKind.bikeSensor);

        await tester.runAsync(() async {
          link.send('CAD', MotionUuids.cscMeasurement, csc(crank: (10, 0)));
          await Future<void>.delayed(const Duration(milliseconds: 1100));
          link.send(
              'CAD', MotionUuids.cscMeasurement, csc(crank: (12, 1024)));
        });
        await pumpFor(tester);
        expect(find.textContaining(l.devicesConnected), findsOneWidget);
        expect(find.textContaining(RegExp(r'1\d\d')), findsWidgets);

        // The wheel size: tap the sensor.
        final tile = find.byKey(const ValueKey('device_CAD'));
        expectTappableOnScreen(tester, tile);
        await tester.tap(find.text('Cadence 2'));
        await pumpFor(tester);
        expect(find.text(l.devicesWheelSize), findsOneWidget);
        await tester.enterText(find.byType(TextField), '2290');
        final save = find.widgetWithText(FilledButton, l.save);
        expectTappableOnScreen(tester, save);
        await tester.tap(save);
        await pumpFor(tester);
        expect((await const DeviceStore().load()).single.wheelMm, 2290);
        expect(find.textContaining('2290 mm'), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
        await pumpFor(tester);
      });

      testWidgets(
          'adding a measurement: weigh in with the scale, pulse from the '
          'strap ($language)', (tester) async {
        await usePhoneScreen(tester);
        await const DeviceStore().add(const SavedDevice(
            id: 'SC:01', name: '', kind: DeviceKind.okokScale));
        await const DeviceStore().add(const SavedDevice(
            id: 'HR', name: 'Polar H10', kind: DeviceKind.heartRate));
        link.gatt['HR'] = {BleUuids.heartRateService};
        final monitor = HeartRateMonitor(
            link: link, retryAfter: const Duration(milliseconds: 30));
        final l = lookupAppL10n(Locale(language));

        await tester.pumpWidget(app(
          language,
          Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: TextButton(
                  onPressed: () => showModalBottomSheet<List<String>>(
                    context: context,
                    isScrollControlled: true,
                    backgroundColor: Colors.transparent,
                    builder: (_) => ManualIngestionBottomSheet(
                      vault: vault,
                      link: link,
                      heartRate: monitor,
                    ),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ));
        await pumpFor(tester);
        await tester.tap(find.text('open'));
        await pumpFor(tester);
        await tester.tap(find.text(l.healthMetrics));
        await pumpFor(tester);

        final weigh = find.byKey(const ValueKey('weigh_in_SC:01'));
        expectTappableOnScreen(tester, weigh);
        expect(find.text(l.devicesWeighInWith(l.devicesUnnamedScale)),
            findsOneWidget);
        await tester.tap(weigh);
        await pumpFor(tester);
        expect(find.text(l.devicesStepOnScale), findsOneWidget);
        // An OKOK "V20" frame: 46.55 kg, final.
        final frame = List<int>.filled(19, 0);
        frame[6] = 0x05;
        frame[8] = 4655 >> 8;
        frame[9] = 4655 & 0xFF;
        var x = 0x20;
        for (var i = 0; i < 12; i++) {
          x ^= frame[i];
        }
        frame[12] = x;
        link.adverts.add(BleSighting(
          id: 'SC:01',
          name: '',
          manufacturerData: {0x20CA: Uint8List.fromList(frame)},
        ));
        await pumpFor(tester);
        final use = find.widgetWithText(FilledButton, l.devicesUseValues);
        expectTappableOnScreen(tester, use);
        await tester.tap(use);
        await pumpFor(tester);
        // Back on the form, the weight is filled in, not saved yet.
        expect(find.widgetWithText(TextField, '46.55'), findsOneWidget);
        expect(await tester.runAsync(vault.fetchDailyMetrics), isEmpty);

        final pulse = find.byKey(const ValueKey('measure_pulse'));
        await tester.dragUntilVisible(
          pulse,
          find.ancestor(of: weigh, matching: find.byType(ListView)),
          const Offset(0, -120),
        );
        await pumpFor(tester);
        expectTappableOnScreen(tester, pulse);
        await tester.tap(pulse);
        await pumpFor(tester, 150);
        // Taken once a second: one second at 60, one at 64.
        await tester.runAsync(() async =>
            link.send('HR', BleUuids.heartRateMeasurement, [0x00, 60]));
        await pumpFor(tester);
        await tester.runAsync(() async =>
            link.send('HR', BleUuids.heartRateMeasurement, [0x00, 64]));
        await pumpFor(tester);
        final usePulse = find.widgetWithText(
            FilledButton, l.devicesUsePulseValue(ltr(l.devicesBpm(62))));
        expectTappableOnScreen(tester, usePulse);
        await tester.tap(usePulse);
        await pumpFor(tester);
        expect(find.widgetWithText(TextField, '62'), findsOneWidget);

        await tester.tap(find.text(l.encryptVaultData));
        await pumpFor(tester, 200);
        final today = FitnessVault.dateKeyOf(DateTime.now());
        final metrics = (await tester.runAsync(vault.fetchDailyMetrics))!
            .singleWhere((d) => d['date_key'] == today)['metrics'] as Map;
        expect(metrics['weight_kg'], 46.55);
        expect(metrics['resting_hr_bpm_avg'], 62);

        await tester.pumpWidget(const SizedBox());
        await pumpFor(tester);
      });
    }

    for (final language in ['en', 'he']) {
      testWidgets(
          'the workout screen shows the sensors before the start '
          '($language)', (tester) async {
        await usePhoneScreen(tester);
        final l = lookupAppL10n(Locale(language));
        final monitor = HeartRateMonitor(link: link);
        final motion = MotionSensors(
          link: link,
          retryAfter: const Duration(milliseconds: 30),
          sampleEvery: const Duration(milliseconds: 20),
        );
        await tester.pumpWidget(app(
          language,
          GpsWorkoutPage(heartRate: monitor, motion: motion),
        ));
        await pumpFor(tester);
        final tile = find.byKey(const ValueKey('workout_sensors'));
        await tester.ensureVisible(tile);
        await tester.pump();
        expectTappableOnScreen(tester, tile);
        // Nothing added yet: the tile is the way to add one.
        expect(find.text(l.devicesSensorsNone), findsOneWidget);

        await tester.runAsync(() => const DeviceStore().add(_pod));
        link.gatt['POD'] = {MotionUuids.runningSpeedCadenceService};
        motion.refresh();
        await pumpFor(tester);
        await tester.runAsync(() async {
          link.send(
              'POD', MotionUuids.rscMeasurement, [0x04, ..._le16(768), 88]);
        });
        await pumpFor(tester);
        expect(find.textContaining(l.devicesSpm(176)), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
        await pumpFor(tester);
      });
    }

    testWidgets('adding a measurement with no device: the way to add one',
        (tester) async {
      await usePhoneScreen(tester);
      final l = lookupAppL10n(const Locale('en'));
      await tester.pumpWidget(app(
        'en',
        Scaffold(
          body: ManualIngestionBottomSheet(vault: vault, link: link),
        ),
      ));
      await pumpFor(tester);
      await tester.tap(find.text(l.healthMetrics));
      await pumpFor(tester);
      expectTappableOnScreen(
          tester, find.byKey(const ValueKey('use_bluetooth_device')));
      await tester.pumpWidget(const SizedBox());
      await pumpFor(tester);
    });
  });
}
