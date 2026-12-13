import 'dart:async';
import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:memora/data/models/app_update_manifest.dart';
import 'package:memora/data/services/app_update_manifest_verifier.dart';
import 'package:memora/data/services/app_update_platform.dart';
import 'package:memora/data/services/app_update_service.dart';
import 'package:memora/data/services/app_update_store.dart';
import 'package:memora/features/settings/app_update_dialog.dart';
import 'package:memora/shared/providers/app_update_provider.dart';
import 'package:memora/shared/providers/settings_providers.dart';
import 'package:memora/shared/utils/app_version.dart';
import 'package:package_info_plus/package_info_plus.dart';

void main() {
  group('release version mapping', () {
    test('maps 2.1.8 to Android versionCode 20108', () {
      expect(AppVersion.parse('2.1.8').versionCode, 20108);
    });

    test('rejects ambiguous three-digit minor or patch components', () {
      expect(() => AppVersion.parse('2.1.100').versionCode, throwsStateError);
    });
  });

  group('update manifest', () {
    test('parses legacy v1 contract without optional fields', () {
      final manifest = AppUpdateManifest.fromJson(_manifestJson());

      expect(manifest.version, '2.1.8');
      expect(manifest.versionCode, 20108);
      expect(manifest.releaseNotes, ['In-app updates']);
      expect(manifest.downloadUrls, hasLength(2));
      expect(manifest.abis, isEmpty);
      expect(manifest.minSupportedVersion, isNull);
      expect(manifest.rolloutPercentage, isNull);
      expect(manifest.resolveArtifact(['arm64-v8a']).abi, 'universal');
    });

    test('resolves matching ABI artifact and falls back to universal', () {
      final manifest = AppUpdateManifest.fromJson(
        _manifestJson(withArm64: true),
      );

      final arm64 = manifest.resolveArtifact(['arm64-v8a', 'armeabi-v7a']);
      expect(arm64.abi, 'arm64-v8a');
      expect(arm64.size, 50);
      expect(arm64.sha256, 'b' * 64);

      final fallback = manifest.resolveArtifact(['armeabi-v7a']);
      expect(fallback.abi, 'universal');
      expect(fallback.size, 100);
    });

    test('rejects a versionCode that does not match the version', () {
      expect(
        () => AppUpdateManifest.fromJson(_manifestJson()..['versionCode'] = 2),
        throwsFormatException,
      );
    });

    test('evaluates updateAvailable and minSupportedVersion mandatory rule', () {
      final manifest = AppUpdateManifest.fromJson(
        _manifestJson()..['minSupportedVersion'] = '2.1.0',
      );
      expect(
        AppUpdateCheck(
          currentVersion: '2.0.9',
          currentVersionCode: 20009,
          manifest: manifest,
        ).isMandatory,
        isTrue,
      );
      expect(
        AppUpdateCheck(
          currentVersion: '2.1.7',
          currentVersionCode: 20107,
          manifest: manifest,
        ).isMandatory,
        isFalse,
      );
      expect(
        AppUpdateCheck(
          currentVersion: '2.1.8',
          currentVersionCode: 20108,
          manifest: manifest,
        ).updateAvailable,
        isFalse,
      );
    });
  });

  group('Ed25519 manifest signature verification', () {
    test('verifies valid signature and rejects tampered or missing signature', () async {
      final algorithm = Ed25519();
      final keyPair = await algorithm.newKeyPair();
      final publicKey = await keyPair.extractPublicKey();
      final pubB64 = base64Encode(publicKey.bytes);

      final raw = _manifestJson(withArm64: true);
      final canonical = AppUpdateManifest.canonicalPayload(raw);
      final sig = await algorithm.sign(utf8.encode(canonical), keyPair: keyPair);
      raw['signature'] = base64Encode(sig.bytes);

      final enforced = AppUpdateManifestVerifier(publicKeyBase64: pubB64);
      expect(enforced.isEnforced, isTrue);
      expect(await enforced.verify(raw), isTrue);

      final tampered = Map<String, dynamic>.from(raw)..['mandatory'] = true;
      expect(await enforced.verify(tampered), isFalse);

      final unsigned = Map<String, dynamic>.from(raw)..remove('signature');
      expect(await enforced.verify(unsigned), isFalse);

      final unenforced = AppUpdateManifestVerifier(publicKeyBase64: '');
      expect(unenforced.isEnforced, isFalse);
      expect(await unenforced.verify(unsigned), isTrue);
    });
  });

  group('AppUpdateService', () {
    test('falls back to the GitHub manifest', () async {
      var requests = 0;
      final client = MockClient((request) async {
        requests++;
        if (requests == 1) return http.Response('unavailable', 503);
        return http.Response(
          jsonEncode(_manifestJson()),
          200,
          headers: {'content-type': 'application/json'},
        );
      });
      final service = AppUpdateService(
        client: client,
        loadPackageInfo: () async => PackageInfo(
          appName: 'Memora',
          packageName: 'com.passagesapp.passages_aggregation_app',
          version: '2.1.7',
          buildNumber: '20107',
        ),
        manifestUrls: [
          Uri.parse('https://primary.example/latest.json'),
          Uri.parse('https://fallback.example/latest.json'),
        ],
      );

      final check = await service.check();

      expect(requests, 2);
      expect(check.updateAvailable, isTrue);
      expect(check.manifest.versionCode, 20108);
    });

    test('rejects unsigned manifest when signature verification is enforced', () async {
      final algorithm = Ed25519();
      final keyPair = await algorithm.newKeyPair();
      final pubB64 = base64Encode((await keyPair.extractPublicKey()).bytes);

      final client = MockClient((request) async {
        return http.Response(jsonEncode(_manifestJson()), 200);
      });
      final service = AppUpdateService(
        client: client,
        loadPackageInfo: () async => PackageInfo(
          appName: 'Memora',
          packageName: 'com.passagesapp.passages_aggregation_app',
          version: '2.1.7',
          buildNumber: '20107',
        ),
        manifestUrls: [Uri.parse('https://primary.example/latest.json')],
        verifier: AppUpdateManifestVerifier(publicKeyBase64: pubB64),
      );

      await expectLater(
        service.check(),
        throwsA(
          isA<AppUpdateException>().having(
            (e) => e.code,
            'code',
            'manifest-signature-invalid',
          ),
        ),
      );
    });
  });

  group('AppUpdateController', () {
    test('downloads matching ABI, emits metrics, verifies, and installs', () async {
      final manifest = AppUpdateManifest.fromJson(
        _manifestJson(withArm64: true),
      );
      final platform = _FakeUpdatePlatform(supportedAbis: ['arm64-v8a']);
      final controller = AppUpdateController(
        checker: _FakeUpdateChecker(
          AppUpdateCheck(
            currentVersion: '2.1.7',
            currentVersionCode: 20107,
            manifest: manifest,
          ),
        ),
        platform: platform,
      );
      addTearDown(controller.dispose);

      expect(
        (await controller.checkForUpdate()).phase,
        AppUpdatePhase.available,
      );
      expect(controller.state.selectedArtifact?.abi, 'arm64-v8a');

      await controller.startUpdate();

      expect(platform.enqueuedUrls, [
        Uri.parse('https://primary.example/Memora-v2.1.8-arm64-v8a.apk'),
      ]);
      expect(platform.verified, isTrue);
      expect(platform.installed, isTrue);
      expect(controller.state.phase, AppUpdatePhase.installing);
      expect(controller.state.isCachedReady, isTrue);
    });

    test('cancelUpdate stops download without falling back to GitHub or failing', () async {
      final manifest = AppUpdateManifest.fromJson(_manifestJson());
      final platform = _FakeUpdatePlatform(autoCompleteDownload: false);
      final controller = AppUpdateController(
        checker: _FakeUpdateChecker(
          AppUpdateCheck(
            currentVersion: '2.1.7',
            currentVersionCode: 20107,
            manifest: manifest,
          ),
        ),
        platform: platform,
      );
      addTearDown(controller.dispose);

      await controller.checkForUpdate();
      final updateFuture = controller.startUpdate();
      await Future<void>.delayed(Duration.zero);

      expect(controller.state.phase, AppUpdatePhase.downloading);
      expect(platform.enqueuedUrls, hasLength(1));

      await controller.cancelUpdate();
      // Even if a stale failure arrives from native after cancel, ignore it.
      platform.emit(
        const DownloadFailedEvent(downloadId: 1, errorCode: 'download-failed'),
      );
      await updateFuture;

      expect(platform.enqueuedUrls, hasLength(1));
      expect(platform.cancelCount, 1);
      expect(controller.state.phase, AppUpdatePhase.available);
      expect(controller.state.errorCode, isNull);
    });

    test('falls back to secondary mirror when primary APK fails checksum verification', () async {
      final manifest = AppUpdateManifest.fromJson(_manifestJson());
      final platform = _FakeUpdatePlatform(failedVerifications: 1);
      final controller = AppUpdateController(
        checker: _FakeUpdateChecker(
          AppUpdateCheck(
            currentVersion: '2.1.7',
            currentVersionCode: 20107,
            manifest: manifest,
          ),
        ),
        platform: platform,
      );
      addTearDown(controller.dispose);

      await controller.checkForUpdate();
      await controller.startUpdate();

      expect(platform.enqueuedUrls, manifest.downloadUrls);
      expect(platform.verificationAttempts, 2);
      expect(platform.installed, isTrue);
    });

    test('stops immediately on signature mismatch without retrying fallback mirror', () async {
      final manifest = AppUpdateManifest.fromJson(_manifestJson());
      final platform = _FakeUpdatePlatform(signatureMismatch: true);
      final controller = AppUpdateController(
        checker: _FakeUpdateChecker(
          AppUpdateCheck(
            currentVersion: '2.1.7',
            currentVersionCode: 20107,
            manifest: manifest,
          ),
        ),
        platform: platform,
      );
      addTearDown(controller.dispose);

      await controller.checkForUpdate();
      await controller.startUpdate();

      expect(platform.enqueuedUrls, hasLength(1));
      expect(controller.state.phase, AppUpdatePhase.failed);
      expect(controller.state.errorCode, 'signature-mismatch');
    });

    test('reuses verified cached APK without re-downloading after install cancel', () async {
      final manifest = AppUpdateManifest.fromJson(_manifestJson());
      final platform = _FakeUpdatePlatform();
      final controller = AppUpdateController(
        checker: _FakeUpdateChecker(
          AppUpdateCheck(
            currentVersion: '2.1.7',
            currentVersionCode: 20107,
            manifest: manifest,
          ),
        ),
        platform: platform,
      );
      addTearDown(controller.dispose);

      await controller.checkForUpdate();
      await controller.startUpdate();
      expect(platform.enqueuedUrls, hasLength(1));
      expect(controller.state.phase, AppUpdatePhase.installing);

      // Simulate user dismissing the Android PackageInstaller confirmation sheet.
      platform.emit(const InstallCancelledEvent(sessionId: 7));
      await Future<void>.delayed(Duration.zero);

      expect(controller.state.phase, AppUpdatePhase.available);
      expect(controller.state.errorCode, 'install-cancelled');
      expect(controller.state.isCachedReady, isTrue);

      // Re-tap install -> must reuse verified cached APK with ZERO downloads!
      platform.cachedPath = '/updates/Memora-v2.1.8.apk';
      await controller.startUpdate();
      expect(platform.enqueuedUrls, hasLength(1));
      expect(platform.installCount, 2);
      expect(controller.state.phase, AppUpdatePhase.installing);
    });

    test('propagates native PackageInstaller failure codes immediately', () async {
      final manifest = AppUpdateManifest.fromJson(_manifestJson());
      final platform = _FakeUpdatePlatform();
      final controller = AppUpdateController(
        checker: _FakeUpdateChecker(
          AppUpdateCheck(
            currentVersion: '2.1.7',
            currentVersionCode: 20107,
            manifest: manifest,
          ),
        ),
        platform: platform,
      );
      addTearDown(controller.dispose);

      await controller.checkForUpdate();
      await controller.startUpdate();
      expect(controller.state.phase, AppUpdatePhase.installing);

      platform.emit(
        const InstallFailedEvent(
          sessionId: 7,
          status: 6,
          errorCode: 'insufficient-storage',
          message: 'No space left',
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(controller.state.phase, AppUpdatePhase.failed);
      expect(controller.state.errorCode, 'insufficient-storage');
    });

    test('resumes installation after unknown-source permission', () async {
      final manifest = AppUpdateManifest.fromJson(_manifestJson());
      final platform = _FakeUpdatePlatform(canInstall: false);
      final controller = AppUpdateController(
        checker: _FakeUpdateChecker(
          AppUpdateCheck(
            currentVersion: '2.1.7',
            currentVersionCode: 20107,
            manifest: manifest,
          ),
        ),
        platform: platform,
      );
      addTearDown(controller.dispose);

      await controller.checkForUpdate();
      await controller.startUpdate();
      expect(controller.state.phase, AppUpdatePhase.awaitingInstallPermission);

      platform.canInstall = true;
      await controller.handleAppResumed();
      expect(platform.installed, isTrue);
      expect(controller.state.phase, AppUpdatePhase.installing);
    });

    test('recovers from installing state via resume grace timer if broadcast dropped', () async {
      final manifest = AppUpdateManifest.fromJson(_manifestJson());
      final platform = _FakeUpdatePlatform();
      final controller = AppUpdateController(
        checker: _FakeUpdateChecker(
          AppUpdateCheck(
            currentVersion: '2.1.7',
            currentVersionCode: 20107,
            manifest: manifest,
          ),
        ),
        platform: platform,
        installResumeGrace: const Duration(milliseconds: 20),
      );
      addTearDown(controller.dispose);

      await controller.checkForUpdate();
      await controller.startUpdate();
      expect(controller.state.phase, AppUpdatePhase.installing);

      await controller.handleAppResumed();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(controller.state.phase, AppUpdatePhase.available);
      expect(controller.state.errorCode, 'install-not-completed');
    });

    test('deduplicates concurrent checkForUpdate calls', () async {
      final manifest = AppUpdateManifest.fromJson(_manifestJson());
      final checker = _DelayedUpdateChecker(
        AppUpdateCheck(
          currentVersion: '2.1.7',
          currentVersionCode: 20107,
          manifest: manifest,
        ),
      );
      final controller = AppUpdateController(
        checker: checker,
        platform: _FakeUpdatePlatform(),
      );
      addTearDown(controller.dispose);

      final f1 = controller.checkForUpdate();
      final f2 = controller.checkForUpdate();
      checker.complete();
      final results = await Future.wait([f1, f2]);

      expect(checker.callCount, 1);
      expect(results[0].phase, AppUpdatePhase.available);
      expect(results[1].phase, AppUpdatePhase.available);
    });

    test('respects rolloutPercentage for silent checks and kill-switch 0%', () async {
      final manifest20 = AppUpdateManifest.fromJson(
        _manifestJson()..['rolloutPercentage'] = 20,
      );
      final storeOutside = MemoryAppUpdateStore(rolloutBucket: 50);
      final controller = AppUpdateController(
        checker: _FakeUpdateChecker(
          AppUpdateCheck(
            currentVersion: '2.1.7',
            currentVersionCode: 20107,
            manifest: manifest20,
          ),
        ),
        platform: _FakeUpdatePlatform(),
        store: storeOutside,
      );
      addTearDown(controller.dispose);

      // Silent check gated out by bucket 50 >= 20.
      expect(
        (await controller.checkForUpdate(manual: false)).phase,
        AppUpdatePhase.upToDate,
      );
      // Manual check in Settings allows eager opt-in.
      expect(
        (await controller.checkForUpdate(manual: true)).phase,
        AppUpdatePhase.available,
      );

      // Kill-switch rolloutPercentage: 0 blocks even manual checks.
      final manifestZero = AppUpdateManifest.fromJson(
        _manifestJson()..['rolloutPercentage'] = 0,
      );
      final killController = AppUpdateController(
        checker: _FakeUpdateChecker(
          AppUpdateCheck(
            currentVersion: '2.1.7',
            currentVersionCode: 20107,
            manifest: manifestZero,
          ),
        ),
        platform: _FakeUpdatePlatform(),
        store: MemoryAppUpdateStore(rolloutBucket: 0),
      );
      addTearDown(killController.dispose);
      expect(
        (await killController.checkForUpdate(manual: true)).phase,
        AppUpdatePhase.upToDate,
      );
    });

    test('skipCurrentVersion hides badge until manual check or newer version', () async {
      final manifest = AppUpdateManifest.fromJson(_manifestJson());
      final store = MemoryAppUpdateStore();
      final controller = AppUpdateController(
        checker: _FakeUpdateChecker(
          AppUpdateCheck(
            currentVersion: '2.1.7',
            currentVersionCode: 20107,
            manifest: manifest,
          ),
        ),
        platform: _FakeUpdatePlatform(),
        store: store,
      );
      addTearDown(controller.dispose);

      await controller.checkForUpdate();
      expect(controller.state.shouldShowBadge, isTrue);

      await controller.skipCurrentVersion();
      expect(controller.state.isIgnored, isTrue);
      expect(controller.state.shouldShowBadge, isFalse);

      // Manual check clears ignored flag so user can update anytime.
      await controller.checkForUpdate(manual: true);
      expect(controller.state.isIgnored, isFalse);
      expect(controller.state.shouldShowBadge, isTrue);
    });

    test('checkIfStale throttles recent checks and re-checks when stale', () async {
      var now = DateTime.utc(2026, 8, 8, 10, 0);
      final manifest = AppUpdateManifest.fromJson(_manifestJson());
      final checker = _CountingUpdateChecker(
        AppUpdateCheck(
          currentVersion: '2.1.8',
          currentVersionCode: 20108,
          manifest: manifest,
        ),
      );
      final controller = AppUpdateController(
        checker: checker,
        platform: _FakeUpdatePlatform(),
        store: MemoryAppUpdateStore(),
        now: () => now,
      );
      addTearDown(controller.dispose);

      await controller.checkForUpdate();
      expect(checker.calls, 1);

      now = now.add(const Duration(hours: 2));
      await controller.checkIfStale(minInterval: const Duration(hours: 6));
      expect(checker.calls, 1);

      now = now.add(const Duration(hours: 5));
      await controller.checkIfStale(minInterval: const Duration(hours: 6));
      expect(checker.calls, 2);
    });
  });

  group('AppUpdateDialog widget', () {
    testWidgets('scrolls long release notes without overflow and shows cached CTA', (
      tester,
    ) async {
      final longNotes = List<String>.generate(
        40,
        (i) => 'Release change item #${i + 1} with descriptive update details',
      );
      final manifest = AppUpdateManifest.fromJson(
        _manifestJson()..['releaseNotes'] = longNotes,
      );
      final controller = _PresetController(
        AppUpdateState(
          phase: AppUpdatePhase.available,
          check: AppUpdateCheck(
            currentVersion: '2.1.7',
            currentVersionCode: 20107,
            manifest: manifest,
          ),
          isCachedReady: true,
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appUpdateControllerProvider.overrideWith((ref) => controller),
            languageIndexProvider.overrideWithValue(2), // English
          ],
          child: const MaterialApp(home: Scaffold(body: AppUpdateDialog())),
        ),
      );

      expect(tester.takeException(), isNull);
      expect(find.byType(SingleChildScrollView), findsOneWidget);
      expect(find.text('Install Now'), findsOneWidget);
      expect(find.text('Cancel'), findsOneWidget);
      expect(find.text('Skip'), findsNothing);
      expect(find.text('Later'), findsNothing);
      expect(find.text('1. Release change item #1 with descriptive update details'), findsOneWidget);
    });

    testWidgets('enforces non-dismissible mandatory update UI', (tester) async {
      final manifest = AppUpdateManifest.fromJson(
        _manifestJson()..['mandatory'] = true,
      );
      final controller = _PresetController(
        AppUpdateState(
          phase: AppUpdatePhase.available,
          check: AppUpdateCheck(
            currentVersion: '2.1.7',
            currentVersionCode: 20107,
            manifest: manifest,
          ),
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appUpdateControllerProvider.overrideWith((ref) => controller),
            languageIndexProvider.overrideWithValue(2),
          ],
          child: const MaterialApp(home: Scaffold(body: AppUpdateDialog())),
        ),
      );

      final popScope = tester.widget<PopScope>(find.byType(PopScope));
      expect(popScope.canPop, isFalse);
      expect(find.text('Required Update'), findsOneWidget);
      expect(find.text('Cancel'), findsNothing);
      expect(find.text('Later'), findsNothing);
      expect(find.text('Skip'), findsNothing);
      expect(find.text('Update Now'), findsOneWidget);
    });

    testWidgets('renders live download metrics and granular error messages', (
      tester,
    ) async {
      final manifest = AppUpdateManifest.fromJson(_manifestJson());
      final check = AppUpdateCheck(
        currentVersion: '2.1.7',
        currentVersionCode: 20107,
        manifest: manifest,
      );
      final controller = _PresetController(
        AppUpdateState(
          phase: AppUpdatePhase.downloading,
          check: check,
          downloadProgress: 0.5,
          downloadedBytes: 25 * 1024 * 1024,
          totalBytes: 50 * 1024 * 1024,
          bytesPerSecond: 2.5 * 1024 * 1024,
          etaSeconds: 10,
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appUpdateControllerProvider.overrideWith((ref) => controller),
            languageIndexProvider.overrideWithValue(2),
          ],
          child: const MaterialApp(home: Scaffold(body: AppUpdateDialog())),
        ),
      );

      expect(find.textContaining('50%'), findsOneWidget);
      expect(find.textContaining('25.0 MB / 50.0 MB'), findsOneWidget);
      expect(find.textContaining('2.5 MB/s'), findsOneWidget);
      expect(find.textContaining('~10s'), findsOneWidget);

      controller.setState(
        AppUpdateState(
          phase: AppUpdatePhase.failed,
          check: check,
          errorCode: 'signature-mismatch',
        ),
      );
      await tester.pump();
      expect(find.textContaining('APK signature does not match'), findsOneWidget);
    });
  });
}

