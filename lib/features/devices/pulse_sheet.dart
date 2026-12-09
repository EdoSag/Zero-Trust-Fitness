import 'package:flutter/material.dart';
import 'package:zerotrust_fitness/features/devices/heart_rate_monitor.dart';
import 'package:zerotrust_fitness/l10n/l10n.dart';

/// Reads the pulse from the remembered heart rate sensor and hands back
/// the steady value (the average of the last half minute) once the person
/// takes it.
class PulseSheet extends StatefulWidget {
  const PulseSheet({super.key, required this.monitor, this.clock = DateTime.now});

  final HeartRateMonitor monitor;
  final DateTime Function() clock;

  @override
  State<PulseSheet> createState() => _PulseSheetState();
}

class _PulseSheetState extends State<PulseSheet> {
  static const _holder = 'pulse_sheet';
  static const _window = Duration(seconds: 30);

  final List<(DateTime, int)> _readings = [];

  @override
  void initState() {
    super.initState();
    widget.monitor.state.addListener(_onState);
    widget.monitor.acquire(_holder);
  }

  @override
  void dispose() {
    widget.monitor.state.removeListener(_onState);
    widget.monitor.release(_holder);
    super.dispose();
  }

  void _onState() {
    if (!mounted) return;
    final now = widget.clock();
    final bpm = widget.monitor.state.value.bpm;
    setState(() {
      if (bpm != null) _readings.add((now, bpm));
      _readings.removeWhere((r) => now.difference(r.$1) > _window);
    });
  }

  int? get _steady => _readings.isEmpty
      ? null
      : (_readings.fold<int>(0, (sum, r) => sum + r.$2) / _readings.length)
          .round();

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final hr = widget.monitor.state.value;
    final steady = _steady;
    final name = hr.deviceName == null || hr.deviceName!.isEmpty
        ? l.devicesUnnamedSensor
        : hr.deviceName!;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(name, style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              !hr.connected
                  ? l.devicesPulseLooking
                  : hr.bpm == null
                      ? l.devicesPulseWaiting
                      : l.devicesPulseHint,
              style:
                  theme.textTheme.bodySmall?.copyWith(color: theme.hintColor),
            ),
            const SizedBox(height: 24),
            Center(
              child: hr.bpm == null
                  ? const SizedBox(
                      height: 56,
                      child: Center(child: CircularProgressIndicator()),
                    )
                  : Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.favorite,
                            color: Colors.redAccent, size: 32),
                        const SizedBox(width: 12),
                        Text(
                          ltr(l.devicesBpm(hr.bpm!)),
                          style: theme.textTheme.displaySmall?.copyWith(
                            fontWeight: FontWeight.w800,
                            fontFeatures: const [
                              FontFeature.tabularFigures(),
                            ],
                          ),
                        ),
                      ],
                    ),
            ),
            const SizedBox(height: 24),
            FilledButton(
              onPressed:
                  steady == null ? null : () => Navigator.pop(context, steady),
              child: Text(steady == null
                  ? l.devicesUsePulse
                  : l.devicesUsePulseValue(ltr(l.devicesBpm(steady)))),
            ),
          ],
        ),
      ),
    );
  }
}
