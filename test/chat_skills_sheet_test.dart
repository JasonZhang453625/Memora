import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memora/data/services/hosted_agent_service.dart';
import 'package:memora/features/chat/chat_skills_sheet.dart';
import 'package:memora/shared/utils/locale_strings.dart';

void main() {
  testWidgets('only title and skill rows; selecting a row returns that skill', (
    tester,
  ) async {
    HostedAgentSkill? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                selected = await showModalBottomSheet<HostedAgentSkill>(
                  context: context,
                  isScrollControlled: true,
                  builder: (_) => ChatSkillsSheet(
                    s: LocaleStrings.of(1),
                    loadCatalog: () async => const HostedAgentSkillCatalog(
                      resourceRevision: 2,
                      skills: [
                        HostedAgentSkill(
                          name: 'office',
                          description: 'Read documents',
                        ),
                        HostedAgentSkill(
                          name: 'writing',
                          description: 'Writing workflow',
                        ),
                      ],
                    ),
                  ),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('技能'), findsOneWidget);
    expect(find.byType(Checkbox), findsNothing);
    for (final label in ['全选', '清空', '应用', '取消', '智能体版本 2']) {
      expect(find.text(label), findsNothing);
    }
    expect(find.byKey(const ValueKey('chat-skill-office')), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-skill-writing')), findsOneWidget);
    expect(find.byIcon(Icons.description_rounded), findsOneWidget);
    expect(find.byIcon(Icons.edit_note_rounded), findsOneWidget);
    // Description is hidden in the list and shown only via the detail arrow.
    expect(find.textContaining('PDF、Word 与 Excel'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('chat-skill-info-office')));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.textContaining('PDF、Word 与 Excel'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);

    await tester.tap(find.byKey(const ValueKey('chat-skill-office')));
    await tester.pumpAndSettle();
    expect(selected?.name, 'office');
    expect(tester.takeException(), isNull);
  });

  testWidgets('failed catalog can be retried', (tester) async {
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChatSkillsSheet(
            s: LocaleStrings.of(1),
            loadCatalog: () async {
              if (++calls == 1) throw Exception('offline');
              return const HostedAgentSkillCatalog(
                resourceRevision: 2,
                skills: [],
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('chat-skills-retry')));
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(find.text(LocaleStrings.of(1).chatSkillsEmpty), findsOneWidget);
  });

  testWidgets('hides removed skills and renames active-recall display title', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChatSkillsSheet(
            s: LocaleStrings.of(1),
            loadCatalog: () async => const HostedAgentSkillCatalog(
              resourceRevision: 2,
              skills: [
                HostedAgentSkill(name: 'source-compare', description: 'Compare'),
                HostedAgentSkill(name: 'memory-timeline', description: 'Timeline'),
                HostedAgentSkill(name: 'evidence-check', description: 'Check'),
                HostedAgentSkill(name: 'active-recall', description: 'Quiz'),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('chat-skill-source-compare')), findsNothing);
    expect(find.byKey(const ValueKey('chat-skill-memory-timeline')), findsNothing);
    expect(find.byKey(const ValueKey('chat-skill-evidence-check')), findsNothing);
    expect(find.byKey(const ValueKey('chat-skill-active-recall')), findsOneWidget);
    expect(find.text('复习出题'), findsOneWidget);
  });

  testWidgets('sheet keeps a stable height while catalog loads to avoid popup jump', (
    tester,
  ) async {
    final completer = Completer<HostedAgentSkillCatalog>();
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () {
                showModalBottomSheet<HostedAgentSkill>(
                  context: context,
                  isScrollControlled: true,
                  backgroundColor: Colors.transparent,
                  builder: (_) => ChatSkillsSheet(
                    s: LocaleStrings.of(1),
                    loadCatalog: () => completer.future,
                  ),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final sheetFinder = find.byType(ChatSkillsSheet);
    expect(sheetFinder, findsOneWidget);
    final loadingHeight = tester.getSize(sheetFinder).height;
    expect(find.byKey(const ValueKey('chat-skills-loading')), findsOneWidget);

    completer.complete(
      const HostedAgentSkillCatalog(
        resourceRevision: 2,
        skills: [
          HostedAgentSkill(name: 'office', description: 'Read documents'),
          HostedAgentSkill(name: 'memora-assistant', description: 'Assistant'),
          HostedAgentSkill(name: 'web-research', description: 'Web'),
          HostedAgentSkill(name: 'memory-brief', description: 'Brief'),
          HostedAgentSkill(name: 'active-recall', description: 'Recall'),
          HostedAgentSkill(name: 'related-memories', description: 'Related'),
        ],
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.getSize(sheetFinder).height, loadingHeight);
    expect(find.byKey(const ValueKey('chat-skill-office')), findsOneWidget);
  });
}
