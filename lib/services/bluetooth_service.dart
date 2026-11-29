import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:permission_handler/permission_handler.dart';

import '../core/constants.dart';
import '../core/error_reporter.dart';
import 'error_log_service.dart';

/// BLE service for connecting to the Vgate iCar Pro OBD2 adapter.
///
/// Implements all constraints from SKILL.md §5:
/// - Dual-mode filtering (only BLE "IOS-Vlink", never Classic "Android-Vlink")
/// - Case-insensitive name matching
/// - Runtime permission requests with 1000ms OS buffer delay
/// - Scan timeout of 10s, connection timeout of 15s
/// - NEVER passes `license:` to `.connect()`
/// - Devices must NOT be pre-paired in OS settings
///
/// Every failure is printed and logged to Supabase `error_logs` without
/// awaiting the network insert, so an offline device never delays the
/// handshake page's "Connection Failed" dialog.
class BluetoothService {
  BluetoothService._();

  /// The currently connected Vgate device, if any.
  static BluetoothDevice? _connectedDevice;

  /// Public accessor for the connected device.
  static BluetoothDevice? get connectedDevice => _connectedDevice;

  /// Silent error sink (print + `error_logs`). Replaceable in tests.
  @visibleForTesting
  static ErrorReporter errorReporter = ErrorLogService.log;

  /// How long to wait for the radio to report `on`. iOS reports `unknown`
  /// until CoreBluetooth has initialised.
  static const Duration adapterReadyTimeout = Duration(seconds: 3);

  /// Safety margin past the scan timeout in case the platform never reports
  /// that scanning stopped.
  static const Duration _scanEndGrace = Duration(seconds: 2);

  // ---------------------------------------------------------------------------
  // Permissions
  // ---------------------------------------------------------------------------

  /// Request all BLE-related runtime permissions.
  ///
  /// On Android, requests Bluetooth Scan, Connect, and Location.
  /// Returns `true` if all required permissions are granted.
  static Future<bool> requestPermissions() async {
    try {
      if (Platform.isAndroid) {
        final statuses = await [
          Permission.bluetoothScan,
          Permission.bluetoothConnect,
          Permission.locationWhenInUse,
        ].request();

        return statuses.values.every((s) => s.isGranted || s.isLimited);
      }

      // iOS handles BLE permissions via Info.plist
      // (NSBluetoothAlwaysUsageDescription); no runtime request needed.
      return true;
    } catch (e) {
      _report('requestPermissions', e);
      return false;
    }
  }

  // ---------------------------------------------------------------------------
  // Connection Flow (SKILL.md §5 + §6)
  // ---------------------------------------------------------------------------

