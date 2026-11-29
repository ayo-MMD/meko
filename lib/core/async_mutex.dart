import 'dart:async';

/// A minimal FIFO async mutex.
///
/// Callbacks passed to [synchronized] run strictly one at a time, in the
/// order they were submitted, even when callers race each other (e.g. a UI
/// telemetry poll firing while a background DTC scan is still running).
///
/// ELM327 adapters process exactly one command at a time; interleaving two
/// requests on the wire corrupts both responses. Every layer that talks to an
/// adapter serialises through one of these.
class AsyncMutex {
  Future<void> _tail = Future<void>.value();

  /// Runs [action] once every previously queued action has completed.
  ///
  /// Errors thrown by [action] propagate to this caller only; they never
  /// poison the queue for subsequent callers.
  Future<T> synchronized<T>(Future<T> Function() action) {
    final previous = _tail;
    final released = Completer<void>();
    _tail = released.future;
    return previous.then((_) => action()).whenComplete(released.complete);
  }
}
