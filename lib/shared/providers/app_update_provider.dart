import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../../data/models/app_update_manifest.dart';
import '../../data/services/app_update_platform.dart';
import '../../data/services/app_update_service.dart';
import '../../data/services/app_update_store.dart';
import '../utils/app_log.dart';

final packageInfoProvider = FutureProvider<PackageInfo>((ref) {
  return PackageInfo.fromPlatform();
});

final appUpdateStoreProvider = Provider<AppUpdateStore>((ref) {
  return HiveAppUpdateStore();
});

final appUpdateServiceProvider = Provider<AppUpdateService>((ref) {
  final service = AppUpdateService(
    loadPackageInfo: () => ref.read(packageInfoProvider.future),
  );
  ref.onDispose(service.dispose);
  return service;
});

final appUpdatePlatformProvider = Provider<AppUpdatePlatform>((ref) {
  return MethodChannelAppUpdatePlatform();
});

final appUpdateControllerProvider =
    StateNotifierProvider<AppUpdateController, AppUpdateState>((ref) {
      return AppUpdateController(
        checker: ref.read(appUpdateServiceProvider),
        platform: ref.read(appUpdatePlatformProvider),
        store: ref.read(appUpdateStoreProvider),
      );
    });

enum AppUpdatePhase {
  idle,
  checking,
  upToDate,
  available,
  downloading,
  verifying,
  awaitingInstallPermission,
  installing,
  failed,
}

class AppUpdateState {
  final AppUpdatePhase phase;
  final AppUpdateCheck? check;
  final AppUpdateArtifact? selectedArtifact;
  final double? downloadProgress;
  final int? downloadedBytes;
  final int? totalBytes;
  final double? bytesPerSecond;
  final int? etaSeconds;
  final String? errorCode;
  final bool isCachedReady;
  final bool isIgnored;

  const AppUpdateState({
    this.phase = AppUpdatePhase.idle,
    this.check,
    this.selectedArtifact,
    this.downloadProgress,
    this.downloadedBytes,
    this.totalBytes,
    this.bytesPerSecond,
    this.etaSeconds,
    this.errorCode,
    this.isCachedReady = false,
    this.isIgnored = false,
  });

  bool get hasUpdate => check?.updateAvailable == true;

  bool get isMandatory => check?.isMandatory == true;

  /// Whether a home-screen update entry point should be surfaced.
  /// Mandatory updates always show; skipped optional updates stay accessible
  /// in Settings without cluttering the home header.
  bool get shouldShowBadge => hasUpdate && (isMandatory || !isIgnored);

  AppUpdateArtifact? get effectiveArtifact =>
      selectedArtifact ?? check?.manifest.universalArtifact;

  bool get isBusy =>
      phase == AppUpdatePhase.checking ||
      phase == AppUpdatePhase.downloading ||
      phase == AppUpdatePhase.verifying ||
      phase == AppUpdatePhase.installing;

  AppUpdateState copyWith({
    AppUpdatePhase? phase,
    AppUpdateCheck? check,
    bool clearCheck = false,
    AppUpdateArtifact? selectedArtifact,
    bool clearSelectedArtifact = false,
    double? downloadProgress,
    int? downloadedBytes,
    int? totalBytes,
    double? bytesPerSecond,
    int? etaSeconds,
    bool clearDownloadMetrics = false,
    String? errorCode,
    bool clearError = false,
    bool? isCachedReady,
    bool? isIgnored,
  }) {
    return AppUpdateState(
      phase: phase ?? this.phase,
      check: clearCheck ? null : check ?? this.check,
      selectedArtifact: clearSelectedArtifact
          ? null
          : selectedArtifact ?? this.selectedArtifact,
      downloadProgress: clearDownloadMetrics
          ? null
          : downloadProgress ?? this.downloadProgress,
      downloadedBytes: clearDownloadMetrics
          ? null
          : downloadedBytes ?? this.downloadedBytes,
      totalBytes: clearDownloadMetrics ? null : totalBytes ?? this.totalBytes,
      bytesPerSecond: clearDownloadMetrics
          ? null
          : bytesPerSecond ?? this.bytesPerSecond,
      etaSeconds: clearDownloadMetrics ? null : etaSeconds ?? this.etaSeconds,
      errorCode: clearError ? null : errorCode ?? this.errorCode,
      isCachedReady: isCachedReady ?? this.isCachedReady,
      isIgnored: isIgnored ?? this.isIgnored,
    );
  }
}

