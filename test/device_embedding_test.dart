import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:memora/data/models/passage.dart';
import 'package:memora/data/models/memory_document.dart';
import 'package:memora/data/services/passage_chunks.dart';
import 'package:memora/data/services/rag_context_builder.dart';
import 'package:memora/data/models/source_platform.dart';
import 'package:memora/data/services/agent_client_tool_api.dart';
import 'package:memora/data/services/agent_client_tool_executor.dart';
import 'package:memora/data/services/agent_client_tool_store.dart';
import 'package:memora/data/services/device_embedding_service.dart';
import 'package:memora/data/services/hosted_ai_capabilities.dart';
import 'package:memora/data/services/index_service.dart';
import 'package:memora/data/services/note_editor.dart';
import 'package:memora/data/services/embedding_service.dart';
import 'package:memora/data/services/retrieval_service.dart';
import 'package:memora/shared/providers/passage_providers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late DeviceEmbeddingService encoder;
  late IndexService index;
  late RetrievalService retrieval;
  final inputs = <String>[];
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const query = '宽松货币政策对垃圾债有什么影响';
  final credit = Article(
    id: 'credit',
    url: 'https://example.org/one',
    source: SourcePlatform.web,
    title: '债市观察',
    summary: '美联储降息将降低企业融资成本，并可能推动高收益债券信用利差收窄。',
    notes: '不发送的附注',
  );
  final recipe = Article(
    id: 'recipe',
    url: 'https://example.org/two',
    source: SourcePlatform.web,
    title: '家常菜',
    originalText: '西红柿炒鸡蛋，油热后倒入蛋液。',
  );
  final articles = [credit, recipe];
  const limits = HostedAgentClientToolsCapabilities(
    version: 1,
    models: ['test'],
    tools: {'local_search', 'read_article'},
    noteEditorAvailable: true,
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

  setUp(() async {
    root = await Directory.systemTemp.createTemp('memora-device-index-');
    Hive.init(root.path);
    inputs.clear();
    encoder = DeviceEmbeddingService();
    index = IndexService();
    retrieval = RetrievalService(embedding: encoder, index: index);
    messenger.setMockMethodCallHandler(DeviceEmbeddingService.channel, (
      call,
    ) async {
      expect(call.method, 'embed');
      final text = call.arguments as String;
      inputs.add(text);
      final v = Float64List(DeviceEmbeddingService.dimensions);
      v[text.contains('西红柿') ? 1 : 0] = 1;
      return v;
    });
  });
  tearDown(() async {
    messenger.setMockMethodCallHandler(DeviceEmbeddingService.channel, null);
    await Hive.close();
    await root.delete(recursive: true);
  });

  test('structured pieces follow the canonical order and preserve Unicode', () {
    final structured = credit.copyWith(
      memory: MemoryDocument.ai(
        overview: '  概述内容 ',
        conclusion: '结论内容',
        keyPoints: const [
          MemoryKeyPoint(id: 'b', order: 2, topic: '乙', content: '文本二'),
          MemoryKeyPoint(id: 'a', order: 1, topic: '甲', content: '文本一'),
        ],
      ),
    );
    final source = PassageSource.fromArticle(structured);
    expect(source.split().map((p) => p.excerpt(source)), [
      '概述内容',
      '甲\n文本一',
      '乙\n文本二',
      '结论内容',
    ]);
    final long = PassageSource('🪐' * 830, '', const []);
    final spans = long.split().toList();
    expect(spans.map((p) => p.excerpt(long).runes.length), [384, 384, 174]);
    expect(spans[0].end - spans[1].start, 112);
    expect(spans.last.end, long.published.length);
    final paragraph = PassageSource(
      "${'甲' * 270}\n\n${'乙' * 450}",
      '',
      const [],
    );
    expect(paragraph.split().first.end, 272);
  });

  test(
    'a parent-only index is upgraded without re-embedding the parent',
    () async {
      final doc = credit.copyWith(
        memory: MemoryDocument.ai(
          overview: '西红柿菜谱',
          keyPoints: const [
            MemoryKeyPoint(id: 'a', order: 0, topic: '配料', content: '西红柿'),
            MemoryKeyPoint(id: 'b', order: 1, topic: '债市', content: '高收益债券'),
          ],
          conclusion: '西红柿炒鸡蛋',
        ),
        originalText: '西红柿原文',
      );
      final old = IndexRecordAdapter().read(_OldIndexReader(doc));
      expect(old.passages, isEmpty);
      await index.put(old);
      final synced = Article.fromJson(doc.toJson());
      expect(synced.originalText, doc.originalText);
      expect(synced.retrievalText, doc.retrievalText);
      await rebuildIndex(
        articles: [synced],
        index: index,
        embedding: encoder,
        isCurrent: () => inputs.length < 2,
      );
      expect((await index.get(doc.id))!.passageFingerprint, isNull);
      inputs.clear();
      await rebuildIndex(articles: [synced], index: index, embedding: encoder);
      expect(inputs, ['西红柿菜谱', '配料\n西红柿', '债市\n高收益债券', '西红柿炒鸡蛋', '西红柿原文']);
      final current = (await index.get(doc.id))!;
      expect(current.vector, old.vector);
      expect(current.passages, hasLength(5));
      final hit = await retrieval.retrieveLocalOnly(query, [synced]);
      expect(hit.matches[doc.id]!.single.label, '要点');
      expect(
        hit.matches[doc.id]!.single.excerpt(PassageSource.fromArticle(synced)),
        contains('高收益债券'),
      );
      inputs.clear();
      await rebuildIndex(
        articles: [synced.copyWith(notes: '新备注')],
        index: index,
        embedding: encoder,
      );
      expect(inputs, isEmpty);
      await rebuildIndex(articles: [], index: index, embedding: encoder);
      expect(await index.count(), 0);
    },
  );

  test(
    'source detail survives semantic search, restart and read_article',
    () async {
      final before = '西红柿炒鸡蛋，油热后倒入蛋液。' * 20;
      final finance = '美联储降息将降低企业融资成本，并可能推动高收益债券信用利差收窄。' * 9;
      final doc = credit.copyWith(
        title: '西红柿',
        summary: '西红柿炒鸡蛋',
        originalText: '$before\n## 债市\n$finance\n## 食谱\n$before',
      );
      final docs = [doc, recipe];
      await rebuildIndex(articles: docs, index: index, embedding: encoder);
      final record = (await index.get(doc.id))!;
      expect(record.passages.length, greaterThanOrEqualTo(3));
      expect(inputs.join(), isNot(contains(doc.notes)));
      await Hive.close();
      index = IndexService();
      retrieval = RetrievalService(embedding: encoder, index: index);
      final semantic = await retrieval.retrieveLocalOnly(query, docs);
      expect(semantic.method, RetrievalMethod.vector);
      expect(semantic.articles.map((a) => a.id), [doc.id]);
      expect(semantic.matches[doc.id]!.single.original, isTrue);
      final context = const RagContextBuilder().build(
        query: query,
        candidates: semantic.articles,
        matches: semantic.matches,
      );
      expect(context.text, contains('高收益债券'));
      expect(context.citationMap.values, contains(doc.id));
      final store = AgentClientToolStore();
      await store.init();
      final executor = AgentClientToolExecutor(
        retrieval: retrieval,
        store: store,
      );
      const binding = AgentToolRunBinding(
        ownerUserId: 'test',
        ownerDeviceId: 'device',
        runId: 'source',
      );
      final editor = await NoteEditor.open(binding);
      await editor.authorize('thread');
      Future<Map<String, dynamic>> execute(
        Article article, {
        String search = query,
        String? ref,
        bool personal = false,
      }) => executor.execute(
        binding: binding,
        editor: editor,
        question: '查阅这篇文章，不要读取备注',
        call: AgentClientToolCall(
          callId: 'lookup',
          tool: ref == null ? 'local_search' : 'read_article',
          arguments: ref == null ? {'query': search} : {'article_ref': ref},
          status: 'claimed',
          leaseEpoch: '1',
          remainingResultBytes: 65536,
          leaseExpiresAt: null,
          createdAt: DateTime.utc(2026),
        ),
        articles: [article],
        capabilities: limits,
        personalContext: personal,
      );
      final byWord = await execute(doc, search: '高收益债券');
      expect(jsonEncode(byWord), contains('高收益债券'));
      expect(jsonEncode(byWord), isNot(contains(doc.notes)));
      final response = await execute(doc);
      final ref = (response['results'] as List).single['article_ref'] as String;
      final read = await execute(doc, ref: ref);
      expect((read['sections'] as List).first['text'], contains('高收益债券'));
      expect(jsonEncode(response), contains('高收益债券'));
      expect(jsonEncode([response, read]), isNot(contains(doc.notes)));
      expect(
        jsonEncode(await execute(doc, personal: true)),
        isNot(contains('高收益债券')),
      );
      final changed = doc.copyWith(originalText: '西红柿新食谱');
      expect((await execute(changed, ref: ref))['status'], 'not_found');
      expect(
        (await retrieval.retrieveLocalOnly(query, [changed])).matches,
        isEmpty,
      );
      inputs.clear();
      await rebuildIndex(articles: [changed], index: index, embedding: encoder);
      expect(inputs, [changed.originalText]);
      expect((await index.get(doc.id))!.passages, hasLength(1));
    },
  );

  test(
    'keyword fallback finds original even with summary and no index',
    () async {
      messenger.setMockMethodCallHandler(DeviceEmbeddingService.channel, null);
      final doc = credit.copyWith(
        originalText: "${'甲' * 380}跨段编码K318${'乙' * 480}",
      );
      final found = await retrieval.retrieveLocalOnly('跨段编码K318', [doc]);
      expect(found.method, RetrievalMethod.keyword);
      final hit = found.matches[doc.id]!.single;
      expect(hit.excerpt(PassageSource.fromArticle(doc)), contains('跨段编码K318'));
      expect(
        (await retrieval.retrieveLocalOnly(doc.notes, [doc])).articles,
        isEmpty,
      );
    },
  );

  test(
    'startup and sync refresh backfill the device index automatically',
    () async {
      if (!Hive.isAdapterRegistered(Article.typeId)) {
        Hive.registerAdapter(ArticleAdapter());
      }
      if (!Hive.isAdapterRegistered(1)) {
        Hive.registerAdapter(SourcePlatformAdapter());
      }
      final container = ProviderContainer(
        overrides: [hiveInitProvider.overrideWith((ref) async {})],
      );
      try {
        final repo = await container.read(articleRepositoryProvider.future);
        await repo.add(credit);
        final box = await container.read(indexServiceProvider).openBox();
        final first = box.watch(key: credit.id).first;
        container.read(deviceIndexMaintenanceProvider);
        await first.timeout(const Duration(seconds: 5));
        expect(box.get(credit.id)?.model, DeviceEmbeddingService.modelId);
        final second = box.watch(key: recipe.id).first;
        await repo.add(recipe);
        container.invalidate(articlesProvider);
        await second.timeout(const Duration(seconds: 5));
        expect(inputs, hasLength(2));
        expect(box.length, 2);
      } finally {
        container.dispose();
      }
    },
  );

  test(
    'semantic-only local_search and hybrid RRF work from persisted device vectors',
    () async {
      expect(
        await rebuildIndex(
          articles: articles,
          index: index,
          embedding: encoder,
        ),
        2,
      );
      expect(inputs.join(), isNot(contains('不发送的附注')));
      await Hive.close();
      index = IndexService();
      retrieval = RetrievalService(embedding: encoder, index: index);
      final semantic = await retrieval.retrieveLocalOnly(query, articles);
      expect(semantic.method, RetrievalMethod.vector);
      expect(semantic.articles.single.id, credit.id);
      final hybrid = await retrieval.retrieveLocalOnly('美联储降息', articles);
      expect(hybrid.method, RetrievalMethod.hybrid);
      expect(hybrid.articles.first.id, credit.id);
      final store = AgentClientToolStore();
      await store.init();
      final executor = AgentClientToolExecutor(
        retrieval: retrieval,
        store: store,
      );
      final response = await executor.execute(
        binding: const AgentToolRunBinding(
          ownerUserId: 'test',
          ownerDeviceId: 'device',
          runId: 'run',
        ),
        call: AgentClientToolCall(
          callId: 'one',
          tool: 'local_search',
          arguments: const {'query': query},
          status: 'claimed',
          leaseEpoch: '1',
          remainingResultBytes: 65536,
          leaseExpiresAt: null,
          createdAt: DateTime.utc(2026),
        ),
        articles: articles,
        capabilities: limits,
      );
      expect(response['status'], 'ok');
      expect(jsonEncode(response), contains('高收益债券'));
      expect(jsonEncode(response), isNot(contains('不发送的附注')));
      expect(jsonEncode(response), isNot(contains('鸡蛋')));
    },
  );

  test(
    'backfill skips unchanged and pending records, removes orphans and rejects stale work',
    () async {
      await rebuildIndex(articles: articles, index: index, embedding: encoder);
      await rebuildIndex(articles: articles, index: index, embedding: encoder);
      expect(inputs, hasLength(2));
      final changed = credit.copyWith(title: '新标题');
      final stale = await retrieval.retrieveLocalOnly(query, [changed]);
      expect(stale.method, RetrievalMethod.none);
      final pending = recipe.copyWith(
        processingStatus: ProcessingStatus.pending,
      );
      await rebuildIndex(
        articles: [changed, pending],
        index: index,
        embedding: encoder,
      );
      expect(inputs, hasLength(4));
      expect(await index.get(recipe.id), isNull);
      final record = await index.get(credit.id);
      await rebuildIndex(
        articles: [credit],
        index: index,
        embedding: encoder,
        isCurrent: () => inputs.length == 4,
      );
      expect((await index.get(credit.id))!.fingerprint, record!.fingerprint);
    },
  );

  test(
    'missing runtime and malformed output fall back to local keywords',
    () async {
      for (final vector in [
        Float64List(3),
        Float64List(512),
        Float64List(512)..[0] = double.nan,
        null,
      ]) {
        messenger.setMockMethodCallHandler(
          DeviceEmbeddingService.channel,
          vector == null ? null : (call) async => vector,
        );
        final result = await retrieval.retrieveLocalOnly('美联储', articles);
        expect(result.method, RetrievalMethod.keyword);
        expect(result.articles.single.id, credit.id);
      }
    },
  );
}

/// Mirrors the four pre-passage Hive fields.
class _OldIndexReader extends Fake implements BinaryReader {
  final Article article;
  _OldIndexReader(this.article);
  int field = -2;
  @override
  int readByte() => ++field < 0 ? 4 : field;
  @override
  dynamic read([int? typeId]) => switch (field) {
    0 => article.id,
    1 => DeviceEmbeddingService.modelId,
    2 => contentFingerprint(article.title, article.retrievalText, article.tags),
    3 => Float64List(DeviceEmbeddingService.dimensions)..[1] = 1,
    _ => throw StateError('unexpected field'),
  };
}
