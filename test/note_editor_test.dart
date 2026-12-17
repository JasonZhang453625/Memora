import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:memora/config/theme.dart';
import 'package:memora/data/models/chat_message_record.dart';
import 'package:memora/data/models/folder.dart';
import 'package:memora/data/models/memory_document.dart';
import 'package:memora/data/models/note_proposal.dart';
import 'package:memora/data/models/passage.dart';
import 'package:memora/data/models/source_platform.dart';
import 'package:memora/data/repositories/passage_repository.dart';
import 'package:memora/data/services/agent_client_tool_api.dart';
import 'package:memora/data/services/agent_client_tool_store.dart';
import 'package:memora/data/services/auth_service.dart';
import 'package:memora/data/services/note_editor.dart';
import 'package:memora/data/services/sync_outbox_service.dart';
import 'package:memora/data/services/sync_service.dart';
import 'package:memora/features/chat/note_review_card.dart';
import 'package:memora/features/chat/note_difference.dart';
import 'package:memora/features/reader/note_body_session.dart';
import 'package:memora/features/reader/summary_screen.dart';
import 'package:memora/shared/providers/connectivity_provider.dart';
import 'package:memora/shared/widgets/auto_sync_host.dart';
import 'package:memora/shared/providers/auth_provider.dart';
import 'package:memora/shared/providers/passage_providers.dart';
import 'package:memora/shared/providers/settings_providers.dart';
import 'package:memora/shared/providers/sync_providers.dart';

class _NoStoredSession extends AuthService {
  @override
  Future<AuthSession?> loadSession() async => null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const binding = AgentToolRunBinding(
    ownerUserId: 'user',
    ownerDeviceId: 'device',
    runId: 'run',
  );
  const session = AuthSession(
    accessToken: '',
    refreshToken: '',
    refreshTokenExpiresAt: null,
    user: AuthUser(
      id: 'user',
      email: '',
      displayName: null,
      status: 'active',
      plan: 'free',
      storageUsedBytes: '0',
    ),
    device: AuthDevice(
      id: 'device',
      userId: 'user',
      deviceName: '',
      platform: 'android',
      appVersion: null,
    ),
  );
  final seed = Article(
    id: 'local-id',
    title: '信用利差研究',
    url: 'https://example.org',
    source: SourcePlatform.web,
    tags: ['债券'],
    notes: '  基准回归\n原有段落\n',
    originalText: '页面来源',
    memory: MemoryDocument.legacyMarkdown(body: '旧总结'),
  );
  final online = StateProvider<bool>((ref) => false);
  final enableSync = StateProvider<bool>((ref) => false);
  late List<Map<String, dynamic>> pushes;
  late ProviderContainer container;
  late HiveArticleRepository repo;
  late AgentClientToolStore refs;
  late ArticlesNotifier notifier;
  late NoteEditor editor;
  late SyncOutboxService outbox;
  late String articleRef;
  late Directory dir;
  final folders = [Folder(id: 'private-folder-id', name: '研究')];
  Future<Map<String, dynamic>> tool(
    String name,
    Map<String, dynamic> args, {
    String call = 'call',
  }) async {
    final result = await editor.execute(
      tool: name,
      callId: call,
      args: args,
      articles: repo.getAll(),
      folders: folders,
      refs: refs,
      allowAnnotations: true,
      maxBytes: 24576,
      maxTokens: 4000,
    );
    validateAgentClientToolResult(
      tool: name,
      argumentsJson: jsonEncode(args),
      result: result,
    );
    return result;
  }

  Future<NoteProposal> propose({String call = 'edit'}) async {
    final read = await tool('read_note', {
      'article_ref': articleRef,
      'field': 'text',
    });
    expect(read['text'], seed.notes);
    final args = {
      'action': 'edit',
      'article_ref': articleRef,
      'revision': read['revision'],
      'operations': [
        {
          'field': 'text',
          'type': 'replace',
          'old_text': '原有段落',
          'text': '补充内生性分析',
        },
        {'field': 'original', 'type': 'append', 'text': '（已核对）'},
        {'field': 'summary', 'type': 'set', 'text': '新总结'},
      ],
      'tags': ['信用债', '实证'],
    };
    expect(
      (await tool('propose_note', args, call: call))['status'],
      'pending_review',
    );
    expect(
      (await tool('propose_note', args, call: call))['status'],
      'pending_review',
    );
    return editor.drafts.single;
  }

