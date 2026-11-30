import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart' show BluetoothDevice;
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
import 'fault_code_reporter.dart';
import 'notification_service.dart';
import 'obd_service.dart';
import 'vehicle_registry.dart';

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
///
/// ## Live data stream
/// After a successful scan the session keeps the link busy: every
/// [liveInterval] it reads RPM and coolant temperature into
/// [liveTelemetry], and every [dtcRescanInterval] it re-reads stored and
/// pending codes. Newly detected codes are sent to the Make.com diagnostic
/// scenario through [FaultCodeReporter]. Everything shares the ObdService
/// command queue, so polling never interleaves with other commands. The
/// stream stops when the link drops, on [disconnect] and on [clear].
///
/// Identical errors are logged to `error_logs` at most once a minute, so a
/// failing poll (e.g. `NO DATA` with the engine off) can't flood the table.
class VehicleSession extends ChangeNotifier {
  VehicleSession({
    ObdLinkMode? mode,
    ObdTransport Function()? simulatorTransportFactory,
    ObdTimeouts timeouts = const ObdTimeouts(),
    ErrorReporter? errorReporter,
    FaultCodeReporter? faultReporter,
    Future<List<DtcNotification>> Function(
      String vehicleId,
      List<String> codes,
    )?
    analysisLoader,
    Future<String?> Function(String? vin)? vehicleResolver,
    this.liveInterval = const Duration(seconds: 1),
    this.dtcRescanInterval = const Duration(seconds: 60),
    this.reconnectDelays = const [
      Duration(seconds: 3),
      Duration(seconds: 10),
      Duration(seconds: 30),
      Duration(seconds: 60),
    ],
    this.maxReconnectAttempts = 8,
  }) : mode = mode ?? ObdLinkMode.fromEnvironment(),
       _simulatorTransportFactory = simulatorTransportFactory,
       _timeouts = timeouts,
       _reporter = _throttled(errorReporter ?? ErrorLogService.log),
       _faultReporter =
           faultReporter ?? FaultCodeReporter(errorReporter: errorReporter),
       _analysisLoader =
           analysisLoader ?? NotificationService.openNotifications,
       _vehicleResolver =
           vehicleResolver ?? ((vin) => VehicleRegistry.resolve(vin: vin));

  /// App-wide session used by the onboarding and diagnostic screens.
  static final VehicleSession instance = VehicleSession();

  final ObdLinkMode mode;
  final ObdTransport Function()? _simulatorTransportFactory;
  final ObdTimeouts _timeouts;
  final ErrorReporter _reporter;
  final FaultCodeReporter _faultReporter;

  /// Loads the AI analysis (`notification` rows) for a vehicle's codes.
  final Future<List<DtcNotification>> Function(
    String vehicleId,
    List<String> codes,
  )
  _analysisLoader;

  /// Finds or registers the connected car's vehicle record from its VIN.
  final Future<String?> Function(String? vin) _vehicleResolver;

  /// VIN read from the connected car (`null` if it doesn't report one).
  String? _vin;

  /// Vehicle record the fault codes are reported against.
  String? _vehicleId;

  /// Why some codes have no AI analysis, for the fault screens.
  String? _analysisNotice;

  bool _analysisInFlight = false;

  /// Latest AI analysis per fault code (from the Make.com scenario).
  final Map<String, DtcNotification> _analysis = {};

  /// Codes sent to Make.com whose analysis hasn't come back yet.
  final Set<String> _analysing = {};

  /// How often live readings are taken; `null` disables the stream.
  final Duration? liveInterval;

  /// How often stored/pending codes are re-read while streaming.
  final Duration dtcRescanInterval;

  /// Waits between automatic reconnect attempts after the link drops; the
  /// last one repeats.
  final List<Duration> reconnectDelays;

  /// Automatic attempts before giving up ([connectionLost]) until the app is
  /// resumed or [reconnect] is called.
  final int maxReconnectAttempts;

  /// Set after a successful connect; cleared by [disconnect] / [clear].
  bool _autoReconnect = false;
  bool _reconnecting = false;
  bool _connectionLost = false;
  int _reconnectAttempt = 0;
  Timer? _reconnectTimer;
  StreamSubscription<ObdConnectionState>? _linkSubscription;

  /// The Vgate last connected to, for reconnecting without a scan (Android
  /// pauses unfiltered Bluetooth scans while the screen is off).
  BluetoothDevice? _lastBleDevice;

  ObdService? _service;
  ObdDiagnosticReport? _report;
  DateTime? _reportedAt;
  Future<VehicleConnectResult>? _inFlight;

  final ValueNotifier<LiveTelemetry?> _live = ValueNotifier(null);
  Timer? _liveTimer;
  bool _polling = false;
  DateTime? _lastDtcScanAt;

