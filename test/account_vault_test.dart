import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:memora/data/models/chat_message_record.dart';
import 'package:memora/data/models/chat_thread.dart';
import 'package:memora/data/models/folder.dart';
import 'package:memora/data/models/passage.dart';
import 'package:memora/data/models/settings.dart';
import 'package:memora/data/models/source_platform.dart';
import 'package:memora/data/repositories/chat_repository.dart';
import 'package:memora/data/repositories/passage_repository.dart';
import 'package:memora/data/services/account_vault.dart';
import 'package:memora/data/services/attachment_store.dart';
import 'package:memora/data/services/auth_service.dart';
import 'package:memora/data/services/index_service.dart';
import 'package:memora/data/services/sync_apply_service.dart';
import 'package:memora/data/services/sync_outbox_service.dart';
import 'package:memora/data/services/sync_state_service.dart';
import 'package:memora/main.dart' show AccountRuntime;
import 'package:memora/shared/providers/article_providers.dart';
import 'package:memora/shared/providers/auth_provider.dart';
import 'package:memora/shared/providers/chat_providers.dart';
import 'package:memora/shared/providers/folder_providers.dart';
import 'package:memora/shared/providers/settings_providers.dart';
import 'package:memora/shared/providers/sync_providers.dart';
import 'package:memora/shared/utils/app_log.dart';

AuthSession session(String id) => AuthSession(
  accessToken: 'test',
  refreshToken: 'test',
  refreshTokenExpiresAt: null,
  user: AuthUser(
    id: id,
    email: 'test@example.org',
    displayName: null,
    status: 'active',
    plan: 'free',
    storageUsedBytes: '0',
  ),
  device: AuthDevice(
    id: 'device',
    userId: id,
    deviceName: 'test',
    platform: 'android',
    appVersion: null,
  ),
);

class FakeAuth extends AuthService {
  AuthSession? current;
  bool rejected = false;
  @override
  Future<AuthSession?> loadSession() async => current;
  @override
  Future<AuthSession?> getMe(AuthSession session) async {
    if (rejected) throw const AuthApiException('expired', statusCode: 401);
    return session;
  }

  @override
  Future<AuthSession> verifyOtp(String email, String token) async =>
      current = session(email);
  @override
  Future<void> signOut(AuthSession? session) async => current = null;
  @override
  Future<void> clearLocalSession() async => current = null;
}

