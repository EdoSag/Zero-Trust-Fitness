import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zero_trust_core/zero_trust_core.dart';
import 'package:zerotrust_fitness/app/vault_providers.dart';
import 'package:zerotrust_fitness/core/storage/fitness_vault.dart';
import 'package:zerotrust_fitness/features/devices/body_composition.dart';
import 'package:zerotrust_fitness/features/devices/device_store.dart';
import 'package:zerotrust_fitness/features/devices/heart_rate_monitor.dart';
import 'package:zerotrust_fitness/l10n/l10n.dart';
import 'package:zerotrust_fitness/main.dart' show fitnessAppConfig;
import 'package:zerotrust_fitness/pages/body_profile_page.dart';
import 'package:zerotrust_fitness/pages/devices_page.dart';

import 'bluetooth_scale_test.dart' show FakeScaleLink, okok, v20;
import 'phone_layout.dart';
import 'support.dart';

void main() {
  final now = DateTime(2026, 12, 8);
  const man = BodyProfile(heightCm: 180, birthYear: 1990, sex: BodySex.male);
  const woman =
      BodyProfile(heightCm: 165, birthYear: 1996, sex: BodySex.female);

  group('estimates', () {
    test('BMI needs only a height', () {
      expect(bmiOf(80, 180), closeTo(24.69, 0.01));
      expect(bmiOf(80, null), isNull);
      expect(bmiOf(80, 20), isNull);
      final e = estimateBody(
        weightKg: 80,
        impedanceOhm: 500,
        profile: const BodyProfile(heightCm: 180),
        now: now,
      );
      expect(e.bmi, closeTo(24.69, 0.01));
      expect(e.hasComposition, isFalse);
    });

    test('a man: fat, water, muscle and resting energy', () {
      final e = estimateBody(
          weightKg: 80, impedanceOhm: 500, profile: man, now: now);
      // FFM = -10.678 + 0.262*80 + 0.652*64.8 + 0.015*500 = 60.03 kg.
      expect(e.bodyFatPct, closeTo(24.96, 0.01));
      // TBW = 1.203 + 0.449*64.8 + 0.176*80 = 44.38 L.
      expect(e.waterPct, closeTo(55.47, 0.01));
      // SMM = 0.401*64.8 + 3.825 - 0.071*36 + 5.102.
      expect(e.muscleKg, closeTo(32.36, 0.01));
      expect(e.restingKcal, closeTo(1666.7, 0.1));
    });

    test('a woman uses the women\'s equations', () {
      final e = estimateBody(
          weightKg: 60, impedanceOhm: 600, profile: woman, now: now);
      // FFM = -9.529 + 0.168*60 + 0.696*45.375 + 0.016*600 = 41.73 kg.
      expect(e.bodyFatPct, closeTo(30.45, 0.01));
      expect(e.waterPct, closeTo(51.58, 0.01));
      expect(e.muscleKg, closeTo(21.17, 0.01));
    });

    test('no guess without a usable reading or profile', () {
      for (final (z, p) in [
        (null, man), // Scale sent no impedance.
        (0.0, man),
        (90.0, man), // Not a person barefoot.
        (5000.0, man),
        (500.0, const BodyProfile(heightCm: 180, sex: BodySex.male)),
        (500.0, const BodyProfile(heightCm: 180, birthYear: 1990)),
        (500.0, man.copyWith(birthYear: 2015)), // A child.
      ]) {
        final e = estimateBody(
            weightKg: 80, impedanceOhm: z, profile: p, now: now);
        expect(e.hasComposition, isFalse, reason: '$z $p');
        expect(e.waterPct, isNull);
        expect(e.bmi, isNotNull);
      }
    });

    test('a body fat number out of the human range shows nothing', () {
      // A light weight with a very low resistance: FFM above the weight.
      final e = estimateBody(
          weightKg: 40, impedanceOhm: 200, profile: man, now: now);
      expect(e.hasComposition, isFalse);
      expect(e.muscleKg, isNull);
    });
  });

  test('the profile is kept in the vault', () async {
    final vault = testVault();
    expect(await vault.fetchBodyProfile(), const BodyProfile());
    await vault.saveBodyProfile(man);
    expect(await vault.fetchBodyProfile(), man);
    // Clearing activity data keeps settings such as the profile.
    await vault.clearActivityData();
    expect(await vault.fetchBodyProfile(), man);
    // Clearing a field takes it away; it doesn't come back from before.
    await vault.saveBodyProfile(const BodyProfile(heightCm: 175));
    expect(await vault.fetchBodyProfile(), const BodyProfile(heightCm: 175));
  });

  Widget app(Widget home, FitnessVault vault, String language) =>
      ProviderScope(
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
          home: home,
        ),
      );

  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
  }

  for (final language in ['en', 'he']) {
    testWidgets('body profile: fill in and save ($language)', (tester) async {
      await usePhoneScreen(tester);
      final vault = testVault();
      await tester.pumpWidget(app(const BodyProfilePage(), vault, language));
      await settle(tester);
      final l = lookupAppL10n(Locale(language));

      final height = find.byKey(const Key('body_profile_height'));
      final year = find.byKey(const Key('body_profile_birth_year'));
      expectTappableOnScreen(tester, height);
      expectTappableOnScreen(tester, year);
      await tester.enterText(height, '20');
      await tester.pump();
      expect(find.text(l.bodyProfileHeightInvalid), findsOneWidget);
      final save = find.widgetWithText(FilledButton, l.save);
      expect(tester.widget<FilledButton>(save).onPressed, isNull);

      await tester.enterText(height, '180');
      await tester.enterText(year, '1990');
      await tester.tap(find.text(l.bodyProfileMale));
      await tester.pump();
      expect(find.text(l.bodyProfileHeightInvalid), findsNothing);
      expectTappableOnScreen(tester, save);
      await tester.tap(save);
      await settle(tester);
      expect(await tester.runAsync(vault.fetchBodyProfile), man);
    });

    testWidgets('weigh-in shows and saves BMI and body composition ($language)',
        (tester) async {
      await usePhoneScreen(tester);
      SharedPreferences.setMockInitialValues({});
      final link = FakeScaleLink();
      final vault = testVault();
      await tester.runAsync(() async {
        await vault.saveBodyProfile(man);
        await const DeviceStore().add(const SavedDevice(
          id: 'SC:01',
          name: '',
          kind: DeviceKind.okokScale,
        ));
      });
      await tester.pumpWidget(app(
        DevicesPage(monitor: HeartRateMonitor(link: link), link: link),
        vault,
        language,
      ));
      await settle(tester);
      final l = lookupAppL10n(Locale(language));

      await tester.tap(find.text(l.devicesTapToWeighIn));
      await settle(tester);
      // The final weight first, then a frame with the feet measured, then
      // one without it again: the measured value stays.
      link.adverts.add(okok(v20(raw: 8000)));
      await settle(tester);
      expect(find.textContaining(l.devicesStandBarefoot), findsOneWidget);
      link.adverts.add(okok(v20(raw: 8000, impedance: 5000)));
      await settle(tester);
      link.adverts.add(okok(v20(raw: 8000)));
      await settle(tester);

      final e = estimateBody(
          weightKg: 80, impedanceOhm: 500, profile: man, now: DateTime.now());
      expect(find.textContaining(l.devicesEstimatesNote), findsOneWidget);
      for (final label in [
        l.bmi,
        l.bodyFat,
        l.bodyWater,
        l.muscleMass,
        l.restingEnergy,
      ]) {
        expectTappableOnScreen(
            tester, find.byKey(ValueKey('weigh_in_$label')));
      }
      expect(find.textContaining(e.bodyFatPct!.toStringAsFixed(1)),
          findsOneWidget);

      final save = find.widgetWithText(FilledButton, l.devicesSaveWeight);
      expectTappableOnScreen(tester, save);
      await tester.tap(save);
      await settle(tester);

      final today = FitnessVault.dateKeyOf(DateTime.now());
      final metrics = (await tester.runAsync(vault.fetchDailyMetrics))!
          .singleWhere((d) => d['date_key'] == today)['metrics'] as Map;
      expect(metrics['weight_kg'], 80);
      expect(metrics['bmi'], 24.7);
      expect(metrics['body_fat_pct'],
          double.parse(e.bodyFatPct!.toStringAsFixed(1)));
      expect(metrics['body_water_pct'],
          double.parse(e.waterPct!.toStringAsFixed(1)));
      expect(metrics['muscle_mass_kg'],
          double.parse(e.muscleKg!.toStringAsFixed(1)));
      expect(metrics['bmr_kcal'], e.restingKcal!.round());

      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    });
  }

  testWidgets('weigh-in without a profile offers to add one', (tester) async {
    await usePhoneScreen(tester);
    SharedPreferences.setMockInitialValues({});
    final link = FakeScaleLink();
    final vault = testVault();
    await tester.runAsync(() => const DeviceStore().add(const SavedDevice(
          id: 'SC:01',
          name: '',
          kind: DeviceKind.okokScale,
        )));
    await tester.pumpWidget(app(
      DevicesPage(monitor: HeartRateMonitor(link: link), link: link),
      vault,
      'en',
    ));
    await settle(tester);
    final l = lookupAppL10n(const Locale('en'));
    await tester.tap(find.text(l.devicesTapToWeighIn));
    await settle(tester);
    link.adverts.add(okok(v20(raw: 8000, impedance: 5000)));
    await settle(tester);
    expect(find.byKey(ValueKey('weigh_in_${l.bodyFat}')), findsNothing);
    final add = find.text(l.devicesAddBodyProfile);
    expectTappableOnScreen(tester, add);
    await tester.tap(add);
    await settle(tester);
    expect(find.byType(BodyProfilePage), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
  });
}
