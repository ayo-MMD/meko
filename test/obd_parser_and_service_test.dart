import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:meko/core/dtc_parser.dart';
import 'package:meko/core/elm_response.dart';
import 'package:meko/core/error_reporter.dart';
import 'package:meko/core/obd_pid_decoder.dart';
import 'package:meko/models/diagnostic_trouble_code.dart';
import 'package:meko/models/obd_result.dart';
import 'package:meko/services/obd_service.dart';

import 'support/elm_fixtures.dart';
import 'support/mock_obd_transport.dart';

const ObdTimeouts fastTimeouts = ObdTimeouts.uniform(
  Duration(milliseconds: 40),
);

/// Wires an [ObdService] to a [MockObdTransport] and records every error
/// the service reports (stand-in for Supabase `error_logs`).
class Harness {
  Harness({
    Map<String, Object> overrides = const {},
    Object? connectError,
    ErrorReporter? reporter,
  }) {
    transport = MockObdTransport({
      ...healthyCar(),
      ...overrides,
    }, connectError: connectError);
    service = ObdService(
      transport,
      errorReporter: reporter ?? _record,
      timeouts: fastTimeouts,
    );
  }

  late final MockObdTransport transport;
  late final ObdService service;

  /// `error_logs` rows that would have been written.
  final List<String> logs = [];

  Future<void> _record(String context, Object error) async =>
      logs.add('$context failed: $error');

  Future<void> initialize() async {
    final result = await service.initialize();
    expect(result.isSuccess, isTrue, reason: '$result');
  }
}

List<String> codesOf(ObdResult<List<DiagnosticTroubleCode>>? result) => [
  for (final dtc in result?.valueOrNull ?? const []) dtc.code,
];

