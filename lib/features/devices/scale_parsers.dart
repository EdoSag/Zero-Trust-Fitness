/// What Bluetooth scales send, turned into a weight.
///
/// Two families:
///  * Standard scales: the Bluetooth SIG Weight Scale (0x181D) and Body
///    Composition (0x181B) profiles, read over a connection.
///  * "OKOK" scales: the common unbranded scales sold with the OKOK app
///    (Chipsea chips). They never connect: each weighing is broadcast in
///    the advertisement's manufacturer data. The layouts below follow what
///    the openScale project documented for its four known variants.
///
/// Pure Dart, tested with plain byte lists.
library;

import 'package:zerotrust_fitness/features/devices/ble_parsers.dart';

abstract final class ScaleUuids {
  static final weightScaleService = sigUuid(0x181D);
  static final weightMeasurement = sigUuid(0x2A9D);
  static final bodyCompositionService = sigUuid(0x181B);
  static final bodyCompositionMeasurement = sigUuid(0x2A9C);
}

const double kgPerLb = 0.45359237;

/// One reading from a scale.
class ScaleReading {
  const ScaleReading({
    required this.weightKg,
    this.stable = true,
    this.bodyFatPct,
    this.bmi,
    this.impedanceOhm,
  });

  final double weightKg;

  /// False while the number is still settling.
  final bool stable;
  final double? bodyFatPct;
  final double? bmi;

  /// Body impedance, on scales that send it. Kept for a later body fat
  /// estimate; not saved today.
  final double? impedanceOhm;

  ScaleReading merge(ScaleReading other) => ScaleReading(
        weightKg: weightKg,
        stable: stable,
        bodyFatPct: bodyFatPct ?? other.bodyFatPct,
        bmi: bmi ?? other.bmi,
        impedanceOhm: impedanceOhm ?? other.impedanceOhm,
      );
}

bool _plausibleKg(double kg) => kg >= 2 && kg <= 400;

int _u16be(List<int> v, int i) => (v[i] << 8) | v[i + 1];
int _u16le(List<int> v, int i) => v[i] | (v[i + 1] << 8);

// ---------------------------------------------------------------------------
// OKOK broadcast scales
// ---------------------------------------------------------------------------

/// Names OKOK scales are known to advertise.
bool isOkokName(String name) {
  final n = name.toLowerCase();
  return n == 'okok nameless' ||
      n == 'adv' ||
      n == 'chipsea-ble' ||
      n.startsWith('yoda0') ||
      n.startsWith('yoda1');
}

/// Whether [manufacturerData] (company id -> payload) carries an OKOK
/// frame, whatever its content.
bool hasOkokData(Map<int, List<int>> manufacturerData) =>
    manufacturerData.keys.any(
        (id) => id == 0x20CA || id == 0x11CA || id == 0xF0FF || id & 0xFF == 0xC0);

/// The unit and resolution bits shared by two of the variants.
double? _okokKg(int raw, int props, {int? stones, int? pounds}) {
  final divider = switch ((props >> 1) & 3) {
    1 => 1.0,
    2 => 100.0,
    _ => 10.0,
  };
  return switch ((props >> 3) & 3) {
    0 => raw / divider,
    1 => raw / divider / 2, // jin
    2 => raw / divider * kgPerLb,
    _ => (stones ?? raw >> 8) * 14 * kgPerLb +
        (pounds ?? raw & 0xFF) / divider * kgPerLb,
  };
}

