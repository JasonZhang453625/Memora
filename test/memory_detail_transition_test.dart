import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:memora/config/routes.dart';
import 'package:memora/config/theme.dart';
import 'package:memora/data/models/folder.dart';
import 'package:memora/data/models/memory_document.dart';
import 'package:memora/data/models/passage.dart';
import 'package:memora/data/models/source_platform.dart';
import 'package:memora/data/repositories/article_repository.dart';
import 'package:memora/data/services/hosted_ai_service.dart';
import 'package:memora/data/services/processing_queue.dart';
import 'package:memora/data/services/sync_mutation_service.dart';
import 'package:memora/features/home/widgets/passage_card.dart';
import 'package:memora/features/reader/memory_detail_transition.dart';
import 'package:memora/features/reader/summary_screen.dart';
import 'package:memora/shared/providers/auth_provider.dart';
import 'package:memora/shared/providers/connectivity_provider.dart';
import 'package:memora/shared/providers/passage_providers.dart';
import 'package:memora/shared/providers/pipeline_provider.dart';
import 'package:memora/shared/providers/settings_providers.dart';
import 'package:memora/shared/providers/sync_providers.dart';
import 'package:memora/shared/providers/user_guide_provider.dart';

class _Repo implements ArticleRepository {
  final items = <String, Article>{};

  @override
  List<Article> getAll() => items.values.toList();

  @override
  Article? getById(String id) => items[id];

  @override
  Future<void> add(Article article) async => items[article.id] = article;

  @override
  Future<void> update(Article article) => add(article);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoSync implements SyncMutationService {
  @override
  Future<void> upsert({
    required String collection,
    required String itemId,
    required Map<String, dynamic> payload,
    String? accountId,
    int? baseEntityRevision,
    Map<String, dynamic>? basePayload,
  }) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Folders extends FoldersNotifier {
  _Folders(super.ref) {
    state = AsyncData([Folder(id: 'reading', name: '阅读')]);
  }
}

Article _completedArticle() => Article(
  id: 'detail-transition-1',
  url: 'https://example.org/detail-transition',
  title: '回忆转场记忆卡片',
  source: SourcePlatform.web,
  processingStatus: ProcessingStatus.completed,
  folderId: 'reading',
  memory: MemoryDocument.ai(
    overview: '这是一条用于验证进入详情动效的记忆。',
    keyPoints: const [],
    conclusion: '保持无模糊的平滑过渡。',
  ),
);

Future<GoRouter> _mountKnowledgePage(WidgetTester tester) async {
  tester.view.physicalSize = const Size(384, 853);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  final repo = _Repo();
  await repo.add(_completedArticle());

  final container = ProviderContainer(
    overrides: [
      hiveInitProvider.overrideWith((ref) => Completer<void>().future),
      articleRepositoryProvider.overrideWith((ref) async => repo),
      syncMutationProvider.overrideWithValue(_NoSync()),
      foldersProvider.overrideWith((ref) => _Folders(ref)),
      languageIndexProvider.overrideWithValue(1),
      currentSessionProvider.overrideWithValue(null),
      memorySortNewestFirstProvider.overrideWithValue(true),
      showUserGuideProvider.overrideWithValue(false),
      connectivityProvider.overrideWith((ref) => Stream.value(true)),
      summaryAiGatewayProvider.overrideWithValue(
        HostedAiService(
          getSession: () => null,
          refreshSession: () async => null,
          model: 'test',
          purpose: HostedAiPurpose.summary,
          supportsArticleSummary: true,
        ),
      ),
      processingQueueProvider.overrideWith(
        (ref) => ProcessingQueue(
          getArticles: repo.getAll,
          canProcess: (_) => false,
          save: ref.read(articlesProvider.notifier).saveQueueState,
          prepareRetry: (a) async => a.copyWith(retryCount: a.retryCount + 1),
          process: (a) async => a,
        ),
      ),
    ],
  );
  addTearDown(container.dispose);

  final router = createAppRouter();
  addTearDown(router.dispose);
  router.go(AppRoutes.knowledge);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        routerConfig: router,
        theme: AppTheme.lightTheme,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return router;
}

void main() {
  testWidgets(
    'card tap fades out memory page without blur and enters detail more slowly',
    (tester) async {
      final router = await _mountKnowledgePage(tester);

      await tester.tap(find.byType(ArticleCard));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      final summary = find.byType(SummaryScreen);
      expect(summary, findsOneWidget);

      final veil = find.byKey(MemoryDetailTransition.veilKey);
      final content = find.byKey(MemoryDetailTransition.contentKey);
      expect(veil, findsOneWidget);
      expect(content, findsOneWidget);

      // Pure fade-out with no blur filter on the page transition.
      expect(
        find.ancestor(of: summary, matching: find.byType(ImageFiltered)),
        findsNothing,
      );
      expect(
        find.ancestor(of: summary, matching: find.byType(BackdropFilter)),
        findsNothing,
      );

      final veilAt100ms = tester.widget<ColoredBox>(veil).color.a;
      expect(veilAt100ms, inExclusiveRange(0.0, 1.0));
      expect(tester.widget<Opacity>(content).opacity, 0.0);

      // At 320ms (past the old 280ms default duration), the detail page is
      // still gliding in smoothly while the memory list veil has finished.
      await tester.pump(const Duration(milliseconds: 220));
      expect(tester.widget<ColoredBox>(veil).color.a, 1.0);
      expect(
        tester.widget<Opacity>(content).opacity,
        inExclusiveRange(0.0, 1.0),
      );
      expect(tester.getTopLeft(summary).dx, greaterThan(0.0));

      await tester.pumpAndSettle();
      expect(tester.widget<Opacity>(content).opacity, 1.0);
      expect(tester.getTopLeft(summary), Offset.zero);

      // Popping back fades the detail page out cleanly and restores the card.
      router.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        tester.widget<Opacity>(content).opacity,
        inExclusiveRange(0.0, 1.0),
      );

      await tester.pumpAndSettle();
      expect(find.byType(SummaryScreen), findsNothing);
      expect(find.byType(ArticleCard), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('reduced motion opens memory detail immediately', (tester) async {
    tester.binding.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(
      tester.binding.platformDispatcher.clearAccessibilityFeaturesTestValue,
    );

    await _mountKnowledgePage(tester);

    await tester.tap(find.byType(ArticleCard));
    await tester.pump();

    expect(find.byType(SummaryScreen), findsOneWidget);
    expect(find.byKey(MemoryDetailTransition.veilKey), findsNothing);
    expect(find.byKey(MemoryDetailTransition.contentKey), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
