import 'package:flutter/foundation.dart';

import '../models/booking.dart';
import '../models/notification.dart';
import 'supabase_service.dart';

/// Result of `record_fault_scan`: the vehicle's open faults, and the codes
/// with no catalogue entry yet.
class FaultScanResult {
  const FaultScanResult({required this.faults, required this.missing});

  final List<DtcNotification> faults;

  /// Codes to send to the `dtc-explain` Edge Function.
  final List<String> missing;

  factory FaultScanResult.fromJson(Object? json) {
    final map = json is Map<String, dynamic> ? json : const <String, dynamic>{};
    return FaultScanResult(
      faults: parseFaults(map['faults']),
      missing: [
        for (final code in (map['missing'] as List? ?? const []))
          if (code is String) code,
      ],
    );
  }

  static List<DtcNotification> parseFaults(Object? json) => [
    for (final row in (json is List ? json : const []))
      if (row is Map<String, dynamic>) DtcNotification.fromJson(row),
  ];
}

/// Where fault data lives. [SupabaseFaultBackend] in the app; fakes in tests.
abstract interface class FaultBackend {
  /// Saves the scanned [codes] against [vehicleId] (catalogued ones become
  /// faults straight away) and returns the vehicle's open faults.
  Future<FaultScanResult> recordScan(String vehicleId, List<String> codes);

  /// Asks the `dtc-explain` Edge Function (OpenAI) to catalogue [codes].
  /// Returns the codes that are now in the catalogue. Throws on failure.
  Future<Set<String>> explainCodes(List<String> codes);

  /// Open faults of [vehicleId] (Home / Fault list before any scan).
  Future<List<DtcNotification>> loadOpenFaults(String vehicleId);

  /// Marks faults as read (unread badge).
  Future<void> markRead(List<String> notificationIds);
}

/// Cache-first fault lookup backed by Supabase (see
/// `supabase/migrations/20261221130000_fault_catalog_appointments_fuel.sql`
/// and `supabase/functions/dtc-explain`).
class SupabaseFaultBackend implements FaultBackend {
  const SupabaseFaultBackend();

  /// The Edge Function accepts at most this many codes per request.
  static const int explainBatchSize = 10;

  @override
  Future<FaultScanResult> recordScan(
    String vehicleId,
    List<String> codes,
  ) async {
    final result = await SupabaseService.client.rpc(
      'record_fault_scan',
      params: {'p_vehicle_id': vehicleId, 'p_codes': codes},
    );
    return FaultScanResult.fromJson(result);
  }

  @override
  Future<Set<String>> explainCodes(List<String> codes) async {
    final catalogued = <String>{};
    for (var i = 0; i < codes.length; i += explainBatchSize) {
      final batch = codes.sublist(
        i,
        (i + explainBatchSize).clamp(0, codes.length),
      );
      final response = await SupabaseService.client.functions.invoke(
        'dtc-explain',
        body: {'codes': batch},
      );
      final data = response.data;
      if (data is Map<String, dynamic>) {
        for (final key in const ['created', 'existing']) {
          for (final code in (data[key] as List? ?? const [])) {
            if (code is String) catalogued.add(code);
          }
        }
        if ((data['failed'] as List?)?.isNotEmpty ?? false) {
          debugPrint('dtc-explain could not explain: ${data['failed']}');
        }
      }
    }
    return catalogued;
  }

  @override
  Future<List<DtcNotification>> loadOpenFaults(String vehicleId) async {
    final result = await SupabaseService.client.rpc(
      'get_vehicle_faults',
      params: {'p_vehicle_id': vehicleId},
    );
    return FaultScanResult.parseFaults(result);
  }

  @override
  Future<void> markRead(List<String> notificationIds) async {
    if (notificationIds.isEmpty) return;
    await SupabaseService.client.rpc(
      'mark_faults_read',
      params: {'p_ids': notificationIds},
    );
  }

  /// Real repair outcomes for [code] from mechanics' close-outs, or `null`
  /// when unavailable.
  static Future<RepairStats?> repairStats(String code) async {
    if (!SupabaseService.isReady) return null;
    try {
      final result = await SupabaseService.client.rpc(
        'dtc_repair_stats',
        params: {'p_code': code},
      );
      return result is Map<String, dynamic>
          ? RepairStats.fromJson(result)
          : null;
    } catch (e) {
      debugPrint('dtc_repair_stats failed: $e');
      return null;
    }
  }
}
