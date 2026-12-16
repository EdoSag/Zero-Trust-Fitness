import 'package:zero_trust_core/zero_trust_core.dart';
import 'package:zerotrust_fitness/core/storage/fitness_vault.dart';

/// Writes straight to [store], the way the sync engine's save does.
class StoreWriter implements FitnessItemWriter {
  StoreWriter(this.store);
  final LocalItemStore store;
  var _t = DateTime.utc(2026, 11, 1);
  final saved = <String>[];

  DateTime _next() => _t = _t.add(const Duration(seconds: 1));

  @override
  Future<void> save(String itemId, Map<String, Object?> json) async {
    saved.add(itemId);
    await store.put(
        LocalItem(itemId: itemId, updatedAt: _next(), json: json, dirty: true));
  }

  @override
  Future<void> delete(String itemId) => store.put(LocalItem(
      itemId: itemId, updatedAt: _next(), deleted: true, dirty: true));
}

FitnessVault testVault({LocalItemStore? store, List<int>? idKey}) {
  final s = store ?? InMemoryItemStore();
  return FitnessVault(
    store: s,
    writer: StoreWriter(s),
    idKey: idKey ?? List<int>.filled(32, 7),
  );
}

class MemoryLedger implements LegacyImportLedger {
  final Set<String> done = {};
  @override
  Future<bool> legacyImportDone(String source) async => done.contains(source);
  @override
  Future<void> markLegacyImportDone(String source) async => done.add(source);
}