  setUpAll(() {
    Hive.registerAdapter(ArticleAdapter());
    Hive.registerAdapter(SourcePlatformAdapter());
    Hive.registerAdapter(FolderAdapter());
  });
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('note-editor-test');
    Hive.init(dir.path);
    repo = HiveArticleRepository();
    await repo.init();
    await repo.add(seed.copyWith());
    pushes = [];
    container = ProviderContainer(
      overrides: [
        hiveInitProvider.overrideWith((ref) async {}),
        articleRepositoryProvider.overrideWith((ref) async => repo),
        currentSessionProvider.overrideWithValue(session),
        languageIndexProvider.overrideWithValue(1),
        cloudSyncEnabledProvider.overrideWith((ref) => ref.watch(enableSync)),
        authServiceProvider.overrideWithValue(_NoStoredSession()),
        connectivityProvider.overrideWith(
          (ref) => Stream.value(ref.watch(online)),
        ),
        syncServiceProvider.overrideWith(
          (ref) => SyncService(
            outbox: ref.read(syncOutboxProvider),
            state: ref.read(syncStateProvider),
            applier: ref.read(syncApplyProvider),
            shadow: ref.read(syncShadowProvider),
            client: MockClient((req) async {
              if (req.url.path == '/sync/push') {
                final event = (jsonDecode(req.body)['events'] as List).single;
                pushes.add(event);
                return http.Response(
                  jsonEncode({
                    'results': [
                      {
                        'clientEventId': event['clientEventId'],
                        'status': 'applied',
                        'entityRevision': 3,
                        'serverSeq': 7,
                      },
                    ],
                  }),
                  200,
                );
              }
              return http.Response('{"events":[],"nextCursor":7}', 200);
            }),
          ),
        ),
        summaryAiGatewayProvider.overrideWithValue(null),
        embeddingServiceProvider.overrideWithValue(null),
      ],
    );
    notifier = container.read(articlesProvider.notifier);
    await container.read(articleRepositoryProvider.future);
    await Future<void>.delayed(Duration.zero);
    outbox = container.read(syncOutboxProvider);
    refs = AgentClientToolStore();
    articleRef = (await refs.createArticleReference(
      binding: binding,
      articleId: seed.id,
      title: seed.title,
    )).articleRef;
    editor = await NoteEditor.open(binding);
    await editor.authorize('thread');
  });
  tearDown(() async {
    container.dispose();
    await Hive.close();
    await dir.delete(recursive: true);
  });
  test(
    'private drafts recover without publishing, undo clears and commit enqueues',
    () async {
      container.read(currentSessionProvider);
      final first = await NoteBodySession.open(seed, notifier);
      first.controller.text = '临时草稿';
      await first.flushDraft();
      expect(first.draftSaved, isTrue);
      first.dispose();
      await Hive.box(NoteBodySession.boxName).close();
      final restored = await NoteBodySession.open(seed, notifier);
      expect(restored.controller.text, '临时草稿');
      expect(repo.getById(seed.id)!.notes, seed.notes);
      expect(await outbox.count(accountId: 'user'), 0);
      restored.undo();
      await restored.flushDraft();
      expect(restored.dirty, isFalse);
      expect(Hive.box(NoteBodySession.boxName).isEmpty, isTrue);
      restored.redo();
      expect(await restored.commit(), isTrue);
      expect(repo.getById(seed.id)!.notes, '临时草稿');
      expect(await outbox.count(accountId: 'user'), 1);
      expect(Hive.box(NoteBodySession.boxName).isEmpty, isTrue);
      restored.dispose();
    },
  );
  test(
    'IME composition stays private and overwrite rechecks every revision',
    () async {
      container.read(currentSessionProvider);
      final session = await NoteBodySession.open(seed, notifier);
      addTearDown(session.dispose);
      session.controller.value = const TextEditingValue(
        text: 'pinyin',
        composing: TextRange(start: 0, end: 6),
      );
      await session.flushDraft();
      expect(session.canUndo, isFalse);
      expect(Hive.box(NoteBodySession.boxName).isEmpty, isTrue);
      session.controller.text = '拼音';
      session.undo();
      expect(session.controller.text, seed.notes);
      session.redo();
      for (final revision in ['其他设备', '再次修改']) {
        await repo.update(seed.copyWith(notes: revision));
        expect(await session.commit(replace: session.latest != null), isFalse);
        expect(session.issue, BodySaveIssue.changed);
        expect(session.latest, revision);
        expect(session.controller.text, '拼音');
        expect(await outbox.count(accountId: 'user'), 0);
      }
      expect(await session.commit(replace: true), isTrue);
      expect(repo.getById(seed.id)!.notes, '拼音');
      expect(await outbox.count(accountId: 'user'), 1);
    },
  );

  test(
    'inline text saves preserve new metadata and enqueue verbatim text',
    () async {
      container.read(currentSessionProvider);
      await notifier.updateDetails(
        seed,
        seed.copyWith(title: '新标题', tags: ['研究']),
      );
      const text = '  手写 **Markdown**\n\n';
      await notifier.saveNoteText(
        owner: 'user',
        article: seed,
        expected: seed.notes,
        text: text,
      );
      final current = repo.getById(seed.id)!;
      expect(current.notes, text);
      expect(current.title, '新标题');
      expect(current.tags, ['研究']);
      expect(current.originalText, seed.originalText);
      expect(current.retrievalText, seed.retrievalText);
      final queued = (await outbox.pending(accountId: 'user')).last;
      expect(Article.fromJson(queued.payload!).notes, text);
      await expectLater(
        notifier.saveNoteText(
          owner: 'user',
          article: seed,
          expected: seed.notes,
          text: '过期草稿',
        ),
        throwsA(isA<NoteTextConflict>()),
      );
      expect(repo.getById(seed.id)!.notes, text);
      await repo.delete(seed.id);
      await expectLater(
        notifier.saveNoteText(
          owner: 'user',
          article: seed,
          expected: text,
          text: '迟到的写入',
        ),
        throwsA(isA<NoteTextConflict>()),
      );
      expect(repo.getById(seed.id), isNull);
    },
  );

  test(
    'listing intersects metadata and keyword filters with local date boundaries',
    () async {
      final start = DateTime.utc(2026, 12, 11, 16);
      final a = seed.copyWith(
        id: 'private-a',
        title: 'Alpha',
        source: SourcePlatform.local,
        url: '',
        tags: ['a', 'b'],
        folderId: folders.single.id,
        createdAt: start,
        updatedAt: start.add(const Duration(days: 4)),
      );
      await repo.add(a);
      await repo.add(
        a.copyWith(
          id: 'private-b',
          title: 'Beta',
          createdAt: start.add(const Duration(hours: 1)),
          updatedAt: start,
        ),
      );
      await repo.add(
        a.copyWith(
          id: 'private-end',
          createdAt: start.add(const Duration(days: 1)),
        ),
      );
      await repo.add(a.copyWith(id: 'private-tag', tags: ['b']));
      await repo.add(
        a.copyWith(id: 'private-folder', folderId: Article.clearValue),
      );
      await repo.add(a.copyWith(id: 'private-keyword', notes: 'blank'));
      final args = {
        'type': 'note',
        'limit': 1,
        'tags': ['a', 'b'],
        'folder': '研究',
        'query': '基准',
        'start_time': '2026-12-12T00:00:00+08:00',
        'end_time': '2026-12-13T00:00:00+08:00',
      };
      final first = await tool('list_notes', args);
      expect(first['total'], 2);
      expect(first['results'].single['title'], 'Beta');
      expect(jsonEncode(first), isNot(contains('private-')));
      final next = {...args, 'cursor': first['cursor']};
      final second = await tool('list_notes', next);
      expect(second['results'].single['title'], 'Alpha');
      expect(second['truncated'], false);
      for (final extra in [
        {'order': 'asc'},
        {'sort_by': 'updated_at', 'time_field': 'created_at'},
      ]) {
        final page = await tool('list_notes', {...args, ...extra});
        expect(page['results'].single['title'], 'Alpha');
      }
      await repo.delete('private-b');
      expect((await tool('list_notes', next))['status'], 'stale_cursor');
      expect(
        () => tool('list_notes', {'previous': true, 'limit': 1}),
        throwsFormatException,
      );
      expect(
        () => tool('list_notes', {'start_time': 'yesterday'}),
        throwsFormatException,
      );
    },
  );

  test(
    'follow-up rebinds a selected note only in its thread, never the new latest',
    () async {
      final first = await tool('list_notes', {'limit': 1});
      final oldRef = first['results'].single['article_ref'];
      await repo.add(
        seed.copyWith(
          id: 'other',
          title: 'New',
          createdAt: seed.createdAt.add(const Duration(days: 1)),
        ),
      );
      Future<void> resume(String run, String thread) async {
        editor = await NoteEditor.open(
          AgentToolRunBinding(
            ownerUserId: 'user',
            ownerDeviceId: 'device',
            runId: run,
          ),
        );
        await editor.authorize(thread, previousRunId: 'run');
      }

      await resume('wrong', 'different');
      expect(
        (await tool('list_notes', {'previous': true}))['status'],
        'not_found',
      );
      await resume('next', 'thread');
      final rebound = await tool('list_notes', {'previous': true});
      final row = rebound['results'].single;
      expect(row['title'], seed.title);
      expect(row['article_ref'], isNot(oldRef));
      expect(
        (await tool('read_note', {
          'article_ref': oldRef,
          'field': 'text',
        }))['status'],
        'not_found',
      );
      expect(
        (await tool('read_note', {
          'article_ref': row['article_ref'],
          'field': 'text',
        }))['text'],
        seed.notes,
      );
      await repo.delete(seed.id);
      expect(
        (await tool('list_notes', {'previous': true}))['status'],
        'not_found',
      );
    },
  );

  test(
    'one local confirmation writes once, syncs through v3, and undo enqueues an inverse change',
    () async {
      final draft = await propose();
      expect(repo.getById(seed.id)!.notes, seed.notes);
      expect(await outbox.count(accountId: 'user'), 0);
      await notifier.confirmNote(editor, draft);
      expect(editor.drafts.single.decision, NoteDecision.applied);
      await expectLater(
        notifier.confirmNote(editor, draft),
        throwsA(isA<NoteChangeError>()),
      );
      final saved = repo.getById(seed.id)!;
      expect(saved.notes, '  基准回归\n补充内生性分析\n');
      expect(saved.originalText, '页面来源（已核对）');
      expect(saved.displayMemoryMarkdown, '新总结');
      expect(saved.tags, ['信用债', '实证']);
      expect(await outbox.count(accountId: 'another-owner'), 0);
      final sync = SyncService(
        outbox: outbox,
        state: container.read(syncStateProvider),
        applier: container.read(syncApplyProvider),
        shadow: container.read(syncShadowProvider),
        client: MockClient((req) async {
          if (req.url.path == '/sync/push') {
            final event = (jsonDecode(req.body)['events'] as List).single;
            expect(event['itemId'], seed.id);
            expect(req.body, contains('补充内生性分析'));
            expect(req.body, isNot(contains(draft.editId)));
            expect(req.body, isNot(contains(articleRef)));
            return http.Response('{"accepted":1}', 200);
          }
          return http.Response('{"events":[],"nextCursor":0}', 200);
        }),
      );
      expect((await sync.sync(session)).pushed, 1);
      expect(await outbox.count(accountId: 'user'), 0);
      await notifier.confirmNote(editor, editor.drafts.single, undo: true);
      expect(editor.drafts.single.decision, NoteDecision.undone);
      expect(repo.getById(seed.id)!.notes, seed.notes);
      final undo = (await outbox.pending(accountId: 'user')).single;
      expect(Article.fromJson(undo.payload!).displayMemoryMarkdown, '旧总结');
    },
  );
  testWidgets(
    'offline confirmation syncs automatically after reconnect and updates the card',
    (tester) async {
      // Use Hive's memory backend for the automatic worker under Flutter's
      // fake clock. The separate restart test exercises the disk backend.
      for (final name in [
        'sync_state',
        'sync_outbox',
        'sync_shadow',
        'sync_conflicts',
      ]) {
        await Hive.openBox<dynamic>(name, bytes: Uint8List(0));
      }
      await tester.runAsync(() async {
        await container
            .read(syncStateProvider)
            .setInitialized('user', true, protocolVersion: 3);
        await container.read(syncStateProvider).ensureVaultOwner('user');
        await container.read(syncStateProvider).markChatInitialized('user');
        await notifier.confirmNote(editor, await propose());
      });
      container.read(enableSync.notifier).state = true;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: Scaffold(
              body: AutoSyncHost(
                child: NoteReviewCard(
                  editor: editor,
                  draft: editor.drafts.single,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      expect(pushes, isEmpty);
      expect(find.textContaining('待同步'), findsOneWidget);
      container.read(online.notifier).state = true;
      for (var i = 0; i < 40 && find.text('已同步到云端').evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      expect(container.read(connectivityProvider).valueOrNull, true);
      expect(container.read(cloudSyncEnabledProvider), true);
      expect(
        pushes,
        hasLength(1),
        reason: 'outbox ${container.read(syncOutboxCountProvider)}',
      );
      expect(
        pushes.single['payload']['data']['userState']['notes'],
        contains('补充内生性'),
      );
      expect(find.text('已同步到云端'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );
  test(
    'paged reads preserve Unicode and reject an obsolete revision',
    () async {
      final body = List.filled(4300, '测🌊').join();
      await repo.update(seed.copyWith(notes: body));
      final args = {'article_ref': articleRef, 'field': 'text'};
      final first = await tool('read_note', args);
      expect(first['truncated'], true);
      final second = await tool('read_note', {
        ...args,
        'offset': first['next_offset'],
      });
      expect(first['revision'], second['revision']);
      expect(
        (first['text'] as String) + (second['text'] as String),
        String.fromCharCodes(body.runes.take(second['next_offset'])),
      );
      await repo.update(seed.copyWith(notes: '另一个版本'));
      expect(
        (await tool('propose_note', {
          'action': 'edit',
          'article_ref': articleRef,
          'revision': first['revision'],
          'operations': [
            {'type': 'append', 'field': 'text', 'text': '过期追加'},
          ],
        }))['status'],
        'revision_conflict',
      );
      expect(editor.drafts, isEmpty);
    },
  );
  test(
    'restored proposals wait for folders and refuse a renamed target',
    () async {
      final box = await Hive.openBox<Folder>('folders');
      final target = folders.single;
      await box.put(target.id, target);
      await tool('propose_note', {
        'action': 'create',
        'title': '记录一',
        'folder': target.name,
      });
      final draft = editor.drafts.single;
      expect(draft.newFolder, '研究');
      await notifier.confirmNote(editor, draft);
      expect(repo.getById(draft.after.id)!.folderId, target.id);
      final other = await NoteEditor.open(
        const AgentToolRunBinding(
          ownerUserId: 'user',
          ownerDeviceId: 'device',
          runId: 'another-run',
        ),
      );
      await other.authorize('thread');
      await other.execute(
        tool: 'propose_note',
        callId: 'new',
        args: {'action': 'create', 'title': '记录二', 'folder': '研究'},
        articles: repo.getAll(),
        folders: folders,
        refs: refs,
        allowAnnotations: true,
        maxBytes: 24576,
        maxTokens: 4000,
      );
      await box.put(target.id, Folder(id: target.id, name: '已重命名'));
      container.invalidate(foldersProvider);
      final pending = other.drafts.single;
      await expectLater(
        notifier.confirmNote(other, pending),
        throwsA(isA<NoteChangeError>()),
      );
      expect(other.drafts.single.decision, NoteDecision.stale);
      expect(repo.getById(pending.after.id), isNull);
    },
  );

  test(
    'review covers distant changes, empty fields and emoji without marking unchanged lines',
    () {
      final gap = List.filled(30, '这里不改').join('\n');
      final before = '数量 3\n$gap\n对象 👨‍👩‍👧';
      final after = '数量 5\n$gap\n对象 👨‍👩‍👦';
      final edits = noteDifferences(before, after);
      expect(edits, hasLength(2));
      expect(
        before.substring(edits.first.before.start, edits.first.before.end),
        '3',
      );
      expect(
        after.substring(edits.last.after.start, edits.last.after.end),
        '👨‍👩‍👦',
      );
      for (final (a, b) in [
        (before, after),
        ('', '新建'),
        ('撤销', ''),
        ('重复文字', '重复重复文字'),
        ('e\u0301', 'e'),
        ('一\n二', '三\n四\n五'),
        ('删去\n保留\n原文', '\n保留\n替换'),
        ('a\nb\nc', 'aa\nb\ncc'),
        ('  ', '  '),
        ('📕\r\n\r\n📘', '📕\r\n\r\n📗'),
      ]) {
        var rebuilt = a;
        for (final pair in noteDifferences(a, b).reversed) {
          rebuilt = rebuilt.replaceRange(
            pair.before.start,
            pair.before.end,
            b.substring(pair.after.start, pair.after.end),
          );
        }
        expect(rebuilt, b);
      }
    },
  );

  test(
    'confirmation and undo survive closing both the vault and the review journal',
    () async {
      final stamp = DateTime(2026, 12, 12, 11, 22, 33, 456, 789);
      await repo.add(
        seed.copyWith(
          createdAt: stamp,
          updatedAt: stamp,
          lastProcessedAt: stamp,
        ),
      );
      await propose();
      Future<void> restart() async {
        await Hive.box<String>(NoteEditor.boxName).close();
        await Hive.box<Article>(HiveArticleRepository.boxName).close();
        await repo.init();
        editor = await NoteEditor.open(binding);
      }

      await restart();
      await notifier.confirmNote(editor, editor.drafts.single);
      expect(repo.getById(seed.id)!.notes, contains('补充内生性'));
      await restart();
      await notifier.confirmNote(editor, editor.drafts.single, undo: true);
      expect(repo.getById(seed.id)!.notes, seed.notes);
      expect(editor.drafts.single.decision, NoteDecision.undone);
    },
  );

  test('rejection and removal of chat history never publish a draft', () async {
    final draft = await propose();
    await editor.decide(draft, NoteDecision.declined);
    await expectLater(
      notifier.confirmNote(editor, draft),
      throwsA(isA<NoteChangeError>()),
    );
    expect(await outbox.count(accountId: 'user'), 0);
    await NoteEditor.forgetThread('thread');
    expect(editor.drafts, isEmpty);
    expect(
      (await tool('read_note', {
        'field': 'text',
        'article_ref': articleRef,
      }))['status'],
      'denied',
    );
  });
  test('manual edit between preview and confirmation is preserved', () async {
    final draft = await propose();
    await notifier.updateDetails(seed, seed.copyWith(notes: '另一个修改'));
    await expectLater(
      notifier.confirmNote(editor, draft),
      throwsA(isA<NoteChangeError>()),
    );
    expect(editor.drafts.single.decision, NoteDecision.stale);
    expect(repo.getById(seed.id)!.notes, '另一个修改');
  });
  test(
    'crash after Hive write recovers the queue without duplicating an append',
    () async {
      final draft = await propose();
      await editor.decide(draft, NoteDecision.applying);
      await repo.update(draft.after);
      await Hive.box<String>(NoteEditor.boxName).close();
      editor = await NoteEditor.open(binding);
      await notifier.confirmNote(editor, editor.drafts.single);
      expect(editor.drafts.single.decision, NoteDecision.applied);
      expect(repo.getById(seed.id)!.originalText, '页面来源（已核对）');
      expect(await outbox.count(accountId: 'user'), 1);
      await notifier.updateDetails(
        draft.after,
        draft.after.copyWith(notes: '后来的修改'),
      );
      await expectLater(
        notifier.confirmNote(editor, editor.drafts.single, undo: true),
        throwsA(isA<NoteChangeError>()),
      );
      expect(repo.getById(seed.id)!.notes, '后来的修改');
    },
  );
  test(
    'confirmed creation becomes the follow-up target until undone',
    () async {
      Future<String?> previousTitle(String run) async {
        final next = await NoteEditor.open(
          AgentToolRunBinding(
            ownerUserId: 'user',
            ownerDeviceId: 'device',
            runId: run,
          ),
        );
        await next.authorize('thread', previousRunId: 'run');
        final result = await next.execute(
          tool: 'list_notes',
          callId: 'follow',
          args: {'previous': true},
          articles: repo.getAll(),
          folders: folders,
          refs: refs,
          allowAnnotations: true,
          maxBytes: 24576,
          maxTokens: 4000,
        );
        return result['results']?.single['title'] as String?;
      }

      await tool('read_note', {'article_ref': articleRef, 'field': 'text'});
      await tool('propose_note', {'action': 'create', 'title': 'new target'});
      expect(await previousTitle('pending'), isNull);
      await notifier.confirmNote(editor, editor.drafts.single);
      expect(await previousTitle('confirmed'), 'new target');
      await notifier.confirmNote(editor, editor.drafts.single, undo: true);
      expect(await previousTitle('undone'), isNull);
    },
  );

  test(
    'create is confirmed separately, undo queues a delete, links require AI work',
    () async {
      final args = {
        'action': 'create',
        'title': '新笔记',
        'operations': [
          {'field': 'text', 'type': 'set', 'text': '  手写原样  '},
        ],
      };
      await tool('propose_note', args);
      expect(repo.getAll(), hasLength(1));
      final draft = editor.drafts.single;
      await notifier.confirmNote(editor, draft);
      expect(repo.getById(draft.after.id)!.notes, '  手写原样  ');
      await notifier.confirmNote(editor, editor.drafts.single, undo: true);
      expect(repo.getById(draft.after.id), isNull);
      expect(
        (await outbox.pending(accountId: 'user')).single.operation,
        SyncOperation.delete,
      );
      expect(
        (await tool('propose_note', {
          ...args,
          'link': 'https://example.org',
        }, call: 'other'))['status'],
        'invalid_change',
      );
      expect(editor.drafts, hasLength(1));
    },
  );
  test(
    'a link proposed for a new note schedules AI after acceptance',
    () async {
      await tool('propose_note', {
        'action': 'create',
        'title': '网页',
        'link': 'https://example.org',
      });
      final draft = editor.drafts.single;
      expect(repo.getById(draft.after.id), isNull);
      await notifier.confirmNote(editor, draft);
      expect(
        repo.getById(draft.after.id)!.processingStatus,
        ProcessingStatus.pending,
      );
      expect(repo.getById(draft.after.id)!.link, 'https://example.org');
    },
  );
  test(
    'a different signed-in account cannot publish an existing draft',
    () async {
      final other = await NoteEditor.open(
        const AgentToolRunBinding(
          ownerUserId: 'other',
          ownerDeviceId: 'device',
          runId: 'other-run',
        ),
      );
      await other.authorize('other-thread');
      await other.execute(
        tool: 'propose_note',
        callId: 'create',
        args: {'action': 'create', 'title': '隔离测试'},
        articles: repo.getAll(),
        folders: folders,
        refs: refs,
        allowAnnotations: true,
        maxBytes: 24576,
        maxTokens: 4000,
      );
      await expectLater(
        notifier.confirmNote(other, other.drafts.single),
        throwsA(isA<NoteChangeError>()),
      );
      expect(other.drafts.single.decision, NoteDecision.pending);
      expect(repo.getAll(), hasLength(1));
      expect(await outbox.count(accountId: 'other'), 0);
    },
  );
  test(
    'owner, arguments, immutable refs and text anchors are checked',
    () async {
      final other = await NoteEditor.open(
        const AgentToolRunBinding(
          ownerUserId: 'other',
          ownerDeviceId: 'device',
          runId: 'run',
        ),
      );
      expect(other.enabled, isFalse);
      expect(other.drafts, isEmpty);
      expect(
        () => NoteProposal.validate('propose_note', {
          'action': 'create',
          'title': 'x',
          'approved': true,
        }),
        throwsFormatException,
      );
      expect(
        () => NoteProposal.patch('aaa', {
          'type': 'replace',
          'old_text': 'aa',
          'text': 'b',
        }),
        throwsA(isA<NoteChangeError>()),
      );
      expect((await tool('list_note_folders', {}))['text'], '研究');
      final read = await tool('read_note', {
        'field': 'info',
        'article_ref': articleRef,
      });
      expect(jsonEncode(read), isNot(contains(seed.id)));
      await repo.update(seed.copyWith(notes: 'new'));
      expect(
        (await tool('propose_note', {
          'action': 'edit',
          'revision': read['revision'],
          'article_ref': articleRef,
          'title': 'x',
        }))['status'],
        'revision_conflict',
      );
      expect(editor.drafts, isEmpty);
    },
  );
  testWidgets(
    'expanding a comparison keeps the decision row above the floating composer',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(384, 853);
      addTearDown(tester.view.reset);
      const insets = EdgeInsets.fromLTRB(16, 100, 16, 164);
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      final draft = await tester.runAsync(propose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: Scaffold(
              body: Stack(
                children: [
                  ListView(
                    controller: scroll,
                    padding: insets,
                    children: [
                      const SizedBox(height: 400),
                      NoteReviewCard(editor: editor, draft: draft!),
                    ],
                  ),
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    height: insets.bottom,
                    child: const ColoredBox(color: Colors.white),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pumpAndSettle();
      await tester.tap(find.text('查看完整对比'));
      await tester.pumpAndSettle();
      expect(find.text('收起对比'), findsOneWidget);
      expect(
        tester.getBottomLeft(find.text('确认修改')).dy,
        lessThanOrEqualTo(853 - insets.bottom),
      );
      expect(find.text('确认修改').hitTestable(), findsOneWidget);
      expect(find.text('拒绝').hitTestable(), findsOneWidget);
      expect(repo.getById(seed.id)!.notes, seed.notes);
    },
  );

  testWidgets('a long comparison starts at the first field, not the end', (
    tester,
  ) async {
    const insets = EdgeInsets.fromLTRB(16, 100, 16, 164);
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final paragraph = List.filled(200, '保留的上下文').join('\n');
    final before = seed.copyWith(notes: '原段落\n$paragraph');
    final draft = NoteProposal(
      callId: 'long',
      editId: 'long',
      before: before,
      after: before.copyWith(notes: '新段落\n$paragraph'),
      oldFolder: '',
      newFolder: '',
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(
            body: ListView(
              controller: scroll,
              padding: insets,
              children: [
                const SizedBox(height: 640),
                NoteReviewCard(editor: editor, draft: draft),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    await tester.tap(find.text('查看完整对比'));
    await tester.pumpAndSettle();
    final header = tester.getTopLeft(find.text('笔记正文'));
    expect(header.dy, inInclusiveRange(insets.top, insets.top + 40));
    expect(
      scroll.position.extentAfter,
      greaterThan(scroll.position.viewportDimension),
    );
    expect(repo.getById(seed.id)!.notes, seed.notes);
  });
  testWidgets(
    'chat review on narrow screens expands changes and requires an explicit decision',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 800);
      addTearDown(tester.view.reset);
      await tester.runAsync(propose);
      final record = ChatMessageRecord(
        id: 'message',
        threadId: 'thread',
        role: ChatMessageRole.assistant,
        createdAt: DateTime.now(),
        content: '待确认',
        aiRunId: 'run',
        aiRunOwnerUserId: 'user',
        aiRunOwnerDeviceId: 'device',
        aiRunProtocolVersion: 4,
        aiRunClientToolsVersion: 1,
        aiRunKnowledgeMode: 'hybrid',
      );
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: Scaffold(
              body: ListView(
                padding: const EdgeInsets.all(16),
                children: [ChatNoteCards(record: record)],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('确认修改'), findsOneWidget);
      await tester.tap(find.text('查看完整对比'));
      await tester.pumpAndSettle();
      expect(find.text('收起对比'), findsOneWidget);
      expect(repo.getById(seed.id)!.notes, seed.notes);
      await tester.ensureVisible(find.text('确认修改'));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(find.text('确认修改'));
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();
      expect(repo.getById(seed.id)!.notes, contains('补充内生性'));
      expect(find.text('撤销'), findsOneWidget);
      // A stale route extra must not hide edits made from the conversation.
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: SummaryScreen(article: seed),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('补充内生性分析'), findsOneWidget);
      expect(find.textContaining('原有段落'), findsNothing);
      expect(find.textContaining('新总结', findRichText: true), findsOneWidget);
      expect(find.text('保存的原文'), findsNothing);
      expect(find.text('页面来源（已核对）'), findsNothing);
      expect(repo.getById(seed.id)!.originalText, '页面来源（已核对）');
    },
  );
}
