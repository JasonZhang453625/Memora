import '../../data/services/account_vault.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_flutter/hive_flutter.dart';
import '../../data/models/settings.dart';
import '../../data/models/source_platform.dart';
import '../../data/services/hosted_ai_capabilities.dart';
import '../../data/services/sync_outbox_service.dart';
import '../utils/app_log.dart';
import 'article_providers.dart';
import 'auth_provider.dart';
import 'sync_providers.dart';

final settingsProvider =
    StateNotifierProvider<SettingsNotifier, AsyncValue<AppSettings>>((ref) {
      return SettingsNotifier(ref);
    });

class SettingsNotifier extends StateNotifier<AsyncValue<AppSettings>> {
  final _vault = AccountVault.current;
  static const String _boxName = 'app_settings';
  static const String _key = 'settings';

  final Ref _ref;
  Box<AppSettings>? _box;

  late final Future<void> ready;

  SettingsNotifier(this._ref) : super(const AsyncValue.loading()) {
    ready = _load().catchError((Object error, StackTrace stack) {
      AppLog.warn('settings.load', error, stack);
      if (mounted) state = AsyncValue.error(error, stack);
    });
  }

  Future<void> _load() async {
    await _ref.read(hiveInitProvider.future);
    _box ??= await _vault.openBox<AppSettings>(_boxName);
    var settings = _box!.get(_key) ?? AppSettings();
    final migrateProviders = settings.hasLegacyProviderFields;
    if (settings.firstLaunchMs == null || migrateProviders) {
      settings = settings.copyWith(
        firstLaunchMs:
            settings.firstLaunchMs ?? DateTime.now().millisecondsSinceEpoch,
      );
      await _box!.put(_key, settings);
      // Hive appends updates. Remove obsolete frames without syncing a local migration.
      if (migrateProviders) await _box!.compact();
    }
    if (mounted) state = AsyncValue.data(settings);
  }

  /// Reloads settings from Hive after sync without emitting a loading state.
  Future<void> refresh() => _load();

  Future<void> _save(AppSettings settings) async {
    _box ??= await _vault.openBox<AppSettings>(_boxName);
    await _box!.put(_key, settings);
    await _ref
        .read(syncMutationProvider)
        .upsert(
          accountId: readInitializedSyncAccountId(_ref),
          collection: SyncCollections.appSettings,
          itemId: _key,
          payload: settings.toSyncJson(),
        );
    if (mounted) state = AsyncValue.data(settings);
  }

  Future<void> setFontSize(double size) async {
    final current = state.valueOrNull ?? AppSettings();
    await _save(current.copyWith(fontSize: size));
  }

  Future<void> setWebZoom(int percent) async {
    final current = state.valueOrNull ?? AppSettings();
    await _save(current.copyWith(webZoomPercent: percent));
  }

  Future<void> setThemeMode(int index) async {
    final current = state.valueOrNull ?? AppSettings();
    await _save(current.copyWith(themeModeIndex: index));
  }

  /// Replaces all settings at once (used when importing a backup).
  Future<void> replaceWith(AppSettings settings) async {
    await ready;
    await _save(settings.copyWith(
      cloudSyncEnabled: state.valueOrNull?.cloudSyncEnabled ?? false,
    ));
  }

  Future<void> setClipboardDetectionEnabled(bool enabled) async {
    final current = state.valueOrNull ?? AppSettings();
    await _save(current.copyWith(clipboardDetectionEnabled: enabled));
  }

  Future<void> setHostedAiModels({
    String? summaryModel,
    String? chatModel,
    String? visionModel,
  }) async {
    final current = state.valueOrNull ?? AppSettings();
    await _save(
      current.copyWith(
        hostedAiModel: _hostedTextModel(summaryModel ?? current.hostedAiModel),
        hostedChatModel: _hostedTextModel(chatModel ?? current.hostedChatModel),
        hostedVisionModel: _hostedVisionModel(
          visionModel ?? current.hostedVisionModel,
        ),
      ),
    );
  }

  String _hostedTextModel(String value) {
    final normalized = AppSettings.normalizeHostedTextModel(value);
    final capabilities = HostedAiCapabilitiesCache.instance.value;
    final serverTextModels = <String>{
      ...?capabilities?.chatModels,
      ...?capabilities?.summaryModels,
    };
    return AppSettings.hostedTextModels.contains(normalized) ||
            serverTextModels.contains(normalized)
        ? normalized
        : AppSettings.defaultHostedTextModel;
  }

  String _hostedVisionModel(String value) {
    final normalized = AppSettings.normalizeHostedVisionModel(value);
    return AppSettings.hostedVisionModels.contains(normalized) ||
            HostedAiCapabilitiesCache.instance.value?.visionModels.contains(
                  normalized,
                ) ==
                true
        ? normalized
        : AppSettings.defaultHostedVisionModel;
  }

  Future<void> setLanguage(int index) async {
    final current = state.valueOrNull ?? AppSettings();
    await _save(current.copyWith(languageIndex: index));
  }

