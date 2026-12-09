import 'dart:async';

import 'package:flutter/material.dart';
import 'package:zero_trust_core/zero_trust_core.dart';
import 'package:zerotrust_fitness/core/storage/fitness_vault.dart';
import 'package:zerotrust_fitness/core/utils/units_formatter.dart';
import 'package:zerotrust_fitness/features/devices/body_composition.dart';
import 'package:zerotrust_fitness/features/devices/device_store.dart';
import 'package:zerotrust_fitness/features/devices/scale_parsers.dart';
import 'package:zerotrust_fitness/features/devices/scale_reader.dart';
import 'package:zerotrust_fitness/l10n/l10n.dart';
import 'package:zerotrust_fitness/pages/body_profile_page.dart';

/// A weight to the scale's own two decimals in kilograms.
String scaleWeightLabel(double kg) =>
    UnitsFormatter().distanceUnit == DistanceUnit.imperial
        ? UnitsFormatter().formatWeight(kg)
        : '${kg.toStringAsFixed(2)} kg';

/// Step on the scale, see the weight, save it. Closes with the values
/// (day metric keys) once the person confirms them.
class WeighInSheet extends StatefulWidget {
  const WeighInSheet({
    super.key,
    required this.scale,
    required this.name,
    required this.reader,
    required this.vault,
    this.saveToToday = true,
  });

  final SavedDevice scale;
  final String name;
  final ScaleReader reader;
  final FitnessVault? vault;

  /// True: saves the values to today. False: only hands them back, for a
  /// form that saves them itself (to the day it shows).
  final bool saveToToday;

  @override
  State<WeighInSheet> createState() => _WeighInSheetState();
}

class _WeighInSheetState extends State<WeighInSheet> {
  StreamSubscription<ScaleReading>? _sub;
  ScaleReading? _reading;

  /// The last usable impedance: scales send it only in some frames (and
  /// only once the feet have been measured), so a later frame without it
  /// doesn't wipe it.
  double? _impedance;
  BodyProfile _profile = const BodyProfile();
  String? _error;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _loadProfile();
    _sub = widget.reader.weigh(widget.scale).listen(
      (r) {
        if (!mounted) return;
        setState(() {
          _reading = r;
          if (r.impedanceOhm case final z? when isPlausibleImpedance(z)) {
            _impedance = z;
          }
        });
      },
      onError: (Object e) {
        if (mounted) setState(() => _error = ztErrorMessage(e));
      },
    );
  }

  Future<void> _loadProfile() async {
    try {
      final p = await widget.vault?.fetchBodyProfile();
      if (p != null && mounted) setState(() => _profile = p);
    } catch (_) {
      // Weighing works without it.
    }
  }

  Future<void> _editProfile() async {
    await Navigator.of(context).push(
      MaterialPageRoute<bool>(builder: (_) => const BodyProfilePage()),
    );
    if (mounted) await _loadProfile();
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  BodyEstimate? get _estimate {
    final r = _reading;
    if (r == null) return null;
    return estimateBody(
      weightKg: r.weightKg,
      impedanceOhm: _impedance,
      profile: _profile,
      now: DateTime.now(),
    );
  }

  Future<void> _save() async {
    final r = _reading;
    final vault = widget.vault;
    if (r == null || (vault == null && widget.saveToToday)) return;
    setState(() => _saving = true);
    try {
      double round(double v, int places) =>
          double.parse(v.toStringAsFixed(places));
      final e = _estimate;
      // What the scale itself says wins over an estimate.
      final fat = r.bodyFatPct ?? e?.bodyFatPct;
      final bmi = r.bmi ?? e?.bmi;
      final values = <String, num>{
        'weight_kg': round(r.weightKg, 2),
        if (fat != null) 'body_fat_pct': round(fat, 1),
        if (bmi != null) 'bmi': round(bmi, 1),
        if (e?.waterPct case final w?) 'body_water_pct': round(w, 1),
        if (e?.muscleKg case final m?) 'muscle_mass_kg': round(m, 1),
        if (e?.restingKcal case final k?) 'bmr_kcal': k.round(),
      };
      if (widget.saveToToday) {
        await vault!.mergeDailyMetrics(
          dateKey: FitnessVault.dateKeyOf(DateTime.now()),
          incoming: values,
        );
      }
      if (mounted) Navigator.pop(context, values);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = ztErrorMessage(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final r = _reading;
    final e = _estimate;
    final fat = r?.bodyFatPct ?? e?.bodyFatPct;
    final bmi = r?.bmi ?? e?.bmi;
    final values = <(String, String)>[
      if (bmi != null) (l.bmi, bmi.toStringAsFixed(1)),
      if (fat != null) (l.bodyFat, '${fat.toStringAsFixed(1)}%'),
      if (e?.waterPct case final w?) (l.bodyWater, '${w.toStringAsFixed(1)}%'),
      if (e?.muscleKg case final m?)
        (l.muscleMass, '${m.toStringAsFixed(1)} kg'),
      if (e?.restingKcal case final k?)
        (l.restingEnergy, '${k.round()} kcal'),
    ];
    final String? hint;
    if (r == null || widget.vault == null) {
      hint = null;
    } else if (!_profile.canEstimateComposition) {
      hint = null; // The button below says it.
    } else if (r.bodyFatPct == null && e?.hasComposition != true) {
      hint = l.devicesStandBarefoot;
    } else {
      hint = e?.hasComposition == true ? l.devicesEstimatesNote : null;
    }
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(widget.name, style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              _error ??
                  (r == null
                      ? l.devicesStepOnScale
                      : r.stable
                          ? (widget.saveToToday
                              ? l.devicesWeightReady
                              : l.devicesWeightReadyToUse)
                          : l.devicesWeightSettling),
              style: theme.textTheme.bodySmall?.copyWith(
                color:
                    _error == null ? theme.hintColor : theme.colorScheme.error,
              ),
            ),
            const SizedBox(height: 24),
            Center(
              child: r == null
                  ? const SizedBox(
                      height: 56,
                      child: Center(child: CircularProgressIndicator()),
                    )
                  : Text(
                      ltr(scaleWeightLabel(r.weightKg)),
                      style: theme.textTheme.displayMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                        fontFeatures: const [FontFeature.tabularFigures()],
                        color: r.stable ? null : theme.hintColor,
                      ),
                    ),
            ),
            if (values.isNotEmpty) ...[
              const SizedBox(height: 16),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final (label, value) in values)
                    Chip(
                      key: ValueKey('weigh_in_$label'),
                      label: Text('$label ${ltr(value)}'),
                    ),
                ],
              ),
            ],
            if (hint != null) ...[
              const SizedBox(height: 8),
              Text(
                hint,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.hintColor),
              ),
            ],
            if (r != null &&
                widget.vault != null &&
                !_profile.canEstimateComposition) ...[
              const SizedBox(height: 8),
              TextButton.icon(
                onPressed: _editProfile,
                icon: const Icon(Icons.person_outline),
                label: Text(l.devicesAddBodyProfile),
              ),
            ],
            const SizedBox(height: 24),
            FilledButton(
              onPressed: r == null ||
                      !r.stable ||
                      _saving ||
                      (widget.vault == null && widget.saveToToday)
                  ? null
                  : _save,
              child: Text(widget.saveToToday
                  ? l.devicesSaveWeight
                  : l.devicesUseValues),
            ),
          ],
        ),
      ),
    );
  }
}
