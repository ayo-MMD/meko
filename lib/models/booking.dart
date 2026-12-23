/// A free appointment slot with the driver's mechanic.
class AppointmentSlot {
  const AppointmentSlot({required this.start, required this.end});

  /// Exactly as the database returned it; sent back unchanged when booking.
  final DateTime start;
  final DateTime end;

  factory AppointmentSlot.fromJson(Map<String, dynamic> json) =>
      AppointmentSlot(
        start: DateTime.parse(json['slot_start'] as String),
        end: DateTime.parse(json['slot_end'] as String),
      );
}

/// One trip's fuel economy (`fuel_logs` row).
class FuelLog {
  const FuelLog({
    required this.vehicleId,
    required this.mpg,
    required this.recordedAt,
    this.id,
    this.distanceMiles,
  });

  final String? id;
  final String vehicleId;

  /// UK (imperial) miles per gallon.
  final double mpg;
  final double? distanceMiles;
  final DateTime recordedAt;

  factory FuelLog.fromJson(Map<String, dynamic> json) => FuelLog(
    id: json['id'] as String?,
    vehicleId: json['vehicle_id'] as String? ?? '',
    mpg: (json['mpg'] as num?)?.toDouble() ?? 0,
    distanceMiles: (json['distance_miles'] as num?)?.toDouble(),
    recordedAt:
        DateTime.tryParse(json['recorded_at'] as String? ?? '') ??
        DateTime.now(),
  );
}

/// Real repair outcomes for a fault code, from mechanics' close-outs
/// (`dtc_repair_stats`). Averages are only present once there are 3 fixes.
class RepairStats {
  const RepairStats({
    required this.fixes,
    this.averageCostGbp,
    this.averageLabourMinutes,
    this.clearedPercent,
    this.mostCommonPart,
  });

  final int fixes;
  final double? averageCostGbp;
  final int? averageLabourMinutes;
  final int? clearedPercent;
  final String? mostCommonPart;

  bool get hasAverages => averageCostGbp != null;

  factory RepairStats.fromJson(Map<String, dynamic> json) => RepairStats(
    fixes: (json['fixes'] as num?)?.toInt() ?? 0,
    averageCostGbp: (json['average_cost_gbp'] as num?)?.toDouble(),
    averageLabourMinutes: (json['average_labour_minutes'] as num?)?.toInt(),
    clearedPercent: (json['cleared_percent'] as num?)?.toInt(),
    mostCommonPart: json['most_common_part'] as String?,
  );
}
