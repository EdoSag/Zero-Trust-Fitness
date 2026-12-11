import 'dart:typed_data';

import 'package:cryptography/cryptography.dart' show SecretKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_trust_core/zero_trust_core.dart';
import 'package:zerotrust_fitness/app/vault_providers.dart';
import 'package:zerotrust_fitness/core/storage/fitness_vault.dart';
import 'package:zerotrust_fitness/main.dart';

/// Data kept on this device moves into an account: a day, medal or goal
/// gets the id the account gives that name, so it meets the account's own
/// copy instead of becoming a second one. Other items keep their id.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the names ids are made from', () {
    expect(FitnessVault.idNameOf({'kind': 'day', 'date': '2026-11-09'}),
        'day:2026-11-09');
    expect(
        FitnessVault.idNameOf({'kind': 'achievement', 'achievementId': 'm1'}),
        'achievement:m1');
    expect(FitnessVault.idNameOf({'kind': 'goal', 'metricKey': 'steps'}),
        'goal:steps');
    expect(FitnessVault.idNameOf({'kind': 'workout', 'date': '2026-11-09'}),
        isNull);
    expect(FitnessVault.idNameOf({'kind': 'day'}), isNull);
  });

  test('moved items get the account\'s ids', () async {
    final container = ProviderContainer(overrides: [
      ztAppConfigProvider.overrideWithValue(fitnessAppConfig),
    ]);
    addTearDown(container.dispose);
    await container
        .read(vaultControllerProvider.notifier)
        .unlock(Uint8List.fromList(List.generate(32, (i) => i)));
    final appKey = Uint8List.fromList(
        (container.read(vaultControllerProvider) as VaultUnlocked).appKey);
    final accountIdKey = SecretKey(await FitnessVault.deriveIdKey(appKey));

    final move = container.read(fitnessLocalMoveProvider);
    expect(
      await move.remapId!('device-id', {'kind': 'day', 'date': '2026-11-09'}),
      await FitnessVault.idWith(accountIdKey, 'day:2026-11-09'),
    );
    expect(
      await move.remapId!('w1', {'kind': 'workout', 'type': 'run'}),
      'w1',
    );
  });
}
