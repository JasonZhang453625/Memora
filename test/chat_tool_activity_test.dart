import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memora/config/theme.dart';
import 'package:memora/data/services/hosted_agent_service.dart';
import 'package:memora/features/chat/chat_tool_activity.dart';
import 'package:memora/features/chat/chat_tool_log.dart';
import 'package:memora/shared/utils/locale_strings.dart';

void main() {
  const start = HostedAgentEvent(
    type: 'tool.call.started',
    data: {
      'callId': 'a',
      'tool': 'web_search',
      'query': '春潮',
      'args': 'hidden',
    },
  );
  const done = HostedAgentEvent(
    type: 'tool.call.completed',
    data: {
      'callId': 'a',
      'tool': 'web_search',
      'sourceCount': 3,
      'result': 'hidden',
    },
  );
  test(
    'verified local lookups and resumed reads finish once without recording the receipt',
    () {
      final log = ChatToolLog();
      const lookup = HostedAgentEvent(
        type: 'client_tool.completed',
        data: {
          'tool': 'local_search',
          'callId': 'lookup',
          'query': 'private',
          'articleRef': 'private',
          'sourceCount': 3,
        },
      );
      expect(log.record(lookup), isTrue);
      log.record(
        const HostedAgentEvent(
          type: 'tool.call.started',
          data: {'tool': 'read_article', 'callId': 'read'},
        ),
      );
      final restored = ChatToolLog(log.encoded);
      expect(restored.record(lookup), isFalse);
      expect(
        restored.record(
          const HostedAgentEvent(
            type: 'client_tool.completed',
            data: {'tool': 'read_article', 'callId': 'read'},
          ),
        ),
        isTrue,
      );
      expect(restored.calls, hasLength(2));
      expect(
        restored.calls.every((c) => c.state == ChatToolState.completed),
        isTrue,
      );
      expect(restored.encoded.join(), isNot(contains('private')));
      expect(restored.calls.first.sourceCount, isNull);
      for (final invalid in [
        {'tool': 'web_search', 'callId': 'other'},
        {'tool': 'local_search'},
      ]) {
        expect(
          restored.record(
            HostedAgentEvent(type: 'client_tool.completed', data: invalid),
          ),
          isFalse,
        );
      }
    },
  );

  test(
    'parallel searches survive resume and SSE replay without conflating queries',
    () {
      final live = ChatToolLog();
      expect(live.record(start), isTrue);
      expect(
        live.record(
          const HostedAgentEvent(
            type: 'thinking.delta',
            data: {'tool': 'read_note', 'text': 'hidden'},
          ),
        ),
        isFalse,
      );
      live.record(
        const HostedAgentEvent(
          type: 'tool.call.started',
          data: {'tool': 'web_search', 'callId': 'b', 'query': '秋潮'},
        ),
      );
      final restored = ChatToolLog(['malformed', '[]', ...live.encoded]);
      restored.record(
        const HostedAgentEvent(
          type: 'tool.call.failed',
          data: {'tool': 'web_search', 'callId': 'b', 'error': 'hidden'},
        ),
      );
      restored.record(done);
      expect(restored.record(done), isFalse);
      expect(restored.record(start), isFalse);
      expect(restored.calls.map((c) => c.query), ['春潮', '秋潮']);
      expect(restored.calls.map((c) => c.state), [
        ChatToolState.completed,
        ChatToolState.failed,
      ]);
      expect(restored.calls.first.sourceCount, 3);
      expect(restored.encoded.join(), isNot(contains('hidden')));
      expect(ChatToolLog(restored.encoded).encoded, restored.encoded);
    },
  );

  test(
    'legacy calls keep their count, malformed data cannot invent progress',
    () {
      final log = ChatToolLog([
        '{}',
        'null',
        '{"tool":12,"state":"started"}',
        '{"tool":"web_search","state":"unsupported"}',
        '{"tool":"read_note","query":"private","state":"completed"}',
        '{"tool":"read_note","state":"completed"}',
        '{"tool":"web_search","state":"started","query":"海浪"}',
      ]);
      log.record(done);
      expect(log.calls, hasLength(3));
      expect(log.calls.last.query, '海浪');
      expect(log.calls.last.callId, 'a');
      expect(log.encoded.join(), isNot(contains('private')));
    },
  );

  final row = find.byKey(const ValueKey('chat-tool-activity'));
  final sheet = find.byKey(const ValueKey('chat-tool-sheet'));
  Future<void> render(
    WidgetTester tester,
    List<String> events, {
    bool pending = false,
    bool dark = false,
    double scale = 1,
    int language = 1,
    double width = 384,
  }) async {
    await tester.binding.setSurfaceSize(Size(width, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: dark ? AppTheme.darkTheme : AppTheme.lightTheme,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: ChatToolActivity(
              strings: LocaleStrings.of(language),
              events: events,
              pending: pending,
              waiting: pending,
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('public page reads have a distinct label', (tester) async {
    await render(tester, ['{"tool":"read_url","state":"completed"}']);
    expect(find.text('阅读网页'), findsOneWidget);
  });

  testWidgets(
    'personal recall stays implicit while mutations and searches remain visible',
    (tester) async {
      const recall = '{"tool":"recall","state":"completed"}';
      await render(tester, [recall]);
      expect(row, findsNothing);
      expect(find.textContaining('回忆个人信息'), findsNothing);
      await render(tester, [
        recall,
        '{"tool":"local_search","state":"completed"}',
      ]);
      expect(find.text('1 次调用'), findsOneWidget);
      await render(tester, ['{"tool":"memory_search","state":"completed"}']);
      expect(find.text('检索记忆'), findsOneWidget);
      await render(tester, ['{"tool":"remember","state":"completed"}']);
      expect(find.text('保存长期记忆'), findsOneWidget);
    },
  );

  testWidgets(
    'one to thirty calls keep one touch target and show failures only in details',
    (tester) async {
      const read = '{"tool":"read_article","state":"completed"}';
      await render(tester, [read]);
      final initial = tester.getRect(row);
      expect(initial.height, 48);
      await render(tester, [
        ...List.filled(28, read),
        '{"tool":"read_pdf","state":"failed"}',
        '{"tool":"web_search","state":"completed","query":"潮汐","sourceCount":4}',
      ]);
      expect(tester.getRect(row), initial);
      expect(initial.left, 16);
      expect(find.text('30 次调用'), findsOneWidget);
      expect(find.textContaining('失败'), findsNothing);
      expect(find.bySemanticsLabel(RegExp('失败')), findsNothing);
      expect(find.text('潮汐'), findsNothing);
      expect(find.textContaining('read_article'), findsNothing);
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(sheet, findsOneWidget);
      expect(find.text('潮汐'), findsOneWidget);
      expect(find.text('4 个来源'), findsOneWidget);
      expect(find.text('失败'), findsOneWidget);
      expect(find.text('阅读文章 × 28'), findsOneWidget);
      expect(tester.getSize(sheet).height, lessThanOrEqualTo(800 * 0.68));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);
      expect(tester.getRect(row), initial);
      expect(find.textContaining('失败'), findsNothing);
    },
  );

  testWidgets(
    'a running lookup stays focused on the current action after a failure',
    (tester) async {
      await render(tester, [
        '{"tool":"read_note","state":"failed"}',
        '{"tool":"web_search","state":"started","query":"潮汐"}',
      ], pending: true);
      expect(find.text('正在联网搜索'), findsOneWidget);
      expect(find.text('2 次调用'), findsOneWidget);
      expect(find.textContaining('失败'), findsNothing);
      await tester.tap(row);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('失败'), findsOneWidget);
      expect(find.text('进行中'), findsOneWidget);
      expect(find.text('共 2 次'), findsOneWidget);
    },
  );

  testWidgets(
    'large text and long queries scroll inside a bounded dark sheet',
    (tester) async {
      final calls = List.generate(
        30,
        (i) => jsonEncode({
          'tool': 'web_search',
          'state': i == 27 ? 'failed' : 'completed',
          'query': 'Question $i ${'long query ' * 12}',
          'sourceCount': 3,
        }),
      );
      await render(
        tester,
        calls,
        dark: true,
        language: 2,
        scale: 1.8,
        width: 320,
      );
      expect(find.text('30 calls'), findsOneWidget);
      expect(find.textContaining('failed'), findsNothing);
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(tester.getSize(sheet).height, lessThanOrEqualTo(800 * 0.68));
      final history = find.byKey(const ValueKey('chat-tool-history'));
      expect(find.text('Failed'), findsOneWidget);
      expect(find.textContaining('Question 27 '), findsOneWidget);
      await tester.scrollUntilVisible(
        find.textContaining('Question 29 '),
        300,
        scrollable: find.descendant(
          of: history,
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Question 29 '), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byIcon(Icons.close_rounded));
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);
    },
  );

  testWidgets('grouped searches preserve individual outcomes and queries', (
    tester,
  ) async {
    await render(tester, [
      '{"tool":"web_search","state":"completed","query":"first","sourceCount":4}',
      '{"tool":"read_article","state":"completed"}',
      '{"tool":"web_search","state":"failed","query":"incomplete"}',
      '{"tool":"web_search","state":"completed","query":"second","sourceCount":2}',
    ]);
    expect(find.text('4 次调用'), findsOneWidget);
    expect(find.textContaining('失败'), findsNothing);
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.text('联网搜索 × 2'), findsOneWidget);
    expect(find.text('4 个来源'), findsOneWidget);
    expect(find.text('2 个来源'), findsOneWidget);
    expect(find.text('6 个来源'), findsNothing);
    expect(
      tester.getTopLeft(find.text('incomplete')).dy,
      lessThan(tester.getTopLeft(find.text('second')).dy),
    );
    expect(
      tester.getTopLeft(find.text('first')).dy,
      greaterThan(tester.getTopLeft(find.text('second')).dy),
    );
  });

  testWidgets('a terminal turn cannot keep showing a stale tool as running', (
    tester,
  ) async {
    await render(tester, ['{"state":"started","tool":"future_tool"}']);
    expect(find.textContaining('future_tool'), findsNothing);
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.text('future_tool'), findsOneWidget);
    expect(find.text('未完成'), findsOneWidget);
    expect(find.text('进行中'), findsNothing);
  });
}
