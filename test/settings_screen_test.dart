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
  testWidgets('settings account card renders AccountAvatar with selected preset', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsProvider.overrideWith(
            (ref) => _TestSettingsNotifier(ref, AppSettings(avatarId: 'cat')),
          ),
          avatarIdProvider.overrideWithValue('cat'),
          articlesCountProvider.overrideWithValue(12),
          usageDaysProvider.overrideWithValue(5),
          isLoggedInProvider.overrideWithValue(false),
          localDisplayNameProvider.overrideWithValue(''),
        ],
        child: const MaterialApp(home: SettingsScreen()),
      ),
    );
    await tester.pumpAndSettle();

    final avatarFinder = find.byType(AccountAvatar);
    expect(avatarFinder, findsOneWidget);
    final avatar = tester.widget<AccountAvatar>(avatarFinder);
    expect(avatar.size, 48);
    expect(find.byType(AvatarPresetImage), findsOneWidget);
  });
}
