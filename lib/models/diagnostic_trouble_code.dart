/// Whether a DTC was read from Mode 03 or Mode 07.
enum DtcStatus {
  /// Mode 03 — confirmed codes that have matured and (usually) lit the MIL.
  stored,

  /// Mode 07 — codes detected during the current or last drive cycle that
  /// have not yet matured into confirmed codes.
  pending;

  String get toJson => name;
}

/// The vehicle system encoded in the first character of a DTC (SAE J2012).
enum DtcSystem {
  powertrain('P'),
  chassis('C'),
  body('B'),
  network('U');

  const DtcSystem(this.letter);

  final String letter;

  static DtcSystem fromLetter(String letter) => DtcSystem.values.firstWhere(
    (s) => s.letter == letter.toUpperCase(),
    orElse: () => DtcSystem.powertrain,
  );
}

/// A single SAE J2012 / ISO 15031-6 diagnostic trouble code, e.g. `P0301`.
class DiagnosticTroubleCode {
  const DiagnosticTroubleCode({required this.code, required this.status});

  /// Five-character code: system letter + four hex digits (`P0301`, `U0100`).
  final String code;

  /// Stored (Mode 03) or pending (Mode 07).
  final DtcStatus status;

  DtcSystem get system => DtcSystem.fromLetter(code[0]);

  /// The two bytes as sent by the ECU, in hex: `P0143` → `0143`,
  /// `U0100` → `C100`.
  String get rawHex {
    final highNibble = (system.index << 2) | int.parse(code[1]);
    return '${highNibble.toRadixString(16).toUpperCase()}${code.substring(2)}';
  }

  Map<String, dynamic> toJson() => {
    'code': code,
    'status': status.toJson,
    'system': system.name,
  };

  @override
  bool operator ==(Object other) =>
      other is DiagnosticTroubleCode &&
      other.code == code &&
      other.status == status;

  @override
  int get hashCode => Object.hash(code, status);

  @override
  String toString() => '$code (${status.name})';
}
