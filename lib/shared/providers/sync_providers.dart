import '../../data/services/account_vault.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/models/filter_group.dart';
import '../../data/models/folder.dart';
import '../../data/models/settings.dart';
import '../../data/services/auth_service.dart';
import '../../data/services/chat_sync.dart';
import '../../data/services/sync_apply_service.dart';
import '../../data/services/sync_conflict_service.dart';
import '../../data/services/sync_conflict_resolver.dart';
import '../../data/services/sync_mutation_service.dart';
import '../../data/services/sync_outbox_service.dart';
import '../../data/services/sync_payload_policy.dart';
import '../../data/services/sync_protocol.dart';
import '../../data/services/sync_service.dart';
import '../../data/services/sync_shadow_service.dart';
import '../../data/services/sync_state_service.dart';
import 'article_providers.dart';
import 'auth_provider.dart';
import 'chat_providers.dart';
import 'filter_providers.dart';
import 'folder_providers.dart';
import 'settings_providers.dart';

final syncOutboxProvider = Provider<SyncOutboxService>((ref) {
  return SyncOutboxService();
});

final syncStateProvider = Provider<SyncStateService>((ref) {
  return SyncStateService();
});

final syncShadowProvider = Provider<SyncShadowService>((ref) {
  return SyncShadowService();
});

final syncConflictProvider = Provider<SyncConflictService>((ref) {
  return SyncConflictService();
});

final syncMutationProvider = Provider<SyncMutationService>((ref) {
  return SyncMutationService(
    outbox: ref.watch(syncOutboxProvider),
    shadow: ref.watch(syncShadowProvider),
  );
});

final syncConflictResolverProvider = Provider<SyncConflictResolver>((ref) {
  return SyncConflictResolver(
    applier: ref.watch(syncApplyProvider),
    conflicts: ref.watch(syncConflictProvider),
    mutations: ref.watch(syncMutationProvider),
    outbox: ref.watch(syncOutboxProvider),
  );
});

final syncApplyProvider = Provider<SyncApplyService>((ref) {
  return SyncApplyService(
    outbox: ref.watch(syncOutboxProvider),
    shadow: ref.watch(syncShadowProvider),
    conflicts: ref.watch(syncConflictProvider),
  );
});

final syncServiceProvider = Provider<SyncService>((ref) {
  return SyncService(
    outbox: ref.watch(syncOutboxProvider),
    state: ref.watch(syncStateProvider),
    applier: ref.watch(syncApplyProvider),
    shadow: ref.watch(syncShadowProvider),
    conflicts: ref.watch(syncConflictProvider),
  );
});

final _syncCoordinatorProvider = Provider<_SyncCoordinator>((ref) {
  return _SyncCoordinator();
});

final syncNowProvider = FutureProvider.autoDispose<SyncResult?>((ref) async {
  // Manual and automatic callers read the future without subscribing.
  final keepAlive = ref.keepAlive();
  try {
    return await _syncNow(ref);
  } finally {
    keepAlive.close();
  }
});

