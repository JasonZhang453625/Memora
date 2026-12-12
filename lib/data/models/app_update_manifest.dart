import 'dart:convert';

import '../../shared/utils/app_version.dart';

/// Describes a downloadable APK artifact (either universal or ABI-specific).
class AppUpdateArtifact {
  final String abi;
  final int size;
  final String sha256;
  final Uri serverUrl;
  final Uri githubUrl;

  const AppUpdateArtifact({
    required this.abi,
    required this.size,
    required this.sha256,
    required this.serverUrl,
    required this.githubUrl,
  });

  factory AppUpdateArtifact.fromJson(String abi, Map<String, dynamic> json) {
    final sha256 = AppUpdateManifest.requiredString(
      json,
      'sha256',
    ).toLowerCase();
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(sha256)) {
      throw FormatException('Invalid update artifact SHA-256 for $abi');
    }

    final sizeValue = json['size'];
    if (sizeValue is! num || sizeValue.toInt() <= 0) {
      throw FormatException('Invalid update artifact file size for $abi');
    }

    final serverUrl = AppUpdateManifest.requiredHttpsUri(json, 'serverUrl');
    final githubUrl = AppUpdateManifest.requiredHttpsUri(json, 'githubUrl');
    return AppUpdateArtifact(
      abi: abi,
      size: sizeValue.toInt(),
      sha256: sha256,
      serverUrl: serverUrl,
      githubUrl: githubUrl,
    );
  }

  List<Uri> get downloadUrls =>
      serverUrl == githubUrl ? <Uri>[serverUrl] : <Uri>[serverUrl, githubUrl];

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AppUpdateArtifact &&
          abi == other.abi &&
          size == other.size &&
          sha256 == other.sha256 &&
          serverUrl == other.serverUrl &&
          githubUrl == other.githubUrl;

  @override
  int get hashCode => Object.hash(abi, size, sha256, serverUrl, githubUrl);
}

class AppUpdateManifest {
  final int schemaVersion;
  final String platform;
  final String channel;
  final String version;
  final int versionCode;
  final DateTime? publishedAt;
  final int size;
  final String sha256;
  final List<String> releaseNotes;
  final bool mandatory;
  final String? minSupportedVersion;
  final int? rolloutPercentage;
  final Uri serverUrl;
  final Uri githubUrl;
  final Map<String, AppUpdateArtifact> abis;
  final String? signature;

  const AppUpdateManifest({
    required this.schemaVersion,
    required this.platform,
    required this.channel,
    required this.version,
    required this.versionCode,
    required this.publishedAt,
    required this.size,
    required this.sha256,
    required this.releaseNotes,
    required this.mandatory,
    this.minSupportedVersion,
    this.rolloutPercentage,
    required this.serverUrl,
    required this.githubUrl,
    this.abis = const <String, AppUpdateArtifact>{},
    this.signature,
  });

  factory AppUpdateManifest.fromJson(Map<String, dynamic> json) {
    final version = requiredString(json, 'version');
    final parsedVersion = AppVersion.parse(version);
    final mappedVersionCode = parsedVersion.versionCode;
    final rawVersionCode = json['versionCode'];
    final versionCode = rawVersionCode is num
        ? rawVersionCode.toInt()
        : mappedVersionCode;
    if (versionCode != mappedVersionCode) {
      throw const FormatException(
        'Update manifest versionCode does not match the version mapping',
      );
    }

    final sha256 = requiredString(json, 'sha256').toLowerCase();
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(sha256)) {
      throw const FormatException('Invalid update manifest SHA-256');
    }

    final sizeValue = json['size'];
    if (sizeValue is! num || sizeValue.toInt() <= 0) {
      throw const FormatException('Invalid update manifest file size');
    }

    final serverUrl = requiredHttpsUri(json, 'serverUrl');
    final githubUrl = requiredHttpsUri(json, 'githubUrl');
    final notesValue = json['releaseNotes'];
    final releaseNotes = notesValue is List
        ? notesValue
              .whereType<String>()
              .map((note) => note.trim())
              .where((note) => note.isNotEmpty)
              .toList(growable: false)
        : const <String>[];

    final rawMinSupported = json['minSupportedVersion'];
    String? minSupportedVersion;
    if (rawMinSupported is String && rawMinSupported.trim().isNotEmpty) {
      final normalized = rawMinSupported.trim();
      // Validate format early so malformed manifests are rejected.
      AppVersion.parse(normalized);
      minSupportedVersion = normalized;
    }

    final rawRollout = json['rolloutPercentage'];
    int? rolloutPercentage;
    if (rawRollout is num) {
      final value = rawRollout.toInt();
      if (value < 0 || value > 100) {
        throw const FormatException(
          'Update manifest rolloutPercentage must be between 0 and 100',
        );
      }
      rolloutPercentage = value;
    }

