import 'dart:async';

import 'package:flutter_blue_plus/flutter_blue_plus.dart' show FlutterBluePlus;
import 'package:flutter_blue_plus_platform_interface/flutter_blue_plus_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meko/services/bluetooth_service.dart';

/// In-memory BLE radio standing in for the native flutter_blue_plus plugin,
/// so the real `FlutterBluePlus` scan/connect logic runs in unit tests.
final class FakeBlePlatform extends FlutterBluePlusPlatform {
  final _adapterStates = StreamController<BmBluetoothAdapterState>.broadcast();
  final _scanResponses = StreamController<BmScanResponse>.broadcast();
  final _connectionStates =
      StreamController<BmConnectionStateResponse>.broadcast();

  BmAdapterStateEnum adapterState = BmAdapterStateEnum.on;

  /// Advertisements delivered shortly after each `startScan`.
  List<BmScanAdvertisement> advertisements = [];
  bool connectSucceeds = true;
  final List<String> connectRequests = [];
  int startScanCalls = 0;

  void setAdapterState(BmAdapterStateEnum state) {
    adapterState = state;
    _adapterStates.add(BmBluetoothAdapterState(adapterState: state));
  }

  @override
  Stream<BmBluetoothAdapterState> get onAdapterStateChanged =>
      _adapterStates.stream;

  @override
  Stream<BmScanResponse> get onScanResponse => _scanResponses.stream;

  @override
  Stream<BmConnectionStateResponse> get onConnectionStateChanged =>
      _connectionStates.stream;

  @override
  Future<BmBluetoothAdapterState> getAdapterState(
    BmBluetoothAdapterStateRequest request,
  ) async => BmBluetoothAdapterState(adapterState: adapterState);

  @override
  Future<bool> startScan(BmScanSettings request) async {
    startScanCalls++;
    final ads = List.of(advertisements);
    if (ads.isNotEmpty) {
      Timer(const Duration(milliseconds: 20), () {
        _scanResponses.add(
          BmScanResponse(
            advertisements: ads,
            success: true,
            errorCode: 0,
            errorString: '',
          ),
        );
      });
    }
    return true;
  }

  @override
  Future<bool> stopScan(BmStopScanRequest request) async => true;

  @override
  Future<bool> connect(BmConnectRequest request) async {
    connectRequests.add(request.remoteId.str);
    final ok = connectSucceeds;
    Timer(const Duration(milliseconds: 5), () {
      _connectionStates.add(
        BmConnectionStateResponse(
          remoteId: request.remoteId,
          connectionState: ok
              ? BmConnectionStateEnum.connected
              : BmConnectionStateEnum.disconnected,
          disconnectReasonCode: ok ? null : 133,
          disconnectReasonString: ok ? null : 'GATT_ERROR',
        ),
      );
    });
    return true;
  }

  @override
  Future<bool> disconnect(BmDisconnectRequest request) async {
    Timer(Duration.zero, () {
      _connectionStates.add(
        BmConnectionStateResponse(
          remoteId: request.remoteId,
          connectionState: BmConnectionStateEnum.disconnected,
          disconnectReasonCode: null,
          disconnectReasonString: null,
        ),
      );
    });
    return true;
  }
}

BmScanAdvertisement advertisement(
  String id, {
  String? platformName,
  String? advName,
}) => BmScanAdvertisement(
  remoteId: DeviceIdentifier(id),
  platformName: platformName,
  advName: advName,
  connectable: true,
  txPowerLevel: null,
  appearance: null,
  manufacturerData: const {},
  serviceData: const {},
  serviceUuids: const [],
  rssi: -60,
);

void main() {
  final fake = FakeBlePlatform();
  final logs = <String>[];

  /// Test-speed timings; production defaults are 1000 ms / 10 s / 3 s.
  Future<bool> connect({
    Duration scanTimeout = const Duration(milliseconds: 300),
  }) =>
      BluetoothService.connectToVgateAdapter(
        permissionBufferDelay: Duration.zero,
        scanTimeout: scanTimeout,
        adapterReadyTimeout: const Duration(milliseconds: 200),
      ).timeout(
        const Duration(seconds: 5),
        onTimeout: () => fail('connectToVgateAdapter() hung'),
      );

  setUpAll(() {
    FlutterBluePlusPlatform.instance = fake;
    BluetoothService.errorReporter = (context, error) async =>
        logs.add('$context: $error');
  });

  setUp(() async {
    logs.clear();
    fake
      ..advertisements = []
      ..connectSucceeds = true
      ..connectRequests.clear()
      ..setAdapterState(BmAdapterStateEnum.on);
    await pumpEventQueue();
  });

  tearDown(BluetoothService.disconnect);

  test(
    'returns false instead of hanging when no Vgate adapter advertises',
    () async {
      fake.advertisements = [advertisement('11', platformName: 'JBL Flip 5')];

      expect(await connect(), isFalse);
      expect(fake.connectRequests, isEmpty);
      expect(FlutterBluePlus.isScanningNow, isFalse);
      expect(logs.single, contains('No Vgate BLE adapter (IOS-Vlink) found'));
    },
  );

  test(
    'connects to IOS-Vlink, ignores Classic Android-Vlink, stops scan early',
    () async {
      fake.advertisements = [
        advertisement('AA:AA', platformName: 'Android-Vlink'),
        advertisement('BB:BB', platformName: 'IOS-Vlink'),
      ];

      final stopwatch = Stopwatch()..start();
      expect(await connect(scanTimeout: const Duration(seconds: 4)), isTrue);

      expect(
        stopwatch.elapsed,
        lessThan(const Duration(seconds: 2)),
        reason: 'scan must stop as soon as the adapter is found',
      );
      expect(fake.connectRequests, ['BB:BB']);
      expect(BluetoothService.connectedDevice?.remoteId.str, 'BB:BB');
      expect(FlutterBluePlus.isScanningNow, isFalse);
      expect(logs, isEmpty);
    },
  );

  test('matches case-insensitively on the advertised name', () async {
    fake.advertisements = [
      advertisement('CC:CC', platformName: '', advName: 'VGATE iCar Pro'),
    ];
    expect(await connect(), isTrue);
    expect(fake.connectRequests, ['CC:CC']);
  });

  test('never connects to a name containing "android"', () async {
    fake.advertisements = [
      advertisement('DD:DD', platformName: 'vgate-ANDROID-vlink'),
    ];
    expect(await connect(), isFalse);
    expect(fake.connectRequests, isEmpty);
  });

  test('returns false without scanning when Bluetooth is off', () async {
    fake.setAdapterState(BmAdapterStateEnum.off);
    await pumpEventQueue();
    final scansBefore = fake.startScanCalls;

    expect(await connect(), isFalse);
    expect(fake.startScanCalls, scansBefore);
    expect(logs.single, contains('Bluetooth adapter not ready (state: off)'));
  });

  test('connection failure returns false and is logged', () async {
    fake
      ..advertisements = [advertisement('EE:EE', platformName: 'IOS-Vlink')]
      ..connectSucceeds = false;

    expect(await connect(), isFalse);
    expect(BluetoothService.connectedDevice, isNull);
    expect(
      logs.single,
      allOf(
        contains('BluetoothService.connectToVgateAdapter'),
        contains('GATT_ERROR'),
      ),
    );
  });
}
