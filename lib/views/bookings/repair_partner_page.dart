import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../models/repair_partner.dart';
import '../../services/appointment_service.dart';
import '../../ui/theme/meko_colors.dart';
import '../../ui/theme/meko_text_styles.dart';
import '../../ui/widgets/meko_app_bar.dart';
import '../../ui/widgets/meko_button.dart';
import '../../ui/widgets/meko_status.dart';
import '../../utils/formatters.dart';
import 'booking_page.dart';

/// The driver's mechanic: branding, contact details, ratings, opening hours
/// and a Book button.
class RepairPartnerPage extends StatefulWidget {
  const RepairPartnerPage({super.key, this.backend, this.partner});

  /// Defaults to Supabase; injectable for tests.
  final AppointmentBackend? backend;

  /// Already loaded (e.g. by Home); refreshed in the background.
  final RepairPartner? partner;

  @override
  State<RepairPartnerPage> createState() => _RepairPartnerPageState();
}

class _RepairPartnerPageState extends State<RepairPartnerPage> {
  late final AppointmentBackend _backend =
      widget.backend ?? const SupabaseAppointmentBackend();
  late RepairPartner? _partner = widget.partner;
  bool _loading = true;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final partner = await _backend.repairPartner();
      if (!mounted) return;
      setState(() {
        _partner = partner;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _failed = _partner == null;
      });
    }
  }

  Future<void> _open(Uri uri) async {
    final messenger = ScaffoldMessenger.of(context);
    var opened = false;
    try {
      opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {}
    if (!opened) {
      messenger.showSnackBar(
        const SnackBar(content: Text('No app on this phone can open that.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final partner = _partner;
    return Scaffold(
      backgroundColor: MekoColors.background,
      appBar: const MekoAppBar(title: 'Repair partner'),
      body: partner == null
          ? (_loading
                ? const Center(
                    child: CircularProgressIndicator(color: MekoColors.primary),
                  )
                : MekoEmptyState(
                    icon: _failed ? Icons.wifi_off : Icons.store_outlined,
                    title: _failed
                        ? 'Could not load your mechanic'
                        : 'No mechanic linked yet',
                    message: _failed
                        ? 'Check your connection and try again.'
                        : 'Your account is not linked to a garage yet.',
                    action: _failed
                        ? TextButton(
                            onPressed: _load,
                            child: const Text('Retry'),
                          )
                        : null,
                  ))
          : RefreshIndicator(
              color: MekoColors.primary,
              onRefresh: _load,
              child: _PartnerDetails(partner: partner, onOpen: _open),
            ),
      bottomNavigationBar: partner == null
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 12),
                child: MekoButton(
                  label: 'Book an appointment',
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => BookingPage(backend: widget.backend),
                    ),
                  ),
                ),
              ),
            ),
    );
  }
}

class _PartnerDetails extends StatelessWidget {
  const _PartnerDetails({required this.partner, required this.onOpen});

  final RepairPartner partner;
  final Future<void> Function(Uri uri) onOpen;

  @override
  Widget build(BuildContext context) {
    final website = partner.websiteUrl;
    final websiteUri = website == null
        ? null
        : Uri.tryParse(
            website.startsWith('http') ? website : 'https://$website',
          );
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(24, 24, 24, 24),
      children: [
        // --- Brand ---
        Center(child: _Logo(partner: partner)),
        const SizedBox(height: 14),
        Text(
          partner.brandName,
          style: MekoTextStyles.headlineMedium.copyWith(
            color: MekoColors.textPrimary,
          ),
          textAlign: TextAlign.center,
        ),
        if (partner.address case final address?) ...[
          const SizedBox(height: 4),
          Text(
            address,
            style: MekoTextStyles.bodyMedium.copyWith(
              color: MekoColors.textSecondary,
            ),
            textAlign: TextAlign.center,
          ),
        ],
        const SizedBox(height: 20),

        // --- Contact ---
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            if (partner.phone case final phone?)
              _ContactButton(
                icon: Icons.call_outlined,
                label: 'Call',
                onTap: () =>
                    onOpen(Uri(scheme: 'tel', path: phone.replaceAll(' ', ''))),
              ),
            if (partner.email case final email?)
              _ContactButton(
                icon: Icons.mail_outline,
                label: 'Email',
                onTap: () => onOpen(Uri(scheme: 'mailto', path: email)),
              ),
            if (websiteUri != null)
              _ContactButton(
                icon: Icons.language,
                label: 'Website',
                onTap: () => onOpen(websiteUri),
              ),
            if (partner.address case final address?)
              _ContactButton(
                icon: Icons.directions_outlined,
                label: 'Directions',
                onTap: () => onOpen(
                  Uri.https('www.google.com', '/maps/search/', {
                    'api': '1',
                    'query': address,
                  }),
                ),
              ),
          ],
        ),
        const SizedBox(height: 24),

