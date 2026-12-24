import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meko/models/appointment.dart';
import 'package:meko/models/booking.dart';
import 'package:meko/models/enums.dart';
import 'package:meko/models/repair_partner.dart';
import 'package:meko/services/vehicle_session.dart';
import 'package:meko/utils/formatters.dart';
import 'package:meko/views/bookings/appointment_detail_page.dart';
import 'package:meko/views/bookings/appointments_page.dart';
import 'package:meko/views/bookings/booking_page.dart';
import 'package:meko/views/bookings/repair_partner_page.dart';

import 'support/fake_backends.dart';

const _partner = RepairPartner(
  mechanicId: 'm-1',
  brandName: 'Ratcliff Auto Shop',
  address: '8-10 Sydenham Close, SE26',
  phone: '020 7946 0000',
  email: 'hello@example.com',
  websiteUrl: 'example.com',
  averageRating: 4.3,
  totalReviews: 3,
  ratingCounts: {4: 2, 5: 1},
  openingHours: [
    OpeningHours(weekday: 1, start: '09:00', end: '17:30'),
    OpeningHours(weekday: 3, start: '08:00', end: '12:00'),
    OpeningHours(weekday: 3, start: '13:00', end: '16:00'),
  ],
);

/// Free slots tomorrow at 9:00 and 10:00 and the day after at 14:00 (local).
List<AppointmentSlot> _slots() {
  final now = DateTime.now();
  AppointmentSlot at(int dayOffset, int hour) {
    final start = DateTime(now.year, now.month, now.day + dayOffset, hour);
    return AppointmentSlot(
      start: start,
      end: start.add(const Duration(hours: 1)),
    );
  }

  return [at(1, 9), at(1, 10), at(2, 14)];
}

Future<VehicleSession> _sessionWithFault(
  FakeFaultBackend faults, {
  Map<String, dynamic>? catalog,
}) async {
  if (catalog != null) {
    faults.catalog['P0420'] = catalog;
  } else {
    faults.addCatalog(
      'P0420',
      severity: 'HIGH',
      title: 'Catalyst below threshold',
    );
  }
  faults.addSaved('vehicle-1', 'P0420');
  final session = VehicleSession(
    errorReporter: (_, _) async {},
    liveInterval: null,
    faultBackend: faults,
    fuelLogs: FakeFuelLogBackend(),
    isDieselVehicle: (_) => false,
    vehicleResolver: (_) async => 'vehicle-1',
    savedVehicleLookup: () async => 'vehicle-1',
  );
  await session.loadSavedData();
  return session;
}

/// Opens [page] from a host screen and records what it pops.
class _Host extends StatefulWidget {
  const _Host(this.page);

  final Widget page;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  Object? popped = 'nothing';

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('popped: $popped'),
          TextButton(
            onPressed: () async {
              final result = await Navigator.of(
                context,
              ).push(MaterialPageRoute(builder: (_) => widget.page));
              setState(() => popped = result);
            },
            child: const Text('open'),
          ),
        ],
      ),
    ),
  );
}