Map<String, dynamic> _manifestJson({bool withArm64 = false}) => {
  'schemaVersion': 1,
  'platform': 'android',
  'channel': 'stable',
  'version': '2.1.8',
  'versionCode': 20108,
  'publishedAt': '2026-08-08T00:00:00Z',
  'size': 100,
  'sha256': 'a' * 64,
  'releaseNotes': ['In-app updates'],
  'mandatory': false,
  'serverUrl': 'https://primary.example/Memora-v2.1.8.apk',
  'githubUrl': 'https://fallback.example/app-release.apk',
  if (withArm64)
    'abis': {
      'arm64-v8a': {
        'size': 50,
        'sha256': 'b' * 64,
        'serverUrl': 'https://primary.example/Memora-v2.1.8-arm64-v8a.apk',
        'githubUrl': 'https://fallback.example/app-arm64-v8a-release.apk',
      },
    },
};

class _FakeUpdateChecker implements AppUpdateChecker {
  final AppUpdateCheck result;

  _FakeUpdateChecker(this.result);

  @override
  Future<AppUpdateCheck> check() async => result;
}

class _CountingUpdateChecker implements AppUpdateChecker {
  final AppUpdateCheck result;
  int calls = 0;

  _CountingUpdateChecker(this.result);

  @override
  Future<AppUpdateCheck> check() async {
    calls++;
    return result;
  }
}

