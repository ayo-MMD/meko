/// One opening-hours range of the mechanic (workshop local time).
class OpeningHours {
  const OpeningHours({
    required this.weekday,
    required this.start,
    required this.end,
    this.slotMinutes = 60,
  });

  /// 1 = Monday … 7 = Sunday (same as [DateTime.weekday]).
  final int weekday;

  /// "09:00".
  final String start;
  final String end;
  final int slotMinutes;

  factory OpeningHours.fromJson(Map<String, dynamic> json) => OpeningHours(
    weekday: (json['weekday'] as num?)?.toInt() ?? 1,
    start: json['start_time'] as String? ?? '',
    end: json['end_time'] as String? ?? '',
    slotMinutes: (json['slot_minutes'] as num?)?.toInt() ?? 60,
  );
}

/// The driver's mechanic, from `get_repair_partner()` (Repair Partner page).
class RepairPartner {
  const RepairPartner({
    required this.mechanicId,
    required this.brandName,
    this.logoUrl,
    this.primaryColor,
    this.address,
    this.phone,
    this.email,
    this.websiteUrl,
    this.averageRating,
    this.totalReviews = 0,
    this.ratingCounts = const {},
    this.openingHours = const [],
  });

  final String mechanicId;
  final String brandName;
  final String? logoUrl;

  /// Brand colour, e.g. "#6E1010".
  final String? primaryColor;
  final String? address;
  final String? phone;
  final String? email;
  final String? websiteUrl;

  /// 1.0–5.0, `null` until someone has left a rating.
  final double? averageRating;
  final int totalReviews;

  /// Number of ratings per star (1–5).
  final Map<int, int> ratingCounts;
  final List<OpeningHours> openingHours;

  bool get acceptsBookings => openingHours.isNotEmpty;

  factory RepairPartner.fromJson(Map<String, dynamic> json) {
    final counts = <int, int>{};
    if (json['rating_counts'] case final Map<String, dynamic> raw) {
      for (final entry in raw.entries) {
        final star = int.tryParse(entry.key);
        if (star != null) counts[star] = (entry.value as num?)?.toInt() ?? 0;
      }
    }
    String? text(String key) {
      final value = (json[key] as String?)?.trim();
      return value == null || value.isEmpty ? null : value;
    }

    return RepairPartner(
      mechanicId: json['mechanic_id'] as String? ?? '',
      brandName: text('brand_name') ?? 'Your mechanic',
      logoUrl: text('logo_url'),
      primaryColor: text('primary_color'),
      address: text('address'),
      phone: text('phone'),
      email: text('email'),
      websiteUrl: text('website_url'),
      averageRating: (json['average_rating'] as num?)?.toDouble(),
      totalReviews: (json['total_reviews'] as num?)?.toInt() ?? 0,
      ratingCounts: counts,
      openingHours: [
        for (final row in (json['opening_hours'] as List? ?? const []))
          if (row is Map<String, dynamic>) OpeningHours.fromJson(row),
      ],
    );
  }
}
