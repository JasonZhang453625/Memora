import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memora/data/models/settings.dart';
import 'package:memora/features/settings/settings_screen.dart';
import 'package:memora/shared/providers/auth_provider.dart';
import 'package:memora/shared/providers/settings_providers.dart';
import 'package:memora/shared/widgets/account_avatar.dart';

class _TestSettingsNotifier extends SettingsNotifier {
  _TestSettingsNotifier(super.ref, [AppSettings? settings]) {
    state = AsyncValue.data(settings ?? AppSettings());
  }
}

void main() {
  Future<void> pumpSettings(
    WidgetTester tester, {
    String avatarId = 'cat',
    bool isLoggedIn = false,
    String? email,
    String? remoteDisplayName,
    String localDisplayName = '',
    String tier = 'free',
    int languageIndex = 1,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          languageIndexProvider.overrideWithValue(languageIndex),
          settingsProvider.overrideWith(
            (ref) => _TestSettingsNotifier(
              ref,
              AppSettings(
                avatarId: avatarId,
                localDisplayName: localDisplayName,
              ),
            ),
          ),
          avatarIdProvider.overrideWithValue(avatarId),
          articlesCountProvider.overrideWithValue(12),
          usageDaysProvider.overrideWithValue(5),
          isLoggedInProvider.overrideWithValue(isLoggedIn),
          currentEmailProvider.overrideWithValue(email),
          currentDisplayNameProvider.overrideWithValue(remoteDisplayName),
          localDisplayNameProvider.overrideWithValue(localDisplayName),
          currentEffectiveTierProvider.overrideWithValue(tier),
        ],
        child: const MaterialApp(home: SettingsScreen()),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('settings account card renders avatar, account name, and free badge', (
    tester,
  ) async {
    await pumpSettings(
      tester,
      localDisplayName: '记忆旅人',
      tier: 'free',
    );

    final avatarFinder = find.byType(AccountAvatar);
    expect(avatarFinder, findsOneWidget);
    final avatar = tester.widget<AccountAvatar>(avatarFinder);
    expect(avatar.size, 48);
    expect(find.byType(AvatarPresetImage), findsOneWidget);
    expect(find.text('记忆旅人'), findsOneWidget);
    expect(find.text('免费版'), findsOneWidget);
  });

  testWidgets('plus tier card uses Plus colors, display name, and PLUS badge', (
    tester,
  ) async {
    await pumpSettings(
      tester,
      isLoggedIn: true,
      email: 'alice@example.com',
      remoteDisplayName: 'Alice',
      tier: 'plus',
    );

    expect(find.text('Alice'), findsOneWidget);
    expect(find.text('PLUS 会员'), findsOneWidget);
    final ink = tester.widget<Ink>(
      find.descendant(
        of: find.byKey(const ValueKey('settings-account-card')),
        matching: find.byType(Ink),
      ),
    );
    final gradient = (ink.decoration as BoxDecoration).gradient as LinearGradient;
    expect(gradient.colors, contains(const Color(0xFF00AEEF)));
  });

  testWidgets('pro tier card uses Pro gold colors, email fallback, and PRO badge', (
    tester,
  ) async {
    await pumpSettings(
      tester,
      isLoggedIn: true,
      email: 'pro@example.com',
      remoteDisplayName: '',
      tier: 'pro',
    );

    expect(find.text('pro@example.com'), findsOneWidget);
    expect(find.text('PRO 会员'), findsOneWidget);
    final ink = tester.widget<Ink>(
      find.descendant(
        of: find.byKey(const ValueKey('settings-account-card')),
        matching: find.byType(Ink),
      ),
    );
    final gradient = (ink.decoration as BoxDecoration).gradient as LinearGradient;
    expect(gradient.colors, contains(const Color(0xFFD97706)));
  });

  testWidgets('default empty avatarId renders Memora logo avatar', (
    tester,
  ) async {
    await pumpSettings(
      tester,
      avatarId: '',
      isLoggedIn: true,
      email: 'noah@example.com',
      remoteDisplayName: 'Noah',
    );

    expect(find.byType(MemoraDefaultAvatar), findsOneWidget);
    expect(find.byType(AvatarPresetImage), findsNothing);
  });
}
