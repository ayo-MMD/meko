import 'package:flutter/material.dart';

import '../../models/enums.dart';
import '../../models/notification.dart';
import '../../services/vehicle_session.dart';
import '../../ui/theme/meko_colors.dart';
import '../../ui/theme/meko_text_styles.dart';
import '../../ui/widgets/meko_app_bar.dart';
import '../../ui/widgets/meko_status.dart';

/// Fault List page: the car's open faults by severity (High, Medium, Low).
///
/// Each card shows the code, its plain-English title, severity, whether a
/// repair is booked, and a dot while the driver hasn't opened it yet.
/// Tapping a card opens the Fault Detail page.
class FaultListPage extends StatelessWidget {
  const FaultListPage({super.key, this.session});

  /// Defaults to [VehicleSession.instance]; injectable for tests.
  final VehicleSession? session;

  @override
  Widget build(BuildContext context) {
    final session = this.session ?? VehicleSession.instance;
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        backgroundColor: MekoColors.background,
        appBar: const MekoAppBar(title: 'Fault list', showBack: false),
        body: ListenableBuilder(
          listenable: session,
          builder: (context, _) {
            final faults = session.faultNotifications;
            int count(bool Function(NotificationSeverity) test) =>
                faults?.where((f) => test(f.severity)).length ?? 0;
            return Column(
              children: [
                // --- Severity Tabs ---
                TabBar(
                  labelColor: MekoColors.severityHigh,
                  unselectedLabelColor: MekoColors.textSecondary,
                  indicatorColor: MekoColors.primary,
                  labelStyle: MekoTextStyles.label,
                  unselectedLabelStyle: MekoTextStyles.label,
                  tabs: [
                    Tab(
                      icon: const Icon(Icons.warning_rounded, size: 22),
                      text: _tabLabel('High', count((s) => s.isHighRisk)),
                    ),
                    Tab(
                      icon: const Icon(Icons.warning_amber_rounded, size: 22),
                      text: _tabLabel(
                        'Medium',
                        count((s) => s == NotificationSeverity.medium),
                      ),
                    ),
                    Tab(
                      icon: const Icon(Icons.info_outline, size: 22),
                      text: _tabLabel(
                        'Low',
                        count((s) => s == NotificationSeverity.low),
                      ),
                    ),
                  ],
                ),

                // --- Why some codes have no analysis (if any) ---
                if (session.analysisNotice case final notice?)
                  _NoticeBanner(notice),

                // --- Fault lists ---
                Expanded(
                  child: TabBarView(
                    children: [
                      for (final severity in const [
                        NotificationSeverity.high,
                        NotificationSeverity.medium,
                        NotificationSeverity.low,
                      ])
                        RefreshIndicator(
                          color: MekoColors.primary,
                          onRefresh: session.refreshFaults,
                          child: _DtcListView(
                            severity: severity,
                            faults: faults,
                            session: session,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  static String _tabLabel(String label, int count) =>
      count == 0 ? label : '$label ($count)';
}

class _NoticeBanner extends StatelessWidget {
  const _NoticeBanner(this.notice);

  final String notice;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: MekoColors.severityMedium.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            Icons.info_outline,
            size: 18,
            color: MekoColors.textSecondary,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              notice,
              style: MekoTextStyles.bodySmall.copyWith(
                color: MekoColors.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Scrollable list of fault cards of one severity.
class _DtcListView extends StatelessWidget {
  const _DtcListView({
    required this.severity,
    required this.faults,
    required this.session,
  });

  final NotificationSeverity severity;
  final List<DtcNotification>? faults;
  final VehicleSession session;

  @override
  Widget build(BuildContext context) {
    final all = faults;
    // The "High" tab also lists CRITICAL faults, most severe first.
    final items = [
      for (final fault in all ?? const <DtcNotification>[])
        if (severity == NotificationSeverity.high
            ? fault.severity.isHighRisk
            : fault.severity == severity)
          fault,
    ];

    if (items.isEmpty) {
      // Scrollable so pull-to-refresh still works on an empty tab.
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          SizedBox(
            height: 360,
            child: all == null
                ? const MekoEmptyState(
                    icon: Icons.bluetooth_searching,
                    title: 'No scan yet',
                    message:
                        'Connect your Vgate adapter to check your car for '
                        'faults.',
                  )
                : MekoEmptyState(
                    icon: Icons.check_circle_outline,
                    title: 'No ${severity.label.toLowerCase()} faults',
                    message: all.isEmpty
                        ? 'Your car has no open faults.'
                        : null,
                  ),
          ),
        ],
      );
    }

    return ListView.separated(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(16),
      itemCount: items.length,
      separatorBuilder: (_, _) => const SizedBox(height: 12),
      itemBuilder: (context, index) {
        final fault = items[index];
        return _DtcCard(
          notification: fault,
          analysing: session.isAnalysing(fault.code),
        );
      },
    );
  }
}

/// A single fault card in the list.
class _DtcCard extends StatelessWidget {
  const _DtcCard({required this.notification, this.analysing = false});

  final DtcNotification notification;

  /// First time Meko sees this code: its explanation is being written.
  final bool analysing;

  @override
  Widget build(BuildContext context) {
    final severityColor = notification.severity.color;
    final status = notification.status ?? NotificationStatus.pending;
    return MekoCard(
      onTap: () =>
          Navigator.of(context).pushNamed('/fault', arguments: notification),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (notification.isRecorded && !notification.isRead) ...[
                Container(
                  key: const ValueKey('unread-dot'),
                  width: 8,
                  height: 8,
                  decoration: const BoxDecoration(
                    color: MekoColors.primary,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Text(
                  notification.code,
                  style: MekoTextStyles.headlineSmall.copyWith(
                    color: MekoColors.textPrimary,
                    fontSize: 16,
                  ),
                ),
              ),
              Icon(Icons.error_outline, size: 18, color: severityColor),
              const SizedBox(width: 4),
              Text(
                notification.severity.label,
                style: MekoTextStyles.bodySmall.copyWith(
                  color: severityColor,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (notification.description case final description?)
            Text(
              description,
              style: MekoTextStyles.bodyMedium.copyWith(
                color: MekoColors.textPrimary,
              ),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            )
          else if (analysing)
            Row(
              children: [
                const SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: MekoColors.textSecondary,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  'Analysing…',
                  style: MekoTextStyles.bodySmall.copyWith(
                    color: MekoColors.textSecondary,
                  ),
                ),
              ],
            )
          else
            Text(
              'Explanation not available yet',
              style: MekoTextStyles.bodyMedium.copyWith(
                color: MekoColors.textSecondary,
              ),
            ),
          if (notification.isRecorded) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                MekoPill.booking(
                  notification.isBooked ? NotificationStatus.booked : status,
                ),
                const Spacer(),
                const Icon(
                  Icons.chevron_right,
                  color: MekoColors.textSecondary,
                  size: 20,
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
