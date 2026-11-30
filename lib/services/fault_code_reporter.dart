import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/error_reporter.dart';
import '../models/diagnostic_trouble_code.dart';
import 'error_log_service.dart';
import 'notification_service.dart';
import 'webhook_service.dart';

/// Sends newly detected fault codes to the Make.com diagnostic scenario.
///
/// Contract with the scenario (see its blueprint): the webhook receives
///
/// ```json
/// { "vehicle_id": "<uuid>", "raw_codes": ["P0143", "U0100"] }
/// ```
///
/// iterates `raw_codes`, asks OpenAI for a description and severity per code,
/// and inserts one `notification` row per code for `vehicle_id`. Extra
/// fields (`dtcs`, `detected_at`) give the scenario more context without
/// affecting the current mappings.
///
/// Each code is sent once per vehicle: codes already sent this session, or
/// already present as unresolved `notification` rows, are skipped, so repeat
/// scans don't create duplicate notifications. A failed send is retried on
/// the next scan.
class FaultCodeReporter {
  FaultCodeReporter({
    Future<String?> Function()? vehicleIdResolver,
    Future<Set<String>> Function(String vehicleId, List<String> codes)?
    existingCodesLookup,
    Future<bool> Function(Map<String, dynamic> payload)? send,
    ErrorReporter? errorReporter,
    DateTime Function()? clock,
  }) : _vehicleIdResolver =
           vehicleIdResolver ?? NotificationService.currentVehicleId,
       _existingCodesLookup = existingCodesLookup ?? _openCodesInSupabase,
       _send =
           send ??
           ((payload) => WebhookService.dispatch(
             payload,
             // The scenario replies only after OpenAI has processed
             // every code.
             timeout: const Duration(minutes: 2),
           )),
       _reporter = errorReporter ?? ErrorLogService.log,
       _clock = clock ?? DateTime.now;

  /// Fault codes that already have an unresolved `notification` row.
  static Future<Set<String>> _openCodesInSupabase(
    String vehicleId,
    List<String> codes,
  ) async => {
    for (final n in await NotificationService.openNotifications(
      vehicleId,
      codes,
    ))
      n.code,
  };

  final Future<String?> Function() _vehicleIdResolver;
  final Future<Set<String>> Function(String vehicleId, List<String> codes)
  _existingCodesLookup;
  final Future<bool> Function(Map<String, dynamic> payload) _send;
  final ErrorReporter _reporter;
  final DateTime Function() _clock;

  /// `vehicleId|code` pairs already sent (or found in Supabase).
  final Set<String> _handled = {};

  /// Sends the codes in [dtcs] that haven't been reported yet for
  /// [vehicleId] (default: the resolver given to the constructor). Returns
  /// the codes sent (empty when there was nothing new or the send failed).
  /// Never throws.
  Future<List<String>> reportNew(
    List<DiagnosticTroubleCode> dtcs, {
    String? vehicleId,
  }) async {
    try {
      if (dtcs.isEmpty) return const [];

      vehicleId ??= await _vehicleIdResolver();
      if (vehicleId == null || vehicleId.isEmpty) {
        _report(
          'No vehicle linked to the signed-in customer; '
          '${dtcs.length} fault code(s) not sent to Make.com',
        );
        return const [];
      }

      final candidates = <String>[
        for (final code in {for (final dtc in dtcs) dtc.code})
          if (!_handled.contains('$vehicleId|$code')) code,
      ];
      if (candidates.isEmpty) return const [];

      Set<String> existing;
      try {
        existing = await _existingCodesLookup(vehicleId, candidates);
      } catch (e) {
        _report('Could not check existing notifications: $e');
        existing = const {};
      }
      _handled.addAll(candidates.map((code) => '$vehicleId|$code'));

      final fresh = candidates.where((c) => !existing.contains(c)).toList();
      if (existing.isNotEmpty) {
        debugPrint(
          'Make.com: skipping ${existing.length} code(s) that already have '
          'an open notification: ${existing.join(', ')}',
        );
      }
      if (fresh.isEmpty) return const [];

      debugPrint(
        'Make.com: sending ${fresh.length} new fault code(s) for vehicle '
        '$vehicleId: ${fresh.join(', ')}',
      );
      final sent = await _send({
        'vehicle_id': vehicleId,
        'raw_codes': fresh,
        'dtcs': [
          for (final dtc in dtcs)
            if (fresh.contains(dtc.code))
              {...dtc.toJson(), 'raw_hex': dtc.rawHex},
        ],
        'detected_at': _clock().toUtc().toIso8601String(),
      });
      if (!sent) {
        // Already logged by the sender; allow a retry on the next scan.
        _handled.removeAll(fresh.map((code) => '$vehicleId|$code'));
        return const [];
      }
      return fresh;
    } catch (e) {
      _report(e);
      return const [];
    }
  }

  /// Forgets what was sent (e.g. on sign-out).
  void reset() => _handled.clear();

  void _report(Object error) =>
      reportInBackground(_reporter, 'FaultCodeReporter.reportNew', error);
}
