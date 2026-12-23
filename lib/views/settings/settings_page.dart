import 'package:flutter/material.dart';

import '../../models/vehicle.dart';
import '../../services/supabase_service.dart';
import '../../services/vehicle_registry.dart';
import '../../services/vehicle_session.dart';
import '../../ui/theme/meko_colors.dart';
import '../../ui/theme/meko_text_styles.dart';
import '../../ui/widgets/meko_app_bar.dart';
import '../../utils/formatters.dart';

/// Settings page — vehicle info, sync status, reset, and sign out.
///
/// Layout from the mockup: maroon AppBar, vehicle image, vehicle name + VIN,
/// last synced label, "Reset Data & Change cars", "Sign out".
class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, this.session, this.vehicle});

  /// Defaults to [VehicleSession.instance]; injectable for tests.
  final VehicleSession? session;

  /// Defaults to the signed-in customer's vehicle from their profile.
  final Vehicle? vehicle;

  @override
  Widget build(BuildContext context) {
    final session = this.session ?? VehicleSession.instance;
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) => _buildSettings(context, session),
    );
  }

  Widget _buildSettings(BuildContext context, VehicleSession session) {
    final vehicle =
        this.vehicle ?? VehicleRegistry.cachedVehicle(session.vehicleId);
    final vin = vehicle?.vin ?? session.vin;
    final synced = [vehicle?.lastSyncedAt, session.reportedAt]
        .whereType<DateTime>()
        .fold<DateTime?>(
          null,
          (latest, t) => latest == null || t.isAfter(latest) ? t : latest,
        );
    final details = <(String, String)>[
      if (vehicle?.registration case final reg? when reg.trim().isNotEmpty)
        ('Registration', reg.toUpperCase()),
      if (vehicle?.fuelType case final fuel? when fuel.trim().isNotEmpty)
        ('Fuel type', fuel),
      if (vehicle?.transmission case final gearbox?
          when gearbox.trim().isNotEmpty)
        ('Transmission', gearbox),
      if (vehicle?.engineSize case final engine? when engine.trim().isNotEmpty)
        ('Engine', engine),
    ];

    return Scaffold(
      backgroundColor: MekoColors.background,
      appBar: const MekoAppBar(title: 'Settings', showBack: false),
      body: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            const SizedBox(height: 24),

            // --- Vehicle Image ---
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Container(
                width: double.infinity,
                height: 200,
                color: MekoColors.textPrimary.withValues(alpha: 0.08),
                child: _VehicleImage(url: vehicle?.imageUrl),
              ),
            ),

            const SizedBox(height: 20),

            // --- Vehicle Name ---
            Text(
              vehicle?.displayName ?? 'No car linked yet',
              style: MekoTextStyles.headlineSmall.copyWith(
                color: MekoColors.textPrimary,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 4),

            // --- VIN ---
            Text(
              vin == null ? 'VIN not reported yet' : 'VIN $vin',
              style: MekoTextStyles.bodyMedium.copyWith(
                color: MekoColors.textSecondary,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),

            // --- Last Synced ---
            Text(
              synced == null
                  ? 'Not synced yet'
                  : 'Last synced: ${MekoFormat.ago(synced)}',
              style: MekoTextStyles.bodySmall.copyWith(
                color: MekoColors.textSecondary,
              ),
              textAlign: TextAlign.center,
            ),

            // --- Specification (filled in by the mechanic) ---
            if (details.isNotEmpty) ...[
              const SizedBox(height: 20),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: MekoColors.border),
                ),
                child: Column(
                  children: [
                    for (final (label, value) in details)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                label,
                                style: MekoTextStyles.bodyMedium.copyWith(
                                  color: MekoColors.textSecondary,
                                ),
                              ),
                            ),
                            Text(
                              value,
                              style: MekoTextStyles.bodyMedium.copyWith(
                                color: MekoColors.textPrimary,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ],

            const SizedBox(height: 40),

            // --- Reset Data & Change cars ---
            _SettingsOption(
              label: 'Reset Data & Change cars',
              onTap: () {
                // TODO: Clear local data and navigate to onboarding
                showDialog(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    title: const Text('Reset Data'),
                    content: const Text(
                      'This will clear all vehicle data and return to setup. Continue?',
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.of(ctx).pop(),
                        child: const Text('Cancel'),
                      ),
                      TextButton(
                        onPressed: () {
                          Navigator.of(ctx).pop();
                          Navigator.of(context).pushNamedAndRemoveUntil(
                            '/authenticationPage',
                            (route) => false,
                          );
                        },
                        child: const Text('Reset'),
                      ),
                    ],
                  ),
                );
              },
            ),

            const SizedBox(height: 8),

            // --- Sign Out ---
            _SettingsOption(
              label: 'Sign out',
              onTap: () async {
                final navigator = Navigator.of(context);
                await SupabaseService.signOut();
                await VehicleSession.instance.clear();
                navigator.pushNamedAndRemoveUntil(
                  '/authenticationPage',
                  (route) => false,
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// A tappable settings row matching the mockup style.
class _SettingsOption extends StatelessWidget {
  const _SettingsOption({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 14),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Text(
            label,
            style: MekoTextStyles.bodyLarge.copyWith(
              color: MekoColors.textPrimary,
            ),
          ),
        ),
      ),
    );
  }
}

class _VehicleImage extends StatelessWidget {
  const _VehicleImage({this.url});

  final String? url;

  @override
  Widget build(BuildContext context) {
    const placeholder = Icon(
      Icons.directions_car,
      size: 80,
      color: MekoColors.textSecondary,
    );
    final url = this.url;
    if (url == null || !url.startsWith('http')) return placeholder;
    return Image.network(
      url,
      fit: BoxFit.cover,
      errorBuilder: (_, _, _) => placeholder,
    );
  }
}
