import 'package:flutter/material.dart';

import 'routing/app_router.dart';
import 'ui/theme/meko_theme.dart';

/// Root application widget for Meko.
///
/// This is the top-level widget that configures the app's theme,
/// routing, and global providers. Feature-specific configuration
/// will be added here as the app is built out.
class MekoApp extends StatelessWidget {
  const MekoApp({super.key, this.initialRoute = AppRouter.initialRoute});

  /// First screen: login, or vehicle setup when a Magic Link session was
  /// restored on launch.
  final String initialRoute;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Meko',
      debugShowCheckedModeBanner: false,
      theme: MekoTheme.light,
      initialRoute: initialRoute,
      onGenerateRoute: AppRouter.onGenerateRoute,
      // Open exactly [initialRoute] (no implicit '/' route underneath).
      onGenerateInitialRoutes: (name) => [
        AppRouter.onGenerateRoute(RouteSettings(name: name)),
      ],
    );
  }
}
