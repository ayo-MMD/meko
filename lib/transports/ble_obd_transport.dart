import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../core/constants.dart';
import '../core/error_reporter.dart';
import 'elm_stream_transport.dart';
import 'obd_transport.dart';

/// GATT "UART" endpoints through which a BLE ELM327 exposes its serial
/// interface.
class ElmGattProfile {
  const ElmGattProfile({
    required this.name,
    required this.serviceUuid,
    required this.notifyUuid,
    required this.writeUuid,
  });

  final String name;
  final String serviceUuid;
  final String notifyUuid;
  final String writeUuid;

  /// Vgate iCar Pro BLE 4.0 ("IOS-Vlink"): a single characteristic that
  /// supports both write and notify.
  static const vgateIcarPro = ElmGattProfile(
    name: 'Vgate iCar Pro (IOS-Vlink)',
    serviceUuid: 'e7810a71-73ae-499d-8c15-faa9aef0c3f2',
    notifyUuid: 'bef8d6c9-9c21-4c9e-b632-bd58c1009f9f',
    writeUuid: 'bef8d6c9-9c21-4c9e-b632-bd58c1009f9f',
  );

  /// Common ELM327 BLE clones: FFF0 service, FFF1 notify, FFF2 write.
  static const genericFff0 = ElmGattProfile(
    name: 'Generic ELM327 BLE (FFF0)',
    serviceUuid: 'fff0',
    notifyUuid: 'fff1',
    writeUuid: 'fff2',
  );

  /// HM-10 style UART: FFE0 service, FFE1 for both directions.
  static const hm10Ffe0 = ElmGattProfile(
    name: 'HM-10 style UART (FFE0)',
    serviceUuid: 'ffe0',
    notifyUuid: 'ffe1',
    writeUuid: 'ffe1',
  );

  /// Tried in order before falling back to auto-detection.
  static const List<ElmGattProfile> knownProfiles = [
    vgateIcarPro,
    genericFff0,
    hm10Ffe0,
  ];
}

/// [ObdTransport] over BLE GATT for the Vgate iCar Pro.
///
/// Takes a [BluetoothDevice] already discovered by `BluetoothService`
/// (which applies the `IOS-Vlink` / not-`android` filter). If the device is
/// not yet connected, [connect] connects it with the 15 s timeout and **no
/// `license:` argument** (SKILL.md §5). Pairing in OS settings is never
/// required.
///
/// The adapter replies in MTU-sized notifications (often 20 bytes); the
/// [ElmStreamTransport] base accumulates them until the `>` prompt.
///
/// Endpoint resolution: each [ElmGattProfile] in [profiles] is tried first;
/// if none match, the first vendor service exposing both a notify/indicate
/// and a write characteristic is used. The chosen endpoint is exposed as
/// [activeProfileName] for diagnostics.
class BleObdTransport extends ElmStreamTransport {
  BleObdTransport(
    this.device, {
    this.profiles = ElmGattProfile.knownProfiles,
    this.connectTimeout = AppConstants.bleConnectionTimeout,
    super.errorReporter,
    super.staleResponseGracePeriod,
  });

  final BluetoothDevice device;
  final List<ElmGattProfile> profiles;
  final Duration connectTimeout;

  /// ATT payload guaranteed by every BLE 4.x link (default MTU 23 − 3).
  static const int _minimumAttPayload = 20;

  /// GAP, GATT, Device Information and Battery: never the ELM UART.
  static final Set<Guid> _standardServices = {
    Guid('1800'),
    Guid('1801'),
    Guid('180a'),
    Guid('180f'),
  };

  BluetoothCharacteristic? _notifyCharacteristic;
  BluetoothCharacteristic? _writeCharacteristic;
  bool _writeWithoutResponse = false;
  StreamSubscription<List<int>>? _notifySubscription;
  StreamSubscription<BluetoothConnectionState>? _connectionSubscription;
  String? _activeProfileName;

  /// Name of the GATT profile in use, once connected.
  String? get activeProfileName => _activeProfileName;

  @override
  String get description {
    final name = device.platformName.isEmpty ? 'unnamed' : device.platformName;
    return 'BLE $name (${device.remoteId.str})';
  }

