import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meko/app.dart';
import 'package:meko/routing/app_router.dart';
import 'package:meko/services/supabase_service.dart';
import 'package:meko/views/onboarding/authentication_page.dart';
import 'package:meko/views/onboarding/connect_vehicle_page.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  group('looksLikeEmail', () {
    test('accepts ordinary addresses', () {
      expect(looksLikeEmail('driver@example.com'), isTrue);
      expect(looksLikeEmail('first.last+meko@mail.co.uk'), isTrue);
    });

    test('rejects missing parts and spaces', () {
      expect(looksLikeEmail(''), isFalse);
      expect(looksLikeEmail('driver'), isFalse);
      expect(looksLikeEmail('driver@example'), isFalse);
      expect(looksLikeEmail('@example.com'), isFalse);
      expect(looksLikeEmail('dri ver@example.com'), isFalse);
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

    testWidgets('login asks for an email only', (tester) async {
      await tester.pumpWidget(const MekoApp());
      expect(find.byType(TextField), findsOneWidget);
      expect(find.text('Enter your email'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'not-an-email');
      await tester.tap(find.text('Proceed'));
      await tester.pump();
      expect(find.text('Please enter a valid email address'), findsOneWidget);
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