/// Reads an OKOK scale's broadcast. Null when there is no OKOK frame, it
/// fails its checksum, or the weight makes no sense.
ScaleReading? parseOkokAdvert(Map<int, List<int>> manufacturerData) {
  ScaleReading? done(double? kg, {bool stable = true, double? impedance}) =>
      kg == null || !_plausibleKg(kg)
          ? null
          : ScaleReading(
              weightKg: kg,
              stable: stable,
              impedanceOhm: impedance != null && impedance > 0 ? impedance : null,
            );

  int xor(List<int> v, int count, int seed) {
    var x = seed;
    for (var i = 0; i < count; i++) {
      x ^= v[i];
    }
    return x & 0xFF;
  }

  // "V20": 19 bytes, checksum, final flag, impedance.
  final v20 = manufacturerData[0x20CA];
  if (v20 != null && v20.length == 19) {
    if (xor(v20, 12, 0x20) != v20[12]) return null;
    final flags = v20[6];
    return done(
      _u16be(v20, 8) / (flags & 0x04 != 0 ? 100 : 10),
      stable: flags & 0x01 != 0,
      impedance: _u16be(v20, 10) / 10,
    );
  }

  // "V11": 23 bytes, checksum, unit bits, no final flag.
  final v11 = manufacturerData[0x11CA];
  if (v11 != null && v11.length == 23) {
    if (xor(v11, 16, 0xCA ^ 0x11) != v11[16]) return null;
    return done(_okokKg(_u16be(v11, 3), v11[9]));
  }

  // "VF0": weight only.
  final vf0 = manufacturerData[0xF0FF];
  if (vf0 != null && vf0.length >= 4) {
    return done(_u16le(vf0, 2) / 10);
  }

  // "C0": the company id's low byte is 0xC0.
  for (final e in manufacturerData.entries) {
    final v = e.value;
    if (e.key & 0xFF != 0xC0 || v.length < 13) continue;
    final props = v[6];
    return done(
      _okokKg(_u16be(v, 0), props, stones: v[0], pounds: v[1]),
      stable: props & 0x01 != 0,
      impedance: _u16be(v, 2) / 10,
    );
  }
  return null;
}

// ---------------------------------------------------------------------------
// Standard profiles
// ---------------------------------------------------------------------------

/// Weight Measurement (0x2A9D).
ScaleReading? parseWeightMeasurement(List<int> v) {
  if (v.length < 3) return null;
  final flags = v[0];
  final imperial = flags & 0x01 != 0;
  final raw = _u16le(v, 1);
  if (raw == 0xFFFF) return null; // "Measurement unsuccessful".
  final kg = imperial ? raw * 0.01 * kgPerLb : raw * 0.005;
  var i = 3;
  if (flags & 0x02 != 0) i += 7; // Time stamp.
  if (flags & 0x04 != 0) i += 1; // User.
  double? bmi;
  if (flags & 0x08 != 0 && i + 1 < v.length) {
    final b = _u16le(v, i) * 0.1;
    if (b > 0 && b < 100) bmi = b;
  }
  if (!_plausibleKg(kg)) return null;
  return ScaleReading(weightKg: kg, bmi: bmi);
}

/// Body Composition Measurement (0x2A9C): body fat, and the weight when
/// the scale includes it. The weight is 0 when it doesn't.
({double? bodyFatPct, double? weightKg, double? impedanceOhm})?
    parseBodyComposition(List<int> v) {
  if (v.length < 4) return null;
  final flags = _u16le(v, 0);
  final imperial = flags & 0x01 != 0;
  final fatRaw = _u16le(v, 2);
  if (fatRaw == 0xFFFF) return null;
  var i = 4;
  if (flags & 0x0002 != 0) i += 7; // Time stamp.
  if (flags & 0x0004 != 0) i += 1; // User.
  if (flags & 0x0008 != 0) i += 2; // Basal metabolism.
  if (flags & 0x0010 != 0) i += 2; // Muscle percentage.
  if (flags & 0x0020 != 0) i += 2; // Muscle mass.
  if (flags & 0x0040 != 0) i += 2; // Fat free mass.
  if (flags & 0x0080 != 0) i += 2; // Soft lean mass.
  if (flags & 0x0100 != 0) i += 2; // Body water mass.
  double? impedance;
  if (flags & 0x0200 != 0) {
    if (i + 1 < v.length) impedance = _u16le(v, i) * 0.1;
    i += 2;
  }
  double? kg;
  if (flags & 0x0400 != 0 && i + 1 < v.length) {
    final raw = _u16le(v, i);
    final w = imperial ? raw * 0.01 * kgPerLb : raw * 0.005;
    if (_plausibleKg(w)) kg = w;
  }
  final fat = fatRaw * 0.1;
  return (
    bodyFatPct: fat > 0 && fat < 80 ? fat : null,
    weightKg: kg,
    impedanceOhm: impedance,
  );
}
