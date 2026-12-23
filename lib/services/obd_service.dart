import 'dart:async';

import '../core/async_mutex.dart';
import '../core/dtc_parser.dart';
import '../core/elm_response.dart';
import '../core/error_reporter.dart';
import '../core/obd_pid_decoder.dart';
import '../core/obd_vin_decoder.dart';
import '../models/diagnostic_trouble_code.dart';
import '../models/obd_result.dart';
import '../models/obd_session.dart';
import '../transports/obd_transport.dart';
import 'error_log_service.dart';

/// ELM327 commands used by [ObdService].
abstract final class ElmCommands {
  static const String reset = 'ATZ';
  static const String echoOff = 'ATE0';
  static const String linefeedsOff = 'ATL0';
  static const String autoProtocol = 'ATSP0';
  static const String supportedPids = '0100';
  static const String storedDtcs = '03';
  static const String pendingDtcs = '07';
  static const String engineRpm = '010C';
  static const String coolantTemperature = '0105';
  static const String vehicleSpeed = '010D';
  static const String massAirFlow = '0110';
  static const String vin = '0902';

  /// The handshake, in the exact order [ObdService.initialize] sends it.
  static const List<String> handshake = [
    reset,
    echoOff,
    linefeedsOff,
    autoProtocol,
    supportedPids,
  ];
}

/// Per-command timeouts (time allowed for the `>` prompt to arrive).
class ObdTimeouts {
  const ObdTimeouts({
    this.reset = const Duration(seconds: 5),
    this.atCommand = const Duration(seconds: 2),
    this.protocolSearch = const Duration(seconds: 15),
    this.request = const Duration(seconds: 4),
  });

  /// The same timeout for every command (handy in tests).
  const ObdTimeouts.uniform(Duration timeout)
    : reset = timeout,
      atCommand = timeout,
      protocolSearch = timeout,
      request = timeout;

  /// `ATZ`: the adapter reboots (≈1 s on real hardware).
  final Duration reset;

  /// `ATE0`, `ATL0`, `ATSP0`.
  final Duration atCommand;

  /// First OBD request after `ATSP0` (`0100`): the adapter prints
  /// `SEARCHING...` and may cycle through every protocol (K-line init alone
  /// takes several seconds).
  final Duration protocolSearch;

  /// Mode 01/03/07 requests once the protocol is known.
  final Duration request;
}

/// Transport-agnostic ELM327 / OBD-II command engine.
///
/// Runs identically over `BleObdTransport` (Vgate iCar Pro) and
/// `TcpObdTransport` (`ELM327-emulator`).
///
/// ## Guarantees
/// * **Sequential:** one command on the wire at a time. Public calls queue
///   FIFO, so a UI poll can never interleave with a DTC scan.
/// * **Never throws:** every public method resolves to an [ObdResult].
/// * **Never hangs:** every command has a timeout; link loss fails the
///   in-flight command immediately.
/// * **Silent logging:** every failure is categorised as an [ObdError] and
///   sent to the [ErrorReporter] (default `ErrorLogService.log`, i.e. local
///   print + Supabase `error_logs`) without awaiting it, so an offline
///   network never stalls the command queue. Each failure is logged exactly
///   once, at the point it is detected.
///
/// ## Usage
/// ```dart
/// final obd = ObdService(TcpObdTransport.fromEnvironment());
/// final report = await obd.runFullDiagnostic();
/// if (report.hasFaultCodes) { /* dispatch webhook */ }
/// await obd.dispose();
/// ```
class ObdService {
  ObdService(
    this._transport, {
    ErrorReporter? errorReporter,
    this.timeouts = const ObdTimeouts(),
    this.transcriptLimit = 200,
  }) : _reporter = errorReporter ?? ErrorLogService.log {
    _stateSubscription = _transport.stateChanges.listen((state) {
      if (state != ObdConnectionState.connected) _adapterInfo = null;
    });
  }

  final ObdTransport _transport;
  final ErrorReporter _reporter;
  final ObdTimeouts timeouts;

  /// Maximum number of [ObdExchange]s retained in [transcript].
  final int transcriptLimit;

  final AsyncMutex _queue = AsyncMutex();
  final List<ObdExchange> _transcript = [];
  late final StreamSubscription<ObdConnectionState> _stateSubscription;
  ObdAdapterInfo? _adapterInfo;

