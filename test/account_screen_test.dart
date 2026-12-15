import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memora/data/models/settings.dart';
import 'package:memora/data/services/auth_service.dart';
import 'package:memora/features/settings/account_screen.dart';
import 'package:memora/features/settings/subscription_screen.dart';
import 'package:memora/shared/providers/article_providers.dart';
import 'package:memora/shared/providers/auth_provider.dart';
import 'package:memora/shared/providers/settings_providers.dart';
import 'package:memora/shared/providers/sync_providers.dart';

void main() {
  Future<ProviderContainer> pumpAccountScreen(
    WidgetTester tester, {
    AuthSession? initialSession,
    _TestAuthService? authService,
    AppSettings? initialSettings,
  }) async {
    late final ProviderContainer container;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          hiveInitProvider.overrideWith((ref) => Completer<void>().future),
          authServiceProvider.overrideWithValue(
            authService ?? _TestAuthService(initialSession),
          ),
          settingsProvider.overrideWith(
            (ref) => _TestSettingsNotifier(
              ref,
              initialSettings ?? AppSettings(languageIndex: 1),
            ),
          ),
          usageDaysProvider.overrideWithValue(7),
          articlesCountProvider.overrideWithValue(12),
          totalTokensUsedProvider.overrideWithValue(3450),
          syncOutboxCountProvider.overrideWith((ref) => Stream.value(0)),
          syncConflictCountProvider.overrideWith((ref) => Stream.value(0)),
          syncLastSyncAtProvider.overrideWith((ref) async => null),
        ],
        child: MaterialApp(
          locale: const Locale('zh'),
          supportedLocales: const [Locale('en'), Locale('zh')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: Builder(
            builder: (context) {
              container = ProviderScope.containerOf(context);
              return const AccountScreen();
            },
          ),
        ),
      ),
    );
    await container.read(authControllerProvider.notifier).initialLoad;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    return container;
  }

  testWidgets('allows choosing a built-in SVG avatar from AccountScreen', (
    tester,
  ) async {
    final container = await pumpAccountScreen(tester);

    await tester.tap(find.byKey(const ValueKey('account-avatar-button')));
    await tester.pumpAndSettle();

    expect(find.text('选择头像'), findsOneWidget);
    expect(find.text('橘猫'), findsOneWidget);
    expect(find.text('小鲸鱼'), findsOneWidget);

    await tester.tap(find.text('狐狸'));
    await tester.pumpAndSettle();

    expect(container.read(avatarIdProvider), 'fox');
    expect(find.text('选择头像'), findsNothing);
  });

  testWidgets('allows editing local account name when signed out', (
    tester,
  ) async {
    final container = await pumpAccountScreen(tester);

    expect(find.text('账号'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey('account-name-button')));
    await tester.pumpAndSettle();

    expect(find.text('更改账号名称'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '记忆探索者');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(container.read(localDisplayNameProvider), '记忆探索者');
    expect(find.text('记忆探索者'), findsOneWidget);
  });

  testWidgets('displays and updates backend displayName when signed in', (
    tester,
  ) async {
    final session = AuthSession(
      accessToken:
          'eyJhbGciOiJub25lIn0.eyJzZXNzaW9uSWQiOiIxMTExMTExMS0xMTExLTExMTEtMTExMS0xMTExMTExMTExMTEiLCJkZXZpY2VJZCI6IjIyMjIyMjIyLTIyMjItMjIyMi0yMjIyLTIyMjIyMjIyMjIyMiJ9.sig',
      refreshToken: 'refresh',
      refreshTokenExpiresAt: null,
      user: const AuthUser(
        id: 'u1',
        email: 'reader@example.com',
        displayName: '旧昵称',
        status: 'active',
        plan: 'free',
        storageUsedBytes: '0',
      ),
      device: const AuthDevice(
        id: 'd1',
        userId: 'u1',
        deviceName: 'Phone',
        platform: 'android',
        appVersion: '2.0.0',
      ),
    );
    final authService = _TestAuthService(session);
    final container = await pumpAccountScreen(
      tester,
      initialSession: session,
      authService: authService,
    );

    expect(find.text('旧昵称'), findsOneWidget);
    expect(find.text('reader@example.com'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('account-name-button')));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), '新星旅人');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(authService.updatedNames, ['新星旅人']);
    expect(container.read(currentDisplayNameProvider), '新星旅人');
    expect(find.text('新星旅人'), findsOneWidget);
  });

  testWidgets('AccountScreen shows the plan badge and subscription entry', (
    tester,
  ) async {
    final session = AuthSession(
      accessToken:
          'eyJhbGciOiJub25lIn0.eyJzZXNzaW9uSWQiOiIxMTExMTExMS0xMTExLTExMTEtMTExMS0xMTExMTExMTExMTEiLCJkZXZpY2VJZCI6IjIyMjIyMjIyLTIyMjItMjIyMi0yMjIyLTIyMjIyMjIyMjIyMiJ9.sig',
      refreshToken: 'refresh',
      refreshTokenExpiresAt: null,
      user: const AuthUser(
        id: 'u1',
        email: 'pro@example.com',
        displayName: 'Pro用户',
        status: 'active',
        plan: 'pro',
        planExpiresAt: '2027-01-01T00:00:00.000Z',
        subscription: AuthSubscription(
          tier: 'pro',
          expiresAt: '2027-01-01T00:00:00.000Z',
          active: true,
          limits: {'chat': 150, 'summary': 125, 'image': 75, 'web': 75},
        ),
        storageUsedBytes: '0',
      ),
      device: const AuthDevice(
        id: 'd1',
        userId: 'u1',
        deviceName: 'Phone',
        platform: 'android',
        appVersion: '2.0.0',
      ),
    );
    await pumpAccountScreen(tester, initialSession: session);

    expect(
      find.byKey(const ValueKey('account-membership-badge')),
      findsOneWidget,
    );
    expect(find.text('PRO 会员'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('account-subscription-entry')),
      findsOneWidget,
    );
    expect(find.text('Memora Pro'), findsOneWidget);
    expect(find.text('管理订阅'), findsOneWidget);
  });

  testWidgets('SubscriptionScreen renders tiers and redeems a code', (
    tester,
  ) async {
    final session = AuthSession(
      accessToken:
          'eyJhbGciOiJub25lIn0.eyJzZXNzaW9uSWQiOiIxMTExMTExMS0xMTExLTExMTEtMTExMS0xMTExMTExMTExMTEiLCJkZXZpY2VJZCI6IjIyMjIyMjIyLTIyMjItMjIyMi0yMjIyLTIyMjIyMjIyMjIyMiJ9.sig',
      refreshToken: 'refresh',
      refreshTokenExpiresAt: null,
      user: const AuthUser(
        id: 'u1',
        email: 'reader@example.com',
        displayName: '读者',
        status: 'active',
        plan: 'free',
        subscription: AuthSubscription(
          tier: 'free',
          expiresAt: null,
          active: false,
          limits: {'chat': 37},
        ),
        storageUsedBytes: '0',
      ),
      device: const AuthDevice(
        id: 'd1',
        userId: 'u1',
        deviceName: 'Phone',
        platform: 'android',
        appVersion: '2.0.0',
      ),
    );
    final authService = _TestAuthService(session);
    late final ProviderContainer container;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          hiveInitProvider.overrideWith((ref) => Completer<void>().future),
          authServiceProvider.overrideWithValue(authService),
          settingsProvider.overrideWith(
            (ref) => _TestSettingsNotifier(ref, AppSettings(languageIndex: 1)),
          ),
          subscriptionTiersProvider.overrideWith(
            (ref) async => SubscriptionTierConfig.defaults,
          ),
        ],
        child: MaterialApp(
          locale: const Locale('zh'),
          supportedLocales: const [Locale('en'), Locale('zh')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: Builder(
            builder: (context) {
              container = ProviderScope.containerOf(context);
              return const SubscriptionScreen();
            },
          ),
        ),
      ),
    );
    await container.read(authControllerProvider.notifier).initialLoad;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();

    expect(find.text('会员与订阅'), findsOneWidget);
    expect(find.text('Memora Free'), findsOneWidget);
    expect(find.text('37 次'), findsOneWidget);
    expect(find.text('25 次'), findsOneWidget);
    await tester.tap(find.text('Plus'));
    await tester.pumpAndSettle();
    expect(find.text('Memora Plus'), findsOneWidget);
    expect(find.text('60 次'), findsOneWidget);
    await tester.tap(find.text('Pro'));
    await tester.pumpAndSettle();
    expect(find.text('Memora Pro'), findsOneWidget);
    expect(find.text('150 次'), findsOneWidget);
    expect(container.read(currentEffectiveTierProvider), 'free');

    await tester.tap(find.byKey(const ValueKey('compare-plans')));
    await tester.pumpAndSettle();
    for (final value in ['37', '60', '150', '12']) {
      expect(find.text(value), findsWidgets);
    }
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    final action = find.byKey(const ValueKey('membership-action'));
    await tester.scrollUntilVisible(action, 120);
    await tester.pumpAndSettle();
    await tester.tap(action);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('redeem-code-submit')));
    await tester.pumpAndSettle();
    expect(find.text('请输入兑换码'), findsOneWidget);
    expect(authService.redeemedCodes, isEmpty);
    await tester.enterText(
      find.byKey(const ValueKey('redeem-code-field')),
      'mem-1234-abcd-5678',
    );
    final submit = find.byKey(const ValueKey('redeem-code-submit'));
    final request = authService.redemption = Completer<void>();
    await tester.tap(submit);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(submit);
    await tester.binding.handlePopRoute();
    await tester.tapAt(const Offset(15, 15));
    await tester.drag(find.text('兑换会员'), const Offset(0, 380));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('兑换中…'), findsOneWidget);
    final codeField = find.byKey(const ValueKey('redeem-code-field'));
    expect(tester.widget<TextField>(codeField).obscureText, isTrue);
    expect(authService.redeemedCodes, ['MEM-1234-ABCD-5678']);
    request.completeError(Exception('兑换失败'));
    await tester.pumpAndSettle();
    expect(find.textContaining('兑换失败'), findsOneWidget);
    expect(tester.widget<TextField>(codeField).obscureText, isFalse);
    expect(
      tester.widget<TextField>(codeField).controller!.text,
      'mem-1234-abcd-5678',
    );
    expect(find.text('兑换成功'), findsNothing);
    expect(container.read(currentEffectiveTierProvider), 'free');

    authService.redemption = null;
    await tester.tap(submit);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pump(const Duration(milliseconds: 450));
    expect(find.text('兑换成功'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.text('兑换成功'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(authService.redeemedCodes, List.filled(2, 'MEM-1234-ABCD-5678'));
    expect(container.read(currentEffectiveTierProvider), 'plus');
    expect(find.byKey(const ValueKey('redeem-code-field')), findsNothing);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 400));
    await tester.pumpAndSettle();
    expect(find.text('Memora Plus'), findsOneWidget);
  });

  testWidgets('Signed-out readers can compare plans on a narrow screen', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authServiceProvider.overrideWithValue(_TestAuthService(null)),
          subscriptionTiersProvider.overrideWith(
            (ref) async => SubscriptionTierConfig.defaults,
          ),
        ],
        child: MaterialApp(
          theme: ThemeData.dark(),
          home: const SubscriptionScreen(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(1.5)),
            child: child!,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    await tester.scrollUntilVisible(
      find.text('Compare plans').hitTestable(),
      120,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Compare plans'));
    await tester.pumpAndSettle();
    expect(find.text('Current plan · Free'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Sign in to manage plan'), 150);
    expect(tester.takeException(), isNull);
  });
}

class _TestSettingsNotifier extends SettingsNotifier {
  _TestSettingsNotifier(super.ref, AppSettings initial) {
    state = AsyncValue.data(initial);
  }

  @override
  Future<void> setAvatarId(String avatarId) async {
    final current = state.valueOrNull ?? AppSettings();
    state = AsyncValue.data(current.copyWith(avatarId: avatarId));
  }

  @override
  Future<void> setLocalDisplayName(String name) async {
    final current = state.valueOrNull ?? AppSettings();
    state = AsyncValue.data(current.copyWith(localDisplayName: name.trim()));
  }
}

class _TestAuthService extends AuthService {
  final AuthSession? _initial;
  final List<String?> updatedNames = [];
  Completer<void>? redemption;
  final List<String> redeemedCodes = [];

  _TestAuthService(this._initial);

  @override
  Future<AuthSession?> loadSession() async => _initial;

  @override
  Future<AuthSession?> getMe(AuthSession session) async => session;

  @override
  Future<AuthSession> redeemSubscriptionCode(
    AuthSession session,
    String code,
  ) async {
    final normalized = code.trim().toUpperCase();
    redeemedCodes.add(normalized);
    await redemption?.future;
    const sub = AuthSubscription(
      tier: 'plus',
      expiresAt: '2027-06-01T00:00:00.000Z',
      active: true,
      limits: {'chat': 60, 'summary': 50, 'image': 30, 'web': 30},
    );
    return session.copyWith(
      user: session.user.copyWith(
        plan: 'plus',
        planExpiresAt: sub.expiresAt,
        subscription: sub,
      ),
    );
  }

  @override
  Future<AuthSession> updateDisplayName(
    AuthSession session,
    String? displayName,
  ) async {
    final trimmed = displayName?.trim() ?? '';
    final normalized = trimmed.isEmpty ? null : trimmed;
    updatedNames.add(normalized);
    return session.copyWith(
      user: session.user.copyWith(displayName: normalized),
    );
  }
}
