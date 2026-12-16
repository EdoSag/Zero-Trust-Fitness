import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_trust_core/zero_trust_core.dart';
import 'package:zerotrust_fitness/main.dart';

class _CountingVault extends VaultController {
  int touches = 0;
  @override
  VaultState build() => VaultLocked();
  @override
  void touch() => touches++;
}

void main() {
  testWidgets('touches on a pushed screen count as activity', (tester) async {
    final vault = _CountingVault();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          vaultControllerProvider.overrideWith(() => vault),
          ztAppConfigProvider.overrideWithValue(fitnessAppConfig),
          ztPreferencesStoreProvider.overrideWithValue(
            InMemoryPreferencesStore(),
          ),
        ],
        // The app's own frame: auto-lock's touch listener is the core's
        // (ZtAppFrame), above the navigator.
        child: const ZeroTrustFitnessApp(home: Text('home')),
      ),
    );
    await tester.pump();
    tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Center(child: Text('editor'))),
          ),
        );
    await tester.pumpAndSettle();

    await tester.tap(find.text('editor'));
    expect(vault.touches, 1);
  });
}
