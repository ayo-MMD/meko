import 'package:flutter/material.dart';

import '../../models/appointment.dart';
import '../../models/enums.dart';
import '../../services/appointment_service.dart';
import '../../services/supabase_service.dart';
import '../../ui/theme/meko_colors.dart';
import '../../ui/theme/meko_text_styles.dart';
import '../../ui/widgets/meko_app_bar.dart';
import '../../ui/widgets/meko_status.dart';
import '../../utils/formatters.dart';
import 'appointment_detail_page.dart';
import 'booking_page.dart';

/// Appointment List: upcoming bookings first, then past ones.
class AppointmentsPage extends StatefulWidget {
  const AppointmentsPage({super.key, this.backend});

  /// Defaults to Supabase; injectable for tests.
  final AppointmentBackend? backend;

  @override
  State<AppointmentsPage> createState() => _AppointmentsPageState();
}

class _AppointmentsPageState extends State<AppointmentsPage> {
  late final AppointmentBackend _backend =
      widget.backend ?? const SupabaseAppointmentBackend();
  List<Appointment>? _appointments;
  bool _failed = false;

  bool get _canLoad => widget.backend != null || SupabaseService.isReady;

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
    if (!_canLoad) {
      setState(() => _appointments = const []);
      return;
    }
    try {
      final list = await _backend.list();
      if (!mounted) return;
      setState(() {
        _appointments = list;
        _failed = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _failed = true);
    }
  }

  void _book() => Navigator.of(context).push(
    MaterialPageRoute(builder: (_) => BookingPage(backend: widget.backend)),
  );

  @override
  Widget build(BuildContext context) {
    final appointments = _appointments;
    final now = DateTime.now();
    final upcoming =
        appointments
            ?.where(
              (a) =>
                  a.status == AppointmentStatus.activeJob ||
                  (a.status == AppointmentStatus.upcoming &&
                      a.scheduledDate.isAfter(
                        now.subtract(const Duration(hours: 12)),
                      )),
            )
            .toList()
          ?..sort((a, b) => a.scheduledDate.compareTo(b.scheduledDate));
    final past = appointments
        ?.where((a) => !(upcoming?.contains(a) ?? false))
        .toList();

    return Scaffold(
      backgroundColor: MekoColors.background,
      appBar: const MekoAppBar(title: 'Appointments', showBack: false),
      floatingActionButton: appointments == null || appointments.isEmpty
          ? null
          : FloatingActionButton.extended(
              onPressed: _book,
              backgroundColor: MekoColors.primary,
              foregroundColor: MekoColors.textOnPrimary,
              icon: const Icon(Icons.add),
              label: const Text('Book'),
            ),
      body: appointments == null
          ? (_failed
                ? MekoEmptyState(
                    icon: Icons.wifi_off,
                    title: 'Could not load appointments',
                    message: 'Check your connection and try again.',
                    action: TextButton(
                      onPressed: _load,
                      child: const Text('Retry'),
                    ),
                  )
                : const Center(
                    child: CircularProgressIndicator(color: MekoColors.primary),
                  ))
          : RefreshIndicator(
              color: MekoColors.primary,
              onRefresh: _load,
              child: appointments.isEmpty
                  ? ListView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      children: [
                        SizedBox(
                          height: 420,
                          child: MekoEmptyState(
                            icon: Icons.calendar_today_outlined,
                            title: 'No appointments yet',
                            message:
                                'Book a check-up or a repair with your '
                                'mechanic.',
                            action: OutlinedButton(
                              onPressed: _book,
                              style: OutlinedButton.styleFrom(
                                foregroundColor: MekoColors.primary,
                                side: const BorderSide(
                                  color: MekoColors.primary,
                                ),
                              ),
                              child: const Text('Book an appointment'),
                            ),
                          ),
                        ),
                      ],
                    )
                  : ListView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
                      children: [
                        if (upcoming!.isNotEmpty) ...[
                          const MekoSectionTitle('Upcoming'),
                          for (final a in upcoming)
                            _AppointmentCard(appointment: a),
                          const SizedBox(height: 12),
                        ],
                        if (past!.isNotEmpty) ...[
                          const MekoSectionTitle('Past'),
                          for (final a in past)
                            _AppointmentCard(appointment: a),
                        ],
                      ],
                    ),
            ),
    );
  }
}

class _AppointmentCard extends StatelessWidget {
  const _AppointmentCard({required this.appointment});

  final Appointment appointment;

  @override
  Widget build(BuildContext context) {
    final date = appointment.scheduledDate.toLocal();
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: MekoCard(
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => AppointmentDetailPage(appointment: appointment),
          ),
        ),
        child: Row(
          children: [
            // Date block
            Container(
              width: 56,
              padding: const EdgeInsets.symmetric(vertical: 8),
              decoration: BoxDecoration(
                color: MekoColors.primary.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                children: [
                  Text(
                    MekoFormat.shortWeekday(date.weekday),
                    style: MekoTextStyles.bodySmall.copyWith(
                      color: MekoColors.primary,
                    ),
                  ),
                  Text(
                    '${date.day}',
                    style: MekoTextStyles.headlineSmall.copyWith(
                      color: MekoColors.primary,
                    ),
                  ),
                  Text(
                    MekoFormat.shortMonth(date.month),
                    style: MekoTextStyles.bodySmall.copyWith(
                      color: MekoColors.primary,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    appointment.displayTitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: MekoTextStyles.bodyMedium.copyWith(
                      color: MekoColors.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    [
                      MekoFormat.time(appointment.scheduledDate),
                      if (appointment.faultCode case final code?) code,
                    ].join(' · '),
                    style: MekoTextStyles.bodySmall.copyWith(
                      color: MekoColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      MekoPill.appointment(appointment.status),
                      if (appointment.canReview) ...[
                        const SizedBox(width: 8),
                        Text(
                          'Rate your visit',
                          style: MekoTextStyles.bodySmall.copyWith(
                            color: MekoColors.primary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
            const Icon(Icons.chevron_right, color: MekoColors.textSecondary),
          ],
        ),
      ),
    );
  }
}
