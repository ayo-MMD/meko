import 'dart:async';

import 'package:flutter/material.dart';

import '../../models/booking.dart';
import '../../models/dtc_catalog_entry.dart';
import '../../models/enums.dart';
import '../../models/notification.dart';
import '../../services/fault_service.dart';
import '../../services/vehicle_session.dart';
import '../../ui/theme/meko_colors.dart';
import '../../ui/theme/meko_text_styles.dart';
import '../../ui/widgets/meko_app_bar.dart';
import '../../ui/widgets/meko_button.dart';
import '../../ui/widgets/meko_status.dart';
import '../../utils/formatters.dart';
import '../bookings/booking_page.dart';

/// Opened fault explanation: what the code means, what the driver may
/// notice, what it costs to fix now, and what happens if it's ignored.
/// Opening it marks the fault as read; the button books a repair.
class FaultDetailPage extends StatefulWidget {
  const FaultDetailPage({
    super.key,
    required this.notification,
    this.session,
    this.repairStats,
  });

  /// The fault as it was when opened; the latest version is read from the
  /// session (e.g. once it has been booked).
  final DtcNotification notification;

  /// Defaults to [VehicleSession.instance]; injectable for tests.
  final VehicleSession? session;

  /// Loads real repair outcomes for a code; defaults to Supabase.
  final Future<RepairStats?> Function(String code)? repairStats;

  @override
  State<FaultDetailPage> createState() => _FaultDetailPageState();
}

class _FaultDetailPageState extends State<FaultDetailPage> {
  late final VehicleSession _session =
      widget.session ?? VehicleSession.instance;
  RepairStats? _stats;

  @override
  void initState() {
    super.initState();
    unawaited(_session.markFaultsRead([widget.notification]));
    unawaited(_loadStats());
  }

  Future<void> _loadStats() async {
    final loader = widget.repairStats ?? SupabaseFaultBackend.repairStats;
    final stats = await loader(widget.notification.code);
    if (mounted && stats != null && stats.hasAverages) {
      setState(() => _stats = stats);
    }
  }

  Future<void> _book(DtcNotification fault) async {
    final booked = await Navigator.of(
      context,
    ).push<bool>(MaterialPageRoute(builder: (_) => BookingPage(fault: fault)));
    if (booked == true) await _session.refreshFaults();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _session,
      builder: (context, _) {
        final fault =
            _session.faultFor(widget.notification.code) ?? widget.notification;
        return Scaffold(
          backgroundColor: MekoColors.background,
          appBar: const MekoAppBar(title: 'Diagnostic fault'),
          body: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 24, 24, 32),
            child: _FaultBody(
              fault: fault,
              analysing: _session.isAnalysing(fault.code),
              stats: _stats,
            ),
          ),
          bottomNavigationBar: _BookingBar(fault: fault, onBook: _book),
        );
      },
    );
  }
}

class _FaultBody extends StatelessWidget {
  const _FaultBody({
    required this.fault,
    required this.analysing,
    required this.stats,
  });

  final DtcNotification fault;
  final bool analysing;
  final RepairStats? stats;

