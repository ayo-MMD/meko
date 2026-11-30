import 'elm_response.dart';

/// Decodes the Vehicle Identification Number from a Mode 09 PID 02 reply.
///
/// | Protocol | Reply shape |
/// |----------|-------------|
/// | CAN (ISO 15765-4) | one ISO-TP message: `49 02 01` + 17 ASCII bytes |
/// | Legacy (J1850, ISO 9141-2, ISO 14230) | five lines `49 02 <seq 1-5>` + 4 bytes each, the first padded with `00 00 00` |
///
/// Several ECUs may answer on CAN; the first complete VIN wins.
class ObdVinDecoder {
  ObdVinDecoder._();

  /// 17 characters; VINs never contain I, O or Q.
  static final RegExp _vinPattern = RegExp(r'^[A-HJ-NPR-Z0-9]{17}$');

  /// The VIN in [messages], or `null` when none is present or valid.
  static String? fromMessages(Iterable<ObdMessage> messages) {
    final replies = [
      for (final message in messages)
        if (message.bytes.length > 2 &&
            message.bytes[0] == 0x49 &&
            message.bytes[1] == 0x02)
          message,
    ];
    if (replies.isEmpty) return null;

    final complete = replies.where((m) => m.bytes.length >= 19);
    final List<int> payload;
    if (complete.isNotEmpty) {
      payload = complete.first.bytes.sublist(2); // count byte + VIN
    } else {
      final lines = [...replies]..sort((a, b) => a.bytes[2] - b.bytes[2]);
      payload = [for (final line in lines) ...line.bytes.sublist(3)];
    }

    // Keep only VIN characters (drops the count byte and 00 padding).
    final text = String.fromCharCodes(
      payload.where(
        (b) => (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A),
      ),
    );
    if (text.length < 17) return null;
    final vin = text.substring(text.length - 17);
    return _vinPattern.hasMatch(vin) ? vin : null;
  }
}