sealed class _DownloadOutcome {
  const _DownloadOutcome();
}

class _DownloadSuccess extends _DownloadOutcome {
  final String filePath;
  const _DownloadSuccess(this.filePath);
}

class _DownloadFailure extends _DownloadOutcome {
  final String errorCode;
  final String? detail;
  const _DownloadFailure(this.errorCode, {this.detail});
}

class _DownloadCancelled extends _DownloadOutcome {
  const _DownloadCancelled();
}

class _CancelledSignal implements Exception {
  const _CancelledSignal();
}

class AppUpdateController extends StateNotifier<AppUpdateState> {
  final AppUpdateChecker _checker;
  final AppUpdatePlatform _platform;
  final AppUpdateStore _store;
  final DateTime Function() _now;
  final Duration _installResumeGrace;

  bool _disposed = false;
  int _operationToken = 0;
  int? _activeDownloadId;
  int? _activeInstallSessionId;
  String? _downloadedFilePath;
  Future<AppUpdateState>? _inFlightCheck;
  Completer<_DownloadOutcome>? _downloadCompleter;
  StreamSubscription<AppUpdatePlatformEvent>? _eventSub;
  Timer? _installResumeTimer;

  AppUpdateController({
    required AppUpdateChecker checker,
    required AppUpdatePlatform platform,
    AppUpdateStore? store,
    DateTime Function()? now,
    Duration installResumeGrace = const Duration(milliseconds: 900),
  }) : _checker = checker,
       _platform = platform,
       _store = store ?? MemoryAppUpdateStore(),
       _now = now ?? (() => DateTime.now().toUtc()),
       _installResumeGrace = installResumeGrace,
       super(const AppUpdateState()) {
    _eventSub = _platform.events.listen(_handlePlatformEvent);
  }

  Future<AppUpdateState> checkForUpdate({bool manual = false}) {
    if (!_platform.isSupported) {
      state = const AppUpdateState(
        phase: AppUpdatePhase.failed,
        errorCode: 'unsupported-platform',
      );
      return Future<AppUpdateState>.value(state);
    }

    // Do not disrupt an active download, verification, permission wait, or install.
    if (state.phase == AppUpdatePhase.downloading ||
        state.phase == AppUpdatePhase.verifying ||
        state.phase == AppUpdatePhase.awaitingInstallPermission ||
        state.phase == AppUpdatePhase.installing) {
      return Future<AppUpdateState>.value(state);
    }

    final existing = _inFlightCheck;
    if (existing != null) return existing;

    final future = _performCheck(manual: manual);
    _inFlightCheck = future;
    return future.whenComplete(() {
      if (identical(_inFlightCheck, future)) {
        _inFlightCheck = null;
      }
    });
  }

