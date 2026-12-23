import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/appointment.dart';
import '../models/booking.dart';
import '../models/enums.dart';
import '../models/repair_partner.dart';
import 'supabase_service.dart';

/// Tells open screens (Appointments tab, Home) that bookings changed.
class AppointmentEvents {
  AppointmentEvents._();

  static final ValueNotifier<int> revision = ValueNotifier(0);

  static void changed() => revision.value++;
}

/// A booking action the database refused, with a user-facing [message].
class BookingException implements Exception {
  const BookingException(this.message, {this.reason});

  final String message;

  /// Machine-readable reason from the database (`slot_unavailable`,
  /// `fault_not_bookable`, `address_required`, `too_many_bookings`,
  /// `not_cancellable`, `not_reviewable`, `already_reviewed`), if any.
  final String? reason;

  bool get slotTaken => reason == 'slot_unavailable';

  @override
  String toString() => 'BookingException($reason): $message';
}

/// Appointments with the driver's mechanic. [SupabaseAppointmentBackend] in
/// the app; fakes in tests.
abstract interface class AppointmentBackend {
  /// The driver's mechanic (Repair Partner page), or `null` if none.
  Future<RepairPartner?> repairPartner();

  /// Free slots over the next [days] days.
  Future<List<AppointmentSlot>> availableSlots({int days});

  /// Books [slotStart] and returns the appointment id.
  /// Throws [BookingException] when the database refuses.
  Future<String> book({
    required String vehicleId,
    required DateTime slotStart,
    required AppointmentLocation location,
    String? notificationId,
    String? title,
    String? address,
  });

  Future<void> cancel(String appointmentId);

  /// The driver's appointments, newest first.
  Future<List<Appointment>> list();

  Future<void> submitReview(String appointmentId, int rating, String? comment);
}

/// Booking through the Supabase functions `get_available_slots`,
/// `book_appointment`, `cancel_appointment` and `submit_mechanic_review`.
class SupabaseAppointmentBackend implements AppointmentBackend {
  const SupabaseAppointmentBackend();

  static const String _columns =
      'id, created_at, scheduled_date, mechanic_id, customer_id, vehicle_id, '
      'status, notification_id, title, location_type, location_address, '
      'notification(code, raw_code), mechanic_reviews(rating)';

  SupabaseClient get _client => SupabaseService.client;

  @override
  Future<RepairPartner?> repairPartner() async {
    final result = await _client.rpc('get_repair_partner');
    return result is Map<String, dynamic>
        ? RepairPartner.fromJson(result)
        : null;
  }

  @override
  Future<List<AppointmentSlot>> availableSlots({int days = 14}) async {
    final rows = await _client.rpc(
      'get_available_slots',
      params: {'p_days': days},
    );
    return [
      for (final row in (rows as List? ?? const []))
        if (row is Map<String, dynamic>) AppointmentSlot.fromJson(row),
    ];
  }

  @override
  Future<String> book({
    required String vehicleId,
    required DateTime slotStart,
    required AppointmentLocation location,
    String? notificationId,
    String? title,
    String? address,
  }) => _guard(() async {
    final id = await _client.rpc(
      'book_appointment',
      params: {
        'p_vehicle_id': vehicleId,
        'p_slot_start': slotStart.toUtc().toIso8601String(),
        'p_notification_id': notificationId,
        'p_title': title,
        'p_location_type': location.toJson,
        'p_location_address': address,
      },
    );
    return id as String;
  });

  @override
  Future<void> cancel(String appointmentId) => _guard(
    () => _client.rpc(
      'cancel_appointment',
      params: {'p_appointment_id': appointmentId},
    ),
  );

  @override
  Future<List<Appointment>> list() async {
    final rows = await _client
        .from('appointment')
        .select(_columns)
        .order('scheduled_date', ascending: false);
    return [for (final row in rows) Appointment.fromJson(row)];
  }

  @override
  Future<void> submitReview(
    String appointmentId,
    int rating,
    String? comment,
  ) => _guard(
    () => _client.rpc(
      'submit_mechanic_review',
      params: {
        'p_appointment_id': appointmentId,
        'p_rating': rating,
        'p_comment': comment,
      },
    ),
  );

  /// Turns the database's refusals into [BookingException]s.
  static Future<T> _guard<T>(Future<T> Function() body) async {
    try {
      return await body();
    } on PostgrestException catch (e) {
      throw BookingException(e.message, reason: e.hint);
    }
  }
}