void main() {
  // ===========================================================================
  // DTC decoding
  // ===========================================================================
  group('DtcParser.decode (SAE J2012 two-byte encoding)', () {
    const cases = <(int, int, String)>[
      (0x03, 0x01, 'P0301'),
      (0x40, 0x35, 'C0035'),
      (0x80, 0x01, 'B0001'),
      (0xC1, 0x00, 'U0100'),
      (0x12, 0x34, 'P1234'),
      (0x0A, 0x24, 'P0A24'),
      (0x23, 0x00, 'P2300'),
      (0xFF, 0xFF, 'U3FFF'),
    ];
    for (final (a, b, expected) in cases) {
      test('${a.toRadixString(16).padLeft(2, '0')} '
          '${b.toRadixString(16).padLeft(2, '0')} -> $expected', () {
        expect(DtcParser.decode(a, b), expected);
      });
    }
  });

  group('DtcParser.parse', () {
    List<String> stored(String raw) => [
      for (final d in DtcParser.parse(raw, status: DtcStatus.stored)) d.code,
    ];
    List<String> pending(String raw) => [
      for (final d in DtcParser.parse(raw, status: DtcStatus.pending)) d.code,
    ];

    test('legacy (J1850/ISO 9141/KWP) frame ignores 0000 padding slots', () {
      expect(stored('43 01 33 00 00 00 00'), ['P0133']);
    });

    test('legacy multi-line replies from several ECUs are combined', () {
      expect(stored('43 03 01 01 13 C1 00\r43 01 33 00 00 00 00'), [
        'P0301',
        'P0113',
        'U0100',
        'P0133',
      ]);
    });

    test('CAN single frame: count byte then codes', () {
      expect(stored('43 02 03 01 01 33'), ['P0301', 'P0133']);
    });

    test('CAN count byte caps the number of codes read', () {
      expect(stored('43 01 03 01 01 33'), ['P0301']);
    });

    test('CAN "43 00" means no stored codes', () {
      expect(stored('43 00'), isEmpty);
    });

    test('CAN ISO-TP multi-frame with byte-count header and padding', () {
      expect(stored(healthyCar()['03']! as String), healthyStoredCodes);
    });

    test('ISO-TP frames without byte-count header still drop padding', () {
      expect(stored('0: 43 04 03 01 01 13\r1: C1 00 40 35 00 00 00'), [
        'P0301',
        'P0113',
        'U0100',
        'C0035',
      ]);
    });

    test(
      'count-less CAN emitters (ELM327-emulator 4.x), single and multi-frame',
      () {
        expect(stored('43 01 43 01 96 02 34'), ['P0143', 'P0196', 'P0234']);
        expect(
          stored('00D\r0: 43 01 43 01 96 02\r1: 34 02 CD 03 57 0A 24'),
          healthyStoredCodes,
        );
      },
    );

    test('47 replies are classified as pending', () {
      final codes = DtcParser.parse('47 01 03 00', status: DtcStatus.pending);
      expect(codes, [
        const DiagnosticTroubleCode(code: 'P0300', status: DtcStatus.pending),
      ]);
      expect(codes.single.system, DtcSystem.powertrain);
    });

    test('tolerates echo, SEARCHING..., lowercase, no spaces and CRLF', () {
      expect(stored('03\r\nsearching...\r\n430203010133\r\n'), [
        'P0301',
        'P0133',
      ]);
      expect(pending('47 02 03 00 c1 00'), ['P0300', 'U0100']);
    });

    test('ignores replies to other services', () {
      expect(stored('47 01 03 00'), isEmpty);
      expect(pending('43 01 03 01'), isEmpty);
    });

    test('collapses duplicates reported by multiple ECUs', () {
      expect(stored('43 01 03 01\r43 01 03 01'), ['P0301']);
    });

    test('unparseable input yields an empty list, never an exception', () {
      expect(stored('NO DATA'), isEmpty);
      expect(stored(''), isEmpty);
      expect(stored('7F 03 12'), isEmpty);
      expect(stored('43 0'), isEmpty);
    });

    test('DiagnosticTroubleCode JSON for the Make.com webhook', () {
      const dtc = DiagnosticTroubleCode(
        code: 'U0100',
        status: DtcStatus.stored,
      );
      expect(dtc.toJson(), {
        'code': 'U0100',
        'status': 'stored',
        'system': 'network',
      });
    });
  });

  // ===========================================================================
  // ELM327 response classification
  // ===========================================================================
  group('ElmResponse', () {
    const adapterErrors = <String, ObdErrorType>{
      'NO DATA': ObdErrorType.noData,
      'UNABLE TO CONNECT': ObdErrorType.unableToConnect,
      'SEARCHING...\nUNABLE TO CONNECT': ObdErrorType.unableToConnect,
      'BUS INIT: ...ERROR': ObdErrorType.busInitError,
      'BUS INIT: ERROR': ObdErrorType.busInitError,
      'CAN ERROR': ObdErrorType.canError,
      'BUS ERROR': ObdErrorType.busError,
      'BUS BUSY': ObdErrorType.busError,
      'FB ERROR': ObdErrorType.busError,
      '<DATA ERROR': ObdErrorType.dataError,
      '<RX ERROR': ObdErrorType.dataError,
      'BUFFER FULL': ObdErrorType.bufferFull,
      'STOPPED': ObdErrorType.stopped,
      '?': ObdErrorType.unknownCommand,
      'ERR94': ObdErrorType.adapterFault,
      'LV RESET': ObdErrorType.adapterFault,
      'ACT ALERT': ObdErrorType.adapterFault,
    };
    adapterErrors.forEach((raw, type) {
      test('"${raw.replaceAll('\n', r'\n')}" -> ${type.name}', () {
        expect(ElmResponse.parse('03', raw).adapterError, type);
      });
    });

    test('valid data has no adapter error', () {
      expect(ElmResponse.parse('010C', '41 0C 1A F8').adapterError, isNull);
    });

    test('BUS INIT: ...OK and SEARCHING... are informational, not errors', () {
      final response = ElmResponse.parse(
        '0100',
        'SEARCHING...\nBUS INIT: ...OK\n41 00 BE 3F A8 13',
      );
      expect(response.adapterError, isNull);
      expect(response.lines, ['41 00 BE 3F A8 13']);
      expect(response.positiveMessages(0x01, pid: 0x00), hasLength(1));
    });

    test('strips the echoed command only when it matches', () {
      expect(ElmResponse.parse('ATZ', 'ATZ\nELM327 v1.5').lines, [
        'ELM327 v1.5',
      ]);
      expect(ElmResponse.parse('ATE0', 'OK').lines, ['OK']);
      expect(ElmResponse.parse('010C', '01 0C\n41 0C 1A F8').lines, [
        '41 0C 1A F8',
      ]);
    });

    test('negative response NRC extraction', () {
      expect(
        ElmResponse.parse('03', '7F 03 12').negativeResponseCode(0x03),
        0x12,
      );
      expect(
        ElmResponse.parse(
          '03',
          '7F 03 78\n7F 03 22',
        ).negativeResponseCode(0x03),
        0x22,
        reason: '0x78 (response pending) yields to a final NRC',
      );
      expect(
        ElmResponse.parse('03', '7F 01 12').negativeResponseCode(0x03),
        isNull,
      );
    });
  });

  // ===========================================================================
  // Mode 01 PID formulas
  // ===========================================================================
  group('ObdPidDecoder', () {
    test('engine RPM = ((A * 256) + B) / 4', () {
      expect(ObdPidDecoder.engineRpmFrom(0x1A, 0xF8), 1726.0);
      expect(ObdPidDecoder.engineRpmFrom(0x0F, 0xA0), 1000.0);
      expect(ObdPidDecoder.engineRpmFrom(0x00, 0x00), 0.0);
      expect(ObdPidDecoder.engineRpmFrom(0xFF, 0xFF), 16383.75);
    });

    test('coolant temperature = A - 40 (°C)', () {
      expect(ObdPidDecoder.coolantTemperatureCelsiusFrom(0x7B), 83);
      expect(ObdPidDecoder.coolantTemperatureCelsiusFrom(0x00), -40);
      expect(ObdPidDecoder.coolantTemperatureCelsiusFrom(0xFF), 215);
    });

    test('supported PID bitmask BE 3F A8 13', () {
      expect(ObdPidDecoder.supportedPidsFrom([0xBE, 0x3F, 0xA8, 0x13]), {
        0x01, 0x03, 0x04, 0x05, 0x06, 0x07, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F, //
        0x10, 0x11, 0x13, 0x15, 0x1C, 0x1F, 0x20,
      });
    });
  });

  // ===========================================================================
  // ObdService: sequencing
  // ===========================================================================
  group('ObdService command sequencing', () {
    test('runs ATZ → ATE0 → ATL0 → ATSP0 → 0100 → 03 → 07 → 010C → 0105 '
        'in order, one command in flight', () async {
      final h = Harness();
      final report = await h.service.runFullDiagnostic();

      expect(h.transport.sentCommands, fullSequence);
      expect(h.transport.maxConcurrentCommands, 1);

      final info = report.handshake.valueOrNull!;
      expect(info.adapterVersion, 'ELM327 v1.5');
      expect(info.supportsPid(0x0C), isTrue);
      expect(info.supportsPid(0x05), isTrue);

      expect(codesOf(report.storedDtcs), healthyStoredCodes);
      expect(
        report.storedDtcs!.valueOrNull!.every(
          (d) => d.status == DtcStatus.stored,
        ),
        isTrue,
      );
      expect(codesOf(report.pendingDtcs), ['P0300']);
      expect(report.pendingDtcs!.valueOrNull!.single.status, DtcStatus.pending);
      expect(report.engineRpm!.valueOrNull, 1726.0);
      expect(report.coolantTemperatureCelsius!.valueOrNull, 83);

      expect(report.hasFaultCodes, isTrue);
      expect(report.errors, isEmpty);
      expect(h.logs, isEmpty);
      expect(h.service.isReady, isTrue);
    });

    test('concurrent callers are serialised FIFO', () async {
      final h = Harness();
      await h.initialize();
      h.transport.sentCommands.clear();

      final results = await Future.wait<Object?>([
        h.service.readEngineRpm(),
        h.service.readStoredDtcs(),
        h.service.readCoolantTemperature(),
        h.service.readPendingDtcs(),
        h.service.readEngineRpm(),
      ]);

      expect(h.transport.sentCommands, ['010C', '03', '0105', '07', '010C']);
      expect(h.transport.maxConcurrentCommands, 1);
      expect(results.every((r) => (r! as ObdResult).isSuccess), isTrue);
    });

    test('a scan requested during the handshake waits for it', () async {
      final h = Harness();
      final handshake = h.service.initialize();
      final dtcs = h.service.readStoredDtcs();

      expect((await handshake).isSuccess, isTrue);
      expect(codesOf(await dtcs), healthyStoredCodes);
      expect(h.transport.sentCommands, [...ElmCommands.handshake, '03']);
      expect(h.transport.maxConcurrentCommands, 1);
    });

    test('runFullDiagnostic reuses a live handshake unless forced', () async {
      final h = Harness();
      await h.service.runFullDiagnostic();
      h.transport.sentCommands.clear();

      await h.service.runFullDiagnostic();
      expect(h.transport.sentCommands, ['03', '07', '010C', '0105']);

      h.transport.sentCommands.clear();
      await h.service.runFullDiagnostic(forceHandshake: true);
      expect(h.transport.sentCommands, fullSequence);
    });

    test('transcript records every exchange', () async {
      final h = Harness();
      await h.service.runFullDiagnostic();
      expect(h.service.transcript.map((e) => e.command), fullSequence);
      expect(h.service.transcript.first.response, 'ATZ\nELM327 v1.5');
    });

    test('tolerates an adapter that keeps echo on despite ATE0', () async {
      final h = Harness(overrides: {'010C': '010C\r41 0C 1A F8\r\r'});
      await h.initialize();
      expect((await h.service.readEngineRpm()).valueOrNull, 1726.0);
    });

    test('0100 from several ECUs merges their supported PIDs', () async {
      final h = Harness(
        overrides: {'0100': '41 00 80 00 00 00\r41 00 00 10 00 00\r'},
      );
      final info = (await h.service.initialize()).valueOrNull!;
      expect(info.supportedPids, {0x01, 0x0C});
    });

    test('report JSON carries codes, readings and errors', () async {
      final h = Harness(overrides: {'07': 'NO DATA\r\r'});
      final json = (await h.service.runFullDiagnostic()).toJson();
      expect(json['adapter_version'], 'ELM327 v1.5');
      expect((json['stored_dtcs'] as List).length, 6);
      expect(json['pending_dtcs'], isEmpty);
      expect(json['engine_rpm'], 1726.0);
      expect(json['coolant_temp_c'], 83);
      expect((json['errors'] as List).single, containsPair('type', 'noData'));
    });
  });

  // ===========================================================================
  // ObdService: handshake failures
  // ===========================================================================
  group('ObdService handshake failures', () {
    test('ATZ without an ELM3 banner fails fast', () async {
      final h = Harness(overrides: {'ATZ': 'GARBAGE 123\r\r'});
      final result = await h.service.initialize();

      expect(result.errorOrNull?.type, ObdErrorType.unexpectedResponse);
      expect(h.transport.sentCommands, ['ATZ']);
      expect(h.service.isReady, isFalse);
      expect(h.logs.single, contains('ObdService.initialize failed'));
      expect(h.logs.single, contains('GARBAGE 123'));
    });

    test(
      'ATE0 answered with "?" stops the sequence as unknownCommand',
      () async {
        final h = Harness(overrides: {'ATE0': '?\r\r'});
        final result = await h.service.initialize();
        expect(result.errorOrNull?.type, ObdErrorType.unknownCommand);
        expect(h.transport.sentCommands, ['ATZ', 'ATE0']);
      },
    );

    test(
      '0100 UNABLE TO CONNECT: not ready, later calls fail without I/O',
      () async {
        final h = Harness(
          overrides: {'0100': 'SEARCHING...\rUNABLE TO CONNECT\r\r'},
        );
        final result = await h.service.initialize();

        expect(result.errorOrNull?.type, ObdErrorType.unableToConnect);
        expect(result.errorOrNull?.rawResponse, contains('UNABLE TO CONNECT'));
        expect(h.service.isReady, isFalse);

        final dtcs = await h.service.readStoredDtcs();
        expect(dtcs.errorOrNull?.type, ObdErrorType.notInitialized);
        expect(h.transport.sentCommands, ElmCommands.handshake);
        expect(h.logs, hasLength(2));
      },
    );

    test('0100 BUS INIT: ...ERROR is categorised as busInitError', () async {
      final h = Harness(overrides: {'0100': 'BUS INIT: ...ERROR\r\r'});
      final result = await h.service.initialize();
      expect(result.errorOrNull?.type, ObdErrorType.busInitError);
      expect(h.logs.single, contains('BUS INIT: ...ERROR'));
    });

    test('ATZ timeout is categorised and does not hang', () async {
      final h = Harness(overrides: {'ATZ': MockReply.timeout});
      final stopwatch = Stopwatch()..start();
      final result = await h.service.initialize();

      expect(result.errorOrNull?.type, ObdErrorType.timeout);
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 1)));
      expect(h.logs.single, contains('timeout'));
    });

    test(
      'transport connect failure is categorised as connectionFailed',
      () async {
        final h = Harness(connectError: StateError('adapter powered off'));
        final result = await h.service.initialize();

        expect(result.errorOrNull?.type, ObdErrorType.connectionFailed);
        expect(h.transport.sentCommands, isEmpty);
        expect(h.logs.single, contains('adapter powered off'));
      },
    );
  });

  // ===========================================================================
  // ObdService: fault resilience after the handshake
  // ===========================================================================
  group('ObdService fault resilience', () {
    test(
      'NO DATA on 07 is logged with the raw string and the scan continues',
      () async {
        final h = Harness(overrides: {'07': 'NO DATA\r\r'});
        final report = await h.service.runFullDiagnostic();

        expect(report.pendingDtcs!.errorOrNull?.type, ObdErrorType.noData);
        expect(codesOf(report.storedDtcs), healthyStoredCodes);
        expect(report.engineRpm!.valueOrNull, 1726.0);
        expect(report.coolantTemperatureCelsius!.valueOrNull, 83);
        expect(report.errors.single.type, ObdErrorType.noData);
        expect(h.transport.sentCommands, fullSequence);
        expect(
          h.logs.single,
          allOf(
            contains('ObdService.readPendingDtcs failed'),
            contains('ObdError[noData]'),
            contains('raw="NO DATA"'),
          ),
        );
      },
    );

    test('CAN ERROR on 03 is categorised as canError', () async {
      final h = Harness(overrides: {'03': 'CAN ERROR\r\r'});
      await h.initialize();
      final result = await h.service.readStoredDtcs();
      expect(result.errorOrNull?.type, ObdErrorType.canError);
      expect(h.logs.single, contains('raw="CAN ERROR"'));
    });

    test('7F 03 12 negative response carries the NRC', () async {
      final h = Harness(overrides: {'03': '7F 03 12\r\r'});
      await h.initialize();
      final error = (await h.service.readStoredDtcs()).errorOrNull!;

      expect(error.type, ObdErrorType.negativeResponse);
      expect(error.negativeResponseCode, 0x12);
      expect(error.negativeResponseName, 'subFunctionNotSupported');
      expect(h.logs.single, contains('nrc=0x12 (subFunctionNotSupported)'));
    });

    test(
      '7F xx 78 (response pending) followed by the real answer succeeds',
      () async {
        final h = Harness(overrides: {'03': '7F 03 78\r43 01 03 01\r\r'});
        await h.initialize();
        expect(codesOf(await h.service.readStoredDtcs()), ['P0301']);
        expect(h.logs, isEmpty);
      },
    );

    test('a positive reply wins over a 7F from another ECU', () async {
      final h = Harness(overrides: {'07': '7F 07 11\r47 01 03 00\r\r'});
      await h.initialize();
      expect(codesOf(await h.service.readPendingDtcs()), ['P0300']);
    });

    test('command timeout is logged and the queue keeps moving', () async {
      final h = Harness(
        overrides: {
          '010C': [MockReply.timeout, '41 0C 0F A0\r\r'],
        },
      );
      await h.initialize();

      final rpm = await h.service.readEngineRpm();
      final coolant = await h.service.readCoolantTemperature();
      final rpmAgain = await h.service.readEngineRpm();

      expect(rpm.errorOrNull?.type, ObdErrorType.timeout);
      expect(coolant.valueOrNull, 83);
      expect(rpmAgain.valueOrNull, 1000.0);
      expect(h.logs.single, contains('ObdService.readEngineRpm failed'));
      expect(
        h.service.transcript.where((e) => e.errorType == ObdErrorType.timeout),
        hasLength(1),
      );
    });

    test(
      'link drop mid-command: categorised, not ready, later calls fail fast',
      () async {
        final h = Harness(overrides: {'03': MockReply.dropConnection});
        await h.initialize();

        final dtcs = await h.service.readStoredDtcs();
        expect(dtcs.errorOrNull?.type, ObdErrorType.disconnected);
        expect(h.service.isReady, isFalse);

        h.transport.sentCommands.clear();
        final rpm = await h.service.readEngineRpm();
        expect(rpm.errorOrNull?.type, ObdErrorType.disconnected);
        expect(
          h.transport.sentCommands,
          isEmpty,
          reason: 'no I/O on a dead link',
        );
        expect(h.logs, hasLength(2));
      },
    );

    test('link loss while idle, then initialize() reconnects', () async {
      final h = Harness();
      await h.initialize();
      h.transport.simulateLinkLoss();
      await pumpEventQueue();

      expect(h.service.isReady, isFalse);
      expect(
        (await h.service.readStoredDtcs()).errorOrNull?.type,
        ObdErrorType.disconnected,
      );

      expect((await h.service.initialize()).isSuccess, isTrue);
      expect(h.transport.connectCalls, 2);
      expect(codesOf(await h.service.readStoredDtcs()), healthyStoredCodes);
    });

    test('reply for the wrong PID is unexpectedResponse', () async {
      final h = Harness(overrides: {'010C': '41 0D 20\r\r'});
      await h.initialize();
      final error = (await h.service.readEngineRpm()).errorOrNull!;
      expect(error.type, ObdErrorType.unexpectedResponse);
      expect(error.detail, contains('PID 0C'));
    });

    test('truncated RPM reply is unexpectedResponse', () async {
      final h = Harness(overrides: {'010C': '41 0C 1A\r\r'});
      await h.initialize();
      final error = (await h.service.readEngineRpm()).errorOrNull!;
      expect(error.type, ObdErrorType.unexpectedResponse);
      expect(error.detail, contains('needs 2 data byte(s), got 1'));
    });

    test('empty reply is unexpectedResponse', () async {
      final h = Harness(overrides: {'0105': '\r\r'});
      await h.initialize();
      final error = (await h.service.readCoolantTemperature()).errorOrNull!;
      expect(error.type, ObdErrorType.unexpectedResponse);
      expect(error.detail, 'Empty response');
    });

    test('a throwing error reporter never breaks the command loop', () async {
      final h = Harness(
        overrides: {'07': 'NO DATA\r\r'},
        reporter: (_, _) async => throw StateError('Supabase offline'),
      );
      final report = await h.service.runFullDiagnostic();
      expect(report.pendingDtcs!.errorOrNull?.type, ObdErrorType.noData);
      expect(report.coolantTemperatureCelsius!.valueOrNull, 83);
    });

    test('a reporter that never completes does not block the queue', () async {
      final h = Harness(
        overrides: {'03': 'NO DATA\r\r', '07': 'NO DATA\r\r'},
        reporter: (_, _) => Completer<void>().future,
      );
      final report = await h.service.runFullDiagnostic().timeout(
        const Duration(seconds: 2),
      );
      expect(report.errors, hasLength(2));
      expect(report.engineRpm!.valueOrNull, 1726.0);
    });
  });
}
