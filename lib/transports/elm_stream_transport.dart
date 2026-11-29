import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../core/async_mutex.dart';
import '../core/error_reporter.dart';
import '../services/error_log_service.dart';
import 'obd_transport.dart';

/// Shared ELM327 framing for byte-stream links (BLE GATT notify/write, TCP).
///
/// Subclasses only move bytes: [openChannel], [closeChannel] and
/// [writeBytes], feeding received data into [handleIncomingBytes] and
/// reporting link loss through [handleChannelClosed]. This class owns:
///
/// * **Prompt framing:** bytes are accumulated across arbitrarily small
///   chunks (20-byte BLE notifications, single TCP bytes) until `>`.
/// * **Serialisation:** one command in flight; others queue FIFO.
/// * **Timeouts:** each command fails with [ObdTimeoutException] if `>`
///   does not arrive in time.
/// * **Resynchronisation:** after a timeout the adapter may still deliver the
///   late reply. That stale frame is discarded (waiting up to
///   [staleResponseGracePeriod] before the next write) so it is never
///   mistaken for the answer to the next command.
/// * **Link loss:** an in-flight command fails with
///   [ObdDisconnectedException] instead of hanging until its timeout.
///
/// ## Error logging convention
/// Failures that are *thrown* to the caller are logged by the caller
/// (`ObdService`) so each failure produces exactly one `error_logs` row.
/// Failures this class *swallows* (cleanup errors, unexpected link drops
/// while idle) are logged here via the injected [ErrorReporter].
abstract class ElmStreamTransport implements ObdTransport {
  ElmStreamTransport({
    ErrorReporter? errorReporter,
    this.staleResponseGracePeriod = const Duration(milliseconds: 500),
  }) : _errorReporter = errorReporter ?? ErrorLogService.log;

  static const int _promptByte = 0x3E; // '>'
  static const int _nulByte = 0x00;

  /// How long to wait for a timed-out command's late `>` before sending the
  /// next command.
  final Duration staleResponseGracePeriod;

  final ErrorReporter _errorReporter;
  final AsyncMutex _commandLock = AsyncMutex();
  final StringBuffer _rxBuffer = StringBuffer();
  final StreamController<ObdConnectionState> _stateController =
      StreamController<ObdConnectionState>.broadcast();

  ObdConnectionState _state = ObdConnectionState.disconnected;
  Completer<String>? _pendingResponse;
  String? _pendingCommand;
  bool _discardingStaleResponse = false;
  Completer<void>? _staleResponseDrained;
  Future<void>? _connectInFlight;
  bool _disposed = false;

  // ---------------------------------------------------------------------------
  // Subclass hooks
  // ---------------------------------------------------------------------------

  /// Opens the underlying link and starts delivering received bytes to
  /// [handleIncomingBytes].
  @protected
  Future<void> openChannel();

  /// Releases the underlying link. Must be idempotent.
  @protected
  Future<void> closeChannel();

  /// Writes [bytes] to the adapter.
  @protected
  Future<void> writeBytes(Uint8List bytes);

  /// Reporter for errors subclasses swallow during cleanup.
  @protected
  ErrorReporter get errorReporter => _errorReporter;

  // ---------------------------------------------------------------------------
  // ObdTransport
  // ---------------------------------------------------------------------------

  @override
  ObdConnectionState get state => _state;

  @override
  Stream<ObdConnectionState> get stateChanges => _stateController.stream;

  @override
  bool get isConnected => _state == ObdConnectionState.connected;

  @override
  Future<void> connect() {
    if (_disposed) {
      return Future<void>.error(
        ObdConnectionException(description, 'Transport has been disposed'),
      );
    }
    if (isConnected) return Future<void>.value();
    return _connectInFlight ??= _openAndMarkConnected().whenComplete(
      () => _connectInFlight = null,
    );
  }

  Future<void> _openAndMarkConnected() async {
    _setState(ObdConnectionState.connecting);
    try {
      await openChannel();
      if (_state != ObdConnectionState.connecting) {
        throw ObdConnectionException(
          description,
          'Link closed while the channel was opening',
        );
      }
      _resetFraming();
      _setState(ObdConnectionState.connected);
    } catch (e) {
      // Not logged here: rethrown to the caller, which logs it once.
      await _closeChannelQuietly('connect cleanup');
      _setState(ObdConnectionState.disconnected);
      if (e is ObdTransportException) rethrow;
      throw ObdConnectionException(
        description,
        'Failed to open channel',
        cause: e,
      );
    }
  }

  @override
  Future<void> disconnect() async {
    if (_state == ObdConnectionState.disconnected) return;
    _setState(ObdConnectionState.disconnecting);
    _failPendingCommand(
      ObdDisconnectedException(
        description,
        command: _pendingCommand,
        reason: 'Disconnect requested while command was in flight',
      ),
    );
    await _closeChannelQuietly('disconnect');
    _resetFraming();
    _setState(ObdConnectionState.disconnected);
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    await disconnect();
    _disposed = true;
    await _stateController.close();
  }

