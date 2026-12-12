import 'dart:math';

import 'package:hive_flutter/hive_flutter.dart';

/// Persists device-local app update preferences (not cloud-synced):
/// - skipped version (so users can dismiss non-mandatory update indicators)
/// - last successful check timestamp (for throttled background re-checks)
/// - deterministic rollout bucket (0..99) for staged releases
abstract class AppUpdateStore {
  Future<String?> getIgnoredVersion();
  Future<void> setIgnoredVersion(String? version);
  Future<DateTime?> getLastCheckedAt();
  Future<void> setLastCheckedAt(DateTime timestamp);
  Future<int> getOrCreateRolloutBucket();
}

class HiveAppUpdateStore implements AppUpdateStore {
  static const String _boxName = 'app_update_state';
  static const String _ignoredVersionKey = 'ignored_version';
  static const String _lastCheckedAtKey = 'last_checked_at_ms';
  static const String _rolloutBucketKey = 'rollout_bucket';

  Box<dynamic>? _box;

  Future<Box<dynamic>> _openBox() async {
    try {
      await Hive.initFlutter();
    } catch (_) {
      // Hive may already be initialized.
    }
    return _box ??= await Hive.openBox<dynamic>(_boxName);
  }

  @override
  Future<String?> getIgnoredVersion() async {
    final box = await _openBox();
    final value = box.get(_ignoredVersionKey);
    return value is String && value.trim().isNotEmpty ? value.trim() : null;
  }

  @override
  Future<void> setIgnoredVersion(String? version) async {
    final box = await _openBox();
    final normalized = version?.trim();
    if (normalized == null || normalized.isEmpty) {
      await box.delete(_ignoredVersionKey);
    } else {
      await box.put(_ignoredVersionKey, normalized);
    }
  }

  @override
  Future<DateTime?> getLastCheckedAt() async {
    final box = await _openBox();
    final value = box.get(_lastCheckedAtKey);
    if (value is num && value.toInt() > 0) {
      return DateTime.fromMillisecondsSinceEpoch(value.toInt(), isUtc: true);
    }
    return null;
  }

  @override
  Future<void> setLastCheckedAt(DateTime timestamp) async {
    final box = await _openBox();
    await box.put(_lastCheckedAtKey, timestamp.toUtc().millisecondsSinceEpoch);
  }

  @override
  Future<int> getOrCreateRolloutBucket() async {
    final box = await _openBox();
    final existing = box.get(_rolloutBucketKey);
    if (existing is num && existing.toInt() >= 0 && existing.toInt() < 100) {
      return existing.toInt();
    }
    final generated = Random.secure().nextInt(100);
    await box.put(_rolloutBucketKey, generated);
    return generated;
  }
}

class MemoryAppUpdateStore implements AppUpdateStore {
  String? _ignoredVersion;
  DateTime? _lastCheckedAt;
  final int _rolloutBucket;

  MemoryAppUpdateStore({
    String? ignoredVersion,
    DateTime? lastCheckedAt,
    int rolloutBucket = 0,
  }) : _ignoredVersion = ignoredVersion,
       _lastCheckedAt = lastCheckedAt,
       _rolloutBucket = rolloutBucket % 100;

  @override
  Future<String?> getIgnoredVersion() async => _ignoredVersion;

  @override
  Future<void> setIgnoredVersion(String? version) async {
    final normalized = version?.trim();
    _ignoredVersion =
        (normalized == null || normalized.isEmpty) ? null : normalized;
  }

  @override
  Future<DateTime?> getLastCheckedAt() async => _lastCheckedAt;

  @override
  Future<void> setLastCheckedAt(DateTime timestamp) async {
    _lastCheckedAt = timestamp.toUtc();
  }

  @override
  Future<int> getOrCreateRolloutBucket() async => _rolloutBucket;
}
