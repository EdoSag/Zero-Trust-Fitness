import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zero_trust_core/zero_trust_core.dart';
import 'package:zerotrust_fitness/app/vault_providers.dart';
import 'package:zerotrust_fitness/core/storage/fitness_vault.dart';
import 'package:zerotrust_fitness/features/devices/ble_link.dart';
import 'package:zerotrust_fitness/features/devices/ble_parsers.dart';
import 'package:zerotrust_fitness/features/devices/device_store.dart';
import 'package:zerotrust_fitness/features/devices/heart_rate_monitor.dart';
import 'package:zerotrust_fitness/features/devices/motion_sensors.dart';
import 'package:zerotrust_fitness/features/devices/scale_parsers.dart';
import 'package:zerotrust_fitness/features/devices/scale_reader.dart';
import 'package:zerotrust_fitness/l10n/l10n.dart';
import 'package:zerotrust_fitness/main.dart' show fitnessAppConfig;
import 'package:zerotrust_fitness/pages/devices_page.dart';

import 'phone_layout.dart';
import 'support.dart';

/// An OKOK "V20" frame: 19 bytes, weight at 8-9, impedance at 10-11,
/// flags at 6, checksum at 12.
List<int> v20({
  required int raw,
  bool stable = true,
  bool hundredths = true,
  int impedance = 0,
}) {
  final v = List<int>.filled(19, 0);
  v[6] = (stable ? 0x01 : 0) | (hundredths ? 0x04 : 0);
  v[8] = raw >> 8;
  v[9] = raw & 0xFF;
  v[10] = impedance >> 8;
  v[11] = impedance & 0xFF;
  var x = 0x20;
  for (var i = 0; i < 12; i++) {
    x ^= v[i];
  }
  v[12] = x;
  return v;
}

/// An OKOK "V11" frame: 23 bytes, weight at 3-4, properties at 9,
/// checksum at 16.
List<int> v11({required int raw, required int props}) {
  final v = List<int>.filled(23, 0);
  v[3] = raw >> 8;
  v[4] = raw & 0xFF;
  v[9] = props;
  var x = 0xCA ^ 0x11;
  for (var i = 0; i < 16; i++) {
    x ^= v[i];
  }
  v[16] = x;
  return v;
}

BleSighting okok(List<int> frame, {String id = 'SC:01', String name = ''}) =>
    BleSighting(
      id: id,
      name: name,
      rssi: -50,
      manufacturerData: {0x20CA: Uint8List.fromList(frame)},
    );

class FakeScaleLink implements BleLink {
  BleReadiness ready = BleReadiness.ready;
  final adverts = StreamController<BleSighting>.broadcast();
  final connection_ = StreamController<bool>.broadcast();
  final values = <String, StreamController<List<int>>>{};
  final indicated = <String>[];
  final connects = <String>[];
  final disconnects = <String>[];
  Set<String> gatt = {};
  bool reachable = true;

  StreamController<List<int>> _of(String characteristic) => values.putIfAbsent(
      characteristic, () => StreamController<List<int>>.broadcast());

  void indicate(String characteristic, List<int> v) =>
      _of(characteristic).add(v);

  @override
  Future<BleReadiness> readiness({bool ask = false}) async => ready;

  @override
  Stream<BleSighting> scan({List<String> services = const []}) =>
      adverts.stream;

  @override
  Future<void> connect(String id) async {
    connects.add(id);
    if (!reachable) throw StateError('asleep');
  }

  @override
  Future<void> disconnect(String id) async => disconnects.add(id);

  @override
  Stream<bool> connection(String id) => connection_.stream;

  @override
  Future<Set<String>> services(String id) async => gatt;

  @override
  Future<Stream<List<int>>> subscribe(
      String id, String service, String characteristic,
      {bool indicate = false}) async {
    if (indicate) indicated.add(characteristic);
    return _of(characteristic).stream;
  }

  @override
  Future<List<int>> read(
          String id, String service, String characteristic) async =>
      const [];
}

Future<void> _settle() => Future<void>.delayed(const Duration(milliseconds: 20));

