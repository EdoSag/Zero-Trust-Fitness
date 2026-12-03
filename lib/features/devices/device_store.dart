import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// What a remembered device is used for.
enum DeviceKind {
  heartRate,

  /// A scale with the standard Weight Scale / Body Composition profiles.
  scale,

  /// A scale that broadcasts its weighings the "OKOK" way.
  okokScale;

  bool get isScale => this == scale || this == okokScale;
}

/// A Bluetooth device the person added on the Devices page.
@immutable
class SavedDevice {
  const SavedDevice({required this.id, required this.name, required this.kind});

  /// The address the phone knows the device by.
  final String id;
  final String name;
  final DeviceKind kind;

  Map<String, Object?> toJson() => {'id': id, 'name': name, 'kind': kind.name};

  static SavedDevice? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    final kind = DeviceKind.values
        .where((k) => k.name == json['kind'])
        .firstOrNull;
    if (id is! String || id.isEmpty || kind == null) return null;
    return SavedDevice(id: id, name: '${json['name'] ?? ''}', kind: kind);
  }

  @override
  bool operator ==(Object other) =>
      other is SavedDevice &&
      other.id == id &&
      other.name == name &&
      other.kind == kind;

  @override
  int get hashCode => Object.hash(id, name, kind);
}

/// The remembered devices. Kept on this phone only (a Bluetooth address
/// means nothing on another phone), outside the synced vault.
class DeviceStore {
  const DeviceStore();

  static const _key = 'bluetooth_devices';

  Future<List<SavedDevice>> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null) return const [];
    try {
      final list = jsonDecode(raw);
      if (list is! List) return const [];
      return [
        for (final e in list)
          if (SavedDevice.fromJson(e) case final d?) d,
      ];
    } catch (_) {
      return const [];
    }
  }

  Future<void> _save(List<SavedDevice> devices) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        _key, jsonEncode([for (final d in devices) d.toJson()]));
  }

  /// Adds [device], replacing one with the same address.
  Future<List<SavedDevice>> add(SavedDevice device) async {
    final next = [
      for (final d in await load())
        if (d.id != device.id) d,
      device,
    ];
    await _save(next);
    return next;
  }

  Future<List<SavedDevice>> remove(String id) async {
    final next = [
      for (final d in await load())
        if (d.id != id) d,
    ];
    await _save(next);
    return next;
  }
}