  @override
  Widget build(BuildContext context) {
    final catalog = fault.catalog;
    final body = MekoTextStyles.bodyMedium.copyWith(
      color: MekoColors.textPrimary,
    );
    final cost = fault.costEstimate;
    final fixNow = MekoFormat.gbpRange(cost?.min, cost?.max);
    final ifIgnored = MekoFormat.gbpRange(
      catalog?.costIfIgnoredMin,
      catalog?.costIfIgnoredMax,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // --- Header: code, title, severity, booking status ---
        Center(
          child: Column(
            children: [
              Text(
                fault.code,
                style: MekoTextStyles.headlineMedium.copyWith(
                  color: MekoColors.textPrimary,
                  fontWeight: FontWeight.w800,
                ),
              ),
              // Only a real short title: the meaning is shown in full below.
              if (fault.title case final title?) ...[
                const SizedBox(height: 6),
                Text(
                  title,
                  style: MekoTextStyles.bodyLarge.copyWith(
                    color: MekoColors.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                  textAlign: TextAlign.center,
                ),
              ],
              const SizedBox(height: 20),
              Icon(fault.severity.icon, size: 64, color: fault.severity.color),
              const SizedBox(height: 4),
              Text(
                '${fault.severity.label} risk',
                style: MekoTextStyles.label.copyWith(
                  color: fault.severity.color,
                ),
              ),
              if (fault.isRecorded) ...[
                const SizedBox(height: 10),
                MekoPill.booking(
                  fault.isBooked
                      ? NotificationStatus.booked
                      : (fault.status ?? NotificationStatus.pending),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 28),

        // --- What it means ---
        if (catalog != null && catalog.explanation.isNotEmpty) ...[
          const MekoSectionTitle('What this means'),
          Text(catalog.explanation, style: body),
        ] else if (fault.legacyDescription case final text?) ...[
          const MekoSectionTitle('What this means'),
          Text(text, style: body),
        ] else
          _PendingExplanation(analysing: analysing),

        // --- Symptoms ---
        if (catalog != null && catalog.symptoms.isNotEmpty) ...[
          const SizedBox(height: 24),
          const MekoSectionTitle('What you may notice'),
          MekoNumberedList(catalog.symptoms),
        ],

        // --- Cost to fix now ---
        if (cost != null && fixNow != null) ...[
          const SizedBox(height: 20),
          _CostTile(
            label: 'Estimated cost to fix now',
            value: fixNow,
            color: MekoColors.success,
          ),
          const SizedBox(height: 6),
          _CostBasisNote(cost: cost),
        ],

        // --- If ignored ---
        if (catalog != null && catalog.consequencesIfIgnored.isNotEmpty) ...[
          const SizedBox(height: 24),
          const MekoSectionTitle('However, if not fixed soon…'),
          MekoNumberedList(catalog.consequencesIfIgnored),
        ],
        if (ifIgnored != null) ...[
          const SizedBox(height: 12),
          _CostTile(
            label: 'It could then cost',
            value: ifIgnored,
            color: MekoColors.severityHigh,
          ),
        ],

        // --- Real repair data from Meko mechanics ---
        if (stats case final stats?) ...[
          const SizedBox(height: 24),
          _RepairStatsCard(stats: stats),
        ],

        // --- Where the explanation comes from ---
        if (catalog != null) ...[
          const SizedBox(height: 20),
          _SourceNote(catalog: catalog),
        ],

        // --- Details ---
        const SizedBox(height: 24),
        if (fault.appointment case final appointment?
            when appointment.status.isLive)
          _DetailRow(
            label: 'Repair booked',
            value: MekoFormat.dateTime(appointment.scheduledDate),
          ),
        if (fault.createdAt case final detected?)
          _DetailRow(label: 'Detected', value: MekoFormat.dateTime(detected)),
        if (fault.rawCode case final raw?
            when raw.isNotEmpty && raw != fault.code)
          _DetailRow(label: 'Raw code', value: raw),
      ],
    );
  }
}

class _PendingExplanation extends StatelessWidget {
  const _PendingExplanation({required this.analysing});

  final bool analysing;

  @override
  Widget build(BuildContext context) {
    return MekoCard(
      child: Row(
        children: [
          if (analysing)
            const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: MekoColors.textSecondary,
              ),
            )
          else
            const Icon(Icons.hourglass_empty, color: MekoColors.textSecondary),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              analysing
                  ? 'Analysing this fault code…'
                  : 'The explanation for this code is not available yet. '
                        'Meko will add it shortly.',
              style: MekoTextStyles.bodyMedium.copyWith(
                color: MekoColors.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CostTile extends StatelessWidget {
  const _CostTile({
    required this.label,
    required this.value,
    required this.color,
  });

  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(Icons.payments_outlined, color: color),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              label,
              style: MekoTextStyles.bodyMedium.copyWith(
                color: MekoColors.textPrimary,
              ),
            ),
          ),
          Text(
            value,
            style: MekoTextStyles.headlineSmall.copyWith(color: color),
          ),
        ],
      ),
    );
  }
}

class _RepairStatsCard extends StatelessWidget {
  const _RepairStatsCard({required this.stats});

  final RepairStats stats;

  @override
  Widget build(BuildContext context) {
    final lines = [
      if (stats.averageCostGbp case final cost?)
        'Average cost: ${MekoFormat.gbp(cost.round())}',
      if (stats.averageLabourMinutes case final minutes?)
        'Average time in the workshop: ${_duration(minutes)}',
      if (stats.mostCommonPart case final part?) 'Most common fix: $part',
      if (stats.clearedPercent case final percent?)
        'Fault cleared first time: $percent%',
    ];
    return MekoCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.verified_outlined, color: MekoColors.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'From ${stats.fixes} real repairs by Meko mechanics',
                  style: MekoTextStyles.label.copyWith(
                    color: MekoColors.textPrimary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          for (final line in lines)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                line,
                style: MekoTextStyles.bodyMedium.copyWith(
                  color: MekoColors.textPrimary,
                ),
              ),
            ),
        ],
      ),
    );
  }

  static String _duration(int minutes) {
    if (minutes < 60) return '$minutes min';
    final h = minutes ~/ 60;
    final m = minutes % 60;
    return m == 0 ? '$h h' : '$h h $m min';
  }
}

