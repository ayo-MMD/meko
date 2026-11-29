// On-device tap-through of the OBD flow against ELM327-emulator, running in
// the iOS Simulator or Android emulator (OBD_TRANSPORT=tcp).
//
// Login is skipped (it needs your Supabase account): the test starts on the
// handshake screen and follows the real routes from there:
//   handshake → success screen → home → fault list → fault detail
//
//   # Terminal A (on the Mac)
//   ~/.venvs/elm/bin/python tool/elm327_emulator.py \
//       --stored P0143,P0196,P0234,P02CD,P0357,P0A24,B0001 \
//       --pending P0300,C0035,U0100
//
//   # Terminal B
//   flutter test integration_test/simulator_flow_test.dart -d <simulator>
//
// The simulator host is picked automatically (127.0.0.1 on iOS, 10.0.2.2 on
// the Android emulator). Pass --dart-define=HOLD_SECONDS=4 to pause on each
// screen so you can watch it.
//
// ignore_for_file: avoid_print

import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:meko/routing/app_router.dart';
import 'package:meko/services/vehicle_session.dart';
import 'package:meko/ui/theme/meko_theme.dart';
import 'package:meko/views/onboarding/bluetooth_handshake_page.dart';

const int _holdSeconds = int.fromEnvironment('HOLD_SECONDS');

Future<void> _pumpUntilFound(
  WidgetTester tester,
  Finder finder, {
  Duration timeout = const Duration(seconds: 40),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (finder.evaluate().isEmpty) {
    if (DateTime.now().isAfter(deadline)) {
      fail('Timed out waiting for $finder');
    }
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _hold(WidgetTester tester, String screen) async {
  print('SCREEN: $screen');
  if (_holdSeconds > 0) {
    await Future<void>.delayed(const Duration(seconds: _holdSeconds));
    await tester.pump();
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('handshake → scan → home → fault list → detail', (tester) async {
    // Equivalent of `OBD_TRANSPORT=tcp` in .env, before the app-wide session
    // is first used.
    dotenv.testLoad(fileInput: 'OBD_TRANSPORT=tcp\nOBD_SIMULATOR_PORT=35000');
    final session = VehicleSession.instance;
    expect(session.isSimulator, isTrue);

    await tester.pumpWidget(
      MaterialApp(
        theme: MekoTheme.light,
        home: const BluetoothHandshakePage(),
        onGenerateRoute: AppRouter.onGenerateRoute,
      ),
    );

    // 1. Handshake screen: link, ELM327 handshake and scan over TCP.
    expect(find.text('Connecting to ELM327 simulator'), findsOneWidget);
    await _pumpUntilFound(tester, find.textContaining('fault code'));
    final faultCount = session.report!.allDtcs.length;
    print(
      'Link: ${session.linkDescription}; '
      'adapter: ${session.adapterInfo?.adapterVersion}; '
      'codes: ${session.report!.allDtcs.join(', ')}',
    );
    expect(find.byIcon(Icons.check_circle), findsNWidgets(4));
    await _hold(tester, 'handshake');

    // 2. Success screen.
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    await _hold(tester, 'success');
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();

    // 3. Home: counts come from the scan.
    expect(
      find.text('$faultCount Error codes found', findRichText: true),
      findsOneWidget,
    );
    await _hold(tester, 'home');

    // 4. Fault list.
    await tester.tap(
      find.descendant(
        of: find.byType(BottomNavigationBar),
        matching: find.text('Fault list'),
      ),
    );
    await tester.pumpAndSettle();
    final firstCode = session.faultNotifications!.first.code;
    expect(find.text(firstCode), findsOneWidget);
    await _hold(tester, 'fault list');

    // 5. Fault detail.
    await tester.tap(find.text(firstCode));
    await tester.pumpAndSettle();
    expect(find.text(firstCode), findsOneWidget);
    await _hold(tester, 'fault detail');

    await session.disconnect();
  });
}