  @override
  Future<void> openChannel() async {
    if (!device.isConnected) {
      // SKILL.md §5: never pass `license:`; never rely on OS-level pairing.
      await device.connect(timeout: connectTimeout);
    }

    _connectionSubscription = device.connectionState.listen((state) {
      if (state == BluetoothConnectionState.disconnected) {
        handleChannelClosed('BLE link to ${device.remoteId.str} dropped');
      }
    });

    final services = await device.discoverServices();
    final endpoint = _resolveEndpoint(services);
    if (endpoint == null) {
      throw ObdConnectionException(
        description,
        'No ELM327 UART characteristics found. Discovered services: '
        '${services.map((s) => s.serviceUuid.str).join(', ')}',
      );
    }

    final writeProps = endpoint.write.properties;
    _writeWithoutResponse =
        !writeProps.write && writeProps.writeWithoutResponse;
    _notifyCharacteristic = endpoint.notify;
    _writeCharacteristic = endpoint.write;
    _activeProfileName = endpoint.profileName;

    _notifySubscription = endpoint.notify.onValueReceived.listen(
      handleIncomingBytes,
      onError: (Object error) => handleChannelClosed(error),
    );
    await endpoint.notify.setNotifyValue(true);
  }

  @override
  Future<void> writeBytes(Uint8List bytes) async {
    final characteristic = _writeCharacteristic;
    if (characteristic == null || !device.isConnected) {
      throw ObdDisconnectedException(
        description,
        reason: 'GATT write characteristic unavailable',
      );
    }
    final chunkSize = math.max(_minimumAttPayload, device.mtuNow - 3);
    for (var offset = 0; offset < bytes.length; offset += chunkSize) {
      final end = math.min(offset + chunkSize, bytes.length);
      await characteristic.write(
        bytes.sublist(offset, end),
        withoutResponse: _writeWithoutResponse,
      );
    }
  }

  @override
  Future<void> closeChannel() async {
    final connectionSubscription = _connectionSubscription;
    final notifySubscription = _notifySubscription;
    final notifyCharacteristic = _notifyCharacteristic;
    _connectionSubscription = null;
    _notifySubscription = null;
    _notifyCharacteristic = null;
    _writeCharacteristic = null;
    _activeProfileName = null;

    // Cancel first so our own disconnect is not reported as a link drop.
    await connectionSubscription?.cancel();
    await notifySubscription?.cancel();

    if (notifyCharacteristic != null && device.isConnected) {
      try {
        await notifyCharacteristic.setNotifyValue(false);
      } catch (e) {
        reportInBackground(
          errorReporter,
          'BleObdTransport.closeChannel',
          'Disabling notifications on $description failed: $e',
        );
      }
    }
    if (device.isConnected) await device.disconnect();
  }

  _GattEndpoint? _resolveEndpoint(List<BluetoothService> services) {
    for (final profile in profiles) {
      final serviceUuid = Guid(profile.serviceUuid);
      for (final service in services) {
        if (service.serviceUuid != serviceUuid) continue;
        final notify = _characteristic(
          service,
          Guid(profile.notifyUuid),
          (p) => p.notify || p.indicate,
        );
        final write = _characteristic(
          service,
          Guid(profile.writeUuid),
          (p) => p.write || p.writeWithoutResponse,
        );
        if (notify != null && write != null) {
          return _GattEndpoint(profile.name, notify, write);
        }
      }
    }

    for (final service in services) {
      if (_standardServices.contains(service.serviceUuid)) continue;
      final notify = service.characteristics
          .where((c) => c.properties.notify || c.properties.indicate)
          .firstOrNull;
      final write = service.characteristics
          .where((c) => c.properties.write || c.properties.writeWithoutResponse)
          .firstOrNull;
      if (notify != null && write != null) {
        return _GattEndpoint(
          'Auto-detected (${service.serviceUuid.str})',
          notify,
          write,
        );
      }
    }
    return null;
  }

  static BluetoothCharacteristic? _characteristic(
    BluetoothService service,
    Guid uuid,
    bool Function(CharacteristicProperties properties) capable,
  ) => service.characteristics
      .where((c) => c.characteristicUuid == uuid && capable(c.properties))
      .firstOrNull;
}

class _GattEndpoint {
  const _GattEndpoint(this.profileName, this.notify, this.write);

  final String profileName;
  final BluetoothCharacteristic notify;
  final BluetoothCharacteristic write;
}
