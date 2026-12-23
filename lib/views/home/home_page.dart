import 'package:flutter/material.dart';

import '../../models/booking.dart';
import '../../models/enums.dart';
import '../../models/repair_partner.dart';
import '../../services/appointment_service.dart';
import '../../services/supabase_service.dart';
import '../../services/vehicle_session.dart';
import '../../ui/theme/meko_colors.dart';
import '../../ui/theme/meko_text_styles.dart';
import '../../utils/formatters.dart';
import '../bookings/repair_partner_page.dart';
import 'fuel_history_page.dart';

/// Home Page dashboard — shows fault summary, fuel efficiency, and garage info.
///
/// This is the primary landing page after onboarding, sitting inside
/// the MainShell bottom navigation wrapper.
///
/// Fault counts are the car's open faults ([VehicleSession.faultNotifications]),
/// the fuel card its latest trip and the garage card the driver's mechanic.
class HomePage extends StatelessWidget {
  const HomePage({super.key, this.session, this.appointments});

  /// Defaults to [VehicleSession.instance]; injectable for tests.
  final VehicleSession? session;

  /// Loads the repair partner; defaults to Supabase.
  final AppointmentBackend? appointments;

  @override
  Widget build(BuildContext context) {
    final session = this.session ?? VehicleSession.instance;
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) => _buildDashboard(context, session),
    );
  }

  Widget _buildDashboard(BuildContext context, VehicleSession session) {
    final faults = session.faultNotifications;
    String count(bool Function(NotificationSeverity) test) => faults == null
        ? '–'
        : '${faults.where((f) => test(f.severity)).length}';

    final totalFaults = faults == null ? '–' : '${faults.length}';
    final highRiskFaults = count((s) => s.isHighRisk);
    final midRiskFaults = count((s) => s == NotificationSeverity.medium);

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
                      text: faults?.length == 1
                          ? 'Error code found'
                          : 'Error codes found',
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
                      value: highRiskFaults,
                      label: 'High-risk\nFaults',
                      borderColor: MekoColors.severityHigh,
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: _StatCard(
                      value: midRiskFaults,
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
              ValueListenableBuilder<FuelLog?>(
                valueListenable: session.latestFuelLog,
                builder: (context, log, _) => _FuelCard(
                  log: log,
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => FuelHistoryPage(session: session),
                    ),
                  ),
                ),
              ),

              const SizedBox(height: 16),

              // --- Garage Card ---
              _GarageCard(backend: appointments),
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
        final speed = live?.speedKmh;
        final tripMpg = live?.tripMpg;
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
              if (speed != null || tripMpg != null) ...[
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: _LiveValue(
                        label: 'Speed',
                        value: speed == null
                            ? '—'
                            : '${(speed / 1.609344).round()} mph',
                      ),
                    ),
                    Expanded(
                      child: _LiveValue(
                        label: 'This trip',
                        value: tripMpg == null
                            ? '—'
                            : '${tripMpg.toStringAsFixed(1)} MPG',
                      ),
                    ),
                  ],
                ),
              ],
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

/// Latest trip fuel economy, or how to get one.
class _FuelCard extends StatelessWidget {
  const _FuelCard({required this.log, required this.onTap});

  final FuelLog? log;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final log = this.log;
    return _HomeCard(
      icon: Icons.local_gas_station,
      onTap: onTap,
      trailingLabel: 'History',
      child: log == null
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'No trips recorded yet',
                  style: MekoTextStyles.bodyMedium.copyWith(
                    color: MekoColors.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Drive with your Vgate connected to track your MPG.',
                  style: MekoTextStyles.bodySmall.copyWith(
                    color: MekoColors.textSecondary,
                  ),
                ),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  MekoFormat.date(log.recordedAt),
                  style: MekoTextStyles.bodyMedium.copyWith(
                    color: MekoColors.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  'Average of ',
                  style: MekoTextStyles.bodySmall.copyWith(
                    color: MekoColors.textSecondary,
                  ),
                ),
                Text(
                  '${log.mpg.toStringAsFixed(log.mpg >= 100 ? 0 : 1)} MPG',
                  style: MekoTextStyles.statLarge.copyWith(
                    color: MekoColors.textPrimary,
                  ),
                ),
              ],
            ),
    );
  }
}

/// The driver's mechanic; opens the Repair Partner page.
class _GarageCard extends StatefulWidget {
  const _GarageCard({this.backend});

  final AppointmentBackend? backend;

  @override
  State<_GarageCard> createState() => _GarageCardState();
}

class _GarageCardState extends State<_GarageCard> {
  RepairPartner? _partner;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    AppointmentEvents.revision.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    AppointmentEvents.revision.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final backend =
        widget.backend ??
        (SupabaseService.isReady ? const SupabaseAppointmentBackend() : null);
    if (backend == null) {
      setState(() => _loaded = true);
      return;
    }
    try {
      final partner = await backend.repairPartner();
      if (mounted) {
        setState(() {
          _partner = partner;
          _loaded = true;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loaded = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final partner = _partner;
    return _HomeCard(
      icon: Icons.store_outlined,
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) =>
              RepairPartnerPage(backend: widget.backend, partner: partner),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            partner?.brandName ?? 'Your repair partner',
            style: MekoTextStyles.bodyMedium.copyWith(
              color: MekoColors.textPrimary,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            partner?.address ??
                (_loaded ? 'Contact details and bookings' : 'Loading…'),
            style: MekoTextStyles.bodySmall.copyWith(
              color: MekoColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}

/// Bordered tappable card with a leading icon and a chevron.
class _HomeCard extends StatelessWidget {
  const _HomeCard({
    required this.icon,
    required this.child,
    required this.onTap,
    this.trailingLabel,
  });

  final IconData icon;
  final Widget child;
  final VoidCallback onTap;
  final String? trailingLabel;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: MekoColors.border),
          ),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: MekoColors.primary.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, color: MekoColors.textPrimary, size: 24),
              ),
              const SizedBox(width: 14),
              Expanded(child: child),
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (trailingLabel != null)
                    Text(
                      trailingLabel!,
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
      ),
    );
  }
}
