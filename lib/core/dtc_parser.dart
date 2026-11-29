import '../models/diagnostic_trouble_code.dart';
import 'elm_response.dart';

/// SAE J2012 / ISO 15031-6 decoder for Mode 03 (stored) and Mode 07
/// (pending) responses.
///
/// ## DTC encoding
/// Each code is two bytes `A B`:
///
/// | Bits         | Meaning                          |
/// |--------------|----------------------------------|
/// | A[7:6]       | System: 00=P, 01=C, 10=B, 11=U   |
/// | A[5:4]       | First digit (0–3)                |
/// | A[3:0]       | Second digit (hex)               |
/// | B[7:4], B[3:0] | Third and fourth digits (hex)  |
///
/// e.g. `03 01` → `P0301`, `40 35` → `C0035`, `C1 00` → `U0100`.
///
/// ## Framing
/// * **CAN (ISO 15765-4)** puts a DTC-count byte after the service ID:
///   `43 02 03 01 01 33` → 2 codes. Payload after `43` is therefore always
///   odd-length (1 + 2n).
/// * **Legacy protocols (J1850, ISO 9141-2, ISO 14230)** send fixed 3-slot
///   frames without a count byte: `43 01 33 00 00 00 00`. Payload is
///   always 6 bytes (even).
/// * Some emitters (notably `ELM327-emulator` 4.x) send CAN replies without
///   the count byte; their payload is also even-length.
///
/// The parser therefore treats an odd-length payload as "count byte first"
/// and an even-length payload as "pairs only", which is unambiguous for all
/// three shapes. Multi-frame replies missing the ISO-TP byte-count line may
/// carry frame padding, so they are always treated as CAN-with-count.
///
/// `00 00` slots are padding and are skipped. Duplicate codes reported by
/// multiple ECUs are collapsed.
class DtcParser {
  DtcParser._();

  static const int storedResponseServiceId = 0x43;
  static const int pendingResponseServiceId = 0x47;

  static const List<String> _systemLetters = ['P', 'C', 'B', 'U'];

  /// Positive response service ID for [status] (`0x43` or `0x47`).
  static int responseServiceIdFor(DtcStatus status) => switch (status) {
    DtcStatus.stored => storedResponseServiceId,
    DtcStatus.pending => pendingResponseServiceId,
  };

  /// Parses a raw ELM327 response (single or multi-line, with or without
  /// spaces, `\r` or `\n` separated) into DTCs tagged with [status].
  ///
  /// Lines that are not `43…`/`47…` data (echo, `SEARCHING...`, other
  /// services) are ignored, so the result is empty rather than an exception
  /// for any unparseable input.
  static List<DiagnosticTroubleCode> parse(
    String rawResponse, {
    required DtcStatus status,
  }) {
    final command = status == DtcStatus.stored ? '03' : '07';
    return fromMessages(
      ElmResponse.parse(command, rawResponse).messages,
      status: status,
    );
  }

  /// Decodes already-extracted [messages] (see [ElmResponse.messages]).
  static List<DiagnosticTroubleCode> fromMessages(
    Iterable<ObdMessage> messages, {
    required DtcStatus status,
  }) {
    final serviceId = responseServiceIdFor(status);
    final seen = <String>{};
    final codes = <DiagnosticTroubleCode>[];

    for (final message in messages) {
      if (message.serviceId != serviceId) continue;
      for (final (a, b) in _codeBytePairs(message)) {
        if (a == 0 && b == 0) continue; // empty padding slot
        final code = decode(a, b);
        if (seen.add(code)) {
          codes.add(DiagnosticTroubleCode(code: code, status: status));
        }
      }
    }
    return List.unmodifiable(codes);
  }

  /// Decodes one two-byte DTC into its five-character form.
  static String decode(int a, int b) {
    final system = _systemLetters[(a >> 6) & 0x03];
    final firstDigit = (a >> 4) & 0x03;
    final rest = (((a & 0x0F) << 8) | (b & 0xFF))
        .toRadixString(16)
        .padLeft(3, '0')
        .toUpperCase();
    return '$system$firstDigit$rest';
  }

  static List<(int, int)> _codeBytePairs(ObdMessage message) {
    final data = message.bytes.sublist(1);
    final hasCountByte =
        data.length.isOdd || (message.isMultiFrame && !message.isLengthKnown);

    final payload = hasCountByte && data.isNotEmpty ? data.sublist(1) : data;
    final pairs = <(int, int)>[
      for (var i = 0; i + 1 < payload.length; i += 2)
        (payload[i], payload[i + 1]),
    ];

    if (hasCountByte && data.isNotEmpty) {
      final declaredCount = data.first;
      if (declaredCount < pairs.length) return pairs.sublist(0, declaredCount);
    }
    return pairs;
  }
}
