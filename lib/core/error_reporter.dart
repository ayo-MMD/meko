import 'dart:async';

import 'package:flutter/foundation.dart';

/// Signature of a silent error sink.
///
/// The production implementation is `ErrorLogService.log`, which prints the
/// error locally and inserts it into the Supabase `error_logs` table inside
/// its own `try/catch`. Tests inject a recording fake instead.
typedef ErrorReporter = Future<void> Function(String context, Object error);

/// Dispatches [error] to [reporter] without awaiting the result.
///
/// OBD command loops must never stall on a network round-trip to Supabase
/// (the device may well be offline in a workshop), and a misbehaving reporter
/// must never surface as an unhandled asynchronous error.
void reportInBackground(ErrorReporter reporter, String context, Object error) {
  unawaited(
    Future<void>.sync(() => reporter(context, error)).catchError((Object e) {
      debugPrint('ErrorReporter itself failed while reporting [$context]: $e');
    }),
  );
}
