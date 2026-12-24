import 'enums.dart';

/// A row of the `dtc_catalog` table: the plain-English explanation of one
/// OBD-II fault code, shared by every car that reports it.
///
/// Entries are added by hand ([DtcSource.seedReference]), generated once by
/// the `dtc-explain` Edge Function on the first scan of an unknown code
/// ([DtcSource.aiGenerated]) or checked by a mechanic
/// ([DtcSource.mechanicVerified]). Costs are in GBP.
///
/// The cost the driver sees comes from [CostEstimate], not straight from
/// [costFixNowMin] / [costFixNowMax].
class DtcCatalogEntry {
  const DtcCatalogEntry({
    required this.code,
    this.shortTitle,
    required this.severity,
    required this.explanation,
    this.symptoms = const [],
    this.consequencesIfIgnored = const [],
    this.costFixNowMin,
    this.costFixNowMax,
    this.costIfIgnoredMin,
    this.costIfIgnoredMax,
    this.likelyParts = const [],
    this.source = DtcSource.seedReference,
    this.updatedAt,
  });

  final String code;

  /// e.g. "System too lean (Bank 1)". `null` for entries without one (the
  /// reference library from the CSV has none): show [explanation] instead.
  final String? shortTitle;
  final NotificationSeverity severity;

  /// Opening paragraph: what the code means. Empty if missing.
  final String explanation;

  /// What the driver may notice.
  final List<String> symptoms;

  /// What can happen if they keep driving without fixing it.
  final List<String> consequencesIfIgnored;

  final double? costFixNowMin;
  final double? costFixNowMax;
  final double? costIfIgnoredMin;
  final double? costIfIgnoredMax;

  /// Parts the usual repair needs (`parts_catalog` names).
  final List<String> likelyParts;
  final DtcSource source;
  final DateTime? updatedAt;

  factory DtcCatalogEntry.fromJson(Map<String, dynamic> json) {
    return DtcCatalogEntry(
      code: (json['code'] as String? ?? '').toUpperCase(),
      shortTitle: _text(json['short_title']),
      severity: NotificationSeverity.fromString(json['severity'] as String?),
      explanation: (json['explanation'] as String? ?? '').trim(),
      symptoms: _strings(json['symptoms']),
      consequencesIfIgnored: _strings(json['consequences_if_ignored']),
      costFixNowMin: _number(json['cost_fix_now_min']),
      costFixNowMax: _number(json['cost_fix_now_max']),
      costIfIgnoredMin: _number(json['cost_if_ignored_min']),
      costIfIgnoredMax: _number(json['cost_if_ignored_max']),
      likelyParts: _strings(json['likely_parts']),
      source: DtcSource.fromString(json['source'] as String?),
      updatedAt: json['updated_at'] is String
          ? DateTime.tryParse(json['updated_at'] as String)
          : null,
    );
  }
}

/// What fixing a fault now is likely to cost, and how that was worked out
/// (`cost_estimate` from `get_vehicle_faults`). GBP including VAT.
class CostEstimate {
  const CostEstimate({
    this.min,
    this.max,
    required this.basis,
    this.parts = const [],
  });

  final double? min;
  final double? max;
  final CostBasis basis;

  /// The parts priced, for [CostBasis.mechanicRates].
  final List<String> parts;

  /// `null` when there is no figure.
  static CostEstimate? fromJson(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    final min = _number(json['min']);
    final max = _number(json['max']);
    if (min == null && max == null) return null;
    return CostEstimate(
      min: min,
      max: max,
      basis: CostBasis.fromString(json['basis'] as String?),
      parts: _strings(json['parts']),
    );
  }

  /// The catalogue's own cost, for faults read without a server estimate.
  static CostEstimate? fromCatalog(DtcCatalogEntry? entry) {
    if (entry == null) return null;
    if (entry.costFixNowMin == null && entry.costFixNowMax == null) {
      return null;
    }
    return CostEstimate(
      min: entry.costFixNowMin,
      max: entry.costFixNowMax,
      basis: entry.source == DtcSource.aiGenerated
          ? CostBasis.aiEstimate
          : CostBasis.catalogue,
    );
  }
}

/// Trimmed text, or `null` when missing or blank.
String? _text(Object? value) {
  final text = value is String ? value.trim() : null;
  return text == null || text.isEmpty ? null : text;
}

List<String> _strings(Object? value) => value is List
    ? value
          .whereType<String>()
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList()
    : const [];

double? _number(Object? value) => switch (value) {
  final num n => n.toDouble(),
  final String s => double.tryParse(s),
  _ => null,
};
