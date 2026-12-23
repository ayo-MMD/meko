/// Pure decoders for SAE J1979 Mode 01 (current data) PIDs.
///
/// Every function takes the data bytes that follow the `41 <PID>` header,
/// so they are trivially unit-testable and transport-agnostic.
class ObdPidDecoder {
  ObdPidDecoder._();

  /// PID 0x00 — bitmask of supported PIDs 0x01–0x20.
  static const int supportedPids01To20 = 0x00;

  /// PID 0x05 — engine coolant temperature.
  static const int coolantTemperature = 0x05;

  /// PID 0x0C — engine speed.
  static const int engineRpm = 0x0C;

  /// PID 0x0D — vehicle speed.
  static const int vehicleSpeed = 0x0D;

  /// PID 0x10 — mass air flow (MAF) rate.
  static const int massAirFlow = 0x10;

  /// Engine RPM: `((A * 256) + B) / 4`. Range 0–16,383.75 rpm.
  static double engineRpmFrom(int a, int b) => ((a * 256) + b) / 4;

  /// Coolant temperature in °C: `A - 40`. Range −40–215 °C.
  static int coolantTemperatureCelsiusFrom(int a) => a - 40;

  /// Vehicle speed in km/h: `A`. Range 0–255 km/h.
  static int vehicleSpeedKmhFrom(int a) => a;

  /// Mass air flow in grams/second: `((A * 256) + B) / 100`.
  static double massAirFlowFrom(int a, int b) => ((a * 256) + b) / 100;

  /// Decodes a 4-byte "supported PIDs" bitmask (response to `0100`, `0120`…).
  ///
  /// Bit 7 of byte A maps to PID `base + 1`; bit 0 of byte D maps to
  /// PID `base + 32`.
  static Set<int> supportedPidsFrom(List<int> bitmask, {int base = 0x00}) {
    final pids = <int>{};
    final length = bitmask.length < 4 ? bitmask.length : 4;
    for (var byteIndex = 0; byteIndex < length; byteIndex++) {
      for (var bit = 0; bit < 8; bit++) {
        if ((bitmask[byteIndex] & (0x80 >> bit)) != 0) {
          pids.add(base + byteIndex * 8 + bit + 1);
        }
      }
    }
    return pids;
  }
}
