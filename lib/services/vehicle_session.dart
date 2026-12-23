import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart' show BluetoothDevice;
import 'package:flutter_dotenv/flutter_dotenv.dart';

import '../core/env_config.dart';
import '../core/error_reporter.dart';
import '../core/fuel_economy.dart';
import '../core/obd_pid_decoder.dart';
import '../models/booking.dart';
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
import 'fault_service.dart';
import 'fuel_log_service.dart';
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
/// ## Faults (cache first, AI only on a miss)
/// Scanned codes are saved with `record_fault_scan`: codes already in the
/// `dtc_catalog` become faults with their explanation straight away. Codes
/// the catalogue doesn't know yet are sent once to the `dtc-explain` Edge
/// Function (OpenAI), then saved. Saved faults are also loaded on launch
/// ([loadSavedData]), before any scan.
///
/// ## Live data stream
/// After a successful scan the session keeps the link busy: every
/// [liveInterval] it reads RPM and coolant temperature (plus speed and air
/// flow for trip fuel economy) into [liveTelemetry], and every
/// [dtcRescanInterval] it re-reads stored and pending codes. Everything
/// shares the ObdService command queue, so polling never interleaves with
/// other commands. The stream stops when the link drops, on [disconnect]
/// and on [clear]; the trip's MPG is then saved to `fuel_logs`.
///
/// Identical errors are logged to `error_logs` at most once a minute, so a
/// failing poll (e.g. `NO DATA` with the engine off) can't flood the table.
class VehicleSession extends ChangeNotifier {
  VehicleSession({
    ObdLinkMode? mode,
    ObdTransport Function()? simulatorTransportFactory,
    ObdTimeouts timeouts = const ObdTimeouts(),
    ErrorReporter? errorReporter,
    FaultBackend? faultBackend,
    FuelLogBackend? fuelLogs,
    Future<String?> Function(String? vin)? vehicleResolver,
    Future<String?> Function()? savedVehicleLookup,
    bool Function(String? vehicleId)? isDieselVehicle,
    FuelEconomyTracker? tripTracker,
    this.liveInterval = const Duration(seconds: 1),
    this.dtcRescanInterval = const Duration(seconds: 60),
    this.reconnectDelays = const [
      Duration(seconds: 3),
      Duration(seconds: 10),
      Duration(seconds: 30),
      Duration(seconds: 60),
    ],
    this.maxReconnectAttempts = 8,
    this.explainRetryInterval = const Duration(minutes: 10),
    this.tripLogInterval = const Duration(minutes: 30),
  }) : mode = mode ?? ObdLinkMode.fromEnvironment(),
       _simulatorTransportFactory = simulatorTransportFactory,
       _timeouts = timeouts,
       _reporter = _throttled(errorReporter ?? ErrorLogService.log),
       _faults = faultBackend ?? const SupabaseFaultBackend(),
       _fuelLogs = fuelLogs ?? const SupabaseFuelLogBackend(),
       _vehicleResolver =
           vehicleResolver ?? ((vin) => VehicleRegistry.resolve(vin: vin)),
       _savedVehicleLookup =
           savedVehicleLookup ?? VehicleRegistry.currentVehicleId,
       _isDiesel =
           isDieselVehicle ??
           ((id) => VehicleRegistry.cachedVehicle(id)?.isDiesel ?? false),
       _trip = tripTracker ?? FuelEconomyTracker();

  /// App-wide session used by the onboarding and diagnostic screens.
  static final VehicleSession instance = VehicleSession();

  final ObdLinkMode mode;
  final ObdTransport Function()? _simulatorTransportFactory;
  final ObdTimeouts _timeouts;
  final ErrorReporter _reporter;
  final FaultBackend _faults;
  final FuelLogBackend _fuelLogs;

  /// Finds or registers the connected car's vehicle record from its VIN.
  final Future<String?> Function(String? vin) _vehicleResolver;

  /// The signed-in customer's vehicle before any car is connected.
  final Future<String?> Function() _savedVehicleLookup;

  /// Whether a vehicle runs on diesel (no air-flow fuel economy).
  final bool Function(String? vehicleId) _isDiesel;

  /// VIN read from the connected car (`null` if it doesn't report one).
  String? _vin;

  /// Vehicle record the connected car's fault codes are reported against.
  String? _vehicleId;

  /// Last vehicle whose faults were loaded (kept across reconnects).
  String? _knownVehicleId;

  /// Why some codes have no analysis, for the fault screens.
  String? _analysisNotice;