  /// The underlying link.
  ObdTransport get transport => _transport;

  /// `true` once the handshake succeeded and the link is still up.
  bool get isReady => _adapterInfo != null && _transport.isConnected;

  /// Facts from the last successful handshake.
  ObdAdapterInfo? get adapterInfo => _adapterInfo;

  /// Recent command/response pairs, oldest first.
  List<ObdExchange> get transcript => List.unmodifiable(_transcript);

  Stream<ObdConnectionState> get connectionState => _transport.stateChanges;

  // ---------------------------------------------------------------------------
  // Handshake
  // ---------------------------------------------------------------------------

  /// Connects the transport if needed, then runs
  /// `ATZ → ATE0 → ATL0 → ATSP0 → 0100`, stopping at the first failure.
  ///
  /// | Step    | Success criterion                          |
  /// |---------|--------------------------------------------|
  /// | `ATZ`   | response contains `ELM3` (`ELM327 v1.5`)   |
  /// | `ATE0`  | response contains `OK`                     |
  /// | `ATL0`  | response contains `OK`                     |
  /// | `ATSP0` | response contains `OK`                     |
  /// | `0100`  | `41 00 A B C D` from at least one ECU      |
  Future<ObdResult<ObdAdapterInfo>> initialize() {
    const operation = 'initialize';
    return _guarded(operation, ElmCommands.reset, () async {
      _adapterInfo = null;

      if (!_transport.isConnected) {
        try {
          await _transport.connect();
        } catch (e) {
          return _fail(
            operation,
            ObdError(
              type: ObdErrorType.connectionFailed,
              command: 'connect',
              detail: 'Could not open ${_transport.description}',
              cause: e,
            ),
          );
        }
      }

      final reset = await _sendExpecting(
        operation,
        ElmCommands.reset,
        'ELM3',
        timeouts.reset,
      );
      final resetResponse = reset.valueOrNull;
      if (resetResponse == null) return ObdFailure(reset.errorOrNull!);
      final adapterVersion = resetResponse.lines.lastWhere(
        (line) => line.toUpperCase().contains('ELM3'),
        orElse: () => resetResponse.text,
      );

      for (final command in const [
        ElmCommands.echoOff,
        ElmCommands.linefeedsOff,
        ElmCommands.autoProtocol,
      ]) {
        final result = await _sendExpecting(
          operation,
          command,
          'OK',
          timeouts.atCommand,
        );
        if (result.errorOrNull case final error?) return ObdFailure(error);
      }

      final pids = await _request(
        operation,
        ElmCommands.supportedPids,
        0x01,
        pid: ObdPidDecoder.supportedPids01To20,
        timeout: timeouts.protocolSearch,
      );
      final pidMessages = pids.valueOrNull;
      if (pidMessages == null) return ObdFailure(pids.errorOrNull!);

      final supported = <int>{};
      for (final message in pidMessages) {
        if (message.bytes.length >= 6) {
          supported.addAll(
            ObdPidDecoder.supportedPidsFrom(message.bytes.sublist(2, 6)),
          );
        }
      }
      if (supported.isEmpty) {
        return _fail(
          operation,
          ObdError(
            type: ObdErrorType.unexpectedResponse,
            command: ElmCommands.supportedPids,
            rawResponse: pidMessages.map((m) => m.toHex()).join('\n'),
            detail: '41 00 reply must carry a 4-byte supported-PID bitmask',
          ),
        );
      }

      final info = ObdAdapterInfo(
        adapterVersion: adapterVersion,
        supportedPids: Set.unmodifiable(supported),
      );
      _adapterInfo = info;
      return ObdSuccess(info);
    });
  }

  // ---------------------------------------------------------------------------
  // Diagnostic trouble codes
  // ---------------------------------------------------------------------------

  /// Mode 03: confirmed/stored DTCs. An ECU with no codes yields an empty
  /// list (`43 00`).
  Future<ObdResult<List<DiagnosticTroubleCode>>> readStoredDtcs() =>
      _readDtcs('readStoredDtcs', DtcStatus.stored);

  /// Mode 07: pending DTCs. Note that many non-CAN ECUs answer `NO DATA`
  /// when nothing is pending; that is reported as [ObdErrorType.noData].
  Future<ObdResult<List<DiagnosticTroubleCode>>> readPendingDtcs() =>
      _readDtcs('readPendingDtcs', DtcStatus.pending);

