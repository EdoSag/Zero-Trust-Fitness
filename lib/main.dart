import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:home_widget/home_widget.dart';
import 'package:zero_trust_core/zero_trust_core.dart';
import 'package:zerotrust_fitness/app/app_gate.dart';
import 'package:zerotrust_fitness/app/vault_providers.dart';
import 'package:zerotrust_fitness/core/services/reminder_service.dart';
import 'package:zerotrust_fitness/core/utils/units_formatter.dart';
import 'package:zerotrust_fitness/features/challenges/challenges_data.dart';
import 'package:zerotrust_fitness/l10n/l10n.dart';
import 'package:zerotrust_fitness/widget_service.dart';

/// Store name "Zero-Trust Fitness"; on the phone it is "ZT Fitness".
const fitnessAppConfig = ZtAppConfig(
  appId: 'fitness',
  displayName: 'Zero-Trust Fitness',
);

Future<void> main() => ztRunApp(
  config: fitnessAppConfig,
  beforeStart: () async {
    await dotenv.load(fileName: '.env');
    await HomeWidget.setAppGroupId('group.zerotrustfitness');
  },
  server: () {
    final server = ZtServer.fromEnv(dotenv.env);
    if (Uri.tryParse(server.url)?.scheme != 'https') {
      throw StateError(
        'Set SUPABASE_URL (https) and SUPABASE_ANON_KEY in .env',
      );
    }
    return server;
  },
  prepare: () async {
    await ReminderService().initialize();
    await UnitsFormatter().load();
    return const [];
  },
  overrides: [
    // Challenges (F11): only organisers change a challenge, and only
    // you can post your own progress.
    ztSpacePolicyProvider.overrideWithValue(fitnessSpacePolicy),
    // Data kept on this device gets the account's ids when it moves in.
    ztLocalMoveProvider.overrideWith(
      (ref) => ref.watch(fitnessLocalMoveProvider),
    ),
  ],
  app: const ZeroTrustFitnessApp(),
);

class ZeroTrustFitnessApp extends StatelessWidget {
  const ZeroTrustFitnessApp({super.key, this.home = const AppGate()});

  final Widget home;

  @override
  Widget build(BuildContext context) {
    return ZtAppFrame(
      title: 'ZT Fitness', // task switcher label; store name stays Zero-Trust Fitness
      debugShowCheckedModeBanner: false,
      localizationsDelegates: const [AppL10n.delegate],
      home: home,
      // The home screen widget's texts follow the language picked.
      builder: (context, child) =>
          WidgetTextSync(child: child ?? const SizedBox.shrink()),
    );
  }
}
