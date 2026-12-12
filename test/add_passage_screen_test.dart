import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memora/config/theme.dart';
import 'package:memora/data/models/passage.dart';
import 'package:memora/data/repositories/article_repository.dart';
import 'package:memora/features/add_passage/add_passage_screen.dart';
import 'package:memora/shared/providers/passage_providers.dart';
import 'package:memora/shared/providers/settings_providers.dart';

class _Recorder extends ArticlesNotifier {
  _Recorder(super.ref);
  Article? saved;
  @override
  Future<void> add(Article article) async {
    saved = article;
  }
}

void main() {
  Future<_Recorder> open(WidgetTester tester, {double width = 390}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, width < 360 ? 640 : 866);
    addTearDown(tester.view.reset);
    late _Recorder recorder;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          languageIndexProvider.overrideWithValue(1),
          hiveInitProvider.overrideWith((ref) => Completer<void>().future),
          articleRepositoryProvider.overrideWith(
            (ref) => Completer<ArticleRepository>().future,
          ),
          articlesProvider.overrideWith((ref) => recorder = _Recorder(ref)),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: Consumer(
            builder: (context, ref, _) {
              ref.watch(articlesProvider);
              return const AddArticleScreen();
            },
          ),
        ),
      ),
    );
    return recorder;
  }

  testWidgets('paste a link and queue AI memory', (tester) async {
    final recorder = await open(tester);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async => call.method == 'Clipboard.getData'
          ? {'text': '分享 https://example.org/article'}
          : null,
    );
    await tester.tap(find.text('粘贴'));
    await tester.pump();
    expect(find.text('https://example.org/article'), findsOneWidget);
    await tester.tap(find.text('保存记忆'));
    await tester.pumpAndSettle();
    expect(recorder.saved!.url, 'https://example.org/article');
    expect(recorder.saved!.isFullText, isFalse);
    expect(recorder.saved!.processingStatus, ProcessingStatus.pending);
  });

  testWidgets('compact layout, optional details and plain text', (
    tester,
  ) async {
    final recorder = await open(tester, width: 320);
    expect(find.byType(TextField), findsNWidgets(2));
    await tester.enterText(find.byType(TextField).last, '正文');
    await tester.tap(find.text('标题、标签与文件夹'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(2), '自定义标题');
    await tester.enterText(find.byType(TextField).at(3), '未按回车的标签');
    await tester.tap(find.text('保存记忆'));
    await tester.pumpAndSettle();
    expect(recorder.saved!.title, '自定义标题');
    expect(recorder.saved!.hasCustomTitle, isTrue);
    expect(recorder.saved!.tags, ['未按回车的标签']);
    expect(recorder.saved!.notes, '正文');
    expect(recorder.saved!.url, isEmpty);
    expect(recorder.saved!.memory, isNull);
    expect(recorder.saved!.processingStatus, ProcessingStatus.completed);
  });
  testWidgets('link and private remarks are kept separate', (tester) async {
    final recorder = await open(tester);
    await tester.enterText(find.byType(TextField).last, '个人备注');
    await tester.enterText(find.byType(TextField).first, 'example.org');
    await tester.pump();
    await tester.tap(find.text('标题、标签与文件夹'));
    await tester.pump();
    await tester.enterText(find.byType(TextField).at(2), '自拟标题');
    await tester.tap(find.text('保存记忆'));
    await tester.pumpAndSettle();
    final a = recorder.saved!;
    expect(a.hasCustomTitle, isTrue);
    expect(a.url, 'https://example.org');
    expect(a.notes, '个人备注');
    expect(a.memory, isNull);
    expect(a.isFullText, isFalse);
  });

  testWidgets('invalid URL stays editable and is not saved', (tester) async {
    final recorder = await open(tester, width: 320);
    await tester.enterText(find.byType(TextField).first, 'invalid');
    await tester.tap(find.text('保存记忆'));
    await tester.pumpAndSettle();
    expect(recorder.saved, isNull);
    expect(find.text('invalid'), findsOneWidget);
  });
}
