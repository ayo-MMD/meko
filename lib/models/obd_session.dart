import 'diagnostic_trouble_code.dart';
import 'obd_result.dart';

/// Adapter/ECU facts established by a successful ELM327 handshake.
class ObdAdapterInfo {
  const ObdAdapterInfo({
    required this.adapterVersion,
    required this.supportedPids,
  });

  /// Identification banner returned by `ATZ`, e.g. `ELM327 v1.5`.
  final String adapterVersion;

  /// Mode 01 PIDs 0x01–0x20 the ECU(s) advertised in response to `0100`.
  final Set<int> supportedPids;

  bool supportsPid(int pid) => supportedPids.contains(pid);

  @override
  String toString() =>
      'ObdAdapterInfo($adapterVersion, ${supportedPids.length} PIDs)';
}

/// Latest live engine readings streamed while a vehicle is connected.
class LiveTelemetry {
  const LiveTelemetry({
    required this.updatedAt,
    this.engineRpm,
    this.coolantTemperatureCelsius,
    this.speedKmh,
    this.tripMpg,
  });

  /// `null` when the last read failed (e.g. `NO DATA` with the engine off).
  final double? engineRpm;
  final int? coolantTemperatureCelsius;
  final int? speedKmh;

  /// Average UK MPG of the current trip, once it is long enough to mean
  /// something.
  final double? tripMpg;
  final DateTime updatedAt;

  @override
  String toString() =>
      'LiveTelemetry(rpm: $engineRpm, coolant: $coolantTemperatureCelsius °C, '
      'speed: $speedKmh km/h, trip: $tripMpg mpg)';
}

/// One command/response pair on the wire, kept for diagnostics.
class ObdExchange {
  const ObdExchange({
    required this.command,
    required this.response,
    required this.startedAt,
    required this.elapsed,
    this.errorType,
  });

  final String command;

  /// Normalised response text (or the partial text received before a
  /// timeout).
  final String response;
  final DateTime startedAt;
  final Duration elapsed;

  /// Set when the exchange failed at the transport level.
  final ObdErrorType? errorType;

  @override
  String toString() {
    final status = errorType == null ? '' : ' [${errorType!.name}]';
    final shown = response.isEmpty
        ? '<empty>'
        : response.replaceAll('\n', ' | ');
    return '${command.padRight(6)} -> $shown (${elapsed.inMilliseconds} ms)$status';
  }
}

/// Aggregated outcome of `ObdService.runFullDiagnostic`.
///
/// Individual steps fail independently: a `NO DATA` on Mode 07 does not
/// prevent RPM or coolant readings from being collected. Steps after a failed
/// handshake are not attempted and stay `null`.
class ObdDiagnosticReport {
  const ObdDiagnosticReport({
    required this.handshake,
    this.storedDtcs,
    this.pendingDtcs,
    this.engineRpm,
    this.coolantTemperatureCelsius,
  });

  final ObdResult<ObdAdapterInfo> handshake;
  final ObdResult<List<DiagnosticTroubleCode>>? storedDtcs;
  final ObdResult<List<DiagnosticTroubleCode>>? pendingDtcs;
  final ObdResult<double>? engineRpm;
  final ObdResult<int>? coolantTemperatureCelsius;

  /// Stored and pending codes combined.
  List<DiagnosticTroubleCode> get allDtcs => [
    ...?storedDtcs?.valueOrNull,
    ...?pendingDtcs?.valueOrNull,
  ];

  bool get hasFaultCodes => allDtcs.isNotEmpty;

  /// Every failure collected across all steps.
  List<ObdError> get errors => [
    for (final result in <ObdResult<Object?>?>[
      handshake,
      storedDtcs,
      pendingDtcs,
      engineRpm,
      coolantTemperatureCelsius,
    ])
      if (result?.errorOrNull case final error?) error,
  ];

  /// Structured JSON summary of the scan (codes and readings).
  Map<String, dynamic> toJson() => {
    'adapter_version': handshake.valueOrNull?.adapterVersion,
    'stored_dtcs': [
      for (final dtc in storedDtcs?.valueOrNull ?? const []) dtc.toJson(),
    ],
    'pending_dtcs': [
      for (final dtc in pendingDtcs?.valueOrNull ?? const []) dtc.toJson(),
    ],
    'engine_rpm': engineRpm?.valueOrNull,
    'coolant_temp_c': coolantTemperatureCelsius?.valueOrNull,
    'errors': [for (final error in errors) error.toJson()],
  };
}