  Future<void> setSummaryVerbosity(int index) async {
    final current = state.valueOrNull ?? AppSettings();
    await _save(current.copyWith(summaryVerbosityIndex: index));
  }

  Future<void> setChatAnswerLength(int index) async {
    final current = state.valueOrNull ?? AppSettings();
    await _save(current.copyWith(chatAnswerLengthIndex: index));
  }

  Future<void> setChatKnowledgeSource(int index) async {
    final current = state.valueOrNull ?? AppSettings();
    await _save(current.copyWith(chatKnowledgeSourceIndex: index));
  }

  /// Persists the chat preferences together so one setting cannot overwrite
  /// the other when the settings sheet applies both values at once.
  Future<void> setChatPreferences({
    required int answerLength,
    required int knowledgeSource,
  }) async {
    final current = state.valueOrNull ?? AppSettings();
    await _save(
      current.copyWith(
        chatAnswerLengthIndex: answerLength,
        chatKnowledgeSourceIndex: knowledgeSource,
      ),
    );
  }

  Future<void> setHideInboxTab(bool hidden) async {
    final current = state.valueOrNull ?? AppSettings();
    await _save(current.copyWith(hideInboxTab: hidden));
  }

  Future<void> setFontWeightIndex(int index) async {
    final current = state.valueOrNull ?? AppSettings();
    await _save(current.copyWith(fontWeightIndex: index));
  }

  Future<void> setStartupTabIndex(int index) async {
    final current = state.valueOrNull ?? AppSettings();
    await _save(current.copyWith(startupTabIndex: index));
  }

  Future<void> setMemorySortNewestFirst(bool newestFirst) async {
    final current = state.valueOrNull ?? AppSettings();
    await _save(current.copyWith(memorySortNewestFirst: newestFirst));
  }

  Future<void> setCloudSyncEnabled(bool enabled) async {
    await ready;
    final current = state.valueOrNull ?? AppSettings();
    final next = current.copyWith(cloudSyncEnabled: enabled);
    _box ??= await _vault.openBox<AppSettings>(_boxName);
    await _box!.put(_key, next);
    if (mounted) state = AsyncValue.data(next);
  }

  Future<void> setAvatarId(String avatarId) async {
    final current = state.valueOrNull ?? AppSettings();
    await _save(current.copyWith(avatarId: avatarId));
  }

  Future<void> setLocalDisplayName(String name) async {
    await ready;
    final current = state.valueOrNull ?? AppSettings();
    final next = current.copyWith(localDisplayName: name.trim());
    _box ??= await _vault.openBox<AppSettings>(_boxName);
    await _box!.put(_key, next);
    if (mounted) state = AsyncValue.data(next);
  }

  Future<void> updateSourcePlatformOrder(List<String> order) async {
    final current = state.valueOrNull ?? AppSettings();
    await _save(current.copyWith(sourcePlatformOrder: order));
  }

  Future<void> moveSourcePlatformBefore(
    String draggedName,
    String targetName,
  ) async {
    if (draggedName == targetName) return;

    final current = state.valueOrNull ?? AppSettings();
    final order = List<String>.from(current.sourcePlatformOrder)
      ..remove(draggedName);
    final targetIndex = order.indexOf(targetName);
    if (targetIndex == -1) return;

    order.insert(targetIndex, draggedName);
    await _save(current.copyWith(sourcePlatformOrder: order));
  }

  Future<void> moveSourcePlatformToEnd(String platformName) async {
    final current = state.valueOrNull ?? AppSettings();
    final order = List<String>.from(current.sourcePlatformOrder)
      ..remove(platformName)
      ..add(platformName);
    await _save(current.copyWith(sourcePlatformOrder: order));
  }

  Future<void> setSourcePlatformVisibility(
    String platformName,
    bool isVisible,
  ) async {
    final current = state.valueOrNull ?? AppSettings();
    final hidden = List<String>.from(current.hiddenSourcePlatforms);

    if (isVisible) {
      hidden.remove(platformName);
    } else if (!hidden.contains(platformName)) {
      hidden.add(platformName);
    }

    await _save(current.copyWith(hiddenSourcePlatforms: hidden));

    if (!isVisible &&
        _ref.read(selectedSourceProvider.notifier).state == platformName) {
      _ref.read(selectedSourceProvider.notifier).state = '';
    }
  }

  Future<void> addTokenUsage(int tokens) async {
    final current = state.valueOrNull ?? AppSettings();
    await _save(
      current.copyWith(totalTokensUsed: current.totalTokensUsed + tokens),
    );
  }
}

/// Derived providers for convenience.
final themeModeProvider = Provider<ThemeMode>((ref) {
  return ref
      .watch(settingsProvider)
      .maybeWhen(data: (s) => s.themeMode, orElse: () => ThemeMode.system);
});

final fontSizeProvider = Provider<double>((ref) {
  return ref
      .watch(settingsProvider)
      .maybeWhen(data: (s) => s.fontSize, orElse: () => 12.0);
});

