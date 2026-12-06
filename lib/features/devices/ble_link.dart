import 'dart:async';
import 'dart:typed_data';

import 'package:universal_ble/universal_ble.dart';

/// Whether Bluetooth can be used right now.
enum BleReadiness { ready, off, denied, unsupported }

/// A device seen while scanning.
class BleSighting {
  const BleSighting({
    required this.id,
    required this.name,
    this.rssi,
    this.services = const [],
    this.manufacturerData = const {},
    this.serviceData = const {},
  });

  final String id;
  final String name;
  final int? rssi;

  /// Advertised service UUIDs (full form, lower case).
  final List<String> services;

  /// Company id -> payload.
  final Map<int, Uint8List> manufacturerData;
  final Map<String, Uint8List> serviceData;
}

/// The Bluetooth calls the app makes, so tests can stand in for the radio.
abstract class BleLink {
  /// Checks Bluetooth is on and allowed. With [ask], shows the system
  /// permission prompt when needed.
  Future<BleReadiness> readiness({bool ask = false});

  /// Devices in range advertising any of [services] (all devices when
  /// empty). Scanning runs while the stream is listened to.
  Stream<BleSighting> scan({List<String> services = const []});

  Future<void> connect(String id);
  Future<void> disconnect(String id);

  /// True/false as the device connects and drops.
  Stream<bool> connection(String id);

  /// The services of a connected device (full form, lower case).
  Future<Set<String>> services(String id);

  /// Turns notifications on (indications with [indicate]) and gives the
  /// values as they arrive.
  Future<Stream<List<int>>> subscribe(
    String id,
    String service,
    String characteristic, {
    bool indicate = false,
  });

  Future<List<int>> read(String id, String service, String characteristic);
}

/// [BleLink] over the `universal_ble` plugin.
class UniversalBleLink implements BleLink {
  const UniversalBleLink();

  @override
  Future<BleReadiness> readiness({bool ask = false}) async {
    try {
      if (!await UniversalBle.hasPermissions()) {
        if (!ask) return BleReadiness.denied;
        await UniversalBle.requestPermissions();
        if (!await UniversalBle.hasPermissions()) return BleReadiness.denied;
      }
      final state = await UniversalBle.getBluetoothAvailabilityState();
      return switch (state) {
        AvailabilityState.poweredOn => BleReadiness.ready,
        AvailabilityState.unsupported => BleReadiness.unsupported,
        AvailabilityState.unauthorized => BleReadiness.denied,
        _ => BleReadiness.off,
      };
    } catch (_) {
      // The plugin throws when the prompt is refused, and on platforms
      // without Bluetooth.
      return ask ? BleReadiness.denied : BleReadiness.unsupported;
    }
  }

  @override
  Stream<BleSighting> scan({List<String> services = const []}) {
    late StreamController<BleSighting> out;
    StreamSubscription<BleDevice>? sub;
    out = StreamController<BleSighting>(
      onListen: () async {
        sub = UniversalBle.scanStream.listen((d) {
          out.add(BleSighting(
            id: d.deviceId,
            name: d.name ?? '',
            rssi: d.rssi,
            services: [for (final s in d.services) s.toLowerCase()],
            manufacturerData: {
              for (final m in d.manufacturerDataList) m.companyId: m.payload,
            },
            serviceData: d.serviceData,
          ));
        });
        try {
          await UniversalBle.startScan(
            scanFilter: ScanFilter(withServices: services),
          );
        } catch (e, st) {
          if (!out.isClosed) out.addError(e, st);
        }
      },
      onCancel: () async {
        await sub?.cancel();
        try {
          await UniversalBle.stopScan();
        } catch (_) {}
      },
    );
    return out.stream;
  }

  @override
  Future<void> connect(String id) =>
      UniversalBle.connect(id, timeout: const Duration(seconds: 20));

  @override
  Future<void> disconnect(String id) => UniversalBle.disconnect(id);

  @override
  Stream<bool> connection(String id) => UniversalBle.connectionStream(id);

  @override
  Future<Set<String>> services(String id) async => {
        for (final s in await UniversalBle.discoverServices(id))
          s.uuid.toLowerCase(),
      };

  @override
  Future<Stream<List<int>>> subscribe(
    String id,
    String service,
    String characteristic, {
    bool indicate = false,
  }) async {
    final values = UniversalBle.characteristicValueStream(id, characteristic);
    if (indicate) {
      await UniversalBle.subscribeIndications(id, service, characteristic);
    } else {
      await UniversalBle.subscribeNotifications(id, service, characteristic);
    }
    return values;
  }

  @override
  Future<List<int>> read(String id, String service, String characteristic) =>
      UniversalBle.read(id, service, characteristic);
}
