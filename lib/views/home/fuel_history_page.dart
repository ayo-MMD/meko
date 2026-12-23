import 'package:flutter/material.dart';

import '../../models/booking.dart';
import '../../services/vehicle_session.dart';
import '../../ui/theme/meko_colors.dart';
import '../../ui/theme/meko_text_styles.dart';
import '../../ui/widgets/meko_app_bar.dart';
import '../../ui/widgets/meko_status.dart';
import '../../utils/formatters.dart';

/// Trip fuel economy history (UK MPG), newest first.
class FuelHistoryPage extends StatefulWidget {
  const FuelHistoryPage({super.key, this.session});

  /// Defaults to [VehicleSession.instance]; injectable for tests.
  final VehicleSession? session;

  @override
  State<FuelHistoryPage> createState() => _FuelHistoryPageState();
}

class _FuelHistoryPageState extends State<FuelHistoryPage> {
  late final VehicleSession _session =
      widget.session ?? VehicleSession.instance;
  List<FuelLog>? _logs;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final logs = await _session.fuelHistory();
      if (mounted) setState(() => _logs = logs);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final logs = _logs;
    return Scaffold(
      backgroundColor: MekoColors.background,
      appBar: const MekoAppBar(title: 'Fuel efficiency'),
      body: logs == null
          ? (_failed
                ? const MekoEmptyState(
                    icon: Icons.wifi_off,
                    title: 'Could not load your trips',
                    message: 'Check your connection and try again.',
                  )
                : const Center(
                    child: CircularProgressIndicator(color: MekoColors.primary),
                  ))
          : logs.isEmpty
          ? const MekoEmptyState(
              icon: Icons.local_gas_station_outlined,
              title: 'No trips yet',
              message:
                  'Drive with your Vgate connected and Meko will work out '
                  'your miles per gallon for each trip.',
            )
          : ListView(
              padding: const EdgeInsets.all(24),
              children: [
                _Summary(logs: logs),
                const SizedBox(height: 24),
                const MekoSectionTitle('Trips'),
                for (final log in logs)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: MekoCard(
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  MekoFormat.dateTime(log.recordedAt),
                                  style: MekoTextStyles.bodyMedium.copyWith(
                                    color: MekoColors.textPrimary,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                if (log.distanceMiles case final miles?)
                                  Text(
                                    '${miles.toStringAsFixed(1)} miles',
                                    style: MekoTextStyles.bodySmall.copyWith(
                                      color: MekoColors.textSecondary,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          Text(
                            '${log.mpg.toStringAsFixed(1)} MPG',
                            style: MekoTextStyles.headlineSmall.copyWith(
                              color: MekoColors.textPrimary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                const SizedBox(height: 8),
                Text(
                  'Estimated from engine air flow and speed (petrol cars). '
                  'UK gallons.',
                  style: MekoTextStyles.bodySmall.copyWith(
                    color: MekoColors.textSecondary,
                  ),
                ),
              ],
            ),
    );
  }
}

class _Summary extends StatelessWidget {
  const _Summary({required this.logs});

  final List<FuelLog> logs;

  @override
  Widget build(BuildContext context) {
    // Distance-weighted average: long trips count for more.
    var miles = 0.0;
    var gallons = 0.0;
    for (final log in logs) {
      final d = log.distanceMiles;
      if (d == null || d <= 0 || log.mpg <= 0) continue;
      miles += d;
      gallons += d / log.mpg;
    }
    final average = gallons > 0
        ? miles / gallons
        : logs.map((l) => l.mpg).reduce((a, b) => a + b) / logs.length;
    return MekoCard(
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Average',
                  style: MekoTextStyles.bodySmall.copyWith(
                    color: MekoColors.textSecondary,
                  ),
                ),
                Text(
                  '${average.toStringAsFixed(1)} MPG',
                  style: MekoTextStyles.statLarge.copyWith(
                    color: MekoColors.textPrimary,
                  ),
                ),
              ],
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                '${logs.length} trip${logs.length == 1 ? '' : 's'}',
                style: MekoTextStyles.bodyMedium.copyWith(
                  color: MekoColors.textPrimary,
                ),
              ),
              if (miles > 0)
                Text(
                  '${miles.toStringAsFixed(0)} miles',
                  style: MekoTextStyles.bodySmall.copyWith(
                    color: MekoColors.textSecondary,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
