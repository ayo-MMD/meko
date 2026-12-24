import 'package:flutter/material.dart';

import '../../models/booking.dart';
import '../../models/enums.dart';
import '../../models/notification.dart';
import '../../models/repair_partner.dart';
import '../../services/appointment_service.dart';
import '../../services/supabase_service.dart';
import '../../services/vehicle_session.dart';
import '../../ui/theme/meko_colors.dart';
import '../../ui/theme/meko_text_styles.dart';
import '../../ui/widgets/meko_app_bar.dart';
import '../../ui/widgets/meko_button.dart';
import '../../ui/widgets/meko_status.dart';
import '../../utils/formatters.dart';

/// Book an appointment with the driver's mechanic, optionally for a
/// [fault]: pick a day, a free time and where the work happens.
///
/// Pops `true` once booked.
class BookingPage extends StatefulWidget {
  const BookingPage({
    super.key,
    this.fault,
    this.backend,
    this.session,
    this.driverAddress,
  });

  final DtcNotification? fault;

  /// Defaults to Supabase; injectable for tests.
  final AppointmentBackend? backend;

  /// Defaults to [VehicleSession.instance] (for the vehicle id).
  final VehicleSession? session;

  /// Prefills "At my address"; defaults to the signed-in user's address.
  final String? driverAddress;

  @override
  State<BookingPage> createState() => _BookingPageState();
}

class _BookingPageState extends State<BookingPage> {
  late final AppointmentBackend _backend =
      widget.backend ?? const SupabaseAppointmentBackend();
  late final VehicleSession _session =
      widget.session ?? VehicleSession.instance;
  late final TextEditingController _address = TextEditingController(
    text: widget.driverAddress ?? SupabaseService.currentUser?.address ?? '',
  );