  bool _analysisInFlight = false;

  /// Open faults on record for [vehicleId], by code.
  final Map<String, DtcNotification> _savedFaults = {};
  bool _savedFaultsLoaded = false;

  /// Bumped by [clear]: replies to requests made before it are dropped, so
  /// a slow response can't refill the screens after sign-out.
  int _epoch = 0;

  /// Codes with the AI (dtc-explain) right now.
  final Set<String> _analysing = {};

  /// After a failed AI lookup, wait this long before asking again (codes
  /// are still saved on every rescan).
  final Duration explainRetryInterval;
  DateTime? _explainBlockedUntil;

  /// While driving, a trip's MPG is saved at least this often.
  final Duration tripLogInterval;
  final FuelEconomyTracker _trip;
  final ValueNotifier<FuelLog?> _latestFuelLog = ValueNotifier(null);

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

  /// The car's open faults: those on record (with their catalogue
  /// explanation) plus any just-scanned codes not saved yet. `null` until
  /// either a scan ran or the saved faults were loaded ([loadSavedData]).
  ///
  /// Sorted by severity, then code. Unsaved codes get a provisional
  /// severity: stored (confirmed) codes high, pending codes medium.
  List<DtcNotification>? get faultNotifications {
    final report = _report;
    if (report == null && !_savedFaultsLoaded) return null;

    final byCode = <String, DtcNotification>{..._savedFaults};
    for (final dtc in report?.allDtcs ?? const <DiagnosticTroubleCode>[]) {
      byCode.putIfAbsent(
        dtc.code,
        () => DtcNotification(
          id: 'obd-${dtc.status.name}-${dtc.code}',
          vehicleId: _vehicleId ?? '',
          code: dtc.code,
          severity: dtc.status == DtcStatus.stored
              ? NotificationSeverity.high
              : NotificationSeverity.medium,
          status: NotificationStatus.pending,
          rawCode: dtc.rawHex,
          createdAt: _reportedAt,
          isRecorded: false,
        ),
      );
    }
    return byCode.values.toList()..sort(_bySeverityThenCode);
  }

  static int _bySeverityThenCode(DtcNotification a, DtcNotification b) {
    final bySeverity = NotificationSeverity.values
        .indexOf(a.severity)
        .compareTo(NotificationSeverity.values.indexOf(b.severity));
    return bySeverity != 0 ? bySeverity : a.code.compareTo(b.code);
  }

  /// The fault for [code] as currently known (e.g. after it was booked).
  DtcNotification? faultFor(String code) {
    for (final fault in faultNotifications ?? const <DtcNotification>[]) {
      if (fault.code == code) return fault;
    }
    return null;
  }

  /// Saved faults the driver hasn't opened yet (Fault list badge).
  int get unreadFaultCount =>
      _savedFaults.values.where((f) => f.isActive && !f.isRead).length;

  /// Whether [code] is with the AI right now (first time Meko sees it).
  bool isAnalysing(String code) => _analysing.contains(code);

  /// VIN reported by the connected car, if any.
  String? get vin => _vin;

  /// Vehicle record the faults belong to: the connected car, or the
  /// customer's saved vehicle before any connection.
  String? get vehicleId => _vehicleId ?? _knownVehicleId;

  /// User-facing reason why some fault codes have no analysis yet, or
  /// `null` when everything is analysed (or nothing needs analysing).
  String? get analysisNotice => _analysisNotice;

  /// Latest trip fuel economy on record for [vehicleId].
  ValueListenable<FuelLog?> get latestFuelLog => _latestFuelLog;

  /// Loads the customer's saved faults and latest fuel economy, so the
  /// screens are filled in before any car is connected. Safe to call again
  /// (pull to refresh, after booking).
  Future<void> loadSavedData() async {
    final epoch = _epoch;
    try {
      final id = vehicleId ?? await _savedVehicleLookup();
      if (epoch != _epoch) return;
      if (id == null) {
        _savedFaultsLoaded = true;
        notifyListeners();
        return;
      }
      _knownVehicleId = id;
      await Future.wait([
        _refreshSavedFaults(id, epoch),
        _refreshFuelLog(id, epoch),
      ]);
    } catch (e) {
      reportInBackground(_reporter, 'VehicleSession.loadSavedData', e);
    }
  }

  /// Re-reads the open faults on record (e.g. after booking or cancelling).
  Future<void> refreshFaults() async {
    final id = vehicleId;
    if (id == null) return loadSavedData();
    try {
      await _refreshSavedFaults(id, _epoch);
    } catch (e) {
      reportInBackground(_reporter, 'VehicleSession.refreshFaults', e);
    }
  }

