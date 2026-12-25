import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_trust_core/zero_trust_core.dart';
import 'package:zerotrust_fitness/features/challenges/challenge_model.dart';
import 'package:zerotrust_fitness/features/challenges/challenges_data.dart';
import 'package:zerotrust_fitness/features/challenges/challenges_pages.dart';
import 'package:zerotrust_fitness/l10n/l10n.dart';
import 'package:zerotrust_fitness/pages/share_report_page.dart';
import 'package:zt_qr_scan/zt_qr_scan.dart';

import 'phone_layout.dart';
import 'support.dart';

/// A camera view with no camera: the test reads the codes itself.
class _Camera implements ZtScanCamera {
  ZtScanViewRequest? request;

  Widget build(BuildContext context, ZtScanViewRequest r) {
    request = r;
    return const ColoredBox(key: Key('fake-camera'), color: Colors.black);
  }

  void read(String text) => request!.onCode(ZtScannedCode(text));

  @override
  Future<void> pause() async {}

  @override
  Future<bool> hasLight() async => false;

  @override
  Future<void> toggleLight() async {}
}

Widget _app(Widget home) => ProviderScope(
      overrides: [
        challengeProfileProvider.overrideWith(
          (ref) async => const ChallengeProfile(name: 'Alice'),
        ),
      ],
      child: MaterialApp(
        theme: appTheme,
        localizationsDelegates: const [
          AppL10n.delegate,
          ...ZtLanguages.delegates,
        ],
        supportedLocales: ZtLanguages.supported,
        home: home,
      ),
    );

String _invite(String app) {
  final key = ZtBase64.encode(List<int>.filled(32, 7));
  return 'https://zerotrust.bz/join/$app#zt1.$app.'
      '00000000-0000-4000-8000-0000000000c1.$key.'
      '00000000-0000-4000-8000-00000000000a.$key';
}

void main() {
  group('share report (ZtShareOutPage)', () {
    testWidgets('shares the picked metrics once a press, refuses none',
        (tester) async {
      await usePhoneScreen(tester);
      // Tall enough that the list builds every chip and the button at once.
      tester.view.physicalSize = const Size(1080, 4800);
      final calls = <List<String>>[];
      final done = Completer<void>();
      Object? failWith;
      await tester.pumpWidget(_app(ShareReportPage(
        vault: testVault(),
        share: (keys, range) {
          calls.add(keys);
          final fail = failWith;
          return fail == null ? done.future : Future<void>.error(fail);
        },
      )));
      await tester.pumpAndSettle();
      expect(find.text('Generate & Share'), findsOneWidget);
      expect(find.byKey(const Key('zt-share-out-notice')), findsOneWidget);

      // The four metrics picked by default go, in one press at a time;
      // each has its chip, ticked.
      for (final key in [
        'steps',
        'sleep_asleep_min',
        'resting_hr_bpm_avg',
        'weight_kg',
      ]) {
        expect(
          tester.widget<FilterChip>(find.byKey(ValueKey('metric-$key'))).selected,
          isTrue,
          reason: key,
        );
      }
      final button = find.byKey(const Key('zt-share-out'));
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pump();
      expect(calls, hasLength(1));
      expect(calls.single.toSet(),
          {'steps', 'sleep_asleep_min', 'resting_hr_bpm_avg', 'weight_kg'});
      expect(find.text('Generating…'), findsOneWidget);
      await tester.tap(button, warnIfMissed: false);
      await tester.pump();
      expect(calls, hasLength(1));
      done.complete();
      await tester.pumpAndSettle();
      expect(find.text('Generate & Share'), findsOneWidget);

      // A failure says so.
      failWith = StateError('disk full');
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.textContaining('disk full'), findsOneWidget);

      // Nothing picked: refused, nothing made.
      for (final key in [
        'steps',
        'sleep_asleep_min',
        'resting_hr_bpm_avg',
        'weight_kg',
      ]) {
        final chip = find.byKey(ValueKey('metric-$key'));
        await tester.ensureVisible(chip);
        await tester.tap(chip);
        await tester.pump();
      }
      final before = calls.length;
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(calls, hasLength(before));
      expect(find.text('Select at least one metric.'), findsOneWidget);
    });

    testWidgets('going back shares nothing', (tester) async {
      await usePhoneScreen(tester);
      var shared = false;
      await tester.pumpWidget(_app(Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => ShareReportPage(
                vault: testVault(),
                share: (keys, range) async => shared = true,
              ),
            )),
            child: const Text('open'),
          ),
        ),
      )));
      await tester.pumpAndSettle();
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(shared, isFalse);
    });
  });

  group('challenge invite scan (ZtQrScanPage)', () {
    test('takes Zero-Trust invites only', () {
      expect(readChallengeInviteCode(ZtScannedCode(_invite('fitness'))),
          _invite('fitness'));
      expect(
        () => readChallengeInviteCode(
            const ZtScannedCode('https://example.com')),
        throwsFormatException,
      );
    });

    testWidgets('a wrong code keeps scanning; an invite fills the link',
        (tester) async {
      await usePhoneScreen(tester);
      final camera = _Camera();
      await tester.pumpWidget(_app(JoinChallengePage(scanView: camera.build)));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Scan QR code'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('fake-camera')), findsOneWidget);
      expect(find.text('Scan QR code'), findsOneWidget);

      camera.read('https://example.com');
      await tester.pump();
      expect(
        tester.widget<Text>(find.byKey(const Key('zt-qr-scan-hint'))).data,
        "That isn't a challenge invite link.",
      );
      expect(find.byKey(const Key('fake-camera')), findsOneWidget);

      camera.read(_invite('fitness'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('fake-camera')), findsNothing);
      expect(
        tester.widget<TextFormField>(find.byType(TextFormField).first)
            .controller!
            .text,
        _invite('fitness'),
      );
    });
  });
}
