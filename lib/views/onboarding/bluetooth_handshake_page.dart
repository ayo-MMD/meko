import 'package:flutter/material.dart';

import '../../core/error_reporter.dart';
import '../../services/error_log_service.dart';
import '../../services/vehicle_session.dart';
import '../../ui/theme/meko_colors.dart';
import '../../ui/theme/meko_text_styles.dart';
import '../../ui/widgets/meko_button.dart';

/// Bluetooth Handshake screen — connects to the OBD-II adapter and runs the
/// first diagnostic scan.
///
/// Implements the full handshake flow from SKILL.md §6:
/// - Request permissions
/// - Wait 1000ms buffer delay
/// - Execute connectToVgateAdapter
/// - On success: ELM327 handshake + diagnostic scan ("Start Data Stream"),
///   show status indicators and enable Continue
/// - On failure: AlertDialog with Retry (NO auto-navigate, SKILL.md §6)
///
/// With `OBD_TRANSPORT=tcp` (debug builds) the same flow runs against the
/// `ELM327-emulator` over TCP instead of the Vgate over BLE; see
/// [VehicleSession].
class BluetoothHandshakePage extends StatefulWidget {
  const BluetoothHandshakePage({super.key, this.session});

  /// Defaults to [VehicleSession.instance]; injectable for tests.
  final VehicleSession? session;

  @override
  State<BluetoothHandshakePage> createState() => _BluetoothHandshakePageState();
}

enum _HandshakeStatus { idle, connecting, success, failed }

class _BluetoothHandshakePageState extends State<BluetoothHandshakePage> {
  late final VehicleSession _session =
      widget.session ?? VehicleSession.instance;

  _HandshakeStatus _status = _HandshakeStatus.idle;

  /// Steps completed in the current attempt (drives the indicator rows).
  final Set<VehicleConnectStep> _completed = {};

  /// Number of fault codes found by the scan, once complete.
  int? _faultCount;

  @override
  void initState() {
    super.initState();
    _startHandshake();
  }

  /// Full handshake flow per SKILL.md §6.
  Future<void> _startHandshake() async {
    setState(() {
      _status = _HandshakeStatus.connecting;
      _completed.clear();
      _faultCount = null;
    });

    try {
      final result = await _session.connect(
        onStep: (step) {
          if (mounted) setState(() => _completed.add(step));
        },
      );
      if (!mounted) return;

      final report = result.report;
      if (report != null) {
        setState(() {
          _status = _HandshakeStatus.success;
          _faultCount = report.allDtcs.length;
        });
      } else {
        _onFailure(result.failureMessage ?? 'Could not connect to adapter');
      }
    } catch (e) {
      reportInBackground(ErrorLogService.log, 'BluetoothHandshake', e);
      if (!mounted) return;
      _onFailure('Unexpected error: $e');
    }
  }

  /// SKILL.md §6 — Display Alert Dialog but DO NOT navigate away.
  void _onFailure(String message) {
    if (!mounted) return;
    setState(() => _status = _HandshakeStatus.failed);

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('Connection Failed'),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              _startHandshake(); // Retry
            },
            child: const Text('Retry Connection'),
          ),
        ],
      ),
    );
  }

  String _labelFor(VehicleConnectStep step) {
    final simulator = _session.isSimulator;
    return switch (step) {
      VehicleConnectStep.prerequisites =>
        simulator ? 'Simulator endpoint configured' : 'Bluetooth permissions',
      VehicleConnectStep.linkOpened =>
        simulator ? 'Simulator connected' : 'Device discovered',
      VehicleConnectStep.adapterReady => 'Connection established',
      VehicleConnectStep.scanComplete => switch (_faultCount) {
        null => 'Vehicle scan',
        1 => 'Vehicle scan · 1 fault code',
        final count => 'Vehicle scan · $count fault codes',
      },
    };
  }

  @override
  Widget build(BuildContext context) {
    final isConnecting = _status == _HandshakeStatus.connecting;
    final isSuccess = _status == _HandshakeStatus.success;
    final simulator = _session.isSimulator;

    return Scaffold(
      backgroundColor: MekoColors.background,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Column(
            children: [
              const Spacer(flex: 2),

              // --- Link Icon ---
              Icon(
                simulator ? Icons.developer_board : Icons.bluetooth,
                size: 120,
                color: MekoColors.primary.withValues(
                  alpha: isConnecting ? 0.6 : 1.0,
                ),
              ),

              const SizedBox(height: 32),

              // --- Title ---
              Text(
                simulator
                    ? 'Connecting to ELM327 simulator'
                    : 'Connecting to Vgate pro',
                style: MekoTextStyles.headlineMedium.copyWith(
                  color: MekoColors.textPrimary,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(
                'Establishing a secure datalink with vehicle ECU',
                style: MekoTextStyles.bodyMedium.copyWith(
                  color: MekoColors.textSecondary,
                ),
                textAlign: TextAlign.center,
              ),
              if (simulator) ...[
                const SizedBox(height: 12),
                _SimulatorBadge(endpoint: _session.linkDescription),
              ],

              const SizedBox(height: 32),

              // --- Status Indicators ---
              for (final (index, step)
                  in VehicleConnectStep.values.indexed) ...[
                if (index > 0) const SizedBox(height: 8),
                _StatusRow(
                  label: _labelFor(step),
                  isComplete: _completed.contains(step),
                  isActive:
                      isConnecting &&
                      !_completed.contains(step) &&
                      VehicleConnectStep.values
                          .take(index)
                          .every(_completed.contains),
                ),
              ],

              const Spacer(flex: 3),

              // --- Continue / Loading ---
              if (isConnecting)
                const Padding(
                  padding: EdgeInsets.only(bottom: 32),
                  child: CircularProgressIndicator(color: MekoColors.primary),
                )
              else
                Padding(
                  padding: const EdgeInsets.only(bottom: 32),
                  child: MekoButton(
                    label: 'Continue',
                    onPressed: isSuccess
                        ? () => Navigator.of(
                            context,
                          ).pushNamed('/successCalibrationComplete')
                        : null,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Marks the screen as running against the development simulator.
class _SimulatorBadge extends StatelessWidget {
  const _SimulatorBadge({required this.endpoint});

  final String? endpoint;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: MekoColors.severityMedium.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        endpoint == null
            ? 'Dev mode · OBD_TRANSPORT=tcp'
            : 'Dev mode · $endpoint',
        style: MekoTextStyles.bodySmall.copyWith(
          color: MekoColors.textPrimary,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// A single status indicator row (checkmark or arrow with label).
class _StatusRow extends StatelessWidget {
  const _StatusRow({
    required this.label,
    required this.isComplete,
    required this.isActive,
  });

  final String label;
  final bool isComplete;
  final bool isActive;

  @override
  Widget build(BuildContext context) {
    final IconData icon;
    final Color iconColor;

    if (isComplete) {
      icon = Icons.check_circle;
      iconColor = MekoColors.primary;
    } else if (isActive) {
      icon = Icons.arrow_forward;
      iconColor = MekoColors.textSecondary;
    } else {
      icon = Icons.radio_button_unchecked;
      iconColor = MekoColors.textHint;
    }

    return Row(
      children: [
        Icon(icon, size: 22, color: iconColor),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            label,
            style: MekoTextStyles.bodyMedium.copyWith(
              color: isComplete
                  ? MekoColors.textPrimary
                  : MekoColors.textSecondary,
            ),
          ),
        ),
      ],
    );
  }
}
