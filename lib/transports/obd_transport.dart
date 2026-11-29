import 'dart:async';

import '../core/exceptions.dart';

/// Lifecycle of an [ObdTransport] link.
enum ObdConnectionState { disconnected, connecting, connected, disconnecting }

/// Byte/string link to an ELM327-compatible adapter.
///
/// Implementations know nothing about OBD-II semantics: they write a command,
/// collect the reply up to the ELM327 `>` prompt and return the text. This
/// keeps `ObdService` identical across the production BLE adapter
/// (`BleObdTransport`) and the local `ELM327-emulator` (`TcpObdTransport`).
///
/// ## `sendCommand` contract
/// * Appends `\r` to [command] and writes it.
/// * Completes with the text received before `>`, normalised with
///   [normalizeElmFrame] (CR/LF → `\n`, lines trimmed, blank lines removed).
///   Adapter text such as `NO DATA` is returned verbatim, not interpreted.
/// * Throws [ObdTimeoutException] if no `>` arrives within `timeout`.
/// * Throws [ObdDisconnectedException] if the link is not connected or drops
///   while the command is in flight.
/// * Throws [ObdTransportException] for any other I/O failure.
/// * Concurrent calls are queued FIFO: one command is in flight at a time.
abstract class ObdTransport {
  /// Default per-command timeout when callers do not specify one.
  static const Duration defaultCommandTimeout = Duration(seconds: 4);

  /// Human-readable endpoint for logs, e.g. `TCP 127.0.0.1:35000`.
  String get description;

  ObdConnectionState get state;

  /// Broadcast stream of state transitions (does not replay the current
  /// value; read [state] for that).
  Stream<ObdConnectionState> get stateChanges;

  bool get isConnected;

  /// Opens the link. Throws [ObdConnectionException] on failure.
  Future<void> connect();

  /// Closes the link. Never throws; fails any in-flight command with
  /// [ObdDisconnectedException].
  Future<void> disconnect();

  Future<String> sendCommand(
    String command, {
    Duration timeout = defaultCommandTimeout,
  });

  /// Disconnects and releases all resources. The transport cannot be reused.
  Future<void> dispose();
}

/// Normalises raw ELM327 output (the text before the `>` prompt).
///
/// `"ATZ\r\r\rELM327 v1.5\r\r"` → `"ATZ\nELM327 v1.5"`.
String normalizeElmFrame(String frame) => frame
    .replaceAll('\u0000', '')
    .split(RegExp(r'[\r\n]+'))
    .map((line) => line.trim())
    .where((line) => line.isNotEmpty)
    .join('\n');

/// Base class for transport-level failures.
class ObdTransportException extends MekoException {
  const ObdTransportException(
    this.transport,
    super.message, {
    this.command,
    this.cause,
    super.code = 'obd_transport',
  });

  /// [ObdTransport.description] of the failing link.
  final String transport;

  /// Command in flight, if any.
  final String? command;

  /// Underlying error (e.g. a `SocketException`).
  final Object? cause;

  @override
  String toString() {
    final cmd = command == null ? '' : ' command=$command';
    final why = cause == null ? '' : ' (cause: $cause)';
    return '$runtimeType[$transport]$cmd: $message$why';
  }
}

/// The link could not be opened.
class ObdConnectionException extends ObdTransportException {
  const ObdConnectionException(super.transport, super.message, {super.cause})
    : super(code: 'obd_connection');
}

/// No `>` prompt arrived within the command timeout.
class ObdTimeoutException extends ObdTransportException {
  ObdTimeoutException(
    String transport, {
    required String command,
    required this.timeout,
    this.partialResponse = '',
  }) : super(
         transport,
         'No ">" prompt within ${timeout.inMilliseconds} ms',
         command: command,
         code: 'obd_timeout',
       );

  final Duration timeout;

  /// Whatever text arrived before the timeout fired (often empty).
  final String partialResponse;
}

/// The link is not connected or dropped mid-command.
class ObdDisconnectedException extends ObdTransportException {
  const ObdDisconnectedException(
    String transport, {
    String? command,
    String reason = 'Transport disconnected',
    Object? cause,
  }) : super(
         transport,
         reason,
         command: command,
         cause: cause,
         code: 'obd_disconnected',
       );
}
