import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:flutter/services.dart';
import 'package:zerotrust_fitness/core/storage/fitness_vault.dart';
import 'package:zerotrust_fitness/features/achievements/domain/achievement_service.dart';
import 'package:zerotrust_fitness/features/devices/ble_link.dart';
import 'package:zerotrust_fitness/features/devices/device_store.dart';
import 'package:zerotrust_fitness/features/devices/heart_rate_monitor.dart';
import 'package:zerotrust_fitness/features/devices/pulse_sheet.dart';
import 'package:zerotrust_fitness/features/devices/scale_reader.dart';
import 'package:zerotrust_fitness/features/devices/weigh_in_sheet.dart';
import 'package:zerotrust_fitness/heart_point_calculator.dart';
import 'package:zerotrust_fitness/l10n/l10n.dart';
import 'package:zerotrust_fitness/pages/devices_page.dart';

// Metric definitions mirrored from dashboard to drive the metrics tab UI.
class _MetricSpec {
  const _MetricSpec({
    required this.key,
    required this.title,
    required this.unit,
    required this.icon,
    required this.iconColor,
    required this.isAdditive,
  });

  final String key;
  final String title;
  final String unit;
  final IconData icon;
  final Color iconColor;
  final bool isAdditive;
}

const _activityTypes = <String>[
  'Running',
  'Cycling',
  'Swimming',
  'Walking',
  'Hiking',
  'Strength Training',
  'HIIT',
  'Yoga/Stretching',
  'Other',
];

IconData _iconForActivity(String type) {
  switch (type) {
    case 'Running':
      return Icons.directions_run;
    case 'Cycling':
      return Icons.directions_bike;
    case 'Swimming':
      return Icons.pool;
    case 'Walking':
      return Icons.directions_walk;
    case 'Hiking':
      return Icons.terrain;
    case 'Strength Training':
      return Icons.fitness_center;
    case 'HIIT':
      return Icons.bolt;
    case 'Yoga/Stretching':
      return Icons.self_improvement;
    default:
      return Icons.sports_gymnastics;
  }
}

