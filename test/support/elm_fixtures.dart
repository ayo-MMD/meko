/// Shared ELM327 fixtures for OBD unit and widget tests.
library;

/// Raw output of a healthy CAN vehicle exactly as an ELM327 prints it:
/// echo before ATE0 takes effect, `SEARCHING...`, trailing spaces, and an
/// ISO-TP multi-frame Mode 03 reply (6 stored codes) with a DTC-count byte.
Map<String, Object> healthyCar() => {
  'ATZ': 'ATZ\r\r\rELM327 v1.5\r\r',
  'ATE0': 'ATE0\rOK\r\r',
  'ATL0': 'OK\r\r',
  'ATSP0': 'OK\r\r',
  '0100': 'SEARCHING...\r41 00 BE 3F A8 13 \r\r',
  '03':
      '00E\r'
      '0: 43 06 01 43 01 96 \r'
      '1: 02 34 02 CD 03 57 0A \r'
      '2: 24 00 00 00 00 00 00 \r\r',
  '07': '47 01 03 00 \r\r',
  '010C': '41 0C 1A F8 \r\r',
  '0105': '41 05 7B \r\r',
  // Parked: 0 km/h, idle air flow 5.00 g/s (live fuel-economy polling).
  '010D': '41 0D 00 \r\r',
  '0110': '41 10 01 F4 \r\r',
  '0902':
      '014\r'
      '0: 49 02 01 57 50 30 \r'
      '1: 5A 5A 5A 39 39 5A 54 \r'
      '2: 53 33 39 30 30 30 30 \r\r',
};

const List<String> fullSequence = [
  'ATZ', 'ATE0', 'ATL0', 'ATSP0', '0100', '03', '07', '010C', '0105', //
];

/// VIN encoded in [healthyCar]'s `0902` reply.
const String healthyCarVin = 'WP0ZZZ99ZTS390000';

const List<String> healthyStoredCodes = [
  'P0143', 'P0196', 'P0234', 'P02CD', 'P0357', 'P0A24', //
];
