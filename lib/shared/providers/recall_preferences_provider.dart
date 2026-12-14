import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive/hive.dart';
import 'package:uuid/uuid.dart';

import 'article_providers.dart';
import 'auth_provider.dart';

/// Device-local consent is deliberately excluded from synced app settings.
final recallPreferencesProvider =
    StateNotifierProvider<RecallPreferencesController, RecallPreferences?>((
      ref,
    ) {
      final owner = ref.watch(
        currentSessionProvider.select((session) {
          if (session == null ||
              session.device.userId != session.user.id ||
              session.user.id.trim().isEmpty ||
              session.device.id.trim().isEmpty) {
            return null;
          }
          return const Uuid().v5(
            Namespace.url.value,
            jsonEncode([session.user.id, session.device.id]),
          );
        }),
      );
      return RecallPreferencesController(
        owner,
        owner == null ? null : ref.watch(hiveInitProvider.future),
      );
    });

class RecallPreferences {
  final String owner;
  final bool suggestions;
  final DateTime? lastShown;
  final String? epoch;

  const RecallPreferences({
    required this.owner,
    required this.suggestions,
    this.lastShown,
    this.epoch,
  });

  bool due(DateTime now) =>
      suggestions &&
      (lastShown == null ||
          now.difference(lastShown!) >= const Duration(days: 7));
}

class RecallPreferencesController extends StateNotifier<RecallPreferences?> {
  RecallPreferencesController(this._owner, Future<void>? initialized)
    : super(null) {
    ready = initialized == null ? Future.value() : _load(initialized);
  }

  late final Future<void> ready;
  final String? _owner;
  late final Box _box;
  bool _claiming = false;

  Future<void> _load(Future<void> initialized) async {
    try {
      await initialized;
      if (!mounted) return;
      _box = await Hive.openBox('recall_preferences');
      _refresh();
    } catch (_) {
      // Storage unavailable. Keep both display and access disabled.
    }
  }

  void _refresh() {
    if (!mounted) return;
    state = RecallPreferences(
      owner: _owner!,
      suggestions: _box.get('$_owner.suggestions') == true,
      lastShown: _box.get('$_owner.last') as DateTime?,
      epoch: _box.get('$_owner.epoch') as String?,
    );
  }

  /// Re-enabling starts fresh. Prior messages cannot acquire new consent.
  Future<void> setRecall(bool enabled) async {
    if (!mounted) return;
    if (state == null) await ready;
    if (!mounted || state == null) throw StateError('Recall unavailable.');
    final key = '$_owner.epoch';
    if (enabled) {
      if (state!.epoch != null) return;
      await _box.put(key, const Uuid().v4());
    } else {
      final write = _box.delete(key);
      // Fence outstanding work synchronously, before the disk flush.
      _refresh();
      await write;
    }
    _refresh();
  }

  Future<void> setSuggestions(bool enabled) async {
    if (!mounted || state == null) return;
    await _box.put('$_owner.suggestions', enabled);
    _refresh();
  }

  /// Claim once, before rendering. A failed write must not cause a reminder.
  Future<bool> claimSuggestion(DateTime now) async {
    if (!mounted || _claiming || state?.due(now) != true) return false;
    _claiming = true;
    try {
      await _box.put('$_owner.last', now.toUtc());
      _refresh();
      return mounted && state?.suggestions == true;
    } catch (_) {
      return false;
    } finally {
      _claiming = false;
    }
  }
}
