import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_dotenv/flutter_dotenv.dart';

import '../core/constants.dart';
import '../core/env_config.dart';
import '../core/error_reporter.dart';
import 'elm_stream_transport.dart';
import 'obd_transport.dart';

/// [ObdTransport] over a TCP socket, for the Python `ELM327-emulator`
/// (`python -m elm -n 35000 -s car`) or a Wi-Fi ELM327 adapter.
///
/// | Runtime                 | Host to use   |
/// |-------------------------|---------------|
/// | `flutter test` / iOS Simulator / desktop | `127.0.0.1` |
/// | Android emulator        | `10.0.2.2` (host loopback alias) |
/// | Physical device on LAN  | the dev machine's LAN IP |
///
/// Configure via `.env` (`OBD_SIMULATOR_HOST`, `OBD_SIMULATOR_PORT`) and
/// [TcpObdTransport.fromEnvironment].
class TcpObdTransport extends ElmStreamTransport {
  TcpObdTransport({
    this.host = AppConstants.obdSimulatorDefaultHost,
    this.port = AppConstants.obdSimulatorDefaultPort,
    this.connectTimeout = AppConstants.obdSimulatorConnectTimeout,
    super.errorReporter,
    super.staleResponseGracePeriod,
  });

  /// Reads host/port from `.env`. When `OBD_SIMULATOR_HOST` is unset (or
  /// `dotenv` is not loaded) the host defaults to `10.0.2.2` on Android (the
  /// emulator's alias for the dev machine) and `127.0.0.1` elsewhere; the
  /// port defaults to 35000.
  factory TcpObdTransport.fromEnvironment({
    ErrorReporter? errorReporter,
    Duration connectTimeout = AppConstants.obdSimulatorConnectTimeout,
  }) {
    final host = _readEnv(EnvConfig.obdSimulatorHost);
    final port = int.tryParse(_readEnv(EnvConfig.obdSimulatorPort) ?? '');
    return TcpObdTransport(
      host: (host == null || host.isEmpty) ? _platformDefaultHost : host,
      port: port ?? AppConstants.obdSimulatorDefaultPort,
      connectTimeout: connectTimeout,
      errorReporter: errorReporter,
    );
  }

  final String host;
  final int port;
  final Duration connectTimeout;

  Socket? _socket;
  StreamSubscription<Uint8List>? _subscription;

  @override
  String get description => 'TCP $host:$port';

  @override
  Future<void> openChannel() async {
    final socket = await Socket.connect(host, port, timeout: connectTimeout);
    socket.setOption(SocketOption.tcpNoDelay, true);
    _socket = socket;
    _subscription = socket.listen(
      handleIncomingBytes,
      onError: (Object error) => handleChannelClosed(error),
      onDone: () => handleChannelClosed('Remote host closed the connection'),
      cancelOnError: true,
    );
    // Write-side failures surface on `done`; route them to the same path.
    unawaited(
      socket.done.then<void>(
        (_) {},
        onError: (Object error) => handleChannelClosed(error),
      ),
    );
  }

  @override
  Future<void> writeBytes(Uint8List bytes) async {
    final socket = _socket;
    if (socket == null) {
      throw ObdDisconnectedException(description, reason: 'Socket not open');
    }
    socket.add(bytes);
    await socket.flush();
  }

  @override
  Future<void> closeChannel() async {
    final subscription = _subscription;
    final socket = _socket;
    _subscription = null;
    _socket = null;
    await subscription?.cancel();
    socket?.destroy();
  }

  static String get _platformDefaultHost => Platform.isAndroid
      ? AppConstants.obdSimulatorAndroidEmulatorHost
      : AppConstants.obdSimulatorDefaultHost;

  static String? _readEnv(String key) =>
      dotenv.isInitialized ? dotenv.maybeGet(key)?.trim() : null;
}
