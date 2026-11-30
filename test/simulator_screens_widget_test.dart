import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meko/models/notification.dart';
import 'package:meko/services/bluetooth_service.dart';
import 'package:meko/services/fault_code_reporter.dart';
import 'package:meko/services/obd_service.dart';
import 'package:meko/services/vehicle_session.dart';
import 'package:meko/views/diagnostic/fault_detail_page.dart';
import 'package:meko/views/diagnostic/fault_list_page.dart';
import 'package:meko/views/home/home_page.dart';
import 'package:meko/views/onboarding/bluetooth_handshake_page.dart';

import 'support/elm_fixtures.dart';
import 'support/mock_obd_transport.dart';

const _fast = ObdTimeouts.uniform(Duration(milliseconds: 40));

VehicleSession simulatorSession(
  List<MockObdTransport> transports, {
  List<DtcNotification> analysis = const [],
  String? vehicleId = 'vehicle-1',
}) => VehicleSession(
  mode: ObdLinkMode.tcp,
  timeouts: _fast,
  errorReporter: (_, _) async {},
  liveInterval: null, // no periodic timers under FakeAsync
  faultReporter: FaultCodeReporter(
    vehicleIdResolver: () async => 'vehicle-1',
    existingCodesLookup: (_, _) async => const {},
    send: (_) async => true,
  ),
  analysisLoader: (_, codes) async => [
    for (final row in analysis)
      if (codes.contains(row.code)) row,
  ],
  vehicleResolver: (_) async => vehicleId,
  simulatorTransportFactory: () =>
      transports.length > 1 ? transports.removeAt(0) : transports.first,
);

/// Advances fake time until [finder] matches (the progress spinner never
/// lets `pumpAndSettle` settle while connecting).
Future<void> pumpUntilFound(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 300; i++) {
    if (finder.evaluate().isNotEmpty) return;
    await tester.pump(const Duration(milliseconds: 20));
  }
  fail('Timed out waiting for $finder');
}

Widget app(Widget home) => MaterialApp(
  home: home,
  routes: {
    '/successCalibrationComplete': (_) => const Text('Calibrated screen'),
  },
);

