import 'package:hive/hive.dart';
import 'package:uuid/uuid.dart';
import '../models/chat_message_record.dart';

/// A storage handle is captured when a repository is created, before its
/// first await. A late sync response must still target the original vault.
class AccountVault {
  final String? accountId;
  final String directory;
  const AccountVault._(this.accountId, this.directory);

  // Unscoped repositories also support existing standalone Hive tools/tests.
  static const _standalone = AccountVault._(null, '');
  static AccountVault _current = _standalone;
  static AccountVault get current => _current;
  // Selected guest vaults cannot be claimed by a signed-in sync job.
  bool permits(String id) => identical(this, _standalone) || accountId == id;

  static String _slot(String? id) => id == null
      ? 'guest'
      : const Uuid().v5(Namespace.url.value, 'memora-vault:$id');

  /// Decide who owns the pre-isolation boxes once. Reuse them in place:
  /// copying a live Hive store can lose unsent writes or duplicate records.
  static Future<AccountVault> select(String? accountId) async {
    if (accountId != null && accountId.trim().isEmpty) {
      throw const FormatException('Missing account identity');
    }
    final directory = await Hive.openBox<String>('vault_directory_v1');
    var original = directory.get('original');
    if (original == null) {
      final state = await Hive.openBox<dynamic>('sync_state');
      final owner =
          state.get('local_vault_owner') ?? state.get('legacy_state_owner');
      if (owner != null && (owner is! String || owner.trim().isEmpty)) {
        throw const FormatException('Invalid legacy vault owner');
      }
      final owners = <String>{};
      if (owner == null) {
        for (final key in state.keys.whereType<String>()) {
          if (key.startsWith('server_cursor:') ||
              key.startsWith('initialized:')) {
            owners.add(key.substring(key.indexOf(':') + 1));
          }
        }
      }
      if (owner == null && await Hive.boxExists('sync_outbox')) {
        final queue = await Hive.openBox<dynamic>('sync_outbox');
        for (final entry in queue.values) {
          if (entry is Map && entry['accountId'] is String) {
            owners.add(entry['accountId'] as String);
          }
        }
      }
      if (owner == null && await Hive.boxExists('chat_messages')) {
        if (!Hive.isAdapterRegistered(ChatMessageRecord.typeId)) {
          Hive.registerAdapter(ChatMessageRecordAdapter());
        }
        final chats = await Hive.openBox<ChatMessageRecord>('chat_messages');
        for (final message in chats.values) {
          final id = message.aiRunOwnerUserId;
          if (id != null && id.isNotEmpty) owners.add(id);
        }
      }
      owners.remove('');
      original = owner is String
          ? _slot(owner)
          : owners.length > 1
          ? 'unassigned'
          : _slot(owners.firstOrNull ?? accountId);
      await directory.put('original', original);
    }
    final slot = _slot(accountId);
    return _current = AccountVault._(accountId, original == slot ? '' : slot);
  }

  String name(String box) => directory.isEmpty ? box : 'v_${directory}_$box';
  Future<Box<T>> openBox<T>(String box) => Hive.openBox<T>(name(box));
  Future<bool> boxExists(String box) => Hive.boxExists(name(box));
  bool isBoxOpen(String box) => Hive.isBoxOpen(name(box));
}
