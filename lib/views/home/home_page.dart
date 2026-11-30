import 'package:flutter/material.dart';

import '../../models/enums.dart';
import '../../services/vehicle_session.dart';
import '../../ui/theme/meko_colors.dart';
import '../../ui/theme/meko_text_styles.dart';

/// Home Page dashboard — shows fault summary, fuel efficiency, and garage info.
///
/// This is the primary landing page after onboarding, sitting inside
/// the MainShell bottom navigation wrapper.
///
/// Fault counts come from the latest [VehicleSession] scan; until a scan has
/// run they fall back to demo values.
class HomePage extends StatelessWidget {
  const HomePage({super.key, this.session});

  /// Defaults to [VehicleSession.instance]; injectable for tests.
  final VehicleSession? session;

  @override
  Widget build(BuildContext context) {
    final session = this.session ?? VehicleSession.instance;
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) => _buildDashboard(session),
    );
  }

  Widget _buildDashboard(VehicleSession session) {
    final faults = session.faultNotifications;
    int count(NotificationSeverity severity) =>
        faults!.where((f) => f.severity == severity).length;

    // TODO: Replace demo fallbacks with real data from Supabase
    final totalFaults = faults?.length ?? 4;
    final highRiskFaults = faults == null
        ? 2
        : faults.where((f) => f.severity.isHighRisk).length;
    final midRiskFaults = faults == null
        ? 2
        : count(NotificationSeverity.medium);
    const averageMpg = '30';
    const garageName = 'Ratcliff Autos';
    const garageAddress = '8-10 Sydenam close,\nSE27 5ZU';

    return Scaffold(
      backgroundColor: MekoColors.background,
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              const SizedBox(height: 16),

              // --- Warning Icon + Fault Count ---
              Icon(
                Icons.warning_amber_rounded,
                size: 80,
                color: MekoColors.textPrimary.withValues(alpha: 0.8),
              ),
              const SizedBox(height: 12),
              RichText(
                textAlign: TextAlign.center,
                text: TextSpan(
                  children: [
                    TextSpan(
                      text: '$totalFaults ',
                      style: MekoTextStyles.headlineLarge.copyWith(
                        color: MekoColors.textPrimary,
                      ),
                    ),
                    TextSpan(
                      text: 'Error codes found',
                      style: MekoTextStyles.bodyLarge.copyWith(
                        color: MekoColors.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 24),

              // --- High / Mid Risk Cards ---
              Row(
                children: [
                  Expanded(
                    child: _StatCard(
                      value: '$highRiskFaults',
                      label: 'High-risk\nFaults',
                      borderColor: MekoColors.severityHigh,
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: _StatCard(
                      value: '$midRiskFaults',
                      label: 'Mid-risk\nFaults',
                      borderColor: MekoColors.severityMedium,
                    ),
                  ),
                ],
              ),

              const SizedBox(height: 32),

              // --- Live engine data (while a vehicle is connected) ---
              if (session.isConnected || session.liveTelemetry.value != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 32),
                  child: _LiveDataCard(session: session),
                ),

              // --- Fuel Efficiency Section ---
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Keep track of your fuel efficiency',
                  style: MekoTextStyles.headlineSmall.copyWith(
                    color: MekoColors.textPrimary,
                    fontSize: 16,
                  ),
                ),
              ),
              const SizedBox(height: 12),

              // Fuel card
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: MekoColors.border),
                ),
                child: Row(
                  children: [
                    // Fuel icon
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: MekoColors.primary.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: const Icon(
                        Icons.local_gas_station,
                        color: MekoColors.textPrimary,
                        size: 24,
                      ),
                    ),
                    const SizedBox(width: 14),
                    // Text
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Tue, May 5 2025',
                            style: MekoTextStyles.bodyMedium.copyWith(
                              color: MekoColors.textPrimary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          Row(
                            children: [
                              Text(
                                'Average of ',
                                style: MekoTextStyles.bodySmall.copyWith(
                                  color: MekoColors.textSecondary,
                                ),
                              ),
                            ],
                          ),
                          Text(
                            '$averageMpg MPG',
                            style: MekoTextStyles.statLarge.copyWith(
                              color: MekoColors.textPrimary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    // History chevron
                    Column(
                      children: [
                        Text(
                          'History',
                          style: MekoTextStyles.bodySmall.copyWith(
                            color: MekoColors.textSecondary,
                          ),
                        ),
                        const Icon(
                          Icons.chevron_right,
                          color: MekoColors.textSecondary,
                        ),
                      ],
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 16),

              // --- Garage Card ---
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: MekoColors.border),
                ),
                child: Row(
                  children: [
                    // Garage icon
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: MekoColors.primary.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: const Icon(
                        Icons.store_outlined,
                        color: MekoColors.textPrimary,
                        size: 24,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            garageName,
                            style: MekoTextStyles.bodyMedium.copyWith(
                              color: MekoColors.textPrimary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            garageAddress,
                            style: MekoTextStyles.bodySmall.copyWith(
                              color: MekoColors.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Icon(
                      Icons.chevron_right,
                      color: MekoColors.textSecondary,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A bordered stat card showing a large number and a label.
class _StatCard extends StatelessWidget {
  const _StatCard({
    required this.value,
    required this.label,
    required this.borderColor,
  });

  final String value;
  final String label;
  final Color borderColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 16),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: MekoColors.border),
      ),
      child: Column(
        children: [
          Text(
            value,
            style: MekoTextStyles.statLarge.copyWith(
              color: MekoColors.textPrimary,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            label,
            style: MekoTextStyles.bodySmall.copyWith(
              color: MekoColors.textSecondary,
            ),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }
}

/// Live RPM and coolant readings streamed from the connected vehicle.
class _LiveDataCard extends StatelessWidget {
  const _LiveDataCard({required this.session});

  final VehicleSession session;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([session, session.liveTelemetry]),
      builder: (context, _) {
        final live = session.liveTelemetry.value;
        final streaming = session.isStreaming;
        final reconnecting = session.isReconnecting;
        final lost = session.connectionLost;
        final title = streaming
            ? 'Live engine data'
            : reconnecting
            ? 'Reconnecting to your Vgate…'
            : lost
            ? 'Connection lost'
            : 'Last engine data';
        final rpm = live?.engineRpm;
        final coolant = live?.coolantTemperatureCelsius;
        return Container(
          width: double.infinity,
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: MekoColors.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: streaming
                          ? MekoColors.success
                          : MekoColors.iconInactive,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      title,
                      style: MekoTextStyles.bodyMedium.copyWith(
                        color: MekoColors.textPrimary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (reconnecting)
                    const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: MekoColors.textSecondary,
                      ),
                    )
                  else if (lost)
                    TextButton(
                      onPressed: session.reconnect,
                      child: const Text('Reconnect'),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: _LiveValue(
                      label: 'Engine RPM',
                      value: rpm == null ? '—' : rpm.round().toString(),
                    ),
                  ),
                  Expanded(
                    child: _LiveValue(
                      label: 'Coolant',
                      value: coolant == null ? '—' : '$coolant °C',
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

class _LiveValue extends StatelessWidget {
  const _LiveValue({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          value,
          style: MekoTextStyles.statLarge.copyWith(
            color: MekoColors.textPrimary,
          ),
        ),
        Text(
          label,
          style: MekoTextStyles.bodySmall.copyWith(
            color: MekoColors.textSecondary,
          ),
        ),
      ],
    );
  }
}
