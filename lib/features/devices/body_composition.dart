/// BMI and body composition estimates from a weigh-in.
///
/// A body fat scale measures only two things: weight, and the electrical
/// resistance (impedance) between the feet. Everything else is worked out
/// from those two numbers and the person's height, age and sex, with
/// equations published from large studies:
///
///  * Fat-free mass: Sun et al. 2003, the NHANES III bioelectrical
///    impedance equations (height in cm, weight in kg, resistance in ohm).
///  * Body water: the same study's total body water equations.
///  * Skeletal muscle: Janssen et al. 2000.
///  * Resting energy: Katch-McArdle, from fat-free mass.
///
/// Those equations were made with hand-to-foot measurements; a foot-to-foot
/// scale reads a different path, so the results are estimates, best used
/// to follow a trend. Pure Dart, tested with plain numbers.
library;

enum BodySex { male, female }

/// What the estimates need to know about the person.
class BodyProfile {
  const BodyProfile({this.heightCm, this.birthYear, this.sex});

  final double? heightCm;
  final int? birthYear;
  final BodySex? sex;

  bool get isEmpty => heightCm == null && birthYear == null && sex == null;

  /// Age in whole years during [now]'s year (birthday unknown).
  int? ageAt(DateTime now) {
    final y = birthYear;
    if (y == null) return null;
    final age = now.year - y;
    return age >= 0 && age < 130 ? age : null;
  }

  /// Whether body composition can be worked out, given an impedance.
  bool get canEstimateComposition =>
      heightCm != null && birthYear != null && sex != null;

  BodyProfile copyWith({double? heightCm, int? birthYear, BodySex? sex}) =>
      BodyProfile(
        heightCm: heightCm ?? this.heightCm,
        birthYear: birthYear ?? this.birthYear,
        sex: sex ?? this.sex,
      );

  /// Every field is written, null when cleared: the vault keeps fields an
  /// item leaves out, so leaving one out would bring a cleared value back.
  Map<String, Object?> toJson() => {
        'heightCm': heightCm,
        'birthYear': birthYear,
        'sex': sex?.name,
      };

  static BodyProfile fromJson(Map<Object?, Object?> json) {
    final h = json['heightCm'];
    final y = json['birthYear'];
    final s = json['sex'];
    return BodyProfile(
      heightCm: h is num && isPlausibleHeight(h.toDouble()) ? h.toDouble() : null,
      birthYear: y is num ? y.toInt() : null,
      sex: BodySex.values.where((v) => v.name == s).firstOrNull,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is BodyProfile &&
      other.heightCm == heightCm &&
      other.birthYear == birthYear &&
      other.sex == sex;

  @override
  int get hashCode => Object.hash(heightCm, birthYear, sex);
}

bool isPlausibleHeight(double cm) => cm >= 50 && cm <= 250;

/// Body mass index, or null without a usable height.
double? bmiOf(double weightKg, double? heightCm) {
  if (heightCm == null || !isPlausibleHeight(heightCm) || weightKg <= 0) {
    return null;
  }
  final m = heightCm / 100;
  return weightKg / (m * m);
}

/// What a weigh-in adds up to. Fields are null when they can't be worked
/// out (no height, no impedance, or a number that makes no sense).
class BodyEstimate {
  const BodyEstimate({
    this.bmi,
    this.bodyFatPct,
    this.waterPct,
    this.muscleKg,
    this.restingKcal,
  });

  final double? bmi;
  final double? bodyFatPct;
  final double? waterPct;

  /// Skeletal muscle mass.
  final double? muscleKg;

  /// Energy the body uses at rest in a day.
  final double? restingKcal;

  bool get hasComposition => bodyFatPct != null;
}

/// The impedance range a person standing barefoot on a scale gives. Out
/// of it (socks, wet feet, a frame without a reading) nothing is guessed.
bool isPlausibleImpedance(double ohm) => ohm >= 200 && ohm <= 1200;

/// Works out what a weigh-in of [weightKg], with [impedanceOhm] when the
/// scale measured it, says for a person described by [profile].
BodyEstimate estimateBody({
  required double weightKg,
  double? impedanceOhm,
  required BodyProfile profile,
  required DateTime now,
}) {
  final height = profile.heightCm;
  final bmi = bmiOf(weightKg, height);
  final r = impedanceOhm;
  final age = profile.ageAt(now);
  final sex = profile.sex;
  if (bmi == null ||
      r == null ||
      !isPlausibleImpedance(r) ||
      age == null ||
      age < 18 ||
      sex == null) {
    // The equations were made for adults.
    return BodyEstimate(bmi: bmi);
  }
  final h2r = height! * height / r;
  final male = sex == BodySex.male;

  // Sun et al. 2003 (NHANES III).
  final ffm = male
      ? -10.678 + 0.262 * weightKg + 0.652 * h2r + 0.015 * r
      : -9.529 + 0.168 * weightKg + 0.696 * h2r + 0.016 * r;
  final water = male
      ? 1.203 + 0.449 * h2r + 0.176 * weightKg
      : 3.747 + 0.450 * h2r + 0.113 * weightKg;
  // Janssen et al. 2000.
  final muscle = 0.401 * h2r + (male ? 3.825 : 0) - 0.071 * age + 5.102;

  if (ffm <= 0 || ffm >= weightKg) return BodyEstimate(bmi: bmi);
  final fatPct = (weightKg - ffm) / weightKg * 100;
  // A body fat number out of the human range means the reading is off:
  // show none of it.
  if (fatPct < 3 || fatPct > 70) return BodyEstimate(bmi: bmi);
  final waterPct = water / weightKg * 100;
  return BodyEstimate(
    bmi: bmi,
    bodyFatPct: fatPct,
    waterPct: waterPct > 20 && waterPct < 80 ? waterPct : null,
    muscleKg: muscle > 5 && muscle < weightKg ? muscle : null,
    restingKcal: 370 + 21.6 * ffm, // Katch-McArdle.
  );
}
