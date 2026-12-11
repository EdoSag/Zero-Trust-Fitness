import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zero_trust_core/zero_trust_core.dart';
import 'package:zerotrust_fitness/app/vault_providers.dart';
import 'package:zerotrust_fitness/features/devices/body_composition.dart';
import 'package:zerotrust_fitness/l10n/l10n.dart';

/// Settings → Body profile: height, birth year and sex. Scales use them to
/// work out BMI and body composition. Kept in the encrypted vault.
class BodyProfilePage extends ConsumerStatefulWidget {
  const BodyProfilePage({super.key, this.clock = DateTime.now});

  final DateTime Function() clock;

  @override
  ConsumerState<BodyProfilePage> createState() => _BodyProfilePageState();
}

class _BodyProfilePageState extends ConsumerState<BodyProfilePage> {
  final _height = TextEditingController();
  final _birthYear = TextEditingController();
  BodySex? _sex;
  bool _loading = true;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _height.dispose();
    _birthYear.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final vault = ref.read(openFitnessVaultProvider);
    if (vault == null) {
      setState(() => _loading = false);
      return;
    }
    try {
      final p = await vault.fetchBodyProfile();
      if (!mounted) return;
      setState(() {
        if (p.heightCm case final h?) {
          _height.text = h == h.roundToDouble()
              ? h.round().toString()
              : h.toStringAsFixed(1);
        }
        if (p.birthYear case final y?) _birthYear.text = '$y';
        _sex = p.sex;
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = ztErrorMessage(e);
        });
      }
    }
  }

  double? get _heightValue {
    final h = double.tryParse(_height.text.trim().replaceAll(',', '.'));
    return h != null && isPlausibleHeight(h) ? h : null;
  }

  int? get _yearValue {
    final y = int.tryParse(_birthYear.text.trim());
    final now = widget.clock().year;
    return y != null && y >= now - 120 && y <= now - 5 ? y : null;
  }

  bool get _valid =>
      (_height.text.trim().isEmpty || _heightValue != null) &&
      (_birthYear.text.trim().isEmpty || _yearValue != null);

  Future<void> _save() async {
    final vault = ref.read(openFitnessVaultProvider);
    if (vault == null || !_valid) return;
    setState(() => _saving = true);
    try {
      await vault.saveBodyProfile(BodyProfile(
        heightCm: _heightValue,
        birthYear: _yearValue,
        sex: _sex,
      ));
      if (mounted) Navigator.pop(context, true);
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
    final unlocked = ref.watch(openFitnessVaultProvider) != null;
    return Scaffold(
      appBar: AppBar(title: Text(l.bodyProfile)),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : !unlocked
              ? Center(child: Text(l.bodyProfileLocked))
              : ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    Text(l.bodyProfileIntro,
                        style: theme.textTheme.bodyMedium),
                    const SizedBox(height: 24),
                    TextField(
                      key: const Key('body_profile_height'),
                      controller: _height,
                      keyboardType: const TextInputType.numberWithOptions(
                          decimal: true),
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
                      ],
                      decoration: InputDecoration(
                        labelText: l.bodyProfileHeight,
                        suffixText: l.bodyProfileCm,
                        border: const OutlineInputBorder(),
                        errorText: _height.text.trim().isNotEmpty &&
                                _heightValue == null
                            ? l.bodyProfileHeightInvalid
                            : null,
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      key: const Key('body_profile_birth_year'),
                      controller: _birthYear,
                      keyboardType: TextInputType.number,
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(4),
                      ],
                      decoration: InputDecoration(
                        labelText: l.bodyProfileBirthYear,
                        border: const OutlineInputBorder(),
                        errorText: _birthYear.text.trim().length == 4 &&
                                _yearValue == null
                            ? l.bodyProfileBirthYearInvalid
                            : null,
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                    const SizedBox(height: 16),
                    Text(l.bodyProfileSex, style: theme.textTheme.labelLarge),
                    const SizedBox(height: 8),
                    SegmentedButton<BodySex>(
                      segments: [
                        ButtonSegment(
                          value: BodySex.male,
                          label: Text(l.bodyProfileMale),
                        ),
                        ButtonSegment(
                          value: BodySex.female,
                          label: Text(l.bodyProfileFemale),
                        ),
                      ],
                      emptySelectionAllowed: true,
                      selected: {if (_sex != null) _sex!},
                      onSelectionChanged: (s) =>
                          setState(() => _sex = s.firstOrNull),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      l.bodyProfileSexHint,
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: theme.hintColor),
                    ),
                    if (_error case final e?) ...[
                      const SizedBox(height: 16),
                      Text(e,
                          style: TextStyle(color: theme.colorScheme.error)),
                    ],
                    const SizedBox(height: 24),
                    FilledButton(
                      onPressed: _saving || !_valid ? null : _save,
                      child: Text(l.save),
                    ),
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        Icon(Icons.lock_outline,
                            size: 16, color: theme.hintColor),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            l.bodyProfilePrivate,
                            style: theme.textTheme.bodySmall
                                ?.copyWith(color: theme.hintColor),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
    );
  }
}
