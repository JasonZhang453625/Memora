import 'dart:async';

import 'package:uuid/uuid.dart';

import 'account_vault.dart';

/// The profile, pending changes, remote versions and open conflicts live in
/// one Hive value. A crash must never leave a forgotten fact without its
/// deletion or publish a new fact before it is durable locally.
class MemorySyncState {
  static const boxName = 'long_term_memory_v1';
  static const collection = 'personal_memories';
  static const _uuid = Uuid();
  static String owner(String account) =>
      _uuid.v5(Namespace.url.value, 'memory:$account');
  static String item(String account, String key) =>
      _uuid.v5(Namespace.url.value, 'memora.fact:$account:$key');

  static final _changes = StreamController<String>.broadcast();
  static Stream<String> get changes => _changes.stream;
  static void notify(String account) => _changes.add(account);

  static Future<Map> read(AccountVault vault, String? account) async {
    if (account == null ||
        !identical(vault, AccountVault.current) ||
        !vault.permits(account)) {
      return const {};
    }
    if (!vault.isBoxOpen(boxName) && !await vault.boxExists(boxName)) {
      return const {};
    }
    final box = await vault.openBox<dynamic>(boxName);
    if (!identical(vault, AccountVault.current)) return const {};
    return box.get(owner(account)) as Map? ?? const {};
  }

  static Future<int> count(AccountVault vault, String? account) async {
    final record = await read(vault, account);
    return (record['syncPending'] as Map?)?.length ??
        (record['facts'] as Map?)?.length ??
        0;
  }

  static Map<String, dynamic> map(dynamic v) =>
      Map<String, dynamic>.from(v as Map? ?? const {});

  static void stage(
    Map<String, dynamic> pending,
    String id,
    String op,
    int cursor, [
    Map<String, dynamic>? data,
  ]) {
    pending[id] = {
      'itemId': id,
      'clientEventId': _uuid.v4(),
      'baseCursor': cursor.toString(),
      'op': op,
      'data': ?data,
    };
  }
}
