import 'package:flutter_test/flutter_test.dart';
import 'package:meko/models/diagnostic_trouble_code.dart';
import 'package:meko/services/fault_code_reporter.dart';

const stored = DtcStatus.stored;
const pending = DtcStatus.pending;

DiagnosticTroubleCode dtc(String code, [DtcStatus status = stored]) =>
    DiagnosticTroubleCode(code: code, status: status);

class Harness {
  Harness({
    String? vehicleId = 'vehicle-1',
    Set<String> existing = const {},
    bool sendSucceeds = true,
    bool lookupThrows = false,
  }) {
    reporter = FaultCodeReporter(
      vehicleIdResolver: () async => vehicleId,
      existingCodesLookup: (vehicle, codes) async {
        lookups.add(codes);
        if (lookupThrows) throw StateError('RLS denied');
        return existing;
      },
      send: (payload) async {
        payloads.add(payload);
        return sendSucceeds;
      },
      errorReporter: (context, error) async => logs.add('$context: $error'),
      clock: () => DateTime.utc(2026, 11, 29, 13),
    );
  }

  late final FaultCodeReporter reporter;
  final payloads = <Map<String, dynamic>>[];
  final lookups = <List<String>>[];
  final logs = <String>[];
}

void main() {
  test(
    'sends vehicle_id + raw_codes in the shape the Make scenario expects',
    () async {
      final h = Harness();
      final sent = await h.reporter.reportNew([
        dtc('P0143'),
        dtc('U0100', pending),
      ]);

      expect(sent, ['P0143', 'U0100']);
      final payload = h.payloads.single;
      expect(payload['vehicle_id'], 'vehicle-1');
      expect(payload['raw_codes'], ['P0143', 'U0100']);
      expect(payload['detected_at'], '2026-11-29T13:00:00.000Z');
      expect(payload['dtcs'], [
        {
          'code': 'P0143',
          'status': 'stored',
          'system': 'powertrain',
          'raw_hex': '0143',
        },
        {
          'code': 'U0100',
          'status': 'pending',
          'system': 'network',
          'raw_hex': 'C100',
        },
      ]);
      expect(h.logs, isEmpty);
    },
  );

  test('each code is sent once per vehicle', () async {
    final h = Harness();
    await h.reporter.reportNew([dtc('P0143')]);
    await h.reporter.reportNew([dtc('P0143'), dtc('P0300', pending)]);
    await h.reporter.reportNew([dtc('P0143'), dtc('P0300', pending)]);

    expect(h.payloads.map((p) => p['raw_codes']), [
      ['P0143'],
      ['P0300'],
    ]);
  });

  test(
    'codes with an unresolved notification in Supabase are skipped',
    () async {
      final h = Harness(existing: {'P0143'});
      final sent = await h.reporter.reportNew([dtc('P0143'), dtc('P0196')]);
      expect(sent, ['P0196']);
      expect(h.lookups.single, ['P0143', 'P0196']);
    },
  );

  test('nothing new: no webhook call', () async {
    final h = Harness(existing: {'P0143'});
    expect(await h.reporter.reportNew([dtc('P0143')]), isEmpty);
    expect(h.payloads, isEmpty);
  });

  test('a failed send is retried on the next scan', () async {
    final h = Harness(sendSucceeds: false);
    expect(await h.reporter.reportNew([dtc('P0143')]), isEmpty);
    await h.reporter.reportNew([dtc('P0143')]);
    expect(h.payloads, hasLength(2));
  });

  test('no linked vehicle: logged, nothing sent', () async {
    final h = Harness(vehicleId: null);
    expect(await h.reporter.reportNew([dtc('P0143')]), isEmpty);
    expect(h.payloads, isEmpty);
    expect(h.logs.single, contains('No vehicle linked'));
  });

  test('if Supabase cannot be checked, the codes are still sent', () async {
    final h = Harness(lookupThrows: true);
    expect(await h.reporter.reportNew([dtc('P0143')]), ['P0143']);
    expect(h.logs.single, contains('Could not check existing notifications'));
  });

  test('reset (sign-out) forgets what was sent', () async {
    final h = Harness();
    await h.reporter.reportNew([dtc('P0143')]);
    h.reporter.reset();
    await h.reporter.reportNew([dtc('P0143')]);
    expect(h.payloads, hasLength(2));
  });

  test('no codes: no lookup, no call', () async {
    final h = Harness();
    expect(await h.reporter.reportNew(const []), isEmpty);
    expect(h.lookups, isEmpty);
    expect(h.payloads, isEmpty);
  });
}
