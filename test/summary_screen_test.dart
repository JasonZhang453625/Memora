import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:memora/data/models/article_attachment.dart';
import 'package:memora/data/models/passage.dart';
import 'package:memora/data/models/memory_document.dart';
import 'package:memora/data/models/source_platform.dart';
import 'package:memora/data/repositories/article_repository.dart';
import 'package:memora/data/services/hosted_ai_service.dart';
import 'package:memora/features/detail/detail_screen.dart';
import 'package:memora/features/reader/summary_screen.dart';
import 'package:memora/shared/providers/ai_providers.dart';
import 'package:memora/shared/providers/article_providers.dart';
import 'package:memora/shared/providers/settings_providers.dart';

void main() {
  Future<_TestArticlesNotifier> openEditor(
    WidgetTester tester, {
    String text = '原始文字内容',
  }) async {
    final note = Article(
      id: 'edit',
      url: '',
      title: '测试记忆',
      source: SourcePlatform.local,
      notes: text,
    );
    late _TestArticlesNotifier articles;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          languageIndexProvider.overrideWithValue(1),
          articleRepositoryProvider.overrideWith(
            (ref) => Completer<ArticleRepository>().future,
          ),
          articlesProvider.overrideWith(
            (ref) => articles = _TestArticlesNotifier(ref, note),
          ),
          summaryAiGatewayProvider.overrideWithValue(null),
        ],
        child: MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => SummaryScreen(article: note),
                ),
              ),
              child: const Text('列表'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('列表'));
    await tester.pumpAndSettle();
    for (final label in ['撤回', '重做']) {
      expect(
        tester
            .widget<IconButton>(
              find.ancestor(
                of: find.byTooltip(label),
                matching: find.byType(IconButton),
              ),
            )
            .onPressed,
        isNull,
      );
    }
    await tester.tap(find.text(text.isEmpty ? '添加笔记' : text));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    return articles;
  }

  testWidgets('tap body, undo, redo, branch and save only on explicit exit', (
    tester,
  ) async {
    final articles = await openEditor(tester);
    final field = find.byType(TextField);
    await tester.enterText(field, '第一版');
    await tester.pump(const Duration(seconds: 1));
    expect(articles.saved, isEmpty);
    expect(find.text('保存'), findsNothing);
    await tester.tap(find.byTooltip('撤回'));
    await tester.pump();
    expect(find.text('原始文字内容'), findsOneWidget);
    await tester.tap(find.byTooltip('重做'));
    await tester.pump();
    expect(find.text('第一版'), findsOneWidget);
    await tester.tap(find.byTooltip('撤回'));
    await tester.pump();
    await tester.enterText(field, '  最终版\n');
    await tester.pump();
    await tester.tap(find.byTooltip('重做'));
    await tester.pump();
    expect(find.text('  最终版\n'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('保存笔记修改？'), findsOneWidget);
    await tester.tap(find.text('继续编辑'));
    await tester.pumpAndSettle();
    expect(articles.saved, isEmpty);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(articles.saved, ['  最终版\n']);
    expect(find.text('列表'), findsOneWidget);
  });

  testWidgets('memory info editor only handles metadata', (tester) async {
    final note = Article(
      id: 'test',
      url: '',
      title: '测试标题',
      source: SourcePlatform.local,
      notes: '单独的正文',
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          languageIndexProvider.overrideWithValue(1),
          hiveInitProvider.overrideWith((ref) => Completer<void>().future),
        ],
        child: MaterialApp(home: DetailScreen(article: note)),
      ),
    );
    await tester.pump();
    expect(find.text('编辑记忆信息'), findsOneWidget);
    expect(find.text('测试标题'), findsOneWidget);
    expect(find.text('笔记正文'), findsNothing);
    expect(find.text('单独的正文'), findsNothing);
  });

  testWidgets('after a queue failure the saved text can be requeued', (
    tester,
  ) async {
    final articles = await openEditor(tester);
    articles.failQueue = true;
    await tester.enterText(find.byType(TextField), '需要重试');
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('稍后重试'), findsOneWidget);
    expect(find.text('不保存'), findsNothing);
    articles.failQueue = false;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(articles.saved, ['需要重试', '需要重试']);
    expect(find.text('列表'), findsOneWidget);
  });

  testWidgets('discard a new note without publishing', (tester) async {
    final articles = await openEditor(tester, text: '');
    await tester.enterText(find.byType(TextField), '不保存的草稿');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.text('不保存'));
    await tester.pumpAndSettle();
    expect(articles.saved, isEmpty);
    expect(find.text('列表'), findsOneWidget);
  });

  testWidgets('undo to baseline leaves without save dialog', (tester) async {
    final articles = await openEditor(tester);
    await tester.enterText(find.byType(TextField), '新增');
    await tester.pump();
    await tester.tap(find.byTooltip('撤回'));
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(articles.saved, isEmpty);
    expect(find.text('列表'), findsOneWidget);
  });

  testWidgets(
    'mixed note keeps the source and editable text before the summary',
    (tester) async {
      final note = Article(
        id: 'mixed',
        url: 'https://example.org/article',
        title: '研究笔记',
        source: SourcePlatform.web,
        tags: ['科研'],
        attachments: [
          for (final type in [
            'image/png',
            'application/pdf',
            'text/plain',
            'text/markdown',
          ])
            ArticleAttachment(
              id: type,
              order: 0,
              localPath: 'test',
              mimeType: type,
              originalFileName: '文件-${type.split('/').last}',
              kind: type.startsWith('image/')
                  ? ArticleAttachmentKind.image
                  : ArticleAttachmentKind.document,
              byteLength: 1,
              sha256: '',
            ),
        ],
        notes: '1. **复查** 实验数据\n2. 记录结论',
        summary: '需要复现实验。',
        originalText: '保存的页面内容',
      );
      tester.view.physicalSize = const Size(320, 650);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            languageIndexProvider.overrideWithValue(1),
            articleRepositoryProvider.overrideWith(
              (ref) => Completer<ArticleRepository>().future,
            ),
            articlesProvider.overrideWith(
              (ref) => _TestArticlesNotifier(ref, note),
            ),
            summaryAiGatewayProvider.overrideWithValue(null),
          ],
          child: MaterialApp(
            theme: ThemeData.dark(),
            home: SummaryScreen(article: note),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('example.org'), findsOneWidget);
      expect(find.byIcon(Icons.open_in_browser_rounded), findsNothing);
      expect(find.text('阅读原文'), findsNothing);
      expect(find.byIcon(Icons.chrome_reader_mode_rounded), findsNothing);
      expect(find.text('文件-pdf'), findsNothing);
      await tester.tap(find.byTooltip('附件 (4)'));
      await tester.pumpAndSettle();
      for (final name in ['png', 'pdf', 'plain', 'markdown']) {
        expect(find.text('文件-$name'), findsOneWidget);
      }
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(find.text('文件-pdf'), findsNothing);
      expect(find.byTooltip('编辑记忆信息'), findsOneWidget);
      expect(find.text('删除记忆'), findsNothing);
      final summaryCard = find.ancestor(
        of: find.text('链接内容总结'),
        matching: find.byType(Card),
      );
      expect(summaryCard, findsNothing);
      expect(
        tester.getTopLeft(find.text('科研')).dy,
        greaterThan(tester.getBottomLeft(find.text('链接内容总结')).dy),
      );
      expect(
        tester.getTopLeft(find.text('链接内容总结')).dx,
        lessThan(tester.getTopLeft(find.text('笔记')).dx),
      );
      expect(
        tester.getTopLeft(find.text('笔记')).dy,
        lessThan(tester.getTopLeft(find.text('链接内容总结')).dy),
      );
      expect(find.text('原始文字'), findsNothing);
      final noteIcon = tester.widget<Icon>(
        find.byIcon(Icons.edit_note_rounded),
      );
      expect(noteIcon.color, ThemeData.dark().colorScheme.primary);
      final tagContainer = tester.widget<Container>(
        find.ancestor(
          of: find.text('科研'),
          matching: find.byType(Container),
        ).first,
      );
      expect((tagContainer.decoration as BoxDecoration?)?.border, isNotNull);
      expect(find.text('记忆详情'), findsOneWidget);
      expect(find.byIcon(Icons.delete_outline_rounded), findsOneWidget);
      await tester.tap(find.byTooltip('删除'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.text(note.title), findsOneWidget);
    },
  );

  testWidgets(
    'plain note shows literal text without a web source or AI timestamp',
    (tester) async {
      final note = Article(
        id: 'pure',
        url: 'memora://note/pure',
        title: '笔记',
        source: SourcePlatform.local,
        isFullText: true,
        memory: MemoryDocument.fullText(body: '**原样**\\n正文'),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            languageIndexProvider.overrideWithValue(1),
            articleRepositoryProvider.overrideWith(
              (ref) => Completer<ArticleRepository>().future,
            ),
            articlesProvider.overrideWith(
              (ref) => _TestArticlesNotifier(ref, note),
            ),
            summaryAiGatewayProvider.overrideWithValue(null),
          ],
          child: MaterialApp(home: SummaryScreen(article: note)),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('**原样**\\n正文'), findsOneWidget);
      expect(find.byIcon(Icons.attach_file_rounded), findsNothing);
      expect(find.text(note.url), findsNothing);
      expect(find.text('阅读原文'), findsNothing);
      expect(find.byIcon(Icons.open_in_browser_rounded), findsNothing);
      expect(find.textContaining('AI 记忆生成时间'), findsNothing);
    },
  );

  testWidgets(
    'queued summary waits without showing an active spinner or action',
    (tester) async {
      final article = Article(
        id: 'queued-summary',
        url: 'https://example.com/queued-summary',
        title: 'Queued summary',
        source: SourcePlatform.web,
        processingStatus: ProcessingStatus.pending,
      );
      final repositoryGate = Completer<ArticleRepository>();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            languageIndexProvider.overrideWithValue(1),
            articleRepositoryProvider.overrideWith(
              (ref) => repositoryGate.future,
            ),
            articlesProvider.overrideWith(
              (ref) => _TestArticlesNotifier(ref, article),
            ),
            summaryAiGatewayProvider.overrideWithValue(
              HostedAiService(
                getSession: () => null,
                refreshSession: () async => null,
                model: 'deepseek-v4-pro',
                purpose: HostedAiPurpose.summary,
              ),
            ),
          ],
          child: MaterialApp(
            home: Scaffold(body: SummaryContent(article: article)),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('等待处理'), findsOneWidget);
      expect(find.text('生成摘要'), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byType(OutlinedButton), findsNothing);
    },
  );
}

class _TestArticlesNotifier extends ArticlesNotifier {
  final saved = <String>[];
  bool failQueue = false;
  @override
  Future<void> saveNoteText({
    required Article article,
    required String? owner,
    required String expected,
    required String text,
  }) async {
    saved.add(text);
    if (failQueue) throw const NoteTextQueueFailure();
  }

  _TestArticlesNotifier(super.ref, Article article) {
    state = AsyncValue.data([article]);
  }
}
