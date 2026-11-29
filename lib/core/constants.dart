/// Application-wide constants for Meko.
///
/// Centralises magic strings, durations, and BLE configuration values
/// derived from the SKILL.md technical specification.
class AppConstants {
  AppConstants._();

  static const String appName = 'Meko';
  static const String appVersion = '0.1.0';

  // ---------------------------------------------------------------------------
  // BLE Constants (SKILL.md §5)
  // ---------------------------------------------------------------------------

  /// Scan timeout before giving up on finding the Vgate adapter.
  static const Duration bleScanTimeout = Duration(seconds: 10);

  /// Connection timeout after a target device is found.
  static const Duration bleConnectionTimeout = Duration(seconds: 15);

  /// Mandatory delay after permission approval to let the native OS
  /// Bluetooth stack initialise (SKILL.md §5 — OS Buffer Delay).
  static const Duration blePermissionBufferDelay = Duration(milliseconds: 1000);

  // ---------------------------------------------------------------------------
  // OBD-II Simulator (ELM327-emulator over TCP)
  // ---------------------------------------------------------------------------

  /// Default `ELM327-emulator` host (iOS Simulator, desktop, `flutter test`).
  static const String obdSimulatorDefaultHost = '127.0.0.1';

  /// The Android emulator's alias for the host machine's loopback.
  static const String obdSimulatorAndroidEmulatorHost = '10.0.2.2';

  /// Default port for `python -m elm -n 35000`.
  static const int obdSimulatorDefaultPort = 35000;

  /// TCP connect timeout for the simulator socket.
  static const Duration obdSimulatorConnectTimeout = Duration(seconds: 5);

  // ---------------------------------------------------------------------------
  // Authentication (Magic Link)
  // ---------------------------------------------------------------------------

  /// Deep link the Magic Link email redirects to. Allowed by the
  /// `meko://meko.com/**` entry under Supabase → Authentication → URL
  /// Configuration → Redirect URLs, and must match the URL scheme in
  /// Info.plist / AndroidManifest.xml.
  static const String authRedirectUrl = 'meko://meko.com/connectVehicle';

  // ---------------------------------------------------------------------------
  // Supabase Tables (SKILL.md §4)
  // ---------------------------------------------------------------------------

  /// Remote error logging table.
  static const String tableErrorLogs = 'error_logs';
}
