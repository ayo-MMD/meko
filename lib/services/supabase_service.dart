import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../core/env_config.dart';
import '../core/exceptions.dart';
import '../models/app_user.dart';

/// Response payload from `verify_and_activate_customer` RPC.
class VerificationResult {
  const VerificationResult({
    required this.success,
    this.userEmail,
    this.message,
  });

  final bool success;
  final String? userEmail;
  final String? message;

  factory VerificationResult.fromList(List<dynamic> list) {
    if (list.isEmpty) {
      return const VerificationResult(
        success: false,
        message: 'No response received from verification server.',
      );
    }
    final item = list.first;
    if (item is Map<String, dynamic>) {
      return VerificationResult(
        success: item['success'] == true,
        userEmail: item['user_email'] as String?,
        message: item['message'] as String?,
      );
    }
    return const VerificationResult(
      success: false,
      message: 'Unexpected response format from server.',
    );
  }

  factory VerificationResult.fromMap(Map<String, dynamic> map) {
    return VerificationResult(
      success: map['success'] == true,
      userEmail: map['user_email'] as String?,
      message: map['message'] as String?,
    );
  }
}

/// Supabase credentials resolved from `.env`.
typedef SupabaseCredentials = ({String url, String publicKey});

/// Singleton wrapper around the Supabase client and helper operations.
///
/// The app only ever holds the **public** key (anon / publishable). Every
/// query runs under Row Level Security as the current session, which is what
/// enforces Meko's shop-scoped data isolation. Privileged (service-role)
/// access must live server-side: Postgres `SECURITY DEFINER` functions or
/// Edge Functions, never in the mobile bundle.
class SupabaseService {
  SupabaseService._();

  static SupabaseClient get client => Supabase.instance.client;

  /// Cached active user session state.
  static AppUser? currentUser;

  /// `.env` keys that must never be bundled: `.env` ships inside the app as
  /// a Flutter asset, so anything in it is readable by anyone with the APK
  /// or IPA.
  static const List<String> forbiddenEnvKeys = [
    'SUPABASE_SECRET_KEY',
    'SUPABASE_SERVICE_ROLE_KEY',
    'SUPABASE_SERVICE_KEY',
  ];

  /// Initialise Supabase SDK with credentials from `.env`.
  /// Must be called in `main()` before `runApp`.
  ///
  /// Throws [MekoException] when credentials are missing or when a secret
  /// key is found in `.env`, so misconfiguration fails loudly at launch
  /// instead of surfacing later as silent 401s or a leaked key.
  static Future<void> init() async {
    final credentials = resolveCredentials(dotenv.env);
    await Supabase.initialize(
      url: credentials.url,
      publishableKey: credentials.publicKey,
      headers: {'Content-Type': 'application/json'},
    );
  }

  /// Validates `.env` and picks the public key.
  ///
  /// `SUPABASE_ANON_KEY` is canonical; `SUPABASE_PUB_KEY` is accepted as a
  /// legacy fallback. Rejects any service-role / secret key.
  @visibleForTesting
  static SupabaseCredentials resolveCredentials(Map<String, String> env) {
    final bundledSecrets = [
      for (final key in forbiddenEnvKeys)
        if ((env[key] ?? '').trim().isNotEmpty) key,
    ];
    if (bundledSecrets.isNotEmpty) {
      throw MekoException(
        'Remove ${bundledSecrets.join(', ')} from .env: it is bundled into '
        'the app binary. Use server-side functions for privileged access and '
        'rotate the key if a build containing it was ever distributed.',
        code: 'supabase_secret_in_bundle',
      );
    }

    final url = (env[EnvConfig.supabaseUrl] ?? '').trim();
    final anonKey = (env[EnvConfig.supabaseAnonKey] ?? '').trim();
    final publicKey = anonKey.isNotEmpty
        ? anonKey
        : (env[EnvConfig.supabasePubKey] ?? '').trim();

    final missing = [
      if (url.isEmpty) EnvConfig.supabaseUrl,
      if (publicKey.isEmpty) EnvConfig.supabaseAnonKey,
    ];
    if (missing.isNotEmpty) {
      throw MekoException(
        'Missing ${missing.join(' and ')} in .env (see .env.example).',
        code: 'supabase_config_missing',
      );
    }

    if (_isSecretKey(publicKey)) {
      throw const MekoException(
        'The key in ${EnvConfig.supabaseAnonKey} is a secret/service-role '
        'key. Use the anon (publishable) key and rotate the exposed secret.',
        code: 'supabase_secret_in_bundle',
      );
    }

    return (url: url, publicKey: publicKey);
  }

  /// `sb_secret_…` keys, or legacy JWT keys whose role is `service_role`.
  static bool _isSecretKey(String key) {
    if (key.startsWith('sb_secret_')) return true;
    final parts = key.split('.');
    if (parts.length != 3) return false;
    try {
      final payload = utf8.decode(
        base64Url.decode(base64Url.normalize(parts[1])),
      );
      final claims = jsonDecode(payload);
      return claims is Map && claims['role'] == 'service_role';
    } on FormatException {
      return false; // not a JWT
    }
  }

  /// Calls `rpc/verify_and_activate_customer` with the provided garage ID and username.
  static Future<VerificationResult> verifyAndActivateCustomer({
    required String garageId,
    required String customerUsername,
  }) async {
    try {
      final response = await client.rpc(
        'verify_and_activate_customer',
        params: {
          'p_garage_id': garageId,
          'p_customer_username': customerUsername,
        },
      );

      if (response is List) {
        return VerificationResult.fromList(response);
      } else if (response is Map<String, dynamic>) {
        return VerificationResult.fromMap(response);
      }

      return VerificationResult(
        success: response == true,
        message: response?.toString(),
      );
    } catch (e) {
      debugPrint('Error calling verify_and_activate_customer: $e');
      return VerificationResult(success: false, message: e.toString());
    }
  }

  /// Fetches a user record joined with customer and vehicle data (`*, customer(*), vehicle(*)`).
  ///
  /// Runs under RLS as the current session. With no signed-in session (the
  /// app currently has none: onboarding is an anonymous RPC) RLS should hide
  /// every `user` row, so this returns `null` until the profile is served by
  /// an authorised path (signed-in session or a server-side function).
  static Future<AppUser?> getUserWithRelations({
    String? userId,
    String? email,
  }) async {
    try {
      final query = client.from('user').select('*, customer(*), vehicle(*)');

      final dynamic response;
      if (userId != null && userId.isNotEmpty) {
        response = await query.eq('id', userId).maybeSingle();
      } else if (email != null && email.isNotEmpty) {
        response = await query.eq('email', email).maybeSingle();
      } else {
        return null;
      }

      if (response != null && response is Map<String, dynamic>) {
        final user = AppUser.fromJson(response);
        currentUser = user;
        return user;
      }
      if (client.auth.currentSession == null) {
        debugPrint(
          'getUserWithRelations: no row visible under RLS without a '
          'signed-in session.',
        );
      }
      return null;
    } catch (e) {
      debugPrint('Error fetching user with relations: $e');
      return null;
    }
  }
}
