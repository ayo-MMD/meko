import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:meko/models/diagnostic_trouble_code.dart';
import 'package:meko/models/enums.dart';
import 'package:meko/models/notification.dart';
import 'package:meko/models/obd_result.dart';
import 'package:meko/services/fault_code_reporter.dart';
import 'package:meko/services/obd_service.dart';
import 'package:meko/services/vehicle_session.dart';
import 'package:meko/transports/obd_transport.dart';

import 'support/elm_fixtures.dart';
import 'support/mock_obd_transport.dart';

const _fast = ObdTimeouts.uniform(Duration(milliseconds: 40));

/// A simulator-mode session whose transports come from [transports], in
/// order (the last one repeats).
class SessionHarness {
  SessionHarness(
    List<MockObdTransport> transports, {
    Duration? liveInterval,
    Duration dtcRescanInterval = const Duration(seconds: 60),
    List<Duration> reconnectDelays = const [Duration(milliseconds: 10)],
    int maxReconnectAttempts = 3,
    this.sendGate,
  }) : _transports = transports {
    session = VehicleSession(
      mode: ObdLinkMode.tcp,
      timeouts: _fast,
      liveInterval: liveInterval,
      dtcRescanInterval: dtcRescanInterval,
      reconnectDelays: reconnectDelays,
      maxReconnectAttempts: maxReconnectAttempts,
      errorReporter: (context, error) async => logs.add('$context: $error'),
      faultReporter: FaultCodeReporter(
        vehicleIdResolver: () async => 'vehicle-1',
        // Same source as the analysis loader: notification rows in Supabase.
        existingCodesLookup: (_, codes) async => {
          for (final row in analysisRows)
            if (codes.contains(row.code)) row.code,
        },
        send: (payload) async {
          webhookPayloads.add(payload);
          return sendGate?.future ?? Future.value(true);
        },
      ),
      analysisLoader: (vehicleId, codes) async {
        analysisRequests.add(codes);
        return [
          for (final row in analysisRows)
            if (codes.contains(row.code)) row,
        ];
      },
      vehicleResolver: (vin) async {
        resolvedVins.add(vin);
        return vehicleForVin;
      },
      simulatorTransportFactory: () {
        factoryCalls++;
        return _transports.length > 1
            ? _transports.removeAt(0)
            : _transports.first;
      },
    );
  }

  final List<MockObdTransport> _transports;
  late final VehicleSession session;
  final List<String> logs = [];
  final List<Map<String, dynamic>> webhookPayloads = [];

  /// Rows the "Supabase" analysis loader returns (Make.com output).
  final List<DtcNotification> analysisRows = [];
  final List<List<String>> analysisRequests = [];

  /// When set, the webhook call waits for it (Make still processing).
  final Completer<bool>? sendGate;

  /// What the vehicle resolver returns (`null` = can't link the car).
  String? vehicleForVin = 'vehicle-1';
  final List<String?> resolvedVins = [];
  int factoryCalls = 0;
}

