import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../services/supabase_service.dart';
import '../../ui/theme/meko_colors.dart';
import '../../ui/theme/meko_text_styles.dart';
import '../../ui/widgets/meko_button.dart';

/// Masks an email for display: `dejimomodu@gmail.com` → `d********u@gmail.com`.
@visibleForTesting
String maskEmail(String email) {
  final at = email.indexOf('@');
  if (at <= 0) return email;
  final local = email.substring(0, at);
  final domain = email.substring(at);
  if (local.length <= 2) return '${local[0]}*$domain';
  return '${local[0]}${'*' * (local.length - 2)}${local[local.length - 1]}'
      '$domain';
}

/// Authentication screen — first page of the onboarding flow.
///
/// 1. The customer enters their Garage ID and Customer Username, which
///    `verify_and_activate_customer` resolves to their account email.
/// 2. A Magic Link is emailed to that address.
/// 3. Opening the link on this device deep-links back into the app, Supabase
///    signs the customer in, their profile is loaded under RLS, and the
///    onboarding continues to vehicle setup.
class AuthenticationPage extends StatefulWidget {
  const AuthenticationPage({super.key});

  @override
  State<AuthenticationPage> createState() => _AuthenticationPageState();
}

enum _AuthStage { credentials, awaitingLink, signingIn }

class _AuthenticationPageState extends State<AuthenticationPage> {
  final _garageIdController = TextEditingController();
  final _customerIdController = TextEditingController();
  StreamSubscription<AuthState>? _authSubscription;

  _AuthStage _stage = _AuthStage.credentials;
  bool _isLoading = false;
  String? _email;

  @override
  void initState() {
    super.initState();
    _authSubscription = SupabaseService.authStateChanges?.listen((state) {
      if (state.event == AuthChangeEvent.signedIn && state.session != null) {
        _completeSignIn();
      }
    });
  }

  @override
  void dispose() {
    _authSubscription?.cancel();
    _garageIdController.dispose();
    _customerIdController.dispose();
    super.dispose();
  }

  void _showError(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: Colors.redAccent),
    );
  }

  Future<void> _handleProceed() async {
    final garageId = _garageIdController.text.trim();
    final customerUsername = _customerIdController.text.trim();

    if (garageId.isEmpty || customerUsername.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please enter both Garage ID and Customer Username'),
        ),
      );
      return;
    }

    setState(() => _isLoading = true);

    final result = await SupabaseService.verifyAndActivateCustomer(
      garageId: garageId,
      customerUsername: customerUsername,
    );

    if (!mounted) return;

    final email = result.userEmail;
    if (!result.success || email == null || email.isEmpty) {
      setState(() => _isLoading = false);
      _showError(
        result.message ?? 'Verification failed. Please check your credentials.',
      );
      return;
    }

    await _sendLink(email);
  }

  Future<void> _sendLink(String email) async {
    setState(() => _isLoading = true);
    final error = await SupabaseService.sendMagicLink(email);
    if (!mounted) return;

    setState(() => _isLoading = false);
    if (error != null) {
      _showError(error);
      return;
    }
    setState(() {
      _email = email;
      _stage = _AuthStage.awaitingLink;
    });
  }

  Future<void> _completeSignIn() async {
    if (!mounted || _stage == _AuthStage.signingIn) return;
    setState(() => _stage = _AuthStage.signingIn);

    await SupabaseService.loadCurrentUserProfile();
    if (!mounted) return;

    Navigator.of(
      context,
    ).pushNamedAndRemoveUntil('/connectVehicle', (route) => false);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: MekoColors.background,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: switch (_stage) {
            _AuthStage.credentials => _buildCredentials(),
            _AuthStage.awaitingLink => _buildAwaitingLink(),
            _AuthStage.signingIn => _buildSigningIn(),
          },
        ),
      ),
    );
  }

  Widget _buildCredentials() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 60),

        // --- Heading ---
        Text(
          "Let's go in",
          style: MekoTextStyles.headlineLarge.copyWith(
            color: MekoColors.textPrimary,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          'Enter your garage ID and customer username',
          style: MekoTextStyles.bodyLarge.copyWith(
            color: MekoColors.textSecondary,
          ),
        ),

        const SizedBox(height: 40),

        // --- Garage ID Field ---
        TextField(
          controller: _garageIdController,
          decoration: const InputDecoration(hintText: 'Enter your Garage ID'),
          textInputAction: TextInputAction.next,
        ),

        const SizedBox(height: 16),

        // --- Customer Username Field ---
        TextField(
          controller: _customerIdController,
          decoration: const InputDecoration(
            hintText: 'Enter your customer username',
          ),
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _handleProceed(),
        ),

        const Spacer(),

        // --- Proceed Button ---
        MekoButton(
          label: 'Proceed',
          onPressed: _handleProceed,
          isLoading: _isLoading,
        ),

        const SizedBox(height: 32),
      ],
    );
  }

  Widget _buildAwaitingLink() {
    final email = _email ?? '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 60),
        const Icon(
          Icons.mark_email_unread_outlined,
          size: 56,
          color: MekoColors.primary,
        ),
        const SizedBox(height: 24),
        Text(
          'Check your email',
          style: MekoTextStyles.headlineLarge.copyWith(
            color: MekoColors.textPrimary,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          'We sent a sign-in link to ${maskEmail(email)}. '
          'Open it on this device to continue.',
          style: MekoTextStyles.bodyLarge.copyWith(
            color: MekoColors.textSecondary,
          ),
        ),
        const Spacer(),
        MekoButton(
          label: 'Resend link',
          onPressed: () => _sendLink(email),
          isLoading: _isLoading,
        ),
        const SizedBox(height: 12),
        Center(
          child: TextButton(
            onPressed: () => setState(() {
              _stage = _AuthStage.credentials;
              _email = null;
            }),
            child: const Text('Use a different account'),
          ),
        ),
        const SizedBox(height: 20),
      ],
    );
  }

  Widget _buildSigningIn() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const CircularProgressIndicator(color: MekoColors.primary),
          const SizedBox(height: 16),
          Text(
            'Signing you in…',
            style: MekoTextStyles.bodyLarge.copyWith(
              color: MekoColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}
