import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:memora/data/models/settings.dart';
import 'package:memora/shared/providers/article_providers.dart';
import 'package:memora/shared/providers/settings_providers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'first launch follows system and saved themes survive restart',
    () async {
      final dir = await Directory.systemTemp.createTemp('memora-theme-');
      Hive.init(dir.path);
      Hive.registerAdapter(AppSettingsAdapter());
      addTearDown(() async {
        await Hive.close();
        await dir.delete(recursive: true);
      });

      expect(AppSettings.fromJson({}).themeMode, ThemeMode.system);
      for (final mode in ThemeMode.values) {
        if (mode != ThemeMode.system) {
          final box = await Hive.openBox<AppSettings>('app_settings');
          await box.put('settings', AppSettings(themeModeIndex: mode.index));
          await box.close();
        }
        final container = ProviderContainer(
          overrides: [hiveInitProvider.overrideWith((ref) async {})],
        );
        expect(container.read(themeModeProvider), ThemeMode.system);
        await container.read(settingsProvider.notifier).ready;
        expect(container.read(settingsProvider).hasValue, isTrue);
        expect(container.read(themeModeProvider), mode);
        container.dispose();
      }
    },
  );

  test('storage failure releases startup with system theme', () async {
    final container = ProviderContainer(
      overrides: [
        hiveInitProvider.overrideWith(
          (ref) async => throw StateError('offline'),
        ),
      ],
    );
    addTearDown(container.dispose);
    await container.read(settingsProvider.notifier).ready;
    expect(container.read(settingsProvider).hasError, isTrue);
    expect(container.read(themeModeProvider), ThemeMode.system);
  });
}
