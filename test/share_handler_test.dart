import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';

import 'package:memora/data/models/passage.dart';
import 'package:memora/data/repositories/article_repository.dart';
import 'package:memora/features/shell/share_handler.dart';
import 'package:memora/features/shell/share_save_sheet.dart';
import 'package:memora/shared/providers/article_providers.dart';
import 'package:memora/shared/providers/settings_providers.dart';
import 'package:memora/shared/widgets/glass_surface.dart';

void main() {
  testWidgets('initial and warm links are reset and presented in order', (
    tester,
  ) async {
    final mediaStream = StreamController<List<SharedMediaFile>>.broadcast(
      sync: true,
    );
    addTearDown(mediaStream.close);
    ReceiveSharingIntent.setMockValues(
      initialMedia: [
        SharedMediaFile(
          path: 'https://example.com/initial',
          type: SharedMediaType.text,
          mimeType: 'text/plain',
        ),
      ],
      mediaStream: mediaStream.stream,
    );
    final repositoryGate = Completer<ArticleRepository>();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          languageIndexProvider.overrideWithValue(1),
          articleRepositoryProvider.overrideWith(
            (ref) => repositoryGate.future,
          ),
          articlesProvider.overrideWith((ref) => _TestArticlesNotifier(ref)),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: ShareHandler(receiveIntents: true, child: SizedBox.expand()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      tester.widget<ShareSaveSheet>(find.byType(ShareSaveSheet)).url,
      'https://example.com/initial',
    );
    expect(
      await ReceiveSharingIntent.instance.getInitialMedia(),
      isEmpty,
      reason: 'consumed cold-start intents must be reset',
    );

    mediaStream.add([
      SharedMediaFile(
        path: 'https://example.com/warm',
        type: SharedMediaType.text,
        mimeType: 'text/plain',
      ),
    ]);
    await tester.pump();

    // The warm share waits instead of being discarded while the first sheet
    // is still open.
    expect(
      tester.widget<ShareSaveSheet>(find.byType(ShareSaveSheet)).url,
      'https://example.com/initial',
    );

    Navigator.of(tester.element(find.byType(ShareSaveSheet))).pop();
    await tester.pumpAndSettle();
    await tester.pump();
    await tester.pumpAndSettle();

    expect(
      tester.widget<ShareSaveSheet>(find.byType(ShareSaveSheet)).url,
      'https://example.com/warm',
    );
  });

  testWidgets('a link received in the background waits until resume', (
    tester,
  ) async {
    final mediaStream = StreamController<List<SharedMediaFile>>.broadcast(
      sync: true,
    );
    addTearDown(mediaStream.close);
    ReceiveSharingIntent.setMockValues(
      initialMedia: const [],
      mediaStream: mediaStream.stream,
    );
    final repositoryGate = Completer<ArticleRepository>();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          languageIndexProvider.overrideWithValue(1),
          articleRepositoryProvider.overrideWith(
            (ref) => repositoryGate.future,
          ),
          articlesProvider.overrideWith((ref) => _TestArticlesNotifier(ref)),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: ShareHandler(receiveIntents: true, child: SizedBox.expand()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    mediaStream.add([
      SharedMediaFile(
        path: 'https://example.com/resumed',
        type: SharedMediaType.text,
        mimeType: 'text/plain',
      ),
    ]);
    await tester.pump();
    expect(find.byType(ShareSaveSheet), findsNothing);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(
      tester.widget<ShareSaveSheet>(find.byType(ShareSaveSheet)).url,
      'https://example.com/resumed',
    );
  });

  testWidgets('ShareSaveSheet shows note copy and Liquid Glass action buttons', (
    tester,
  ) async {
    ShareSaveResult? result;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [languageIndexProvider.overrideWithValue(1)],
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: ElevatedButton(
                  onPressed: () async {
                    result = await ShareSaveSheet.show(
                      context,
                      'https://x.com/example/status/1',
                    );
                  },
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(find.text('笔记'), findsOneWidget);
    expect(find.text('此时的想法'), findsNothing);
    expect(find.text('写下你的笔记（可选）…'), findsOneWidget);
    expect(find.byType(GlassButton), findsNWidgets(2));

    await tester.enterText(find.byType(TextField), '重要观点');
    await tester.tap(find.byKey(const ValueKey('share-save-confirm-button')));
    await tester.pumpAndSettle();

    expect(result?.notes, '重要观点');

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('share-save-cancel-button')));
    await tester.pumpAndSettle();

    expect(result, isNull);
  });
}

class _TestArticlesNotifier extends ArticlesNotifier {
  _TestArticlesNotifier(super.ref) {
    state = const AsyncValue<List<Article>>.data([]);
  }
}
