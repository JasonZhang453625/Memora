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
import 'package:memora/data/services/auth_service.dart';
import 'package:memora/data/services/hosted_ai_service.dart';
import 'package:memora/data/services/processing_queue.dart';
import 'package:memora/data/services/sync_mutation_service.dart';
import 'package:memora/features/add_passage/add_passage_screen.dart';
import 'package:memora/features/home/widgets/passage_card.dart';
import 'package:memora/features/reader/summary_screen.dart';
import 'package:memora/shared/providers/auth_provider.dart';
import 'package:memora/shared/providers/connectivity_provider.dart';
import 'package:memora/shared/providers/passage_providers.dart';
import 'package:memora/shared/providers/pipeline_provider.dart';
import 'package:memora/shared/providers/settings_providers.dart';
import 'package:memora/shared/providers/sync_providers.dart';
import 'package:memora/shared/providers/user_guide_provider.dart';
import 'package:memora/shared/widgets/glass_toast.dart';
import 'package:memora/shared/widgets/memora_wave.dart';
import 'package:memora/shared/widgets/memory_activity.dart';
import 'package:memora/shared/widgets/summary_ready_host.dart';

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

class _SignedOut extends AuthService {
  @override
  Future<AuthSession?> loadSession() async => null;
}

ProviderContainer _container(
  _Repo repo, {
  bool combined = false,
  bool newest = true,
}) {
  return ProviderContainer(
    overrides: [
      hiveInitProvider.overrideWith((ref) => Completer<void>().future),
      articleRepositoryProvider.overrideWith((ref) async => repo),
      syncMutationProvider.overrideWithValue(_NoSync()),
      foldersProvider.overrideWith((ref) => _Folders(ref)),
      languageIndexProvider.overrideWithValue(1),
      currentSessionProvider.overrideWithValue(null),
      memorySortNewestFirstProvider.overrideWithValue(newest),
      showUserGuideProvider.overrideWithValue(false),
      connectivityProvider.overrideWith((ref) => Stream.value(true)),
      summaryAiGatewayProvider.overrideWithValue(
        HostedAiService(
          getSession: () => null,
          refreshSession: () async => null,
          model: 'test',
          purpose: HostedAiPurpose.summary,
          supportsArticleSummary: combined,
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
}

Article _pending(String id) => Article(
  id: id,
  url: 'https://example.org/$id',
  title: '资料 $id',
  source: SourcePlatform.web,
  processingStatus: ProcessingStatus.pending,
);

Article _publish(Article a) => a.copyWith(
  processingStatus: ProcessingStatus.completed,
  processingStage: Article.clearValue,
  title: '记忆的形成',
  folderId: a.folderId ?? 'reading',
  memory: MemoryDocument.ai(
    overview: '概述内容',
    keyPoints: const [],
    conclusion: '结论',
  ),
);

Future<GlassToasterController> _mountFlow(
  WidgetTester tester,
  ProviderContainer container, {
  required GoRouter router,
}) async {
  final notices = GlassToasterController();
  addTearDown(notices.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        routerConfig: router,
        theme: AppTheme.lightTheme,
        builder: (_, child) => GlassToasterOverlay(
          controller: notices,
          child: SummaryReadyHost(router: router, child: child!),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return notices;
}

GoRouter _receiptRouter() {
  final router = GoRouter(
    routes: [
      GoRoute(path: '/', builder: (_, _) => const Scaffold()),
      GoRoute(
        path: '/summary/:id',
        builder: (_, state) =>
            Scaffold(body: Text(state.pathParameters['id']!)),
      ),
    ],
  );
  addTearDown(router.dispose);
  return router;
}

void main() {
  testWidgets('signed out and missing attachments have distinct still states', (
    tester,
  ) async {
    final source = _pending('attachment').copyWith(
      url: 'memora://note/attachment',
      localFilePath: 'files/readme.txt',
      localMimeType: 'text/plain',
      source: SourcePlatform.local,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          languageIndexProvider.overrideWithValue(1),
          authServiceProvider.overrideWith((_) => _SignedOut()),
          summaryAiGatewayProvider.overrideWithValue(null),
          missingSourceFilesProvider.overrideWith((_) => {source.id}),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                MemoryActivity(article: _pending('web')),
                MemoryActivity(article: source),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('已保存到访客资料库'), findsOneWidget);
    expect(find.textContaining('登录后在账号中重新添加'), findsOneWidget);
    expect(find.text('去登录'), findsOneWidget);
    expect(find.text('等待原设备处理'), findsOneWidget);
    expect(find.byType(MemoraWave), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'add returns to its live card, receipt opens exactly that summary',
    (tester) async {
      tester.view.physicalSize = const Size(384, 853);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final repo = _Repo();
      final c = _container(repo, combined: true);
      addTearDown(c.dispose);
      appRouter.go(AppRoutes.knowledge);
      final notifications = await _mountFlow(tester, c, router: appRouter);
      final add = find.byKey(const ValueKey('home-add-button'));
      await tester.tap(add);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      final page = find.byType(AddArticleScreen);
      final filter = find.ancestor(
        of: page,
        matching: find.byType(ImageFiltered),
      );
      expect(tester.getTopLeft(page), Offset.zero);
      expect(tester.getBottomRight(page), const Offset(384, 853));
      final initialBlur = tester.widget<ImageFiltered>(filter);
      expect(initialBlur.enabled, isTrue);
      final content = find.byKey(const ValueKey('add-memory-content'));
      expect(tester.widget<Opacity>(content).opacity, 0);
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.widget<Opacity>(content).opacity, inExclusiveRange(0, 1));
      final field = find
          .descendant(of: page, matching: find.byType(TextField))
          .first;
      final entering = tester.getTopLeft(field);
      expect(
        tester.widget<ImageFiltered>(filter).imageFilter,
        isNot(initialBlur.imageFilter),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<Opacity>(content).opacity, 1);
      expect(tester.widget<ImageFiltered>(filter).enabled, isFalse);
      expect(tester.getTopLeft(page), Offset.zero);
      final settled = tester.getTopLeft(field);
      expect(entering.dx, settled.dx);
      expect(entering.dy - settled.dy, inExclusiveRange(0, 12));
      await tester.enterText(
        find.byType(TextField).first,
        'https://example.org/learning',
      );
      await tester.enterText(find.byType(TextField).last, '我的感想');
      await tester.tap(find.text('保存记忆'));
      await tester.pumpAndSettle();
      final article = repo.items.values.single;
      expect(find.text('等待处理'), findsOneWidget);
      final row = find.byType(ArticleCard);
      expect(
        tester.widget<ArticleCard>(row).arrivalKey?.currentContext,
        isNotNull,
      );
      final height = tester.getSize(row).height;
      final notifier = c.read(articlesProvider.notifier);
      for (final step in {
        ProcessingStage.metadata: '正在打开网页',
        ProcessingStage.content: '正在阅读正文',
        ProcessingStage.summary: '正在生成摘要并归类',
      }.entries) {
        await notifier.saveProgress(
          article.copyWith(
            processingStatus: ProcessingStatus.processing,
            processingStage: step.key,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text(step.value), findsOneWidget);
        expect(find.byType(MemoraWave), findsOneWidget);
        expect(tester.getSize(row).height, closeTo(height, 3));
      }
      await tester.tap(row);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('正在生成摘要并归类'), findsOneWidget);
      expect(find.text('我的感想'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      appRouter.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 320));
      await notifier.saveProgress(_publish(article), started: article);
      expect(c.read(summaryReadyProvider)?.articleId, article.id);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(notifications.items.single.title, '摘要已完成');
      expect(notifications.items.single.description, '记忆的形成');
      await tester.tap(find.text('查看'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<SummaryScreen>(find.byType(SummaryScreen)).article.id,
        article.id,
      );
      expect(repo.items.values.single.folderId, 'reading');
      expect(find.textContaining('建议归入'), findsNothing);
      expect(find.text('移入'), findsNothing);
      expect(notifications.items, isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('a manual folder selected instead of automatic filing is kept', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(384, 853);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repo = _Repo();
    final c = _container(repo, combined: true);
    addTearDown(c.dispose);
    appRouter.go(AppRoutes.knowledge);
    await _mountFlow(tester, c, router: appRouter);
    await tester.tap(find.byKey(const ValueKey('home-add-button')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byType(TextField).first,
      'https://example.org/manual',
    );
    await tester.tap(find.text('标题、标签与文件夹'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('自动归类'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('自动归类'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('阅读'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存记忆'));
    await tester.pumpAndSettle();
    final a = repo.items.values.single;
    expect(a.folderId, 'reading');
    final notifier = c.read(articlesProvider.notifier);
    await notifier.saveProgress(
      a.copyWith(
        processingStatus: ProcessingStatus.processing,
        processingStage: ProcessingStage.summary,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('正在生成摘要'), findsOneWidget);
    expect(find.textContaining('归类'), findsNothing);
    await notifier.saveProgress(
      _publish(a).copyWith(folderId: 'unwanted', suggestedFolderId: 'reading'),
      started: a,
    );
    await tester.pumpAndSettle();
    expect(repo.items.values.single.folderId, 'reading');
    await tester.tap(find.byType(ArticleCard));
    await tester.pumpAndSettle();
    expect(find.textContaining('建议归入'), findsNothing);
    expect(find.text('移入'), findsNothing);
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'saving keeps oldest-first order and offers a way into a filtered note',
    (tester) async {
      tester.view.physicalSize = const Size(384, 853);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final repo = _Repo();
      for (var i = 0; i < 24; i++) {
        await repo.add(
          _pending('seed-$i').copyWith(
            createdAt: DateTime(2025, 1, i + 1),
            processingStatus: ProcessingStatus.completed,
          ),
        );
      }
      final c = _container(repo, newest: false);
      addTearDown(c.dispose);
      appRouter.go(AppRoutes.knowledge);
      final notices = await _mountFlow(tester, c, router: appRouter);
      final add = find.byKey(const ValueKey('home-add-button'));
      Future<void> saveNote(String body) async {
        await tester.tap(add);
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField).last, body);
        await tester.tap(find.text('保存记忆'));
        await tester.pump();
        for (var i = 0; i < 12; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(find.byType(AddArticleScreen), findsNothing);
      }

      await saveNote('末尾可见的新笔记');
      expect(find.text('末尾可见的新笔记').hitTestable(), findsOneWidget);
      expect(c.read(summaryReadyProvider), isNull);
      expect(notices.items, isEmpty);
      c.read(selectedSourceProvider.notifier).state = SourcePlatform.web.name;
      await tester.pumpAndSettle();
      await saveNote('筛选之外的笔记');
      expect(c.read(selectedSourceProvider), SourcePlatform.web.name);
      expect(find.text('筛选之外的笔记'), findsNothing);
      expect(notices.items.map((item) => item.title), ['记忆已保存']);
      expect(find.text('当前筛选结果中未显示'), findsOneWidget);
      await tester.tap(find.text('查看'));
      await tester.pumpAndSettle();
      expect(find.text('筛选之外的笔记'), findsWidgets);
      expect(find.byType(MemoryActivity), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'receipts wait for the keyboard, group bursts and never stack a duplicate route',
    (tester) async {
      final repo = _Repo();
      final a = _pending('one');
      final b = _pending('two');
      await repo.add(a);
      await repo.add(b);
      final c = _container(repo);
      addTearDown(c.dispose);
      addTearDown(tester.view.reset);
      final notices = await _mountFlow(tester, c, router: _receiptRouter());
      final n = c.read(articlesProvider.notifier);
      tester.view.viewInsets = const FakeViewPadding(bottom: 210);
      await tester.pump();
      await n.saveProgress(_publish(a), started: a);
      await n.saveProgress(_publish(b), started: b);
      await tester.pump(const Duration(seconds: 2));
      expect(notices.items, isEmpty);
      tester.view.resetViewInsets();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(notices.items.single.title, '2 条记忆的摘要已完成');
      await tester.tap(find.text('查看最新'));
      await tester.pumpAndSettle();
      expect(find.text('two'), findsOneWidget);
      final old = repo.items['two']!;
      await n.saveQueueState(
        old.copyWith(
          regenerateMemory: true,
          processingStatus: ProcessingStatus.pending,
        ),
      );
      final regenerating = repo.items['two']!;
      await n.saveProgress(_publish(regenerating), started: regenerating);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(notices.items.single.title, '摘要已完成');
      expect(notices.items.single.actionLabel, isNull);
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(notices.items, isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'background completion waits for resume and skips a removed note',
    (tester) async {
      final repo = _Repo();
      final kept = _pending('kept');
      final removed = _pending('removed');
      await repo.add(kept);
      await repo.add(removed);
      final c = _container(repo);
      addTearDown(c.dispose);
      final notices = await _mountFlow(tester, c, router: _receiptRouter());
      final n = c.read(articlesProvider.notifier);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      try {
        await n.saveProgress(_publish(kept), started: kept);
        await n.saveProgress(_publish(removed), started: removed);
        await tester.pump(const Duration(seconds: 6));
        expect(notices.items, isEmpty);
        repo.items.remove(removed.id);
        n.refresh();
        await tester.pump();
      } finally {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
      }
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(notices.items.single.title, '摘要已完成');
      await tester.tap(find.text('查看'));
      await tester.pumpAndSettle();
      expect(find.text('kept'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'saved result remains readable during a classification retry and a replacement',
    (tester) async {
      final repo = _Repo();
      final a = _publish(_pending('retained'));
      await repo.add(a);
      final c = _container(repo);
      addTearDown(c.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(
            home: Scaffold(body: SummaryContent(article: a)),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final n = c.read(articlesProvider.notifier);
      await n.saveQueueState(
        a.copyWith(
          processingStatus: ProcessingStatus.processing,
          processingStage: ProcessingStage.tags,
        ),
      );
      await tester.pump();
      expect(find.text('正在整理标签'), findsOneWidget);
      expect(find.textContaining('概述内容', findRichText: true), findsWidgets);
      await n.saveQueueState(
        a.copyWith(
          processingStatus: ProcessingStatus.failed,
          processingStage: ProcessingStage.folderSuggestion,
          processingError: 'folder: timeout',
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('重试'), findsOneWidget);
      expect(find.textContaining('概述内容', findRichText: true), findsWidgets);
      await n.saveQueueState(
        a.copyWith(
          processingStatus: ProcessingStatus.processing,
          processingStage: ProcessingStage.summary,
          regenerateMemory: true,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('正在生成摘要'), findsOneWidget);
      expect(find.text('新摘要完成前，仍可阅读上一版。'), findsNothing);
      expect(find.textContaining('概述内容', findRichText: true), findsWidgets);
      expect(c.read(summaryReadyProvider), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'only active work moves, reduced motion and narrow dark detail keep the note readable',
    (tester) async {
      tester.view.physicalSize = const Size(320, 760);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final repo = _Repo();
      final article = _pending('stages').copyWith(notes: '保留我的笔记');
      await repo.add(article);
      final c = _container(repo);
      addTearDown(c.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(
            theme: AppTheme.darkTheme,
            home: MediaQuery(
              data: const MediaQueryData(
                disableAnimations: true,
                textScaler: TextScaler.linear(1.5),
              ),
              child: Scaffold(body: SummaryContent(article: article)),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('等待处理'), findsOneWidget);
      final notifier = c.read(articlesProvider.notifier);
      for (final stage in {
        ProcessingStage.imageUnderstanding: '正在识别图片',
        ProcessingStage.summary: '正在生成摘要',
        ProcessingStage.tags: '正在整理标签',
        ProcessingStage.folderSuggestion: '正在归类',
        ProcessingStage.indexing: '正在建立索引',
      }.entries) {
        await notifier.saveProgress(
          article.copyWith(
            processingStatus: ProcessingStatus.processing,
            processingStage: stage.key,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text(stage.value), findsOneWidget);
        expect(find.text('保留我的笔记'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
      final failed = article.copyWith(
        processingStatus: ProcessingStatus.failed,
        processingStage: ProcessingStage.summary,
        processingError: 'summary: SocketException: internal.example',
      );
      await notifier.saveProgress(failed);
      await tester.pumpAndSettle();
      expect(find.textContaining('internal.example'), findsNothing);
      expect(find.text('重试'), findsOneWidget);
      await tester.ensureVisible(find.text('重试'));
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(repo.items.values.single.retryCount, 1);
      expect(find.text('等待处理'), findsOneWidget);
      expect(find.byType(MemoryActivity), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