  Future<ObdResult<List<DiagnosticTroubleCode>>> _readDtcs(
    String operation,
    DtcStatus status,
  ) {
    final (command, serviceId) = switch (status) {
      DtcStatus.stored => (ElmCommands.storedDtcs, 0x03),
      DtcStatus.pending => (ElmCommands.pendingDtcs, 0x07),
    };
    return _guarded(operation, command, () async {
      if (_notReadyError(operation, command) case final error?) {
        return ObdFailure(error);
      }
      final result = await _request(operation, command, serviceId);
      final messages = result.valueOrNull;
      if (messages == null) return ObdFailure(result.errorOrNull!);
      return ObdSuccess(DtcParser.fromMessages(messages, status: status));
    });
  }

  // ---------------------------------------------------------------------------
  // Mode 01 live telemetry
  // ---------------------------------------------------------------------------

  /// `010C`: engine speed in rpm, `((A * 256) + B) / 4`.
  Future<ObdResult<double>> readEngineRpm() => _readPid(
    'readEngineRpm',
    ObdPidDecoder.engineRpm,
    minimumDataBytes: 2,
    decode: (d) => ObdPidDecoder.engineRpmFrom(d[0], d[1]),
  );

  /// `0105`: engine coolant temperature in °C, `A - 40`.
  Future<ObdResult<int>> readCoolantTemperature() => _readPid(
    'readCoolantTemperature',
    ObdPidDecoder.coolantTemperature,
    minimumDataBytes: 1,
    decode: (d) => ObdPidDecoder.coolantTemperatureCelsiusFrom(d[0]),
  );

  /// `010D`: vehicle speed in km/h, `A`.
  Future<ObdResult<int>> readVehicleSpeed() => _readPid(
    'readVehicleSpeed',
    ObdPidDecoder.vehicleSpeed,
    minimumDataBytes: 1,
    decode: (d) => ObdPidDecoder.vehicleSpeedKmhFrom(d[0]),
  );

  /// `0110`: mass air flow in g/s, `((A * 256) + B) / 100`.
  Future<ObdResult<double>> readMassAirFlow() => _readPid(
    'readMassAirFlow',
    ObdPidDecoder.massAirFlow,
    minimumDataBytes: 2,
    decode: (d) => ObdPidDecoder.massAirFlowFrom(d[0], d[1]),
  );

  /// `0902`: the Vehicle Identification Number (Mode 09 PID 02).
  ///
  /// Not every car reports it (many pre-2005 or non-CAN cars answer
  /// `NO DATA`); that is returned as a categorised failure like any other.
  Future<ObdResult<String>> readVin() {
    const operation = 'readVin';
    return _guarded(operation, ElmCommands.vin, () async {
      if (_notReadyError(operation, ElmCommands.vin) case final error?) {
        return ObdFailure(error);
      }
      final result = await _request(
        operation,
        ElmCommands.vin,
        0x09,
        pid: 0x02,
      );
      final messages = result.valueOrNull;
      if (messages == null) return ObdFailure(result.errorOrNull!);

      final vin = ObdVinDecoder.fromMessages(messages);
      if (vin == null) {
        return _fail(
          operation,
          ObdError(
            type: ObdErrorType.unexpectedResponse,
            command: ElmCommands.vin,
            rawResponse: messages.map((m) => m.toHex()).join('\n'),
            detail: 'No valid 17-character VIN in the 49 02 reply',
          ),
        );
      }
      return ObdSuccess(vin);
    });
  }

  /// Raw Mode 01 data bytes (after `41 <pid>`) for any [pid].
  Future<ObdResult<List<int>>> readMode01Pid(int pid) => _readPid(
    'readMode01Pid',
    pid,
    minimumDataBytes: 0,
    decode: (d) => List<int>.unmodifiable(d),
  );