/// Waits (real time) until [condition] holds.
Future<void> eventually(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 3));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) fail('condition not met in time');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  group('ObdLinkMode.parse', () {
    test('defaults to BLE', () {
      expect(ObdLinkMode.parse(null), ObdLinkMode.ble);
      expect(ObdLinkMode.parse(''), ObdLinkMode.ble);
      expect(ObdLinkMode.parse('bluetooth'), ObdLinkMode.ble);
    });

    test('tcp (any case) selects the simulator in debug builds', () {
      expect(ObdLinkMode.parse('tcp'), ObdLinkMode.tcp);
      expect(ObdLinkMode.parse(' TCP '), ObdLinkMode.tcp);
    });

    test('tcp is ignored in release builds', () {
      expect(ObdLinkMode.parse('tcp', allowSimulator: false), ObdLinkMode.ble);
    });
  });

  group('VehicleSession (simulator mode)', () {
    test(
      'connect runs link → handshake → scan and publishes the report',
      () async {
        final transport = MockObdTransport(healthyCar());
        final h = SessionHarness([transport]);
        final steps = <VehicleConnectStep>[];
        var notifications = 0;
        h.session.addListener(() => notifications++);

        final result = await h.session.connect(onStep: steps.add);

        expect(result.isSuccess, isTrue, reason: result.failureMessage);
        expect(steps, VehicleConnectStep.values);
        expect(transport.sentCommands, [...fullSequence, '0902']);
        expect(h.session.isConnected, isTrue);
        expect(h.session.linkDescription, 'Mock ELM327');
        expect(h.session.adapterInfo?.adapterVersion, 'ELM327 v1.5');
        expect(notifications, 1);
        expect(h.logs, isEmpty);

        final faults = h.session.faultNotifications!;
        expect(faults.map((f) => f.code), [...healthyStoredCodes, 'P0300']);
        expect(
          faults.where((f) => f.severity == NotificationSeverity.high),
          hasLength(6),
        );
        expect(faults.last.severity, NotificationSeverity.medium);
        expect(faults.first.rawCode, '0143');
        expect(faults.first.createdAt, isNotNull);
        expect(faults.every((f) => f.isActive), isTrue);
      },
    );

    test(
      'unreachable simulator: helpful message, logged, transport closed',
      () async {
        final transport = MockObdTransport({}, connectError: 'refused');
        final h = SessionHarness([transport]);
        final steps = <VehicleConnectStep>[];

        final result = await h.session.connect(onStep: steps.add);

        expect(result.isSuccess, isFalse);
        expect(
          result.failureMessage,
          contains('Could not reach the ELM327 simulator'),
        );
        expect(
          result.failureMessage,
          contains('python -m elm -n 35000 -s car'),
        );
        expect(steps, [VehicleConnectStep.prerequisites]);
        expect(transport.state, ObdConnectionState.disconnected);
        expect(h.logs.single, startsWith('VehicleSession.connect'));
      },
    );

    test('handshake failure explains the cause and closes the link', () async {
      final transport = MockObdTransport({
        ...healthyCar(),
        '0100': 'SEARCHING...\rUNABLE TO CONNECT\r\r',
      });
      final h = SessionHarness([transport]);
      final steps = <VehicleConnectStep>[];

      final result = await h.session.connect(onStep: steps.add);

      expect(result.failureMessage, contains('Check that the ignition is on'));
      expect(steps, [
        VehicleConnectStep.prerequisites,
        VehicleConnectStep.linkOpened,
      ]);
      expect(h.session.isConnected, isFalse);
      expect(h.session.report, isNull);
      expect(transport.state, ObdConnectionState.disconnected);
      expect(h.logs.single, contains('unableToConnect'));
    });

    test('a failed scan step still completes the connect', () async {
      final h = SessionHarness([
        MockObdTransport({...healthyCar(), '07': 'NO DATA\r\r'}),
      ]);
      final result = await h.session.connect();

      expect(result.isSuccess, isTrue);
      expect(result.report!.errors.single.type, ObdErrorType.noData);
      expect(h.session.faultNotifications, hasLength(6));
    });

    test('retry closes the previous link and opens a new one', () async {
      final first = MockObdTransport(healthyCar());
      final second = MockObdTransport(healthyCar());
      final h = SessionHarness([first, second]);

      await h.session.connect();
      await h.session.connect();

      expect(h.factoryCalls, 2);
      expect(first.state, ObdConnectionState.disconnected);
      expect(second.isConnected, isTrue);
      expect(h.session.linkDescription, 'Mock ELM327');
    });

    test('overlapping connect calls share one attempt', () async {
      final h = SessionHarness([MockObdTransport(healthyCar())]);
      final results = await Future.wait([
        h.session.connect(),
        h.session.connect(),
      ]);

      expect(h.factoryCalls, 1);
      expect(identical(results.first, results.last), isTrue);
    });

    test('clear (sign-out) forgets the last report', () async {
      final h = SessionHarness([MockObdTransport(healthyCar())]);
      await h.session.connect();
      var notified = false;
      h.session.addListener(() => notified = true);

      await h.session.clear();

      expect(h.session.isConnected, isFalse);
      expect(h.session.report, isNull);
      expect(h.session.faultNotifications, isNull);
      expect(notified, isTrue);
    });

    test('disconnect keeps the last report for the fault screens', () async {
      final h = SessionHarness([MockObdTransport(healthyCar())]);
      await h.session.connect();
      await h.session.disconnect();

      expect(h.session.isConnected, isFalse);
      expect(h.session.faultNotifications, hasLength(7));
    });
  });

  test('describeError surfaces why the adapter channel could not open', () {
    final message = VehicleSession.describeError(
      const ObdError(
        type: ObdErrorType.connectionFailed,
        command: 'connect',
        cause: ObdConnectionException(
          'BLE IOS-Vlink',
          'No ELM327 UART characteristics found. Discovered services: 1800',
        ),
      ),
    );
    expect(message, contains('No ELM327 UART characteristics found'));
    expect(
      VehicleSession.describeError(
        const ObdError(type: ObdErrorType.disconnected, command: '03'),
      ),
      'The connection to the adapter was lost.',
    );
  });

  group('Make.com fault reporting', () {
    test('a scan with fault codes sends them once', () async {
      final h = SessionHarness([MockObdTransport(healthyCar())]);
      await h.session.connect();
      await eventually(() => h.webhookPayloads.isNotEmpty);

      expect(h.webhookPayloads.single['vehicle_id'], 'vehicle-1');
      expect(h.webhookPayloads.single['raw_codes'], [
        ...healthyStoredCodes,
        'P0300',
      ]);

      await h.session.connect(); // reconnect, same codes
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(h.webhookPayloads, hasLength(1), reason: 'no duplicates');
    });

    test('a clean scan sends nothing', () async {
      final h = SessionHarness([
        MockObdTransport({...healthyCar(), '03': '43 00', '07': '47 00'}),
      ]);
      await h.session.connect();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(h.webhookPayloads, isEmpty);
    });
  });

  group('AI analysis', () {
    DtcNotification aiRow(String code, String description, String severity) =>
        DtcNotification.fromJson({
          'id': 'n-$code',
          'vehicle_id': 'vehicle-1',
          'raw_code': code,
          'code': description,
          'severity': severity,
          'status': 'PENDING',
          'created_at': '2026-11-29T14:00:00Z',
        });

    test(
      'existing analysis is shown; only unanalysed codes are sent',
      () async {
        final h = SessionHarness([MockObdTransport(healthyCar())]);
        h.analysisRows.add(
          aiRow('P0143', 'O2 sensor circuit low voltage', 'CRITICAL'),
        );
        await h.session.connect();
        await eventually(() => h.webhookPayloads.isNotEmpty);

        final p0143 = h.session.faultNotifications!.firstWhere(
          (f) => f.code == 'P0143',
        );
        expect(p0143.description, 'O2 sensor circuit low voltage');
        expect(p0143.severity, NotificationSeverity.critical);
        expect(p0143.rawCode, '0143');
        expect(h.webhookPayloads.single['raw_codes'], isNot(contains('P0143')));
      },
    );

    test(
      'codes are "analysing" until Make replies, then show the AI result',
      () async {
        final gate = Completer<bool>();
        final h = SessionHarness([
          MockObdTransport(healthyCar()),
        ], sendGate: gate);
        await h.session.connect();
        await eventually(() => h.webhookPayloads.isNotEmpty);

        expect(h.session.isAnalysing('P0420'), isFalse);
        expect(h.session.isAnalysing('P0300'), isTrue);
        expect(h.session.faultNotifications!.last.description, isNull);
        expect(
          h.session.faultNotifications!.last.severity,
          NotificationSeverity.medium,
          reason: 'provisional until analysed',
        );

        // Make processes the codes and writes notification rows.
        h.analysisRows.add(
          aiRow('P0300', 'Random/multiple cylinder misfire', 'HIGH'),
        );
        gate.complete(true);
        await eventually(() => !h.session.isAnalysing('P0300'));

        final p0300 = h.session.faultNotifications!.last;
        expect(p0300.code, 'P0300');
        expect(p0300.description, 'Random/multiple cylinder misfire');
        expect(p0300.severity, NotificationSeverity.high);
        expect(h.analysisRequests, hasLength(2), reason: 'before and after');
      },
    );

    test(
      'a failed send stops "analysing" and keeps the provisional view',
      () async {
        final gate = Completer<bool>();
        final h = SessionHarness([
          MockObdTransport(healthyCar()),
        ], sendGate: gate);
        await h.session.connect();
        await eventually(() => h.session.isAnalysing('P0300'));

        gate.complete(false);
        await eventually(() => !h.session.isAnalysing('P0300'));
        expect(h.session.faultNotifications!.last.description, isNull);
        expect(h.analysisRequests, hasLength(1));
      },
    );
  });

  group('Vehicle linking', () {
    test('the car\'s VIN is used to find its vehicle record', () async {
      final h = SessionHarness([MockObdTransport(healthyCar())]);
      await h.session.connect();
      await eventually(() => h.webhookPayloads.isNotEmpty);

      expect(h.session.vin, healthyCarVin);
      expect(h.resolvedVins, [healthyCarVin]);
      expect(h.session.vehicleId, 'vehicle-1');
      expect(h.webhookPayloads.single['vehicle_id'], 'vehicle-1');
      expect(
        h.session.analysisNotice,
        isNotNull,
        reason: 'Make replied but wrote no rows in this fake',
      );
    });

    test('cars without VIN support still get linked (VIN null)', () async {
      final h = SessionHarness([
        MockObdTransport({...healthyCar(), '0902': 'NO DATA\r\r'}),
      ]);
      await h.session.connect();
      await eventually(() => h.webhookPayloads.isNotEmpty);
      expect(h.resolvedVins, [null]);
    });

    test('no vehicle record: nothing sent, notice shown, logged', () async {
      final h = SessionHarness([MockObdTransport(healthyCar())])
        ..vehicleForVin = null;
      await h.session.connect();
      await eventually(() => h.session.analysisNotice != null);

      expect(h.webhookPayloads, isEmpty);
      expect(
        h.session.analysisNotice,
        contains("isn't linked to your account"),
      );
      expect(h.logs.single, contains('No vehicle record could be linked'));
      expect(
        h.logs.single,
        isNot(contains(healthyCarVin)),
        reason: 'VINs stay out of error_logs',
      );
    });

    test('a rescan retries once the vehicle can be linked', () async {
      final h = SessionHarness(
        [MockObdTransport(healthyCar())],
        liveInterval: const Duration(milliseconds: 20),
        dtcRescanInterval: const Duration(milliseconds: 60),
      )..vehicleForVin = null;
      addTearDown(h.session.clear);
      await h.session.connect();
      await eventually(() => h.session.analysisNotice != null);

      h.vehicleForVin = 'vehicle-1'; // e.g. network back / migration applied
      await eventually(() => h.webhookPayloads.isNotEmpty);
      expect(h.webhookPayloads.single['vehicle_id'], 'vehicle-1');
    });

    test('all codes analysed: no notice', () async {
      final h = SessionHarness([
        MockObdTransport({...healthyCar(), '03': '43 01 03 01', '07': '47 00'}),
      ]);
      h.analysisRows.add(
        DtcNotification.fromJson({
          'id': 'n-1',
          'vehicle_id': 'vehicle-1',
          'raw_code': 'P0301',
          'code': 'Cylinder 1 misfire detected',
          'severity': 'HIGH',
          'status': 'PENDING',
        }),
      );
      await h.session.connect();
      await eventually(
        () => h.session.faultNotifications!.single.description != null,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(h.session.analysisNotice, isNull);
    });
  });

  group('Live data stream', () {
    test('streams RPM/coolant and picks up new fault codes', () async {
      final transport = MockObdTransport(healthyCar());
      final h = SessionHarness(
        [transport],
        liveInterval: const Duration(milliseconds: 20),
        dtcRescanInterval: const Duration(milliseconds: 60),
      );
      addTearDown(h.session.clear);
      await h.session.connect();
      expect(h.session.isStreaming, isTrue);
      await eventually(() => h.webhookPayloads.length == 1);

      // The engine revs up and a new pending code appears.
      transport
        ..script('010C', '41 0C 2E E0')
        ..script('07', '47 02 03 00 03 01');
      await eventually(
        () => h.session.liveTelemetry.value?.engineRpm == 3000.0,
      );
      await eventually(() => h.webhookPayloads.length == 2);

      expect(h.webhookPayloads.last['raw_codes'], ['P0301']);
      expect(h.session.report!.pendingDtcs!.valueOrNull!.map((d) => d.code), [
        'P0300',
        'P0301',
      ]);
      expect(h.session.faultNotifications, hasLength(8));
      expect(transport.maxConcurrentCommands, 1);
      expect(h.logs, isEmpty);
    });

    test(
      'stops streaming when the link drops and starts reconnecting',
      () async {
        final transport = MockObdTransport(healthyCar());
        final h = SessionHarness(
          [transport],
          liveInterval: const Duration(milliseconds: 20),
          reconnectDelays: const [Duration(hours: 1)],
        );
        addTearDown(h.session.clear);
        await h.session.connect();

        transport.simulateLinkLoss();
        await eventually(() => !h.session.isStreaming);
        expect(h.session.isConnected, isFalse);
        expect(h.session.isReconnecting, isTrue);
      },
    );

    test('a failing reading is logged once, not every poll', () async {
      final h = SessionHarness([
        MockObdTransport({...healthyCar()}),
      ], liveInterval: const Duration(milliseconds: 10));
      addTearDown(h.session.clear);
      await h.session.connect();
      // Engine off: coolant still answers, RPM returns NO DATA.
      (h.session.obdService!.transport as MockObdTransport).script(
        '010C',
        'NO DATA',
      );

      await eventually(() => h.session.liveTelemetry.value?.engineRpm == null);
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(h.logs.where((l) => l.contains('readEngineRpm')), hasLength(1));
      expect(h.session.liveTelemetry.value?.coolantTemperatureCelsius, 83);
    });

    test('clear (sign-out) stops streaming and forgets readings', () async {
      final h = SessionHarness([
        MockObdTransport(healthyCar()),
      ], liveInterval: const Duration(milliseconds: 20));
      await h.session.connect();
      expect(h.session.liveTelemetry.value?.engineRpm, 1726.0);

      await h.session.clear();
      expect(h.session.isStreaming, isFalse);
      expect(h.session.liveTelemetry.value, isNull);
    });
  });

  group('Automatic reconnect', () {
    test('reconnects by itself after the link drops', () async {
      final first = MockObdTransport(healthyCar());
      final second = MockObdTransport(healthyCar());
      final h = SessionHarness([
        first,
        second,
      ], liveInterval: const Duration(milliseconds: 20));
      addTearDown(h.session.clear);
      await h.session.connect();
      await eventually(() => h.webhookPayloads.isNotEmpty);

      var sawReconnecting = false;
      h.session.addListener(() => sawReconnecting |= h.session.isReconnecting);
      first.simulateLinkLoss();

      await eventually(
        () =>
            h.session.isConnected &&
            !h.session.isReconnecting &&
            h.factoryCalls == 2,
      );
      expect(sawReconnecting, isTrue);
      expect(h.session.isReconnecting, isFalse);
      expect(h.session.isStreaming, isTrue);
      expect(second.sentCommands, [...fullSequence, '0902']);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(h.webhookPayloads, hasLength(1), reason: 'codes not re-sent');
    });

    test('gives up after the attempt limit; Reconnect tries again', () async {
      final h = SessionHarness([
        MockObdTransport(healthyCar()),
        MockObdTransport({}, connectError: 'Vgate asleep'),
        MockObdTransport({}, connectError: 'Vgate asleep'),
        MockObdTransport(healthyCar()),
      ], maxReconnectAttempts: 2);
      addTearDown(h.session.clear);
      await h.session.connect();

      (h.session.obdService!.transport as MockObdTransport).simulateLinkLoss();
      await eventually(() => h.session.connectionLost);
      expect(h.session.isReconnecting, isFalse);
      expect(h.factoryCalls, 3);

      final result = await h.session.reconnect();
      expect(result.isSuccess, isTrue);
      expect(h.session.isConnected, isTrue);
      expect(h.session.connectionLost, isFalse);
    });

    test('returning to the app reconnects straight away', () async {
      final first = MockObdTransport(healthyCar());
      final h = SessionHarness(
        [first, MockObdTransport(healthyCar())],
        reconnectDelays: const [Duration(hours: 1)],
      );
      addTearDown(h.session.clear);
      await h.session.connect();
      first.simulateLinkLoss();
      await eventually(() => h.session.isReconnecting);

      h.session.onAppResumed();
      await eventually(() => h.session.isConnected);
      expect(h.factoryCalls, 2);
    });

    test('a deliberate disconnect never reconnects', () async {
      final h = SessionHarness([
        MockObdTransport(healthyCar()),
        MockObdTransport(healthyCar()),
      ]);
      await h.session.connect();
      await h.session.disconnect();
      h.session.onAppResumed();

      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(h.factoryCalls, 1);
      expect(h.session.isReconnecting, isFalse);
      expect(h.session.isConnected, isFalse);
    });

    test('sign-out (clear) stops reconnecting', () async {
      final first = MockObdTransport(healthyCar());
      final h = SessionHarness(
        [first, MockObdTransport(healthyCar())],
        reconnectDelays: const [Duration(milliseconds: 40)],
      );
      await h.session.connect();
      first.simulateLinkLoss();
      await eventually(() => h.session.isReconnecting);

      await h.session.clear();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(h.factoryCalls, 1);
      expect(h.session.isReconnecting, isFalse);
    });
  });

  test('DiagnosticTroubleCode.rawHex round-trips the SAE encoding', () {
    String raw(String code) =>
        DiagnosticTroubleCode(code: code, status: DtcStatus.stored).rawHex;
    expect(raw('P0143'), '0143');
    expect(raw('C0035'), '4035');
    expect(raw('B0001'), '8001');
    expect(raw('U0100'), 'C100');
    expect(raw('P2300'), '2300');
  });
}
