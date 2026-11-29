import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../core/constants.dart';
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

  // ---------------------------------------------------------------------------
  // Magic Link authentication
  // ---------------------------------------------------------------------------

  /// `true` once [init] has completed (false in widget tests).
  static bool get isReady {
    try {
      return Supabase.instance.isInitialized;
    } catch (_) {
      return false; // Supabase.instance asserts when not initialised
    }
  }

  /// The signed-in session, or `null` (also when Supabase is not ready).
  static Session? get currentSession =>
      isReady ? client.auth.currentSession : null;

  /// Auth events (`signedIn` fires when the Magic Link deep link is opened),
  /// or `null` when Supabase is not ready.
  static Stream<AuthState>? get authStateChanges =>
      isReady ? client.auth.onAuthStateChange : null;

  /// Emails a Magic Link to [email]. Opening it on this device deep-links
  /// back to [AppConstants.authRedirectUrl], where supabase_flutter completes
  /// the PKCE sign-in and emits [AuthChangeEvent.signedIn].
  ///
  /// Returns `null` on success, otherwise a user-facing error message.
  static Future<String?> sendMagicLink(String email) async {
    try {
      await client.auth.signInWithOtp(
        email: email,
        emailRedirectTo: AppConstants.authRedirectUrl,
        shouldCreateUser: true,
      );
      return null;
    } catch (e) {
      debugPrint('Error sending magic link: $e');
      return describeAuthError(e);
    }
  }

  /// User-facing explanation of a failed Magic Link request.
  @visibleForTesting
  static String describeAuthError(Object error) {
    if (error is AuthException) {
      final message = error.message.toLowerCase();
      if (error.statusCode == '429' || message.contains('rate limit')) {
        return 'Too many sign-in emails have been sent. Please wait a few '
            'minutes and try again.';
      }
      if (message.contains('not authorized') ||
          message.contains('not allowed')) {
        return 'This email address cannot receive sign-in links yet. '
            "(Supabase's built-in email service only sends to your project "
            'team; configure custom SMTP to email customers.)';
      }
      return error.message;
    }
    return 'Could not send the sign-in link. Check your connection and try '
        'again.';
  }

  /// Loads the signed-in customer's profile (RLS limits it to their own
  /// row). Returns `null` when signed out.
  static Future<AppUser?> loadCurrentUserProfile() async {
    final email = currentSession?.user.email;
    if (email == null || email.isEmpty) return null;
    final user = await getUserWithRelations(email: email);
    debugPrint(
      user == null
          ? 'Profile: no row visible for the signed-in customer '
                '(has the RLS migration been run?)'
          : 'Profile loaded: ${user.vehicles.length} vehicle(s)',
    );
    return user;
  }

  /// Signs out on this device and forgets the cached profile.
  static Future<void> signOut() async {
    currentUser = null;
    if (!isReady) return;
    try {
      await client.auth.signOut();
    } catch (e) {
      debugPrint('Error signing out: $e');
    }
  }

  // ---------------------------------------------------------------------------
  // Profile
  // ---------------------------------------------------------------------------

  /// Profile columns the app needs (deliberately excludes `password`).
  static const String _profileColumns =
      'id, created_at, email, phone_number, fullname, address, status, '
      'customer(*), vehicle(*)';

  /// Fetches a user record joined with customer and vehicle data.
  ///
  /// Runs under RLS as the current session: once signed in via Magic Link,
  /// a customer can read only their own row. Without a session it returns
  /// `null`. Email matching is case-insensitive (Supabase Auth lowercases
  /// addresses).
  static Future<AppUser?> getUserWithRelations({
    String? userId,
    String? email,
  }) async {
    try {
      final query = client.from('user').select(_profileColumns);

      final dynamic response;
      if (userId != null && userId.isNotEmpty) {
        response = await query.eq('id', userId).maybeSingle();
      } else if (email != null && email.isNotEmpty) {
        response = await query.ilike('email', email).maybeSingle();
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
