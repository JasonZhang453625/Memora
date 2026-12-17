import 'dart:async';
import 'package:file_picker/file_picker.dart';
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
import 'package:memora/shared/widgets/memora_wave.dart';

class _Picker extends FilePicker {
  List<PlatformFile>? selection;
  bool fail = false;

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = true,
    int compressionQuality = 30,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async {
    if (fail) throw PlatformException(code: 'unavailable');
    return selection == null ? null : FilePickerResult(selection!);
  }
}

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
  Future<_Recorder> open(
    WidgetTester tester, {
    double width = 390,
    bool dark = false,
  }) async {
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
          theme: dark ? AppTheme.darkTheme : AppTheme.lightTheme,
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

  testWidgets('mixed attachments stay in the composer on compact screens', (
    tester,
  ) async {
    final picker = _Picker();
    FilePicker.platform = picker;
    await open(tester, width: 320);
    final note = find.byType(TextField).last;
    await tester.enterText(note, '保留正文');
    final linkTop = tester.getTopLeft(find.byType(TextField).first);
    final save = tester.getCenter(find.text('保存记忆'));
    final photo = PlatformFile(path: 'a.PNG', name: 'a.PNG', size: 42);
    picker.selection = [
      photo,
      photo,
      PlatformFile(name: 'bad.heic', path: 'bad.heic', size: 20),
    ];
    await tester.tap(find.byTooltip('选择图片'));
    await tester.pumpAndSettle();
    expect(find.text('图片 1/9'), findsOneWidget);
    expect(find.text('AI 自动总结链接和附件。'), findsOneWidget);
    expect(tester.getTopLeft(find.byType(TextField).first), linkTop);
    await tester.tap(find.byType(Image).first);
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsOneWidget);
    await tester.tap(find.byType(CloseButton));
    await tester.pumpAndSettle();
    final name = '${'年度财务报告' * 12}.pdf';
    picker.selection = [PlatformFile(path: 'report.pdf', name: name, size: 32)];
    await tester.tap(find.byTooltip('导入文件'));
    await tester.pumpAndSettle();
    expect(find.text(name), findsOneWidget);
    expect(tester.getCenter(find.text('保存记忆')), save);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byTooltip('移除附件 · a.PNG'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('移除附件 · $name'));
    await tester.pumpAndSettle();
    expect(find.text(name), findsNothing);
    expect(find.text('保留正文'), findsOneWidget);
    expect(find.byType(ReorderableListView), findsNothing);
  });

  testWidgets('picker failure and cancel allow retry with a nine image limit', (
    tester,
  ) async {
    final picker = _Picker()..fail = true;
    FilePicker.platform = picker;
    await open(tester);
    final button = find.byTooltip('选择图片');
    await tester.tap(button);
    await tester.pumpAndSettle();
    picker.fail = false;
    await tester.tap(button);
    await tester.pumpAndSettle();
    picker.selection = List.generate(
      10,
      (i) => PlatformFile(path: '$i.jpg', name: '$i.jpg', size: 16),
    );
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.text('图片 9/9'), findsOneWidget);
    expect(
      tester
          .widget<IconButton>(
            find.ancestor(
              of: find.byIcon(Icons.image_outlined),
              matching: find.byType(IconButton),
            ),
          )
          .onPressed,
      isNull,
    );
    await tester.drag(find.byType(ReorderableListView), const Offset(-600, 0));
    await tester.pumpAndSettle();
    expect(find.byTooltip('移除附件 · 8.jpg').hitTestable(), findsOneWidget);
  });

  testWidgets('dark mode: long press reorders photos without opening preview', (
    tester,
  ) async {
    final picker = _Picker()
      ..selection = [
        for (final name in ['first.png', 'second.jpg'])
          PlatformFile(path: name, name: name, size: 42),
      ];
    FilePicker.platform = picker;
    await open(tester, dark: true);
    await tester.tap(find.byTooltip('选择图片'));
    await tester.pumpAndSettle();
    final images = find.byType(Image);
    final gesture = await tester.startGesture(tester.getCenter(images.first));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    for (var i = 0; i < 6; i++) {
      await gesture.moveBy(const Offset(20, 0));
      await tester.pump(const Duration(milliseconds: 40));
    }
    await tester.pump(const Duration(milliseconds: 300));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsNothing);
    expect(tester.widget<Image>(images.first).semanticLabel, 'second.jpg');
  });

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
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.byType(AddArticleScreen), findsOneWidget);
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

  testWidgets('system paste of a complete Rednote share queues just the link', (
    tester,
  ) async {
    final recorder = await open(tester);
    await tester.enterText(
      find.byType(TextField).first,
      '徒步攻略 http://xhslink.com/o/Test123\n复制后打开【小红书】查看笔记',
    );
    await tester.pump();
    expect(find.text('https://xhslink.com/o/Test123'), findsOneWidget);
    await tester.tap(find.text('保存记忆'));
    await tester.pumpAndSettle();
    expect(recorder.saved!.url, 'https://xhslink.com/o/Test123');
    expect(recorder.saved!.source.name, 'xiaohongshu');
    expect(recorder.saved!.processingStatus, ProcessingStatus.pending);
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

  testWidgets('save GlassButton uses white foreground text and saving indicator', (
    tester,
  ) async {
    final recorder = await open(tester);
    final saveButton = tester.widget<GlassButton>(find.byType(GlassButton));
    expect(saveButton.material, GlassMaterial.tinted);
    expect(saveButton.foregroundColor, Colors.white);

    final pending = recorder.pending = Completer<void>();
    await tester.enterText(find.byType(TextField).last, '一条记忆');
    await tester.tap(find.text('保存记忆'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final wave = tester.widget<MemoraWave>(find.byType(MemoraWave));
    expect(wave.ink, Colors.white);

    pending.complete();
    await tester.pumpAndSettle();
  });
}