  Future<AppUpdateState> _performCheck({required bool manual}) async {
    final previousCheck = state.check;
    final previousArtifact = state.selectedArtifact;
    final previousCached = state.isCachedReady;

    state = state.copyWith(
      phase: AppUpdatePhase.checking,
      clearError: true,
      clearDownloadMetrics: true,
    );

    try {
      final check = await _checker.check();
      if (_disposed) return state;

      final abis = await _platform.getSupportedAbis();
      if (_disposed) return state;
      final artifact = check.manifest.resolveArtifact(abis);

      // Persist last successful check timestamp.
      await _safeStoreWrite(() => _store.setLastCheckedAt(_now()));

      // Rollout gating: rolloutPercentage == 0 acts as an instant kill-switch.
      // Partial rollout (< 100) gates automatic checks deterministically by
      // device bucket while allowing manual Settings checks to opt in.
      final rollout = check.manifest.rolloutPercentage;
      var effectiveAvailable = check.updateAvailable;
      if (effectiveAvailable && !check.isMandatory && rollout != null) {
        if (rollout <= 0) {
          effectiveAvailable = false;
        } else if (rollout < 100 && !manual) {
          final bucket = await _safeStoreRead(
            _store.getOrCreateRolloutBucket,
            0,
          );
          if (!check.manifest.isEligibleForRollout(bucket)) {
            effectiveAvailable = false;
          }
        }
      }

      if (!effectiveAvailable) {
        _downloadedFilePath = null;
        unawaited(_safeCleanupStaleUpdates());
        state = AppUpdateState(
          phase: AppUpdatePhase.upToDate,
          check: check,
          selectedArtifact: artifact,
        );
        return state;
      }

      // Check ignored version state. Manual checks un-ignore the latest version.
      String? ignoredVersion = await _safeStoreRead(
        _store.getIgnoredVersion,
        null,
      );
      if (manual && ignoredVersion == check.manifest.version) {
        await _safeStoreWrite(() => _store.setIgnoredVersion(null));
        ignoredVersion = null;
      }
      final isIgnored =
          !check.isMandatory && ignoredVersion == check.manifest.version;

      // Check whether a verified APK for this exact artifact is already cached.
      String? cachedPath;
      try {
        cachedPath = await _platform.findCachedUpdate(check.manifest, artifact);
      } catch (error, stackTrace) {
        AppLog.warn('update.findCached', error, stackTrace);
      }
      if (_disposed) return state;

      _downloadedFilePath = cachedPath;
      unawaited(_safeCleanupStaleUpdates(keepSha256: artifact.sha256));

      state = AppUpdateState(
        phase: AppUpdatePhase.available,
        check: check,
        selectedArtifact: artifact,
        isCachedReady: cachedPath != null,
        isIgnored: isIgnored,
      );
      return state;
    } catch (error, stackTrace) {
      AppLog.warn('update.check', error, stackTrace);
      if (_disposed) return state;

      final errorCode = switch (error) {
        AppUpdateException(code: 'network-timeout') => 'network-timeout',
        AppUpdateException(code: 'manifest-signature-invalid') =>
          'manifest-signature-invalid',
        _ => 'check-failed',
      };

      // Preserve prior valid update metadata if a manual/refresh check failed.
      state = AppUpdateState(
        phase: AppUpdatePhase.failed,
        check: previousCheck,
        selectedArtifact: previousArtifact,
        isCachedReady: previousCached,
        errorCode: errorCode,
      );
      return state;
    }
  }

  /// Re-checks silently if no successful check has occurred yet, the previous
  /// check failed, or [minInterval] has elapsed since the last successful check.
  Future<void> checkIfStale({
    Duration minInterval = const Duration(hours: 6),
  }) async {
    if (!_platform.isSupported || _disposed) return;
    if (state.isBusy ||
        state.phase == AppUpdatePhase.awaitingInstallPermission) {
      return;
    }
    if (state.phase == AppUpdatePhase.idle ||
        (state.phase == AppUpdatePhase.failed && state.check == null)) {
      await checkForUpdate(manual: false);
      return;
    }

    final lastChecked = await _safeStoreRead(_store.getLastCheckedAt, null);
    if (_disposed) return;
    if (lastChecked == null || _now().difference(lastChecked) >= minInterval) {
      await checkForUpdate(manual: false);
    }
  }

  Future<void> skipCurrentVersion() async {
    final check = state.check;
    if (check == null || !check.updateAvailable || check.isMandatory) return;
    await _safeStoreWrite(() => _store.setIgnoredVersion(check.manifest.version));
    if (_disposed) return;
    state = state.copyWith(isIgnored: true);
  }

