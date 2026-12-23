import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:meko/core/fuel_economy.dart';
import 'package:meko/models/diagnostic_trouble_code.dart';
import 'package:meko/models/enums.dart';
import 'package:meko/models/obd_result.dart';
import 'package:meko/services/obd_service.dart';
import 'package:meko/services/vehicle_session.dart';
import 'package:meko/transports/obd_transport.dart';

import 'support/elm_fixtures.dart';
import 'support/fake_backends.dart';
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
    bool diesel = false,
    FuelEconomyTracker? tripTracker,
  }) : _transports = transports {
    session = VehicleSession(
      mode: ObdLinkMode.tcp,
      timeouts: _fast,
      liveInterval: liveInterval,
      dtcRescanInterval: dtcRescanInterval,
      reconnectDelays: reconnectDelays,
      maxReconnectAttempts: maxReconnectAttempts,
      errorReporter: (context, error) async => logs.add('$context: $error'),
      faultBackend: faults,
      fuelLogs: fuelLogs,
      isDieselVehicle: (_) => diesel,
      tripTracker: tripTracker,
      vehicleResolver: (vin) async {
        resolvedVins.add(vin);
        return vehicleForVin;
      },
      savedVehicleLookup: () async => savedVehicle,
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

  /// `dtc_catalog`, `notification` rows and the AI, in memory.
  final FakeFaultBackend faults = FakeFaultBackend();
  final FakeFuelLogBackend fuelLogs = FakeFuelLogBackend();

  /// What the vehicle resolver returns (`null` = can't link the car).
  String? vehicleForVin = 'vehicle-1';
  final List<String?> resolvedVins = [];

  /// The customer's vehicle on record before any connection.
  String? savedVehicle = 'vehicle-1';
  int factoryCalls = 0;

  /// The scan finished saving (and explaining) its codes.
  bool get synced =>
      faults.recordCalls.isNotEmpty &&
      (session.faultNotifications?.every((f) => f.isRecorded) ?? false);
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

  group('Faults: catalogue first, AI only for unknown codes', () {
    const scanned = [...healthyStoredCodes, 'P0300'];

    test(
      'catalogued codes are saved straight away; the AI is not asked',
      () async {
        final h = SessionHarness([MockObdTransport(healthyCar())]);
        for (final code in scanned) {
          h.faults.addCatalog(code, severity: 'HIGH');
        }
        await h.session.connect();
        await eventually(() => h.synced);

        expect(h.faults.recordCalls.single, scanned);
        expect(h.faults.explainCalls, isEmpty);
        final faults = h.session.faultNotifications!;
        expect(faults, hasLength(7));
        expect(
          faults.every((f) => f.description == 'Title for ${f.code}'),
          isTrue,
        );
        expect(
          faults.every((f) => f.severity == NotificationSeverity.high),
          isTrue,
        );
        expect(h.session.analysisNotice, isNull);
      },
    );

    test('unknown codes go to the AI once, then are saved', () async {
      final h = SessionHarness([MockObdTransport(healthyCar())]);
      h.faults.addCatalog(
        'P0143',
        severity: 'CRITICAL',
        title: 'O2 sensor low',
      );
      await h.session.connect();
      await eventually(() => h.synced);

      expect(h.faults.explainCalls.single, [
        'P0196', 'P0234', 'P02CD', 'P0300', 'P0357', 'P0A24', //
      ]);
      expect(h.faults.recordCalls, hasLength(2), reason: 'before and after');
      final p0143 = h.session.faultFor('P0143')!;
      expect(p0143.description, 'O2 sensor low');
      expect(p0143.severity, NotificationSeverity.critical);
      expect(h.session.faultFor('P0300')!.description, 'AI title for P0300');
      expect(h.session.analysisNotice, isNull);

      await h.session.connect(); // reconnect, same codes
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(h.faults.explainCalls, hasLength(1), reason: 'now catalogued');
    });

    test('codes are "analysing" while the AI works', () async {
      final h = SessionHarness([MockObdTransport(healthyCar())]);
      h.faults
        ..addCatalog('P0143')
        ..explainGate = Completer<void>();
      await h.session.connect();
      await eventually(() => h.session.isAnalysing('P0300'));

      expect(h.session.isAnalysing('P0143'), isFalse);
      final p0300 = h.session.faultFor('P0300')!;
      expect(p0300.isRecorded, isFalse);
      expect(p0300.description, isNull);
      expect(
        p0300.severity,
        NotificationSeverity.medium,
        reason: 'provisional (pending code) until analysed',
      );
      expect(h.session.faultFor('P0143')!.isRecorded, isTrue);

      h.faults.explainGate!.complete();
      await eventually(() => !h.session.isAnalysing('P0300'));
      await eventually(() => h.synced);
      expect(h.session.faultFor('P0300')!.description, 'AI title for P0300');
    });

    test('an AI failure shows a notice and is not retried at once', () async {
      final h = SessionHarness(
        [MockObdTransport(healthyCar())],
        liveInterval: const Duration(milliseconds: 20),
        dtcRescanInterval: const Duration(milliseconds: 40),
      );
      addTearDown(h.session.clear);
      h.faults.explainFails = true;
      await h.session.connect();
      await eventually(() => h.session.analysisNotice != null);

      expect(h.session.analysisNotice, contains('7 fault codes'));
      expect(h.logs.where((l) => l.contains('explainCodes')), hasLength(1));

      // Rescans keep saving, but don't hammer the AI.
      final calls = h.faults.recordCalls.length;
      await eventually(() => h.faults.recordCalls.length > calls + 1);
      expect(h.faults.explainCalls, hasLength(1));
    });

    test('codes the AI could not explain stay listed, unsaved', () async {
      final h = SessionHarness([
        MockObdTransport({
          ...healthyCar(),
          '03': '43 01 03 01',
          '07': '47 02 03 00 03 02',
        }),
      ]);
      h.faults.explainable = {'P0301', 'P0300'};
      await h.session.connect();
      await eventually(() => h.faults.recordCalls.length == 2);
      await eventually(() => h.session.analysisNotice != null);

      expect(h.session.analysisNotice, contains('1 fault code.'));
      expect(h.session.faultFor('P0302')!.isRecorded, isFalse);
      expect(h.session.faultFor('P0301')!.isRecorded, isTrue);
    });

    test('a clean scan saves nothing and shows no notice', () async {
      final h = SessionHarness([
        MockObdTransport({...healthyCar(), '03': '43 00', '07': '47 00'}),
      ]);
      await h.session.connect();
      await eventually(() => h.faults.recordCalls.isNotEmpty);

      expect(h.faults.recordCalls.single, isEmpty);
      expect(h.faults.explainCalls, isEmpty);
      expect(h.session.faultNotifications, isEmpty);
      expect(h.session.analysisNotice, isNull);
    });
  });

  group('Saved faults (before any scan)', () {
    test('load on launch with the unread count and fuel economy', () async {
      final h = SessionHarness([MockObdTransport(healthyCar())]);
      h.faults
        ..addCatalog('P0420', severity: 'HIGH')
        ..addSaved('vehicle-1', 'P0420')
        ..addSaved('vehicle-1', 'P0171', isRead: true);
      await h.fuelLogs.save('vehicle-1', 31.4, 12);

      expect(h.session.faultNotifications, isNull, reason: 'nothing yet');
      await h.session.loadSavedData();

      expect(h.session.vehicleId, 'vehicle-1');
      expect(h.session.faultNotifications!.map((f) => f.code), [
        'P0420', // HIGH first
        'P0171',
      ]);
      expect(h.session.unreadFaultCount, 1);
      expect(h.session.latestFuelLog.value?.mpg, 31.4);
      expect(h.session.report, isNull);
    });

    test('no vehicle on record: an empty list, not "no scan"', () async {
      final h = SessionHarness([MockObdTransport(healthyCar())])
        ..savedVehicle = null;
      await h.session.loadSavedData();
      expect(h.session.faultNotifications, isEmpty);
      expect(h.faults.loadCalls, isEmpty);
    });

    test('opening a fault marks it read, once', () async {
      final h = SessionHarness([MockObdTransport(healthyCar())]);
      h.faults.addSaved('vehicle-1', 'P0420');
      await h.session.loadSavedData();
      final fault = h.session.faultFor('P0420')!;

      await h.session.markFaultsRead([fault]);
      await h.session.markFaultsRead([fault]);

      expect(h.session.unreadFaultCount, 0);
      expect(h.session.faultFor('P0420')!.isRead, isTrue);
      expect(h.faults.markReadCalls, [
        ['n-P0420'],
      ]);
    });

    test(
      'faults on record stay listed after the car clears the code',
      () async {
        final h = SessionHarness([MockObdTransport(healthyCar())]);
        for (final code in [...healthyStoredCodes, 'P0300']) {
          h.faults.addCatalog(code);
        }
        h.faults.addSaved(
          'vehicle-1',
          'P0420',
          status: 'BOOKED',
          appointment: {
            'id': 'a-1',
            'scheduled_date': '2026-12-23T10:00:00Z',
            'status': 'upcoming',
          },
        );
        await h.session.connect();
        await eventually(() => h.synced);

        final p0420 = h.session.faultFor('P0420')!;
        expect(p0420.isBooked, isTrue);
        expect(p0420.canBook, isFalse);
        expect(h.session.faultNotifications, hasLength(8));
      },
    );

    test('sign-out during a slow save never refills the screens', () async {
      final h = SessionHarness([MockObdTransport(healthyCar())]);
      h.faults.explainGate = Completer<void>();
      await h.session.connect();
      await eventually(() => h.session.isAnalysing('P0300'));

      await h.session.clear();
      h.faults.explainGate!.complete();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(h.session.faultNotifications, isNull);
      expect(h.session.vehicleId, isNull);
    });
  });

  group('Vehicle linking', () {
    test('the car\'s VIN is used to find its vehicle record', () async {
      final h = SessionHarness([MockObdTransport(healthyCar())]);
      await h.session.connect();
      await eventually(() => h.faults.recordCalls.isNotEmpty);

      expect(h.session.vin, healthyCarVin);
      expect(h.resolvedVins, [healthyCarVin]);
      expect(h.session.vehicleId, 'vehicle-1');
      expect(h.faults.saved.keys, ['vehicle-1']);
    });

    test('cars without VIN support still get linked (VIN null)', () async {
      final h = SessionHarness([
        MockObdTransport({...healthyCar(), '0902': 'NO DATA\r\r'}),
      ]);
      await h.session.connect();
      await eventually(() => h.faults.recordCalls.isNotEmpty);
      expect(h.resolvedVins, [null]);
    });

    test('no vehicle record: nothing saved, notice shown, logged', () async {
      final h = SessionHarness([MockObdTransport(healthyCar())])
        ..vehicleForVin = null;
      await h.session.connect();
      await eventually(() => h.session.analysisNotice != null);

      expect(h.faults.recordCalls, isEmpty);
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
      await eventually(() => h.synced);
      expect(h.faults.saved['vehicle-1'], hasLength(7));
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
      await eventually(() => h.synced);

      // The engine revs up and a new pending code appears.
      transport
        ..script('010C', '41 0C 2E E0')
        ..script('07', '47 02 03 00 03 01');
      await eventually(
        () => h.session.liveTelemetry.value?.engineRpm == 3000.0,
      );
      await eventually(() => h.session.faultFor('P0301')?.isRecorded ?? false);

      expect(h.faults.explainCalls.last, ['P0301']);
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
      await eventually(() => h.synced);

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
      expect(h.faults.explainCalls, hasLength(1), reason: 'not re-explained');
      expect(h.session.vehicleId, 'vehicle-1');
      expect(h.resolvedVins, hasLength(1), reason: 'same car, same record');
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

  group('Trip fuel economy', () {
    test('tracked while driving and saved when the link drops', () async {
      final transport = MockObdTransport({
        ...healthyCar(),
        '010D': '41 0D 64 \r\r', // 100 km/h
        '0110': '41 10 07 21 \r\r', // 18.25 g/s ≈ 6 L/h
      });
      final h = SessionHarness(
        [transport],
        liveInterval: const Duration(milliseconds: 20),
        reconnectDelays: const [Duration(hours: 1)],
        tripTracker: FuelEconomyTracker(minimumMiles: 0),
      );
      addTearDown(h.session.clear);
      await h.session.connect();
      await eventually(() => h.session.liveTelemetry.value?.tripMpg != null);

      expect(h.session.liveTelemetry.value!.speedKmh, 100);
      expect(h.session.liveTelemetry.value!.tripMpg, closeTo(47.1, 0.2));

      transport.simulateLinkLoss();
      await eventually(() => h.fuelLogs.logs.isNotEmpty);
      final log = h.fuelLogs.logs.single;
      expect(log.vehicleId, 'vehicle-1');
      expect(log.mpg, closeTo(47.1, 0.2));
      expect(h.session.latestFuelLog.value, same(log));
    });

    test('a parked car logs no trip', () async {
      final transport = MockObdTransport(healthyCar());
      final h = SessionHarness([
        transport,
      ], liveInterval: const Duration(milliseconds: 20));
      await h.session.connect();
      await eventually(() => transport.sentCommands.contains('0110'));
      await h.session.disconnect();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(h.fuelLogs.logs, isEmpty);
    });

    test('diesel cars are not polled for air flow', () async {
      final transport = MockObdTransport(healthyCar());
      final h = SessionHarness(
        [transport],
        liveInterval: const Duration(milliseconds: 20),
        diesel: true,
      );
      addTearDown(h.session.clear);
      await h.session.connect();
      await eventually(
        () => transport.sentCommands.where((c) => c == '010C').length > 2,
      );
      expect(transport.sentCommands, isNot(contains('0110')));
      expect(h.session.liveTelemetry.value?.speedKmh, isNull);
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
