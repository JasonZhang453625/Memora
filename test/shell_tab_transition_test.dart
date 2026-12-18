import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:memora/config/routes.dart';
import 'package:memora/config/theme.dart';
import 'package:memora/data/models/passage.dart';
import 'package:memora/data/services/auth_service.dart';
import 'package:memora/features/shell/animated_branch_container.dart';
import 'package:memora/features/shell/app_shell.dart';
import 'package:memora/shared/providers/auth_provider.dart';
import 'package:memora/shared/providers/connectivity_provider.dart';
import 'package:memora/shared/providers/passage_providers.dart';
import 'package:memora/shared/providers/settings_providers.dart';

class _SignedOutAuth extends AuthService {
  @override
  Future<AuthSession?> loadSession() async => null;
}

class _CounterBranchPage extends StatefulWidget {
  final String label;

  const _CounterBranchPage({super.key, required this.label});

  @override
  State<_CounterBranchPage> createState() => _CounterBranchPageState();
}

class _CounterBranchPageState extends State<_CounterBranchPage> {
  int _count = 0;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('${widget.label}: $_count'),
          TextButton(
            onPressed: () => setState(() => _count++),
            child: Text('increment-${widget.label}'),
          ),
        ],
      ),
    );
  }
}

Future<GoRouter> _pumpShellTabs(
  WidgetTester tester, {
  bool reducedMotion = false,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(384, 800);
  addTearDown(tester.view.reset);

  final router = GoRouter(
    initialLocation: AppRoutes.chat,
    routes: [
      StatefulShellRoute(
        builder: (_, _, shell) => AppShell(navigationShell: shell),
        navigatorContainerBuilder: (_, shell, children) =>
            AnimatedShellBranchContainer(
              currentIndex: shell.currentIndex,
              children: children,
            ),
        branches: [
          for (final path in [
            AppRoutes.chat,
            AppRoutes.knowledge,
            AppRoutes.inbox,
            AppRoutes.settings,
          ])
            StatefulShellBranch(
              routes: [
                GoRoute(
                  path: path,
                  builder: (_, _) => _CounterBranchPage(
                    key: ValueKey('page-$path'),
                    label: path,
                  ),
                ),
              ],
            ),
        ],
      ),
    ],
  );
  addTearDown(router.dispose);

  final container = ProviderContainer(
    overrides: [
      authServiceProvider.overrideWithValue(_SignedOutAuth()),
      hiveInitProvider.overrideWith((ref) => Completer<void>().future),
      languageIndexProvider.overrideWith((ref) => 1),
      hideInboxTabProvider.overrideWith((ref) => true),
      connectivityProvider.overrideWith((ref) => Stream.value(true)),
      pendingArticlesProvider.overrideWith(
        (ref) => const AsyncData(<Article>[]),
      ),
    ],
  );
  addTearDown(container.dispose);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        routerConfig: router,
        theme: AppTheme.lightTheme,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(disableAnimations: reducedMotion),
          child: child!,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return router;
}

bool _isOffstage(WidgetTester tester, int branchIndex) {
  final offstageFinder = find.ancestor(
    of: find.byKey(
      AnimatedShellBranchContainer.branchKey(branchIndex),
      skipOffstage: false,
    ),
    matching: find.byType(Offstage, skipOffstage: false),
  );
  return tester.widget<Offstage>(offstageFinder.first).offstage;
}

double _branchOpacity(WidgetTester tester, int branchIndex) {
  return tester
      .widget<Opacity>(
        find.byKey(
          AnimatedShellBranchContainer.branchOpacityKey(branchIndex),
          skipOffstage: false,
        ),
      )
      .opacity;
}

double _branchDx(WidgetTester tester, int branchIndex) {
  return tester
      .getTopLeft(
        find.byKey(AnimatedShellBranchContainer.branchOpacityKey(branchIndex)),
      )
      .dx;
}

void main() {
  testWidgets(
    'switching among recall, memory, and settings slides directionally with cross-fade and preserves branch state',
    (tester) async {
      await _pumpShellTabs(tester);

      // Increment state on branch 0 (回忆) to prove branch widgets are preserved.
      await tester.tap(find.text('increment-/chat'));
      await tester.pump();
      expect(find.text('/chat: 1'), findsOneWidget);

      // 0 (回忆) -> 1 (记忆): outgoing slides left & fades out; incoming slides from right & fades in.
      await tester.tap(find.text('记忆').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));

      expect(_isOffstage(tester, 0), isFalse);
      expect(_isOffstage(tester, 1), isFalse);
      expect(_branchDx(tester, 0), lessThan(0.0));
      expect(_branchDx(tester, 1), greaterThan(0.0));
      expect(_branchOpacity(tester, 0), inExclusiveRange(0.0, 1.0));
      expect(_branchOpacity(tester, 1), inExclusiveRange(0.0, 1.0));

      await tester.pumpAndSettle();
      expect(_isOffstage(tester, 0), isTrue);
      expect(_isOffstage(tester, 1), isFalse);
      expect(_branchDx(tester, 1), 0.0);
      expect(_branchOpacity(tester, 1), 1.0);
      expect(tester.binding.hasScheduledFrame, isFalse);

      // 1 (记忆) -> 3 (设置)
      await tester.tap(find.text('设置').last);
      await tester.pumpAndSettle();
      expect(_isOffstage(tester, 1), isTrue);
      expect(_isOffstage(tester, 3), isFalse);

      // 3 (设置) -> 1 (记忆): moving left slides outgoing right and incoming from left.
      await tester.tap(find.text('记忆').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));

      expect(_isOffstage(tester, 3), isFalse);
      expect(_isOffstage(tester, 1), isFalse);
      expect(_branchDx(tester, 3), greaterThan(0.0));
      expect(_branchDx(tester, 1), lessThan(0.0));
      expect(_branchOpacity(tester, 3), inExclusiveRange(0.0, 1.0));
      expect(_branchOpacity(tester, 1), inExclusiveRange(0.0, 1.0));

      await tester.pumpAndSettle();
      expect(_isOffstage(tester, 3), isTrue);
      expect(_isOffstage(tester, 1), isFalse);

      // 1 (记忆) -> 0 (回忆): preserved state remains intact.
      await tester.tap(find.text('回忆').last);
      await tester.pumpAndSettle();
      expect(_isOffstage(tester, 1), isTrue);
      expect(_isOffstage(tester, 0), isFalse);
      expect(find.text('/chat: 1'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('rapid consecutive tab switches settle cleanly on the latest tab', (
    tester,
  ) async {
    await _pumpShellTabs(tester);

    await tester.tap(find.text('记忆').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));

    await tester.tap(find.text('设置').last);
    await tester.pumpAndSettle();

    expect(_isOffstage(tester, 0), isTrue);
    expect(_isOffstage(tester, 1), isTrue);
    expect(_isOffstage(tester, 3), isFalse);
    expect(_branchDx(tester, 3), 0.0);
    expect(_branchOpacity(tester, 3), 1.0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('reduced motion switches tabs immediately without slide or fade', (
    tester,
  ) async {
    await _pumpShellTabs(tester, reducedMotion: true);

    await tester.tap(find.text('记忆').last);
    await tester.pump();

    expect(_isOffstage(tester, 0), isTrue);
    expect(_isOffstage(tester, 1), isFalse);
    expect(_branchDx(tester, 1), 0.0);
    expect(_branchOpacity(tester, 1), 1.0);
    await tester.pumpWidget(const SizedBox());
  });
}
