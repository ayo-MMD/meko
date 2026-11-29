import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meko/app.dart';
import 'package:meko/routing/app_router.dart';
import 'package:meko/services/supabase_service.dart';
import 'package:meko/views/onboarding/authentication_page.dart';
import 'package:meko/views/onboarding/connect_vehicle_page.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  group('maskEmail', () {
    test('keeps first and last character of the local part', () {
      expect(maskEmail('dejimomodu@gmail.com'), 'd********u@gmail.com');
      expect(maskEmail('ab@x.io'), 'a*@x.io');
      expect(maskEmail('a@x.io'), 'a*@x.io');
    });

    test('leaves non-emails untouched', () {
      expect(maskEmail('not-an-email'), 'not-an-email');
    });
  });

  group('SupabaseService.describeAuthError', () {
    test('rate limit', () {
      expect(
        SupabaseService.describeAuthError(
          const AuthException('email rate limit exceeded', statusCode: '429'),
        ),
        contains('Too many sign-in emails'),
      );
    });

    test('built-in SMTP refuses non-team addresses', () {
      expect(
        SupabaseService.describeAuthError(
          const AuthException(
            'Email address not authorized',
            statusCode: '400',
          ),
        ),
        contains('custom SMTP'),
      );
    });

    test('other auth errors pass through; network errors are generic', () {
      expect(
        SupabaseService.describeAuthError(const AuthException('Boom')),
        'Boom',
      );
      expect(
        SupabaseService.describeAuthError(Exception('offline')),
        contains('Check your connection'),
      );
    });
  });

  group('Startup routing', () {
    testWidgets('signed out: login screen', (tester) async {
      await tester.pumpWidget(const MekoApp());
      expect(find.byType(AuthenticationPage), findsOneWidget);
    });

    testWidgets('restored session: vehicle setup, no login underneath', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MekoApp(initialRoute: AppRouter.connectVehicle),
      );
      expect(find.byType(ConnectVehiclePage), findsOneWidget);
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      expect(navigator.canPop(), isFalse);
    });
  });

  test('Supabase helpers are inert before init (widget tests, offline)', () {
    expect(SupabaseService.isReady, isFalse);
    expect(SupabaseService.currentSession, isNull);
    expect(SupabaseService.authStateChanges, isNull);
  });
}
