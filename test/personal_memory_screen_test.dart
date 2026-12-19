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
import 'package:memora/data/services/sync_outbox_service.dart';
import 'package:memora/shared/providers/sync_providers.dart';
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
        await vault.openBox<dynamic>('sync_outbox');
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
          'syncSequences': {
            MemorySyncState.item('alpha', '姓名'): 1,
            MemorySyncState.item('alpha', '城市'): 2,
            MemorySyncState.item('alpha', '目标'): 3,
          },
          'syncCursor': 3,
          'personalProfile': {
            'version': 1,
            'head': '3',
            'sections': [
              {
                'title': '基本情况',
                'items': [
                  {
                    'text': '称呼是 Alice',
                    'refs': ['1'],
                  },
                ],
              },
              {
                'title': '有争议的地区',
                'items': [
                  {
                    'text': '居住南京',
                    'refs': ['2'],
                  },
                ],
              },
              {
                'title': '已过期的个人信息',
                'items': [
                  {
                    'text': '旧目标',
                    'refs': ['3'],
                  },
                ],
              },
            ],
          },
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
      expect(find.text('基本情况'), findsOneWidget);
      expect(find.text('有争议的地区'), findsNothing);
      expect(find.text('已过期的个人信息'), findsNothing);
      await tester.tap(find.text('称呼是 Alice'));
      await tester.pumpAndSettle();
      expect(find.text('依据的内容'), findsOneWidget);
      expect(find.text('Alice'), findsOneWidget);
      expect(find.textContaining('南京'), findsNothing);
      expect(find.textContaining('已过期目标'), findsNothing);
      expect(find.text('有记忆待确认'), findsOneWidget);
      expect((box.get(owner) as Map).containsKey('syncPending'), isFalse);
      final outbox = container.read(syncOutboxProvider);
      final withdrawal = SyncOutboxRecord.create(
        accountId: 'alpha',
        collection: SyncCollections.chatThreads,
        itemId: 'old-thread',
        operation: SyncOperation.delete,
      );
      await tester.runAsync(() async {
        final first = Map<String, dynamic>.from(box.get(owner) as Map);
        await box.put(owner, {
          ...first,
          'facts': {
            ...first['facts'] as Map,
            '乐器': {
              'text': '练习长笛',
              'kind': 'fact',
              'source': 'chat',
              'at': DateTime.now().millisecondsSinceEpoch,
            },
          },
          'syncSequences': {
            ...first['syncSequences'] as Map,
            MemorySyncState.item('alpha', '乐器'): 4,
          },
          'syncCursor': 4,
          'syncSourceIds': {
            MemorySyncState.item('alpha', '乐器'): ['old-thread'],
          },
          'personalProfile': {
            'version': 1,
            'head': '4',
            'sections': [
              {
                'title': '音乐爱好',
                'items': [
                  {
                    'text': '经常吹长笛',
                    'refs': ['4'],
                  },
                ],
              },
            ],
          },
        });
      });
      MemorySyncState.notify('alpha');
      await tester.pumpAndSettle();
      expect(find.text('音乐爱好'), findsOneWidget);
      await tester.runAsync(() async {
        await outbox.enqueue(withdrawal);
      });
      await tester.pumpAndSettle();
      expect(find.text('音乐爱好'), findsNothing);
      expect(find.textContaining('长笛'), findsNothing);
      expect(find.textContaining('Alice'), findsOneWidget);
      await tester.runAsync(() async {
        await outbox.removeAll([withdrawal.id]);
      });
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
