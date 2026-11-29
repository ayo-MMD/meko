import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';

import '../core/env_config.dart';
import '../core/error_reporter.dart';
import '../models/diagnostic_trouble_code.dart';
import '../models/enums.dart';
import '../models/notification.dart';
import '../models/obd_result.dart';
import '../models/obd_session.dart';
import '../transports/ble_obd_transport.dart';
import '../transports/obd_transport.dart';
import '../transports/tcp_obd_transport.dart';
import 'bluetooth_service.dart';
import 'error_log_service.dart';
import 'obd_service.dart';

/// Which link carries ELM327 traffic, selected by `OBD_TRANSPORT` in `.env`.
enum ObdLinkMode {
  /// Vgate iCar Pro over BLE. The default, and the only mode in release
  /// builds.
  ble,

  /// `ELM327-emulator` over TCP, so the app can run on the iOS Simulator or
  /// Android emulator (neither has usable Bluetooth). Debug/profile only.
  tcp;

  /// Parses an `OBD_TRANSPORT` value. Anything other than `tcp` means [ble];
  /// `tcp` is ignored when [allowSimulator] is false (release builds), so a
  /// stray `.env` setting can never ship a simulator-only build.
  static ObdLinkMode parse(
    String? value, {
    bool allowSimulator = !kReleaseMode,
  }) {
    final wantsSimulator = value?.trim().toLowerCase() == 'tcp';
    if (wantsSimulator && !allowSimulator) {
      debugPrint('OBD_TRANSPORT=tcp is ignored in release builds; using BLE.');
      return ble;
    }
    return wantsSimulator ? tcp : ble;
  }

  static ObdLinkMode fromEnvironment() => parse(
    dotenv.isInitialized ? dotenv.maybeGet(EnvConfig.obdTransport) : null,
  );
}

/// Milestones of [VehicleSession.connect], always reported in this order.
enum VehicleConnectStep {
  /// BLE permissions granted, or the simulator endpoint resolved.
  prerequisites,

  /// Vgate connected over BLE, or the simulator socket opened.
  linkOpened,

  /// ELM327 handshake (`ATZ … 0100`) succeeded.
  adapterReady,

  /// `03 → 07 → 010C → 0105` scan finished.
  scanComplete,
}

/// Outcome of [VehicleSession.connect].
class VehicleConnectResult {
  const VehicleConnectResult.success(ObdDiagnosticReport this.report)
    : failureMessage = null;

  const VehicleConnectResult.failure(String this.failureMessage)
    : report = null;

  final ObdDiagnosticReport? report;

  /// User-facing reason, shown in the "Connection Failed" dialog.
  final String? failureMessage;

  bool get isSuccess => report != null;
}

/// The app's single vehicle connection and its latest diagnostic scan.
///
/// The link is chosen by [mode]; everything after it (ELM327 handshake, DTC
/// scan, the screens that show the results) is identical for the simulator
/// and the real Vgate adapter.
///
/// Screens listen to this [ChangeNotifier] to refresh when a scan completes.
class VehicleSession extends ChangeNotifier {
  VehicleSession({
    ObdLinkMode? mode,
    ObdTransport Function()? simulatorTransportFactory,
    ObdTimeouts timeouts = const ObdTimeouts(),
    ErrorReporter? errorReporter,
  }) : mode = mode ?? ObdLinkMode.fromEnvironment(),
       _simulatorTransportFactory = simulatorTransportFactory,
       _timeouts = timeouts,
       _reporter = errorReporter ?? ErrorLogService.log;

  /// App-wide session used by the onboarding and diagnostic screens.
  static final VehicleSession instance = VehicleSession();

  final ObdLinkMode mode;
  final ObdTransport Function()? _simulatorTransportFactory;
  final ObdTimeouts _timeouts;
  final ErrorReporter _reporter;

  ObdService? _service;
  ObdDiagnosticReport? _report;
  DateTime? _reportedAt;
  Future<VehicleConnectResult>? _inFlight;

  bool get isSimulator => mode == ObdLinkMode.tcp;

  /// `true` while the ELM327 link is up and its handshake succeeded.
  bool get isConnected => _service?.isReady ?? false;

  /// The active engine, for live telemetry polling.
  ObdService? get obdService => _service;

  ObdAdapterInfo? get adapterInfo => _service?.adapterInfo;

  /// Latest completed scan. Kept until a newer scan replaces it.
  ObdDiagnosticReport? get report => _report;

  /// When [report] was taken.
  DateTime? get reportedAt => _reportedAt;

  /// Endpoint of the active link, e.g. `TCP 127.0.0.1:35000`.
  String? get linkDescription => _service?.transport.description;

  /// The last scan's codes in the shape the fault screens use, or `null`
  /// when no scan has run yet.
  ///
  /// Severity is provisional until it comes from Supabase: stored
  /// (confirmed) codes show as high, pending codes as medium.
  List<DtcNotification>? get faultNotifications {
    final report = _report;
    if (report == null) return null;
    return [
      for (final dtc in report.allDtcs)
        DtcNotification(
          id: 'obd-${dtc.status.name}-${dtc.code}',
          vehicleId: '',
          code: dtc.code,
          severity: dtc.status == DtcStatus.stored
              ? NotificationSeverity.high
              : NotificationSeverity.medium,
          status: NotificationStatus.active,
          rawCode: dtc.rawHex,
          createdAt: _reportedAt,
        ),
    ];
  }

