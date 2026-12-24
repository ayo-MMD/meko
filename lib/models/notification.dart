import 'dtc_catalog_entry.dart';
import 'enums.dart';

/// The appointment booked for a fault (from `get_vehicle_faults`).
class FaultAppointment {
  const FaultAppointment({
    required this.id,
    required this.scheduledDate,
    required this.status,
  });

  final String id;
  final DateTime scheduledDate;
  final AppointmentStatus status;

  static FaultAppointment? fromJson(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    final date = DateTime.tryParse(json['scheduled_date'] as String? ?? '');
    final id = json['id'] as String?;
    if (date == null || id == null) return null;
    return FaultAppointment(
      id: id,
      scheduledDate: date,
      status: AppointmentStatus.fromString(json['status'] as String?),
    );
  }
}

/// A fault (row of the `notification` table) on one of the driver's cars.
///
/// Named `DtcNotification` to avoid collision with Flutter's built-in
/// [Notification] widget class.
///
/// Faults read through `record_fault_scan` / `get_vehicle_faults` carry
/// their [catalog] entry (the plain-English explanation) and any booked
/// [appointment]. Rows written by the old Make.com scenario keep their layout
/// (code in `raw_code`, AI text in `code`); the AI text is
/// [legacyDescription].
class DtcNotification {
  const DtcNotification({
    required this.id,
    required this.vehicleId,
    required this.code,
    required this.severity,
    this.createdAt,
    this.resolvedAt,
    this.status,
    this.rawCode,
    this.isRead = false,
    this.catalog,
    this.costEstimate,
    this.legacyDescription,
    this.appointment,
    this.isRecorded = true,
  });

  /// UUID primary key (`obd-…` for codes not saved yet).
  final String id;

  final DateTime? createdAt;

  /// FK to the vehicle that reported this code.
  final String vehicleId;

  /// Standard fault code, e.g. "P0420".
  final String code;

  /// Timestamp when the fault was resolved (null = still active).
  final DateTime? resolvedAt;

  final NotificationSeverity severity;

  /// PENDING (not booked), BOOKED or RESOLVED.
  final NotificationStatus? status;

  final String? rawCode;

  /// Opened by the driver (drives the unread badge).
  final bool isRead;

  /// Plain-English explanation, once the code is in `dtc_catalog`.
  final DtcCatalogEntry? catalog;

  /// What fixing it now is likely to cost (worked out by the server for the
  /// driver's mechanic).
  final CostEstimate? costEstimate;

  /// AI text on rows written by the Make.com scenario.
  final String? legacyDescription;

  /// Live appointment booked for this fault.
  final FaultAppointment? appointment;

  /// `false` for codes from the current scan that are not saved yet (no
  /// analysis yet, can't be booked).
  final bool isRecorded;

  static final RegExp _dtcPattern = RegExp(r'^[PCBU][0-3][0-9A-F]{3}$');

  /// The catalogue's short title, when it has one ("Catalyst below
  /// threshold"). `null` for codes explained only in [catalog]'s
  /// explanation, and for Make.com rows.
  String? get title => catalog?.shortTitle;

  /// Plain-English description for lists, once the code has been analysed:
  /// the short title, else the catalogue explanation, else the Make.com text.
  String? get description {
    final explanation = catalog?.explanation.trim();
    return catalog?.shortTitle ??
        (explanation == null || explanation.isEmpty ? null : explanation) ??
        legacyDescription;
  }

  bool get hasAnalysis => description != null;

  /// Whether this notification is still active (not yet resolved).
  bool get isActive =>
      status != NotificationStatus.resolved && resolvedAt == null;

  bool get isBooked =>
      status == NotificationStatus.booked || appointment != null;

  /// Can be booked in for repair from the app.
  bool get canBook => isRecorded && isActive && !isBooked;

  DtcNotification copyWith({bool? isRead, NotificationStatus? status}) =>
      DtcNotification(
        id: id,
        vehicleId: vehicleId,
        code: code,
        severity: severity,
        createdAt: createdAt,
        resolvedAt: resolvedAt,
        status: status ?? this.status,
        rawCode: rawCode,
        isRead: isRead ?? this.isRead,
        catalog: catalog,
        costEstimate: costEstimate,
        legacyDescription: legacyDescription,
        appointment: appointment,
        isRecorded: isRecorded,
      );

  factory DtcNotification.fromJson(Map<String, dynamic> json) {
    final codeColumn = (json['code'] as String? ?? '').trim();
    final rawColumn = (json['raw_code'] as String?)?.trim();

    // Make.com rows: DTC in raw_code, AI description in code.
    final isMakeRow =
        rawColumn != null &&
        _dtcPattern.hasMatch(rawColumn.toUpperCase()) &&
        !_dtcPattern.hasMatch(codeColumn.toUpperCase());

    final catalogJson = json['catalog'];
    final catalog = catalogJson is Map<String, dynamic>
        ? DtcCatalogEntry.fromJson(catalogJson)
        : null;
    final legacyColumn = (json['legacy_description'] as String?)?.trim();
    final legacy = legacyColumn != null && legacyColumn.isNotEmpty
        ? legacyColumn
        : (isMakeRow && codeColumn.isNotEmpty ? codeColumn : null);

    return DtcNotification(
      id: json['id'] as String? ?? '',
      createdAt: json['created_at'] != null
          ? DateTime.tryParse(json['created_at'] as String)
          : null,
      vehicleId: json['vehicle_id'] as String? ?? '',
      code: isMakeRow ? rawColumn.toUpperCase() : codeColumn.toUpperCase(),
      resolvedAt: json['resolved_at'] != null
          ? DateTime.tryParse(json['resolved_at'] as String)
          : null,
      severity: NotificationSeverity.fromString(json['severity'] as String?),
      status: json['status'] != null
          ? NotificationStatus.fromString(json['status'] as String?)
          : null,
      rawCode: rawColumn,
      isRead: json['is_read'] == true,
      catalog: catalog,
      // Servers from before the parts formula send no cost_estimate: use the
      // catalogue's own cost then.
      costEstimate: json.containsKey('cost_estimate')
          ? CostEstimate.fromJson(json['cost_estimate'])
          : CostEstimate.fromCatalog(catalog),
      legacyDescription: legacy,
      appointment: FaultAppointment.fromJson(json['appointment']),
    );
  }
}
