import 'package:flutter_test/flutter_test.dart';
import 'package:meko/core/elm_response.dart';
import 'package:meko/core/obd_vin_decoder.dart';
import 'package:meko/models/obd_result.dart';
import 'package:meko/services/obd_service.dart';

import 'support/elm_fixtures.dart';
import 'support/mock_obd_transport.dart';

String? decode(String raw) =>
    ObdVinDecoder.fromMessages(ElmResponse.parse('0902', raw).messages);

void main() {
  group('ObdVinDecoder', () {
    test('CAN ISO-TP reply (as the ELM327 prints it)', () {
      expect(decode(healthyCar()['0902']! as String), healthyCarVin);
    });

    test('legacy protocols: five numbered lines with 00 padding', () {
      // "1D4GP00R55B123456" split over 49 02 01..05
      expect(
        decode(
          '49 02 01 00 00 00 31\r'
          '49 02 02 44 34 47 50\r'
          '49 02 03 30 30 52 35\r'
          '49 02 04 35 42 31 32\r'
          '49 02 05 33 34 35 36',
        ),
        '1D4GP00R55B123456',
      );
    });

    test('legacy lines arriving out of order', () {
      expect(
        decode(
          '49 02 03 30 30 52 35\r'
          '49 02 01 00 00 00 31\r'
          '49 02 05 33 34 35 36\r'
          '49 02 02 44 34 47 50\r'
          '49 02 04 35 42 31 32',
        ),
        '1D4GP00R55B123456',
      );
    });

    test('several ECUs answering on CAN: first complete VIN wins', () {
      expect(
        decode(
          '014\r0: 49 02 01 57 50 30\r1: 5A 5A 5A 39 39 5A 54\r'
          '2: 53 33 39 30 30 30 30\r'
          '014\r0: 49 02 01 57 50 30\r1: 5A 5A 5A 39 39 5A 54\r'
          '2: 53 33 39 30 30 30 30',
        ),
        'WP0ZZZ99ZTS390000',
      );
    });

    test('truncated or invalid VINs are rejected', () {
      expect(decode('49 02 01 57 50 30 5A'), isNull, reason: 'too short');
      // 17 chars but contains O and I, which VINs never use.
      expect(
        decode(
          '014\r0: 49 02 01 4F 50 30\r1: 5A 5A 5A 39 39 5A 54\r'
          '2: 53 33 39 30 30 49 30',
        ),
        isNull,
      );
      expect(decode('NO DATA'), isNull);
      expect(decode('41 0C 1A F8'), isNull);
    });
  });

  group('ObdService.readVin', () {
    Future<(ObdService, MockObdTransport, List<String>)> ready(
      Map<String, Object> overrides,
    ) async {
      final logs = <String>[];
      final transport = MockObdTransport({...healthyCar(), ...overrides});
      final service = ObdService(
        transport,
        errorReporter: (c, e) async => logs.add('$c: $e'),
        timeouts: const ObdTimeouts.uniform(Duration(milliseconds: 40)),
      );
      expect((await service.initialize()).isSuccess, isTrue);
      return (service, transport, logs);
    }

    test('reads the VIN with 0902', () async {
      final (service, transport, logs) = await ready({});
      expect((await service.readVin()).valueOrNull, healthyCarVin);
      expect(transport.sentCommands.last, '0902');
      expect(logs, isEmpty);
    });

    test('cars without VIN support: NO DATA failure', () async {
      final (service, _, logs) = await ready({'0902': 'NO DATA\r\r'});
      expect((await service.readVin()).errorOrNull?.type, ObdErrorType.noData);
      expect(logs.single, contains('ObdService.readVin'));
    });

    test('garbage reply: unexpectedResponse', () async {
      final (service, _, _) = await ready({'0902': '49 02 01 00 00 00 00'});
      expect(
        (await service.readVin()).errorOrNull?.type,
        ObdErrorType.unexpectedResponse,
      );
    });
  });
}