  /// Latest live readings; `null` before the first scan or after [clear].
  ValueListenable<LiveTelemetry?> get liveTelemetry => _live;

  /// `true` while live readings are being taken.
  bool get isStreaming => _liveTimer?.isActive ?? false;

  /// The link dropped and Meko is reconnecting by itself.
  bool get isReconnecting => _reconnecting;

  /// Automatic reconnecting gave up; [reconnect] (or returning to the app)
  /// tries again.
  bool get connectionLost => _connectionLost;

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
  /// Codes the AI has analysed carry its [DtcNotification.description] and
  /// severity. Until then the severity is provisional: stored (confirmed)
  /// codes show as high, pending codes as medium.
  List<DtcNotification>? get faultNotifications {
    final report = _report;
    if (report == null) return null;
    return [
      for (final dtc in report.allDtcs)
        if (_analysis[dtc.code] case final ai?)
          DtcNotification(
            id: ai.id,
            vehicleId: ai.vehicleId,
            code: dtc.code,
            description: ai.description,
            severity: ai.severity,
            status: ai.status ?? NotificationStatus.pending,
            rawCode: dtc.rawHex,
            createdAt: ai.createdAt ?? _reportedAt,
          )
        else
          DtcNotification(
            id: 'obd-${dtc.status.name}-${dtc.code}',
            vehicleId: '',
            code: dtc.code,
            severity: dtc.status == DtcStatus.stored
                ? NotificationSeverity.high
                : NotificationSeverity.medium,
            status: NotificationStatus.pending,
            rawCode: dtc.rawHex,
            createdAt: _reportedAt,
          ),
    ];
  }

  /// Whether [code] has been sent to Make.com and is awaiting its AI
  /// analysis.
  bool isAnalysing(String code) => _analysing.contains(code);

  /// VIN reported by the connected car, if any.
  String? get vin => _vin;

  /// Vehicle record the current fault codes are reported against.
  String? get vehicleId => _vehicleId;

  /// User-facing reason why some fault codes have no AI analysis yet, or
  /// `null` when everything is analysed (or nothing needs analysing).
  String? get analysisNotice => _analysisNotice;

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

  /// Closes the link on purpose (no automatic reconnect). The last [report]
  /// is kept.
  Future<void> disconnect() async {
    _stopAutoReconnect();
    await _closeLink();
    notifyListeners();
  }

  /// Reconnects now: after [connectionLost], or to retry by hand.
  Future<VehicleConnectResult> reconnect() {
    _reconnectAttempt = 0;
    _connectionLost = false;
    _autoReconnect = true;
    return _reconnectNow();
  }

  /// Call when the app returns to the foreground: reconnects straight away
  /// if the link was lost while the app was in the background.
  void onAppResumed() {
    if (!_autoReconnect || isConnected || _inFlight != null) return;
    unawaited(reconnect());
  }

