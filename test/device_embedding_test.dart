import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:memora/data/models/passage.dart';
import 'package:memora/data/models/source_platform.dart';
import 'package:memora/data/services/agent_client_tool_api.dart';
import 'package:memora/data/services/agent_client_tool_executor.dart';
import 'package:memora/data/services/agent_client_tool_store.dart';
import 'package:memora/data/services/device_embedding_service.dart';
import 'package:memora/data/services/hosted_ai_capabilities.dart';
import 'package:memora/data/services/index_service.dart';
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
        capabilities: const HostedAgentClientToolsCapabilities(
          version: 1,
          models: ['test'],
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
        ),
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
