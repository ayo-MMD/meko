import 'dart:async';

import 'package:flutter/material.dart';

import '../../models/appointment.dart';
import '../../models/enums.dart';
import '../../services/appointment_service.dart';
import '../../services/vehicle_session.dart';
import '../../ui/theme/meko_colors.dart';
import '../../ui/theme/meko_text_styles.dart';
import '../../ui/widgets/meko_app_bar.dart';
import '../../ui/widgets/meko_button.dart';
import '../../ui/widgets/meko_status.dart';
import '../../utils/formatters.dart';

/// One appointment: when, where and what for. Upcoming appointments can be
/// cancelled; completed ones can be rated.
class AppointmentDetailPage extends StatefulWidget {
  const AppointmentDetailPage({
    super.key,
    required this.appointment,
    this.backend,
    this.session,
  });

  final Appointment appointment;

  /// Defaults to Supabase; injectable for tests.
  final AppointmentBackend? backend;

  /// Defaults to [VehicleSession.instance] (refreshes faults on cancel).
  final VehicleSession? session;

  @override
  State<AppointmentDetailPage> createState() => _AppointmentDetailPageState();
}

class _AppointmentDetailPageState extends State<AppointmentDetailPage> {
  late final AppointmentBackend _backend =
      widget.backend ?? const SupabaseAppointmentBackend();
  late AppointmentStatus _status = widget.appointment.status;
  late int? _rating = widget.appointment.reviewRating;
  bool _busy = false;

  Appointment get _a => widget.appointment;

  Future<void> _cancel() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Cancel appointment?'),
        content: Text(
          'Your booking on ${MekoFormat.dateTime(_a.scheduledDate)} will be '
          'cancelled.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Keep it'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: TextButton.styleFrom(
              foregroundColor: MekoColors.severityHigh,
            ),
            child: const Text('Cancel appointment'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await _backend.cancel(_a.id);
      AppointmentEvents.changed();
      unawaited((widget.session ?? VehicleSession.instance).refreshFaults());
      if (!mounted) return;
      setState(() => _status = AppointmentStatus.cancelled);
      messenger.showSnackBar(
        const SnackBar(content: Text('Appointment cancelled')),
      );
    } on BookingException catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            e.reason == 'not_cancellable'
                ? 'This appointment can no longer be cancelled. Please call '
                      'your mechanic.'
                : 'Could not cancel: ${e.message}',
          ),
        ),
      );
    } catch (_) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Could not cancel. Check your connection.'),
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _rate() async {
    final rating = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      backgroundColor: MekoColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => RatingSheet(appointment: _a, backend: _backend),
    );
    if (rating != null && mounted) setState(() => _rating = rating);
  }

  @override
  Widget build(BuildContext context) {
    final canCancel = _status == AppointmentStatus.upcoming;
    final canRate = _status == AppointmentStatus.completed && _rating == null;
    return Scaffold(
      backgroundColor: MekoColors.background,
      appBar: const MekoAppBar(title: 'Appointment'),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(24, 24, 24, 24),
        children: [
          Text(
            _a.displayTitle,
            style: MekoTextStyles.headlineMedium.copyWith(
              color: MekoColors.textPrimary,
            ),
          ),
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerLeft,
            child: MekoPill.appointment(_status),
          ),
          const SizedBox(height: 24),
          _InfoTile(
            icon: Icons.event,
            label: 'When',
            value: MekoFormat.dateTime(_a.scheduledDate),
          ),
          _InfoTile(
            icon: _a.locationType == AppointmentLocation.driver
                ? Icons.home_outlined
                : Icons.store_outlined,
            label: _a.locationType.label,
            value: _a.locationAddress ?? 'Address to be confirmed',
          ),
          if (_a.faultCode case final code?)
            _InfoTile(
              icon: Icons.warning_amber_rounded,
              label: 'Fault code',
              value: code,
            ),
          if (_rating case final rating?) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Text(
                  'Your rating',
                  style: MekoTextStyles.bodyMedium.copyWith(
                    color: MekoColors.textSecondary,
                  ),
                ),
                const SizedBox(width: 12),
                MekoStars(rating: rating.toDouble()),
              ],
            ),
          ],
        ],
      ),
      bottomNavigationBar: !canCancel && !canRate
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 12),
                child: canRate
                    ? MekoButton(label: 'Rate your mechanic', onPressed: _rate)
                    : SizedBox(
                        width: double.infinity,
                        height: 56,
                        child: OutlinedButton(
                          onPressed: _busy ? null : _cancel,
                          style: OutlinedButton.styleFrom(
                            foregroundColor: MekoColors.severityHigh,
                            side: const BorderSide(
                              color: MekoColors.severityHigh,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          child: _busy
                              ? const SizedBox(
                                  width: 22,
                                  height: 22,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: MekoColors.severityHigh,
                                  ),
                                )
                              : const Text(
                                  'Cancel appointment',
                                  style: MekoTextStyles.button,
                                ),
                        ),
                      ),
              ),
            ),
    );
  }
}

class _InfoTile extends StatelessWidget {
  const _InfoTile({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: MekoColors.primary.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, color: MekoColors.primary, size: 22),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: MekoTextStyles.bodySmall.copyWith(
                    color: MekoColors.textSecondary,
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
    );
  }
}

/// Bottom sheet to rate the mechanic after a completed appointment.
/// Pops the rating once saved.
class RatingSheet extends StatefulWidget {
  const RatingSheet({
    super.key,
    required this.appointment,
    required this.backend,
  });

  final Appointment appointment;
  final AppointmentBackend backend;

  @override
  State<RatingSheet> createState() => _RatingSheetState();
}

class _RatingSheetState extends State<RatingSheet> {
  final _comment = TextEditingController();
  int _rating = 0;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _comment.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final comment = _comment.text.trim();
      await widget.backend.submitReview(
        widget.appointment.id,
        _rating,
        comment.isEmpty ? null : comment,
      );
      AppointmentEvents.changed();
      if (mounted) Navigator.of(context).pop(_rating);
    } on BookingException catch (e) {
      if (!mounted) return;
      if (e.reason == 'already_reviewed') {
        Navigator.of(context).pop(_rating);
        return;
      }
      setState(() {
        _saving = false;
        _error = 'Could not save your rating: ${e.message}';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = 'Could not save your rating. Check your connection.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        24,
        20,
        24,
        24 + MediaQuery.of(context).viewInsets.bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            'How was your visit?',
            style: MekoTextStyles.headlineSmall.copyWith(
              color: MekoColors.textPrimary,
            ),
          ),
          const SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              for (var star = 1; star <= 5; star++)
                IconButton(
                  key: ValueKey('star-$star'),
                  iconSize: 40,
                  onPressed: _saving
                      ? null
                      : () => setState(() => _rating = star),
                  icon: Icon(
                    star <= _rating
                        ? Icons.star_rounded
                        : Icons.star_outline_rounded,
                    color: MekoColors.severityMedium,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _comment,
            maxLength: 1000,
            minLines: 2,
            maxLines: 4,
            decoration: InputDecoration(
              hintText: 'Anything to add? (optional)',
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ),
          if (_error case final error?) ...[
            Text(
              error,
              style: MekoTextStyles.bodySmall.copyWith(
                color: MekoColors.severityHigh,
              ),
            ),
            const SizedBox(height: 8),
          ],
          MekoButton(
            label: 'Submit rating',
            isLoading: _saving,
            onPressed: _rating == 0 ? null : _submit,
          ),
        ],
      ),
    );
  }
}
