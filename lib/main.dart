import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';

import 'app.dart';
import 'routing/app_router.dart';
import 'services/supabase_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Load environment variables from .env
  await dotenv.load(fileName: '.env');

  // Initialise Supabase with credentials from .env
  await SupabaseService.init();

  // Magic Link sessions persist across launches: skip the login screen.
  final signedIn = SupabaseService.currentSession != null;
  if (signedIn) unawaited(SupabaseService.loadCurrentUserProfile());

  runApp(
    MekoApp(
      initialRoute: signedIn
          ? AppRouter.connectVehicle
          : AppRouter.authenticationPage,
    ),
  );
}
