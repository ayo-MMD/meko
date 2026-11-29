import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:http/http.dart' as http;

import '../core/env_config.dart';
import '../core/error_reporter.dart';
import 'error_log_service.dart';

/// Service for dispatching events to Make.com webhooks.
///
/// Uses the `http` package as specified in SKILL.md §2. Never throws: every
/// failure (missing URL, timeout, non-2xx reply, network error) is printed
/// and logged to Supabase `error_logs` in the background, and reported to
/// the caller as `false`.
class WebhookService {
  WebhookService._();

  /// Silent error sink (print + `error_logs`). Replaceable in tests.
  @visibleForTesting
  static ErrorReporter errorReporter = ErrorLogService.log;

  /// Send a JSON payload to the configured Make.com webhook URL.
  ///
  /// Returns `true` if the webhook responds with a 2xx status code within
  /// [timeout]. Make scenarios that end in a "Webhook response" module only
  /// reply once every module has run, so allow for that in [timeout].
  static Future<bool> dispatch(
    Map<String, dynamic> payload, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    try {
      final url = dotenv.isInitialized
          ? dotenv.maybeGet(EnvConfig.makeWebhookUrl)?.trim()
          : null;
      if (url == null || url.isEmpty) {
        _report('${EnvConfig.makeWebhookUrl} is not set in .env');
        return false;
      }

      final response = await http
          .post(
            Uri.parse(url),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode(payload),
          )
          .timeout(timeout);

      final ok = response.statusCode >= 200 && response.statusCode < 300;
      if (!ok) {
        _report(
          'Make.com webhook returned HTTP ${response.statusCode}: '
          '${_truncate(response.body)}',
        );
      } else {
        debugPrint(
          'Make.com webhook: HTTP ${response.statusCode} '
          '${_truncate(response.body)}',
        );
      }
      return ok;
    } catch (e) {
      _report(e);
      return false;
    }
  }

  static String _truncate(String text, [int max = 300]) =>
      text.length <= max ? text : '${text.substring(0, max)}…';

  static void _report(Object error) =>
      reportInBackground(errorReporter, 'WebhookService.dispatch', error);
}
