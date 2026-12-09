import 'dart:async';

import 'package:zerotrust_fitness/features/devices/ble_link.dart';
import 'package:zerotrust_fitness/features/devices/ble_parsers.dart';
import 'package:zerotrust_fitness/features/devices/device_store.dart';
import 'package:zerotrust_fitness/features/devices/motion_parsers.dart';
import 'package:zerotrust_fitness/features/devices/scale_parsers.dart';

/// What kind of scale a device seen while scanning is, or null when it
/// doesn't look like one Fitness can read.
DeviceKind? scaleKindOf(BleSighting s) {
  if (hasOkokData(s.manufacturerData) || isOkokName(s.name)) {
    return DeviceKind.okokScale;
  }
  if (s.services.contains(ScaleUuids.weightScaleService) ||
      s.services.contains(ScaleUuids.bodyCompositionService)) {
    return DeviceKind.scale;
  }
  return null;
}

/// What a device seen while scanning can be used for, or null when
/// Fitness can't read it. A device that does several things is added for
/// the first one here: scale, heart rate, bike, foot pod.
DeviceKind? deviceKindOf(BleSighting s) {
  if (scaleKindOf(s) case final scale?) return scale;
  if (s.services.contains(BleUuids.heartRateService)) {
    return DeviceKind.heartRate;
  }
  if (s.services.contains(MotionUuids.cyclingSpeedCadenceService) ||
      s.services.contains(MotionUuids.cyclingPowerService)) {
    return DeviceKind.bikeSensor;
  }
  if (s.services.contains(MotionUuids.runningSpeedCadenceService)) {
    return DeviceKind.footPod;
  }
  return null;
}

/// Reads weighings from a remembered scale.
class ScaleReader {
  const ScaleReader({this.link = const UniversalBleLink()});

  final BleLink link;

  /// Readings from [scale] while the stream is listened to: step on the
  /// scale and they arrive, settling ones first on scales that send them.
  Stream<ScaleReading> weigh(SavedDevice scale) =>
      scale.kind == DeviceKind.okokScale ? _broadcast(scale) : _connected(scale);

  /// OKOK scales: every weighing is in the advertisement.
  Stream<ScaleReading> _broadcast(SavedDevice scale) => link
      .scan()
      .where((s) => s.id == scale.id)
      .map((s) => parseOkokAdvert(s.manufacturerData))
      .where((r) => r != null)
      .cast<ScaleReading>();

  /// Standard scales wake up when stepped on, so keep looking for the
  /// scale, connect when it shows up, and take what it indicates.
  Stream<ScaleReading> _connected(SavedDevice scale) {
    late StreamController<ScaleReading> out;
    final subs = <StreamSubscription<Object?>>[];
    var open = true;
    var busy = false;
    var connected = false;
    // The newest value of each field; a field a later indication leaves
    // out keeps what an earlier one said.
    double? weight, fat, bmi, impedance;

    void emit() {
      final kg = weight;
      if (kg == null || !open) return; // Wait for the weight.
      out.add(ScaleReading(
        weightKg: kg,
        bodyFatPct: fat,
        bmi: bmi,
        impedanceOhm: impedance,
      ));
    }

    Future<void> session() async {
      if (busy || !open) return;
      busy = true;
      try {
        await link.connect(scale.id);
        connected = true;
        final services = await link.services(scale.id);
        if (!open) return;
        if (services.contains(ScaleUuids.bodyCompositionService)) {
          final values = await link.subscribe(
            scale.id,
            ScaleUuids.bodyCompositionService,
            ScaleUuids.bodyCompositionMeasurement,
            indicate: true,
          );
          subs.add(values.listen((v) {
            final body = parseBodyComposition(v);
            if (body == null) return;
            weight = body.weightKg ?? weight;
            fat = body.bodyFatPct ?? fat;
            impedance = body.impedanceOhm ?? impedance;
            emit();
          }));
        }
        if (services.contains(ScaleUuids.weightScaleService)) {
          final values = await link.subscribe(
            scale.id,
            ScaleUuids.weightScaleService,
            ScaleUuids.weightMeasurement,
            indicate: true,
          );
          subs.add(values.listen((v) {
            final r = parseWeightMeasurement(v);
            if (r == null) return;
            weight = r.weightKg;
            bmi = r.bmi ?? bmi;
            emit();
          }));
        }
      } catch (_) {
        // Out of range or asleep again: the scan below tries once more
        // when the scale next shows up.
        connected = false;
      } finally {
        busy = false;
      }
    }

    out = StreamController<ScaleReading>(
      onListen: () {
        subs.add(link.connection(scale.id).listen((up) {
          if (!up) connected = false;
        }));
        subs.add(link.scan().where((s) => s.id == scale.id).listen((_) {
          if (!connected) unawaited(session());
        }, onError: out.addError));
        unawaited(session());
      },
      onCancel: () async {
        open = false;
        for (final s in subs) {
          await s.cancel();
        }
        try {
          await link.disconnect(scale.id);
        } catch (_) {}
      },
    );
    return out.stream;
  }
}
