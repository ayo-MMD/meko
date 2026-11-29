/// Byte/string links to ELM327-compatible OBD-II adapters.
///
/// [ObdTransport] is deliberately ignorant of OBD-II semantics so the same
/// `ObdService` runs over BLE (production) and TCP (`ELM327-emulator`).
library;

export 'ble_obd_transport.dart';
export 'elm_stream_transport.dart';
export 'obd_transport.dart';
export 'tcp_obd_transport.dart';
