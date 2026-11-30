// Live integration test: TcpObdTransport + ObdService against the Python
// ELM327-emulator (https://github.com/Ircama/ELM327-emulator).
//
// Skipped by default so `flutter test` stays hermetic. To run it:
//
//   # 1. One-time install (Python 3.8+)
//   python3 -m pip install ELM327-emulator
//
//   # 2. Terminal A: start the emulator on TCP port 35000
//   python3 -m elm -n 35000 -s car
//   #    ...or with simulated DTCs (multi-frame ISO-TP Mode 03 reply):
//   python3 tool/elm327_emulator.py \
//       --stored P0143,P0196,P0234,P02CD,P0357,P0A24 --pending P0300 \
//       -- -n 35000 -s car
//
//   # 3. Terminal B: run this test
//   flutter test test/elm327_emulator_integration_test.dart \
//       --dart-define=ELM327_EMULATOR=true
//
//   # Optional: assert exact codes (match the launcher arguments)
//   #   --dart-define=ELM327_EXPECT_STORED=P0143,P0196,P0234,P02CD,P0357,P0A24
//   #   --dart-define=ELM327_EXPECT_PENDING=P0300
//   # Optional: non-default endpoint
//   #   --dart-define=OBD_SIMULATOR_HOST=127.0.0.1 --dart-define=OBD_SIMULATOR_PORT=35000
//
// ignore_for_file: avoid_print

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:meko/models/diagnostic_trouble_code.dart';
import 'package:meko/models/obd_result.dart';
import 'package:meko/services/fault_code_reporter.dart';
import 'package:meko/services/obd_service.dart';
import 'package:meko/services/vehicle_session.dart';
import 'package:meko/transports/tcp_obd_transport.dart';

const bool _enabled = bool.fromEnvironment('ELM327_EMULATOR');
const String _host = String.fromEnvironment(
  'OBD_SIMULATOR_HOST',
  defaultValue: '127.0.0.1',
);
const int _port = int.fromEnvironment(
  'OBD_SIMULATOR_PORT',
  defaultValue: 35000,
);
const String _expectStored = String.fromEnvironment('ELM327_EXPECT_STORED');
const String _expectPending = String.fromEnvironment('ELM327_EXPECT_PENDING');

final RegExp _dtcFormat = RegExp(r'^[PCBU][0-3][0-9A-F]{3}$');

List<String> _codes(ObdResult<List<DiagnosticTroubleCode>> result) => [
  for (final dtc in result.valueOrNull ?? const []) dtc.code,
];

List<String> _split(String csv) => [
  for (final code in csv.split(','))
    if (code.trim().isNotEmpty) code.trim().toUpperCase(),
];

void _expectCodes(
  ObdResult<List<DiagnosticTroubleCode>> result,
  String expectedCsv,
  DtcStatus status,
) {
  expect(result.isSuccess, isTrue, reason: '${result.errorOrNull}');
  final dtcs = result.valueOrNull!;
  for (final dtc in dtcs) {
    expect(dtc.code, matches(_dtcFormat));
    expect(dtc.status, status);
  }
  if (expectedCsv.isNotEmpty) {
    expect(_codes(result).toSet(), _split(expectedCsv).toSet());
  }
}

