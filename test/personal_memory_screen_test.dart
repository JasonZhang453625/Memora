import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive/hive.dart';
import 'package:memora/config/routes.dart';
import 'package:memora/data/services/account_vault.dart';
import 'package:memora/data/services/auth_service.dart';
import 'package:memora/data/services/memory_sync_state.dart';
import 'package:memora/features/home/home_screen.dart';
import 'package:memora/features/home/personal_memory_screen.dart';
import 'package:memora/shared/providers/auth_provider.dart';
import 'package:memora/shared/providers/filter_providers.dart';
import 'package:memora/shared/providers/passage_providers.dart';
import 'package:memora/shared/providers/settings_providers.dart';
import 'package:memora/shared/providers/user_guide_provider.dart';
import 'package:memora/shared/widgets/glass_surface.dart';

void main() {
  testWidgets(
    'About me is first in All, even with an empty library and a visible guide',
    (tester) async {
      final container = ProviderContainer(
        overrides: [
          hiveInitProvider.overrideWith((ref) => Completer<void>().future),
          languageIndexProvider.overrideWithValue(1),
          currentSessionProvider.overrideWithValue(null),
          userGuideVisibilityProvider.overrideWith((_) async => true),
          filteredArticlesProvider.overrideWithValue(const AsyncData([])),
        ],
      );
      addTearDown(container.dispose);
      final router = GoRouter(
        routes: [
          GoRoute(path: '/', builder: (_, _) => const HomeScreen()),
          GoRoute(
            path: AppRoutes.personalMemory,
            builder: (_, _) => const PersonalMemoryScreen(),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pumpAndSettle();
      final card = find.byType(PersonalMemoryCard);
      final titleText = tester.widget<Text>(
        find.descendant(of: card, matching: find.text('关于我')),
      );
      expect(titleText.style?.fontWeight, FontWeight.bold);
      expect(
        find.descendant(
          of: card,
          matching: find.byIcon(Icons.push_pin_rounded),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: card,
          matching: find.byIcon(Icons.auto_awesome_rounded),
        ),
        findsNothing,
      );
      final logoImage = tester.widget<Image>(
        find.descendant(of: card, matching: find.byType(Image)),
      );
      expect(
        logoImage.image,
        const AssetImage('assets/branding/memora_logo.png'),
      );
      final glassSurface = tester.widget<GlassSurface>(
        find.descendant(of: card, matching: find.byType(GlassSurface)),
      );
      expect(glassSurface.optics?.shadowOpacity, 0.0);
      expect(glassSurface.optics?.rim, greaterThan(0.5));
      expect(
        tester.getTopLeft(card).dy,
        lessThan(
          tester.getTopLeft(find.byKey(const ValueKey('user-guide-card'))).dy,
        ),
      );
      for (final filter in [
        searchQueryProvider,
        selectedSourceProvider,
        selectedFolderIdProvider,
        selectedFilterGroupProvider,
      ]) {
        container.read(filter.notifier).state = 'other';
        await tester.pumpAndSettle();
        expect(card, findsNothing);
        container.read(filter.notifier).state = '';
        await tester.pumpAndSettle();
        expect(card, findsOneWidget);
      }
      await tester.tap(card);
      await tester.pumpAndSettle();
      expect(find.text('登录后查看个人记忆'), findsOneWidget);
    },
  );

  testWidgets(
    'personal memory follows sync and logout without disclosing unconfirmed or expired values',
    (tester) async {
      final session = StateProvider<AuthSession?>(
        (_) => const AuthSession(
          accessToken: '',
          refreshToken: '',
          refreshTokenExpiresAt: null,
          user: AuthUser(
            id: 'alpha',
            email: '',
            displayName: null,
            status: 'active',
            plan: 'free',
            storageUsedBytes: '0',
          ),
          device: AuthDevice(
            id: 'test',
            userId: 'alpha',
            deviceName: 'Test',
            platform: 'test',
            appVersion: null,
          ),
        ),
      );
      late Directory temp;
      late Box<dynamic> box;
      final owner = MemorySyncState.owner('alpha');
      await tester.runAsync(() async {
        temp = await Directory.systemTemp.createTemp('personal-view-');
        Hive.init(temp.path);
        final vault = await AccountVault.select('alpha');
        box = await vault.openBox<dynamic>(MemorySyncState.boxName);
        await box.put(owner, {
          'facts': {
            '姓名': {
              'text': 'Alice',
              'kind': 'identity',
              'source': 'explicit',
              'at': 1,
            },
            '城市': {'text': '南京', 'kind': 'fact', 'source': 'explicit', 'at': 2},
            '目标': {'text': '已过期目标', 'kind': 'goal', 'source': 'chat', 'at': 1},
          },
          'syncDisputed': [MemorySyncState.item('alpha', '城市')],
        });
      });
      addTearDown(() async {
        await Hive.close();
        await temp.delete(recursive: true);
      });
      final container = ProviderContainer(
        overrides: [
          languageIndexProvider.overrideWithValue(1),
          currentSessionProvider.overrideWith((ref) => ref.watch(session)),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: PersonalMemoryScreen()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Alice'), findsOneWidget);
      final factsCard = tester.widget<GlassCard>(find.byType(GlassCard));
      expect(factsCard.showShadow, isFalse);
      expect(find.textContaining('南京'), findsNothing);
      expect(find.textContaining('已过期目标'), findsNothing);
      expect(find.text('有记忆待确认'), findsOneWidget);
      expect((box.get(owner) as Map).containsKey('syncPending'), isFalse);
      await tester.runAsync(() async {
        await box.put(owner, {
          'facts': {
            '姓名': {
              'text': 'Zoe',
              'kind': 'identity',
              'source': 'explicit',
              'at': 3,
            },
          },
        });
      });
      MemorySyncState.notify('alpha');
      await tester.pumpAndSettle();
      expect(find.textContaining('Alice'), findsNothing);
      expect(find.textContaining('Zoe'), findsOneWidget);
      container.read(session.notifier).state = null;
      await tester.pumpAndSettle();
      expect(find.textContaining('Zoe'), findsNothing);
      expect(find.text('登录后查看个人记忆'), findsOneWidget);
    },
  );
}