Map<String, List<_MetricSpec>> get _metricSections => <String, List<_MetricSpec>>{
  currentL10n.activity: [
    _MetricSpec(
      key: 'steps',
      title: currentL10n.steps,
      unit: 'steps',
      icon: Icons.directions_walk,
      iconColor: Color(0xFF3B82F6),
      isAdditive: true,
    ),
    _MetricSpec(
      key: 'heart_points',
      title: currentL10n.heartPoints,
      unit: 'pts',
      icon: Icons.favorite,
      iconColor: Color(0xFFF43F5E),
      isAdditive: true,
    ),
  ],
  currentL10n.sleep: [
    _MetricSpec(
      key: 'sleep_asleep_min',
      title: currentL10n.totalSleep,
      unit: 'min',
      icon: Icons.nights_stay_outlined,
      iconColor: Color(0xFF0EA5E9),
      isAdditive: true,
    ),
    _MetricSpec(
      key: 'sleep_light_min',
      title: currentL10n.lightSleep,
      unit: 'min',
      icon: Icons.bedtime_outlined,
      iconColor: Color(0xFF38BDF8),
      isAdditive: true,
    ),
    _MetricSpec(
      key: 'sleep_deep_min',
      title: currentL10n.deepSleep,
      unit: 'min',
      icon: Icons.hotel_outlined,
      iconColor: Color(0xFF1D4ED8),
      isAdditive: true,
    ),
    _MetricSpec(
      key: 'sleep_rem_min',
      title: currentL10n.remSleep,
      unit: 'min',
      icon: Icons.bed_outlined,
      iconColor: Color(0xFF8B5CF6),
      isAdditive: true,
    ),
  ],
  currentL10n.vitals: [
    _MetricSpec(
      key: 'resting_hr_bpm_avg',
      title: currentL10n.restingHr,
      unit: 'bpm',
      icon: Icons.monitor_heart_outlined,
      iconColor: Color(0xFFEC4899),
      isAdditive: false,
    ),
    _MetricSpec(
      key: 'respiratory_rate_avg',
      title: currentL10n.respiratoryRate,
      unit: 'rpm',
      icon: Icons.air_outlined,
      iconColor: Color(0xFF14B8A6),
      isAdditive: false,
    ),
    _MetricSpec(
      key: 'blood_oxygen_pct_avg',
      title: currentL10n.bloodOxygen,
      unit: '%',
      icon: Icons.bloodtype_outlined,
      iconColor: Color(0xFF06B6D4),
      isAdditive: false,
    ),
    _MetricSpec(
      key: 'blood_pressure_systolic_mmhg',
      title: currentL10n.bpSystolic,
      unit: 'mmHg',
      icon: Icons.monitor_heart,
      iconColor: Color(0xFFE11D48),
      isAdditive: false,
    ),
    _MetricSpec(
      key: 'blood_pressure_diastolic_mmhg',
      title: currentL10n.bpDiastolic,
      unit: 'mmHg',
      icon: Icons.favorite_border,
      iconColor: Color(0xFFF43F5E),
      isAdditive: false,
    ),
    _MetricSpec(
      key: 'blood_glucose_mg_dl',
      title: currentL10n.bloodGlucose,
      unit: 'mg/dL',
      icon: Icons.science_outlined,
      iconColor: Color(0xFFA855F7),
      isAdditive: false,
    ),
  ],
  currentL10n.body: [
    _MetricSpec(
      key: 'weight_kg',
      title: currentL10n.weight,
      unit: 'kg',
      icon: Icons.monitor_weight_outlined,
      iconColor: Color(0xFF84CC16),
      isAdditive: false,
    ),
    _MetricSpec(
      key: 'bmi',
      title: 'BMI',
      unit: '',
      icon: Icons.straighten_outlined,
      iconColor: Color(0xFFF59E0B),
      isAdditive: false,
    ),
    _MetricSpec(
      key: 'body_fat_pct',
      title: currentL10n.bodyFat,
      unit: '%',
      icon: Icons.accessibility_new_outlined,
      iconColor: Color(0xFFF97316),
      isAdditive: false,
    ),
  ],
  currentL10n.lifestyle: [
    _MetricSpec(
      key: 'water_l',
      title: currentL10n.hydration,
      unit: 'L',
      icon: Icons.water_drop_outlined,
      iconColor: Color(0xFF0EA5E9),
      isAdditive: true,
    ),
    _MetricSpec(
      key: 'nutrition_entries',
      title: currentL10n.nutrition,
      unit: 'entries',
      icon: Icons.restaurant_menu_outlined,
      iconColor: Color(0xFF22C55E),
      isAdditive: true,
    ),
  ],
};

class _TemplateData {
  const _TemplateData({
    required this.name,
    required this.activityType,
    required this.durationMinutes,
    required this.intensity,
  });
  final String name;
  final String activityType;
  final int durationMinutes;
  final int intensity;
}
class ManualIngestionBottomSheet extends StatefulWidget {
  const ManualIngestionBottomSheet({
    super.key,
    required this.vault,
    this.existingWorkoutId,
    this.initialActivityType,
    this.initialDurationMinutes,
    this.initialIntensity,
    this.initialTimestamp,
    this.onWorkoutSaved,
    this.link = const UniversalBleLink(),
    this.deviceStore = const DeviceStore(),
    this.heartRate,
  });

  final FitnessVault? vault;

  /// Bluetooth, the remembered devices and the heart rate sensor, for
  /// taking a measurement straight from a device. Tests pass their own.
  final BleLink link;
  final DeviceStore deviceStore;
  final HeartRateMonitor? heartRate;

  /// Called with the workout's id after it is saved (Health Connect
  /// write-back uses it).
  final Future<void> Function(String id)? onWorkoutSaved;

  /// When non-null, the sheet is in edit mode: it pre-fills from the values
  /// below and edits that workout (keeping fields it doesn't show, such as a GPS route).
  final String? existingWorkoutId;
  final String? initialActivityType;
  final int? initialDurationMinutes;
  final double? initialIntensity;
  final DateTime? initialTimestamp;

