import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../services/supabase_service.dart';
import '../../ui/theme/meko_colors.dart';
import '../../ui/theme/meko_text_styles.dart';
import '../../ui/widgets/meko_button.dart';

/// Rough shape check for an email address (`name@domain.tld`, no spaces).
@visibleForTesting
bool looksLikeEmail(String value) =>
    RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(value);

/// Authentication screen — first page of the onboarding flow.
///
/// 1. The customer enters the email address their garage registered.
/// 2. A Magic Link is emailed to that address. Only the owner of the inbox
///    can open it, and the app never looks anything up before sign-in.
/// 3. Opening the link on this device deep-links back into the app, Supabase
///    signs the customer in, `activate_my_customer_account` marks them as
///    joined (or reports that no customer uses this email), their profile is
///    loaded under RLS, and the onboarding continues to vehicle setup.
class AuthenticationPage extends StatefulWidget {
  const AuthenticationPage({super.key});

  @override
  State<AuthenticationPage> createState() => _AuthenticationPageState();
}

enum _AuthStage { credentials, awaitingLink, signingIn }

class _AuthenticationPageState extends State<AuthenticationPage> {
  final _emailController = TextEditingController();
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
    _emailController.dispose();
    super.dispose();
  }

  void _showError(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: Colors.redAccent),
    );
  }

  Future<void> _handleProceed() async {
    final email = _emailController.text.trim();

    if (!looksLikeEmail(email)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please enter a valid email address')),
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

    final isCustomer = await SupabaseService.activateCustomerAccount();
    if (!mounted) return;
    if (isCustomer == false) {
      await SupabaseService.signOut();
      if (!mounted) return;
      setState(() {
        _stage = _AuthStage.credentials;
        _email = null;
      });
      _showError(
        "We couldn't find a Meko account for this email. Ask your garage "
        'to add you, then try again.',
      );
      return;
    }
    // `null` means the call failed (e.g. offline): carry on, because the
    // sign-in itself succeeded and the next launch marks them as joined.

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
          'Enter the email address your garage has for you',
          style: MekoTextStyles.bodyLarge.copyWith(
            color: MekoColors.textSecondary,
          ),
        ),

        const SizedBox(height: 40),

        // --- Email Field ---
        TextField(
          controller: _emailController,
          decoration: const InputDecoration(hintText: 'Enter your email'),
          keyboardType: TextInputType.emailAddress,
          autocorrect: false,
          autofillHints: const [AutofillHints.email],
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
          'We sent a sign-in link to $email. '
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
            child: const Text('Use a different email'),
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
