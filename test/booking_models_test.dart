import 'package:flutter_test/flutter_test.dart';
import 'package:meko/core/fuel_economy.dart';
import 'package:meko/models/appointment.dart';
import 'package:meko/models/dtc_catalog_entry.dart';
import 'package:meko/models/enums.dart';
import 'package:meko/models/notification.dart';
import 'package:meko/models/repair_partner.dart';
import 'package:meko/models/vehicle.dart';
import 'package:meko/services/fault_service.dart';
import 'package:meko/utils/formatters.dart';

import 'support/fake_backends.dart';

void main() {
  group('Enums match the database', () {
    test('connection_type (SMART_CAR, BLUETOOTH, MANUAL, NONE)', () {
      for (final value in ['SMART_CAR', 'BLUETOOTH', 'MANUAL', 'NONE']) {
        expect(ConnectionType.fromString(value).toJson, value);
      }
      expect(ConnectionType.fromString('VGATE'), ConnectionType.bluetooth);
      expect(ConnectionType.fromString(null), ConnectionType.none);
    });

    test('notification_status includes BOOKED', () {
      expect(NotificationStatus.fromString('BOOKED').toJson, 'BOOKED');
      expect(NotificationStatus.pending.label, 'Unbooked');
    });

    test('appointment status and location (text columns)', () {
      for (final value in [
        'upcoming',
        'active_job',
        'completed',
        'cancelled',
      ]) {
        expect(AppointmentStatus.fromString(value).toJson, value);
      }
      expect(AppointmentLocation.fromString('driver').toJson, 'driver');
      expect(
        AppointmentLocation.fromString(null),
        AppointmentLocation.workshop,
      );
    });
  });

  group('Faults from get_vehicle_faults / record_fault_scan', () {
    test('a reference-library fault has no title, costs or parts', () {
      final fault = DtcNotification.fromJson({
        'id': 'n-2',
        'vehicle_id': 'v-1',
        'code': 'P0302',
        'severity': 'HIGH',
        'status': 'PENDING',
        'catalog': referenceRow('P0302'),
        'cost_estimate': null,
      });

      expect(fault.title, isNull);
      expect(
        fault.description,
        'Your engine misfired on P0302 instead of running smoothly.',
        reason: 'lists fall back to the meaning',
      );
      expect(fault.hasAnalysis, isTrue);
      expect(fault.costEstimate, isNull);
      expect(CostEstimate.fromCatalog(fault.catalog), isNull);
      expect(fault.catalog!.costIfIgnoredMin, isNull);
      expect(fault.catalog!.likelyParts, isEmpty);
    });

    test('blank catalogue text counts as missing', () {
      final fault = DtcNotification.fromJson({
        'id': 'n-3',
        'vehicle_id': 'v-1',
        'code': 'P0302',
        'severity': 'MEDIUM',
        'legacy_description': '  ',
        'catalog': {
          ...referenceRow('P0302'),
          'short_title': '   ',
          'explanation': ' ',
          'symptoms': ['  ', 'Rough idling '],
          'consequences_if_ignored': null,
          'likely_parts': null,
        },
      });

      expect(fault.catalog!.shortTitle, isNull);
      expect(fault.catalog!.explanation, isEmpty);
      expect(fault.catalog!.symptoms, ['Rough idling']);
      expect(fault.catalog!.consequencesIfIgnored, isEmpty);
      expect(fault.catalog!.likelyParts, isEmpty);
      expect(fault.legacyDescription, isNull);
      expect(fault.description, isNull, reason: 'nothing to show yet');
    });

    test('a catalogued fault with its booking', () {
      final result = FaultScanResult.fromJson({
        'faults': [
          {
            'id': 'n-1',
            'vehicle_id': 'v-1',
            'code': 'P0420',
            'raw_code': 'P0420',
            'severity': 'HIGH',
            'status': 'BOOKED',
            'is_read': true,
            'created_at': '2026-12-20T10:00:00Z',
            'legacy_description': null,
            'catalog': catalogRow('P0420', title: 'Catalyst below threshold'),
            'appointment': {
              'id': 'a-1',
              'scheduled_date': '2026-12-23T10:00:00+00:00',
              'status': 'upcoming',
            },
          },
        ],
        'missing': ['P1234'],
      });

      final fault = result.faults.single;
      expect(fault.code, 'P0420');
      expect(fault.description, 'Catalyst below threshold');
      expect(fault.catalog!.symptoms, ['Symptom one', 'Symptom two']);
      expect(fault.catalog!.costFixNowMax, 160);
      expect(fault.catalog!.source, DtcSource.seedReference);
      expect(fault.isRead, isTrue);
      expect(fault.isBooked, isTrue);
      expect(fault.canBook, isFalse);
      expect(fault.appointment!.status, AppointmentStatus.upcoming);
      expect(result.missing, ['P1234']);
    });

    test('reads the cost estimate and how it was worked out', () {
      final fault = DtcNotification.fromJson({
        'id': 'n-3',
        'vehicle_id': 'v-1',
        'code': 'P0137',
        'severity': 'MEDIUM',
        'status': 'PENDING',
        'catalog': {
          ...catalogRow('P0137', source: 'ai_generated'),
          'likely_parts': ['Lambda sensor', 'Exhaust gasket'],
        },
        'cost_estimate': {
          'min': 135,
          'max': 195,
          'basis': 'mechanic_rates',
          'parts': ['Lambda sensor', 'Exhaust gasket'],
        },
      });
      final cost = fault.costEstimate!;
      expect(cost.min, 135);
      expect(cost.max, 195);
      expect(cost.basis, CostBasis.mechanicRates);
      expect(cost.parts, ['Lambda sensor', 'Exhaust gasket']);
      expect(fault.catalog!.likelyParts, ['Lambda sensor', 'Exhaust gasket']);
      expect(fault.copyWith(isRead: true).costEstimate, same(cost));
    });

    test('no cost when the server says so, even if the catalogue has one', () {
      final fault = DtcNotification.fromJson({
        'id': 'n-4',
        'vehicle_id': 'v-1',
        'code': 'P0420',
        'severity': 'MEDIUM',
        'catalog': catalogRow('P0420'),
        'cost_estimate': null,
      });
      expect(fault.costEstimate, isNull);
    });

    test('older servers: the catalogue cost is used', () {
      final ai = DtcNotification.fromJson({
        'id': 'n-5',
        'vehicle_id': 'v-1',
        'code': 'P0141',
        'severity': 'MEDIUM',
        'catalog': catalogRow('P0141', source: 'ai_generated'),
      });
      expect(ai.costEstimate!.basis, CostBasis.aiEstimate);
      expect(ai.costEstimate!.max, 160);

      final typed = DtcNotification.fromJson({
        'id': 'n-6',
        'vehicle_id': 'v-1',
        'code': 'P0420',
        'severity': 'MEDIUM',
        'catalog': catalogRow('P0420'),
      });
      expect(typed.costEstimate!.basis, CostBasis.catalogue);
      expect(typed.catalog!.likelyParts, isEmpty);
    });

    test('an old Make.com row keeps its AI text', () {
      final fault = DtcNotification.fromJson({
        'id': 'n-2',
        'vehicle_id': 'v-1',
        'code': 'O2 sensor circuit slow response',
        'raw_code': 'P0133',
        'severity': 'MEDIUM',
        'status': 'PENDING',
        'legacy_description': 'O2 sensor circuit slow response',
        'catalog': null,
        'appointment': null,
      });
      expect(fault.code, 'P0133');
      expect(fault.description, 'O2 sensor circuit slow response');
      expect(fault.canBook, isTrue);
    });
  });

  test('Appointment reads its fault code and review', () {
    final a = Appointment.fromJson({
      'id': 'a-1',
      'scheduled_date': '2026-12-23T10:00:00+00:00',
      'mechanic_id': 'm-1',
      'customer_id': 'c-1',
      'vehicle_id': 'v-1',
      'status': 'completed',
      'notification_id': 'n-1',
      'title': null,
      'location_type': 'driver',
      'location_address': '1 High Street',
      'notification': {'code': 'Some AI text', 'raw_code': 'P0171'},
      'mechanic_reviews': [
        {'rating': 4},
      ],
    });
    expect(a.faultCode, 'P0171');
    expect(a.displayTitle, 'Vehicle check-up');
    expect(a.reviewRating, 4);
    expect(a.canReview, isFalse);
    expect(a.canCancel, isFalse);
    expect(a.locationType, AppointmentLocation.driver);
  });

  test('RepairPartner reads ratings and opening hours', () {
    final p = RepairPartner.fromJson({
      'mechanic_id': 'm-1',
      'brand_name': 'Ratcliff Auto Shop',
      'logo_url': '',
      'address': '8-10 Sydenham Close',
      'average_rating': 4.3,
      'total_reviews': 3,
      'rating_counts': {'1': 0, '2': 0, '3': 0, '4': 2, '5': 1},
      'opening_hours': [
        {
          'weekday': 1,
          'start_time': '09:00',
          'end_time': '17:30',
          'slot_minutes': 60,
        },
      ],
    });
    expect(p.logoUrl, isNull, reason: 'blank is no logo');
    expect(p.ratingCounts[4], 2);
    expect(p.openingHours.single.end, '17:30');
    expect(p.acceptsBookings, isTrue);
  });

  test('Vehicle display name with optional spec columns', () {
    Vehicle v(Map<String, dynamic> extra) => Vehicle.fromJson({
      'id': 'v',
      'user_id': 'u',
      'customer_id': 'c',
      ...extra,
    });
    expect(
      v({'make': 'Toyota', 'model': 'Avalon', 'year': 2013}).displayName,
      '2013 Toyota Avalon',
    );
    expect(v({'name': 'My car'}).displayName, 'My car');
    expect(v({}).displayName, 'Your car');
    expect(v({'fuel_type': 'Diesel'}).isDiesel, isTrue);
    expect(
      v({'connection_type': 'BLUETOOTH'}).connectionType,
      ConnectionType.bluetooth,
    );
  });

  group('MekoFormat', () {
    final now = DateTime(2026, 12, 21);
    test('dates and times (UK)', () {
      expect(MekoFormat.date(DateTime(2026, 5, 5), now: now), 'Tue 5 May');
      expect(MekoFormat.date(DateTime(2025, 5, 5), now: now), 'Mon 5 May 2025');
      expect(MekoFormat.time(DateTime(2026, 1, 1, 0, 5)), '12:05 AM');
      expect(MekoFormat.time(DateTime(2026, 1, 1, 12)), '12:00 PM');
      expect(MekoFormat.time(DateTime(2026, 1, 1, 17, 30)), '5:30 PM');
      expect(MekoFormat.clock('09:00'), '9:00 AM');
      expect(
        MekoFormat.ago(now.subtract(const Duration(minutes: 2)), now: now),
        '2 minutes ago',
      );
    });

    test('money', () {
      expect(MekoFormat.gbpRange(80, 160), '£80 – £160');
      expect(MekoFormat.gbpRange(80, null), '£80');
      expect(MekoFormat.gbpRange(null, 90), 'Up to £90');
      expect(MekoFormat.gbpRange(null, null), isNull);
      expect(MekoFormat.gbp(80.5), '£80.50');
    });
  });

  group('FuelEconomyTracker (petrol, UK MPG)', () {
    test('steady 100 km/h at 6 L/h is about 47 MPG', () {
      final trip = FuelEconomyTracker();
      final start = DateTime(2026, 12, 21, 9);
      // 30 minutes at one reading per second.
      for (var s = 0; s <= 1800; s++) {
        trip.addSample(
          at: start.add(Duration(seconds: s)),
          speedKmh: 100,
          mafGramsPerSecond: 18.25,
        );
      }
      expect(trip.distanceMiles, closeTo(31.07, 0.05));
      expect(trip.fuelLitres, closeTo(3.0, 0.01));
      expect(trip.mpg, closeTo(47.1, 0.1));
      expect(trip.isLoggable, isTrue);
    });

    test('gaps and missing readings are skipped, not guessed', () {
      final trip = FuelEconomyTracker();
      final t = DateTime(2026, 12, 21, 9);
      trip
        ..addSample(at: t, speedKmh: 50, mafGramsPerSecond: 5)
        ..addSample(
          at: t.add(const Duration(minutes: 5)), // app paused
          speedKmh: 50,
          mafGramsPerSecond: 5,
        )
        ..addSample(
          at: t.add(const Duration(minutes: 5, seconds: 1)),
          speedKmh: null, // NO DATA
          mafGramsPerSecond: 5,
        );
      expect(trip.distanceMiles, 0);
      expect(trip.mpg, isNull);
      expect(trip.isLoggable, isFalse);
    });

    test('short or implausible trips are not logged', () {
      final trip = FuelEconomyTracker();
      final t = DateTime(2026, 12, 21, 9);
      for (var s = 0; s <= 10; s++) {
        trip.addSample(
          at: t.add(Duration(seconds: s)),
          speedKmh: 30,
          mafGramsPerSecond: 3,
        );
      }
      expect(trip.isLoggable, isFalse, reason: 'well under a mile');
      trip.reset();
      expect(trip.startedAt, isNull);
    });
  });
}