  Future<ObdResult<T>> _readPid<T>(
    String operation,
    int pid, {
    required int minimumDataBytes,
    required T Function(List<int> data) decode,
  }) {
    final command = '01${pid.toRadixString(16).padLeft(2, '0').toUpperCase()}';
    return _guarded(operation, command, () async {
      if (_notReadyError(operation, command) case final error?) {
        return ObdFailure(error);
      }
      final result = await _request(operation, command, 0x01, pid: pid);
      final messages = result.valueOrNull;
      if (messages == null) return ObdFailure(result.errorOrNull!);

      final data = messages.first.bytes.sublist(2);
      if (data.length < minimumDataBytes) {
        return _fail(
          operation,
          ObdError(
            type: ObdErrorType.unexpectedResponse,
            command: command,
            rawResponse: messages.first.toHex(),
            detail:
                '41 ${command.substring(2)} needs $minimumDataBytes data '
                'byte(s), got ${data.length}',
          ),
        );
      }
      return ObdSuccess(decode(data));
    });
  }

  // ---------------------------------------------------------------------------
  // Full sequence
  // ---------------------------------------------------------------------------

  /// Runs `ATZ → ATE0 → ATL0 → ATSP0 → 0100 → 03 → 07 → 010C → 0105`.
  ///
  /// The handshake is skipped when the service is already [isReady], unless
  /// [forceHandshake] is set. After a successful handshake every step runs
  /// even if an earlier one failed.
  Future<ObdDiagnosticReport> runFullDiagnostic({
    bool forceHandshake = false,
  }) async {
    final ObdResult<ObdAdapterInfo> handshake;
    final info = _adapterInfo;
    if (!forceHandshake && isReady && info != null) {
      handshake = ObdSuccess(info);
    } else {
      handshake = await initialize();
    }
    if (!handshake.isSuccess) return ObdDiagnosticReport(handshake: handshake);

    final stored = await readStoredDtcs();
    final pending = await readPendingDtcs();
    final rpm = await readEngineRpm();
    final coolant = await readCoolantTemperature();

    return ObdDiagnosticReport(
      handshake: handshake,
      storedDtcs: stored,
      pendingDtcs: pending,
      engineRpm: rpm,
      coolantTemperatureCelsius: coolant,
    );
  }

  // ---------------------------------------------------------------------------
  // Lifecycle
  // ---------------------------------------------------------------------------

  /// Closes the link but keeps the service usable ([initialize] reconnects).
  Future<void> disconnect() async {
    _adapterInfo = null;
    try {
      await _transport.disconnect();
    } catch (e) {
      reportInBackground(_reporter, 'ObdService.disconnect', e);
    }
  }

  /// Disconnects and disposes the transport. The service is unusable after.
  Future<void> dispose() async {
    _adapterInfo = null;
    // A broadcast listener's cancel has nothing to wait for (and awaiting
    // its root-zone future stalls under FakeAsync in widget tests).
    unawaited(_stateSubscription.cancel());
    try {
      await _transport.dispose();
    } catch (e) {
      reportInBackground(_reporter, 'ObdService.dispose', e);
    }
  }

  // ---------------------------------------------------------------------------
  // Internals
  // ---------------------------------------------------------------------------

  /// Serialises [body] behind every other public call and converts any
  /// unexpected exception into a logged [ObdErrorType.internal] failure.
  Future<ObdResult<T>> _guarded<T>(
    String operation,
    String command,
    Future<ObdResult<T>> Function() body,
  ) {
    return _queue.synchronized(() async {
      try {
        return await body();
      } catch (e) {
        return _fail(
          operation,
          ObdError(
            type: ObdErrorType.internal,
            command: command,
            detail: 'Unhandled exception in ObdService.$operation',
            cause: e,
          ),
        );
      }
    });
  }

  /// Sends an AT command and checks that the reply contains [expectedToken].
  Future<ObdResult<ElmResponse>> _sendExpecting(
    String operation,
    String command,
    String expectedToken,
    Duration timeout,
  ) async {
    final result = await _send(operation, command, timeout);
    final response = result.valueOrNull;
    if (response == null || response.containsToken(expectedToken)) {
      return result;
    }
    final adapterError = response.adapterError;
    return _fail(
      operation,
      ObdError(
        type: adapterError ?? ObdErrorType.unexpectedResponse,
        command: command,
        rawResponse: response.raw,
        detail: adapterError == null
            ? 'Expected "$expectedToken" in $command response'
            : null,
      ),
    );
  }