  /// Marks faults as opened by the driver.
  Future<void> markFaultsRead(Iterable<DtcNotification> faults) async {
    final ids = <String>[];
    for (final fault in faults) {
      final saved = _savedFaults[fault.code];
      if (saved == null || saved.isRead) continue;
      _savedFaults[fault.code] = saved.copyWith(isRead: true);
      ids.add(saved.id);
    }
    if (ids.isEmpty) return;
    notifyListeners();
    try {
      await _faults.markRead(ids);
    } catch (e) {
      reportInBackground(_reporter, 'VehicleSession.markFaultsRead', e);
    }
  }

  /// Trip fuel economy history of [vehicleId], newest first.
  Future<List<FuelLog>> fuelHistory() async {
    final id = vehicleId;
    if (id == null) return const [];
    return _fuelLogs.list(id);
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

  /// Closes the link on purpose (no automatic reconnect). The last [report]
  /// is kept.
  Future<void> disconnect() async {
    _stopAutoReconnect();
    await _closeLink();
    unawaited(_endTrip());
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
    _epoch++;
    _analysisInFlight = false;
    _savedFaults.clear();
    _savedFaultsLoaded = false;
    _analysing.clear();
    _explainBlockedUntil = null;
    _trip.reset();
    _latestFuelLog.value = null;
    _vin = null;
    _vehicleId = null;
    _knownVehicleId = null;
    _analysisNotice = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _stopAutoReconnect();
    _stopLiveStream();
    _live.dispose();
    _latestFuelLog.dispose();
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
      // A reconnect to the same car keeps its vehicle record.
      final vin = (await service.readVin()).valueOrNull;
      if (vin == null || vin != _vin) _vehicleId = null;
      _vin = vin;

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

      // Fire-and-forget: a first-time code can take a while to explain.
      unawaited(_syncFaults(report.allDtcs));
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
  // Faults: catalogue first, AI (dtc-explain) only for unknown codes
  // ---------------------------------------------------------------------------

  /// Links the car to a vehicle record and saves [dtcs]. Codes already in
  /// the catalogue are saved with their explanation straight away; unknown
  /// codes are explained by the AI once, then saved. Anything left over is
  /// retried on the next rescan while connected.
  Future<void> _syncFaults(List<DiagnosticTroubleCode> dtcs) async {
    if (_analysisInFlight) return;
    _analysisInFlight = true;
    final epoch = _epoch;
    final codes = [
      ...{for (final dtc in dtcs) dtc.code},
    ];
    try {
      final vehicleId = await _ensureVehicle();
      if (epoch != _epoch) return;
      if (vehicleId == null) {
        _setNotice(
          codes.isEmpty
              ? null
              : "This car isn't linked to your account yet, so its fault "
                    "codes haven't been saved. Meko will keep trying while "
                    'connected.',
        );
        return;
      }

      final scan = await _faults.recordScan(vehicleId, codes);
      if (!_applySavedFaults(vehicleId, scan.faults, epoch)) return;

      final blockedUntil = _explainBlockedUntil;
      final mayExplain =
          blockedUntil == null || DateTime.now().isAfter(blockedUntil);
      if (scan.missing.isNotEmpty && mayExplain) {
        _analysing.addAll(scan.missing);
        notifyListeners();
        try {
          final explained = await _faults.explainCodes(scan.missing);
          if (explained.length < scan.missing.length) {
            _explainBlockedUntil = DateTime.now().add(explainRetryInterval);
          }
          if (explained.isNotEmpty && epoch == _epoch) {
            final rescan = await _faults.recordScan(vehicleId, codes);
            _applySavedFaults(vehicleId, rescan.faults, epoch);
          }
        } catch (e) {
          _explainBlockedUntil = DateTime.now().add(explainRetryInterval);
          reportInBackground(_reporter, 'VehicleSession.explainCodes', e);
        } finally {
          _analysing.removeAll(scan.missing);
        }
        if (epoch != _epoch) return;
      }

      final unanalysed = codes
          .where((c) => !_savedFaults.containsKey(c))
          .length;
      _setNotice(
        unanalysed == 0
            ? null
            : 'Analysis is not available yet for $unanalysed fault '
                  'code${unanalysed == 1 ? '' : 's'}. Meko will try again '
                  'shortly.',
      );
    } catch (e) {
      if (epoch == _epoch) {
        reportInBackground(_reporter, 'VehicleSession.syncFaults', e);
      }
    } finally {
      if (epoch == _epoch) {
        _analysisInFlight = false;
        notifyListeners();
      }
    }
  }

  /// The vehicle record for the connected car, registering it if needed.
  Future<String?> _ensureVehicle() async {
    final known = _vehicleId;
    if (known != null) return known;
    final vinNote = _vin == null ? 'no VIN reported' : 'VIN reported';
    final epoch = _epoch;
    try {
      final id = await _vehicleResolver(_vin);
      if (epoch != _epoch) return null; // signed out meanwhile
      _vehicleId = id;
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

  Future<void> _refreshSavedFaults(String vehicleId, int epoch) async {
    final faults = await _faults.loadOpenFaults(vehicleId);
    _applySavedFaults(vehicleId, faults, epoch);
  }

  /// Replaces the faults on record; `false` (ignored) when the reply is
  /// from before [clear].
  bool _applySavedFaults(
    String vehicleId,
    List<DtcNotification> faults,
    int epoch,
  ) {
    if (epoch != _epoch) return false;
    if (_knownVehicleId != null &&
        _knownVehicleId != vehicleId &&
        _savedFaults.isNotEmpty) {
      _latestFuelLog.value = null; // a different car
    }
    _knownVehicleId = vehicleId;
    _savedFaults
      ..clear()
      ..addEntries([
        for (final fault in faults)
          if (fault.isActive && fault.code.isNotEmpty)
            MapEntry(fault.code, fault),
      ]);
    _savedFaultsLoaded = true;
    notifyListeners();
    return true;
  }

  void _setNotice(String? notice) {
    if (_analysisNotice == notice) return;
    _analysisNotice = notice;
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Trip fuel economy
  // ---------------------------------------------------------------------------

  Future<void> _refreshFuelLog(String vehicleId, int epoch) async {
    final logs = await _fuelLogs.list(vehicleId, limit: 1);
    if (epoch != _epoch) return;
    _latestFuelLog.value = logs.isEmpty ? null : logs.first;
  }

  /// Saves the trip so far when it is long enough, then starts a new one.
  Future<void> _endTrip() async {
    final vehicleId = _vehicleId;
    final mpg = _trip.mpg;
    final miles = _trip.distanceMiles;
    final loggable = _trip.isLoggable;
    final epoch = _epoch;
    _trip.reset();
    if (!loggable || vehicleId == null || mpg == null) return;
    try {
      final log = await _fuelLogs.save(vehicleId, mpg, miles);
      if (epoch == _epoch) _latestFuelLog.value = log;
    } catch (e) {
      reportInBackground(_reporter, 'VehicleSession.saveFuelLog', e);
    }
  }

  /// Whether to read speed and air flow for fuel economy: the car reports
  /// both and isn't a diesel (the air-flow method only works for petrol).
  bool _tracksFuel(ObdService service) {
    final info = service.adapterInfo;
    if (info == null ||
        !info.supportsPid(ObdPidDecoder.vehicleSpeed) ||
        !info.supportsPid(ObdPidDecoder.massAirFlow)) {
      return false;
    }
    return !_isDiesel(vehicleId);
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
      int? speed;
      if (_tracksFuel(service)) {
        speed = (await service.readVehicleSpeed()).valueOrNull;
        final maf = (await service.readMassAirFlow()).valueOrNull;
        _trip.addSample(
          at: DateTime.now(),
          speedKmh: speed,
          mafGramsPerSecond: maf,
        );
      }
      if (!identical(service, _service)) return; // reconnected meanwhile

      _live.value = LiveTelemetry(
        engineRpm: rpm.valueOrNull,
        coolantTemperatureCelsius: coolant.valueOrNull,
        speedKmh: speed,
        tripMpg: _trip.isLoggable ? _trip.mpg : null,
        updatedAt: DateTime.now(),
      );

      // Long drive: save what we have, in case the app is closed abruptly.
      final tripStart = _trip.startedAt;
      if (tripStart != null &&
          DateTime.now().difference(tripStart) >= tripLogInterval) {
        await _endTrip();
      }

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
  /// saves new ones. A failed read keeps the previous result.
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
      unawaited(_syncFaults(updated.allDtcs));
    } else if (updated.allDtcs.any((d) => !_savedFaults.containsKey(d.code))) {
      // Retry: the vehicle link, saving or the AI lookup failed earlier.
      unawaited(_syncFaults(updated.allDtcs));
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
    unawaited(_endTrip());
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
