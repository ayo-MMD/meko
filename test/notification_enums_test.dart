import 'package:flutter_test/flutter_test.dart';
import 'package:meko/models/enums.dart';
import 'package:meko/models/notification.dart';

void main() {
  group(
    'NotificationSeverity matches the DB enum (CRITICAL, HIGH, MEDIUM, LOW)',
    () {
      test('parses and serialises every DB value', () {
        for (final value in ['CRITICAL', 'HIGH', 'MEDIUM', 'LOW']) {
          expect(NotificationSeverity.fromString(value).toJson, value);
        }
      });

      test('labels and High-tab grouping', () {
        expect(NotificationSeverity.critical.label, 'Critical');
        expect(NotificationSeverity.high.label, 'High');
        expect(NotificationSeverity.values.where((s) => s.isHighRisk), [
          NotificationSeverity.critical,
          NotificationSeverity.high,
        ]);
      });
    },
  );

  group(
    'NotificationStatus matches the DB enum (PENDING, BOOKED, RESOLVED)',
    () {
      test('parses and serialises every DB value', () {
        for (final value in ['PENDING', 'BOOKED', 'RESOLVED']) {
          expect(NotificationStatus.fromString(value).toJson, value);
        }
      });

      test('a row written by the Make scenario reads back correctly', () {
        final notification = DtcNotification.fromJson({
          'id': 'n-1',
          'vehicle_id': 'v-1',
          'raw_code': 'P0143',
          'code': 'O2 sensor circuit low voltage (bank 1, sensor 3)',
          'severity': 'CRITICAL',
          'status': 'PENDING',
        });
        expect(notification.code, 'P0143');
        expect(
          notification.description,
          'O2 sensor circuit low voltage (bank 1, sensor 3)',
        );
        expect(notification.severity, NotificationSeverity.critical);
        expect(notification.status, NotificationStatus.pending);
        expect(notification.isActive, isTrue);
      });

      test('legacy rows (DTC in code) are left as they are', () {
        final notification = DtcNotification.fromJson({
          'id': 'n-2',
          'vehicle_id': 'v-1',
          'code': 'P0320',
          'raw_code': '0320',
          'severity': 'HIGH',
        });
        expect(notification.code, 'P0320');
        expect(notification.description, isNull);
        expect(notification.rawCode, '0320');
      });
    },
  );
}