        // --- Ratings ---
        const MekoSectionTitle('Ratings'),
        _Ratings(partner: partner),
        const SizedBox(height: 24),

        // --- Opening hours ---
        const MekoSectionTitle('Opening hours'),
        _OpeningHoursTable(hours: partner.openingHours),
      ],
    );
  }
}

class _Logo extends StatelessWidget {
  const _Logo({required this.partner});

  final RepairPartner partner;

  @override
  Widget build(BuildContext context) {
    final initials = partner.brandName
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .take(2)
        .map((w) => w[0].toUpperCase())
        .join();
    final fallback = Container(
      width: 88,
      height: 88,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: MekoColors.primary,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        initials,
        style: MekoTextStyles.headlineMedium.copyWith(
          color: MekoColors.textOnPrimary,
        ),
      ),
    );
    final url = partner.logoUrl;
    if (url == null || !url.startsWith('http')) return fallback;
    return ClipRRect(
      borderRadius: BorderRadius.circular(20),
      child: Image.network(
        url,
        width: 88,
        height: 88,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => fallback,
      ),
    );
  }
}

class _ContactButton extends StatelessWidget {
  const _ContactButton({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Column(
          children: [
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: MekoColors.primary.withValues(alpha: 0.08),
                shape: BoxShape.circle,
              ),
              child: Icon(icon, color: MekoColors.primary),
            ),
            const SizedBox(height: 6),
            Text(
              label,
              style: MekoTextStyles.bodySmall.copyWith(
                color: MekoColors.textPrimary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Ratings extends StatelessWidget {
  const _Ratings({required this.partner});

  final RepairPartner partner;

  @override
  Widget build(BuildContext context) {
    final average = partner.averageRating;
    final total = partner.totalReviews;
    if (average == null || total == 0) {
      return Text(
        'No ratings yet. You can rate ${partner.brandName} after a '
        'completed appointment.',
        style: MekoTextStyles.bodyMedium.copyWith(
          color: MekoColors.textSecondary,
        ),
      );
    }
    return MekoCard(
      child: Row(
        children: [
          Column(
            children: [
              Text(
                average.toStringAsFixed(1),
                style: MekoTextStyles.headlineLarge.copyWith(
                  color: MekoColors.textPrimary,
                ),
              ),
              MekoStars(rating: average, size: 16),
              const SizedBox(height: 4),
              Text(
                '$total review${total == 1 ? '' : 's'}',
                style: MekoTextStyles.bodySmall.copyWith(
                  color: MekoColors.textSecondary,
                ),
              ),
            ],
          ),
          const SizedBox(width: 20),
          Expanded(
            child: Column(
              children: [
                for (var star = 5; star >= 1; star--)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 12,
                          child: Text(
                            '$star',
                            style: MekoTextStyles.bodySmall.copyWith(
                              color: MekoColors.textSecondary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: LinearProgressIndicator(
                              value: (partner.ratingCounts[star] ?? 0) / total,
                              minHeight: 8,
                              color: MekoColors.primary,
                              backgroundColor: MekoColors.divider,
                            ),
                          ),
                        ),
                      ],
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

class _OpeningHoursTable extends StatelessWidget {
  const _OpeningHoursTable({required this.hours});

  final List<OpeningHours> hours;

  @override
  Widget build(BuildContext context) {
    if (hours.isEmpty) {
      return Text(
        'Opening hours have not been set yet.',
        style: MekoTextStyles.bodyMedium.copyWith(
          color: MekoColors.textSecondary,
        ),
      );
    }
    final today = DateTime.now().weekday;
    return MekoCard(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Column(
        children: [
          for (var weekday = 1; weekday <= 7; weekday++)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(
                      MekoFormat.weekdayName(weekday),
                      style: MekoTextStyles.bodyMedium.copyWith(
                        color: MekoColors.textPrimary,
                        fontWeight: weekday == today
                            ? FontWeight.w700
                            : FontWeight.w400,
                      ),
                    ),
                  ),
                  Text(
                    _rangesFor(weekday),
                    textAlign: TextAlign.right,
                    style: MekoTextStyles.bodyMedium.copyWith(
                      color: _rangesFor(weekday) == 'Closed'
                          ? MekoColors.textSecondary
                          : MekoColors.textPrimary,
                      fontWeight: weekday == today
                          ? FontWeight.w700
                          : FontWeight.w400,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  String _rangesFor(int weekday) {
    final ranges = hours.where((h) => h.weekday == weekday).toList()
      ..sort((a, b) => a.start.compareTo(b.start));
    if (ranges.isEmpty) return 'Closed';
    return ranges
        .map((h) => '${MekoFormat.clock(h.start)} – ${MekoFormat.clock(h.end)}')
        .join('\n');
  }
}
