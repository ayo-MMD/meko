/// Trip fuel economy from live OBD-II readings (UK miles per gallon).
///
/// Fuel use is estimated from the mass air flow (PID 0x10) of a petrol
/// engine running at the stoichiometric air/fuel ratio:
///
///   fuel (g/s) = MAF (g/s) / 14.7,  litres = grams / 745
///
/// Distance is integrated from vehicle speed (PID 0x0D). Diesel engines run
/// with a varying, much leaner mixture, so the MAF method would badly
/// under-report their economy: diesel cars get no estimate.
class FuelEconomyTracker {
  FuelEconomyTracker({
    this.maxGap = const Duration(seconds: 5),
    this.minimumMiles = 1,
  });

  /// Readings further apart than this are not integrated (link hiccup,
  /// app paused): the gap is skipped rather than guessed.
  final Duration maxGap;

  static const double petrolAirFuelRatio = 14.7;
  static const double petrolDensityGramsPerLitre = 745;
  static const double litresPerImperialGallon = 4.54609;
  static const double kmPerMile = 1.609344;

  /// Trips shorter than this (miles) are not worth logging.
  final double minimumMiles;

  /// Plausible range for a whole trip; anything else is a bad reading.
  static const double minimumMpg = 5;
  static const double maximumMpg = 150;

  double _distanceKm = 0;
  double _fuelLitres = 0;
  DateTime? _lastSampleAt;
  DateTime? _startedAt;

  /// Litres per hour burnt by a petrol engine at [mafGramsPerSecond].
  static double petrolLitresPerHour(double mafGramsPerSecond) =>
      mafGramsPerSecond /
      petrolAirFuelRatio /
      petrolDensityGramsPerLitre *
      3600;

  /// Adds one pair of readings taken at [at]. A `null` reading (e.g. `NO DATA`
  /// with the engine off) only moves the clock on.
  void addSample({
    required DateTime at,
    required int? speedKmh,
    required double? mafGramsPerSecond,
  }) {
    final last = _lastSampleAt;
    _lastSampleAt = at;
    if (speedKmh == null || mafGramsPerSecond == null) return;
    _startedAt ??= at;
    if (last == null) return;

    final elapsed = at.difference(last);
    if (elapsed <= Duration.zero || elapsed > maxGap) return;
    final hours = elapsed.inMicroseconds / Duration.microsecondsPerHour;
    _distanceKm += speedKmh * hours;
    _fuelLitres += petrolLitresPerHour(mafGramsPerSecond) * hours;
  }

  DateTime? get startedAt => _startedAt;

  double get distanceMiles => _distanceKm / kmPerMile;

  double get fuelLitres => _fuelLitres;

  /// Average UK MPG so far, or `null` before any fuel was used.
  double? get mpg {
    if (_fuelLitres <= 0) return null;
    return distanceMiles / (_fuelLitres / litresPerImperialGallon);
  }

  /// Long enough, with a believable result: worth saving.
  bool get isLoggable {
    final value = mpg;
    return distanceMiles >= minimumMiles &&
        value != null &&
        value >= minimumMpg &&
        value <= maximumMpg;
  }

  void reset() {
    _distanceKm = 0;
    _fuelLitres = 0;
    _lastSampleAt = null;
    _startedAt = null;
  }
}
