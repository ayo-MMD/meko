import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meko/models/obd_result.dart';
import 'package:meko/services/obd_service.dart';
import 'package:meko/transports/elm_stream_transport.dart';
import 'package:meko/transports/obd_transport.dart';
import 'package:meko/transports/tcp_obd_transport.dart';

import 'support/fake_elm_server.dart';

/// Drives [ElmStreamTransport] (the framing shared by BLE and TCP)
/// deterministically: the test decides exactly which bytes arrive and when.
class FakeChannelTransport extends ElmStreamTransport {
  FakeChannelTransport({
    super.errorReporter,
    super.staleResponseGracePeriod = const Duration(milliseconds: 200),
  });

  final List<String> writes = [];
  void Function(String command)? onWrite;
  bool failOpen = false;
  int closeCalls = 0;

  @override
  String get description => 'Fake channel';

  @override
  Future<void> openChannel() async {
    if (failOpen) throw const SocketException('Connection refused');
  }

  @override
  Future<void> closeChannel() async => closeCalls++;

  @override
  Future<void> writeBytes(Uint8List bytes) async {
    final text = ascii.decode(bytes);
    writes.add(text);
    onWrite?.call(text.trim());
  }

  /// Delivers [text] as one notification.
  void push(String text) => handleIncomingBytes(latin1.encode(text));

  /// Delivers raw [bytes] as one notification.
  void pushBytes(List<int> bytes) => handleIncomingBytes(bytes);

  /// Delivers [text] in [size]-byte notifications (e.g. 20-byte BLE MTU).
  void pushChunked(String text, int size) {
    final bytes = latin1.encode(text);
    for (var i = 0; i < bytes.length; i += size) {
      handleIncomingBytes(bytes.sublist(i, (i + size).clamp(0, bytes.length)));
    }
  }

  void drop([Object? cause]) => handleChannelClosed(cause);
}

