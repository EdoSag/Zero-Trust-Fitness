import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zero_trust_core/zero_trust_core.dart';
import 'package:zerotrust_fitness/features/devices/ble_link.dart';
import 'package:zerotrust_fitness/features/devices/ble_parsers.dart';
import 'package:zerotrust_fitness/features/devices/device_store.dart';
import 'package:zerotrust_fitness/features/devices/heart_rate_monitor.dart';
import 'package:zerotrust_fitness/l10n/l10n.dart';

/// Settings → Devices: the Bluetooth sensors Fitness reads directly (no
/// vendor app, no cloud). Add a heart rate sensor, see it connect, forget
/// it.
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

  Future<void> _add() async {
    // The permission prompt is system UI: don't lock the vault behind it.
    final ready = await ref
        .read(vaultControllerProvider.notifier)
        .whileShowingSystemUi(() => widget.link.readiness(ask: true));
    if (!mounted) return;
    if (ready != BleReadiness.ready) {
      final l = context.l10n;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(switch (ready) {
          BleReadiness.off => l.devicesBluetoothOff,
          BleReadiness.denied => l.devicesBluetoothDenied,
          _ => l.devicesBluetoothUnsupported,
        }),
      ));
      return;
    }
    final picked = await showModalBottomSheet<BleSighting>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _ScanSheet(
        link: widget.link,
        known: {for (final d in _devices) d.id},
      ),
    );
    if (picked == null || !mounted) return;
    final devices = await widget.store.add(SavedDevice(
      id: picked.id,
      name: picked.name,
      kind: DeviceKind.heartRate,
    ));
    _monitor.refresh();
    if (mounted) setState(() => _devices = devices);
  }

  Future<void> _forget(SavedDevice device) async {
    final l = context.l10n;
    final sure = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l.devicesForgetTitle(_name(device.name))),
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

  String _name(String name) =>
      name.isEmpty ? context.l10n.devicesUnnamedSensor : name;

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
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                    child: Text(
                      l.devicesHeartRateSensors,
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: theme.colorScheme.primary,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  if (_devices.isEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                      child: Text(l.devicesNoneYet),
                    ),
                  for (final d in _devices)
                    ListTile(
                      leading: Icon(
                        state.deviceId == d.id && state.connected
                            ? Icons.favorite
                            : Icons.favorite_border,
                        color: state.deviceId == d.id && state.connected
                            ? Colors.redAccent
                            : null,
                      ),
                      title: Text(_name(d.name)),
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
                      onPressed: _add,
                      icon: const Icon(Icons.bluetooth_searching),
                      label: Text(l.devicesAddHeartRate),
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

/// Lists heart rate sensors in range; tapping one picks it.
class _ScanSheet extends StatefulWidget {
  const _ScanSheet({required this.link, required this.known});

  final BleLink link;
  final Set<String> known;

  @override
  State<_ScanSheet> createState() => _ScanSheetState();
}

class _ScanSheetState extends State<_ScanSheet> {
  final Map<String, BleSighting> _found = {};
  StreamSubscription<BleSighting>? _scan;
  String? _error;

  @override
  void initState() {
    super.initState();
    _scan = widget.link
        .scan(services: [BleUuids.heartRateService])
        .listen(
      (s) {
        if (!mounted || widget.known.contains(s.id)) return;
        // Keep the name once seen: later packets often leave it out.
        final before = _found[s.id];
        setState(() => _found[s.id] =
            s.name.isEmpty && before != null && before.name.isNotEmpty
                ? BleSighting(id: s.id, name: before.name, rssi: s.rssi)
                : s);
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

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final found = _found.values.toList()
      ..sort((a, b) => (b.rssi ?? -999).compareTo(a.rssi ?? -999));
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
                    child: Text(l.devicesLooking,
                        style: theme.textTheme.titleMedium),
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
                _error ?? l.devicesLookingHint,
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
                  for (final s in found)
                    ListTile(
                      leading: const Icon(Icons.favorite_border),
                      title: Text(
                          s.name.isEmpty ? l.devicesUnnamedSensor : s.name),
                      trailing: Icon(_signal(s.rssi)),
                      onTap: () => Navigator.pop(context, s),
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
