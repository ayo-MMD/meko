import 'dart:convert';
import 'dart:io';

import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meko/services/webhook_service.dart';

/// Local stand-in for the Make.com webhook.
class FakeWebhook {
  FakeWebhook._(this._server);

  static Future<FakeWebhook> start({
    int status = 200,
    Duration delay = Duration.zero,
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final hook = FakeWebhook._(server);
    server.listen((request) async {
      hook.requests.add((
        method: request.method,
        contentType: request.headers.contentType?.mimeType,
        body: await utf8.decodeStream(request),
      ));
      await Future<void>.delayed(delay);
      request.response
        ..statusCode = status
        ..write('{"status": "success", "message": "All codes processed"}');
      await request.response.close();
    });
    return hook;
  }

  final HttpServer _server;
  final requests = <({String method, String? contentType, String body})>[];

  String get url => 'http://127.0.0.1:${_server.port}/hook';
  Future<void> close() => _server.close(force: true);
}

void main() {
  late List<String> logs;
  FakeWebhook? hook;

  setUp(() {
    logs = [];
    WebhookService.errorReporter = (context, error) async =>
        logs.add('$context: $error');
  });

  tearDown(() async => hook?.close());

  test('POSTs the JSON payload and returns true on 2xx', () async {
    hook = await FakeWebhook.start();
    dotenv.testLoad(fileInput: 'MAKE_WEBHOOK_URL=${hook!.url}');

    final ok = await WebhookService.dispatch({
      'vehicle_id': 'v-1',
      'raw_codes': ['P0143', 'U0100'],
    });

    expect(ok, isTrue);
    final request = hook!.requests.single;
    expect(request.method, 'POST');
    expect(request.contentType, 'application/json');
    expect(jsonDecode(request.body), {
      'vehicle_id': 'v-1',
      'raw_codes': ['P0143', 'U0100'],
    });
    expect(logs, isEmpty);
  });

  test('non-2xx reply returns false and logs status + body', () async {
    hook = await FakeWebhook.start(status: 500);
    dotenv.testLoad(fileInput: 'MAKE_WEBHOOK_URL=${hook!.url}');

    expect(await WebhookService.dispatch({'raw_codes': []}), isFalse);
    expect(logs.single, contains('HTTP 500'));
    expect(logs.single, contains('All codes processed'));
  });

  test('times out instead of hanging', () async {
    hook = await FakeWebhook.start(delay: const Duration(seconds: 2));
    dotenv.testLoad(fileInput: 'MAKE_WEBHOOK_URL=${hook!.url}');

    final stopwatch = Stopwatch()..start();
    final ok = await WebhookService.dispatch({
      'raw_codes': [],
    }, timeout: const Duration(milliseconds: 200));
    expect(ok, isFalse);
    expect(stopwatch.elapsed, lessThan(const Duration(seconds: 1)));
    expect(logs.single, contains('TimeoutException'));
  });

  test('missing MAKE_WEBHOOK_URL is logged, not thrown', () async {
    dotenv.testLoad(fileInput: 'OBD_TRANSPORT=tcp');
    expect(await WebhookService.dispatch({'raw_codes': []}), isFalse);
    expect(logs.single, contains('MAKE_WEBHOOK_URL is not set'));
  });
}