Future<SyncResult?> _syncNow(Ref ref) async {
  final session = ref.read(currentSessionProvider);
  if (session == null) return null;
  final coordinator = ref.watch(_syncCoordinatorProvider);

  Future<SyncResult> run(AuthSession current) {
    if (session.user.id != current.user.id ||
        session.device.id != current.device.id ||
        current.user.id != current.device.userId) {
      throw const SyncAccountMismatchException();
    }
    return coordinator.run(current, () => _runAccountSync(ref, current));
  }

  SyncResult result;
  try {
    result = await run(session);
  } on SyncApiException catch (error) {
    if (error.statusCode != 401) rethrow;
    final refreshed = await ref.read(authControllerProvider.notifier).refresh();
    if (refreshed == null) rethrow;
    result = await run(refreshed);
  }
  if (ref.read(currentSessionProvider)?.user.id != session.user.id) {
    throw const SyncAccountMismatchException();
  }
  if (ref.exists(syncConflictsProvider)) {
    ref.invalidate(syncConflictsProvider);
  }
  final changed = result.appliedCollections;
  if (changed.isNotEmpty) {
    // Hive already contains the changes. Preserve the notifier used by
    // in-flight processing and its serialized local writes.
    if (changed.contains(SyncCollections.articles) &&
        ref.exists(articlesProvider)) {
      ref.read(articlesProvider.notifier).refresh();
    }
    if ((changed.contains(SyncCollections.chatThreads) ||
            changed.contains(SyncCollections.chatMessages)) &&
        ref.exists(chatSessionsProvider)) {
      await ref.read(chatSessionsProvider.notifier).refreshAfterSync();
    }
    if (changed.contains(SyncCollections.folders)) {
      ref.invalidate(foldersProvider);
    }
    if (changed.contains(SyncCollections.filterGroups)) {
      ref.invalidate(filterGroupsProvider);
    }
    if (changed.contains(SyncCollections.appSettings)) {
      if (ref.exists(settingsProvider)) {
        await ref.read(settingsProvider.notifier).refresh();
      } else {
        ref.invalidate(settingsProvider);
      }
    }
  }
  if (ref.exists(authControllerProvider)) {
    await ref
        .read(authControllerProvider.notifier)
        .refreshProfile()
        .timeout(const Duration(seconds: 5), onTimeout: () {});
  }
  return result;
}

final syncOutboxCountProvider = StreamProvider<int>((ref) async* {
  final accountId = ref.watch(currentSessionProvider)?.user.id;
  if (accountId == null) {
    yield 0;
    return;
  }
  yield* ref
      .watch(syncOutboxProvider)
      .watchCount(accountId: accountId, readyOnly: true)
      .distinct();
});

final syncConflictCountProvider = StreamProvider<int>((ref) async* {
  final accountId = ref.watch(currentSessionProvider)?.user.id;
  if (accountId == null) {
    yield 0;
    return;
  }
  yield* ref.watch(syncConflictProvider).watchCount(accountId: accountId);
});

final syncConflictsProvider = FutureProvider<List<SyncConflictRecord>>((ref) {
  final accountId = ref.watch(currentSessionProvider)?.user.id;
  return ref.watch(syncConflictProvider).pending(accountId: accountId);
});

/// Reads the account only when auth has already been initialized. Local-first
/// feature tests and signed-out writes must not force AuthService to open its
/// Hive session box just to enqueue a local mutation.
String? readInitializedSyncAccountId(Ref ref) {
  try {
    if (ref.exists(currentSessionProvider)) {
      return ref.read(currentSessionProvider)?.user.id;
    }
    if (ref.exists(authControllerProvider)) {
      return ref.read(authControllerProvider).valueOrNull?.user.id;
    }
    return null;
  } catch (_) {
    return null;
  }
}

final syncLastSyncAtProvider = FutureProvider<String?>((ref) async {
  final accountId = ref.watch(currentSessionProvider)?.user.id;
  if (accountId == null) return null;
  return ref.watch(syncStateProvider).lastSyncAt(accountId);
});

Future<SyncResult> _runAccountSync(Ref ref, AuthSession session) async {
  final accountId = session.user.id;
  final state = ref.read(syncStateProvider);
  final service = ref.read(syncServiceProvider);
  await state.ensureVaultOwner(accountId);
  final initialized = await state.isInitialized(
    accountId,
    protocolVersion: SyncProtocol.protocolVersion,
  );
  if (initialized && await state.chatInitialized(accountId)) {
    return service.sync(session);
  }

  // Bootstrap first so the server snapshot becomes the three-way merge base.
  // Local records are then enqueued as mutations; equal IDs are either merged
  // safely or surfaced in the conflict inbox instead of being overwritten.
  final bootstrap = await service.bootstrapAndApply(
    session,
    chatOnly: initialized,
  );
  if (!initialized) {
    await _enqueueLocalSnapshot(ref, accountId, includeSettings: true);
  }
  if (service.chatSupported) {
    await _enqueueChatHistory(ref, accountId);
    await state.markChatInitialized(accountId);
  }
  final incremental = await service.sync(session);
  await state.setInitialized(
    accountId,
    true,
    protocolVersion: SyncProtocol.protocolVersion,
  );
  return bootstrap.combine(incremental);
}