  /// Opens the link, runs the ELM327 handshake and a full diagnostic scan.
  ///
  /// Never throws. Calls made while a connect is in progress share its
  /// result. A previous connection is closed first, so this doubles as
  /// "retry".
  Future<VehicleConnectResult> connect({
    ValueChanged<VehicleConnectStep>? onStep,
  }) {
    return _inFlight ??= _connect(
      onStep ?? (_) {},
    ).whenComplete(() => _inFlight = null);
  }

  /// Closes the link. The last [report] is kept.
  Future<void> disconnect() async {
    await _closeLink();
    notifyListeners();
  }

  /// User-facing explanation of a handshake failure.
  static String describeError(ObdError error) => switch (error.type) {
    ObdErrorType.unableToConnect || ObdErrorType.noData =>
      'The adapter is connected but the vehicle did not respond '
          '(${error.type.description}). Check that the ignition is on.',
    ObdErrorType.busInitError ||
    ObdErrorType.canError ||
    ObdErrorType.busError ||
    ObdErrorType.dataError =>
      'The adapter could not communicate on the vehicle bus '
          '(${error.type.description}). Re-seat the adapter and retry.',
    ObdErrorType.timeout =>
      'The adapter stopped responding (no reply to ${error.command}).',
    ObdErrorType.connectionFailed => switch (error.cause) {
      // e.g. "No ELM327 UART characteristics found. Discovered services: …"
      final ObdTransportException cause =>
        'Could not open a data channel to the adapter: ${cause.message}',
      _ => 'Could not open a data channel to the adapter.',
    },
    ObdErrorType.disconnected ||
    ObdErrorType.transportFailure => 'The connection to the adapter was lost.',
    _ => 'Adapter handshake failed: ${error.type.description}.',
  };

  // ---------------------------------------------------------------------------
  // Internals
  // ---------------------------------------------------------------------------

  Future<VehicleConnectResult> _connect(
    ValueChanged<VehicleConnectStep> onStep,
  ) async {
    try {
      await _closeLink();

      final (transport, failure) = isSimulator
          ? await _openSimulatorLink(onStep)
          : await _openBleLink(onStep);
      if (transport == null) {
        return VehicleConnectResult.failure(failure ?? 'Connection failed');
      }

      final service = ObdService(
        transport,
        errorReporter: _reporter,
        timeouts: _timeouts,
      );
      _service = service;

      final handshake = await service.initialize();
      if (handshake.errorOrNull case final error?) {
        await _closeLink(); // already logged by ObdService
        return VehicleConnectResult.failure(describeError(error));
      }
      onStep(VehicleConnectStep.adapterReady);

      final report = await service.runFullDiagnostic();
      _report = report;
      _reportedAt = DateTime.now();
      notifyListeners();
      onStep(VehicleConnectStep.scanComplete);
      return VehicleConnectResult.success(report);
    } catch (e) {
      reportInBackground(_reporter, 'VehicleSession.connect', e);
      await _closeLink();
      return VehicleConnectResult.failure('Unexpected error: $e');
    }
  }

  Future<(ObdTransport?, String?)> _openBleLink(
    ValueChanged<VehicleConnectStep> onStep,
  ) async {
    if (!await BluetoothService.requestPermissions()) {
      return (null, 'Bluetooth permissions denied');
    }
    onStep(VehicleConnectStep.prerequisites);

    if (!await BluetoothService.connectToVgateAdapter()) {
      return (null, 'Could not connect to Vgate adapter');
    }
    final device = BluetoothService.connectedDevice;
    if (device == null) return (null, 'Could not connect to Vgate adapter');
    onStep(VehicleConnectStep.linkOpened);

    return (BleObdTransport(device, errorReporter: _reporter), null);
  }

  Future<(ObdTransport?, String?)> _openSimulatorLink(
    ValueChanged<VehicleConnectStep> onStep,
  ) async {
    final factory =
        _simulatorTransportFactory ??
        () => TcpObdTransport.fromEnvironment(errorReporter: _reporter);
    final transport = factory();
    onStep(VehicleConnectStep.prerequisites);

    try {
      await transport.connect();
    } catch (e) {
      reportInBackground(_reporter, 'VehicleSession.connect', e);
      await transport.dispose();
      return (
        null,
        'Could not reach the ELM327 simulator at ${transport.description}.\n\n'
            'Start it on your Mac with:\npython -m elm -n 35000 -s car',
      );
    }
    onStep(VehicleConnectStep.linkOpened);
    return (transport, null);
  }

  Future<void> _closeLink() async {
    final service = _service;
    _service = null;
    try {
      // Disposing the service disposes its transport (BLE: disconnects).
      await service?.dispose();
      if (!isSimulator) await BluetoothService.disconnect();
    } catch (e) {
      reportInBackground(_reporter, 'VehicleSession.disconnect', e);
    }
  }
}