final webZoomProvider = Provider<int>((ref) {
  return ref
      .watch(settingsProvider)
      .maybeWhen(data: (s) => s.webZoomPercent, orElse: () => 100);
});

final clipboardDetectionEnabledProvider = Provider<bool>((ref) {
  return ref
      .watch(settingsProvider)
      .maybeWhen(data: (s) => s.clipboardDetectionEnabled, orElse: () => false);
});

/// True when the user is signed in and a backend model is selected.
final aiConfiguredProvider = Provider<bool>((ref) {
  if (ref.watch(currentSessionProvider) == null) return false;
  return ref
      .watch(settingsProvider)
      .maybeWhen(
        data: (s) => s.hostedAiModel.trim().isNotEmpty,
        orElse: () => false,
      );
});

final orderedSourcePlatformsProvider = Provider<List<SourcePlatform>>((ref) {
  return ref
      .watch(settingsProvider)
      .maybeWhen(
        data: (settings) => settings.orderedSourcePlatforms,
        orElse: () => SourcePlatform.values,
      );
});

final visibleSourcePlatformsProvider = Provider<List<SourcePlatform>>((ref) {
  return ref
      .watch(settingsProvider)
      .maybeWhen(
        data: (settings) => settings.visibleSourcePlatforms,
        orElse: () => SourcePlatform.values,
      );
});

final languageIndexProvider = Provider<int>((ref) {
  return ref
      .watch(settingsProvider)
      .maybeWhen(data: (s) => s.languageIndex, orElse: () => 0);
});

final summaryVerbosityProvider = Provider<int>((ref) {
  return ref
      .watch(settingsProvider)
      .maybeWhen(data: (s) => s.summaryVerbosityIndex, orElse: () => 0);
});

/// Returns the AI prompt language instruction based on the language setting.
/// 0 = follow system, 1 = Chinese, 2 = English
String aiLanguagePrompt(int languageIndex) {
  switch (languageIndex) {
    case 1:
      return 'You MUST respond in Chinese (简体中文).';
    case 2:
      return 'You MUST respond in English.';
    default:
      return 'Respond in the same language as the article title. If the title is in Chinese, respond in Chinese. If in English, respond in English.';
  }
}

/// Returns the language instruction for chat, where there may be no article.
String aiChatLanguagePrompt(int languageIndex) {
  switch (languageIndex) {
    case 1:
      return 'You MUST respond in Chinese (简体中文).';
    case 2:
      return 'You MUST respond in English.';
    default:
      return "Respond in the same language as the user's current question. "
          'If the question is in Chinese, respond in Chinese. '
          'If it is in English, respond in English.';
  }
}

final hideInboxTabProvider = Provider<bool>((ref) {
  return ref
      .watch(settingsProvider)
      .maybeWhen(data: (s) => s.hideInboxTab, orElse: () => true);
});

final fontWeightIndexProvider = Provider<int>((ref) {
  return ref
      .watch(settingsProvider)
      .maybeWhen(data: (s) => s.fontWeightIndex, orElse: () => 0);
});

final startupTabIndexProvider = Provider<int>((ref) {
  return ref
      .watch(settingsProvider)
      .maybeWhen(data: (s) => s.startupTabIndex, orElse: () => 0);
});

final memorySortNewestFirstProvider = Provider<bool>((ref) {
  return ref
      .watch(settingsProvider)
      .maybeWhen(data: (s) => s.memorySortNewestFirst, orElse: () => true);
});

/// When false (the default), automatic background cloud sync is paused
/// (manual sync via the account screen still works).
final cloudSyncEnabledProvider = Provider<bool>((ref) {
  return ref
      .watch(settingsProvider)
      .maybeWhen(data: (s) => s.cloudSyncEnabled, orElse: () => false);
});

/// Selected built-in avatar preset id ('' = default avatar).
final avatarIdProvider = Provider<String>((ref) {
  return ref
      .watch(settingsProvider)
      .maybeWhen(data: (s) => s.avatarId, orElse: () => '');
});

/// Local display name when signed out ('' = default account title).
final localDisplayNameProvider = Provider<String>((ref) {
  return ref
      .watch(settingsProvider)
      .maybeWhen(data: (s) => s.localDisplayName, orElse: () => '');
});

/// Computed days since first launch.
final usageDaysProvider = Provider<int>((ref) {
  final ms = ref
      .watch(settingsProvider)
      .maybeWhen(data: (s) => s.firstLaunchMs, orElse: () => null);
  if (ms == null) return 0;
  final first = DateTime.fromMillisecondsSinceEpoch(ms);
  return DateTime.now().difference(first).inDays;
});

/// Total articles count (from the articles provider).
final articlesCountProvider = Provider<int>((ref) {
  return ref
      .watch(articlesProvider)
      .maybeWhen(data: (articles) => articles.length, orElse: () => 0);
});

/// Cumulative token usage.
final totalTokensUsedProvider = Provider<int>((ref) {
  return ref
      .watch(settingsProvider)
      .maybeWhen(data: (s) => s.totalTokensUsed, orElse: () => 0);
});