  @override
  State<ManualIngestionBottomSheet> createState() {
    return _ManualIngestionBottomSheetState();
  }
}
class _ManualIngestionBottomSheetState
    extends State<ManualIngestionBottomSheet>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  DateTime _selectedDateTime = DateTime.now();

  // Workout tab
  String _activityType = 'Running';
  final TextEditingController _durationController = TextEditingController();
  double _intensitySlider = 5.0;

  // Health metrics tab — one controller per metric key
  final Map<String, TextEditingController> _metricControllers = {};

  bool _isSaving = false;
  List<_TemplateData> _availableTemplates = [];

  /// The remembered Bluetooth devices a measurement can come from.
  List<SavedDevice> _devices = const [];

  /// Values a scale gave that have no field here (body water, muscle,
  /// resting energy). Saved with the weight they came with.
  Map<String, num> _scaleExtras = const {};
  String? _scaleWeightText;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    _durationController.addListener(() => setState(() {}));
    for (final specs in _metricSections.values) {
      for (final spec in specs) {
        _metricControllers[spec.key] = TextEditingController();
      }
    }
    // Pre-fill initial values (edit mode or template pre-fill).
    if (widget.initialActivityType != null) {
      _activityType = widget.initialActivityType!;
    }
    if (widget.initialDurationMinutes != null) {
      _durationController.text = '${widget.initialDurationMinutes}';
    }
    if (widget.initialIntensity != null) {
      _intensitySlider = widget.initialIntensity!;
    }
    if (widget.initialTimestamp != null) {
      _selectedDateTime = widget.initialTimestamp!;
    }
    _loadAvailableTemplates();
    _loadDevices();
  }

  Future<void> _loadDevices() async {
    final devices = await widget.deviceStore.load();
    if (mounted) setState(() => _devices = devices);
  }

  String _deviceName(SavedDevice d) =>
      d.name.isNotEmpty ? d.name : deviceKindLabel(context.l10n, d.kind);

  Future<bool> _bluetoothReady() async {
    // The device was added with the permission already given, so this
    // rarely shows a prompt.
    final ready = await widget.link.readiness(ask: true);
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

  /// Steps on the scale and fills the body fields with what it says.
  Future<void> _weighIn(SavedDevice scale) async {
    if (!await _bluetoothReady() || !mounted) return;
    final values = await showModalBottomSheet<Map<String, num>>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => WeighInSheet(
        scale: scale,
        name: _deviceName(scale),
        reader: ScaleReader(link: widget.link),
        vault: widget.vault,
        saveToToday: false,
      ),
    );
    if (values == null || !mounted) return;
    setState(() {
      final extras = <String, num>{};
      for (final e in values.entries) {
        final field = _metricControllers[e.key];
        if (field != null) {
          field.text = '${e.value}';
        } else {
          extras[e.key] = e.value;
        }
      }
      _scaleExtras = extras;
      _scaleWeightText = _metricControllers['weight_kg']?.text;
    });
  }

  /// Reads the pulse from the heart rate sensor into Resting HR.
  Future<void> _measurePulse() async {
    if (!await _bluetoothReady() || !mounted) return;
    final bpm = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => PulseSheet(
        monitor: widget.heartRate ?? HeartRateMonitor.instance,
      ),
    );
    if (bpm == null || !mounted) return;
    setState(() => _metricControllers['resting_hr_bpm_avg']?.text = '$bpm');
  }

  Future<void> _openDevices() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const DevicesPage()),
    );
    if (mounted) await _loadDevices();
  }

  @override
  void dispose() {
    _tabController.dispose();
    _durationController.dispose();
    for (final c in _metricControllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _loadAvailableTemplates() async {
    final vault = widget.vault;
    if (vault == null) return;
    try {
      final templates = await vault.fetchTemplates();
      final list = [
        for (final t in templates)
          _TemplateData(
            name: t.name,
            activityType: t.activityType,
            durationMinutes:
                (t.data['duration_minutes'] as num?)?.toInt() ?? 30,
            intensity: (t.data['intensity'] as num?)?.toInt() ?? 5,
          ),
      ];
      if (mounted) setState(() => _availableTemplates = list);
    } catch (_) {}
  }

  void _applyTemplate(_TemplateData t) {
    setState(() {
      _activityType = t.activityType;
      _durationController.text = '${t.durationMinutes}';
      _intensitySlider = t.intensity.toDouble();
    });
  }

  Future<void> _pickTemplate() async {
    if (_availableTemplates.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
              context.l10n.noTemplatesYetCreateOne),
        ),
      );
      return;
    }
    final picked = await showModalBottomSheet<_TemplateData>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 12),
            Text(context.l10n.chooseATemplate,
                style: Theme.of(ctx).textTheme.titleMedium),
            const SizedBox(height: 4),
            ..._availableTemplates.map(
              (t) => ListTile(
                leading: const Icon(Icons.fitness_center_outlined),
                title: Text(t.name),
                subtitle: Text(
                    context.l10n.templateSummary(activityLabel(t.activityType), t.durationMinutes, t.intensity)),
                onTap: () => Navigator.pop(ctx, t),
              ),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (picked != null) _applyTemplate(picked);
  }

  // Live heart points preview based on current workout tab values.
  int get _previewHeartPoints {
    final duration = int.tryParse(_durationController.text) ?? 0;
    return HeartPointCalculator.calculateFromManualWorkout(
      activityType: _activityType,
      durationMinutes: duration,
      intensity: _intensitySlider.round(),
    );
  }

  String _dateKey(DateTime dt) {
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  String _formatDate(DateTime dt) {
    return DateFormat.yMMMd().format(dt);
  }

  String _formatTime(DateTime dt) {
    final h = dt.hour.toString().padLeft(2, '0');
    final min = dt.minute.toString().padLeft(2, '0');
    return '$h:$min';
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDateTime,
      firstDate: DateTime(2000),
      lastDate: now,
    );
    if (picked != null) {
      setState(() {
        _selectedDateTime = DateTime(
          picked.year,
          picked.month,
          picked.day,
          _selectedDateTime.hour,
          _selectedDateTime.minute,
        );
      });
    }
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(_selectedDateTime),
    );
    if (picked != null) {
      setState(() {
        _selectedDateTime = DateTime(
          _selectedDateTime.year,
          _selectedDateTime.month,
          _selectedDateTime.day,
          picked.hour,
          picked.minute,
        );
      });
    }
  }

  Color _intensityColor(int intensity) {
    if (intensity <= 3) return Colors.blue;
    if (intensity <= 6) return Colors.orange;
    return const Color(0xFFF43F5E);
  }

  Future<void> _saveData() async {
    final duration = int.tryParse(_durationController.text) ?? 0;
    final hasWorkout = duration > 0;
    final metricEntries = _metricControllers.entries
        .where((e) => e.value.text.trim().isNotEmpty)
        .toList();
    final hasMetrics = metricEntries.isNotEmpty;

    if (!hasWorkout && !hasMetrics) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(context.l10n.enterAtLeastOneWorkout),
        ),
      );
      return;
    }

    setState(() => _isSaving = true);
    HapticFeedback.mediumImpact();

    try {
      final vault = widget.vault;
      if (vault == null) {
        throw StateError(context.l10n.vaultIsLockedUnlockBefore);
      }

      final dateKey = _dateKey(_selectedDateTime);

      // Save workout entry and merge derived heart points.
      if (hasWorkout) {
        final intensity = _intensitySlider.round();
        final workoutData = {
          'type': _activityType,
          'duration': duration,
          'intensity': intensity,
          'timestamp': _selectedDateTime.toIso8601String(),
        };
        // Adds the workout's Heart Points to its day; an edit moves them
        // instead of adding them again.
        final id = await vault.logWorkout(workoutData,
            id: widget.existingWorkoutId);
        await widget.onWorkoutSaved?.call(id);
      }

      // Merge any filled health metric fields.
      if (hasMetrics) {
        final incoming = <String, num>{};
        for (final entry in metricEntries) {
          final value = num.tryParse(entry.value.text.trim());
          if (value != null && value >= 0) {
            incoming[entry.key] = value;
          }
        }
        // The scale's other values go with its weight, unless the weight
        // was typed over afterwards.
        if (_scaleExtras.isNotEmpty &&
            _metricControllers['weight_kg']?.text == _scaleWeightText) {
          incoming.addAll(_scaleExtras);
        }
        if (incoming.isNotEmpty) {
          await vault.mergeDailyMetrics(
            dateKey: dateKey,
            incoming: incoming
          );
        }
      }

      final newMedals =
          await AchievementService().checkAndUnlockAchievements(vault);

      if (mounted) {
        Navigator.pop(context, newMedals);
      }
    } catch (e) {
      debugPrint('Save error: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.l10n.failedToSave('$e'))),
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return DraggableScrollableSheet(
      initialChildSize: 0.70,
      minChildSize: 0.50,
      maxChildSize: 0.95,
      expand: false,
      builder: (context, scrollController) {
        return BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
          child: Container(
            decoration: BoxDecoration(
              color: theme.colorScheme.surface.withValues(alpha: 0.85),
              borderRadius:
                  const BorderRadius.vertical(top: Radius.circular(32)),
              border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
            ),
            child: Column(
              children: [
                _buildDragHandle(theme),
                _buildHeader(theme),
                _buildDateTimePicker(theme),
                _buildTabBar(theme),
                Expanded(
                  child: TabBarView(
                    controller: _tabController,
                    children: [
                      _buildWorkoutTab(theme, scrollController),
                      _buildHealthMetricsTab(theme, scrollController),
                    ],
                  ),
                ),
                _buildSaveButton(theme),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildDragHandle(ThemeData theme) {
    return Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 4),
      child: Center(
        child: Container(
          width: 40,
          height: 4,
          decoration: BoxDecoration(
            color: theme.hintColor.withValues(alpha: 0.3),
            borderRadius: BorderRadius.circular(2),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(ThemeData theme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 12, 24, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            context.l10n.logHealthData,
            style: theme.textTheme.headlineSmall
                ?.copyWith(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 4),
          Text(
            context.l10n.allDataIsEncryptedBefore,
            style: theme.textTheme.bodyMedium
                ?.copyWith(color: theme.hintColor),
          ),
        ],
      ),
    );
  }

  Widget _buildDateTimePicker(ThemeData theme) {
    final isToday = _dateKey(_selectedDateTime) == _dateKey(DateTime.now());
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 4),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: theme.cardTheme.color,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(
          children: [
            Icon(Icons.calendar_today_outlined,
                size: 18, color: theme.colorScheme.primary),
            const SizedBox(width: 10),
            Expanded(
              child: InkWell(
                onTap: _pickDate,
                borderRadius: BorderRadius.circular(8),
                child: Text(
                  isToday ? context.l10n.today : _formatDate(_selectedDateTime),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: isToday
                        ? theme.colorScheme.primary
                        : theme.colorScheme.onSurface,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            Container(
              width: 1,
              height: 20,
              color: theme.dividerColor,
              margin: const EdgeInsets.symmetric(horizontal: 12),
            ),
            Icon(Icons.access_time_outlined,
                size: 18, color: theme.colorScheme.primary),
            const SizedBox(width: 10),
            InkWell(
              onTap: _pickTime,
              borderRadius: BorderRadius.circular(8),
              child: Text(
                _formatTime(_selectedDateTime),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurface,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTabBar(ThemeData theme) {
    return Padding(
      padding: EdgeInsets.fromLTRB(24, 16, 24, 0),
      child: TabBar(
        controller: _tabController,
        dividerColor: Colors.transparent,
        indicator: BoxDecoration(
          color: theme.colorScheme.primary.withValues(alpha: 0.15),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
              color: theme.colorScheme.primary.withValues(alpha: 0.4)),
        ),
        indicatorSize: TabBarIndicatorSize.tab,
        labelColor: theme.colorScheme.primary,
        unselectedLabelColor: theme.hintColor,
        labelStyle:
            theme.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w600),
        tabs: [
          Tab(text: context.l10n.workout),
          Tab(text: context.l10n.healthMetrics),
        ],
      ),
    );
  }

  Widget _buildWorkoutTab(ThemeData theme, ScrollController scrollController) {
    final intensity = _intensitySlider.round();
    final intensityColor = _intensityColor(intensity);

    return ListView(
      controller: scrollController,
      padding: const EdgeInsets.fromLTRB(24, 20, 24, 16),
      children: [
        if (widget.vault != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: OutlinedButton.icon(
              onPressed: _pickTemplate,
              icon: const Icon(Icons.library_books_outlined, size: 18),
              label: Text(context.l10n.useTemplate),
              style: OutlinedButton.styleFrom(
                alignment: AlignmentDirectional.centerStart,
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14)),
              ),
            ),
          ),
        Text(context.l10n.activityType,
            style: theme.textTheme.labelLarge
                ?.copyWith(color: theme.hintColor)),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            ..._activityTypes,
            // An edited workout of a type this list doesn't offer (from an
            // import, say) keeps it.
            if (!_activityTypes.contains(_activityType)) _activityType,
          ].map((type) {
            final selected = _activityType == type;
            return ChoiceChip(
              label: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(_iconForActivity(type),
                      size: 16,
                      color: selected
                          ? Colors.white
                          : theme.colorScheme.onSurface),
                  const SizedBox(width: 6),
                  Text(activityLabel(type)),
                ],
              ),
              selected: selected,
              selectedColor: theme.colorScheme.primary,
              backgroundColor: theme.cardTheme.color,
              labelStyle: TextStyle(
                color: selected ? Colors.white : theme.colorScheme.onSurface,
                fontWeight:
                    selected ? FontWeight.w600 : FontWeight.normal,
              ),
              onSelected: (_) => setState(() => _activityType = type),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              side: BorderSide(
                color: selected
                    ? theme.colorScheme.primary
                    : Colors.white.withValues(alpha: 0.1),
              ),
            );
          }).toList(),
        ),
        const SizedBox(height: 24),
        Text(context.l10n.duration,
            style: theme.textTheme.labelLarge
                ?.copyWith(color: theme.hintColor)),
        const SizedBox(height: 10),
        TextField(
          controller: _durationController,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(
            hintText: context.l10n.minutes,
            prefixIcon: const Icon(Icons.timer_outlined),
            filled: true,
            fillColor: theme.cardTheme.color,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16),
              borderSide: BorderSide.none,
            ),
          ),
        ),
        const SizedBox(height: 24),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(context.l10n.intensity,
                style: theme.textTheme.labelLarge
                    ?.copyWith(color: theme.hintColor)),
            Text(
              '$intensity / 10',
              style: theme.textTheme.titleMedium?.copyWith(
                color: intensityColor,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            activeTrackColor: intensityColor,
            thumbColor: intensityColor,
            overlayColor: intensityColor.withValues(alpha: 0.12),
            inactiveTrackColor:
                intensityColor.withValues(alpha: 0.2),
          ),
          child: Slider(
            value: _intensitySlider,
            min: 1,
            max: 10,
            divisions: 9,
            onChanged: (v) => setState(() => _intensitySlider = v),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(context.l10n.light,
                  style: theme.textTheme.labelSmall
                      ?.copyWith(color: theme.hintColor)),
              Text(context.l10n.moderate,
                  style: theme.textTheme.labelSmall
                      ?.copyWith(color: theme.hintColor)),
              Text(context.l10n.vigorous,
                  style: theme.textTheme.labelSmall
                      ?.copyWith(color: theme.hintColor)),
            ],
          ),
        ),
        const SizedBox(height: 16),
        // Live heart points preview
        AnimatedOpacity(
          opacity: _previewHeartPoints > 0 ? 1.0 : 0.4,
          duration: const Duration(milliseconds: 200),
          child: Container(
            padding:
                const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: const Color(0xFFF43F5E).withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                  color: const Color(0xFFF43F5E).withValues(alpha: 0.3)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.favorite,
                    size: 16, color: Color(0xFFF43F5E)),
                const SizedBox(width: 8),
                Text(
                  _previewHeartPoints > 0
                      ? context.l10n.heartPointsEarnedPreview(_previewHeartPoints)
                      : context.l10n.lightIntensityNoHeartPoints,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: const Color(0xFFF43F5E),
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
      ],
    );
  }

  Widget _buildHealthMetricsTab(
      ThemeData theme, ScrollController scrollController) {
    final l = context.l10n;
    final scales = _devices.where((d) => d.kind.isScale).toList();
    final straps =
        _devices.where((d) => d.kind == DeviceKind.heartRate).toList();
    final noDevice = scales.isEmpty && straps.isEmpty;
    bool has(List<_MetricSpec> specs, String key) =>
        specs.any((s) => s.key == key);
    // A section a remembered device can fill comes first, with the button
    // to take the measurement right above the fields it fills.
    bool fromScale(List<_MetricSpec> specs) =>
        scales.isNotEmpty && has(specs, 'weight_kg');
    bool fromStrap(List<_MetricSpec> specs) =>
        straps.isNotEmpty && has(specs, 'resting_hr_bpm_avg');
    final sections = [
      ..._metricSections.entries.where((e) => fromScale(e.value)),
      ..._metricSections.entries
          .where((e) => fromStrap(e.value) && !fromScale(e.value)),
      ..._metricSections.entries
          .where((e) => !fromScale(e.value) && !fromStrap(e.value)),
    ];
    return ListView(
      controller: scrollController,
      padding: const EdgeInsets.fromLTRB(24, 20, 24, 16),
      children: [
        if (noDevice) ...[
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              key: const ValueKey('use_bluetooth_device'),
              onPressed: _openDevices,
              icon: const Icon(Icons.bluetooth),
              label: Text(l.devicesUseBluetooth),
            ),
          ),
          const SizedBox(height: 8),
        ],
        for (final section in sections) ...[
          _buildSectionHeader(theme, section.key),
          const SizedBox(height: 10),
          if (has(section.value, 'weight_kg'))
            for (final d in scales) ...[
              OutlinedButton.icon(
                key: ValueKey('weigh_in_${d.id}'),
                onPressed: () => _weighIn(d),
                icon: const Icon(Icons.monitor_weight_outlined),
                label: Text(l.devicesWeighInWith(_deviceName(d))),
              ),
              const SizedBox(height: 12),
            ],
          if (has(section.value, 'resting_hr_bpm_avg') && straps.isNotEmpty) ...[
            OutlinedButton.icon(
              key: const ValueKey('measure_pulse'),
              onPressed: _measurePulse,
              icon: const Icon(Icons.favorite_border),
              label: Text(l.devicesMeasureWith(_deviceName(straps.first))),
            ),
            const SizedBox(height: 12),
          ],
          for (final spec in section.value) ...[
            _buildMetricField(theme, spec),
            const SizedBox(height: 12),
          ],
          const SizedBox(height: 8),
        ],
      ],
    );
  }

  Widget _buildSectionHeader(ThemeData theme, String title) {
    return Row(
      children: [
        Text(
          title.toUpperCase(),
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.hintColor,
            letterSpacing: 1.2,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Divider(
            color: theme.dividerColor,
            thickness: 1,
          ),
        ),
      ],
    );
  }

  Widget _buildMetricField(ThemeData theme, _MetricSpec spec) {
    final label = spec.unit.isEmpty
        ? spec.title
        : '${spec.title} (${spec.unit})';
    return TextField(
      controller: _metricControllers[spec.key],
      keyboardType:
          const TextInputType.numberWithOptions(decimal: true),
      decoration: InputDecoration(
        labelText: label,
        hintText: spec.isAdditive ? context.l10n.addsToExisting : context.l10n.replacesExisting,
        prefixIcon: Icon(spec.icon, color: spec.iconColor, size: 20),
        filled: true,
        fillColor: theme.cardTheme.color,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide.none,
        ),
      ),
    );
  }

  Widget _buildSaveButton(ThemeData theme) {
    return Padding(
      padding: EdgeInsets.only(
        left: 24,
        right: 24,
        top: 12,
        // Above the keyboard, else above the navigation bar.
        bottom: math.max(
              MediaQuery.viewInsetsOf(context).bottom,
              MediaQuery.viewPaddingOf(context).bottom,
            ) +
            16,
      ),
      child: ElevatedButton(
        onPressed: _isSaving ? null : _saveData,
        style: ElevatedButton.styleFrom(
          minimumSize: const Size(double.infinity, 56),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
        ),
        child: _isSaving
            ? const SizedBox(
                height: 20,
                width: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : Text(context.l10n.encryptVaultData),
      ),
    );
  }
}
