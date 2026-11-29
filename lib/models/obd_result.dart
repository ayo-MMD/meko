/// Typed outcomes of OBD-II / ELM327 operations.
///
/// `ObdService` never throws: every public method resolves to either an
/// [ObdSuccess] or an [ObdFailure] carrying a categorised [ObdError].
library;

/// Categories of failure the OBD stack can detect.
enum ObdErrorType {
  // --- Adapter-reported conditions (text returned by the ELM327) ----------
  noData('NO DATA: no ECU answered the request'),
  unableToConnect('UNABLE TO CONNECT: adapter found no supported OBD protocol'),
  busInitError('BUS INIT ERROR: K-line / J1850 bus initialisation failed'),
  canError('CAN ERROR: CAN bus fault (wiring, termination or bitrate)'),
  busError('BUS ERROR: generic bus fault (BUS ERROR / BUS BUSY / FB ERROR)'),
  dataError('DATA ERROR: corrupted frame (checksum / RX error)'),
  bufferFull('BUFFER FULL: adapter receive buffer overflowed'),
  stopped('STOPPED: adapter aborted the request (interrupted by new input)'),
  unknownCommand('?: adapter did not understand the command'),
  adapterFault('Adapter internal fault (ERRxx / LV RESET / ACT ALERT)'),

  // --- ECU-reported conditions --------------------------------------------
  negativeResponse('7F: ECU rejected the request (negative response)'),

  // --- Transport conditions -----------------------------------------------
  timeout('No ">" prompt received within the command timeout'),
  disconnected('Transport disconnected'),
  connectionFailed('Could not open the transport'),
  transportFailure('Transport write/read failure'),

  // --- Protocol / programming conditions ----------------------------------
  unexpectedResponse('Response did not match the expected format'),
  notInitialized('ELM327 handshake has not completed'),
  internal('Unexpected internal error');

  const ObdErrorType(this.description);

  /// Human-readable explanation, used in logs and `error_logs` rows.
  final String description;
}

/// Names of ISO 14229 / ISO 15031-5 negative response codes (NRC).
const Map<int, String> obdNegativeResponseCodes = {
  0x10: 'generalReject',
  0x11: 'serviceNotSupported',
  0x12: 'subFunctionNotSupported',
  0x13: 'incorrectMessageLengthOrInvalidFormat',
  0x14: 'responseTooLong',
  0x21: 'busyRepeatRequest',
  0x22: 'conditionsNotCorrect',
  0x24: 'requestSequenceError',
  0x31: 'requestOutOfRange',
  0x33: 'securityAccessDenied',
  0x78: 'requestCorrectlyReceivedResponsePending',
  0x7E: 'subFunctionNotSupportedInActiveSession',
  0x7F: 'serviceNotSupportedInActiveSession',
};

/// A categorised OBD failure with enough context to debug it from a single
/// `error_logs` row.
class ObdError {
  const ObdError({
    required this.type,
    required this.command,
    this.rawResponse,
    this.negativeResponseCode,
    this.detail,
    this.cause,
  });

  final ObdErrorType type;

  /// The command that was in flight (e.g. `03`, `ATZ`, or `connect`).
  final String command;

  /// The adapter's response text, when there was one.
  final String? rawResponse;

  /// NRC byte of a `7F <service> <NRC>` negative response.
  final int? negativeResponseCode;

  /// Extra context beyond [ObdErrorType.description].
  final String? detail;

  /// Underlying exception, if any.
  final Object? cause;

  String? get negativeResponseName => negativeResponseCode == null
      ? null
      : obdNegativeResponseCodes[negativeResponseCode!] ?? 'unknownNrc';

  Map<String, dynamic> toJson() => {
    'type': type.name,
    'command': command,
    if (rawResponse != null) 'raw_response': rawResponse,
    if (negativeResponseCode != null)
      'negative_response_code': _hexByte(negativeResponseCode!),
    if (negativeResponseName != null)
      'negative_response_name': negativeResponseName,
    'detail': detail ?? type.description,
  };

  @override
  String toString() {
    final buffer = StringBuffer('ObdError[${type.name}] command=$command');
    if (rawResponse != null) {
      buffer.write(' raw="${rawResponse!.replaceAll('\n', r'\n')}"');
    }
    if (negativeResponseCode != null) {
      buffer.write(
        ' nrc=0x${_hexByte(negativeResponseCode!)} ($negativeResponseName)',
      );
    }
    buffer.write(' - ${detail ?? type.description}');
    if (cause != null) buffer.write(' (cause: $cause)');
    return buffer.toString();
  }

  static String _hexByte(int value) =>
      value.toRadixString(16).padLeft(2, '0').toUpperCase();
}

/// Result of an OBD operation: [ObdSuccess] or [ObdFailure].
sealed class ObdResult<T> {
  const ObdResult();

  bool get isSuccess => this is ObdSuccess<T>;

  T? get valueOrNull => switch (this) {
    ObdSuccess<T>(:final value) => value,
    ObdFailure<T>() => null,
  };

  ObdError? get errorOrNull => switch (this) {
    ObdSuccess<T>() => null,
    ObdFailure<T>(:final error) => error,
  };
}

final class ObdSuccess<T> extends ObdResult<T> {
  const ObdSuccess(this.value);

  final T value;

  @override
  String toString() => 'ObdSuccess($value)';
}

final class ObdFailure<T> extends ObdResult<T> {
  const ObdFailure(this.error);

  final ObdError error;

  @override
  String toString() => 'ObdFailure($error)';
}
