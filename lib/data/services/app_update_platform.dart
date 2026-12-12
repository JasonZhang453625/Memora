import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/app_update_manifest.dart';

class AppUpdateDownload {
  final int id;
  final String filePath;

  const AppUpdateDownload({required this.id, required this.filePath});
}

sealed class AppUpdatePlatformEvent {
  const AppUpdatePlatformEvent();

  static AppUpdatePlatformEvent? fromMap(Map<dynamic, dynamic> raw) {
    final type = raw['type'] as String?;
    switch (type) {
      case 'downloadProgress':
        return DownloadProgressEvent(
          downloadId: (raw['downloadId'] as num?)?.toInt() ?? -1,
          downloadedBytes: (raw['downloadedBytes'] as num?)?.toInt() ?? 0,
          totalBytes: (raw['totalBytes'] as num?)?.toInt() ?? -1,
          bytesPerSecond: (raw['bytesPerSecond'] as num?)?.toDouble(),
          etaSeconds: (raw['etaSeconds'] as num?)?.toInt(),
        );
      case 'downloadCompleted':
        final filePath = raw['filePath'] as String?;
        if (filePath == null || filePath.isEmpty) return null;
        return DownloadCompletedEvent(
          downloadId: (raw['downloadId'] as num?)?.toInt() ?? -1,
          filePath: filePath,
        );
      case 'downloadFailed':
        return DownloadFailedEvent(
          downloadId: (raw['downloadId'] as num?)?.toInt() ?? -1,
          errorCode: (raw['errorCode'] as String?) ?? 'download-failed',
          message: raw['message'] as String?,
          canResume: raw['canResume'] == true,
        );
      case 'downloadCancelled':
        return DownloadCancelledEvent(
          downloadId: (raw['downloadId'] as num?)?.toInt() ?? -1,
        );
      case 'installPendingUserAction':
        return InstallPendingUserActionEvent(
          sessionId: (raw['sessionId'] as num?)?.toInt() ?? -1,
        );
      case 'installSucceeded':
        return InstallSucceededEvent(
          sessionId: (raw['sessionId'] as num?)?.toInt() ?? -1,
        );
      case 'installCancelled':
        return InstallCancelledEvent(
          sessionId: (raw['sessionId'] as num?)?.toInt() ?? -1,
          message: raw['message'] as String?,
        );
      case 'installFailed':
        return InstallFailedEvent(
          sessionId: (raw['sessionId'] as num?)?.toInt() ?? -1,
          status: (raw['status'] as num?)?.toInt(),
          errorCode: (raw['errorCode'] as String?) ?? 'install-failed',
          message: raw['message'] as String?,
        );
      default:
        return null;
    }
  }
}

class DownloadProgressEvent extends AppUpdatePlatformEvent {
  final int downloadId;
  final int downloadedBytes;
  final int totalBytes;
  final double? bytesPerSecond;
  final int? etaSeconds;

  const DownloadProgressEvent({
    required this.downloadId,
    required this.downloadedBytes,
    required this.totalBytes,
    this.bytesPerSecond,
    this.etaSeconds,
  });

  double? get progress {
    if (totalBytes <= 0) return null;
    return (downloadedBytes / totalBytes).clamp(0.0, 1.0);
  }
}

class DownloadCompletedEvent extends AppUpdatePlatformEvent {
  final int downloadId;
  final String filePath;

  const DownloadCompletedEvent({
    required this.downloadId,
    required this.filePath,
  });
}

class DownloadFailedEvent extends AppUpdatePlatformEvent {
  final int downloadId;
  final String errorCode;
  final String? message;
  final bool canResume;

  const DownloadFailedEvent({
    required this.downloadId,
    required this.errorCode,
    this.message,
    this.canResume = false,
  });
}

class DownloadCancelledEvent extends AppUpdatePlatformEvent {
  final int downloadId;

  const DownloadCancelledEvent({required this.downloadId});
}

class InstallPendingUserActionEvent extends AppUpdatePlatformEvent {
  final int sessionId;

  const InstallPendingUserActionEvent({required this.sessionId});
}

class InstallSucceededEvent extends AppUpdatePlatformEvent {
  final int sessionId;

  const InstallSucceededEvent({required this.sessionId});
}

class InstallCancelledEvent extends AppUpdatePlatformEvent {
  final int sessionId;
  final String? message;

  const InstallCancelledEvent({required this.sessionId, this.message});
}

class InstallFailedEvent extends AppUpdatePlatformEvent {
  final int sessionId;
  final int? status;
  final String errorCode;
  final String? message;

  const InstallFailedEvent({
    required this.sessionId,
    this.status,
    required this.errorCode,
    this.message,
  });
}

abstract class AppUpdatePlatform {
  bool get isSupported;

  Stream<AppUpdatePlatformEvent> get events;

  Future<List<String>> getSupportedAbis();