  Future<void> startUpdate() async {
    final check = state.check;
    if (check == null ||
        !check.updateAvailable ||
        state.phase == AppUpdatePhase.downloading ||
        state.phase == AppUpdatePhase.verifying ||
        state.phase == AppUpdatePhase.installing) {
      return;
    }

    final artifact = state.effectiveArtifact ?? check.manifest.universalArtifact;
    final token = ++_operationToken;
    _cancelInstallResumeTimer();

    // Clear ignored flag once the user actively chooses to update.
    if (state.isIgnored) {
      await _safeStoreWrite(() => _store.setIgnoredVersion(null));
      if (_isStaleToken(token)) return;
      state = state.copyWith(isIgnored: false);
    }

    // 1. Reuse already-verified cached APK if present (0 bytes downloaded!).
    final existingPath = _downloadedFilePath;
    if (existingPath != null) {
      try {
        final verifiedPath = await _platform.findCachedUpdate(
          check.manifest,
          artifact,
        );
        if (_isStaleToken(token)) return;
        if (verifiedPath != null) {
          _downloadedFilePath = verifiedPath;
          await _prepareAndInstall(verifiedPath, token);
          return;
        }
      } catch (error, stackTrace) {
        AppLog.warn('update.cacheCheck', error, stackTrace);
      }
      _downloadedFilePath = null;
      if (_isStaleToken(token)) return;
      state = state.copyWith(isCachedReady: false);
    } else {
      try {
        final verifiedPath = await _platform.findCachedUpdate(
          check.manifest,
          artifact,
        );
        if (_isStaleToken(token)) return;
        if (verifiedPath != null) {
          _downloadedFilePath = verifiedPath;
          state = state.copyWith(isCachedReady: true);
          await _prepareAndInstall(verifiedPath, token);
          return;
        }
      } catch (error, stackTrace) {
        AppLog.warn('update.cacheProbe', error, stackTrace);
      }
    }

    // 2. Download across configured mirrors (primary server -> GitHub fallback).
    Object? lastError;
    for (final url in artifact.downloadUrls) {
      if (_isStaleToken(token)) return;
      try {
        final filePath = await _downloadFromUrl(
          check.manifest,
          artifact,
          url,
          token,
        );
        if (_isStaleToken(token)) return;

        await _verifyAndInstall(check.manifest, artifact, filePath, token);
        return;
      } on _CancelledSignal {
        // Explicit user cancellation: never fall back to secondary mirrors and
        // never overwrite state with failed.
        return;
      } catch (error, stackTrace) {
        if (_isStaleToken(token)) return;
        AppLog.warn('update.download', error, stackTrace);
        lastError = error;
        await _cancelActiveDownload(discardPartial: false);

        // Non-retryable terminal errors should stop immediately instead of
        // wasting bandwidth on a fallback mirror.
        if (error is AppUpdateException &&
            const {
              'insufficient-storage',
              'signature-mismatch',
            }.contains(error.code)) {
          break;
        }
      }
    }

    if (_isStaleToken(token)) return;
    final errorCode = lastError is AppUpdateException
        ? lastError.code
        : 'download-failed';
    state = state.copyWith(
      phase: AppUpdatePhase.failed,
      errorCode: errorCode,
      clearDownloadMetrics: true,
    );
  }

  Future<String> _downloadFromUrl(
    AppUpdateManifest manifest,
    AppUpdateArtifact artifact,
    Uri url,
    int token,
  ) async {
    state = state.copyWith(
      phase: AppUpdatePhase.downloading,
      downloadProgress: 0,
      downloadedBytes: 0,
      totalBytes: artifact.size,
      clearError: true,
    );

    final completer = Completer<_DownloadOutcome>();
    _downloadCompleter = completer;

    final download = await _platform.startDownload(manifest, artifact, url);
    if (_isStaleToken(token)) {
      await _platform.cancelDownload(id: download.id, discardPartial: false);
      throw const _CancelledSignal();
    }

    _activeDownloadId = download.id;
    _downloadedFilePath = download.filePath;

    try {
      final outcome = await completer.future;
      switch (outcome) {
        case _DownloadSuccess(:final filePath):
          return filePath;
        case _DownloadFailure(:final errorCode, :final detail):
          throw AppUpdateException(errorCode, detail: detail);
        case _DownloadCancelled():
          throw const _CancelledSignal();
      }
    } finally {
      if (identical(_downloadCompleter, completer)) {
        _downloadCompleter = null;
      }
      if (_activeDownloadId == download.id) {
        _activeDownloadId = null;
      }
    }
  }

  Future<void> _verifyAndInstall(
    AppUpdateManifest manifest,
    AppUpdateArtifact artifact,
    String filePath,
    int token,
  ) async {
    state = state.copyWith(
      phase: AppUpdatePhase.verifying,
      clearDownloadMetrics: true,
    );
    try {
      await _platform.verifyUpdate(manifest, artifact, filePath);
    } on PlatformException catch (error) {
      if (error.code == 'SIGNATURE_MISMATCH') {
        throw AppUpdateException('signature-mismatch', cause: error);
      }
      throw AppUpdateException('verification-failed', cause: error);
    } catch (error) {
      throw AppUpdateException('verification-failed', cause: error);
    }
    if (_isStaleToken(token)) return;

    _downloadedFilePath = filePath;
    state = state.copyWith(isCachedReady: true);
    await _prepareAndInstall(filePath, token);
  }

