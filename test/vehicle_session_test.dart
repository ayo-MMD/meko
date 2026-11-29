import 'package:flutter_test/flutter_test.dart';
import 'package:meko/models/diagnostic_trouble_code.dart';
import 'package:meko/models/enums.dart';
import 'package:meko/models/obd_result.dart';
import 'package:meko/services/obd_service.dart';
import 'package:meko/services/vehicle_session.dart';
import 'package:meko/transports/obd_transport.dart';

import 'support/elm_fixtures.dart';
import 'support/mock_obd_transport.dart';

const _fast = ObdTimeouts.uniform(Duration(milliseconds: 40));

/// A simulator-mode session whose transports come from [transports], in
/// order (the last one repeats).
class SessionHarness {
  SessionHarness(List<MockObdTransport> transports) : _transports = transports {
    session = VehicleSession(
      mode: ObdLinkMode.tcp,
      timeouts: _fast,
      errorReporter: (context, error) async => logs.add('$context: $error'),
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
  int factoryCalls = 0;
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
        expect(transport.sentCommands, fullSequence);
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