  /// Closes the link and forgets the last scan (e.g. on sign-out, so the
  /// next customer on this device never sees it).
  Future<void> clear() async {
    _stopAutoReconnect();
    _lastBleDevice = null;
    await _closeLink();
    _report = null;
    _reportedAt = null;
    _live.value = null;
    _faultReporter.reset();
    _analysis.clear();
    _analysing.clear();
    _vin = null;
    _vehicleId = null;
    _analysisNotice = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _stopAutoReconnect();
    _stopLiveStream();
    _live.dispose();
    super.dispose();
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

      // Identify the car so its fault codes land on the right vehicle record.
      _vin = (await service.readVin()).valueOrNull;
      _vehicleId = null;

      final now = DateTime.now();
      _report = report;
      _reportedAt = now;
      _lastDtcScanAt = now;
      _live.value = LiveTelemetry(
        engineRpm: report.engineRpm?.valueOrNull,
        coolantTemperatureCelsius:
            report.coolantTemperatureCelsius?.valueOrNull,
        updatedAt: now,
      );

      // Connected: from now on a dropped link reconnects by itself.
      _autoReconnect = true;
      _reconnecting = false;
      _connectionLost = false;
      _reconnectAttempt = 0;
      _watchLink(service);

      notifyListeners();
      onStep(VehicleConnectStep.scanComplete);

      // Fire-and-forget: the Make.com scenario can take a while per code.
      unawaited(_analyseFaults(report.allDtcs));
      _startLiveStream();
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
    // Reconnect straight to the Vgate we know, without scanning.
    final known = _lastBleDevice;
    if (known != null) {
      onStep(VehicleConnectStep.prerequisites);
      final transport = BleObdTransport(known, errorReporter: _reporter);
      try {
        await transport.connect();
        onStep(VehicleConnectStep.linkOpened);
        return (transport, null);
      } catch (e) {
        reportInBackground(
          _reporter,
          'VehicleSession.reconnect',
          'Direct reconnect to the known Vgate failed; scanning instead: $e',
        );
        await transport.dispose();
      }
    }

    if (!await BluetoothService.requestPermissions()) {
      return (null, 'Bluetooth permissions denied');
    }
    onStep(VehicleConnectStep.prerequisites);

    if (!await BluetoothService.connectToVgateAdapter()) {
      return (null, 'Could not connect to Vgate adapter');
    }
    final device = BluetoothService.connectedDevice;
    if (device == null) return (null, 'Could not connect to Vgate adapter');
    _lastBleDevice = device;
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

  // ---------------------------------------------------------------------------
  // AI fault analysis (Make.com → notification rows)
  // ---------------------------------------------------------------------------

  /// Links the car to a vehicle record, shows any existing AI analysis for
  /// [dtcs], sends codes without one to Make.com, then loads the new analysis
  /// once the scenario has replied. Anything left unanalysed is retried on
  /// the next rescan while connected.
  Future<void> _analyseFaults(List<DiagnosticTroubleCode> dtcs) async {
    if (_analysisInFlight) return;
    if (dtcs.isEmpty) {
      _setNotice(null);
      return;
    }
    _analysisInFlight = true;
    final codes = [
      ...{for (final dtc in dtcs) dtc.code},
    ];
    try {
      final vehicleId = await _ensureVehicle();
      if (vehicleId == null) {
        _setNotice(
          "This car isn't linked to your account yet, so its fault codes "
          "haven't been analysed. Meko will keep trying while connected.",
        );
        return;
      }

      await _loadAnalysis(vehicleId, codes);

      final missing = codes.where((c) => !_analysis.containsKey(c)).toSet();
      if (missing.isNotEmpty) {
        _analysing.addAll(missing);
        notifyListeners();
      }
      final sent = await _faultReporter.reportNew(dtcs, vehicleId: vehicleId);
      _analysing.removeAll(missing);
      if (sent.isNotEmpty) await _loadAnalysis(vehicleId, codes);

      final unanalysed = codes.where((c) => !_analysis.containsKey(c)).length;
      _setNotice(
        unanalysed == 0
            ? null
            : 'Analysis is not available yet for $unanalysed fault '
                  'code${unanalysed == 1 ? '' : 's'}. Meko will keep trying '
                  'while connected.',
      );
    } catch (e) {
      _analysing.removeAll(codes);
      reportInBackground(_reporter, 'VehicleSession.analyseFaults', e);
    } finally {
      _analysisInFlight = false;
      notifyListeners();
    }
  }

  /// The vehicle record for the connected car, registering it if needed.
  Future<String?> _ensureVehicle() async {
    final known = _vehicleId;
    if (known != null) return known;
    final vinNote = _vin == null ? 'no VIN reported' : 'VIN reported';
    try {
      _vehicleId = await _vehicleResolver(_vin);
    } catch (e) {
      reportInBackground(
        _reporter,
        'VehicleSession.resolveVehicle',
        'Could not register the connected car ($vinNote): $e',
      );
      return null;
    }
    if (_vehicleId == null) {
      reportInBackground(
        _reporter,
        'VehicleSession.resolveVehicle',
        'No vehicle record could be linked to the signed-in customer '
            '($vinNote)',
      );
    }
    return _vehicleId;
  }

  Future<void> _loadAnalysis(String vehicleId, List<String> codes) async {
    try {
      final rows = await _analysisLoader(vehicleId, codes);
      final latest = <String, DtcNotification>{};
      for (final row in rows) {
        latest.putIfAbsent(row.code, () => row); // rows are newest first
      }
      if (latest.isEmpty) return;
      _analysis.addAll(latest);
      notifyListeners();
    } catch (e) {
      reportInBackground(_reporter, 'VehicleSession.loadAnalysis', e);
    }
  }

  void _setNotice(String? notice) {
    if (_analysisNotice == notice) return;
    _analysisNotice = notice;
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Live data stream
  // ---------------------------------------------------------------------------

  void _startLiveStream() {
    final interval = liveInterval;
    if (interval == null) return;
    _stopLiveStream();
    _liveTimer = Timer.periodic(interval, (_) => _poll());
  }

  void _stopLiveStream() {
    _liveTimer?.cancel();
    _liveTimer = null;
  }

  Future<void> _poll() async {
    if (_polling) return; // previous poll still in flight (slow link)
    final service = _service;
    if (service == null || !service.isReady) {
      // Link dropped: stop streaming and reconnect.
      _onLinkLost();
      return;
    }

    _polling = true;
    try {
      final rpm = await service.readEngineRpm();
      final coolant = await service.readCoolantTemperature();
      if (!identical(service, _service)) return; // reconnected meanwhile

      _live.value = LiveTelemetry(
        engineRpm: rpm.valueOrNull,
        coolantTemperatureCelsius: coolant.valueOrNull,
        updatedAt: DateTime.now(),
      );

      final lastScan = _lastDtcScanAt;
      if (lastScan == null ||
          DateTime.now().difference(lastScan) >= dtcRescanInterval) {
        await _rescanFaultCodes(service, rpm, coolant);
      }
    } catch (e) {
      reportInBackground(_reporter, 'VehicleSession.poll', e);
    } finally {
      _polling = false;
    }
  }

  /// Re-reads stored/pending codes, updates [report] when they changed and
  /// reports new ones to Make.com. A failed read keeps the previous result.
  Future<void> _rescanFaultCodes(
    ObdService service,
    ObdResult<double> rpm,
    ObdResult<int> coolant,
  ) async {
    _lastDtcScanAt = DateTime.now();
    final stored = await service.readStoredDtcs();
    final pending = await service.readPendingDtcs();
    if (!identical(service, _service)) return;

    final previous = _report;
    final info = service.adapterInfo;
    if (previous == null && info == null) return;

    final updated = ObdDiagnosticReport(
      handshake: previous?.handshake ?? ObdSuccess(info!),
      storedDtcs: stored.isSuccess ? stored : previous?.storedDtcs,
      pendingDtcs: pending.isSuccess ? pending : previous?.pendingDtcs,
      engineRpm: rpm,
      coolantTemperatureCelsius: coolant,
    );

    Set<DiagnosticTroubleCode> codes(ObdDiagnosticReport? r) => {
      ...?r?.allDtcs,
    };
    if (!setEquals(codes(updated), codes(previous))) {
      _report = updated;
      _reportedAt = DateTime.now();
      notifyListeners();
      unawaited(_analyseFaults(updated.allDtcs));
    } else if (updated.allDtcs.any((d) => !_analysis.containsKey(d.code))) {
      // Retry: vehicle link, Make.com call or its results failed earlier.
      unawaited(_analyseFaults(updated.allDtcs));
    }
  }

  /// Drops an error identical to one logged in the last minute.
  static ErrorReporter _throttled(
    ErrorReporter inner, {
    Duration window = const Duration(minutes: 1),
  }) {
    final lastLogged = <String, DateTime>{};
    return (context, error) async {
      final key = error is ObdError
          ? '$context|${error.type.name}|${error.command}'
          : '$context|$error';
      final now = DateTime.now();
      final last = lastLogged[key];
      if (last != null && now.difference(last) < window) return;
      lastLogged[key] = now;
      await inner(context, error);
    };
  }

  // ---------------------------------------------------------------------------
  // Automatic reconnect
  // ---------------------------------------------------------------------------

  void _watchLink(ObdService service) {
    unawaited(_linkSubscription?.cancel());
    _linkSubscription = service.connectionState.listen((state) {
      if (state == ObdConnectionState.disconnected &&
          identical(service, _service)) {
        _onLinkLost();
      }
    });
  }

  /// The link dropped unexpectedly (app backgrounded, Vgate asleep, out of
  /// range…): stop streaming and start reconnecting.
  void _onLinkLost() {
    _stopLiveStream();
    if (!_autoReconnect || _reconnecting || _inFlight != null) {
      notifyListeners();
      return;
    }
    _reconnecting = true;
    _connectionLost = false;
    _reconnectAttempt = 0;
    notifyListeners();
    _scheduleReconnect();
  }

  void _scheduleReconnect() {
    _reconnectTimer?.cancel();
    final delay =
        reconnectDelays[math.min(
          _reconnectAttempt,
          reconnectDelays.length - 1,
        )];
    _reconnectTimer = Timer(delay, () => unawaited(_reconnectNow()));
  }

  Future<VehicleConnectResult> _reconnectNow() async {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _reconnecting = true;
    notifyListeners();
    _reconnectAttempt++;

    final result = await connect(); // resets the flags on success
    if (result.isSuccess || !_autoReconnect) return result;

    if (_reconnectAttempt >= maxReconnectAttempts) {
      _reconnecting = false;
      _connectionLost = true;
      notifyListeners();
    } else {
      _scheduleReconnect();
    }
    return result;
  }

  void _stopAutoReconnect() {
    _autoReconnect = false;
    _reconnecting = false;
    _connectionLost = false;
    _reconnectAttempt = 0;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
  }

  Future<void> _closeLink() async {
    _stopLiveStream();
    await _linkSubscription?.cancel();
    _linkSubscription = null;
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