  Future<void> _prepareAndInstall(String filePath, int token) async {
    try {
      if (await _platform.canRequestPackageInstalls()) {
        if (_isStaleToken(token)) return;
        await _install(filePath, token);
      } else {
        if (_isStaleToken(token)) return;
        state = state.copyWith(
          phase: AppUpdatePhase.awaitingInstallPermission,
          clearDownloadMetrics: true,
          clearError: true,
          isCachedReady: true,
        );
      }
    } catch (error, stackTrace) {
      AppLog.warn('update.permissionCheck', error, stackTrace);
      if (!_isStaleToken(token)) {
        state = state.copyWith(
          phase: AppUpdatePhase.failed,
          errorCode: 'install-permission-check-failed',
        );
      }
    }
  }

  Future<void> requestInstallPermission() async {
    if (state.phase != AppUpdatePhase.awaitingInstallPermission) return;
    try {
      await _platform.openInstallPermissionSettings();
    } catch (error, stackTrace) {
      AppLog.warn('update.permissionSettings', error, stackTrace);
      if (!_disposed) {
        state = state.copyWith(
          phase: AppUpdatePhase.failed,
          errorCode: 'permission-settings-failed',
        );
      }
    }
  }

  Future<void> handleAppResumed() async {
    if (_disposed) return;

    if (state.phase == AppUpdatePhase.installing) {
      // Wait briefly for UpdateInstallReceiver broadcast before falling back
      // to available so we prefer the exact native cancel/error status when it
      // arrives right around Activity.onResume().
      _cancelInstallResumeTimer();
      final token = _operationToken;
      _installResumeTimer = Timer(_installResumeGrace, () {
        if (_isStaleToken(token)) return;
        if (state.phase == AppUpdatePhase.installing) {
          state = state.copyWith(
            phase: AppUpdatePhase.available,
            errorCode: 'install-not-completed',
            isCachedReady: _downloadedFilePath != null,
          );
        }
      });
      return;
    }

    final filePath = _downloadedFilePath;
    if (state.phase == AppUpdatePhase.awaitingInstallPermission &&
        filePath != null) {
      final token = _operationToken;
      try {
        if (await _platform.canRequestPackageInstalls()) {
          if (_isStaleToken(token)) return;
          await _install(filePath, token);
        }
      } catch (error, stackTrace) {
        AppLog.warn('update.resumePermission', error, stackTrace);
        if (!_isStaleToken(token)) {
          state = state.copyWith(
            phase: AppUpdatePhase.failed,
            errorCode: 'install-permission-check-failed',
          );
        }
      }
      return;
    }

    unawaited(checkIfStale());
  }

  Future<void> _install(String filePath, int token) async {
    state = state.copyWith(
      phase: AppUpdatePhase.installing,
      clearDownloadMetrics: true,
      clearError: true,
      isCachedReady: true,
    );
    try {
      final sessionId = await _platform.installUpdate(filePath);
      if (_isStaleToken(token)) return;
      _activeInstallSessionId = sessionId;
    } on PlatformException catch (error, stackTrace) {
      AppLog.warn('update.install', error, stackTrace);
      if (!_isStaleToken(token)) {
        final code = error.code == 'INSUFFICIENT_STORAGE'
            ? 'insufficient-storage'
            : 'install-failed';
        state = state.copyWith(phase: AppUpdatePhase.failed, errorCode: code);
      }
    } catch (error, stackTrace) {
      AppLog.warn('update.install', error, stackTrace);
      if (!_isStaleToken(token)) {
        state = state.copyWith(
          phase: AppUpdatePhase.failed,
          errorCode: 'install-failed',
        );
      }
    }
  }

