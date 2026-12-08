import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zero_trust_core/zero_trust_core.dart';
import 'package:zerotrust_fitness/app/vault_providers.dart';
import 'package:zerotrust_fitness/components/bottom_nav_shell.dart';
import 'package:zerotrust_fitness/features/challenges/challenge_links.dart';
import 'package:zerotrust_fitness/pages/home_page.dart';
import 'package:zerotrust_fitness/widget_service.dart';
import 'package:zerotrust_fitness/l10n/l10n.dart';
import 'email_links.dart';

/// Whether the welcome page was shown on this install.
final welcomeSeenProvider =
    NotifierProvider<WelcomeSeen, bool?>(WelcomeSeen.new);

class WelcomeSeen extends Notifier<bool?> {
  static const _key = 'has_seen_get_started_landing';

  @override
  bool? build() {
    _load();
    return null;
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      state ??= prefs.getBool(_key) ?? false;
    } on Object {
      state ??= false;
    }
  }

  Future<void> markSeen() async {
    state = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_key, true);
    } on Object {
      // Shown again next launch; harmless.
    }
  }
}

/// The welcome page (first launch only), then the shared account gate
/// ([ZtAccountGate]) around the dashboard.
///
/// With an account: sign in, unlock with the password or biometrics,
/// recovery key first. Without one ("Use without an account"): workouts,
/// days, goals and medals stay on this device under a key made on the
/// device, and unlock with the phone's screen lock or the app passcode.
/// Signing in later offers to move them into the account
/// ([fitnessLocalMoveProvider] gives them the account's ids). Challenges with
/// friends need an account.
class AppGate extends ConsumerWidget {
  const AppGate({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.listen(vaultControllerProvider, (_, next) {
      // No numbers on the home-screen widget while locked.
      if (next is VaultLocked) {
        WidgetService.redactWidget().catchError((_) {});
      }
    });
    return ZtAccountGate(
      emailRedirectTo: EmailLinks.confirmed,
      passwordResetRedirectTo: EmailLinks.passwordReset,
      signedOutBuilder: (context, signIn) => _Welcome(signIn: signIn),
      home: (_) => const _FitnessHome(),
    );
  }
}

/// The welcome page on the first launch, then [signIn].
class _Welcome extends ConsumerWidget {
  const _Welcome({required this.signIn});

  final Widget signIn;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final welcomeSeen = ref.watch(welcomeSeenProvider);
    if (welcomeSeen == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (!welcomeSeen) {
      return HomePage(
        onGetStarted: () => ref.read(welcomeSeenProvider.notifier).markSeen(),
      );
    }
    return signIn;
  }
}

/// Counts any touch as activity for auto-lock. Goes in
/// `MaterialApp.builder`, above the navigator, so touches on pushed screens
/// (an editor, Settings) count too and the app doesn't lock mid-edit.
class AutoLockActivity extends ConsumerWidget {
  const AutoLockActivity({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Listener(
        onPointerDown: (_) =>
            ref.read(vaultControllerProvider.notifier).touch(),
        child: child,
      );
}

/// The dashboard once the vault's store is open. Data from earlier
/// versions is brought over meanwhile (see [legacyImportProvider]). Sync
/// runs while this is shown.
class _FitnessHome extends ConsumerWidget {
  const _FitnessHome();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(ztSyncControllerProvider);
    final vault = ref.watch(fitnessVaultProvider);
    if (vault case AsyncError(:final error) when error is! VaultIsLocked) {
      return Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(context.l10n.couldntOpenYourFitnessData),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: () => ref.invalidate(fitnessVaultProvider),
                  child: Text(context.l10n.tryAgain),
                ),
              ],
            ),
          ),
        ),
      );
    }
    if (vault is! AsyncData) return const _Opening();
    // Data from earlier versions comes over in the background; the
    // dashboard shows what's there now and refreshes as it arrives.
    final importDone = ref.watch(legacyImportProvider.select((s) => s.done));
    return ChallengeLinks(
      child: BottomNavShell(legacyImportPending: !importDone),
    );
  }
}

class _Opening extends StatelessWidget {
  const _Opening();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ZtBrandMark(app: ZtSuite.fitness),
            const SizedBox(height: ZtSpacing.lg),
            const CircularProgressIndicator(),
            const SizedBox(height: ZtSpacing.md),
            Text(
              context.l10n.openingYourFitnessData,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ],
        ),
      ),
    );
  }
}