void main() {
  group('Handshake screen in simulator mode (OBD_TRANSPORT=tcp)', () {
    testWidgets('connects, scans and enables Continue', (tester) async {
      final session = simulatorSession([MockObdTransport(healthyCar())]);
      await tester.pumpWidget(app(BluetoothHandshakePage(session: session)));

      expect(find.text('Connecting to ELM327 simulator'), findsOneWidget);
      expect(find.text('Simulator endpoint configured'), findsOneWidget);

      await pumpUntilFound(tester, find.text('Vehicle scan · 7 fault codes'));
      expect(find.text('Simulator connected'), findsOneWidget);
      expect(find.text('Connection established'), findsOneWidget);
      expect(find.text('Dev mode · Mock ELM327'), findsOneWidget);
      expect(find.byIcon(Icons.check_circle), findsNWidgets(4));

      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(find.text('Calibrated screen'), findsOneWidget);
    });

    testWidgets('failure shows the dialog, stays on the page, retry works', (
      tester,
    ) async {
      final session = simulatorSession([
        MockObdTransport({}, connectError: 'refused'),
        MockObdTransport(healthyCar()),
      ]);
      await tester.pumpWidget(app(BluetoothHandshakePage(session: session)));

      await pumpUntilFound(tester, find.text('Connection Failed'));
      expect(
        find.textContaining('Could not reach the ELM327 simulator'),
        findsOneWidget,
      );
      expect(
        find.byType(BluetoothHandshakePage),
        findsOneWidget,
        reason: 'SKILL.md §6: never auto-navigate on failure',
      );

      await tester.tap(find.text('Retry Connection'));
      await pumpUntilFound(tester, find.text('Vehicle scan · 7 fault codes'));
      expect(find.text('Connection Failed'), findsNothing);
    });

    testWidgets('handshake failure explains the cause', (tester) async {
      final session = simulatorSession([
        MockObdTransport({
          ...healthyCar(),
          '0100': 'SEARCHING...\rUNABLE TO CONNECT\r\r',
        }),
      ]);
      await tester.pumpWidget(app(BluetoothHandshakePage(session: session)));

      await pumpUntilFound(tester, find.text('Connection Failed'));
      expect(
        find.textContaining('Check that the ignition is on'),
        findsOneWidget,
      );
    });
  });

  testWidgets('BLE mode keeps the Vgate copy and fails into the retry dialog', (
    tester,
  ) async {
    BluetoothService.errorReporter = (_, _) async {};
    final session = VehicleSession(
      mode: ObdLinkMode.ble,
      errorReporter: (_, _) async {},
    );
    await tester.pumpWidget(app(BluetoothHandshakePage(session: session)));

    expect(find.text('Connecting to Vgate pro'), findsOneWidget);
    expect(find.text('Bluetooth permissions'), findsOneWidget);
    expect(find.textContaining('Dev mode'), findsNothing);

    // No BLE radio in the test host: the scan fails and the dialog appears.
    await pumpUntilFound(tester, find.text('Retry Connection'));
    expect(find.text('Could not connect to Vgate adapter'), findsOneWidget);
  });

  group('Fault screens', () {
    Future<VehicleSession> scannedSession(
      WidgetTester tester, {
      List<DtcNotification> analysis = const [],
      String? vehicleId = 'vehicle-1',
    }) async {
      final session = simulatorSession(
        [MockObdTransport(healthyCar())],
        analysis: analysis,
        vehicleId: vehicleId,
      );
      var done = false;
      session.connect().then((_) => done = true);
      for (var i = 0; i < 300 && !done; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(done, isTrue);
      return session;
    }

    testWidgets('fault list shows the scanned codes by severity', (
      tester,
    ) async {
      final session = await scannedSession(tester);
      await tester.pumpWidget(app(FaultListPage(session: session)));

      expect(find.text('P0143'), findsOneWidget);
      await tester.drag(find.byType(ListView).first, const Offset(0, -600));
      await tester.pumpAndSettle();
      expect(find.text('P0A24'), findsOneWidget, reason: 'last stored code');
      expect(find.text('P0320'), findsNothing, reason: 'demo data replaced');

      await tester.tap(find.text('Medium'));
      await tester.pumpAndSettle();
      expect(find.text('P0300'), findsOneWidget);
    });

    testWidgets('fault list and detail show the AI analysis', (tester) async {
      final ai = DtcNotification.fromJson({
        'id': 'n-1',
        'vehicle_id': 'vehicle-1',
        'raw_code': 'P0143',
        'code': 'Oxygen sensor circuit low voltage (bank 1, sensor 3)',
        'severity': 'CRITICAL',
        'status': 'PENDING',
      });
      final session = await scannedSession(tester, analysis: [ai]);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      await tester.pumpWidget(app(FaultListPage(session: session)));

      expect(
        find.text('Oxygen sensor circuit low voltage (bank 1, sensor 3)'),
        findsOneWidget,
      );
      expect(find.text('Critical'), findsOneWidget);
      expect(
        find.text('Raw code: 0196'),
        findsOneWidget,
        reason: 'not analysed',
      );

      final analysed = session.faultNotifications!.first;
      await tester.pumpWidget(app(FaultDetailPage(notification: analysed)));
      expect(find.text('P0143'), findsOneWidget);
      expect(
        find.text('Oxygen sensor circuit low voltage (bank 1, sensor 3)'),
        findsOneWidget,
      );
      expect(find.text('Status'), findsOneWidget);
      expect(find.text('Pending'), findsOneWidget);
    });

    testWidgets('fault list explains when codes could not be analysed', (
      tester,
    ) async {
      final session = await scannedSession(tester, vehicleId: null);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      await tester.pumpWidget(app(FaultListPage(session: session)));

      expect(
        find.textContaining("This car isn't linked to your account"),
        findsOneWidget,
      );
      expect(find.text('P0143'), findsOneWidget, reason: 'codes still shown');
    });

    testWidgets('home shows the last engine readings', (tester) async {
      final session = await scannedSession(tester);
      await tester.pumpWidget(app(HomePage(session: session)));

      expect(find.text('Last engine data'), findsOneWidget);
      expect(find.text('1726'), findsOneWidget);
      expect(find.text('83 °C'), findsOneWidget);
    });

    testWidgets('home shows the scanned fault counts', (tester) async {
      final session = await scannedSession(tester);
      await tester.pumpWidget(app(HomePage(session: session)));

      expect(
        find.text('7 Error codes found', findRichText: true),
        findsOneWidget,
      );
      expect(find.text('6'), findsOneWidget);
      expect(find.text('1'), findsOneWidget);
    });

    testWidgets('without a scan the demo data is unchanged', (tester) async {
      final session = simulatorSession([MockObdTransport(healthyCar())]);
      await tester.pumpWidget(app(HomePage(session: session)));
      expect(
        find.text('4 Error codes found', findRichText: true),
        findsOneWidget,
      );
      expect(find.textContaining('engine data'), findsNothing);

      await tester.pumpWidget(app(FaultListPage(session: session)));
      expect(find.text('P0320'), findsOneWidget);
    });
  });
}
