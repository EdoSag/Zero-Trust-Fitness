import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zero_trust_core/zero_trust_core.dart';
import 'package:zerotrust_fitness/app/vault_providers.dart';
import 'package:zerotrust_fitness/core/utils/units_formatter.dart';
import 'package:zerotrust_fitness/features/devices/ble_link.dart';
import 'package:zerotrust_fitness/features/devices/device_store.dart';
import 'package:zerotrust_fitness/features/devices/heart_rate_monitor.dart';
import 'package:zerotrust_fitness/features/devices/motion_sensors.dart';
import 'package:zerotrust_fitness/features/devices/scale_reader.dart';
import 'package:zerotrust_fitness/features/devices/weigh_in_sheet.dart';
import 'package:zerotrust_fitness/l10n/l10n.dart';

/// The icon for a kind of device.
IconData deviceIcon(DeviceKind kind) => switch (kind) {
      DeviceKind.heartRate => Icons.favorite_border,
      DeviceKind.scale || DeviceKind.okokScale => Icons.monitor_weight_outlined,
      DeviceKind.bikeSensor => Icons.directions_bike,
      DeviceKind.footPod => Icons.directions_run,
    };

/// What a kind of device is called.
String deviceKindLabel(AppL10n l, DeviceKind kind) => switch (kind) {
      DeviceKind.heartRate => l.devicesUnnamedSensor,
      DeviceKind.scale || DeviceKind.okokScale => l.devicesUnnamedScale,
      DeviceKind.bikeSensor => l.devicesBikeSensor,
      DeviceKind.footPod => l.devicesFootPod,
    };

/// The live numbers of the bike and run sensors, as short texts: cadence,
/// speed or pace, power.
List<String> motionReadout(AppL10n l, MotionState m, {DeviceKind? only}) {
  final units = UnitsFormatter();
  final bike = only == null || only == DeviceKind.bikeSensor;
  final run = only == null || only == DeviceKind.footPod;
  return [
    if (bike)
      if (m.cadenceRpm case final c?) ltr(l.devicesRpm(c)),
    if (bike)
      if (m.wheelSpeedMps case final v?) ltr(units.formatSpeed(v * 3.6)),
    if (bike)
      if (m.watts case final w?) ltr(l.devicesWatts(w)),
    if (run)
      if (m.stepsPerMinute case final c?) ltr(l.devicesSpm(c)),
    if (run)
      if (m.runSpeedMps case final v? when v > 0.3)
        ltr(units.formatPace(1000 / v / 60)),
  ];
}