  bool _loading = true;
  String? _loadError;
  RepairPartner? _partner;
  List<AppointmentSlot> _slots = const [];
  DateTime? _day;
  AppointmentSlot? _slot;
  AppointmentLocation _location = AppointmentLocation.workshop;
  bool _booking = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final results = await Future.wait([
        _backend.repairPartner(),
        _backend.availableSlots(days: 14),
      ]);
      if (!mounted) return;
      final slots = results[1] as List<AppointmentSlot>;
      setState(() {
        _partner = results[0] as RepairPartner?;
        _slots = slots;
        final days = _days(slots);
        if (_day == null || !days.contains(_day)) {
          _day = days.isEmpty ? null : days.first;
        }
        if (_slot != null && !slots.any((s) => s.start == _slot!.start)) {
          _slot = null;
        }
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError =
            'Could not load available times. Check your connection '
            'and try again.';
      });
    }
  }

  static DateTime _dayOf(DateTime t) {
    final local = t.toLocal();
    return DateTime(local.year, local.month, local.day);
  }

  static List<DateTime> _days(List<AppointmentSlot> slots) =>
      {for (final slot in slots) _dayOf(slot.start)}.toList()..sort();

  /// Appointment title: the fault's short title, else "Fault P0300" (the
  /// full explanation is too long for a title).
  String get _title => switch (widget.fault) {
    final fault? => fault.title ?? 'Fault ${fault.code}',
    null => 'Vehicle check-up',
  };

  Future<void> _confirm() async {
    final slot = _slot;
    final vehicleId = _session.vehicleId ?? widget.fault?.vehicleId;
    if (slot == null) return;
    if (vehicleId == null || vehicleId.isEmpty) {
      _snack('Connect your car first so we know which car to book in.');
      return;
    }
    final address = _address.text.trim();
    if (_location == AppointmentLocation.driver && address.isEmpty) {
      _snack('Enter the address where the mechanic should come.');
      return;
    }

    setState(() => _booking = true);
    try {
      await _backend.book(
        vehicleId: vehicleId,
        slotStart: slot.start,
        location: _location,
        notificationId: widget.fault?.isRecorded == true
            ? widget.fault!.id
            : null,
        title: widget.fault == null ? null : _title,
        address: _location == AppointmentLocation.driver ? address : null,
      );
      AppointmentEvents.changed();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Booked for ${MekoFormat.dateTime(slot.start)}'),
        ),
      );
      Navigator.of(context).pop(true);
    } on BookingException catch (e) {
      if (!mounted) return;
      setState(() => _booking = false);
      _snack(_bookingMessage(e));
      if (e.slotTaken) await _load();
    } catch (e) {
      if (!mounted) return;
      setState(() => _booking = false);
      _snack('Booking failed. Check your connection and try again.');
    }
  }

  static String _bookingMessage(BookingException e) => switch (e.reason) {
    'slot_unavailable' =>
      'Sorry, that time has just been taken. Please pick another.',
    'fault_not_bookable' => 'This fault already has a booking.',
    'address_required' => 'Enter the address where the mechanic should come.',
    'too_many_bookings' =>
      'You already have several upcoming bookings. Cancel one to book '
          'another.',
    _ => 'Booking failed: ${e.message}',
  };

  void _snack(String message) => ScaffoldMessenger.of(
    context,
  ).showSnackBar(SnackBar(content: Text(message)));

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: MekoColors.background,
      appBar: const MekoAppBar(title: 'Book an appointment'),
      body: _loading
          ? const Center(
              child: CircularProgressIndicator(color: MekoColors.primary),
            )
          : _loadError != null
          ? MekoEmptyState(
              icon: Icons.wifi_off,
              title: 'Something went wrong',
              message: _loadError,
              action: TextButton(onPressed: _load, child: const Text('Retry')),
            )
          : _buildForm(),
      bottomNavigationBar: _loading || _loadError != null || _slots.isEmpty
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 12),
                child: MekoButton(
                  label: _slot == null
                      ? 'Choose a time'
                      : 'Book ${MekoFormat.dateTime(_slot!.start)}',
                  isLoading: _booking,
                  onPressed: _slot == null ? null : _confirm,
                ),
              ),
            ),
    );
  }

  Widget _buildForm() {
    final days = _days(_slots);
    final partner = _partner;
    final daySlots = [
      for (final slot in _slots)
        if (_day != null && _dayOf(slot.start) == _day) slot,
    ];

    return ListView(
      padding: const EdgeInsets.fromLTRB(24, 20, 24, 24),
      children: [
        // --- What and with whom ---
        MekoCard(
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: MekoColors.primary.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  widget.fault == null
                      ? Icons.build_outlined
                      : Icons.car_repair,
                  color: MekoColors.primary,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _title,
                      style: MekoTextStyles.bodyMedium.copyWith(
                        color: MekoColors.textPrimary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (widget.fault?.title != null)
                      Text(
                        'Fault code ${widget.fault!.code}',
                        style: MekoTextStyles.bodySmall.copyWith(
                          color: MekoColors.textSecondary,
                        ),
                      ),
                    Text(
                      'with ${partner?.brandName ?? 'your mechanic'}',
                      style: MekoTextStyles.bodySmall.copyWith(
                        color: MekoColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),

        if (_slots.isEmpty)
          MekoEmptyState(
            icon: Icons.event_busy,
            title: 'No free times',
            message: partner == null
                ? 'You are not linked to a mechanic yet.'
                : (partner.acceptsBookings
                      ? '${partner.brandName} is fully booked for the next '
                            'two weeks. Please check again later.'
                      : '${partner.brandName} has not set their opening '
                            'hours yet. Please call them to book.'),
          )
        else ...[
          // --- Day ---
          const MekoSectionTitle('Choose a day'),
          SizedBox(
            height: 74,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: days.length,
              separatorBuilder: (_, _) => const SizedBox(width: 10),
              itemBuilder: (context, i) => _DayChip(
                day: days[i],
                selected: days[i] == _day,
                onTap: () => setState(() {
                  _day = days[i];
                  _slot = null;
                }),
              ),
            ),
          ),
          const SizedBox(height: 24),

          // --- Time ---
          const MekoSectionTitle('Choose a time'),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              for (final slot in daySlots)
                ChoiceChip(
                  key: ValueKey('slot-${slot.start.toIso8601String()}'),
                  label: Text(MekoFormat.time(slot.start)),
                  selected: _slot?.start == slot.start,
                  showCheckmark: false,
                  selectedColor: MekoColors.primary,
                  backgroundColor: MekoColors.surface,
                  side: const BorderSide(color: MekoColors.border),
                  labelStyle: MekoTextStyles.label.copyWith(
                    color: _slot?.start == slot.start
                        ? MekoColors.textOnPrimary
                        : MekoColors.textPrimary,
                  ),
                  onSelected: (_) => setState(() => _slot = slot),
                ),
            ],
          ),
          const SizedBox(height: 24),

          // --- Where ---
          const MekoSectionTitle('Where'),
          _LocationOption(
            title: AppointmentLocation.workshop.label,
            subtitle: partner?.address ?? "Your mechanic's workshop",
            selected: _location == AppointmentLocation.workshop,
            onTap: () =>
                setState(() => _location = AppointmentLocation.workshop),
          ),
          const SizedBox(height: 10),
          _LocationOption(
            title: AppointmentLocation.driver.label,
            subtitle: 'The mechanic comes to you',
            selected: _location == AppointmentLocation.driver,
            onTap: () => setState(() => _location = AppointmentLocation.driver),
          ),
          if (_location == AppointmentLocation.driver) ...[
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('driver-address'),
              controller: _address,
              minLines: 2,
              maxLines: 3,
              textCapitalization: TextCapitalization.words,
              decoration: InputDecoration(
                labelText: 'Your address',
                hintText: 'House number, street, town, postcode',
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(color: MekoColors.primary),
                ),
              ),
            ),
          ],
        ],
      ],
    );
  }
}

class _DayChip extends StatelessWidget {
  const _DayChip({
    required this.day,
    required this.selected,
    required this.onTap,
  });

  final DateTime day;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final fg = selected ? MekoColors.textOnPrimary : MekoColors.textPrimary;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        width: 62,
        decoration: BoxDecoration(
          color: selected ? MekoColors.primary : MekoColors.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected ? MekoColors.primary : MekoColors.border,
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              MekoFormat.shortWeekday(day.weekday),
              style: MekoTextStyles.bodySmall.copyWith(color: fg),
            ),
            Text(
              '${day.day}',
              style: MekoTextStyles.headlineSmall.copyWith(color: fg),
            ),
            Text(
              MekoFormat.shortMonth(day.month),
              style: MekoTextStyles.bodySmall.copyWith(color: fg),
            ),
          ],
        ),
      ),
    );
  }
}

class _LocationOption extends StatelessWidget {
  const _LocationOption({
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected ? MekoColors.primary : MekoColors.border,
            width: selected ? 1.5 : 1,
          ),
        ),
        child: Row(
          children: [
            Icon(
              selected ? Icons.radio_button_checked : Icons.radio_button_off,
              color: selected ? MekoColors.primary : MekoColors.iconInactive,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: MekoTextStyles.bodyMedium.copyWith(
                      color: MekoColors.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    subtitle,
                    style: MekoTextStyles.bodySmall.copyWith(
                      color: MekoColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
