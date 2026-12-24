import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';

import 'app.dart';
import 'routing/app_router.dart';
import 'services/supabase_service.dart';
import 'services/vehicle_session.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Load environment variables from .env
  await dotenv.load(fileName: '.env');

  // Initialise Supabase with credentials from .env
  await SupabaseService.init();

  // Magic Link sessions persist across launches: skip the login screen.
  final signedIn = SupabaseService.currentSession != null;
  if (signedIn) {
    unawaited(SupabaseService.loadCurrentUserProfile());
    // A Magic Link that cold-starts the app lands here instead of on the
    // login screen, so mark the customer as joined here too (no-op if
    // already done).
    unawaited(SupabaseService.activateCustomerAccount());
  }

  // Reconnect to the Vgate when the customer returns to the app. The
  // listener registers itself with the binding, which keeps it alive.
  AppLifecycleListener(onResume: VehicleSession.instance.onAppResumed);

  runApp(
    MekoApp(
      initialRoute: signedIn
          ? AppRouter.connectVehicle
          : AppRouter.authenticationPage,
    ),
  );
}