  /// Sends an OBD request and returns the positive reply messages, or a
  /// categorised failure (adapter error, `7F` negative response, or
  /// unexpected format).
  Future<ObdResult<List<ObdMessage>>> _request(
    String operation,
    String command,
    int requestServiceId, {
    int? pid,
    Duration? timeout,
  }) async {
    final result = await _send(operation, command, timeout ?? timeouts.request);
    final response = result.valueOrNull;
    if (response == null) return ObdFailure(result.errorOrNull!);

    final positive = response.positiveMessages(requestServiceId, pid: pid);
    if (positive.isNotEmpty) return ObdSuccess(positive);

    final adapterError = response.adapterError;
    if (adapterError != null) {
      return _fail(
        operation,
        ObdError(
          type: adapterError,
          command: command,
          rawResponse: response.raw,
        ),
      );
    }

    final nrc = response.negativeResponseCode(requestServiceId);
    if (nrc != null) {
      return _fail(
        operation,
        ObdError(
          type: ObdErrorType.negativeResponse,
          command: command,
          rawResponse: response.raw,
          negativeResponseCode: nrc,
        ),
      );
    }

    final expected = (requestServiceId + 0x40).toRadixString(16).toUpperCase();
    return _fail(
      operation,
      ObdError(
        type: ObdErrorType.unexpectedResponse,
        command: command,
        rawResponse: response.raw,
        detail: response.lines.isEmpty
            ? 'Empty response'
            : 'No positive 0x$expected reply'
                  '${pid == null ? '' : ' for PID ${command.substring(2)}'}',
      ),
    );
  }

  /// The single choke point to the transport. Converts transport exceptions
  /// into categorised, logged failures and records the exchange.
  Future<ObdResult<ElmResponse>> _send(
    String operation,
    String command,
    Duration timeout,
  ) async {
    final startedAt = DateTime.now();
    final stopwatch = Stopwatch()..start();
    try {
      final raw = await _transport.sendCommand(command, timeout: timeout);
      _record(command, raw, startedAt, stopwatch.elapsed);
      return ObdSuccess(ElmResponse.parse(command, raw));
    } on ObdTimeoutException catch (e) {
      _record(
        command,
        e.partialResponse,
        startedAt,
        stopwatch.elapsed,
        ObdErrorType.timeout,
      );
      return _fail(
        operation,
        ObdError(
          type: ObdErrorType.timeout,
          command: command,
          rawResponse: e.partialResponse.isEmpty ? null : e.partialResponse,
          detail: 'No ">" prompt within ${timeout.inMilliseconds} ms',
          cause: e,
        ),
      );
    } on ObdDisconnectedException catch (e) {
      _adapterInfo = null;
      _record(
        command,
        '',
        startedAt,
        stopwatch.elapsed,
        ObdErrorType.disconnected,
      );
      return _fail(
        operation,
        ObdError(
          type: ObdErrorType.disconnected,
          command: command,
          detail: e.message,
          cause: e,
        ),
      );
    } catch (e) {
      _record(
        command,
        '',
        startedAt,
        stopwatch.elapsed,
        ObdErrorType.transportFailure,
      );
      return _fail(
        operation,
        ObdError(
          type: ObdErrorType.transportFailure,
          command: command,
          cause: e,
        ),
      );
    }
  }

  ObdError? _notReadyError(String operation, String command) {
    if (isReady) return null;
    final connected = _transport.isConnected;
    final error = ObdError(
      type: connected ? ObdErrorType.notInitialized : ObdErrorType.disconnected,
      command: command,
      detail: connected
          ? 'Call initialize() before $operation()'
          : '${_transport.description} is ${_transport.state.name}; '
                'call initialize() to reconnect',
    );
    reportInBackground(_reporter, 'ObdService.$operation', error);
    return error;
  }

  ObdFailure<T> _fail<T>(String operation, ObdError error) {
    reportInBackground(_reporter, 'ObdService.$operation', error);
    return ObdFailure<T>(error);
  }

  void _record(
    String command,
    String response,
    DateTime startedAt,
    Duration elapsed, [
    ObdErrorType? errorType,
  ]) {
    _transcript.add(
      ObdExchange(
        command: command,
        response: response,
        startedAt: startedAt,
        elapsed: elapsed,
        errorType: errorType,
      ),
    );
    if (_transcript.length > transcriptLimit) _transcript.removeAt(0);
  }
}