/// One line under the "cost to fix now" tile saying where the figure comes
/// from.
class _CostBasisNote extends StatelessWidget {
  const _CostBasisNote({required this.cost});

  final CostEstimate cost;

  @override
  Widget build(BuildContext context) {
    final text = switch (cost.basis) {
      CostBasis.mechanicRates when cost.parts.isNotEmpty =>
        "Your mechanic's labour rate plus typical UK prices for: "
            '${cost.parts.join(', ')}.',
      CostBasis.mechanicRates =>
        "Your mechanic's labour rate plus typical UK part prices.",
      CostBasis.catalogue => 'Typical UK garage price.',
      CostBasis.aiEstimate => 'AI estimate.',
    };
    return Text(
      text,
      key: const ValueKey('cost-basis'),
      style: MekoTextStyles.bodySmall.copyWith(color: MekoColors.textSecondary),
    );
  }
}

class _SourceNote extends StatelessWidget {
  const _SourceNote({required this.catalog});

  final DtcCatalogEntry catalog;

  @override
  Widget build(BuildContext context) {
    final text = switch (catalog.source) {
      DtcSource.mechanicVerified => 'Checked by a mechanic.',
      DtcSource.aiGenerated =>
        'This explanation was written by AI. Your mechanic will confirm '
            'the exact fault and cost.',
      DtcSource.seedReference =>
        'Your mechanic will confirm the exact fault and cost.',
    };
    return Text(
      text,
      style: MekoTextStyles.bodySmall.copyWith(
        color: MekoColors.textSecondary,
        fontStyle: FontStyle.italic,
      ),
    );
  }
}

class _DetailRow extends StatelessWidget {
  const _DetailRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 120,
            child: Text(
              label,
              style: MekoTextStyles.bodyMedium.copyWith(
                color: MekoColors.textSecondary,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: MekoTextStyles.bodyMedium.copyWith(
                color: MekoColors.textPrimary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Bottom bar: book a repair, or the booking already made.
class _BookingBar extends StatelessWidget {
  const _BookingBar({required this.fault, required this.onBook});

  final DtcNotification fault;
  final Future<void> Function(DtcNotification fault) onBook;

  @override
  Widget build(BuildContext context) {
    if (!fault.isActive) return const SizedBox.shrink();
    final Widget child;
    if (fault.isBooked) {
      final date = fault.appointment?.scheduledDate;
      child = Row(
        children: [
          const Icon(Icons.event_available, color: MekoColors.success),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              date == null
                  ? 'A repair is booked for this fault.'
                  : 'Repair booked for ${MekoFormat.dateTime(date)}.',
              style: MekoTextStyles.bodyMedium.copyWith(
                color: MekoColors.textPrimary,
              ),
            ),
          ),
        ],
      );
    } else if (!fault.isRecorded) {
      child = Text(
        'This fault is being saved. You can book a repair once it appears '
        'in your fault list.',
        style: MekoTextStyles.bodySmall.copyWith(
          color: MekoColors.textSecondary,
        ),
        textAlign: TextAlign.center,
      );
    } else {
      child = MekoButton(
        label: 'Book a repair',
        onPressed: () => onBook(fault),
      );
    }
    return SafeArea(
      child: Container(
        padding: const EdgeInsets.fromLTRB(24, 12, 24, 12),
        decoration: const BoxDecoration(
          color: MekoColors.surface,
          border: Border(top: BorderSide(color: MekoColors.divider)),
        ),
        child: child,
      ),
    );
  }
}