Article article(String title) => Article(
  id: 'same-id',
  url: '',
  title: title,
  source: SourcePlatform.local,
  notes: title,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('memora-vault-');
    Hive.init(dir.path);
    messenger.setMockMethodCallHandler(channel, (_) async => dir.path);
    await SyncApplyService(outbox: SyncOutboxService()).applyEvents([]);
  });
  tearDown(() async {
    await AppLog.closeVault();
    await Hive.close();
    messenger.setMockMethodCallHandler(channel, null);
    await dir.delete(recursive: true);
  });

  test(
    'upgrade respects the original owner across restart and late sync',
    () async {
      final state = await Hive.openBox('sync_state');
      await state.put('local_vault_owner', 'a');
      final legacy = await Hive.openBox<Article>('passages');
      await legacy.put('same-id', article('A'));
      await AccountVault.select('b');
      final access = SyncStateService();
      await access.loadVaultAccess();
      expect(access.permitsVaultAccess('b', automatic: true), isTrue);
      expect(access.permitsVaultAccess('a'), isFalse);
      expect(await access.vaultOwner(), isNull);
      final b = HiveArticleRepository();
      await b.init();
      expect(b.getAll(), isEmpty);
      await b.add(article('B'));
      await SyncStateService().ensureVaultOwner('b');
      await AccountVault.select('a');
      final a = HiveArticleRepository();
      await a.init();
      expect(a.getAll().single.notes, 'A');
      final delayed = SyncApplyService(outbox: SyncOutboxService());
      final index = IndexService();
      final files = AttachmentStore();
      final relative = await files.saveBytesForArticle(
        articleId: 'same-id',
        fileName: 'memo.txt',
        bytes: [1],
      );
      final absolute = await files.resolveAbsolutePath(relative);
      expect(absolute, isNotNull);
      await AccountVault.select('b');
      await delayed.applyResolvedPayload(
        collection: 'articles',
        itemId: 'same-id',
        payload: article('A updated').toJson(),
      );
      await index.put(
        const IndexRecord(
          articleId: 'same-id',
          model: 'test',
          fingerprint: 1,
          vector: [1],
        ),
      );
      expect(await IndexService().getAll(), isEmpty);
      expect(b.getAll().single.notes, 'B');
      final other = AttachmentStore();
      expect(await other.resolve(absolute), isNull);
      expect(await other.resolve(relative), isNull);
      await other.saveBytesForArticle(
        articleId: 'same-id',
        fileName: 'memo.txt',
        bytes: [2],
      );
      expect(await (await files.resolve(relative))!.readAsBytes(), [1]);
      expect(await (await other.resolve(relative))!.readAsBytes(), [2]);
      await expectLater(other.deleteForArticle('..'), throwsArgumentError);
      await Hive.close();
      Hive.init(dir.path);
      await AccountVault.select(null);
      await expectLater(
        SyncStateService().ensureVaultOwner('a'),
        throwsA(isA<SyncAccountMismatchException>()),
      );
      final guest = HiveArticleRepository();
      await guest.init();
      expect(guest.getAll(), isEmpty);
      await AccountVault.select('a');
      final restored = HiveArticleRepository();
      await restored.init();
      expect(restored.getAll().single.notes, 'A updated');
      expect((await IndexService().getAll()).single.articleId, 'same-id');
    },
  );

  test(
    'legacy chat identity protects an unsynced signed-out library',
    () async {
      final old = await Hive.openBox<ChatMessageRecord>('chat_messages');
      await old.put(
        'm',
        ChatMessageRecord(
          id: 'm',
          threadId: 't',
          role: ChatMessageRole.assistant,
          content: 'old answer',
          createdAt: DateTime.utc(2026),
          aiRunOwnerUserId: 'a',
        ),
      );
      for (final id in [null, 'b', 'a']) {
        await AccountVault.select(id);
        final chats = HiveChatRepository();
        await chats.init();
        expect(chats.getMessages('t').length, id == 'a' ? 1 : 0);
      }
    },
  );

  testWidgets(
    'auth switches remove cached state and restore the correct local account',
    (tester) async {
      final auth = FakeAuth();
      final runtime = AccountRuntime(auth);
      await tester.runAsync(runtime.start);
      ProviderContainer current() => runtime.active.value!;
      await tester.pumpWidget(
        runtime.host(
          Consumer(
            builder: (_, ref, _) {
              final id = ref.watch(currentSessionProvider)?.user.id ?? 'guest';
              final query = ref.watch(searchQueryProvider);
              return Text('$id/$query', textDirection: TextDirection.ltr);
            },
          ),
        ),
      );
      Future<AuthController> change(String? id) async {
        final controller = current().read(authControllerProvider.notifier);
        late Future<void> switched;
        await tester.runAsync(() async {
          switched = id == null
              ? controller.signOut()
              : controller.verifyOtp(id, 'test');
          await Future<void>.delayed(Duration.zero);
        });
        await tester.pump();
        late AuthController next;
        await tester.runAsync(() async {
          await switched;
          next = current().read(authControllerProvider.notifier);
        });
        await tester.pump();
        return next;
      }

      await tester.runAsync(() async {
        final guest = await current().read(articleRepositoryProvider.future);
        await guest.add(article('guest'));
      });
      await change('a');
      expect(find.text('a/'), findsOneWidget);
      current().read(searchQueryProvider.notifier).state = 'private search';
      await tester.runAsync(() async {
        final repo = await current().read(articleRepositoryProvider.future);
        expect(repo.getAll(), isEmpty);
        await current().read(articlesProvider.notifier).add(article('A'));
        await current()
            .read(foldersProvider.notifier)
            .add(Folder(id: 'a', name: 'A folder'));
        final chats = await current().read(chatRepositoryProvider.future);
        final now = DateTime.utc(2026);
        await chats.putThread(
          ChatThread(
            id: 't',
            title: 'private chat',
            createdAt: now,
            updatedAt: now,
          ),
        );
        await current().read(settingsProvider.notifier).setFontSize(19);
      });
      await tester.pump();
      expect(find.text('a/private search'), findsOneWidget);
      await change(null);
      expect(find.text('guest/'), findsOneWidget);
      await tester.runAsync(() async {
        expect(
          (await current().read(
            articleRepositoryProvider.future,
          )).getAll().single.notes,
          'guest',
        );
      });
      await change('b');
      expect(find.text('b/'), findsOneWidget);
      await tester.runAsync(() async {
        expect(
          (await current().read(articleRepositoryProvider.future)).getAll(),
          isEmpty,
        );
        expect(
          (await current().read(chatRepositoryProvider.future)).getThreads(),
          isEmpty,
        );
        await current().read(foldersProvider.notifier).initialLoad;
        expect(current().read(foldersProvider).requireValue, isEmpty);
        expect(
          current().read(settingsProvider).requireValue.fontSize,
          isNot(19),
        );
        expect(await current().read(syncOutboxProvider).count(), 0);
        final settings = current().read(settingsProvider.notifier);
        await settings.setCloudSyncEnabled(true);
        expect(current().read(cloudSyncEnabledProvider), isTrue);
        expect(await current().read(syncOutboxProvider).count(), 0);
        await settings.replaceWith(AppSettings(cloudSyncEnabled: false));
        expect(current().read(cloudSyncEnabledProvider), isTrue);
      });
      await change('a');
      expect(find.text('a/'), findsOneWidget);
      await tester.runAsync(() async {
        expect(
          (await current().read(
            articleRepositoryProvider.future,
          )).getAll().single.notes,
          'A',
        );
        expect(
          (await current().read(
            chatRepositoryProvider.future,
          )).getThreads().single.title,
          'private chat',
        );
        expect(current().read(settingsProvider).requireValue.fontSize, 19);
        expect(current().read(cloudSyncEnabledProvider), isFalse);
        expect(
          await current().read(syncOutboxProvider).count(),
          greaterThan(0),
        );
      });
      auth.rejected = true;
      final expired = await change('expired');
      await tester.pump();
      await tester.runAsync(() => expired.initialLoad);
      await tester.pump();
      expect(find.text('guest/'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      current().dispose();
    },
  );
}
