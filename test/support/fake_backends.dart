import 'dart:async';

import 'package:meko/models/appointment.dart';
import 'package:meko/models/booking.dart';
import 'package:meko/models/enums.dart';
import 'package:meko/models/notification.dart';
import 'package:meko/models/repair_partner.dart';
import 'package:meko/services/appointment_service.dart';
import 'package:meko/services/fault_service.dart';
import 'package:meko/services/fuel_log_service.dart';

/// A `dtc_catalog` row as the database returns it.
Map<String, dynamic> catalogRow(
  String code, {
  String? title,
  String severity = 'MEDIUM',
  String source = 'seed_reference',
}) => {
  'code': code,
  'short_title': title ?? 'Title for $code',
  'severity': severity,
  'explanation': 'What $code means.',
  'symptoms': ['Symptom one', 'Symptom two'],
  'consequences_if_ignored': ['Gets worse'],
  'cost_fix_now_min': 80,
  'cost_fix_now_max': 160,
  'cost_if_ignored_min': 300,
  'cost_if_ignored_max': 750,
  'source': source,
};

/// A `dtc_catalog` row from the reference library (supabase/seed/
/// dtc_catalog.csv): meaning, symptoms, consequences and severity only. No
/// short title, costs or likely parts.
Map<String, dynamic> referenceRow(
  String code, {
  String severity = 'HIGH',
  List<String> symptoms = const ['Rough idling', 'Engine shaking'],
  List<String> consequences = const ['Can damage your engine'],
}) => {
  'code': code,
  'short_title': null,
  'severity': severity,
  'explanation': 'Your engine misfired on $code instead of running smoothly.',
  'symptoms': symptoms,
  'consequences_if_ignored': consequences,
  'cost_fix_now_min': null,
  'cost_fix_now_max': null,
  'cost_if_ignored_min': null,
  'cost_if_ignored_max': null,
  'likely_parts': <String>[],
  'source': 'seed_reference',
};

/// In-memory stand-in for `record_fault_scan`, the `dtc-explain` Edge
/// Function and `mark_faults_read`, with the same cache-first behaviour.
class FakeFaultBackend implements FaultBackend {
  /// `dtc_catalog` by code.
  final Map<String, Map<String, dynamic>> catalog = {};

  /// Open `notification` rows per vehicle, by code.
  final Map<String, Map<String, DtcNotification>> saved = {};

  final List<List<String>> recordCalls = [];
  final List<List<String>> explainCalls = [];
  final List<List<String>> markReadCalls = [];
  final List<String> loadCalls = [];

  /// When set, the AI call waits for it.
  Completer<void>? explainGate;

  /// The AI call throws (OpenAI down, no key…).
  bool explainFails = false;

  /// Codes the AI can explain; `null` = all.
  Set<String>? explainable;

  void addCatalog(String code, {String severity = 'MEDIUM', String? title}) =>
      catalog[code] = catalogRow(code, severity: severity, title: title);

  /// Puts an open fault on record for [vehicleId], as a previous scan would.
  DtcNotification addSaved(
    String vehicleId,
    String code, {
    String status = 'PENDING',
    bool isRead = false,
    Map<String, dynamic>? appointment,
  }) {
    final row = catalog[code] ?? catalogRow(code);
    final fault = DtcNotification.fromJson({
      'id': 'n-$code',
      'vehicle_id': vehicleId,
      'code': code,
      'raw_code': code,
      'severity': row['severity'],
      'status': status,
      'is_read': isRead,
      'created_at': '2026-12-20T10:00:00Z',
      'catalog': row,
      'appointment': ?appointment,
    });
    saved.putIfAbsent(vehicleId, () => {})[code] = fault;
    return fault;
  }

