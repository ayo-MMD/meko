import '../models/enums.dart';
import '../models/vehicle.dart';
import 'supabase_service.dart';

/// Finds, or registers, the signed-in customer's record for the connected
/// car, so fault notifications can be attached to it.
///
/// Matching happens on the device when possible; otherwise the
/// `register_customer_vehicle` database function decides (see
/// `supabase/migrations/20261130190000_register_vehicle_and_error_logs.sql`):
/// it reuses the vehicle with this VIN, claims a garage-created vehicle that
/// has no VIN yet, or creates a new VGATE vehicle.
class VehicleRegistry {
  VehicleRegistry._();

  /// Returns the vehicle id for the car with [vin] (`null` when the car
  /// doesn't report one), or `null` when no customer is signed in.
  /// Throws if the database call fails (the caller logs it).
  static Future<String?> resolve({String? vin}) async {
    if (!SupabaseService.isReady || SupabaseService.currentSession == null) {
      return null;
    }
    final user =
        SupabaseService.currentUser ??
        await SupabaseService.loadCurrentUserProfile();
    final vehicles = user?.vehicles ?? const <Vehicle>[];
    final normalisedVin = vin?.trim().toUpperCase();

    if (normalisedVin != null && normalisedVin.isNotEmpty) {
      for (final vehicle in vehicles) {
        if (vehicle.vin?.trim().toUpperCase() == normalisedVin) {
          return vehicle.id;
        }
      }
    } else if (vehicles.isNotEmpty) {
      final vgate = vehicles.where(
        (v) => v.connectionType == ConnectionType.vgate,
      );
      return (vgate.isNotEmpty ? vgate.first : vehicles.first).id;
    }

    final id = await SupabaseService.client.rpc(
      'register_customer_vehicle',
      params: {'p_vin': normalisedVin},
    );
    // Refresh the cached profile so it includes the new/updated vehicle.
    await SupabaseService.loadCurrentUserProfile();
    return id is String && id.isNotEmpty ? id : null;
  }
}
