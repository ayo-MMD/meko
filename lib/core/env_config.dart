/// Typed access to environment variables loaded from `.env`.
///
/// Keys match the variables defined in project configuration.
/// Uses `flutter_dotenv` at runtime via `dotenv.env[key]`.
class EnvConfig {
  EnvConfig._();

  // --- Supabase ---
  // Only the public (anon / publishable) key belongs in `.env`: the file is
  // bundled into the app. Service-role keys stay server-side.
  static const String supabaseUrl = 'SUPABASE_URL';
  static const String supabaseAnonKey = 'SUPABASE_ANON_KEY';

  /// Legacy name for the public key, accepted when [supabaseAnonKey] is unset.
  static const String supabasePubKey = 'SUPABASE_PUB_KEY';

  // --- Make.com Webhook ---
  static const String makeWebhookUrl = 'MAKE_WEBHOOK_URL';

  // --- OBD-II link selection & simulator (ELM327-emulator) ---
  /// `ble` (default, Vgate iCar Pro) or `tcp` (ELM327-emulator; debug and
  /// profile builds only).
  static const String obdTransport = 'OBD_TRANSPORT';
  static const String obdSimulatorHost = 'OBD_SIMULATOR_HOST';
  static const String obdSimulatorPort = 'OBD_SIMULATOR_PORT';
}
