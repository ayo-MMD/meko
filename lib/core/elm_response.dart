import '../models/obd_result.dart';

/// One OBD-II message extracted from an ELM327 response.
///
/// With headers off (`ATH0`, the ELM327 default) each ECU reply is printed
/// either as a single hex line (`41 0C 1A F8`) or, for ISO-TP multi-frame
/// CAN replies, as a byte-count line followed by indexed frames:
///
/// ```text
/// 00E
/// 0: 43 06 01 43 01 96
/// 1: 02 34 02 CD 03 57 0A
/// 2: 24 00 00 00 00 00 00
/// ```
///
/// Both shapes are normalised into one [ObdMessage] per ECU reply.
class ObdMessage {
  const ObdMessage(
    this.bytes, {
    this.isMultiFrame = false,
    this.isLengthKnown = true,
  });

  /// Payload bytes starting with the service ID (`0x41`, `0x43`, `0x7F`…).
  final List<int> bytes;

  /// `true` when reassembled from ISO-TP `N:` frames.
  final bool isMultiFrame;

  /// `false` only for multi-frame replies that arrived without the
  /// byte-count line, in which case trailing bytes may be frame padding.
  final bool isLengthKnown;

  int? get serviceId => bytes.isEmpty ? null : bytes.first;

  String toHex() => bytes
      .map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase())
      .join(' ');

  @override
  String toString() => 'ObdMessage(${toHex()})';
}

/// A parsed ELM327 response to a single command.
///
/// The transport layer only frames text up to the `>` prompt; this class
/// applies ELM327 semantics: removes command echo and informational lines,
/// detects adapter error strings, extracts hex messages and recognises
/// `7F` negative responses.
class ElmResponse {
  ElmResponse._(this.command, this.raw, this.lines)
    : _compactUpper = [
        for (final line in lines)
          line.replaceAll(_whitespace, '').toUpperCase(),
      ];

  /// Parses [raw] (the text a transport returned for [command]).
  factory ElmResponse.parse(String command, String raw) {
    final lines = raw
        .split(_lineBreak)
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList();

    // Drop the echoed command (present until ATE0 takes effect).
    final normalisedCommand = command.replaceAll(_whitespace, '').toUpperCase();
    if (lines.isNotEmpty &&
        lines.first.replaceAll(_whitespace, '').toUpperCase() ==
            normalisedCommand) {
      lines.removeAt(0);
    }

    // Drop informational progress lines that precede the real answer.
    lines.removeWhere(
      (line) => _searching.hasMatch(line) || _busInitOk.hasMatch(line),
    );

    return ElmResponse._(command, raw, List.unmodifiable(lines));
  }

  static final RegExp _lineBreak = RegExp(r'[\r\n]+');
  static final RegExp _whitespace = RegExp(r'\s+');
  static final RegExp _searching = RegExp(
    r'^SEARCHING\.*$',
    caseSensitive: false,
  );
  static final RegExp _busInitOk = RegExp(
    r'^BUS\s*INIT:?\s*\.*\s*OK$',
    caseSensitive: false,
  );
  static final RegExp _hexLine = RegExp(r'^[0-9A-F]+$');
  static final RegExp _isoTpByteCount = RegExp(r'^[0-9A-F]{3}$');
  static final RegExp _isoTpFrame = RegExp(r'^([0-9A-F]):([0-9A-F]*)$');
  static final RegExp _adapterErrorCode = RegExp(r'^ERR\d{2}$');

  /// Command this response answers.
  final String command;

  /// Text exactly as returned by the transport.
  final String raw;

  /// Meaningful lines: trimmed, echo and progress lines removed.
  final List<String> lines;

  final List<String> _compactUpper;

  /// Non-empty lines joined with `\n`.
  String get text => lines.join('\n');

  /// Whether any line contains [token] (case-insensitive, spaces ignored).
  bool containsToken(String token) {
    final needle = token.replaceAll(_whitespace, '').toUpperCase();
    return _compactUpper.any((line) => line.contains(needle));
  }

  /// Hex messages, one per ECU reply (ISO-TP frames reassembled).
  late final List<ObdMessage> messages = _extractMessages();

  /// Adapter-level error reported in this response, if any.
  late final ObdErrorType? adapterError = _detectAdapterError();

