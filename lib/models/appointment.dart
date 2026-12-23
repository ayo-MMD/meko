import 'enums.dart';

/// Data model for the `appointment` table: a booking with the customer's
/// mechanic, optionally for one of their faults.
class Appointment {
  const Appointment({
    required this.id,
    required this.scheduledDate,
    required this.mechanicId,
    required this.customerId,
    required this.vehicleId,
    this.createdAt,
    this.status = AppointmentStatus.upcoming,
    this.notificationId,
    this.title,
    this.locationType = AppointmentLocation.workshop,
    this.locationAddress,
    this.faultCode,
    this.reviewRating,
  });

  final String id;
  final DateTime? createdAt;

  /// Start of the slot (UTC from the database).
  final DateTime scheduledDate;
  final String mechanicId;
  final String customerId;
  final String vehicleId;
  final AppointmentStatus status;

  /// The fault this appointment is for, if any.
  final String? notificationId;

  /// e.g. "Catalytic converter efficiency low" or "Vehicle check-up".
  final String? title;
  final AppointmentLocation locationType;
  final String? locationAddress;

  /// Fault code of [notificationId], e.g. "P0420".
  final String? faultCode;

  /// The driver's rating of this appointment, once given.
  final int? reviewRating;

  String get displayTitle =>
      (title?.trim().isNotEmpty ?? false) ? title!.trim() : 'Vehicle check-up';

  bool get canCancel => status == AppointmentStatus.upcoming;

  bool get canReview =>
      status == AppointmentStatus.completed && reviewRating == null;

  static final RegExp _dtcPattern = RegExp(r'^[PCBU][0-3][0-9A-F]{3}$');

  /// Reads a row selected with
  /// `*, notification(code, raw_code), mechanic_reviews(rating)`.
  factory Appointment.fromJson(Map<String, dynamic> json) {
    String? faultCode;
    if (json['notification'] case final Map<String, dynamic> fault) {
      final code = (fault['code'] as String? ?? '').trim().toUpperCase();
      final raw = (fault['raw_code'] as String? ?? '').trim().toUpperCase();
      faultCode = _dtcPattern.hasMatch(code)
          ? code
          : (_dtcPattern.hasMatch(raw) ? raw : null);
    }
    int? rating;
    if (json['mechanic_reviews'] case final List reviews
        when reviews.isNotEmpty) {
      rating = ((reviews.first as Map)['rating'] as num?)?.toInt();
    }

    return Appointment(
      id: json['id'] as String? ?? '',
      createdAt: json['created_at'] != null
          ? DateTime.tryParse(json['created_at'] as String)
          : null,
      scheduledDate: DateTime.parse(json['scheduled_date'] as String),
      mechanicId: json['mechanic_id'] as String? ?? '',
      customerId: json['customer_id'] as String? ?? '',
      vehicleId: json['vehicle_id'] as String? ?? '',
      status: AppointmentStatus.fromString(json['status'] as String?),
      notificationId: json['notification_id'] as String?,
      title: json['title'] as String?,
      locationType: AppointmentLocation.fromString(
        json['location_type'] as String?,
      ),
      locationAddress: json['location_address'] as String?,
      faultCode: faultCode,
      reviewRating: rating,
    );
  }
}