  @override
  Future<FaultScanResult> recordScan(
    String vehicleId,
    List<String> codes,
  ) async {
    recordCalls.add(List.of(codes));
    final faults = saved.putIfAbsent(vehicleId, () => {});
    for (final code in codes) {
      if (catalog.containsKey(code) && !faults.containsKey(code)) {
        addSaved(vehicleId, code);
      }
    }
    return FaultScanResult(
      faults: faults.values.toList(),
      missing: codes.where((c) => !catalog.containsKey(c)).toList()..sort(),
    );
  }

  @override
  Future<Set<String>> explainCodes(List<String> codes) async {
    explainCalls.add(List.of(codes));
    await explainGate?.future;
    if (explainFails) throw StateError('dtc-explain unavailable');
    final done = <String>{};
    for (final code in codes) {
      if (explainable == null || explainable!.contains(code)) {
        catalog[code] = catalogRow(
          code,
          title: 'AI title for $code',
          source: 'ai_generated',
        );
        done.add(code);
      }
    }
    return done;
  }

  @override
  Future<List<DtcNotification>> loadOpenFaults(String vehicleId) async {
    loadCalls.add(vehicleId);
    return saved[vehicleId]?.values.toList() ?? const [];
  }

  @override
  Future<void> markRead(List<String> notificationIds) async {
    markReadCalls.add(List.of(notificationIds));
  }
}

/// In-memory `fuel_logs`.
class FakeFuelLogBackend implements FuelLogBackend {
  final List<FuelLog> logs = [];

  @override
  Future<FuelLog> save(
    String vehicleId,
    double mpg,
    double distanceMiles,
  ) async {
    final log = FuelLog(
      id: 'f-${logs.length}',
      vehicleId: vehicleId,
      mpg: mpg,
      distanceMiles: distanceMiles,
      recordedAt: DateTime.now(),
    );
    logs.insert(0, log);
    return log;
  }

  @override
  Future<List<FuelLog>> list(String vehicleId, {int limit = 30}) async =>
      logs.where((l) => l.vehicleId == vehicleId).take(limit).toList();
}

/// In-memory mechanic, slots and appointments.
class FakeAppointmentBackend implements AppointmentBackend {
  FakeAppointmentBackend({this.partner, List<AppointmentSlot>? slots})
    : slots = slots ?? [];

  RepairPartner? partner;
  List<AppointmentSlot> slots;
  final List<Appointment> appointments = [];
  final List<Map<String, Object?>> bookings = [];
  final List<String> cancelled = [];
  final List<(String, int, String?)> reviews = [];

  /// Reason the next booking is refused with (e.g. `slot_unavailable`).
  String? refuseNextBooking;

  @override
  Future<RepairPartner?> repairPartner() async => partner;

  @override
  Future<List<AppointmentSlot>> availableSlots({int days = 14}) async =>
      List.of(slots);

  @override
  Future<String> book({
    required String vehicleId,
    required DateTime slotStart,
    required AppointmentLocation location,
    String? notificationId,
    String? title,
    String? address,
  }) async {
    if (refuseNextBooking case final reason?) {
      refuseNextBooking = null;
      slots.removeWhere((s) => s.start == slotStart);
      throw BookingException('refused', reason: reason);
    }
    bookings.add({
      'vehicle_id': vehicleId,
      'slot_start': slotStart,
      'location': location,
      'notification_id': notificationId,
      'title': title,
      'address': address,
    });
    final id = 'a-${bookings.length}';
    appointments.add(
      Appointment(
        id: id,
        scheduledDate: slotStart,
        mechanicId: partner?.mechanicId ?? 'm-1',
        customerId: 'c-1',
        vehicleId: vehicleId,
        notificationId: notificationId,
        title: title,
        locationType: location,
        locationAddress: address ?? partner?.address,
      ),
    );
    slots.removeWhere((s) => s.start == slotStart);
    return id;
  }

  @override
  Future<void> cancel(String appointmentId) async =>
      cancelled.add(appointmentId);

  @override
  Future<List<Appointment>> list() async => List.of(appointments);

  @override
  Future<void> submitReview(
    String appointmentId,
    int rating,
    String? comment,
  ) async => reviews.add((appointmentId, rating, comment));
}
