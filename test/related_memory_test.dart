import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive/hive.dart';
import 'package:memora/config/routes.dart';
import 'package:memora/data/models/passage.dart';
import 'package:memora/data/models/source_platform.dart';
import 'package:memora/data/repositories/article_repository.dart';
import 'package:memora/data/services/auth_service.dart';
import 'package:memora/data/services/related_memory.dart';
import 'package:memora/features/home/widgets/related_memory_banner.dart';
import 'package:memora/shared/providers/article_providers.dart';
import 'package:memora/shared/providers/auth_provider.dart';
import 'package:memora/shared/providers/recall_preferences_provider.dart';
import 'package:memora/shared/providers/settings_providers.dart';

void main() {
  final now = DateTime.now().toUtc();
  final fresh = Article(
    id: 'new',
    source: SourcePlatform.web,
    url: 'https://example.org/recent',
    title: 'Mixing watercolors',
    summary: 'Try a round brush.',
    tags: const ['Watercolors', 'brush'],
    createdAt: now.subtract(const Duration(hours: 2)),
  );
  final old = Article(
    id: 'old',
    source: SourcePlatform.wechat,
    url: 'https://example.org/favorite',
    title: 'Brush care',
    summary: 'Rinse and dry after use.',
    tags: const ['brush', 'watercolors'],
    isFavorite: true,
    createdAt: now.subtract(const Duration(days: 60)),
  );

  test(
    'requires published, distinct, nonsensitive saves and two supported tags',
    () {
      expect(relatedMemory([old, fresh], now)?.favoriteId, old.id);
      for (final other in [
        old.copyWith(isFavorite: false),
        old.copyWith(summaryFeedback: -1),
        old.copyWith(tags: ['brush', 'brush']),
        old.copyWith(title: 'Other', summary: 'Unrelated'),
        old.copyWith(originalText: '', summary: '', notes: 'Brush care'),
        old.copyWith(summary: 'Brush care and private medical details'),
        old.copyWith(url: fresh.url),
        old.copyWith(source: SourcePlatform.local),
        old.copyWith(localFilePath: 'file.pdf'),
        old.copyWith(processingStatus: ProcessingStatus.pending),
        old.copyWith(createdAt: now.subtract(const Duration(days: 366))),
      ]) {
        expect(relatedMemory([fresh, other], now), isNull);
      }
      expect(
        relatedMemory([fresh, old], now.add(const Duration(days: 2))),
        isNull,
      );
      expect(
        relatedMemory([fresh, old], now.subtract(const Duration(hours: 4))),
        isNull,
      );
    },
  );

  group('local reminders', () {
    final account = StateProvider<AuthSession?>((ref) => _session('one', 'a'));
    late ProviderContainer container;
    late _Repository repo;
    setUp(() async {
      final state = await Hive.openBox('sync_state', bytes: Uint8List(0));
      await state.put('local_vault_owner', 'one');
      await Hive.openBox('recall_preferences', bytes: Uint8List(0));
      repo = _Repository([fresh, old]);
      container = ProviderContainer(
        overrides: [
          hiveInitProvider.overrideWith((ref) async {}),
          currentSessionProvider.overrideWith((ref) => ref.watch(account)),
          articleRepositoryProvider.overrideWith((ref) async => repo),
          languageIndexProvider.overrideWithValue(2),
        ],
      );
      container.read(recallPreferencesProvider);
      await Future<void>.delayed(Duration.zero);
    });
    tearDown(() async {
      container.dispose();
      await Hive.close();
    });

    test(
      'chat references are built in, isolated and reset without a switch',
      () async {
        final controller = container.read(recallPreferencesProvider.notifier);
        await controller.ready;
        final first = container.read(recallPreferencesProvider)!;
        expect(first.epoch, isNotNull);
        expect(first.suggestions, isFalse);
        final reset = controller.resetHistory();
        final changed = container.read(recallPreferencesProvider)!.epoch;
        expect(changed, isNotNull);
        expect(changed, isNot(first.epoch));
        await reset;
        for (final next in [_session('two', 'a'), _session('one', 'b')]) {
          container.read(account.notifier).state = next;
          await container.read(recallPreferencesProvider.notifier).ready;
          final other = container.read(recallPreferencesProvider)!.epoch;
          expect(other, isNotNull);
          expect(other, isNot(changed));
        }
        container.read(account.notifier).state = _session('one', 'a');
        await container.read(recallPreferencesProvider.notifier).ready;
        expect(container.read(recallPreferencesProvider)!.epoch, changed);
      },
    );

    test(
      'opt-in and seven-day cooldown are scoped to both account and device',
      () async {
        final controller = container.read(recallPreferencesProvider.notifier);
        expect(await controller.claimSuggestion(now), isFalse);
        await controller.setSuggestions(true);
        expect(
          await Future.wait([
            controller.claimSuggestion(now),
            controller.claimSuggestion(now),
          ]),
          [true, false],
        );
        await controller.setSuggestions(false);
        await controller.setSuggestions(true);
        expect(
          await controller.claimSuggestion(now.add(const Duration(days: 6))),
          isFalse,
        );
        for (final session in [
          _session('two', 'a'),
          _session('one', 'b'),
          null,
        ]) {
          container.read(account.notifier).state = session;
          expect(container.read(recallPreferencesProvider), isNull);
          await Future<void>.delayed(Duration.zero);
          expect(
            container.read(recallPreferencesProvider)?.suggestions,
            isNot(true),
          );
        }
        container.read(account.notifier).state = _session('one', 'a');
        container.read(recallPreferencesProvider);
        await Future<void>.delayed(Duration.zero);
        final restored = container.read(recallPreferencesProvider)!;
        expect(restored.due(now), isFalse);
        expect(restored.due(now.add(const Duration(days: 7))), isTrue);
      },
    );

    for (final removed in [false, true]) {
      testWidgets(
        'only visible in foreground, validates on open (removed=$removed)',
        (tester) async {
          final router = GoRouter(
            initialLocation: AppRoutes.knowledge,
            routes: [
              GoRoute(
                path: AppRoutes.knowledge,
                builder: (_, _) => const Scaffold(body: RelatedMemoryBanner()),
              ),
              GoRoute(
                path: '/summary/:id',
                builder: (_, state) => Text(state.pathParameters['id']!),
              ),
            ],
          );
          addTearDown(router.dispose);
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
          await container
              .read(recallPreferencesProvider.notifier)
              .setSuggestions(true);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp.router(routerConfig: router),
            ),
          );
          await tester.pumpAndSettle();
          final open = find.byKey(const ValueKey('open-related-memory'));
          expect(open, findsNothing);
          expect(container.read(recallPreferencesProvider)?.lastShown, isNull);
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await tester.pumpAndSettle();
          expect(open, findsOneWidget);
          expect(find.textContaining(old.title), findsNothing);
          if (removed) repo.items.removeLast();
          await tester.tap(open);
          await tester.pumpAndSettle();
          expect(find.text('old'), removed ? findsNothing : findsOneWidget);
          if (!removed) router.pop();
          await tester.pumpAndSettle();
          expect(open, findsNothing);
        },
      );
    }
  });
}

class _Repository extends Fake implements ArticleRepository {
  final List<Article> items;
  _Repository(this.items);
  @override
  List<Article> getAll() => [...items];
  @override
  Article? getById(String id) => items.where((a) => a.id == id).firstOrNull;
}

AuthSession _session(String id, String device) => AuthSession(
  accessToken: '',
  refreshToken: '',
  refreshTokenExpiresAt: null,
  user: AuthUser(
    id: id,
    email: '',
    displayName: null,
    status: 'active',
    plan: 'free',
    storageUsedBytes: '0',
  ),
  device: AuthDevice(
    id: device,
    userId: id,
    deviceName: 'test',
    platform: 'test',
    appVersion: '1',
  ),
);
