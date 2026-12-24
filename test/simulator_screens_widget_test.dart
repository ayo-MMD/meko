import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meko/models/notification.dart';
import 'package:meko/services/bluetooth_service.dart';
import 'package:meko/services/obd_service.dart';
import 'package:meko/services/vehicle_session.dart';
import 'package:meko/views/diagnostic/fault_detail_page.dart';
import 'package:meko/views/diagnostic/fault_list_page.dart';
import 'package:meko/views/home/home_page.dart';
import 'package:meko/views/onboarding/bluetooth_handshake_page.dart';

import 'support/elm_fixtures.dart';
import 'support/fake_backends.dart';
import 'support/mock_obd_transport.dart';

const _fast = ObdTimeouts.uniform(Duration(milliseconds: 40));

VehicleSession simulatorSession(
  List<MockObdTransport> transports, {
  FakeFaultBackend? faults,
  String? vehicleId = 'vehicle-1',
}) => VehicleSession(
  mode: ObdLinkMode.tcp,
  timeouts: _fast,
  errorReporter: (_, _) async {},
  liveInterval: null, // no periodic timers under FakeAsync
  faultBackend: faults ?? (FakeFaultBackend()..explainable = const {}),
  fuelLogs: FakeFuelLogBackend(),
  isDieselVehicle: (_) => false,
  vehicleResolver: (_) async => vehicleId,
  savedVehicleLookup: () async => vehicleId,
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
      FakeFaultBackend? faults,
      String? vehicleId = 'vehicle-1',
    }) async {
      final session = simulatorSession(
        [MockObdTransport(healthyCar())],
        faults: faults,
        vehicleId: vehicleId,
      );
      var done = false;
      session.connect().then((_) => done = true);
      for (var i = 0; i < 300 && !done; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(done, isTrue);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 20)); // saving codes
      }
      return session;
    }

    testWidgets('fault list shows the scanned codes by severity', (
      tester,
    ) async {
      final session = await scannedSession(tester);
      await tester.pumpWidget(app(FaultListPage(session: session)));

      expect(find.text('High (6)'), findsOneWidget);
      expect(find.text('P0143'), findsOneWidget);
      await tester.drag(find.byType(ListView).first, const Offset(0, -900));
      await tester.pumpAndSettle();
      expect(find.text('P0A24'), findsOneWidget, reason: 'last stored code');

      await tester.tap(find.text('Medium (1)'));
      await tester.pumpAndSettle();
      expect(find.text('P0300'), findsOneWidget);
    });

    testWidgets('list and detail show the catalogue explanation', (
      tester,
    ) async {
      final faults = FakeFaultBackend()..explainable = const {};
      faults.catalog['P0143'] = catalogRow(
        'P0143',
        title: 'Oxygen sensor circuit low voltage',
        severity: 'CRITICAL',
      );
      final session = await scannedSession(tester, faults: faults);
      await tester.pumpWidget(app(FaultListPage(session: session)));

      expect(find.text('Oxygen sensor circuit low voltage'), findsOneWidget);
      expect(find.text('Critical'), findsOneWidget);
      expect(find.text('Unbooked'), findsOneWidget, reason: 'saved fault');
      expect(find.byKey(const ValueKey('unread-dot')), findsOneWidget);
      expect(
        find.text('Explanation not available yet'),
        findsWidgets,
        reason: 'the AI could not explain the other codes',
      );

      final analysed = session.faultFor('P0143')!;
      await tester.pumpWidget(
        app(
          FaultDetailPage(
            notification: analysed,
            session: session,
            repairStats: (_) async => null,
          ),
        ),
      );
      await tester.pump();
      expect(find.text('P0143'), findsOneWidget);
      expect(find.text('Oxygen sensor circuit low voltage'), findsOneWidget);
      expect(find.text('What P0143 means.'), findsOneWidget);
      expect(find.text('Symptom one'), findsOneWidget);
      expect(find.text('£80 – £160'), findsOneWidget);
      expect(find.text('Typical UK garage price.'), findsOneWidget);
      expect(find.text('However, if not fixed soon…'), findsOneWidget);
      expect(find.text('£300 – £750'), findsOneWidget);
      expect(find.text('Book a repair'), findsOneWidget);
      expect(faults.markReadCalls, [
        ['n-P0143'],
      ], reason: 'opening marks it read');
    });

    testWidgets('fault detail says where the repair cost comes from', (
      tester,
    ) async {
      final session = simulatorSession([MockObdTransport(healthyCar())]);
      DtcNotification fault(String code, Map<String, dynamic>? estimate) =>
          DtcNotification.fromJson({
            'id': 'n-$code',
            'vehicle_id': 'vehicle-1',
            'code': code,
            'severity': 'MEDIUM',
            'status': 'PENDING',
            'catalog': catalogRow(code, source: 'ai_generated'),
            'cost_estimate': estimate,
          });

      await tester.pumpWidget(
        app(
          FaultDetailPage(
            notification: fault('P0137', {
              'min': 135,
              'max': 195,
              'basis': 'mechanic_rates',
              'parts': ['Lambda sensor', 'Exhaust gasket'],
            }),
            session: session,
            repairStats: (_) async => null,
          ),
        ),
      );
      await tester.pump();
      expect(find.text('£135 – £195'), findsOneWidget);
      expect(
        find.text(
          "Your mechanic's labour rate plus typical UK prices for: "
          'Lambda sensor, Exhaust gasket.',
        ),
        findsOneWidget,
      );
      expect(
        find.textContaining('This explanation was written by AI'),
        findsOneWidget,
      );

      await tester.pumpWidget(
        app(
          FaultDetailPage(
            key: const ValueKey('ai'),
            notification: fault('P0141', {
              'min': 120,
              'max': 260,
              'basis': 'ai_estimate',
            }),
            session: session,
            repairStats: (_) async => null,
          ),
        ),
      );
      await tester.pump();
      expect(find.text('£120 – £260'), findsOneWidget);
      expect(find.text('AI estimate.'), findsOneWidget);

      await tester.pumpWidget(
        app(
          FaultDetailPage(
            key: const ValueKey('none'),
            notification: fault('P0300', null),
            session: session,
            repairStats: (_) async => null,
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Estimated cost to fix now'), findsNothing);
      expect(find.byKey(const ValueKey('cost-basis')), findsNothing);
    });

    testWidgets('a reference-library fault (no title or costs) shows cleanly', (
      tester,
    ) async {
      final faults = FakeFaultBackend()..explainable = const {};
      faults.catalog['P0143'] = referenceRow('P0143', severity: 'CRITICAL');
      const meaning =
          'Your engine misfired on P0143 instead of running smoothly.';
      final session = await scannedSession(tester, faults: faults);
      await tester.pumpWidget(app(FaultListPage(session: session)));

      expect(
        find.text(meaning),
        findsOneWidget,
        reason: 'list shows the meaning',
      );

      await tester.pumpWidget(
        app(
          FaultDetailPage(
            notification: session.faultFor('P0143')!,
            session: session,
            repairStats: (_) async => null,
          ),
        ),
      );
      await tester.pump();
      expect(find.text('P0143'), findsOneWidget);
      expect(
        find.text(meaning),
        findsOneWidget,
        reason: 'not repeated as a title',
      );
      expect(find.text('What this means'), findsOneWidget);
      expect(find.text('Rough idling'), findsOneWidget);
      expect(find.text('Can damage your engine'), findsOneWidget);
      expect(find.text('Estimated cost to fix now'), findsNothing);
      expect(find.text('It could then cost'), findsNothing);
      expect(find.text('Book a repair'), findsOneWidget);
    });

    testWidgets('a fault with no symptoms or consequences hides those parts', (
      tester,
    ) async {
      final session = simulatorSession([MockObdTransport(healthyCar())]);
      await tester.pumpWidget(
        app(
          FaultDetailPage(
            notification: DtcNotification.fromJson({
              'id': 'n-P0442',
              'vehicle_id': 'vehicle-1',
              'code': 'P0442',
              'severity': 'LOW',
              'status': 'PENDING',
              'catalog': referenceRow(
                'P0442',
                severity: 'LOW',
                symptoms: const [],
                consequences: const [],
              ),
            }),
            session: session,
            repairStats: (_) async => null,
          ),
        ),
      );
      await tester.pump();
      expect(find.text('What this means'), findsOneWidget);
      expect(find.text('What you may notice'), findsNothing);
      expect(find.text('However, if not fixed soon…'), findsNothing);
      expect(find.text('Estimated cost to fix now'), findsNothing);
    });

    testWidgets('fault list explains when codes could not be saved', (
      tester,
    ) async {
      final session = await scannedSession(tester, vehicleId: null);
      await tester.pumpWidget(app(FaultListPage(session: session)));

      expect(
        find.textContaining("This car isn't linked to your account"),
        findsOneWidget,
      );
      expect(find.text('P0143'), findsOneWidget, reason: 'codes still shown');
      expect(find.text('Unbooked'), findsNothing, reason: 'not saved');
    });

    testWidgets('home shows the last engine readings', (tester) async {
      final session = await scannedSession(tester);
      await tester.pumpWidget(
        app(HomePage(session: session, appointments: FakeAppointmentBackend())),
      );

      expect(find.text('Last engine data'), findsOneWidget);
      expect(find.text('1726'), findsOneWidget);
      expect(find.text('83 °C'), findsOneWidget);
    });

    testWidgets('home shows the fault counts, fuel and garage cards', (
      tester,
    ) async {
      final session = await scannedSession(tester);
      await tester.pumpWidget(
        app(HomePage(session: session, appointments: FakeAppointmentBackend())),
      );
      await tester.pump();

      expect(
        find.text('7 Error codes found', findRichText: true),
        findsOneWidget,
      );
      expect(find.text('6'), findsOneWidget);
      expect(find.text('1'), findsOneWidget);
      expect(find.text('No trips recorded yet'), findsOneWidget);
      expect(find.text('Your repair partner'), findsOneWidget);
    });

    testWidgets('without a scan nothing is made up', (tester) async {
      final session = simulatorSession([MockObdTransport(healthyCar())]);
      await tester.pumpWidget(
        app(HomePage(session: session, appointments: FakeAppointmentBackend())),
      );
      expect(
        find.text('– Error codes found', findRichText: true),
        findsOneWidget,
      );
      expect(find.textContaining('engine data'), findsNothing);

      await tester.pumpWidget(app(FaultListPage(session: session)));
      expect(find.text('No scan yet'), findsOneWidget);
    });
  });
}