  Future<String?> findCachedUpdate(
    AppUpdateManifest manifest,
    AppUpdateArtifact artifact,
  );

  Future<AppUpdateDownload> startDownload(
    AppUpdateManifest manifest,
    AppUpdateArtifact artifact,
    Uri url,
  );

  Future<void> cancelDownload({int? id, bool discardPartial = false});

  Future<void> verifyUpdate(
    AppUpdateManifest manifest,
    AppUpdateArtifact artifact,
    String filePath,
  );

  Future<void> cleanupStaleUpdates({String? keepSha256});

  Future<bool> canRequestPackageInstalls();

  Future<void> openInstallPermissionSettings();

  Future<int?> installUpdate(String filePath);
}

class MethodChannelAppUpdatePlatform implements AppUpdatePlatform {
  static const MethodChannel _channel = MethodChannel('app.memora/update');
  static const EventChannel _eventsChannel = EventChannel(
    'app.memora/update_events',
  );

  Stream<AppUpdatePlatformEvent>? _cachedEvents;

  @override
  bool get isSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  Stream<AppUpdatePlatformEvent> get events {
    if (!isSupported) return const Stream<AppUpdatePlatformEvent>.empty();
    return _cachedEvents ??= _eventsChannel
        .receiveBroadcastStream()
        .where((event) => event is Map)
        .map(
          (event) =>
              AppUpdatePlatformEvent.fromMap(event as Map<dynamic, dynamic>),
        )
        .where((event) => event != null)
        .cast<AppUpdatePlatformEvent>()
        .asBroadcastStream();
  }

  @override
  Future<List<String>> getSupportedAbis() async {
    if (!isSupported) return const <String>[];
    try {
      final result = await _channel.invokeListMethod<String>(
        'getSupportedAbis',
      );
      return result ?? const <String>[];
    } catch (_) {
      return const <String>[];
    }
  }

  @override
  Future<String?> findCachedUpdate(
    AppUpdateManifest manifest,
    AppUpdateArtifact artifact,
  ) async {
    _ensureSupported();
    final path = await _channel.invokeMethod<String>('findCachedUpdate', {
      'version': manifest.version,
      'expectedVersionCode': manifest.versionCode,
      'expectedSize': artifact.size,
      'expectedSha256': artifact.sha256,
    });
    if (path == null || path.isEmpty) return null;
    return path;
  }

  @override
  Future<AppUpdateDownload> startDownload(
    AppUpdateManifest manifest,
    AppUpdateArtifact artifact,
    Uri url,
  ) async {
    _ensureSupported();
    final result = await _channel.invokeMapMethod<String, dynamic>(
      'startDownload',
      {
        'url': url.toString(),
        'version': manifest.version,
        'expectedSize': artifact.size,
        'expectedSha256': artifact.sha256,
      },
    );
    final id = (result?['id'] as num?)?.toInt();
    final filePath = result?['filePath'];
    if (id == null || filePath is! String || filePath.isEmpty) {
      throw PlatformException(
        code: 'INVALID_DOWNLOAD',
        message: 'Android returned an invalid download record',
      );
    }
    return AppUpdateDownload(id: id, filePath: filePath);
  }

  @override
  Future<void> cancelDownload({int? id, bool discardPartial = false}) async {
    _ensureSupported();
    await _channel.invokeMethod<void>('cancelDownload', {
      'id': ?id,
      'discardPartial': discardPartial,
    });
  }

  @override
  Future<void> verifyUpdate(
    AppUpdateManifest manifest,
    AppUpdateArtifact artifact,
    String filePath,
  ) async {
    _ensureSupported();
    await _channel.invokeMethod<void>('verifyUpdate', {
      'filePath': filePath,
      'expectedVersionCode': manifest.versionCode,
      'expectedSize': artifact.size,
      'expectedSha256': artifact.sha256,
    });
  }

  @override
  Future<void> cleanupStaleUpdates({String? keepSha256}) async {
    if (!isSupported) return;
    await _channel.invokeMethod<void>('cleanupStaleUpdates', {
      'keepSha256': ?keepSha256,
    });
  }

  @override
  Future<bool> canRequestPackageInstalls() async {
    _ensureSupported();
    return await _channel.invokeMethod<bool>('canRequestPackageInstalls') ??
        false;
  }

  @override
  Future<void> openInstallPermissionSettings() async {
    _ensureSupported();
    await _channel.invokeMethod<void>('openInstallPermissionSettings');
  }

  @override
  Future<int?> installUpdate(String filePath) async {
    _ensureSupported();
    final sessionId = await _channel.invokeMethod<int>('installUpdate', {
      'filePath': filePath,
    });
    return sessionId;
  }

  void _ensureSupported() {
    if (!isSupported) {
      throw PlatformException(
        code: 'UNSUPPORTED_PLATFORM',
        message: 'Direct app updates are only supported on Android',
      );
    }
  }
}