  void _handlePlatformEvent(AppUpdatePlatformEvent event) {
    if (_disposed) return;

    switch (event) {
      case DownloadProgressEvent():
        if ((_activeDownloadId != null &&
                event.downloadId != _activeDownloadId) ||
            state.phase != AppUpdatePhase.downloading) {
          return;
        }
        state = state.copyWith(
          phase: AppUpdatePhase.downloading,
          downloadProgress: event.progress,
          downloadedBytes: event.downloadedBytes,
          totalBytes: event.totalBytes > 0 ? event.totalBytes : null,
          bytesPerSecond: event.bytesPerSecond,
          etaSeconds: event.etaSeconds,
        );

      case DownloadCompletedEvent():
        if (_activeDownloadId != null &&
            event.downloadId != _activeDownloadId) {
          return;
        }
        final completer = _downloadCompleter;
        if (completer != null && !completer.isCompleted) {
          completer.complete(_DownloadSuccess(event.filePath));
        }

      case DownloadFailedEvent():
        if (_activeDownloadId != null &&
            event.downloadId != _activeDownloadId) {
          return;
        }
        final completer = _downloadCompleter;
        if (completer != null && !completer.isCompleted) {
          completer.complete(
            _DownloadFailure(event.errorCode, detail: event.message),
          );
        }

      case DownloadCancelledEvent():
        if (_activeDownloadId != null &&
            event.downloadId != _activeDownloadId) {
          return;
        }
        final completer = _downloadCompleter;
        if (completer != null && !completer.isCompleted) {
          completer.complete(const _DownloadCancelled());
        }

      case InstallPendingUserActionEvent():
        if (_matchesSession(event.sessionId)) {
          _cancelInstallResumeTimer();
        }

      case InstallSucceededEvent():
        if (!_matchesSession(event.sessionId)) return;
        _cancelInstallResumeTimer();
        _activeInstallSessionId = null;
        state = state.copyWith(
          phase: AppUpdatePhase.upToDate,
          clearError: true,
          clearDownloadMetrics: true,
        );

      case InstallCancelledEvent():
        if (!_matchesSession(event.sessionId)) return;
        _cancelInstallResumeTimer();
        _activeInstallSessionId = null;
        state = state.copyWith(
          phase: AppUpdatePhase.available,
          errorCode: 'install-cancelled',
          clearDownloadMetrics: true,
          isCachedReady: _downloadedFilePath != null,
        );

      case InstallFailedEvent():
        if (!_matchesSession(event.sessionId)) return;
        _cancelInstallResumeTimer();
        _activeInstallSessionId = null;
        state = state.copyWith(
          phase: AppUpdatePhase.failed,
          errorCode: event.errorCode,
          clearDownloadMetrics: true,
          isCachedReady: _downloadedFilePath != null,
        );
    }
  }

  bool _matchesSession(int sessionId) {
    final active = _activeInstallSessionId;
    return active == null || sessionId < 0 || active == sessionId;
  }

  Future<void> cancelUpdate() async {
    _operationToken++;
    _cancelInstallResumeTimer();
    final completer = _downloadCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.complete(const _DownloadCancelled());
    }
    _downloadCompleter = null;
    await _cancelActiveDownload(discardPartial: false);
    if (!_disposed) {
      state = AppUpdateState(
        phase: state.check?.updateAvailable == true
            ? AppUpdatePhase.available
            : AppUpdatePhase.idle,
        check: state.check,
        selectedArtifact: state.selectedArtifact,
        isCachedReady: state.isCachedReady,
        isIgnored: state.isIgnored,
      );
    }
  }

  Future<void> _cancelActiveDownload({required bool discardPartial}) async {
    final id = _activeDownloadId;
    _activeDownloadId = null;
    if (id != null) {
      try {
        await _platform.cancelDownload(id: id, discardPartial: discardPartial);
      } catch (error, stackTrace) {
        AppLog.warn('update.cancelDownload', error, stackTrace);
      }
    }
  }

  Future<void> _safeCleanupStaleUpdates({String? keepSha256}) async {
    try {
      await _platform.cleanupStaleUpdates(keepSha256: keepSha256);
    } catch (error, stackTrace) {
      AppLog.warn('update.cleanup', error, stackTrace);
    }
  }

  Future<T> _safeStoreRead<T>(Future<T> Function() fn, T fallback) async {
    try {
      return await fn();
    } catch (error, stackTrace) {
      AppLog.warn('update.storeRead', error, stackTrace);
      return fallback;
    }
  }

  Future<void> _safeStoreWrite(Future<void> Function() fn) async {
    try {
      await fn();
    } catch (error, stackTrace) {
      AppLog.warn('update.storeWrite', error, stackTrace);
    }
  }

  bool _isStaleToken(int token) => _disposed || token != _operationToken;

  void _cancelInstallResumeTimer() {
    _installResumeTimer?.cancel();
    _installResumeTimer = null;
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _operationToken++;
    _cancelInstallResumeTimer();
    final completer = _downloadCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.complete(const _DownloadCancelled());
    }
    _eventSub?.cancel();
    super.dispose();
  }
}
