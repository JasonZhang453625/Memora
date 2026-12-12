import 'dart:convert';

import 'package:cryptography/cryptography.dart';

import '../models/app_update_manifest.dart';

/// Verifies an optional Ed25519 detached signature embedded as `"signature"`
/// (base64-encoded 64-byte Ed25519 signature over the canonical JSON payload).
///
/// When [publicKeyBase64] is empty (default until signing keys are provisioned
/// in CI), verification is a no-op so existing releases stay 100% compatible.
/// Once `MEMORA_UPDATE_MANIFEST_PUBLIC_KEY` is configured at build time, every
/// manifest MUST carry a valid signature from the matching private key.
class AppUpdateManifestVerifier {
  static const String configuredPublicKey = String.fromEnvironment(
    'MEMORA_UPDATE_MANIFEST_PUBLIC_KEY',
    defaultValue: '',
  );

  final String? _publicKeyBase64;
  final Ed25519 _algorithm;

  AppUpdateManifestVerifier({
    String? publicKeyBase64,
    Ed25519? algorithm,
  }) : _publicKeyBase64 = (publicKeyBase64 ?? configuredPublicKey).trim().isEmpty
           ? null
           : (publicKeyBase64 ?? configuredPublicKey).trim(),
       _algorithm = algorithm ?? Ed25519();

  bool get isEnforced => _publicKeyBase64 != null;

  /// Returns `true` if verification passes (or is not enforced).
  Future<bool> verify(Map<String, dynamic> rawManifestJson) async {
    final pubKeyB64 = _publicKeyBase64;
    if (pubKeyB64 == null) return true;

    final rawSig = rawManifestJson['signature'];
    if (rawSig is! String || rawSig.trim().isEmpty) {
      return false;
    }

    try {
      final publicKeyBytes = base64Decode(pubKeyB64);
      final signatureBytes = base64Decode(rawSig.trim());
      if (publicKeyBytes.length != 32 || signatureBytes.length != 64) {
        return false;
      }

      final payload = utf8.encode(
        AppUpdateManifest.canonicalPayload(rawManifestJson),
      );
      final publicKey = SimplePublicKey(
        publicKeyBytes,
        type: KeyPairType.ed25519,
      );
      final signature = Signature(signatureBytes, publicKey: publicKey);
      return await _algorithm.verify(payload, signature: signature);
    } catch (_) {
      return false;
    }
  }
}
