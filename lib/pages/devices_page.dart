import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zero_trust_core/zero_trust_core.dart';
import 'package:zerotrust_fitness/features/devices/ble_link.dart';
import 'package:zerotrust_fitness/features/devices/ble_parsers.dart';
import 'package:zerotrust_fitness/features/devices/body_composition.dart';
import 'package:zerotrust_fitness/features/devices/device_store.dart';
import 'package:zerotrust_fitness/app/vault_providers.dart';
import 'package:zerotrust_fitness/core/storage/fitness_vault.dart';
import 'package:zerotrust_fitness/core/utils/units_formatter.dart';
import 'package:zerotrust_fitness/features/devices/heart_rate_monitor.dart';
import 'package:zerotrust_fitness/features/devices/scale_parsers.dart';
import 'package:zerotrust_fitness/features/devices/scale_reader.dart';
import 'package:zerotrust_fitness/l10n/l10n.dart';
import 'package:zerotrust_fitness/pages/body_profile_page.dart';

/// Settings → Devices: the Bluetooth sensors Fitness reads directly (no
/// vendor app, no cloud). Add a heart rate sensor and see it connect; add
/// a scale and weigh in.
class DevicesPage extends ConsumerStatefulWidget {
  const DevicesPage({
    super.key,
    this.monitor,
    this.link = const UniversalBleLink(),
    this.store = const DeviceStore(),
  });

  /// Defaults to the app-wide monitor; tests pass their own.
  final HeartRateMonitor? monitor;
  final BleLink link;
  final DeviceStore store;

  @override
  ConsumerState<DevicesPage> createState() => _DevicesPageState();
}

class _DevicesPageState extends ConsumerState<DevicesPage> {
  static const _holder = 'devices_page';

  late final HeartRateMonitor _monitor =
      widget.monitor ?? HeartRateMonitor.instance;

