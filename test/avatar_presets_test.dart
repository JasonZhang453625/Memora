import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:memora/data/models/avatar_presets.dart';
import 'package:memora/data/models/settings.dart';
import 'package:memora/shared/widgets/account_avatar.dart';

void main() {
  test('avatar preset ids are unique and assets exist', () {
    final ids = kAvatarPresets.map((p) => p.id).toSet();
    expect(ids.length, kAvatarPresets.length);
    expect(ids.contains(kDefaultAvatarId), isFalse);
    for (final preset in kAvatarPresets) {
      expect(File(preset.asset).existsSync(), isTrue, reason: preset.asset);
    }
    expect(avatarPresetById('cat')?.id, 'cat');
    expect(avatarPresetById('missing'), isNull);
    expect(avatarPresetById(''), isNull);
  });

  test('avatarId and localDisplayName survive json and hive adapter round trips', () async {
    final settings = AppSettings(avatarId: 'fox', localDisplayName: '旅人');
    final decoded = AppSettings.fromJson(settings.toJson());
    expect(decoded.avatarId, 'fox');
    expect(decoded.localDisplayName, '旅人');
    expect(AppSettings.fromJson(const {}).avatarId, '');
    expect(AppSettings.fromJson(const {}).localDisplayName, '');

    final dir = Directory.systemTemp.createTempSync('avatar_hive_');
    addTearDown(() async {
      await Hive.close();
      dir.deleteSync(recursive: true);
    });
    Hive.init(dir.path);
    if (!Hive.isAdapterRegistered(AppSettings.typeId)) {
      Hive.registerAdapter(AppSettingsAdapter());
    }
    final box = await Hive.openBox<AppSettings>('settings_avatar_test');
    await box.put('s', settings);
    await box.close();
    final reopened = await Hive.openBox<AppSettings>('settings_avatar_test');
    expect(reopened.get('s')?.avatarId, 'fox');
    expect(reopened.get('s')?.localDisplayName, '旅人');
  });

  testWidgets('every preset renders as an svg avatar', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: Wrap(
              children: [
                for (final p in kAvatarPresets)
                  AccountAvatar(size: 64, previewId: p.id),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(AccountAvatar), findsNWidgets(kAvatarPresets.length));
  });

  testWidgets('default and unknown avatar ids render Memora logo', (
    tester,
  ) async {
    expect(File('assets/branding/memora_logo.png').existsSync(), isTrue);
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: Row(
              children: [
                AccountAvatar(size: 64, previewId: kDefaultAvatarId),
                AccountAvatar(size: 48, previewId: 'unknown-preset'),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(MemoraDefaultAvatar), findsNWidgets(2));
    expect(find.byType(AvatarPresetImage), findsNothing);
  });
}