void main() {
  group('OKOK broadcast', () {
    test('V20: weight in hundredths, impedance, final flag', () {
      final r = parseOkokAdvert({0x20CA: v20(raw: 4655, impedance: 5123)})!;
      expect(r.weightKg, closeTo(46.55, 1e-9));
      expect(r.stable, isTrue);
      expect(r.impedanceOhm, closeTo(512.3, 1e-9));
    });

    test('V20: tenths, still settling, no impedance', () {
      final r = parseOkokAdvert(
          {0x20CA: v20(raw: 724, hundredths: false, stable: false)})!;
      expect(r.weightKg, closeTo(72.4, 1e-9));
      expect(r.stable, isFalse);
      expect(r.impedanceOhm, isNull);
    });

    test('V20: a bad checksum or a wrong length is ignored', () {
      final bad = v20(raw: 4655)..[12] ^= 0xFF;
      expect(parseOkokAdvert({0x20CA: bad}), isNull);
      expect(parseOkokAdvert({0x20CA: v20(raw: 4655).sublist(0, 18)}), isNull);
    });

    test('V11: kilograms, jin, pounds, and stone with pounds', () {
      // Resolution bits 1-2: 0 = tenths, 2 = hundredths. Unit bits 3-4.
      expect(parseOkokAdvert({0x11CA: v11(raw: 805, props: 0)})!.weightKg,
          closeTo(80.5, 1e-9));
      expect(
          parseOkokAdvert({0x11CA: v11(raw: 8050, props: 2 << 1)})!.weightKg,
          closeTo(80.5, 1e-9));
      expect(
          parseOkokAdvert({0x11CA: v11(raw: 1610, props: 1 << 3)})!.weightKg,
          closeTo(80.5, 1e-9)); // 161.0 jin
      expect(
          parseOkokAdvert({0x11CA: v11(raw: 1775, props: 2 << 3)})!.weightKg,
          closeTo(177.5 * kgPerLb, 1e-9));
      // 12 st 9.5 lb
      expect(
          parseOkokAdvert({0x11CA: v11(raw: (12 << 8) | 95, props: 3 << 3)})!
              .weightKg,
          closeTo((12 * 14 + 9.5) * kgPerLb, 1e-9));
      final bad = v11(raw: 805, props: 0)..[16] ^= 1;
      expect(parseOkokAdvert({0x11CA: bad}), isNull);
    });

    test('VF0: weight only, low byte first', () {
      expect(parseOkokAdvert({0xF0FF: [0, 0, 0x2C, 0x03]})!.weightKg,
          closeTo(81.2, 1e-9));
    });

    test('C0: any company id ending in C0', () {
      final v = List<int>.filled(13, 0);
      v[0] = 0x1C; // 7250 -> 72.50 kg with hundredths
      v[1] = 0x52;
      v[2] = 0x13; // 5000 -> 500.0 ohm
      v[3] = 0x88;
      v[6] = 0x01 | (2 << 1);
      final r = parseOkokAdvert({0xA1C0: v})!;
      expect(r.weightKg, closeTo(72.5, 1e-9));
      expect(r.stable, isTrue);
      expect(r.impedanceOhm, closeTo(500, 1e-9));
      v[6] = 2 << 1;
      expect(parseOkokAdvert({0xA1C0: v})!.stable, isFalse);
    });

    test('an empty scale or other makers give nothing', () {
      expect(parseOkokAdvert({0x20CA: v20(raw: 0)}), isNull);
      expect(parseOkokAdvert({0x004C: List<int>.filled(19, 1)}), isNull);
      expect(parseOkokAdvert(const {}), isNull);
    });

    test('recognised by data or by name', () {
      expect(scaleKindOf(okok(v20(raw: 4655))), DeviceKind.okokScale);
      expect(scaleKindOf(const BleSighting(id: 'x', name: 'Chipsea-BLE')),
          DeviceKind.okokScale);
      expect(scaleKindOf(const BleSighting(id: 'x', name: 'Yoda1')),
          DeviceKind.okokScale);
      expect(
          scaleKindOf(BleSighting(
              id: 'x', name: 'MI', services: [ScaleUuids.weightScaleService])),
          DeviceKind.scale);
      expect(scaleKindOf(const BleSighting(id: 'x', name: 'Headphones')),
          isNull);
    });
  });

  group('standard profiles', () {
    test('weight in kilograms: 0.005 kg steps', () {
      // 14000 * 0.005 = 70.0 kg
      final r = parseWeightMeasurement([0x00, 0xB0, 0x36])!;
      expect(r.weightKg, closeTo(70.0, 1e-9));
      expect(r.bmi, isNull);
    });

    test('weight in pounds, with time, user and BMI', () {
      // 15432 * 0.01 lb; BMI 23.4 after 7 time bytes and a user byte.
      final r = parseWeightMeasurement([
        0x0F, 0x48, 0x3C, //
        0xEA, 0x07, 12, 3, 7, 0, 0, //
        1, //
        0xEA, 0x00, 0xD6, 0x06,
      ])!;
      expect(r.weightKg, closeTo(154.32 * kgPerLb, 1e-9));
      expect(r.bmi, closeTo(23.4, 1e-9));
    });

    test('an unsuccessful measurement gives nothing', () {
      expect(parseWeightMeasurement([0x00, 0xFF, 0xFF]), isNull);
      expect(parseWeightMeasurement([0x00, 0x01]), isNull);
    });

    test('body composition: fat, impedance and weight past skipped fields',
        () {
      // Flags: muscle % (0x10), impedance (0x200), weight (0x400).
      final b = parseBodyComposition([
        0x10, 0x06, //
        0xD2, 0x00, // 21.0 %
        0x90, 0x01, // muscle %: skipped
        0x88, 0x13, // 500.0 ohm
        0xB0, 0x36, // 70.0 kg
      ])!;
      expect(b.bodyFatPct, closeTo(21.0, 1e-9));
      expect(b.impedanceOhm, closeTo(500, 1e-9));
      expect(b.weightKg, closeTo(70.0, 1e-9));
      expect(parseBodyComposition([0x00, 0x00, 0xFF, 0xFF]), isNull);
    });
  });

  group('ScaleReader', () {
    late FakeScaleLink link;
    setUp(() => link = FakeScaleLink());

    test('an OKOK scale is read from its broadcasts, never connected',
        () async {
      const scale =
          SavedDevice(id: 'SC:01', name: '', kind: DeviceKind.okokScale);
      final got = <ScaleReading>[];
      final sub = ScaleReader(link: link).weigh(scale).listen(got.add);
      await _settle();
      link.adverts.add(okok(v20(raw: 4600, stable: false)));
      link.adverts.add(okok(v20(raw: 9999), id: 'OTHER')); // A neighbour's.
      link.adverts.add(okok(v20(raw: 4655)));
      await _settle();
      expect([for (final r in got) r.weightKg], [46.0, 46.55]);
      expect(got.last.stable, isTrue);
      expect(link.connects, isEmpty);
      await sub.cancel();
    });

    test('a standard scale: connects, takes indications, joins body fat',
        () async {
      const scale = SavedDevice(id: 'SC:02', name: 'S', kind: DeviceKind.scale);
      link.gatt = {
        ScaleUuids.weightScaleService,
        ScaleUuids.bodyCompositionService,
      };
      final got = <ScaleReading>[];
      final sub = ScaleReader(link: link).weigh(scale).listen(got.add);
      await _settle();
      expect(link.connects, ['SC:02']);
      expect(link.indicated, containsAll([
        ScaleUuids.weightMeasurement,
        ScaleUuids.bodyCompositionMeasurement,
      ]));
      link.indicate(ScaleUuids.weightMeasurement, [0x00, 0xB0, 0x36]);
      link.indicate(
          ScaleUuids.bodyCompositionMeasurement, [0x00, 0x00, 0xD2, 0x00]);
      await _settle();
      expect(got.last.weightKg, closeTo(70.0, 1e-9));
      expect(got.last.bodyFatPct, closeTo(21.0, 1e-9));
      await sub.cancel();
      expect(link.disconnects, ['SC:02']);
    });

    test('body fat that arrives before the weight is kept; newest wins',
        () async {
      const scale = SavedDevice(id: 'SC:02', name: 'S', kind: DeviceKind.scale);
      link.gatt = {
        ScaleUuids.weightScaleService,
        ScaleUuids.bodyCompositionService,
      };
      final got = <ScaleReading>[];
      final sub = ScaleReader(link: link).weigh(scale).listen(got.add);
      await _settle();
      // Body fat 21.0 % first, with no weight in it: nothing to show yet.
      link.indicate(
          ScaleUuids.bodyCompositionMeasurement, [0x00, 0x00, 0xD2, 0x00]);
      await _settle();
      expect(got, isEmpty);
      link.indicate(ScaleUuids.weightMeasurement, [0x00, 0xB0, 0x36]);
      await _settle();
      expect(got.last.weightKg, closeTo(70.0, 1e-9));
      expect(got.last.bodyFatPct, closeTo(21.0, 1e-9));
      // A later indication with its own weight (71.0 kg) and fat (22.0 %).
      link.indicate(ScaleUuids.bodyCompositionMeasurement,
          [0x00, 0x04, 0xDC, 0x00, 0x78, 0x37]);
      await _settle();
      expect(got.last.weightKg, closeTo(71.0, 1e-9));
      expect(got.last.bodyFatPct, closeTo(22.0, 1e-9));
      await sub.cancel();
    });

    test('a sleeping standard scale is connected once it shows up', () async {
      const scale = SavedDevice(id: 'SC:02', name: 'S', kind: DeviceKind.scale);
      link.gatt = {ScaleUuids.weightScaleService};
      link.reachable = false;
      final got = <ScaleReading>[];
      final sub = ScaleReader(link: link).weigh(scale).listen(got.add);
      await _settle();
      link.reachable = true;
      link.adverts.add(const BleSighting(id: 'SC:02', name: 'S'));
      await _settle();
      expect(link.connects.length, 2);
      link.indicate(ScaleUuids.weightMeasurement, [0x00, 0xB0, 0x36]);
      await _settle();
      expect(got.single.weightKg, closeTo(70.0, 1e-9));
      await sub.cancel();
    });
  });

  group('Devices page: scales', () {
    late FakeScaleLink link;
    late FitnessVault vault;
    String? clipboard;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      link = FakeScaleLink();
      vault = testVault();
      clipboard = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard = (call.arguments as Map)['text'] as String?;
        }
        return null;
      });
    });

    Widget page(String language) => ProviderScope(
          overrides: [
            openFitnessVaultProvider.overrideWithValue(vault),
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
              monitor: HeartRateMonitor(link: link),
              motion: MotionSensors(link: link),
              link: link,
            ),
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
      testWidgets('add an OKOK scale, weigh in, save to today ($language)',
          (tester) async {
        await usePhoneScreen(tester);
        await tester.pumpWidget(page(language));
        await pumpFor(tester);
        final l = lookupAppL10n(Locale(language));

        final add = find.widgetWithText(FilledButton, l.devicesAdd);
        await tester.ensureVisible(add);
        await tester.pump();
        expectTappableOnScreen(tester, add);
        await tester.tap(add);
        await pumpFor(tester);
        expect(find.text(l.devicesLookingAll), findsOneWidget);

        link.adverts.add(const BleSighting(id: 'TV', name: 'Living room TV'));
        link.adverts.add(okok(v20(raw: 4655)));
        await pumpFor(tester);
        // Only the scale is offered; the TV is not.
        expect(find.text('Living room TV'), findsNothing);
        final found = find.text(l.devicesUnnamedDevice);
        expectTappableOnScreen(tester, found);
        await tester.tap(found);
        await pumpFor(tester);
        expect((await const DeviceStore().load()).single.kind,
            DeviceKind.okokScale);

        final tile = find.text(l.devicesTapToWeighIn);
        expectTappableOnScreen(tester, tile);
        await tester.tap(tile);
        await pumpFor(tester);
        expect(find.text(l.devicesStepOnScale), findsOneWidget);
        final save = find.widgetWithText(FilledButton, l.devicesSaveWeight);
        expectTappableOnScreen(tester, save);
        expect(tester.widget<FilledButton>(save).onPressed, isNull);

        // Still settling: shown, but not yet saveable.
        link.adverts.add(okok(v20(raw: 4600, stable: false)));
        await pumpFor(tester);
        expect(find.textContaining('46.00 kg'), findsOneWidget);
        expect(find.text(l.devicesWeightSettling), findsOneWidget);
        expect(tester.widget<FilledButton>(save).onPressed, isNull);

        link.adverts.add(okok(v20(raw: 4655)));
        await pumpFor(tester);
        expect(find.textContaining('46.55 kg'), findsOneWidget);
        await tester.tap(save);
        await pumpFor(tester);

        final today = FitnessVault.dateKeyOf(DateTime.now());
        final metrics = (await tester.runAsync(vault.fetchDailyMetrics))!
            .singleWhere((d) => d['date_key'] == today)['metrics'] as Map;
        expect(metrics['weight_kg'], 46.55);
        expect(find.textContaining('46.55 kg'), findsOneWidget); // Snackbar.

        await tester.pumpWidget(const SizedBox());
        await pumpFor(tester);
      });
    }

    testWidgets('an unknown device shows what it sends, to copy',
        (tester) async {
      await usePhoneScreen(tester);
      await tester.pumpWidget(page('en'));
      await pumpFor(tester);
      final l = lookupAppL10n(const Locale('en'));
      final add = find.widgetWithText(FilledButton, l.devicesAdd);
      await tester.ensureVisible(add);
      await tester.tap(add);
      await pumpFor(tester);
      link.adverts.add(BleSighting(
        id: 'AA:BB:CC',
        name: 'Mystery',
        manufacturerData: {
          0x1234: Uint8List.fromList([0x01, 0xAB]),
        },
      ));
      await pumpFor(tester);
      expect(find.text('Mystery'), findsNothing);
      await tester.tap(find.text(l.devicesShowEverything));
      await pumpFor(tester);
      await tester.tap(find.text('Mystery'));
      await pumpFor(tester);
      expect(find.text(l.devicesNotRecognised), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, l.devicesCopyDetails));
      await pumpFor(tester);
      expect(clipboard, contains('Name: Mystery'));
      expect(clipboard, contains('Manufacturer 0x1234 (2 bytes): 01 AB'));
      // The address stays out of what is copied.
      expect(clipboard, isNot(contains('AA:BB:CC')));
      await tester.pumpWidget(const SizedBox());
      await pumpFor(tester);
    });
  });

  test('uuids', () {
    expect(ScaleUuids.weightMeasurement, sigUuid(0x2A9D));
  });
}