  List<SavedDevice> _devices = const [];
  Iterable<SavedDevice> get _sensors =>
      _devices.where((d) => d.kind == DeviceKind.heartRate);
  Iterable<SavedDevice> get _scales => _devices.where((d) => d.kind.isScale);
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _monitor.acquire(_holder);
    _load();
  }

  @override
  void dispose() {
    _monitor.release(_holder);
    super.dispose();
  }

  Future<void> _load() async {
    final devices = await widget.store.load();
    if (!mounted) return;
    setState(() {
      _devices = devices;
      _loaded = true;
    });
  }

  /// Checks Bluetooth, asking for the permission on this tap. Says why
  /// when it can't be used.
  Future<bool> _bluetoothReady() async {
    // The permission prompt is system UI: don't lock the vault behind it.
    final ready = await ref
        .read(vaultControllerProvider.notifier)
        .whileShowingSystemUi(() => widget.link.readiness(ask: true));
    if (!mounted) return false;
    if (ready == BleReadiness.ready) return true;
    final l = context.l10n;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(switch (ready) {
        BleReadiness.off => l.devicesBluetoothOff,
        BleReadiness.denied => l.devicesBluetoothDenied,
        _ => l.devicesBluetoothUnsupported,
      }),
    ));
    return false;
  }

  Future<void> _add({required bool scale}) async {
    if (!await _bluetoothReady() || !mounted) return;
    final l = context.l10n;
    final picked = await showModalBottomSheet<(BleSighting, DeviceKind)>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _ScanSheet(
        link: widget.link,
        known: {for (final d in _devices) d.id},
        services: scale ? const [] : [BleUuids.heartRateService],
        kindOf: scale ? scaleKindOf : (_) => DeviceKind.heartRate,
        title: scale ? l.devicesLookingScales : l.devicesLooking,
        hint: scale ? l.devicesLookingScalesHint : l.devicesLookingHint,
        icon: scale ? Icons.monitor_weight_outlined : Icons.favorite_border,
        showOthers: scale,
      ),
    );
    if (picked == null || !mounted) return;
    final devices = await widget.store.add(SavedDevice(
      id: picked.$1.id,
      name: picked.$1.name,
      kind: picked.$2,
    ));
    _monitor.refresh();
    if (mounted) setState(() => _devices = devices);
  }

  Future<void> _weighIn(SavedDevice scale) async {
    if (!await _bluetoothReady() || !mounted) return;
    final saved = await showModalBottomSheet<double>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _WeighInSheet(
        scale: scale,
        name: _name(scale),
        reader: ScaleReader(link: widget.link),
        vault: ref.read(openFitnessVaultProvider),
      ),
    );
    if (saved == null || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(
          context.l10n.devicesWeightSaved(ltr(_scaleWeight(saved)))),
    ));
  }

  Future<void> _forget(SavedDevice device) async {
    final l = context.l10n;
    final sure = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l.devicesForgetTitle(_name(device))),
        content: Text(l.devicesForgetBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(l.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(l.devicesForget),
          ),
        ],
      ),
    );
    if (sure != true) return;
    final devices = await widget.store.remove(device.id);
    _monitor.refresh();
    if (mounted) setState(() => _devices = devices);
  }

  String _name(SavedDevice d) => d.name.isNotEmpty
      ? d.name
      : d.kind.isScale
          ? context.l10n.devicesUnnamedScale
          : context.l10n.devicesUnnamedSensor;

  Widget _header(String text) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Text(
        text,
        style: theme.textTheme.titleSmall?.copyWith(
          color: theme.colorScheme.primary,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  String _status(SavedDevice device, HeartRateState state) {
    final l = context.l10n;
    if (state.deviceId != device.id) return l.devicesNotConnected;
    return switch (state.status) {
      HeartRateLinkStatus.idle => l.devicesNotConnected,
      HeartRateLinkStatus.searching => l.devicesSearching,
      HeartRateLinkStatus.connected => [
          l.devicesConnected,
          if (state.bpm case final bpm?) ltr(l.devicesBpm(bpm)),
          if (state.battery case final b?) l.devicesBattery(ltr('$b%')),
        ].join(' · '),
    };
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(l.devices)),
      body: !_loaded
          ? const Center(child: CircularProgressIndicator())
          : ValueListenableBuilder<HeartRateState>(
              valueListenable: _monitor.state,
              builder: (context, state, _) => ListView(
                padding: const EdgeInsets.symmetric(vertical: 8),
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                    child: Text(
                      l.devicesIntro,
                      style: theme.textTheme.bodyMedium
                          ?.copyWith(color: theme.hintColor),
                    ),
                  ),
                  _header(l.devicesHeartRateSensors),
                  if (_sensors.isEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                      child: Text(l.devicesNoneYet),
                    ),
                  for (final d in _sensors)
                    ListTile(
                      leading: Icon(
                        state.deviceId == d.id && state.connected
                            ? Icons.favorite
                            : Icons.favorite_border,
                        color: state.deviceId == d.id && state.connected
                            ? Colors.redAccent
                            : null,
                      ),
                      title: Text(_name(d)),
                      subtitle: Text(_status(d, state)),
                      trailing: IconButton(
                        tooltip: l.devicesForget,
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () => _forget(d),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                    child: FilledButton.icon(
                      onPressed: () => _add(scale: false),
                      icon: const Icon(Icons.bluetooth_searching),
                      label: Text(l.devicesAddHeartRate),
                    ),
                  ),
                  _header(l.devicesScales),
                  if (_scales.isEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                      child: Text(l.devicesNoScaleYet),
                    ),
                  for (final d in _scales)
                    ListTile(
                      leading: const Icon(Icons.monitor_weight_outlined),
                      title: Text(_name(d)),
                      subtitle: Text(l.devicesTapToWeighIn),
                      onTap: () => _weighIn(d),
                      trailing: IconButton(
                        tooltip: l.devicesForget,
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () => _forget(d),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                    child: FilledButton.icon(
                      onPressed: () => _add(scale: true),
                      icon: const Icon(Icons.bluetooth_searching),
                      label: Text(l.devicesAddScale),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                    child: Text(
                      l.devicesPrivacyNote,
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: theme.hintColor),
                    ),
                  ),
                ],
              ),
            ),
    );
  }
}