/// Checks Bluetooth for [link], asking for the permission on this tap.
/// Says why in a snackbar when it can't be used.
Future<bool> ensureBluetoothReady(
  BuildContext context,
  WidgetRef ref,
  BleLink link,
) async {
  // The permission prompt is system UI: don't lock the vault behind it.
  final ready = await ref
      .read(vaultControllerProvider.notifier)
      .whileShowingSystemUi(() => link.readiness(ask: true));
  if (!context.mounted) return false;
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

/// Devices: the Bluetooth sensors Fitness reads directly (no vendor app,
/// no cloud). One Add button finds heart rate sensors, scales, bike
/// sensors and foot pods and tells them apart by itself.
class DevicesPage extends ConsumerStatefulWidget {
  const DevicesPage({
    super.key,
    this.monitor,
    this.motion,
    this.link = const UniversalBleLink(),
    this.store = const DeviceStore(),
  });

  /// Default to the app-wide ones; tests pass their own.
  final HeartRateMonitor? monitor;
  final MotionSensors? motion;
  final BleLink link;
  final DeviceStore store;

  @override
  ConsumerState<DevicesPage> createState() => _DevicesPageState();
}

class _DevicesPageState extends ConsumerState<DevicesPage> {
  static const _holder = 'devices_page';

  late final HeartRateMonitor _monitor =
      widget.monitor ?? HeartRateMonitor.instance;
  late final MotionSensors _motion = widget.motion ?? MotionSensors.instance;

  List<SavedDevice> _devices = const [];
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _monitor.acquire(_holder);
    _motion.acquire(_holder);
    _load();
  }

  @override
  void dispose() {
    _monitor.release(_holder);
    _motion.release(_holder);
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

  void _changed(List<SavedDevice> devices) {
    _monitor.refresh();
    _motion.refresh();
    if (mounted) setState(() => _devices = devices);
  }

  Future<void> _add() async {
    if (!await ensureBluetoothReady(context, ref, widget.link) || !mounted) {
      return;
    }
    final l = context.l10n;
    final picked = await showModalBottomSheet<(BleSighting, DeviceKind)>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _ScanSheet(
        link: widget.link,
        known: {for (final d in _devices) d.id},
        title: l.devicesLookingAll,
        hint: l.devicesLookingAllHint,
      ),
    );
    if (picked == null || !mounted) return;
    _changed(await widget.store.add(SavedDevice(
      id: picked.$1.id,
      name: picked.$1.name,
      kind: picked.$2,
    )));
  }

  Future<void> _weighIn(SavedDevice scale) async {
    if (!await ensureBluetoothReady(context, ref, widget.link) || !mounted) {
      return;
    }
    final saved = await showModalBottomSheet<Map<String, num>>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => WeighInSheet(
        scale: scale,
        name: _name(scale),
        reader: ScaleReader(link: widget.link),
        vault: ref.read(openFitnessVaultProvider),
      ),
    );
    final kg = saved?['weight_kg'];
    if (kg == null || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(context.l10n
          .devicesWeightSaved(ltr(scaleWeightLabel(kg.toDouble())))),
    ));
  }

  /// Bike sensors: the wheel size, for speed and distance from the wheel.
  Future<void> _wheelSize(SavedDevice sensor) async {
    final l = context.l10n;
    final controller = TextEditingController(
        text: '${sensor.wheelMm ?? SavedDevice.defaultWheelMm}');
    final mm = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l.devicesWheelSize),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l.devicesWheelSizeHint),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              autofocus: true,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: const InputDecoration(suffixText: 'mm'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(l.cancel),
          ),
          FilledButton(
            onPressed: () {
              final v = int.tryParse(controller.text.trim());
              if (v != null && v >= 500 && v <= 4000) Navigator.pop(ctx, v);
            },
            child: Text(l.save),
          ),
        ],
      ),
    );
    if (mm == null) return;
    _changed(await widget.store.update(sensor.withWheel(mm)));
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
    _changed(await widget.store.remove(device.id));
  }

  String _name(SavedDevice d) =>
      d.name.isNotEmpty ? d.name : deviceKindLabel(context.l10n, d.kind);

  String _heartStatus(SavedDevice device, HeartRateState state) {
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

  String _motionStatus(SavedDevice device, MotionState m) {
    final l = context.l10n;
    if (m.connected.contains(device.id)) {
      return [
        l.devicesConnected,
        // With one sensor of a kind its numbers are the live ones; with
        // several, the tile can't tell whose they are, so it shows none.
        if (m.connected
                .where((id) => _devices
                    .any((d) => d.id == id && d.kind == device.kind))
                .length ==
            1)
          ...motionReadout(l, m, only: device.kind),
      ].join(' · ');
    }
    return m.searching.contains(device.id)
        ? l.devicesSearching
        : l.devicesNotConnected;
  }

  Widget _tile(SavedDevice d, HeartRateState hr, MotionState motion) {
    final l = context.l10n;
    final live = d.kind == DeviceKind.heartRate
        ? hr.deviceId == d.id && hr.connected
        : motion.connected.contains(d.id);
    return ListTile(
      key: ValueKey('device_${d.id}'),
      leading: Icon(
        d.kind == DeviceKind.heartRate && live
            ? Icons.favorite
            : deviceIcon(d.kind),
        color: !live
            ? null
            : d.kind == DeviceKind.heartRate
                ? Colors.redAccent
                : Theme.of(context).colorScheme.primary,
      ),
      title: Text(_name(d)),
      subtitle: Text(switch (d.kind) {
        DeviceKind.heartRate => _heartStatus(d, hr),
        DeviceKind.scale || DeviceKind.okokScale => l.devicesTapToWeighIn,
        DeviceKind.bikeSensor =>
          '${_motionStatus(d, motion)}\n${l.devicesWheelSizeValue(ltr('${d.wheelMm ?? SavedDevice.defaultWheelMm} mm'))}',
        DeviceKind.footPod => _motionStatus(d, motion),
      }),
      isThreeLine: d.kind == DeviceKind.bikeSensor,
      onTap: switch (d.kind) {
        DeviceKind.scale || DeviceKind.okokScale => () => _weighIn(d),
        DeviceKind.bikeSensor => () => _wheelSize(d),
        _ => null,
      },
      trailing: IconButton(
        tooltip: l.devicesForget,
        icon: const Icon(Icons.delete_outline),
        onPressed: () => _forget(d),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(l.devices)),
      body: !_loaded
          ? const Center(child: CircularProgressIndicator())
          : ListenableBuilder(
              listenable: Listenable.merge([_monitor.state, _motion.state]),
              builder: (context, _) {
                final hr = _monitor.state.value;
                final motion = _motion.state.value;
                return ListView(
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
                    if (_devices.isEmpty)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                        child: Text(l.devicesEmpty),
                      ),
                    for (final d in _devices) _tile(d, hr, motion),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                      child: FilledButton.icon(
                        onPressed: _add,
                        icon: const Icon(Icons.bluetooth_searching),
                        label: Text(l.devicesAdd),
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
                );
              },
            ),
    );
  }
}

/// Lists the devices in range that Fitness can read, each with what it
/// is; tapping one picks it. Everything else nearby can be listed too,
/// with what it broadcasts, to find out why a device isn't recognised.
class _ScanSheet extends StatefulWidget {
  const _ScanSheet({
    required this.link,
    required this.known,
    required this.title,
    required this.hint,
  });

  final BleLink link;
  final Set<String> known;
  final String title;
  final String hint;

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
    _scan = widget.link.scan().listen(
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
        final kind = deviceKindOf(merged);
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
                      leading: Icon(deviceIcon(_kinds[s.id]!)),
                      title: Text(
                          s.name.isEmpty ? l.devicesUnnamedDevice : s.name),
                      subtitle: Text(deviceKindLabel(l, _kinds[s.id]!)),
                      trailing: Icon(_signal(s.rssi)),
                      onTap: () =>
                          Navigator.pop(context, (s, _kinds[s.id]!)),
                    ),
                  SwitchListTile(
                      title: Text(l.devicesShowEverything),
                      subtitle: Text(l.devicesShowEverythingHint),
                      value: _others,
                      onChanged: (v) => setState(() => _others = v),
                    ),
                  if (_others)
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

