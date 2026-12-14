import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memora/config/theme.dart';
import 'package:memora/data/models/chat_message_record.dart';
import 'package:memora/features/chat/chat_bubble.dart';
import 'package:memora/features/chat/chat_message.dart';
import 'package:memora/features/chat/chat_working_indicator.dart';
import 'package:memora/shared/providers/locale_provider.dart';
import 'package:memora/shared/utils/locale_strings.dart';

void main() {
  testWidgets('holds each word, rolls to the next, and wraps back to the M', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChatWorkingIndicator(strings: LocaleStrings.of(1)),
        ),
      ),
    );
    const words = ['思考中…', '推敲中…', '分析中…', '构思中…', '梳理中…'];
    for (var i = 0; i < words.length; i++) {
      final current = find.byKey(ValueKey(words[i]));
      final next = find.byKey(ValueKey(words[(i + 1) % words.length]));
      expect(current, findsOneWidget);
      final bounds = tester.getRect(current);
      await tester.pump(const Duration(milliseconds: 1950));
      expect(tester.getRect(current), bounds);
      expect(next, findsNothing);
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text(words[i][0]), findsOneWidget);
      expect(find.text(words[(i + 1) % words.length][0]), findsOneWidget);
      expect(find.text('中'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 300));
      expect(current, findsNothing);
      expect(tester.getRect(next), bounds);
      expect(find.bySemanticsLabel('思考中…'), findsOneWidget);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'the same wave carries tool updates and only announces the current state',
    (tester) async {
      Future<void> pending(List<String> events) => tester.pumpWidget(
        ProviderScope(
          overrides: [stringsProvider.overrideWithValue(LocaleStrings.of(1))],
          child: MaterialApp(
            home: Scaffold(
              body: ChatBubble(
                message: ChatMessage(
                  role: MessageRole.assistant,
                  text: '',
                  status: ChatMessageStatus.sending,
                  toolEvents: events,
                ),
                articlesById: const {},
                onFeedback: (_) {},
                onCitationClick: (_) {},
                onSuggestionTap: (_) {},
                onRetry: (_) {},
                onSave: (_) async {},
                onBrowseKnowledge: () {},
              ),
            ),
          ),
        ),
      );
      const done = '{"tool": "web_search", "state": "completed"}';
      const started = '{"tool":"read_article","state":"started"}';
      await pending([]);
      final indicator = find.byType(ChatWorkingIndicator);
      final initial = tester.state(indicator);
      // Both icons stay at the start of the reading column during a crossfade.
      final left = (tester.getSize(find.byType(Scaffold)).width - 760) / 2;
      void expectAligned() {
        final logos = find.descendant(
          of: indicator,
          matching: find.byType(CustomPaint),
        );
        expect(logos, findsWidgets);
        final count = logos.evaluate().length;
        for (var i = 0; i < count; i++) {
          expect(tester.getTopLeft(logos.at(i)).dx, left);
        }
      }

      expectAligned();
      expect(find.bySemanticsLabel('思考中…'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 380));
      await pending(['invalid', done, started]);
      expect(tester.state(indicator), same(initial));
      expect(find.bySemanticsLabel('正在收集证据…'), findsOneWidget);
      expect(find.bySemanticsLabel('思考中…'), findsNothing);
      await tester.pump(const Duration(milliseconds: 90));
      expectAligned();
      await tester.pump(const Duration(milliseconds: 160));
      expectAligned();
      await pending([done]);
      await tester.pump(const Duration(milliseconds: 250));
      expectAligned();
      expect(tester.state(indicator), same(initial));
      expect(find.text('正在组织回答'), findsOneWidget);
      expect(find.text('正在收集证据'), findsNothing);
      await tester.pump(const Duration(seconds: 7));
      expect(find.text('正在组织回答'), findsOneWidget);
      expect(find.text('中'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'large dark text wraps and system motion settings stop and resume the wave',
    (tester) async {
      const label = 'Gathering evidence…';
      Future<void> render({required bool still, bool contrast = false}) =>
          tester.pumpWidget(
            MaterialApp(
              theme: AppTheme.darkTheme,
              home: MediaQuery(
                data: MediaQueryData(
                  disableAnimations: still,
                  highContrast: contrast,
                  textScaler: const TextScaler.linear(1.8),
                ),
                child: Center(
                  child: SizedBox(
                    width: 200,
                    child: ChatWorkingIndicator(
                      strings: LocaleStrings.of(2),
                      stage: ChatWorkStage.gathering,
                    ),
                  ),
                ),
              ),
            ),
          );
      await render(still: false);
      expect(find.byType(ShaderMask), findsOneWidget);
      final paint = find.descendant(
        of: find.byType(ChatWorkingIndicator),
        matching: find.byType(CustomPaint),
      );
      final painter = tester.widget<CustomPaint>(paint).painter!;
      var repaints = 0;
      void count() => repaints++;
      painter.addListener(count);
      await tester.pump(const Duration(milliseconds: 300));
      expect(repaints, greaterThan(0));
      painter.removeListener(count);
      await render(still: true);
      await tester.pumpAndSettle();
      expect(tester.binding.hasScheduledFrame, isFalse);
      expect(find.byType(ShaderMask), findsNothing);
      expect(find.text(label), findsOneWidget);
      expect(tester.getSize(find.text(label)).height, greaterThan(40));
      await render(still: false, contrast: true);
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.binding.hasScheduledFrame, isTrue);
      expect(find.byType(ShaderMask), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