    final abis = <String, AppUpdateArtifact>{};
    final rawAbis = json['abis'];
    if (rawAbis is Map) {
      for (final entry in rawAbis.entries) {
        final key = entry.key;
        final value = entry.value;
        if (key is String &&
            key.trim().isNotEmpty &&
            value is Map<String, dynamic>) {
          final normalizedKey = key.trim();
          abis[normalizedKey] = AppUpdateArtifact.fromJson(
            normalizedKey,
            value,
          );
        }
      }
    }

    final rawSignature = json['signature'];
    final signature = rawSignature is String && rawSignature.trim().isNotEmpty
        ? rawSignature.trim()
        : null;

    final publishedAtValue = json['publishedAt'];
    return AppUpdateManifest(
      schemaVersion: (json['schemaVersion'] as num?)?.toInt() ?? 1,
      platform: (json['platform'] as String?)?.trim() ?? 'android',
      channel: (json['channel'] as String?)?.trim() ?? 'stable',
      version: version,
      versionCode: versionCode,
      publishedAt: publishedAtValue is String
          ? DateTime.tryParse(publishedAtValue)
          : null,
      size: sizeValue.toInt(),
      sha256: sha256,
      releaseNotes: releaseNotes,
      mandatory: json['mandatory'] == true,
      minSupportedVersion: minSupportedVersion,
      rolloutPercentage: rolloutPercentage,
      serverUrl: serverUrl,
      githubUrl: githubUrl,
      abis: Map<String, AppUpdateArtifact>.unmodifiable(abis),
      signature: signature,
    );
  }

  /// Universal fallback artifact derived from the top-level v1 fields.
  AppUpdateArtifact get universalArtifact => AppUpdateArtifact(
    abi: 'universal',
    size: size,
    sha256: sha256,
    serverUrl: serverUrl,
    githubUrl: githubUrl,
  );

  /// Picks the highest-priority ABI artifact matching the device's supported
  /// ABIs, falling back cleanly to [universalArtifact].
  AppUpdateArtifact resolveArtifact(Iterable<String> supportedAbis) {
    if (abis.isNotEmpty) {
      for (final rawAbi in supportedAbis) {
        final normalized = rawAbi.trim();
        final match = abis[normalized];
        if (match != null) return match;
      }
    }
    return universalArtifact;
  }

  List<Uri> get downloadUrls => universalArtifact.downloadUrls;

  /// Whether a deterministic device bucket (0..99) is eligible for this
  /// manifest's staged rollout.
  bool isEligibleForRollout(int bucket) {
    final pct = rolloutPercentage;
    if (pct == null || pct >= 100) return true;
    if (pct <= 0) return false;
    final normalizedBucket = bucket.abs() % 100;
    return normalizedBucket < pct;
  }

  /// Produces a deterministic canonical JSON string of a manifest object with
  /// the `signature` field stripped and keys sorted recursively, used for
  /// Ed25519 manifest signing and verification.
  static String canonicalPayload(Map<String, dynamic> rawJson) {
    final copy = Map<String, dynamic>.from(rawJson)..remove('signature');
    return jsonEncode(_sortJsonValue(copy));
  }

  static dynamic _sortJsonValue(dynamic value) {
    if (value is Map) {
      final keys = value.keys.map((k) => k.toString()).toList()..sort();
      return <String, dynamic>{
        for (final key in keys) key: _sortJsonValue(value[key]),
      };
    }
    if (value is List) {
      return value.map(_sortJsonValue).toList(growable: false);
    }
    return value;
  }

  static String requiredString(Map<String, dynamic> json, String key) {
    final value = json[key];
    if (value is! String || value.trim().isEmpty) {
      throw FormatException('Missing update manifest field: $key');
    }
    return value.trim();
  }

  static Uri requiredHttpsUri(Map<String, dynamic> json, String key) {
    final value = Uri.tryParse(requiredString(json, key));
    if (value == null || value.scheme != 'https' || value.host.isEmpty) {
      throw FormatException('Invalid HTTPS update URL: $key');
    }
    return value;
  }
}

class AppUpdateCheck {
  final String currentVersion;
  final int currentVersionCode;
  final AppUpdateManifest manifest;

  const AppUpdateCheck({
    required this.currentVersion,
    required this.currentVersionCode,
    required this.manifest,
  });

  bool get updateAvailable {
    final remote = AppVersion.parse(manifest.version);
    final current = AppVersion.parse(currentVersion);
    final versionComparison = remote.compareTo(current);
    if (versionComparison != 0) return versionComparison > 0;
    return manifest.versionCode > currentVersionCode;
  }

  /// Returns true if the remote manifest is flagged mandatory OR the installed
  /// version is older than `manifest.minSupportedVersion`.
  bool get isMandatory {
    if (!updateAvailable) return false;
    if (manifest.mandatory) return true;
    final minSupported = manifest.minSupportedVersion;
    if (minSupported == null) return false;
    final current = AppVersion.parse(currentVersion);
    final requiredMin = AppVersion.parse(minSupported);
    return current.compareTo(requiredMin) < 0;
  }
}
