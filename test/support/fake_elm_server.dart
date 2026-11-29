import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// How [FakeElmServer] answers one command.
class FakeReply {
  const FakeReply.text(this.text, {this.delay = Duration.zero})
    : silent = false,
      close = false;

  /// Never answers (no `>`), to exercise timeouts.
  const FakeReply.silent()
    : text = '',
      delay = Duration.zero,
      silent = true,
      close = false;

  /// Closes the socket instead of answering.
  const FakeReply.close()
    : text = '',
      delay = Duration.zero,
      silent = false,
      close = true;

  final String text;
  final Duration delay;
  final bool silent;
  final bool close;
}

/// Minimal in-process ELM327 over TCP for hermetic `TcpObdTransport` tests.
///
/// Binds to an ephemeral loopback port, reads `\r`-terminated commands and
/// writes `<echo?><reply>\r\r>` in [chunkSize]-byte pieces so prompt framing
/// across fragmented reads is exercised on a real socket.
class FakeElmServer {
  FakeElmServer._(this._server, this._replies, this.chunkSize, this.echo);

  static Future<FakeElmServer> start(
    Map<String, FakeReply> replies, {
    int chunkSize = 1,
    bool echo = false,
  }) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final fake = FakeElmServer._(server, replies, chunkSize, echo);
    server.listen(fake._accept);
    return fake;
  }

  final ServerSocket _server;
  final Map<String, FakeReply> _replies;
  final int chunkSize;
  final bool echo;

  /// Commands received, in order.
  final List<String> received = [];
  final List<Socket> _clients = [];

  int get port => _server.port;

  Future<void> close() async {
    for (final client in _clients) {
      client.destroy();
    }
    await _server.close();
  }

  void _accept(Socket client) {
    client.setOption(SocketOption.tcpNoDelay, true);
    _clients.add(client);
    final line = StringBuffer();
    var queue = Future<void>.value();

    client.listen(
      (data) {
        for (final char in latin1.decode(data).split('')) {
          if (char != '\r') {
            line.write(char);
            continue;
          }
          final command = line.toString().trim();
          line.clear();
          queue = queue.then((_) => _respond(client, command));
        }
      },
      onError: (_) {},
      cancelOnError: true,
    );
  }

  Future<void> _respond(Socket client, String command) async {
    received.add(command);
    final reply = _replies[command.toUpperCase()] ?? const FakeReply.text('?');
    if (reply.close) {
      client.destroy();
      return;
    }
    if (reply.silent) return;
    if (reply.delay > Duration.zero) await Future<void>.delayed(reply.delay);

    final payload = latin1.encode(
      '${echo ? '$command\r' : ''}${reply.text}\r\r>',
    );
    try {
      for (var i = 0; i < payload.length; i += chunkSize) {
        final end = i + chunkSize > payload.length
            ? payload.length
            : i + chunkSize;
        client.add(payload.sublist(i, end));
        await client.flush();
      }
    } on SocketException {
      // Client went away mid-reply; irrelevant for the test server.
    } on StateError {
      // Socket already destroyed.
    }
  }
}