class _DelayedUpdateChecker implements AppUpdateChecker {
  final AppUpdateCheck result;
  final Completer<void> _gate = Completer<void>();
  int callCount = 0;

  _DelayedUpdateChecker(this.result);

  void complete() {
    if (!_gate.isCompleted) _gate.complete();
  }

  @override
  Future<AppUpdateCheck> check() async {
    callCount++;
    await _gate.future;
    return result;
  }
}

class _FakeUpdatePlatform implements AppUpdatePlatform {
  final StreamController<AppUpdatePlatformEvent> _events =
      StreamController<AppUpdatePlatformEvent>.broadcast();
  final List<String> supportedAbis;
  bool canInstall;
  int failedVerifications;
  bool signatureMismatch;
  bool autoCompleteDownload;
  String? cachedPath;

  bool verified = false;
  bool installed = false;
  int installCount = 0;
  int cancelCount = 0;
  int verificationAttempts = 0;
  int _nextId = 1;
  final List<Uri> enqueuedUrls = [];

  _FakeUpdatePlatform({
    this.supportedAbis = const <String>[],
    this.canInstall = true,
    this.failedVerifications = 0,
    this.signatureMismatch = false,
    this.autoCompleteDownload = true,
  });

  void emit(AppUpdatePlatformEvent event) => _events.add(event);

