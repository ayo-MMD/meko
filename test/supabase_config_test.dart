import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:meko/core/exceptions.dart';
import 'package:meko/services/supabase_service.dart';

/// Unsigned JWT with the given payload (Supabase legacy key format).
String jwt(Map<String, Object> payload) {
  String encode(Map<String, Object> json) =>
      base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');
  return '${encode({'alg': 'HS256', 'typ': 'JWT'})}.${encode(payload)}.sig';
}

Matcher throwsMeko(String code, String messagePart) => throwsA(
  isA<MekoException>()
      .having((e) => e.code, 'code', code)
      .having((e) => e.message, 'message', contains(messagePart)),
);

void main() {
  const url = 'https://example.supabase.co';
  final anonJwt = jwt({'role': 'anon', 'iss': 'supabase'});

  group('SupabaseService.resolveCredentials', () {
    test('uses SUPABASE_ANON_KEY', () {
      final c = SupabaseService.resolveCredentials({
        'SUPABASE_URL': url,
        'SUPABASE_ANON_KEY': anonJwt,
        'SUPABASE_PUB_KEY': 'sb_publishable_other',
      });
      expect(c.url, url);
      expect(c.publicKey, anonJwt);
    });

    test('falls back to legacy SUPABASE_PUB_KEY', () {
      final c = SupabaseService.resolveCredentials({
        'SUPABASE_URL': url,
        'SUPABASE_PUB_KEY': 'sb_publishable_abc123',
      });
      expect(c.publicKey, 'sb_publishable_abc123');
    });

    test('missing values fail loudly instead of silent 401s', () {
      expect(
        () => SupabaseService.resolveCredentials({}),
        throwsMeko(
          'supabase_config_missing',
          'Missing SUPABASE_URL and SUPABASE_ANON_KEY',
        ),
      );
      expect(
        () =>
            SupabaseService.resolveCredentials({'SUPABASE_ANON_KEY': anonJwt}),
        throwsMeko('supabase_config_missing', 'Missing SUPABASE_URL'),
      );
    });

    test('refuses to start with a secret key bundled in .env', () {
      expect(
        () => SupabaseService.resolveCredentials({
          'SUPABASE_URL': url,
          'SUPABASE_ANON_KEY': anonJwt,
          'SUPABASE_SECRET_KEY': 'sb_secret_xyz',
        }),
        throwsMeko('supabase_secret_in_bundle', 'Remove SUPABASE_SECRET_KEY'),
      );
    });

    test('an empty SUPABASE_SECRET_KEY= line is tolerated', () {
      expect(
        SupabaseService.resolveCredentials({
          'SUPABASE_URL': url,
          'SUPABASE_ANON_KEY': anonJwt,
          'SUPABASE_SECRET_KEY': '',
        }).publicKey,
        anonJwt,
      );
    });

    test('rejects a secret key pasted into the public key slot', () {
      expect(
        () => SupabaseService.resolveCredentials({
          'SUPABASE_URL': url,
          'SUPABASE_ANON_KEY': 'sb_secret_xyz',
        }),
        throwsMeko('supabase_secret_in_bundle', 'secret/service-role'),
      );
      expect(
        () => SupabaseService.resolveCredentials({
          'SUPABASE_URL': url,
          'SUPABASE_ANON_KEY': jwt({'role': 'service_role'}),
        }),
        throwsMeko('supabase_secret_in_bundle', 'secret/service-role'),
      );
    });
  });
}