/// A weight to the scale's own two decimals in kilograms.
String _scaleWeight(double kg) =>
    UnitsFormatter().distanceUnit == DistanceUnit.imperial
        ? UnitsFormatter().formatWeight(kg)
        : '${kg.toStringAsFixed(2)} kg';

/// Lists devices in range that [kindOf] recognises; tapping one picks it.
/// With [showOthers], everything else nearby can be listed too, with what
/// it broadcasts, to find out why a device isn't recognised.
class _ScanSheet extends StatefulWidget {
  const _ScanSheet({
    required this.link,
    required this.known,
    required this.services,
    required this.kindOf,
    required this.title,
    required this.hint,
    required this.icon,
    required this.showOthers,
  });

  final BleLink link;
  final Set<String> known;
  final List<String> services;
  final DeviceKind? Function(BleSighting) kindOf;
  final String title;
  final String hint;
  final IconData icon;
  final bool showOthers;

  @override
  State<_ScanSheet> createState() => _ScanSheetState();
}

class _ScanSheetState extends State<_ScanSheet> {
  final Map<String, BleSighting> _found = {};
  final Map<String, DeviceKind> _kinds = {};
  StreamSubscription<BleSighting>? _scan;
  String? _error;
  bool _others = false;

  @override
  void initState() {
    super.initState();
    _scan = widget.link.scan(services: widget.services).listen(
      (s) {
        if (!mounted || widget.known.contains(s.id)) return;
        // Later packets often leave out the name or the data: keep what
        // was seen.
        final before = _found[s.id];
        final merged = before == null
            ? s
            : BleSighting(
                id: s.id,
                name: s.name.isEmpty ? before.name : s.name,
                rssi: s.rssi ?? before.rssi,
                services: s.services.isEmpty ? before.services : s.services,
                manufacturerData: s.manufacturerData.isEmpty
                    ? before.manufacturerData
                    : s.manufacturerData,
                serviceData:
                    s.serviceData.isEmpty ? before.serviceData : s.serviceData,
              );
        final kind = widget.kindOf(merged);
        setState(() {
          _found[s.id] = merged;
          if (kind != null) _kinds[s.id] = kind;
        });
      },
      onError: (Object e) {
        if (mounted) setState(() => _error = ztErrorMessage(e));
      },
    );
  }

  @override
  void dispose() {
    _scan?.cancel();
    super.dispose();
  }

  IconData _signal(int? rssi) {
    if (rssi == null) return Icons.signal_cellular_alt;
    if (rssi >= -60) return Icons.signal_cellular_alt;
    if (rssi >= -80) return Icons.signal_cellular_alt_2_bar;
    return Icons.signal_cellular_alt_1_bar;
  }

  static String _hex(List<int> bytes) => bytes
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join(' ')
      .toUpperCase();

  /// What a device broadcasts, as text to read or send on. The address is
  /// left out: it isn't needed to recognise a model.
  static String describe(BleSighting s) => [
        'Name: ${s.name.isEmpty ? '(none)' : s.name}',
        'Services: ${s.services.isEmpty ? '(none)' : s.services.join(', ')}',
        if (s.manufacturerData.isEmpty) 'Manufacturer data: (none)',
        for (final e in s.manufacturerData.entries)
          'Manufacturer 0x${e.key.toRadixString(16).padLeft(4, '0').toUpperCase()}'
              ' (${e.value.length} bytes): ${_hex(e.value)}',
        for (final e in s.serviceData.entries)
          'Service data ${e.key}: ${_hex(e.value)}',
      ].join('\n');

