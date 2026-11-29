import 'enums.dart';

/// Data model for the `notification` table.
///
/// Named `DtcNotification` to avoid collision with Flutter's built-in
/// [Notification] widget class. Represents an OBD2 diagnostic trouble
/// code (DTC) detected on a vehicle.
///
/// Rows are written by the Make.com diagnostic scenario, which stores the
/// fault code (e.g. `P0420`) in `raw_code` and the AI's plain-language
/// explanation in `code`. [DtcNotification.fromJson] maps those back to
/// [code] and [description].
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
    this.description,
  });

  /// UUID primary key.
  final String id;

  final DateTime? createdAt;

  /// FK to the vehicle that reported this code.
  final String vehicleId;

  /// Human-readable or standardised fault code, e.g. "P0230".
  final String code;

  /// Timestamp when the fault was resolved (null = still active).
  final DateTime? resolvedAt;

  /// Severity classification.
  final NotificationSeverity severity;

  /// Current status of this notification.
  final NotificationStatus? status;

  /// Raw OBD2 hex code returned by the ECU.
  final String? rawCode;

  /// The AI's plain-language explanation of the fault, once analysed.
  final String? description;

  static final RegExp _dtcPattern = RegExp(r'^[PCBU][0-3][0-9A-F]{3}$');

  /// Whether this notification is still active (not yet resolved).
  bool get isActive =>
      status == NotificationStatus.pending || resolvedAt == null;

  factory DtcNotification.fromJson(Map<String, dynamic> json) {
    final codeColumn = (json['code'] as String? ?? '').trim();
    final rawColumn = (json['raw_code'] as String?)?.trim();

    // Scenario rows: DTC in raw_code, AI description in code.
    final isAnalysedRow =
        rawColumn != null &&
        _dtcPattern.hasMatch(rawColumn.toUpperCase()) &&
        !_dtcPattern.hasMatch(codeColumn.toUpperCase());

    return DtcNotification(
      id: json['id'] as String? ?? '',
      createdAt: json['created_at'] != null
          ? DateTime.tryParse(json['created_at'] as String)
          : null,
      vehicleId: json['vehicle_id'] as String? ?? '',
      code: isAnalysedRow ? rawColumn.toUpperCase() : codeColumn,
      description: isAnalysedRow && codeColumn.isNotEmpty ? codeColumn : null,
      resolvedAt: json['resolved_at'] != null
          ? DateTime.tryParse(json['resolved_at'] as String)
          : null,
      severity: NotificationSeverity.fromString(json['severity'] as String?),
      status: json['status'] != null
          ? NotificationStatus.fromString(json['status'] as String?)
          : null,
      rawCode: rawColumn,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'vehicle_id': vehicleId,
    'code': description ?? code,
    'resolved_at': resolvedAt?.toIso8601String(),
    'severity': severity.toJson,
    'status': status?.toJson,
    'raw_code': rawCode,
  };
}
