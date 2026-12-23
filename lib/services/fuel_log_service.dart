import '../models/booking.dart';
import 'supabase_service.dart';

/// Where trip fuel economy is kept. [SupabaseFuelLogBackend] in the app;
/// fakes in tests.
abstract interface class FuelLogBackend {
  Future<FuelLog> save(String vehicleId, double mpg, double distanceMiles);

  /// Newest first.
  Future<List<FuelLog>> list(String vehicleId, {int limit});
}

/// `fuel_logs` rows, written under RLS for the driver's own vehicles.
class SupabaseFuelLogBackend implements FuelLogBackend {
  const SupabaseFuelLogBackend();

  @override
  Future<FuelLog> save(
    String vehicleId,
    double mpg,
    double distanceMiles,
  ) async {
    final row = await SupabaseService.client
        .from('fuel_logs')
        .insert({
          'vehicle_id': vehicleId,
          'mpg': double.parse(mpg.toStringAsFixed(1)),
          'distance_miles': double.parse(distanceMiles.toStringAsFixed(2)),
        })
        .select()
        .single();
    return FuelLog.fromJson(row);
  }

  @override
  Future<List<FuelLog>> list(String vehicleId, {int limit = 30}) async {
    final rows = await SupabaseService.client
        .from('fuel_logs')
        .select()
        .eq('vehicle_id', vehicleId)
        .order('recorded_at', ascending: false)
        .limit(limit);
    return [for (final row in rows) FuelLog.fromJson(row)];
  }
}