  Future<void> _details(BleSighting s) async {
    final l = context.l10n;
    final text = describe(s);
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.name.isEmpty ? l.devicesUnnamedDevice : s.name),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(l.devicesNotRecognised),
              const SizedBox(height: 12),
              Directionality(
                textDirection: TextDirection.ltr,
                child: SelectableText(
                  text,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(l.cancel),
          ),
          FilledButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: text));
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: Text(l.devicesCopyDetails),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    int byStrength(BleSighting a, BleSighting b) =>
        (b.rssi ?? -999).compareTo(a.rssi ?? -999);
    final matches = [
      for (final s in _found.values)
        if (_kinds.containsKey(s.id)) s,
    ]..sort(byStrength);
    final others = [
      for (final s in _found.values)
        if (!_kinds.containsKey(s.id)) s,
    ]..sort(byStrength);
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.7,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 4),
              child: Row(
                children: [
                  Expanded(
                    child:
                        Text(widget.title, style: theme.textTheme.titleMedium),
                  ),
                  if (_error == null)
                    const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 4, 24, 8),
              child: Text(
                _error ?? widget.hint,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: _error == null
                      ? theme.hintColor
                      : theme.colorScheme.error,
                ),
              ),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final s in matches)
                    ListTile(
                      leading: Icon(widget.icon),
                      title: Text(
                          s.name.isEmpty ? l.devicesUnnamedDevice : s.name),
                      trailing: Icon(_signal(s.rssi)),
                      onTap: () =>
                          Navigator.pop(context, (s, _kinds[s.id]!)),
                    ),
                  if (widget.showOthers)
                    SwitchListTile(
                      title: Text(l.devicesShowEverything),
                      subtitle: Text(l.devicesShowEverythingHint),
                      value: _others,
                      onChanged: (v) => setState(() => _others = v),
                    ),
                  if (widget.showOthers && _others)
                    for (final s in others)
                      ListTile(
                        dense: true,
                        leading: const Icon(Icons.bluetooth),
                        title: Text(
                            s.name.isEmpty ? l.devicesUnnamedDevice : s.name),
                        trailing: Icon(_signal(s.rssi)),
                        onTap: () => _details(s),
                      ),
                ],
              ),
            ),
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }
}

/// Step on the scale, see the weight, save it to today.
class _WeighInSheet extends StatefulWidget {
  const _WeighInSheet({
    required this.scale,
    required this.name,
    required this.reader,
    required this.vault,
  });

  final SavedDevice scale;
  final String name;
  final ScaleReader reader;
  final FitnessVault? vault;

  @override
  State<_WeighInSheet> createState() => _WeighInSheetState();
}

class _WeighInSheetState extends State<_WeighInSheet> {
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
    if (r == null || vault == null) return;
    setState(() => _saving = true);
    try {
      double round(double v, int places) =>
          double.parse(v.toStringAsFixed(places));
      final e = _estimate;
      // What the scale itself says wins over an estimate.
      final fat = r.bodyFatPct ?? e?.bodyFatPct;
      final bmi = r.bmi ?? e?.bmi;
      await vault.mergeDailyMetrics(
        dateKey: FitnessVault.dateKeyOf(DateTime.now()),
        incoming: {
          'weight_kg': round(r.weightKg, 2),
          if (fat != null) 'body_fat_pct': round(fat, 1),
          if (bmi != null) 'bmi': round(bmi, 1),
          if (e?.waterPct case final w?) 'body_water_pct': round(w, 1),
          if (e?.muscleKg case final m?) 'muscle_mass_kg': round(m, 1),
          if (e?.restingKcal case final k?) 'bmr_kcal': k.round(),
        },
      );
      if (mounted) Navigator.pop(context, r.weightKg);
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
                          ? l.devicesWeightReady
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
                      ltr(_scaleWeight(r.weightKg)),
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
                      widget.vault == null
                  ? null
                  : _save,
              child: Text(l.devicesSaveWeight),
            ),
          ],
        ),
      ),
    );
  }
}