Future<void> _enqueueChatHistory(Ref ref, String accountId) async {
  final chats = await ref.read(chatRepositoryProvider.future);
  for (final thread in chats.getThreads()) {
    final messages = chats.getMessages(thread.id);
    // Never import either side of another account's hosted conversation.
    if (messages.any(
      (m) => m.aiRunOwnerUserId != null && m.aiRunOwnerUserId != accountId,
    )) {
      continue;
    }
    await _enqueueSnapshotMutation(
      ref,
      accountId: accountId,
      collection: SyncCollections.chatThreads,
      itemId: thread.id,
      payload: ChatSync.threadData(thread),
    );
    for (final message in messages) {
      final data = ChatSync.messageData(message);
      if (data == null) continue;
      await _enqueueSnapshotMutation(
        ref,
        accountId: accountId,
        collection: SyncCollections.chatMessages,
        itemId: message.id,
        payload: data,
      );
    }
  }
}

Future<void> _enqueueLocalSnapshot(
  Ref ref,
  String accountId, {
  required bool includeSettings,
}) async {
  final vault = AccountVault.current;
  await ref.read(hiveInitProvider.future);
  final repository = await ref.read(articleRepositoryProvider.future);

  for (final article in repository.getAll()) {
    await _enqueueSnapshotMutation(
      ref,
      accountId: accountId,
      collection: SyncCollections.articles,
      itemId: article.id,
      payload: article.toJson(),
    );
  }

  final folders = await vault.openBox<Folder>('folders');
  for (final folder in folders.values) {
    await _enqueueSnapshotMutation(
      ref,
      accountId: accountId,
      collection: SyncCollections.folders,
      itemId: folder.id,
      payload: folder.toJson(),
    );
  }

  final filterGroups = await vault.openBox<FilterGroup>('filter_groups');
  for (final group in filterGroups.values) {
    await _enqueueSnapshotMutation(
      ref,
      accountId: accountId,
      collection: SyncCollections.filterGroups,
      itemId: group.id,
      payload: group.toJson(),
    );
  }

  if (!includeSettings) return;
  final settings = await vault.openBox<AppSettings>('app_settings');
  final current = settings.get('settings');
  if (current == null) return;
  await _enqueueSnapshotMutation(
    ref,
    accountId: accountId,
    collection: SyncCollections.appSettings,
    itemId: 'settings',
    payload: current.toSyncJson(),
  );
}

Future<void> _enqueueSnapshotMutation(
  Ref ref, {
  required String accountId,
  required String collection,
  required String itemId,
  required Map<String, dynamic> payload,
}) async {
  final sanitizedPayload = SyncPayloadPolicy.sanitize(collection, payload)!;
  final base = await ref
      .read(syncShadowProvider)
      .get(accountId: accountId, collection: collection, itemId: itemId);
  final sanitizedBasePayload = SyncPayloadPolicy.sanitize(
    collection,
    base?.payload,
  );
  final changedPaths = jsonChangedPaths(sanitizedBasePayload, sanitizedPayload);
  if (base != null && !base.deleted && changedPaths.isEmpty) return;
  await ref
      .read(syncOutboxProvider)
      .enqueueSnapshot(
        SyncOutboxRecord.create(
          accountId: accountId,
          collection: collection,
          itemId: itemId,
          operation: SyncOperation.upsert,
          payload: sanitizedPayload,
          baseEntityRevision: base?.entityRevision ?? 0,
          basePayload: sanitizedBasePayload,
          changedPaths: changedPaths,
        ),
      );
}

class _SyncCoordinator {
  Future<SyncResult>? _active;

  (String, String)? _owner;

  Future<SyncResult> run(
    AuthSession session,
    Future<SyncResult> Function() operation,
  ) async {
    final owner = (session.user.id, session.device.id);
    final active = _active;
    if (active != null) {
      if (_owner != owner) throw const SyncAccountMismatchException();
      return active;
    }
    _owner = owner;
    final next = operation();
    _active = next;
    try {
      return await next;
    } finally {
      if (identical(_active, next)) _active = null;
    }
  }
}
