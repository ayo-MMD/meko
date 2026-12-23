import 'package:flutter/material.dart';

import '../../models/enums.dart';
import '../theme/meko_colors.dart';
import '../theme/meko_text_styles.dart';

/// Colours and icons for fault severities.
extension SeverityStyle on NotificationSeverity {
  Color get color => switch (this) {
    NotificationSeverity.critical ||
    NotificationSeverity.high => MekoColors.severityHigh,
    NotificationSeverity.medium => MekoColors.severityMedium,
    NotificationSeverity.low => MekoColors.severityLow,
  };

  IconData get icon => switch (this) {
    NotificationSeverity.critical => Icons.error_rounded,
    NotificationSeverity.high => Icons.warning_rounded,
    NotificationSeverity.medium => Icons.warning_amber_rounded,
    NotificationSeverity.low => Icons.info_outline,
  };
}

/// Small rounded status label, e.g. red "Unbooked" / green "Booked".
class MekoPill extends StatelessWidget {
  const MekoPill({super.key, required this.label, required this.color});

  /// Fault booking status (red Unbooked, green Booked, grey Resolved).
  factory MekoPill.booking(NotificationStatus status, {Key? key}) => MekoPill(
    key: key,
    label: status.label,
    color: switch (status) {
      NotificationStatus.pending => MekoColors.severityHigh,
      NotificationStatus.booked => MekoColors.success,
      NotificationStatus.resolved => MekoColors.textSecondary,
    },
  );

  factory MekoPill.appointment(AppointmentStatus status, {Key? key}) =>
      MekoPill(
        key: key,
        label: status.label,
        color: switch (status) {
          AppointmentStatus.upcoming => MekoColors.primary,
          AppointmentStatus.activeJob => MekoColors.severityMedium,
          AppointmentStatus.completed => MekoColors.success,
          AppointmentStatus.cancelled => MekoColors.textSecondary,
        },
      );

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        label,
        style: MekoTextStyles.bodySmall.copyWith(
          color: color,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// Bordered white card used across the app.
class MekoCard extends StatelessWidget {
  const MekoCard({
    super.key,
    required this.child,
    this.onTap,
    this.padding = const EdgeInsets.all(16),
  });

  final Widget child;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final card = Container(
      width: double.infinity,
      padding: padding,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: MekoColors.border),
      ),
      child: child,
    );
    if (onTap == null) return card;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: card,
      ),
    );
  }
}

/// Centred icon + title + message, for empty and error states.
class MekoEmptyState extends StatelessWidget {
  const MekoEmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.message,
    this.action,
  });

  final IconData icon;
  final String title;
  final String? message;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 64, color: MekoColors.textSecondary),
            const SizedBox(height: 16),
            Text(
              title,
              style: MekoTextStyles.headlineSmall.copyWith(
                color: MekoColors.textPrimary,
              ),
              textAlign: TextAlign.center,
            ),
            if (message != null) ...[
              const SizedBox(height: 8),
              Text(
                message!,
                style: MekoTextStyles.bodyMedium.copyWith(
                  color: MekoColors.textSecondary,
                ),
                textAlign: TextAlign.center,
              ),
            ],
            if (action != null) ...[const SizedBox(height: 20), action!],
          ],
        ),
      ),
    );
  }
}

/// Bold section heading inside a page.
class MekoSectionTitle extends StatelessWidget {
  const MekoSectionTitle(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        text,
        style: MekoTextStyles.headlineSmall.copyWith(
          color: MekoColors.textPrimary,
          fontSize: 16,
        ),
      ),
    );
  }
}

/// "1. …", "2. …" list.
class MekoNumberedList extends StatelessWidget {
  const MekoNumberedList(this.items, {super.key});

  final List<String> items;

  @override
  Widget build(BuildContext context) {
    final style = MekoTextStyles.bodyMedium.copyWith(
      color: MekoColors.textPrimary,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < items.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(width: 22, child: Text('${i + 1}.', style: style)),
                Expanded(child: Text(items[i], style: style)),
              ],
            ),
          ),
      ],
    );
  }
}

/// Five stars filled to [rating] (rounded to the nearest half).
class MekoStars extends StatelessWidget {
  const MekoStars({super.key, required this.rating, this.size = 20});

  final double rating;
  final double size;

  @override
  Widget build(BuildContext context) {
    final halves = (rating * 2).round();
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 1; i <= 5; i++)
          Icon(
            halves >= i * 2
                ? Icons.star_rounded
                : halves == i * 2 - 1
                ? Icons.star_half_rounded
                : Icons.star_outline_rounded,
            size: size,
            color: MekoColors.severityMedium,
          ),
      ],
    );
  }
}
