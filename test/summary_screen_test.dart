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
import 'package:memora/features/reader/summary_screen.dart';
import 'package:memora/shared/providers/ai_providers.dart';
import 'package:memora/shared/providers/article_providers.dart';
import 'package:memora/shared/providers/settings_providers.dart';

void main() {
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
      expect(
        tester.getTopLeft(find.text('阅读原文')).dy,
        greaterThan(tester.getBottomLeft(find.text('科研')).dy),
      );
      expect(find.text('文件-pdf'), findsNothing);
      await tester.tap(find.byTooltip('附件 (4)'));
      await tester.pumpAndSettle();
      for (final name in ['png', 'pdf', 'plain', 'markdown']) {
        expect(find.text('文件-$name'), findsOneWidget);
      }
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(find.text('文件-pdf'), findsNothing);
      expect(find.byTooltip('编辑笔记'), findsOneWidget);
      expect(find.text('删除记忆'), findsNothing);
      final summaryCard = find.ancestor(
        of: find.text('链接内容总结'),
        matching: find.byType(Card),
      );
      expect(summaryCard, findsOneWidget);
      expect(
        tester.getTopLeft(find.text('科研')).dy,
        greaterThan(tester.getBottomLeft(summaryCard).dy),
      );
      expect(
        tester.getTopLeft(find.text('我的笔记')).dy,
        lessThan(tester.getTopLeft(find.text('链接内容总结')).dy),
      );
      expect(find.text(note.notes), findsNothing);
      await tester.tap(find.text('原始文字'));
      await tester.pumpAndSettle();
      expect(find.text(note.notes), findsOneWidget);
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

  testWidgets('queued summary shows the generating state on its detail page', (
    tester,
  ) async {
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

    expect(find.text('正在生成摘要…'), findsOneWidget);
    expect(find.text('生成摘要'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    final button = tester.widget<OutlinedButton>(find.byType(OutlinedButton));
    expect(button.onPressed, isNull);
  });
}

class _TestArticlesNotifier extends ArticlesNotifier {
  _TestArticlesNotifier(super.ref, Article article) {
    state = AsyncValue.data([article]);
  }
}
