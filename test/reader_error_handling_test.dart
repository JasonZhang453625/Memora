import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:memora/data/models/memory_document.dart';
import 'package:memora/data/models/passage.dart';
import 'package:memora/data/models/source_platform.dart';
import 'package:memora/data/services/attachment_store.dart';
import 'package:memora/shared/providers/settings_providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:memora/features/reader/reader_screen.dart';

void main() {
  testWidgets(
    'local text reader uses the stored copy, even after the picker path expires',
    (tester) async {
      final root = await tester.runAsync(
        () => Directory.systemTemp.createTemp('memora-text-reader-'),
      );
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async => root!.path,
      );
      final file = File('${root!.path}/article.md');
      addTearDown(() async {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        );
        await root.delete(recursive: true);
      });
      final storedPath = await tester.runAsync(() async {
        await file.writeAsString('# 本地原件');
        final store = AttachmentStore();
        // Existing files outside the vault's attachments are not readable.
        expect(await store.resolve('article.md'), isNull);
        expect(await store.resolve(file.path), isNull);
        final path = await store.saveForArticle(
          articleId: 'local-text',
          sourcePath: file.path,
        );
        await file.rename('${root.path}/expired.md');
        return path;
      });
      final article = Article(
        id: 'local-text',
        url: file.uri.toString(),
        title: '文件',
        source: SourcePlatform.local,
        localMimeType: 'text/markdown',
        localFilePath: storedPath!,
        memory: MemoryDocument.fullText(body: '存档正文'),
        isFullText: true,
      );
      await tester.runAsync(() async {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              webZoomProvider.overrideWithValue(100),
              languageIndexProvider.overrideWithValue(1),
            ],
            child: MaterialApp(home: ReaderScreen(article: article)),
          ),
        );
        await tester.pump();
        final loader = tester.widget<FutureBuilder<String?>>(
          find.byType(FutureBuilder<String?>),
        );
        await loader.future;
      });
      await tester.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 5),
      );
      expect(find.text('# 本地原件'), findsOneWidget);
      expect(find.byIcon(Icons.open_in_browser), findsNothing);
    },
  );

  test('subresource failures do not replace a successfully loaded page', () {
    expect(shouldTreatWebResourceErrorAsPageFailure(false), isFalse);
  });

  test('main-frame failures still show the page error state', () {
    expect(shouldTreatWebResourceErrorAsPageFailure(true), isTrue);
  });

  test('reader enables its navigation interception callback', () {
    final settings = createReaderWebViewSettings(100);

    expect(settings.useShouldOverrideUrlLoading, isTrue);
  });

  testWidgets('error overlay keeps the WebView mounted for retry', (
    tester,
  ) async {
    const webViewKey = Key('reader-web-view');
    const errorKey = Key('reader-error');

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: ReaderWebViewSurface(
            webView: SizedBox(key: webViewKey),
            errorOverlay: ColoredBox(key: errorKey, color: Colors.white),
          ),
        ),
      ),
    );

    expect(find.byKey(webViewKey), findsOneWidget);
    expect(find.byKey(errorKey), findsOneWidget);
  });
}