void main() {
  late List<String> logs;
  Future<void> record(String context, Object error) async =>
      logs.add('$context: $error');

  setUp(() => logs = []);

  // ===========================================================================
  // ElmStreamTransport framing (shared by BleObdTransport and TcpObdTransport)
  // ===========================================================================
  group('ElmStreamTransport framing', () {
    late FakeChannelTransport transport;

    setUp(() async {
      transport = FakeChannelTransport(errorReporter: record);
      await transport.connect();
    });

    tearDown(() => transport.dispose());

    test('writes the command terminated by CR', () async {
      transport.onWrite = (_) =>
          scheduleMicrotask(() => transport.push('OK\r\r>'));
      await transport.sendCommand('ATE0');
      expect(transport.writes, ['ATE0\r']);
    });

    test(
      'accumulates 3-byte notifications until ">" and strips CR/whitespace',
      () async {
        transport.onWrite = (_) => scheduleMicrotask(
          () =>
              transport.pushChunked('SEARCHING...\r41 00 BE 3F A8 13 \r\r>', 3),
        );
        expect(
          await transport.sendCommand('0100'),
          'SEARCHING...\n41 00 BE 3F A8 13',
        );
      },
    );

    test('ignores NUL bytes and unsolicited idle prompts', () async {
      transport.push('>');
      transport.onWrite = (_) => scheduleMicrotask(() {
        transport.pushBytes([0x00, 0x00]);
        transport.push('ELM327 v1.5\r\r>');
      });
      expect(await transport.sendCommand('ATZ'), 'ELM327 v1.5');
    });

    test('timeout reports partial text; the late frame is discarded', () async {
      transport.onWrite = (cmd) {
        if (cmd == '010C') scheduleMicrotask(() => transport.push('41 0C'));
        if (cmd == '0105') {
          scheduleMicrotask(() => transport.push('41 05 7B\r\r>'));
        }
      };

      await expectLater(
        transport.sendCommand(
          '010C',
          timeout: const Duration(milliseconds: 30),
        ),
        throwsA(
          isA<ObdTimeoutException>()
              .having((e) => e.partialResponse, 'partialResponse', '41 0C')
              .having((e) => e.command, 'command', '010C'),
        ),
      );

      transport.push(' 1A F8\r\r>'); // the adapter finally finishes 010C
      expect(await transport.sendCommand('0105'), '41 05 7B');
    });

    test('next command waits for a late frame before writing', () async {
      transport.onWrite = (cmd) {
        if (cmd == '0105') {
          scheduleMicrotask(() => transport.push('41 05 7B\r\r>'));
        }
      };
      await expectLater(
        transport.sendCommand(
          '010C',
          timeout: const Duration(milliseconds: 20),
        ),
        throwsA(isA<ObdTimeoutException>()),
      );

      final next = transport.sendCommand('0105');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(transport.writes, ['010C\r'], reason: 'held back during grace');

      transport.push('41 0C 1A F8\r\r>');
      expect(await next, '41 05 7B');
      expect(transport.writes, ['010C\r', '0105\r']);
    });

    test('resynchronises when the late frame never arrives', () async {
      transport.onWrite = (cmd) {
        if (cmd == 'ATE0') scheduleMicrotask(() => transport.push('OK\r\r>'));
      };
      await expectLater(
        transport.sendCommand('ATZ', timeout: const Duration(milliseconds: 20)),
        throwsA(isA<ObdTimeoutException>()),
      );
      expect(await transport.sendCommand('ATE0'), 'OK');
    });

    test(
      'link drop fails the in-flight command immediately and is logged',
      () async {
        final states = <ObdConnectionState>[];
        final sub = transport.stateChanges.listen(states.add);
        transport.onWrite = (_) => Timer(
          const Duration(milliseconds: 5),
          () => transport.drop('peer reset'),
        );

        final stopwatch = Stopwatch()..start();
        await expectLater(
          transport.sendCommand('03', timeout: const Duration(seconds: 5)),
          throwsA(isA<ObdDisconnectedException>()),
        );
        expect(stopwatch.elapsed, lessThan(const Duration(seconds: 1)));
        await pumpEventQueue();

        expect(transport.state, ObdConnectionState.disconnected);
        expect(states, [ObdConnectionState.disconnected]);
        expect(
          logs.single,
          contains('Unexpected disconnect from Fake channel: peer reset'),
        );
        await sub.cancel();
      },
    );

    test('sendCommand on a closed link throws without writing', () async {
      await transport.disconnect();
      await expectLater(
        transport.sendCommand('03'),
        throwsA(isA<ObdDisconnectedException>()),
      );
      expect(transport.writes, isEmpty);
    });

    test('disconnect() fails an in-flight command', () async {
      final pending = expectLater(
        transport.sendCommand('03'),
        throwsA(isA<ObdDisconnectedException>()),
      );
      await pumpEventQueue();
      await transport.disconnect();
      await pending;
      expect(logs, isEmpty, reason: 'requested disconnects are not errors');
    });

    test(
      'concurrent commands: next write only after the previous prompt',
      () async {
        final first = transport.sendCommand('ATZ');
        final second = transport.sendCommand('ATE0');
        await pumpEventQueue();
        expect(transport.writes, ['ATZ\r']);

        transport.push('ELM327 v1.5\r\r>');
        expect(await first, 'ELM327 v1.5');
        await pumpEventQueue();
        expect(transport.writes, ['ATZ\r', 'ATE0\r']);

        transport.push('OK\r\r>');
        expect(await second, 'OK');
      },
    );
  });

  test(
    'connect failure: ObdConnectionException, state reset, cleanup run',
    () async {
      final transport = FakeChannelTransport(errorReporter: record)
        ..failOpen = true;
      await expectLater(
        transport.connect(),
        throwsA(
          isA<ObdConnectionException>().having(
            (e) => e.cause,
            'cause',
            isA<SocketException>(),
          ),
        ),
      );
      expect(transport.state, ObdConnectionState.disconnected);
      expect(transport.closeCalls, 1);
      await transport.dispose();
    },
  );

  // ===========================================================================
  // TcpObdTransport against an in-process fake ELM327 (real loopback socket)
  // ===========================================================================
  group('TcpObdTransport (loopback socket)', () {
    FakeElmServer? server;
    TcpObdTransport? transport;

    tearDown(() async {
      await transport?.dispose();
      await server?.close();
      transport = null;
      server = null;
    });

    Future<TcpObdTransport> connectTo(FakeElmServer s) async {
      final t = TcpObdTransport(port: s.port, errorReporter: record);
      await t.connect();
      return transport = t;
    }

    test('frames byte-at-a-time replies, including echo', () async {
      server = await FakeElmServer.start({
        'ATZ': const FakeReply.text('\rELM327 v1.5'),
        'ATE0': const FakeReply.text('OK'),
      }, echo: true);
      final t = await connectTo(server!);

      expect(t.isConnected, isTrue);
      expect(await t.sendCommand('ATZ'), 'ATZ\nELM327 v1.5');
      expect(await t.sendCommand('ATE0'), 'ATE0\nOK');
      expect(server!.received, ['ATZ', 'ATE0']);
    });

    test(
      'late reply after a timeout is not attributed to the next command',
      () async {
        server = await FakeElmServer.start({
          '010C': const FakeReply.text(
            '41 0C 1A F8',
            delay: Duration(milliseconds: 150),
          ),
          '0105': const FakeReply.text('41 05 7B'),
        }, chunkSize: 4);
        final t = await connectTo(server!);

        await expectLater(
          t.sendCommand('010C', timeout: const Duration(milliseconds: 50)),
          throwsA(isA<ObdTimeoutException>()),
        );
        expect(await t.sendCommand('0105'), '41 05 7B');
      },
    );

    test('silent adapter times out instead of hanging', () async {
      server = await FakeElmServer.start({'03': const FakeReply.silent()});
      final t = await connectTo(server!);
      await expectLater(
        t.sendCommand('03', timeout: const Duration(milliseconds: 80)),
        throwsA(isA<ObdTimeoutException>()),
      );
      expect(t.isConnected, isTrue);
    });

    test('server closing mid-command -> ObdDisconnectedException', () async {
      server = await FakeElmServer.start({'03': const FakeReply.close()});
      final t = await connectTo(server!);

      await expectLater(
        t.sendCommand('03', timeout: const Duration(seconds: 5)),
        throwsA(isA<ObdDisconnectedException>()),
      );
      await pumpEventQueue();
      expect(t.state, ObdConnectionState.disconnected);
      expect(logs.single, contains('Unexpected disconnect from TCP 127.0.0.1'));
    });

    test('connection refused -> ObdConnectionException', () async {
      final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final unusedPort = probe.port;
      await probe.close();

      final t = transport = TcpObdTransport(
        port: unusedPort,
        connectTimeout: const Duration(seconds: 2),
        errorReporter: record,
      );
      await expectLater(t.connect(), throwsA(isA<ObdConnectionException>()));
      expect(t.state, ObdConnectionState.disconnected);
    });

    test('ObdService runs the full sequence end-to-end over TCP', () async {
      server = await FakeElmServer.start({
        'ATZ': const FakeReply.text('\rELM327 v1.5'),
        'ATE0': const FakeReply.text('OK'),
        'ATL0': const FakeReply.text('OK'),
        'ATSP0': const FakeReply.text('OK'),
        '0100': const FakeReply.text('SEARCHING...\r41 00 BE 3F A8 13'),
        '03': const FakeReply.text('43 02 03 01 01 33'),
        '07': const FakeReply.text('NO DATA'),
        '010C': const FakeReply.text('41 0C 0F A0'),
        '0105': const FakeReply.text('41 05 5F'),
      }, chunkSize: 5);

      final serviceLogs = <String>[];
      final service = ObdService(
        TcpObdTransport(port: server!.port, errorReporter: record),
        errorReporter: (context, error) async => serviceLogs.add('$error'),
      );
      final report = await service.runFullDiagnostic();

      expect(server!.received, [
        'ATZ', 'ATE0', 'ATL0', 'ATSP0', '0100', '03', '07', '010C', '0105', //
      ]);
      expect(report.handshake.valueOrNull?.adapterVersion, 'ELM327 v1.5');
      expect(
        [for (final d in report.storedDtcs!.valueOrNull!) d.code],
        ['P0301', 'P0133'],
      );
      expect(report.pendingDtcs!.errorOrNull?.type, ObdErrorType.noData);
      expect(report.engineRpm!.valueOrNull, 1000.0);
      expect(report.coolantTemperatureCelsius!.valueOrNull, 55);
      expect(serviceLogs.single, contains('raw="NO DATA"'));
      await service.dispose();
    });
  });

  group('TcpObdTransport.fromEnvironment', () {
    test('defaults to 127.0.0.1:35000 when .env is not loaded', () {
      final t = TcpObdTransport.fromEnvironment();
      expect(t.description, 'TCP 127.0.0.1:35000');
    });

    test(
      'reads OBD_SIMULATOR_HOST / OBD_SIMULATOR_PORT (Android emulator)',
      () {
        dotenv.testLoad(
          fileInput: 'OBD_SIMULATOR_HOST=10.0.2.2\nOBD_SIMULATOR_PORT=35001',
        );
        final t = TcpObdTransport.fromEnvironment();
        expect((t.host, t.port), ('10.0.2.2', 35001));
      },
    );

    test('falls back on a malformed port', () {
      dotenv.testLoad(fileInput: 'OBD_SIMULATOR_PORT=not-a-port');
      final t = TcpObdTransport.fromEnvironment();
      expect((t.host, t.port), ('127.0.0.1', 35000));
    });
  });
}