Future<void> _open(WidgetTester tester, Widget page) async {
  // A phone-sized screen, tall enough for the whole booking form.
  tester.view
    ..physicalSize = const Size(1080, 2340)
    ..devicePixelRatio = 2.6;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(home: _Host(page)));
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  group('Booking', () {
    testWidgets('book a repair for a fault at the workshop', (tester) async {
      final faults = FakeFaultBackend();
      final session = await _sessionWithFault(faults);
      final backend = FakeAppointmentBackend(
        partner: _partner,
        slots: _slots(),
      );
      final slots = _slots();
      await _open(
        tester,
        BookingPage(
          fault: session.faultFor('P0420'),
          backend: backend,
          session: session,
          driverAddress: '1 High Street',
        ),
      );

      expect(find.text('Catalyst below threshold'), findsOneWidget);
      expect(find.text('with Ratcliff Auto Shop'), findsOneWidget);
      expect(find.text(MekoFormat.time(slots[0].start)), findsOneWidget);
      expect(find.text(MekoFormat.time(slots[1].start)), findsOneWidget);
      expect(
        find.text(MekoFormat.time(slots[2].start)),
        findsNothing,
        reason: 'other day',
      );
      expect(find.text('Choose a time'), findsNWidgets(2)); // title + button
      expect(find.text('8-10 Sydenham Close, SE26'), findsOneWidget);

      await tester.tap(find.text(MekoFormat.time(slots[1].start)));
      await tester.pumpAndSettle();
      await tester.tap(
        find.text('Book ${MekoFormat.dateTime(slots[1].start)}'),
      );
      await tester.pumpAndSettle();

      final booking = backend.bookings.single;
      expect(booking['vehicle_id'], 'vehicle-1');
      expect(booking['slot_start'], slots[1].start);
      expect(booking['location'], AppointmentLocation.workshop);
      expect(booking['notification_id'], 'n-P0420');
      expect(booking['title'], 'Catalyst below threshold');
      expect(booking['address'], isNull);
      expect(find.text('popped: true'), findsOneWidget);
    });

    testWidgets('a fault without a short title is booked as "Fault <code>"', (
      tester,
    ) async {
      final faults = FakeFaultBackend();
      final session = await _sessionWithFault(
        faults,
        catalog: referenceRow('P0420'),
      );
      final backend = FakeAppointmentBackend(
        partner: _partner,
        slots: _slots(),
      );
      final slots = _slots();
      await _open(
        tester,
        BookingPage(
          fault: session.faultFor('P0420'),
          backend: backend,
          session: session,
          driverAddress: '1 High Street',
        ),
      );

      expect(find.text('Fault P0420'), findsOneWidget);
      expect(find.text('Fault code P0420'), findsNothing, reason: 'no repeat');
      await tester.tap(find.text(MekoFormat.time(slots[0].start)));
      await tester.pumpAndSettle();
      await tester.tap(
        find.text('Book ${MekoFormat.dateTime(slots[0].start)}'),
      );
      await tester.pumpAndSettle();
      expect(backend.bookings.single['title'], 'Fault P0420');
    });

    testWidgets('at my address needs an address', (tester) async {
      final session = await _sessionWithFault(FakeFaultBackend());
      final backend = FakeAppointmentBackend(
        partner: _partner,
        slots: _slots(),
      );
      final slots = _slots();
      await _open(
        tester,
        BookingPage(backend: backend, session: session, driverAddress: ''),
      );

      expect(find.text('Vehicle check-up'), findsOneWidget);
      await tester.ensureVisible(find.text('At my address'));
      await tester.tap(find.text('At my address'));
      await tester.pumpAndSettle();
      final bookButton = find.text(
        'Book ${MekoFormat.dateTime(slots[0].start)}',
      );
      await tester.ensureVisible(find.text(MekoFormat.time(slots[0].start)));
      await tester.tap(find.text(MekoFormat.time(slots[0].start)));
      await tester.pumpAndSettle();
      await tester.tap(bookButton);
      await tester.pump();
      expect(
        find.text('Enter the address where the mechanic should come.'),
        findsOneWidget,
      );
      expect(backend.bookings, isEmpty);

      await tester.ensureVisible(find.byKey(const ValueKey('driver-address')));
      await tester.enterText(
        find.byKey(const ValueKey('driver-address')),
        '1 High Street, London',
      );
      await tester.tap(bookButton);
      await tester.pumpAndSettle();
      expect(backend.bookings.single['address'], '1 High Street, London');
      expect(backend.bookings.single['location'], AppointmentLocation.driver);
      expect(backend.bookings.single['title'], isNull, reason: 'check-up');
    });

    testWidgets('a slot taken meanwhile: message and fresh times', (
      tester,
    ) async {
      final session = await _sessionWithFault(FakeFaultBackend());
      final backend = FakeAppointmentBackend(partner: _partner, slots: _slots())
        ..refuseNextBooking = 'slot_unavailable';
      final slots = _slots();
      await _open(tester, BookingPage(backend: backend, session: session));

      await tester.tap(find.text(MekoFormat.time(slots[0].start)));
      await tester.pumpAndSettle();
      await tester.tap(
        find.text('Book ${MekoFormat.dateTime(slots[0].start)}'),
      );
      await tester.pumpAndSettle();

      expect(
        find.textContaining('that time has just been taken'),
        findsOneWidget,
      );
      expect(find.text(MekoFormat.time(slots[0].start)), findsNothing);
      expect(find.text('Choose a time'), findsNWidgets(2), reason: 'reset');
      expect(find.text('popped: nothing'), findsNothing, reason: 'still open');
    });

    testWidgets('no opening hours yet: explains how to book', (tester) async {
      final session = await _sessionWithFault(FakeFaultBackend());
      await _open(
        tester,
        BookingPage(
          backend: FakeAppointmentBackend(
            partner: const RepairPartner(mechanicId: 'm-1', brandName: 'Sam'),
          ),
          session: session,
        ),
      );
      expect(find.text('No free times'), findsOneWidget);
      expect(
        find.textContaining('has not set their opening hours'),
        findsOneWidget,
      );
    });
  });

  testWidgets('Repair Partner page shows contact, ratings and hours', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: RepairPartnerPage(
          backend: FakeAppointmentBackend(partner: _partner),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Ratcliff Auto Shop'), findsOneWidget);
    expect(find.text('RA'), findsOneWidget, reason: 'initials without a logo');
    for (final label in ['Call', 'Email', 'Website', 'Directions']) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.text('4.3'), findsOneWidget);
    expect(find.text('3 reviews'), findsOneWidget);

    await tester.scrollUntilVisible(find.text('Sunday'), 200);
    expect(find.text('9:00 AM – 5:30 PM'), findsOneWidget);
    expect(find.text('8:00 AM – 12:00 PM\n1:00 PM – 4:00 PM'), findsOneWidget);
    expect(find.text('Closed'), findsNWidgets(5));
    expect(find.text('Book an appointment'), findsOneWidget);
  });

  group('Appointments', () {
    final later = DateTime.now().add(const Duration(days: 2));
    final earlier = DateTime.now().subtract(const Duration(days: 9));

    FakeAppointmentBackend backendWithAppointments() =>
        FakeAppointmentBackend(partner: _partner)
          ..appointments.addAll([
            Appointment(
              id: 'a-1',
              scheduledDate: later,
              mechanicId: 'm-1',
              customerId: 'c-1',
              vehicleId: 'vehicle-1',
              title: 'Catalyst below threshold',
              faultCode: 'P0420',
              locationAddress: '8-10 Sydenham Close, SE26',
            ),
            Appointment(
              id: 'a-2',
              scheduledDate: earlier,
              mechanicId: 'm-1',
              customerId: 'c-1',
              vehicleId: 'vehicle-1',
              status: AppointmentStatus.completed,
            ),
          ]);

    testWidgets('list: upcoming then past; rate prompt on completed', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(home: AppointmentsPage(backend: backendWithAppointments())),
      );
      await tester.pumpAndSettle();

      expect(find.text('Upcoming'), findsNWidgets(2)); // heading + pill
      expect(find.text('Past'), findsOneWidget);
      expect(find.text('Catalyst below threshold'), findsOneWidget);
      expect(find.text('Vehicle check-up'), findsOneWidget);
      expect(find.text('Rate your visit'), findsOneWidget);
      expect(find.text('${MekoFormat.time(later)} · P0420'), findsOneWidget);
    });

    testWidgets('cancel an upcoming appointment', (tester) async {
      final backend = backendWithAppointments();
      final session = await _sessionWithFault(FakeFaultBackend());
      await tester.pumpWidget(
        MaterialApp(
          home: AppointmentDetailPage(
            appointment: backend.appointments.first,
            backend: backend,
            session: session,
          ),
        ),
      );

      expect(find.text('At the workshop'), findsOneWidget);
      expect(find.text('P0420'), findsOneWidget);
      await tester.tap(find.text('Cancel appointment'));
      await tester.pumpAndSettle();
      expect(find.text('Cancel appointment?'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Cancel appointment'));
      await tester.pumpAndSettle();

      expect(backend.cancelled, ['a-1']);
      expect(find.text('Cancelled'), findsOneWidget);
      expect(
        find.widgetWithText(OutlinedButton, 'Cancel appointment'),
        findsNothing,
      );
    });

    testWidgets('rate a completed appointment', (tester) async {
      final backend = backendWithAppointments();
      await tester.pumpWidget(
        MaterialApp(
          home: AppointmentDetailPage(
            appointment: backend.appointments.last,
            backend: backend,
          ),
        ),
      );

      await tester.tap(find.text('Rate your mechanic'));
      await tester.pumpAndSettle();
      expect(find.text('How was your visit?'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('star-4')));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'Quick and friendly');
      await tester.tap(find.text('Submit rating'));
      await tester.pumpAndSettle();

      expect(backend.reviews, [('a-2', 4, 'Quick and friendly')]);
      expect(find.text('Your rating'), findsOneWidget);
      expect(find.text('Rate your mechanic'), findsNothing);
    });
  });
}