  /// Positive replies to [requestServiceId] (i.e. service + 0x40), optionally
  /// restricted to a specific [pid] in the second byte.
  List<ObdMessage> positiveMessages(int requestServiceId, {int? pid}) {
    final responseId = requestServiceId + 0x40;
    return [
      for (final message in messages)
        if (message.serviceId == responseId &&
            (pid == null ||
                (message.bytes.length > 1 && message.bytes[1] == pid)))
          message,
    ];
  }

  /// NRC of a `7F <requestServiceId> <NRC>` negative response, if present.
  ///
  /// `0x78` (response pending) is only returned when no other NRC is present.
  int? negativeResponseCode(int requestServiceId) {
    int? pending;
    for (final message in messages) {
      final bytes = message.bytes;
      if (bytes.length >= 3 &&
          bytes[0] == 0x7F &&
          bytes[1] == requestServiceId) {
        if (bytes[2] != 0x78) return bytes[2];
        pending = bytes[2];
      }
    }
    return pending;
  }

  ObdErrorType? _detectAdapterError() {
    bool any(bool Function(String line) test) => _compactUpper.any(test);

    if (any((l) => l.contains('UNABLETOCONNECT'))) {
      return ObdErrorType.unableToConnect;
    }
    if (any((l) => l.contains('BUSINIT') && l.contains('ERROR'))) {
      return ObdErrorType.busInitError;
    }
    if (any((l) => l.contains('CANERROR'))) return ObdErrorType.canError;
    if (any((l) => l.contains('NODATA'))) return ObdErrorType.noData;
    if (any(
      (l) =>
          l.contains('BUSERROR') ||
          l.contains('BUSBUSY') ||
          l.contains('FBERROR'),
    )) {
      return ObdErrorType.busError;
    }
    if (any((l) => l.contains('DATAERROR') || l.contains('RXERROR'))) {
      return ObdErrorType.dataError;
    }
    if (any((l) => l.contains('BUFFERFULL'))) return ObdErrorType.bufferFull;
    if (any((l) => l.contains('STOPPED'))) return ObdErrorType.stopped;
    if (any((l) => l == '?')) return ObdErrorType.unknownCommand;
    if (any(
      (l) =>
          _adapterErrorCode.hasMatch(l) ||
          l.contains('LVRESET') ||
          l.contains('ACTALERT') ||
          l.contains('LPALERT'),
    )) {
      return ObdErrorType.adapterFault;
    }
    return null;
  }

  List<ObdMessage> _extractMessages() {
    final messages = <ObdMessage>[];
    List<int>? frameBytes;
    int? declaredLength;

    void flushMultiFrame() {
      final bytes = frameBytes;
      if (bytes != null && bytes.isNotEmpty) {
        final length = declaredLength;
        messages.add(
          ObdMessage(
            List.unmodifiable(
              length != null && bytes.length > length
                  ? bytes.sublist(0, length)
                  : bytes,
            ),
            isMultiFrame: true,
            isLengthKnown: length != null,
          ),
        );
      }
      frameBytes = null;
      declaredLength = null;
    }

    for (final line in _compactUpper) {
      if (_isoTpByteCount.hasMatch(line)) {
        flushMultiFrame();
        declaredLength = int.parse(line, radix: 16);
        frameBytes = <int>[];
        continue;
      }

      final frame = _isoTpFrame.firstMatch(line);
      if (frame != null) {
        final payload = frame.group(2)!;
        if (payload.length.isEven) {
          (frameBytes ??= <int>[]).addAll(_hexToBytes(payload));
        }
        continue;
      }

      if (_hexLine.hasMatch(line) && line.length.isEven) {
        flushMultiFrame();
        messages.add(ObdMessage(List.unmodifiable(_hexToBytes(line))));
      }
      // Anything else (OK, NO DATA, ELM327 v1.5…) is not a data message.
    }
    flushMultiFrame();
    return List.unmodifiable(messages);
  }

  static List<int> _hexToBytes(String hex) => [
    for (var i = 0; i + 1 < hex.length; i += 2)
      int.parse(hex.substring(i, i + 2), radix: 16),
  ];

  @override
  String toString() => 'ElmResponse($command -> ${lines.join(' | ')})';
}
