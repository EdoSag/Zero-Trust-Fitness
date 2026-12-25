import 'package:flutter/material.dart';
import 'package:zerotrust_fitness/core/storage/fitness_vault.dart';
import 'package:zerotrust_fitness/core/services/export_service.dart';
import 'package:zerotrust_fitness/features/dashboard/metric_card_specs.dart';
import 'package:zerotrust_fitness/l10n/l10n.dart';
import 'package:zt_sharing_ui/zt_sharing_ui.dart';

/// Makes the report for [metricKeys] over [range] and hands it to the
/// share sheet.
typedef ReportSharer = Future<void> Function(
    List<String> metricKeys, DateTimeRange range);

/// Picks a date range and the metrics, then makes a plain report and
/// shares it. Built on the suite's [ZtShareOutPage]: nothing leaves before
/// the press, going back shares nothing, one press at a time, and an empty
/// pick is refused.
class ShareReportPage extends StatefulWidget {
  const ShareReportPage({super.key, required this.vault, this.share});

  final FitnessVault vault;

  /// Makes and shares the report; [ExportService]'s when not given. For
  /// tests.
  final ReportSharer? share;

  @override
  State<ShareReportPage> createState() => _ShareReportPageState();
}

class _ShareReportPageState extends State<ShareReportPage> {
  DateTimeRange _range = DateTimeRange(
    start: DateTime.now().subtract(const Duration(days: 30)),
    end: DateTime.now(),
  );
  // Picked at first: steps, sleep, resting heart rate and weight, by their
  // metric keys. (The old page named the last two 'resting_hr' and
  // 'weight', which no metric has: they showed no chip, couldn't be
  // unticked, and always came out as empty columns.)
  Set<String> _selectedKeys = {
    'steps',
    'sleep_asleep_min',
    'resting_hr_bpm_avg',
    'weight_kg',
  };

  Future<void> _pickRange() async {
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime.now().subtract(const Duration(days: 365)),
      lastDate: DateTime.now(),
      initialDateRange: _range,
    );
    if (picked != null && mounted) setState(() => _range = picked);
  }

  Future<void> _generate() {
    final keys = _selectedKeys.toList();
    final share = widget.share;
    if (share != null) return share(keys, _range);
    return ExportService().generateShareableReport(
      vault: widget.vault,
      metricKeys: keys,
      dateRange: _range,
    );
  }

  String _fmtDate(DateTime dt) =>
      '${dt.year}-${dt.month.toString().padLeft(2, '0')}-'
      '${dt.day.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return ZtShareOutPage(
      title: l.shareReportX,
      notice: l.theReportIsAPlain,
      actionLabel: l.generateShare,
      busyLabel: l.generating,
      onShare: (_) => _generate(),
      check: () => _selectedKeys.isEmpty ? l.selectAtLeastOneMetric : null,
      errorText: (e) => l.failedError('$e'),
      children: [
        Card(
          child: ListTile(
            leading: const Icon(Icons.date_range_outlined),
            title: Text(l.dateRange),
            subtitle: Text('${_fmtDate(_range.start)} – ${_fmtDate(_range.end)}'),
            trailing: TextButton(
              onPressed: _pickRange,
              child: Text(l.change),
            ),
          ),
        ),
        const SizedBox(height: 20),
        ZtPickMany<String>(
          heading: l.metricsToInclude,
          selected: _selectedKeys,
          onChanged: (keys) => setState(() => _selectedKeys = keys),
          options: [
            for (final spec in metricCardSpecs)
              ZtPickOption(
                key: ValueKey('metric-${spec.key}'),
                value: spec.key,
                title: spec.title,
              ),
          ],
        ),
      ],
    );
  }
}