  @override
  Future<String> sendCommand(
    String command, {
    Duration timeout = ObdTransport.defaultCommandTimeout,
  }) {
    return _commandLock.synchronized(() => _exchange(command.trim(), timeout));
  }

  Future<String> _exchange(String command, Duration timeout) async {
    _ensureConnected(command);
    await _drainStaleResponse();
    _ensureConnected(command);

    final Uint8List payload;
    try {
      payload = ascii.encode('$command\r');
    } catch (e) {
      throw ObdTransportException(
        description,
        'Command contains non-ASCII characters',
        command: command,
        cause: e,
      );
    }

    _rxBuffer.clear();
    final completer = Completer<String>();
    // Errors are delivered through the awaited future below; this guarantees
    // a link drop racing a failed write never becomes an unhandled error.
    completer.future.ignore();
    _pendingResponse = completer;
    _pendingCommand = command;

    try {
      await writeBytes(payload);
      final frame = await completer.future.timeout(timeout);
      return normalizeElmFrame(frame);
    } on TimeoutException {
      final partial = normalizeElmFrame(_rxBuffer.toString());
      _rxBuffer.clear();
      _discardingStaleResponse = true;
      throw ObdTimeoutException(
        description,
        command: command,
        timeout: timeout,
        partialResponse: partial,
      );
    } on ObdTransportException {
      rethrow;
    } catch (e) {
      throw ObdTransportException(
        description,
        'Write failed',
        command: command,
        cause: e,
      );
    } finally {
      if (identical(_pendingResponse, completer)) {
        _pendingResponse = null;
        _pendingCommand = null;
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Inbound data (called by subclasses)
  // ---------------------------------------------------------------------------

  /// Feeds raw bytes received from the adapter into the prompt framer.
  @protected
  void handleIncomingBytes(List<int> bytes) {
    for (final byte in bytes) {
      if (byte == _nulByte) continue;

      if (_discardingStaleResponse) {
        if (byte == _promptByte) {
          _discardingStaleResponse = false;
          _rxBuffer.clear();
          _completeStaleDrain();
        }
        continue;
      }

      if (byte == _promptByte) {
        final frame = _rxBuffer.toString();
        _rxBuffer.clear();
        final pending = _pendingResponse;
        // A prompt with nothing pending (boot banner, idle prompt) is ignored.
        if (pending != null && !pending.isCompleted) pending.complete(frame);
      } else {
        _rxBuffer.writeCharCode(byte);
      }
    }
  }

  /// Signals that the underlying link closed (remote close, BLE drop,
  /// socket error).
  @protected
  void handleChannelClosed([Object? cause]) {
    final previous = _state;
    if (previous == ObdConnectionState.disconnected) return;

    _failPendingCommand(
      ObdDisconnectedException(
        description,
        command: _pendingCommand,
        reason: 'Link closed while command was in flight',
        cause: cause,
      ),
    );
    _resetFraming();

    // disconnect() finalises its own state transition.
    if (previous == ObdConnectionState.disconnecting) return;

    _setState(ObdConnectionState.disconnected);

    // During connect, _openAndMarkConnected() reports the failure.
    if (previous == ObdConnectionState.connected) {
      reportInBackground(
        _errorReporter,
        '$runtimeType.connection',
        'Unexpected disconnect from $description'
            '${cause == null ? '' : ': $cause'}',
      );
      unawaited(_closeChannelQuietly('post-drop cleanup'));
    }
  }

  // ---------------------------------------------------------------------------
  // Internals
  // ---------------------------------------------------------------------------

  void _ensureConnected(String command) {
    if (!isConnected) {
      throw ObdDisconnectedException(
        description,
        command: command,
        reason: 'Transport is ${_state.name}',
      );
    }
  }

  Future<void> _drainStaleResponse() async {
    if (!_discardingStaleResponse) return;
    final drained = _staleResponseDrained ??= Completer<void>();
    try {
      await drained.future.timeout(staleResponseGracePeriod);
    } on TimeoutException {
      debugPrint(
        '$description: late reply never arrived within '
        '${staleResponseGracePeriod.inMilliseconds} ms; resynchronising.',
      );
    } finally {
      _discardingStaleResponse = false;
      _staleResponseDrained = null;
      _rxBuffer.clear();
    }
  }

  void _completeStaleDrain() {
    final drained = _staleResponseDrained;
    _staleResponseDrained = null;
    if (drained != null && !drained.isCompleted) drained.complete();
  }

  void _failPendingCommand(ObdDisconnectedException error) {
    final pending = _pendingResponse;
    if (pending != null && !pending.isCompleted) pending.completeError(error);
  }

  void _resetFraming() {
    _rxBuffer.clear();
    _discardingStaleResponse = false;
    _completeStaleDrain();
  }

  Future<void> _closeChannelQuietly(String phase) async {
    try {
      await closeChannel();
    } catch (e) {
      reportInBackground(
        _errorReporter,
        '$runtimeType.closeChannel',
        'Cleanup during $phase failed for $description: $e',
      );
    }
  }

  void _setState(ObdConnectionState next) {
    if (_state == next) return;
    _state = next;
    if (!_stateController.isClosed) _stateController.add(next);
  }
}