void main() {
  group(
    'ELM327-emulator @ $_host:$_port',
    skip: _enabled
        ? false
        : 'Live test. Start `python3 -m elm -n 35000 -s car`, then run with '
              '--dart-define=ELM327_EMULATOR=true',
    () {
      final errorLogs = <String>[];
      late ObdService service;

      Future<void> recordError(String context, Object error) async {
        final row = '$context failed: $error';
        errorLogs.add(row);
        print('  [error_logs] $row');
      }

      setUpAll(() {
        service = ObdService(
          TcpObdTransport(host: _host, port: _port, errorReporter: recordError),
          errorReporter: recordError,
        );
      });

      tearDownAll(() async {
        print(
          '\n=== Wire transcript (${service.transcript.length} exchanges) ===',
        );
        for (final exchange in service.transcript) {
          print('  $exchange');
        }
        await service.dispose();
      });

      test('handshake ATZ → ATE0 → ATL0 → ATSP0 → 0100', () async {
        final result = await service.initialize();
        expect(
          result.isSuccess,
          isTrue,
          reason:
              '${result.errorOrNull}\n'
              'Is ELM327-emulator listening on $_host:$_port?',
        );

        final info = result.valueOrNull!;
        print('Adapter: ${info.adapterVersion}');
        print(
          'Supported PIDs 01-20: ${info.supportedPids.map((p) => p.toRadixString(16).padLeft(2, '0').toUpperCase()).join(' ')}',
        );

        expect(info.adapterVersion, contains('ELM3'));
        expect(info.supportsPid(0x0C), isTrue);
        expect(info.supportsPid(0x05), isTrue);
        expect(service.transcript.map((e) => e.command), ElmCommands.handshake);
      });

      test('03 stored DTCs', () async {
        final result = await service.readStoredDtcs();
        print(
          'Stored DTCs (03): ${_codes(result).isEmpty ? 'none' : _codes(result).join(', ')}',
        );
        _expectCodes(result, _expectStored, DtcStatus.stored);
      });

      test('07 pending DTCs', () async {
        final result = await service.readPendingDtcs();
        print(
          'Pending DTCs (07): ${_codes(result).isEmpty ? 'none' : _codes(result).join(', ')}',
        );
        _expectCodes(result, _expectPending, DtcStatus.pending);
      });

      test('010C engine RPM and 0105 coolant temperature', () async {
        final rpm = await service.readEngineRpm();
        final coolant = await service.readCoolantTemperature();
        print('Engine RPM (010C): ${rpm.valueOrNull}');
        print('Coolant (0105): ${coolant.valueOrNull} °C');

        expect(
          rpm.valueOrNull,
          inInclusiveRange(0, 16383.75),
          reason: '${rpm.errorOrNull}',
        );
        expect(
          coolant.valueOrNull,
          inInclusiveRange(-40, 215),
          reason: '${coolant.errorOrNull}',
        );
      });

      test(
        'NO DATA is categorised and logged without stalling the queue',
        () async {
          final before = errorLogs.length;
          final unsupported = await service.readMode01Pid(0xFF);

          expect(unsupported.errorOrNull?.type, ObdErrorType.noData);
          expect(errorLogs.length, before + 1);
          expect(errorLogs.last, contains('raw="NO DATA"'));

          final rpm = await service.readEngineRpm();
          expect(rpm.isSuccess, isTrue, reason: 'queue must keep moving');
        },
      );

      test('full diagnostic sequence', () async {
        final transcriptStart = service.transcript.length;
        final report = await service.runFullDiagnostic(forceHandshake: true);

        print('\n=== ObdDiagnosticReport ===');
        print(const JsonEncoder.withIndent('  ').convert(report.toJson()));

        expect(service.transcript.skip(transcriptStart).map((e) => e.command), [
          'ATZ',
          'ATE0',
          'ATL0',
          'ATSP0',
          '0100',
          '03',
          '07',
          '010C',
          '0105',
        ]);
        expect(report.errors, isEmpty, reason: '${report.errors}');
      });
    },
  );

  group(
    'App flow (VehicleSession, OBD_TRANSPORT=tcp) @ $_host:$_port',
    skip: _enabled ? false : 'Live test: see the header for how to run it',
    () {
      test('handshake screen flow: link → ELM327 handshake → scan', () async {
        final logged = <String>[];
        Future<void> record(String context, Object error) async =>
            logged.add('$context: $error');

        final webhookPayloads = <Map<String, dynamic>>[];
        final resolvedVins = <String?>[];
        final session = VehicleSession(
          mode: ObdLinkMode.tcp,
          errorReporter: record,
          // Capture what would be POSTed to Make.com (no real call here).
          faultReporter: FaultCodeReporter(
            vehicleIdResolver: () async => 'test-vehicle-id',
            existingCodesLookup: (_, _) async => const {},
            send: (payload) async {
              webhookPayloads.add(payload);
              return true;
            },
            errorReporter: record,
          ),
          // Link to a stand-in vehicle record instead of Supabase.
          vehicleResolver: (vin) async {
            print('VIN read from the car (0902): $vin');
            resolvedVins.add(vin);
            return 'test-vehicle-id';
          },
          analysisLoader: (_, _) async => const [],
          simulatorTransportFactory: () =>
              TcpObdTransport(host: _host, port: _port, errorReporter: record),
        );
        final steps = <VehicleConnectStep>[];
        final result = await session.connect(onStep: steps.add);

        expect(result.isSuccess, isTrue, reason: result.failureMessage);
        expect(steps, VehicleConnectStep.values);
        expect(session.vin, 'WP0ZZZ99ZTS390000'); // emulator 'car' scenario

        final faults = session.faultNotifications!;
        print(
          'Handshake screen: "Vehicle scan · ${faults.length} fault codes"',
        );
        print(
          'Fault list: ${faults.isEmpty ? 'no faults' : faults.map((f) => '${f.code} [${f.severity.name}, raw ${f.rawCode}]').join(', ')}',
        );
        expect(logged, isEmpty, reason: '$logged');
        if (_expectStored.isNotEmpty || _expectPending.isNotEmpty) {
          expect(faults.map((f) => f.code).toSet(), {
            ..._split(_expectStored),
            ..._split(_expectPending),
          });
        }
        // Live stream: readings refresh every second while connected.
        final readings = <String>[];
        void onLive() => readings.add('${session.liveTelemetry.value}');
        session.liveTelemetry.addListener(onLive);
        await Future<void>.delayed(const Duration(milliseconds: 3500));
        session.liveTelemetry.removeListener(onLive);
        print('Live stream (${readings.length} updates in 3.5 s):');
        for (final reading in readings) {
          print('  $reading');
        }
        expect(session.isStreaming, isTrue);
        expect(readings.length, greaterThanOrEqualTo(2));

        if (faults.isNotEmpty) {
          expect(webhookPayloads, hasLength(1));
          print('Make.com webhook payload:');
          print(
            const JsonEncoder.withIndent('  ').convert(webhookPayloads.single),
          );
          expect(webhookPayloads.single['vehicle_id'], 'test-vehicle-id');
          expect(
            (webhookPayloads.single['raw_codes'] as List).toSet(),
            faults.map((f) => f.code).toSet(),
          );
        }

        await session.disconnect();
        expect(session.isStreaming, isFalse);
      });
    },
  );
}
