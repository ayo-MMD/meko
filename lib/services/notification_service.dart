import '../models/enums.dart';
import '../models/notification.dart';
import 'supabase_service.dart';

/// Reads the signed-in customer's fault notifications from Supabase.
///
/// Rows are written by the Make.com diagnostic scenario (one per fault code,
/// with the AI's description and severity) and readable by the customer via
/// the "Customers read own vehicle notifications" RLS policy.
class NotificationService {
  NotificationService._();

  /// The signed-in customer's Vgate vehicle (or their first vehicle), loading
  /// the profile if needed. `null` when signed out or no vehicle is linked.
  static Future<String?> currentVehicleId() async {
    final user =
        SupabaseService.currentUser ??
        await SupabaseService.loadCurrentUserProfile();
    final vehicles = user?.vehicles ?? const [];
    if (vehicles.isEmpty) return null;
    final vgate = vehicles.where(
      (v) => v.connectionType == ConnectionType.vgate,
    );
    return (vgate.isNotEmpty ? vgate.first : vehicles.first).id;
  }

  /// Unresolved notifications for [vehicleId] whose fault code is in
  /// [codes], newest first. Empty when Supabase is not ready.
  static Future<List<DtcNotification>> openNotifications(
    String vehicleId,
    List<String> codes,
  ) async {
    if (!SupabaseService.isReady || codes.isEmpty) return const [];
    final rows = await SupabaseService.client
        .from('notification')
        .select()
        .eq('vehicle_id', vehicleId)
        .inFilter('raw_code', codes)
        .isFilter('resolved_at', null)
        .order('created_at', ascending: false);
    return [for (final row in rows) DtcNotification.fromJson(row)];
  }

  /// [openNotifications] for the signed-in customer's vehicle.
  static Future<List<DtcNotification>> openNotificationsForCurrentVehicle(
    List<String> codes,
  ) async {
    final vehicleId = await currentVehicleId();
    if (vehicleId == null) return const [];
    return openNotifications(vehicleId, codes);
  }
}
