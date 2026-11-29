import 'dart:async';
import 'dart:math' as math;

import 'package:meko/transports/obd_transport.dart';

/// Non-text scripted behaviours for [MockObdTransport].
enum MockReply {
  /// Never send the `>` prompt: the mock waits out the caller's timeout and
  /// throws [ObdTimeoutException], exactly like a real transport.
  timeout,

  /// The link drops while the command is in flight.
  dropConnection,
}

/// Scripted [ObdTransport] for exercising `ObdService` without hardware.
///
/// Script values per command (case-insensitive key):
/// * `String`: raw adapter output (CRs, echo, trailing spaces allowed);
///   it is passed through [normalizeElmFrame] like a real transport would.
/// * [MockReply]: timeout or link drop.
/// * `List` of the above: consumed one per call; the last entry repeats.
///
/// Unscripted commands answer `?`, like a real ELM327.
///
/// The mock also asserts the sequencing contract: [maxConcurrentCommands]
/// records the peak number of overlapping [sendCommand] calls.
class MockObdTransport implements ObdTransport {
  MockObdTransport(
    Map<String, Object> script, {
    this.connectError,
    this.replyDelay = const Duration(milliseconds: 2),
  }) : _script = {
         for (final entry in script.entries)
           entry.key.toUpperCase(): entry.value is List
               ? List<Object>.from(entry.value as List)
               : <Object>[entry.value],
       };

  final Map<String, List<Object>> _script;

  /// When set, [connect] fails with an [ObdConnectionException] wrapping it.
  final Object? connectError;

  /// Simulated adapter latency per command.
  final Duration replyDelay;

  /// Every command written, in order.
  final List<String> sentCommands = [];

  /// Peak number of commands in flight at once (must stay 1).
  int maxConcurrentCommands = 0;

  int connectCalls = 0;

  final StreamController<ObdConnectionState> _states =
      StreamController<ObdConnectionState>.broadcast();
  ObdConnectionState _state = ObdConnectionState.disconnected;
  int _inFlight = 0;

  /// Replaces the script entry for [command].
  void script(String command, Object reply) => _script[command.toUpperCase()] =
      reply is List ? List<Object>.from(reply) : <Object>[reply];

  /// Simulates the adapter vanishing while idle (e.g. ignition off).
  void simulateLinkLoss() => _setState(ObdConnectionState.disconnected);

  @override
  String get description => 'Mock ELM327';

  @override
  ObdConnectionState get state => _state;

  @override
  Stream<ObdConnectionState> get stateChanges => _states.stream;

  @override
  bool get isConnected => _state == ObdConnectionState.connected;

  @override
  Future<void> connect() async {
    connectCalls++;
    _setState(ObdConnectionState.connecting);
    await Future<void>.delayed(Duration.zero);
    if (connectError != null) {
      _setState(ObdConnectionState.disconnected);
      throw ObdConnectionException(
        description,
        'Mock connect failed',
        cause: connectError,
      );
    }
    _setState(ObdConnectionState.connected);
  }

  @override
  Future<void> disconnect() async => _setState(ObdConnectionState.disconnected);

  @override
  Future<void> dispose() async {
    await disconnect();
    await _states.close();
  }

  @override
  Future<String> sendCommand(
    String command, {
    Duration timeout = ObdTransport.defaultCommandTimeout,
  }) async {
    if (!isConnected) {
      throw ObdDisconnectedException(
        description,
        command: command,
        reason: 'Mock not connected',
      );
    }
    sentCommands.add(command);
    _inFlight++;
    maxConcurrentCommands = math.max(maxConcurrentCommands, _inFlight);
    try {
      // Yield so overlapping callers would be detected if the service did
      // not serialise them.
      await Future<void>.delayed(replyDelay);
      final reply = _nextReply(command);
      switch (reply) {
        case MockReply.timeout:
          await Future<void>.delayed(timeout);
          throw ObdTimeoutException(
            description,
            command: command,
            timeout: timeout,
          );
        case MockReply.dropConnection:
          _setState(ObdConnectionState.disconnected);
          throw ObdDisconnectedException(
            description,
            command: command,
            reason: 'Mock link dropped mid-command',
          );
        case final String text:
          return normalizeElmFrame(text);
        default:
          throw StateError('Unsupported mock reply: $reply');
      }
    } finally {
      _inFlight--;
    }
  }

  Object _nextReply(String command) {
    final queue = _script[command.toUpperCase()];
    if (queue == null || queue.isEmpty) return '?';
    return queue.length > 1 ? queue.removeAt(0) : queue.first;
  }

  void _setState(ObdConnectionState next) {
    if (_state == next) return;
    _state = next;
    if (!_states.isClosed) _states.add(next);
  }
}