  @override
  bool get isSupported => true;

  @override
  Stream<AppUpdatePlatformEvent> get events => _events.stream;

  @override
  Future<List<String>> getSupportedAbis() async => supportedAbis;

  @override
  Future<String?> findCachedUpdate(
    AppUpdateManifest manifest,
    AppUpdateArtifact artifact,
  ) async => cachedPath;

  @override
  Future<AppUpdateDownload> startDownload(
    AppUpdateManifest manifest,
    AppUpdateArtifact artifact,
    Uri url,
  ) async {
    enqueuedUrls.add(url);
    final id = _nextId++;
    final filePath = '/updates/Memora-v${manifest.version}.apk';
    if (autoCompleteDownload) {
      scheduleMicrotask(() {
        _events.add(
          DownloadProgressEvent(
            downloadId: id,
            downloadedBytes: artifact.size,
            totalBytes: artifact.size,
            bytesPerSecond: 1024 * 1024,
            etaSeconds: 0,
          ),
        );
        _events.add(DownloadCompletedEvent(downloadId: id, filePath: filePath));
      });
    }
    return AppUpdateDownload(id: id, filePath: filePath);
  }

  @override
  Future<void> cancelDownload({int? id, bool discardPartial = false}) async {
    cancelCount++;
  }

  @override
  Future<void> verifyUpdate(
    AppUpdateManifest manifest,
    AppUpdateArtifact artifact,
    String filePath,
  ) async {
    verificationAttempts++;
    if (signatureMismatch) {
      throw PlatformException(
        code: 'SIGNATURE_MISMATCH',
        message: 'APK signing certificate does not match',
      );
    }
    if (failedVerifications > 0) {
      failedVerifications--;
      throw StateError('corrupt APK');
    }
    verified = true;
  }

  @override
  Future<void> cleanupStaleUpdates({String? keepSha256}) async {}

  @override
  Future<bool> canRequestPackageInstalls() async => canInstall;

  @override
  Future<void> openInstallPermissionSettings() async {}

  @override
  Future<int?> installUpdate(String filePath) async {
    installed = true;
    installCount++;
    return 7;
  }
}

class _PresetController extends AppUpdateController {
  _PresetController(AppUpdateState initial)
    : super(
        checker: _FakeUpdateChecker(
          AppUpdateCheck(
            currentVersion: '2.1.7',
            currentVersionCode: 20107,
            manifest: AppUpdateManifest.fromJson(_manifestJson()),
          ),
        ),
        platform: _FakeUpdatePlatform(),
      ) {
    state = initial;
  }

  void setState(AppUpdateState next) => state = next;
}