  /// Execute the full Vgate adapter handshake.
  ///
  /// 1. Request permissions
  /// 2. Wait 1000ms OS buffer delay
  /// 3. Wait for the Bluetooth radio to be on
  /// 4. Scan (10s) for a BLE device matching the Vgate filter, stopping as
  ///    soon as one is found
  /// 5. Connect with 15s timeout
  ///
  /// Returns `true` (`btSuccess`) if connection succeeds, `false` otherwise.
  /// Always completes: when no adapter is found the method returns `false`
  /// once the scan timeout elapses.
  ///
  /// The duration parameters exist for tests; production callers use the
  /// defaults mandated by SKILL.md §5.
  static Future<bool> connectToVgateAdapter({
    Duration permissionBufferDelay = AppConstants.blePermissionBufferDelay,
    Duration scanTimeout = AppConstants.bleScanTimeout,
    Duration adapterReadyTimeout = BluetoothService.adapterReadyTimeout,
  }) async {
    StreamSubscription<List<ScanResult>>? scanSubscription;
    try {
      // Step 1: Runtime permissions
      final permissionsGranted = await requestPermissions();
      if (!permissionsGranted) return false;

      // Step 2: OS Buffer Delay (SKILL.md §5)
      await Future<void>.delayed(permissionBufferDelay);

      // Step 3: Radio must be on before scanning
      if (!await _waitForAdapterOn(adapterReadyTimeout)) {
        _report(
          'connectToVgateAdapter',
          'Bluetooth adapter not ready '
              '(state: ${FlutterBluePlus.adapterStateNow.name})',
        );
        return false;
      }

      // Step 4: Scan for the Vgate BLE adapter.
      //
      // `FlutterBluePlus.scanResults` never closes, so iterating it with
      // `await for` hangs forever when no adapter matches. Instead, listen
      // for a match and race it against the end of the scan.
      BluetoothDevice? targetDevice;
      final matchFound = Completer<void>();
      matchFound.future.ignore(); // errors are surfaced via Future.any below

      scanSubscription = FlutterBluePlus.onScanResults.listen(
        (results) {
          if (targetDevice != null) return;
          for (final r in results) {
            if (_isVgateBleAdapter(r)) {
              targetDevice = r.device;
              if (!matchFound.isCompleted) matchFound.complete();
              return;
            }
          }
        },
        onError: (Object error) {
          if (!matchFound.isCompleted) matchFound.completeError(error);
        },
      );

      await FlutterBluePlus.startScan(timeout: scanTimeout);

      // `isScanning` replays its latest value, so subscribe only after
      // startScan has set it to `true`.
      final scanEnded = FlutterBluePlus.isScanning
          .where((scanning) => !scanning)
          .first;

      await Future.any<void>([
        matchFound.future,
        scanEnded.then((_) {}),
      ]).timeout(scanTimeout + _scanEndGrace, onTimeout: () {});

      if (FlutterBluePlus.isScanningNow) await FlutterBluePlus.stopScan();

      final device = targetDevice;
      if (device == null) {
        _report(
          'connectToVgateAdapter',
          'No Vgate BLE adapter (IOS-Vlink) found within '
              '${scanTimeout.inSeconds}s scan',
        );
        return false;
      }

      // Step 5: Connect — NEVER pass `license:` (SKILL.md §5)
      await device.connect(timeout: AppConstants.bleConnectionTimeout);

      _connectedDevice = device;
      return true;
    } catch (e) {
      _report('connectToVgateAdapter', e);
      return false;
    } finally {
      await scanSubscription?.cancel();
      if (FlutterBluePlus.isScanningNow) {
        try {
          await FlutterBluePlus.stopScan();
        } catch (e) {
          _report('connectToVgateAdapter.stopScan', e);
        }
      }
    }
  }

  /// Disconnect from the current device, if connected.
  static Future<void> disconnect() async {
    try {
      await _connectedDevice?.disconnect();
      _connectedDevice = null;
    } catch (e) {
      _report('disconnect', e);
    }
  }

  // ---------------------------------------------------------------------------
  // Internals
  // ---------------------------------------------------------------------------

  /// Case-insensitive filtering (SKILL.md §5): target the BLE endpoint
  /// (`IOS-Vlink` / `vgate`) and strictly ignore the Classic Bluetooth
  /// `Android-Vlink` endpoint.
  static bool _isVgateBleAdapter(ScanResult r) {
    final String name = r.device.platformName.toLowerCase();
    final String advName = r.advertisementData.advName.toLowerCase();

    return (name.contains('vgate') ||
            advName.contains('vgate') ||
            name.contains('ios-vlink') ||
            advName.contains('ios-vlink')) &&
        !name.contains('android') &&
        !advName.contains('android');
  }

  static Future<bool> _waitForAdapterOn(Duration timeout) async {
    try {
      await FlutterBluePlus.adapterState
          .where((state) => state == BluetoothAdapterState.on)
          .first
          .timeout(timeout);
      return true;
    } on TimeoutException {
      return false; // reported by the caller with the current state
    }
  }

  static void _report(String operation, Object error) =>
      reportInBackground(errorReporter, 'BluetoothService.$operation', error);
}
