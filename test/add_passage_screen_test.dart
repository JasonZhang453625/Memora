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
import 'package:memora/shared/widgets/glass_surface.dart';

class _EmptyFolders extends FoldersNotifier {
  _EmptyFolders(super.ref) {
    state = const AsyncValue.data([]);
  }
}

class _Recorder extends ArticlesNotifier {
  _Recorder(super.ref);
  Article? saved;
  Completer<void>? pending;
  int attempts = 0;
  @override
  Future<void> add(Article article) async {
    attempts++;
    if (pending != null) await pending!.future;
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
          foldersProvider.overrideWith((ref) => _EmptyFolders(ref)),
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

  testWidgets('glass save stays fixed while details animate and retain input', (
    tester,
  ) async {
    await open(tester);
    final save = find.ancestor(
      of: find.text('保存记忆'),
      matching: find.byType(GlassButton),
    );
    expect(tester.widget<GlassButton>(save).material, GlassMaterial.tinted);
    final saveRect = tester.getRect(save);
    final toggle = find.text('标题、标签与文件夹');
    final form = find.byType(Form);
    final closed = tester.getSize(form).height;
    await tester.tap(toggle);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 130));
    final opening = tester.getSize(form).height;
    await tester.pumpAndSettle();
    final opened = tester.getSize(form).height;
    expect(opening, inExclusiveRange(closed, opened));
    await tester.enterText(find.byType(TextField).at(2), '保留这个标题');
    await tester.tap(toggle);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.getSize(form).height, inExclusiveRange(closed, opened));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNWidgets(2));
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(find.text('保留这个标题'), findsOneWidget);
    expect(tester.getRect(save), saveRect);
  });

  testWidgets('reduced motion toggles details immediately', (tester) async {
    tester.binding.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(
      tester.binding.platformDispatcher.clearAccessibilityFeaturesTestValue,
    );
    await open(tester);
    final toggle = find.text('标题、标签与文件夹');
    await tester.tap(toggle);
    await tester.pump();
    expect(find.byType(TextField), findsNWidgets(4));
    await tester.tap(toggle);
    await tester.pump();
    expect(find.byType(TextField), findsNWidgets(2));
  });

  testWidgets('tags animate into the form and keep keyboard focus', (
    tester,
  ) async {
    final recorder = await open(tester);
    await tester.enterText(find.byType(TextField).last, '正文');
    await tester.tap(find.text('标题、标签与文件夹'));
    await tester.pumpAndSettle();
    expect(find.text('标题'), findsOneWidget);
    expect(find.text('文件夹'), findsOneWidget);
    expect(find.byIcon(Icons.tag), findsNothing);
    expect(find.byIcon(Icons.add), findsNothing);
    final input = find.byType(TextField).last;
    final folder = find.text('文件夹');
    final before = tester.getTopLeft(folder).dy;
    await tester.enterText(input, '科研');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final during = tester.getTopLeft(folder).dy;
    await tester.pumpAndSettle();
    expect(during, inExclusiveRange(before, tester.getTopLeft(folder).dy));
    expect(tester.testTextInput.isVisible, isTrue);
    for (final tag in ['论文', '科研']) {
      await tester.enterText(input, tag);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
    }
    expect(find.byType(Chip), findsNWidgets(2));
    await tester.tap(find.text('保存记忆'));
    await tester.pumpAndSettle();
    expect(recorder.saved!.tags, ['科研', '论文']);
  });

  testWidgets('save confirms once after persistence, then closes', (
    tester,
  ) async {
    final recorder = await open(tester);
    final pending = recorder.pending = Completer<void>();
    await tester.enterText(find.byType(TextField).last, '一条记忆');
    await tester.tap(find.text('保存记忆'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('保存中…'), findsOneWidget);
    expect(find.text('已保存'), findsNothing);
    await tester.tap(find.text('保存中…'), warnIfMissed: false);
    expect(recorder.attempts, 1);
    pending.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('已保存'), findsOneWidget);
    expect(find.byIcon(Icons.bookmark_added_rounded), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.byType(AddArticleScreen), findsNothing);
  });

  testWidgets('failed save keeps the draft and allows retry', (tester) async {
    final recorder = await open(tester);
    final pending = recorder.pending = Completer<void>();
    await tester.enterText(find.byType(TextField).last, '保留正文');
    await tester.tap(find.text('保存记忆'));
    await tester.pump();
    pending.completeError(StateError('write failed'));
    await tester.pumpAndSettle();
    expect(find.text('已保存'), findsNothing);
    expect(find.text('保留正文'), findsOneWidget);
    recorder.pending = null;
    await tester.tap(find.text('保存记忆'));
    await tester.pumpAndSettle();
    expect(recorder.saved!.notes, '保留正文');
    expect(recorder.attempts, 2);
  });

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
