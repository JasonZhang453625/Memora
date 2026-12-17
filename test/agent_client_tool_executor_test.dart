import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:memora/data/repositories/passage_repository.dart';
import 'package:memora/data/services/sync_apply_service.dart';
import 'package:memora/data/services/sync_outbox_service.dart';
import 'package:memora/data/services/sync_protocol.dart';
import 'package:memora/shared/providers/passage_providers.dart';
import 'package:memora/shared/providers/sync_providers.dart';
import 'package:hive/hive.dart';
import 'package:memora/data/models/memory_document.dart';
import 'package:memora/data/models/passage.dart';
import 'package:memora/data/models/source_platform.dart';
import 'package:memora/data/services/agent_client_tool_api.dart';
import 'package:memora/data/services/agent_client_tool_executor.dart';
import 'package:memora/data/services/agent_client_tool_store.dart';
import 'package:memora/data/services/embedding_service.dart';
import 'package:memora/data/services/hosted_ai_capabilities.dart';
import 'package:memora/data/services/index_service.dart';
import 'package:memora/data/services/note_editor.dart';
import 'package:memora/data/services/recall_policy.dart';
import 'package:memora/data/services/retrieval_service.dart';
import 'package:memora/features/reader/note_body_session.dart';

void main() {
  late Directory directory;
  late AgentClientToolStore store;
  late AgentClientToolExecutor executor;
  const binding = AgentToolRunBinding(
    ownerUserId: 'user-a',
    ownerDeviceId: 'device-a',
    runId: 'run-a',
  );
  const capabilities = HostedAgentClientToolsCapabilities(
    noteEditorAvailable: true,
    personalContextAvailable: true,
    version: 1,
    models: ['mimo-v2.5'],
    tools: {'local_search', 'read_article'},
    maxTotalCalls: 6,
    maxLocalSearchCalls: 4,
    maxReadArticleCalls: 4,
    maxResultBytes: 65536,
    leaseSeconds: 60,
    waitSeconds: 600,
    wallSeconds: 900,
    localSearch: HostedAgentLocalSearchLimits(
      maxResults: 5,
      maxSnippetsPerResult: 2,
      maxResultBytes: 16384,
      maxResultTokens: 1200,
    ),
    readArticle: HostedAgentClientToolResultLimits(
      maxResultBytes: 24576,
      maxResultTokens: 4000,
    ),
  );

  Article article({String? title}) => Article(
    id: 'secret-real-id',
    url: 'https://secret.example/article',
    title: title ?? 'https://secret.example/article',
    source: SourcePlatform.web,
    notes: 'private note must never leave device',
    tags: const ['private-tag'],
    localFilePath: r'C:\Users\owner\secret.pdf',
    memory: MemoryDocument.ai(
      overview:
          r'Overview references https://leak.example and C:\vault\private.txt',
      keyPoints: const [
        MemoryKeyPoint(
          id: 'point-1',
          order: 1,
          topic: 'Topic',
          content: 'Useful local evidence without identifiers.',
        ),
      ],
      conclusion: 'Conclusion.',
    ),
  );

  AgentClientToolCall call(String tool, Map<String, dynamic> arguments) =>
      AgentClientToolCall(
        callId: 'call-1',
        tool: tool,
        arguments: arguments,
        status: 'claimed',
        leaseEpoch: '1',
        remainingResultBytes: 65536,
        leaseExpiresAt: null,
        createdAt: DateTime.utc(2026),
      );

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('memora-agent-executor-');
    Hive.init(directory.path);
    store = AgentClientToolStore();
    await store.init();
    executor = AgentClientToolExecutor(
      retrieval: _FakeRetrievalService(),
      store: store,
    );
  });

  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  test(
    'follow-up tools on a personal turn stay on published revisions',
    () async {
      final editor = await NoteEditor.open(binding);
      await editor.authorize('thread');
      final saved = Article(
        id: 'garden',
        source: SourcePlatform.web,
        url: 'https://example.org/soil',
        title: 'Garden drainage',
        summary: 'Drainage through sandy soil.',
        notes: 'Private drainage notes',
      );
      Future<Map> run(
        String tool,
        Map<String, dynamic> args,
        List<Article> items,
      ) => executor.execute(
        binding: binding,
        call: call(tool, args),
        articles: items,
        capabilities: capabilities,
        editor: editor,
        personalContext: true,
      );
      final found = await run(
        'local_search',
        {'query': 'drainage'},
        [
          saved,
          saved.copyWith(id: 'note', source: SourcePlatform.local),
          saved.copyWith(id: 'file', localFilePath: 'local.pdf'),
          saved.copyWith(id: 'sensitive', summary: 'Drainage account password'),
          saved.copyWith(id: 'removed', summaryFeedback: -1),
        ],
      );
      final row = (found['results'] as List).single;
      expect(jsonEncode(row), contains('sandy soil'));
      expect(jsonEncode(row), isNot(contains('Private')));
      final args = <String, dynamic>{'article_ref': row['article_ref']};
      expect((await run('read_article', args, [saved]))['status'], 'ok');
      final replaced = saved.copyWith(summary: 'New material.');
      expect(
        (await run('read_article', args, [replaced]))['status'],
        'not_found',
      );
      await expectLater(
        run('read_note', {...args, 'field': 'text'}, [saved]),
        throwsFormatException,
      );
    },
  );

  test(
    'combined context keeps automatic lookup private and permits a reviewed edit',
    () async {
      final editor = await NoteEditor.open(binding);
      final article = Article(
        id: 'ceramics',
        title: 'Garden drainage',
        source: SourcePlatform.web,
        url: 'https://example.org/soil',
        summary: 'Sandy soil.',
        notes: 'My original note',
      );
      final combined = HostedAgentClientToolsCapabilities(
        version: 1,
        models: capabilities.models,
        tools: capabilities.tools,
        noteEditorAvailable: true,
        personalContextAvailable: true,
        combinedContextNoteTools: true,
        maxTotalCalls: 6,
        maxLocalSearchCalls: 4,
        maxReadArticleCalls: 4,
        maxResultBytes: 65536,
        leaseSeconds: 60,
        waitSeconds: 600,
        wallSeconds: 900,
        localSearch: capabilities.localSearch,
        readArticle: capabilities.readArticle,
      );
      Future<Map> run(String tool, Map<String, dynamic> args) =>
          executor.execute(
            binding: binding,
            call: call(tool, args),
            articles: [article],
            capabilities: combined,
            question: '修改这篇文章的备注',
            personalContext: true,
            editor: editor,
          );
      final lookup = await run('local_search', {
        'query': article.title,
        'published_title': true,
        'revision': articleRevision(article),
      });
      expect(jsonEncode(lookup), isNot(contains(article.notes)));
      final result = await run('local_search', {'query': 'drainage'});
      final ref = result['results'].single['article_ref'];
      final args = <String, dynamic>{'article_ref': ref, 'field': 'text'};
      expect((await run('read_note', args))['status'], 'denied');
      await editor.authorize('thread');
      final read = await run('read_note', args);
      expect(read['text'], article.notes);
      final draft = await run('propose_note', {
        'action': 'edit',
        'article_ref': ref,
        'revision': read['revision'],
        'operations': [
          {'field': 'text', 'type': 'append', 'text': 'New line.'},
        ],
      });
      expect(draft['status'], 'pending_review');
      expect(article.notes, 'My original note');
    },
  );

  test(
    'title lookup needs one unchanged published source and ignores notes',
    () async {
      final editor = await NoteEditor.open(binding);
      await editor.authorize('thread');
      final saved = Article(
        id: 'article-a',
        title: 'Rain gardens',
        url: 'https://example.org/gardens',
        summary: 'Plant native grasses.',
        source: SourcePlatform.web,
        notes: 'private comment',
      );
      final arguments = {
        'query': saved.title,
        'published_title': true,
        'revision': articleRevision(saved),
      };
      Future<Map> lookup(List<Article> articles) => executor.execute(
        binding: binding,
        call: call('local_search', arguments),
        articles: articles,
        capabilities: capabilities,
        editor: editor,
      );
      final result = await lookup([saved]);
      expect(result['status'], 'ok');
      expect(jsonEncode(result), contains('native grasses'));
      expect(jsonEncode(result), isNot(contains('private comment')));
      for (final items in <List<Article>>[
        [],
        [saved, saved.copyWith(id: 'article-b')],
        [saved.copyWith(id: 'replacement')],
        [saved.copyWith(url: 'https://example.org/another-source')],
        [saved.copyWith(summary: 'Replacement body')],
        [saved.copyWith(source: SourcePlatform.local)],
        [saved.copyWith(summaryFeedback: -1)],
      ]) {
        expect((await lookup(items))['status'], 'empty');
      }
    },
  );

  test(
    'edited note survives outbox, sync apply, Hive restart and real local_search',
    () async {
      Hive.registerAdapter(ArticleAdapter());
      Hive.registerAdapter(SourcePlatformAdapter());
      final container = ProviderContainer(
        overrides: [
          hiveInitProvider.overrideWith((ref) async {}),
          embeddingServiceProvider.overrideWithValue(null),
        ],
      );
      final notifier = container.read(articlesProvider.notifier);
      await container.read(articleRepositoryProvider.future);
      final note = Article(
        id: 'note-id',
        url: '',
        source: SourcePlatform.local,
        title: '周会纪要',
        hasCustomTitle: true,
        tags: ['项目'],
        folderId: 'folder-1',
        notes: '保密备注',
        originalText: '网页原文',
        memory: MemoryDocument.legacyMarkdown(body: '公开的 AI 总结'),
      );
      await notifier.add(note);
      final session = await NoteBodySession.open(note, notifier);
      session.controller.text = '讨论重点\n下周测试深海传感器 · 保密备注';
      await session.flushDraft();
      final localRepo = await container.read(articleRepositoryProvider.future);
      expect(localRepo.search('深海传感器'), isEmpty);
      expect(await session.commit(), isTrue);
      session.dispose();
      const account = 'test-account';
      final pending = await container
          .read(syncOutboxProvider)
          .pending(accountId: account);
      final record = pending.single;
      expect(record.collection, SyncCollections.articles);
      final event = {
        'collection': record.collection,
        'itemId': record.itemId,
        'op': record.operation.name,
        'revision': 1,
        'protocolVersion': SyncProtocol.protocolVersion,
        'payloadFormat': SyncProtocol.payloadFormat,
        'payload': SyncProtocol.wrapPayload(
          accountId: account,
          collection: record.collection,
          itemId: record.itemId,
          data: record.payload!,
        ),
      };
      container.dispose();
      await Hive.close();
      Hive.init('${directory.path}/second-device');
      final applied = await SyncApplyService(outbox: SyncOutboxService())
          .applyEvents([
            jsonDecode(jsonEncode(event)) as Map<String, dynamic>,
          ], accountId: account);
      expect(applied.applied, 1);
      await Hive.close();
      final repo = HiveArticleRepository();
      await repo.init();
      final restored = repo.search('深海传感器').single;
      expect(restored.memory?.body, '公开的 AI 总结');
      expect(restored.originalText, '网页原文');
      expect(restored.link, isEmpty);
      expect(restored.hasCustomTitle, isTrue);
      expect(restored.title, note.title);
      expect(restored.tags, note.tags);
      expect(restored.folderId, note.folderId);
      expect(restored.notes, contains('深海传感器'));
      expect(repo.search('旧计划'), isEmpty);
      expect(repo.search('保密备注'), hasLength(1));
      expect(repo.search('memora://'), isEmpty);

      final secondStore = AgentClientToolStore();
      await secondStore.init();
      final embedding = _CountingEmbeddingService();
      final local = AgentClientToolExecutor(
        store: secondStore,
        retrieval: RetrievalService(
          embedding: embedding,
          index: IndexService(),
        ),
      );
      Future<Map<String, dynamic>> run(
        String tool,
        Map<String, dynamic> args,
      ) => local.execute(
        binding: binding,
        call: call(tool, args),
        articles: repo.getAll(),
        capabilities: capabilities,
      );
      expect(
        (await run('local_search', {'query': '深海传感器'}))['status'],
        'empty',
      );
      final result = await run('local_search', {'query': '公开的 AI 总结'});
      expect(result['status'], 'ok');
      expect(jsonEncode(result), contains('公开的 AI 总结'));
      final reference = (result['results'] as List).single['article_ref'];
      final read = await run('read_article', {'article_ref': reference});
      expect(jsonEncode(read), contains('公开的 AI 总结'));
      for (final response in [result, read]) {
        expect(jsonEncode(response), isNot(contains('保密备注')));
        expect(jsonEncode(response), isNot(contains('memora://')));
      }
      expect((await run('local_search', {'query': '保密备注'}))['status'], 'empty');
      final journal = await NoteEditor.open(binding);
      await journal.authorize('thread');
      await expectLater(
        run('read_note', {'article_ref': reference, 'field': 'text'}),
        throwsFormatException,
      );
      final ordinary = await local.execute(
        binding: binding,
        question: '查找文章内容',
        call: call('read_note', {'article_ref': reference, 'field': 'text'}),
        articles: repo.getAll(),
        capabilities: capabilities,
        editor: journal,
      );
      expect(ordinary['status'], 'denied');
      final blind = await local.execute(
        binding: binding,
        question: '查找文章内容',
        call: call('local_search', {'query': '保密备注'}),
        articles: repo.getAll(),
        capabilities: capabilities,
        editor: journal,
      );
      expect(blind['status'], 'empty');
      final privateRead = await local.execute(
        question: '阅读我的手写备注',
        binding: binding,
        call: call('read_note', {'article_ref': reference, 'field': 'text'}),
        articles: repo.getAll(),
        capabilities: capabilities,
        editor: journal,
      );
      expect(privateRead['text'], restored.notes);
      expect(embedding.calls, 0);
    },
  );

  test(
    'note editor can find a handwritten note, read it and stage only a local draft',
    () async {
      final journal = await NoteEditor.open(binding);
      final note = Article(
        id: 'sample-note',
        title: '第一篇',
        url: '',
        source: SourcePlatform.local,
        notes: '小行星轨道稳定性。',
      );
      Future<Map<String, dynamic>> run(
        String name,
        Map<String, dynamic> args,
      ) async {
        final output = await executor.execute(
          binding: binding,
          call: call(name, args),
          articles: [note],
          capabilities: capabilities,
          editor: journal,
        );
        validateAgentClientToolResult(
          tool: name,
          argumentsJson: jsonEncode(args),
          result: output,
        );
        return output;
      }

      expect(
        (await run('propose_note', {
          'action': 'create',
          'title': '无授权',
        }))['status'],
        'denied',
      );
      await journal.authorize('thread');
      final search = await run('local_search', {'query': '轨道'});
      expect(jsonEncode(search), isNot(contains('稳定性')));
      final reference = (search['results'] as List).single['article_ref'];
      final read = await run('read_note', {
        'article_ref': reference,
        'field': 'text',
      });
      expect(read['text'], note.notes);
      final result = await run('propose_note', {
        'action': 'edit',
        'article_ref': reference,
        'revision': read['revision'],
        'operations': [
          {'field': 'text', 'type': 'append', 'text': '继续观察。'},
        ],
      });
      expect(result['status'], 'pending_review');
      expect(journal.drafts.single.after.notes, '小行星轨道稳定性。继续观察。');
      expect(note.notes, '小行星轨道稳定性。');
      expect(jsonEncode(result), isNot(contains('继续观察')));
    },
  );

  test('local_search emits only whitelisted bounded evidence', () async {
    final result = await executor.execute(
      binding: binding,
      call: call('local_search', {'query': 'local evidence'}),
      articles: [article()],
      capabilities: capabilities,
    );
    final encoded = jsonEncode(result);

    expect(result['status'], 'ok');
    expect(utf8.encode(encoded).length, lessThanOrEqualTo(16384));
    expect(encoded, isNot(contains('secret-real-id')));
    expect(encoded, isNot(contains('secret.example')));
    expect(encoded, isNot(contains('private note')));
    expect(encoded, isNot(contains('private-tag')));
    expect(encoded, isNot(contains(r'C:\Users')));
    final item = ((result['results'] as List).single as Map);
    expect(item.keys.toSet(), {'article_ref', 'title', 'snippets'});
    expect(item['title'], 'Saved article');
  });

  test(
    'read_article accepts only a same-run ref and uses 24KiB hard cap',
    () async {
      final search = await executor.execute(
        binding: binding,
        call: call('local_search', {'query': 'evidence'}),
        articles: [article(title: 'Readable title')],
        capabilities: capabilities,
      );
      final reference =
          (((search['results'] as List).single as Map)['article_ref']
              as String);
      final read = await executor.execute(
        binding: binding,
        call: call('read_article', {'article_ref': reference}),
        articles: [article(title: 'Readable title')],
        capabilities: capabilities,
      );
      expect(read['status'], 'ok');
      expect(utf8.encode(jsonEncode(read)).length, lessThanOrEqualTo(24576));

      final wrongRun = await executor.execute(
        binding: const AgentToolRunBinding(
          ownerUserId: 'user-a',
          ownerDeviceId: 'device-a',
          runId: 'run-b',
        ),
        call: call('read_article', {'article_ref': reference}),
        articles: [article(title: 'Readable title')],
        capabilities: capabilities,
      );
      expect(wrongRun['status'], 'not_found');
    },
  );

  test(
    'run-wide byte remainder bounds output and fails closed when tiny',
    () async {
      final bounded = AgentClientToolCall(
        callId: 'call-budget',
        tool: 'local_search',
        arguments: const {'query': 'local evidence'},
        status: 'claimed',
        leaseEpoch: '2',
        remainingResultBytes: 256,
        leaseExpiresAt: null,
        createdAt: DateTime.utc(2026),
      );
      final result = await executor.execute(
        binding: binding,
        call: bounded,
        articles: [article(title: 'Readable title')],
        capabilities: capabilities,
      );
      expect(utf8.encode(jsonEncode(result)).length, lessThanOrEqualTo(256));

      final exhausted = AgentClientToolCall(
        callId: 'call-exhausted',
        tool: 'local_search',
        arguments: const {'query': 'second-hop private excerpt'},
        status: 'claimed',
        leaseEpoch: '3',
        remainingResultBytes: 1,
        leaseExpiresAt: null,
        createdAt: DateTime.utc(2026),
      );
      await expectLater(
        executor.execute(
          binding: binding,
          call: exhausted,
          articles: [article()],
          capabilities: capabilities,
        ),
        throwsA(isA<AgentClientToolBudgetExhausted>()),
      );
    },
  );

  test(
    'multi-hop local_search never calls a configured embedding API',
    () async {
      final embedding = _CountingEmbeddingService();
      final localExecutor = AgentClientToolExecutor(
        retrieval: RetrievalService(
          embedding: embedding,
          index: IndexService(),
        ),
        store: store,
      );
      for (final query in ['local evidence', 'Useful local evidence']) {
        await localExecutor.execute(
          binding: binding,
          call: call('local_search', {'query': query}),
          articles: [article(title: 'Local evidence')],
          capabilities: capabilities,
        );
      }
      expect(embedding.calls, 0);
    },
  );
}

class _FakeRetrievalService extends RetrievalService {
  _FakeRetrievalService()
    : super(
        embedding: EmbeddingService(baseUrl: '', apiKey: '', model: ''),
        index: IndexService(),
      );

  @override
  Future<RetrievalResult> retrieveLocalOnly(
    String query,
    List<Article> articles,
  ) async {
    return RetrievalResult(
      articles: articles,
      method: RetrievalMethod.keyword,
      duration: Duration.zero,
      candidateIds: articles.map((article) => article.id).toList(),
    );
  }
}

class _CountingEmbeddingService extends EmbeddingService {
  int calls = 0;

  _CountingEmbeddingService()
    : super(
        baseUrl: 'https://embedding.example',
        apiKey: 'configured-secret',
        model: 'remote-embedding',
      );

  @override
  Future<EmbeddingResult?> embed(String text) async {
    calls++;
    return const EmbeddingResult(vector: [1], model: 'remote-embedding');
  }
}
