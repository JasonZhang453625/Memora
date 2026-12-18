import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as image;

/// Sniffs the canonical MIME type from [bytes] for formats accepted by the
/// Memora image-understanding and multimodal chat pipelines.
String? detectSupportedImageMimeFromBytes(List<int> bytes) {
  if (_matchesPng(bytes)) return 'image/png';
  if (_matchesJpeg(bytes)) return 'image/jpeg';
  if (_matchesGif(bytes)) return 'image/gif';
  if (_matchesWebp(bytes)) return 'image/webp';
  return null;
}

/// Sniffs a supported image MIME type from the header bytes of [path].
Future<String?> detectSupportedImageMimeFromFile(String path) async {
  try {
    final file = File(path);
    if (!await file.exists()) return null;
    final header = await file.openRead(0, 16).fold<List<int>>(
      <int>[],
      (acc, chunk) {
        acc.addAll(chunk);
        return acc;
      },
    );
    return detectSupportedImageMimeFromBytes(header);
  } catch (_) {
    return null;
  }
}

/// Returns true for recognizable image container headers that the backend
/// cannot accept directly and pure-Dart decoding does not support.
bool isKnownUnsupportedImageContainer(List<int> bytes) {
  if (bytes.length >= 12 &&
      bytes[4] == 0x66 && // f
      bytes[5] == 0x74 && // t
      bytes[6] == 0x79 && // y
      bytes[7] == 0x70) {
    final brand = ascii.decode(bytes.sublist(8, 12), allowInvalid: true);
    const heifBrands = {
      'heic',
      'heix',
      'hevc',
      'hevx',
      'mif1',
      'msf1',
      'avif',
      'avis',
    };
    if (heifBrands.contains(brand.toLowerCase())) return true;
  }
  final prefixLen = bytes.length < 256 ? bytes.length : 256;
  final head = utf8
      .decode(bytes.sublist(0, prefixLen), allowMalformed: true)
      .trimLeft()
      .toLowerCase();
  return head.startsWith('<svg') || head.startsWith('<?xml');
}

/// Reconciles image bytes with the backend's supported image contract
/// (`image/png`, `image/jpeg`, `image/gif`, `image/webp`).
///
/// - If [bytes] already match one of the 4 supported formats, returns them
///   unchanged with the detected MIME type (even when the filename extension
///   disagrees).
/// - If [bytes] use another format decodable by `package:image` (such as BMP
///   or TIFF), transcodes them to PNG.
/// - Otherwise throws [FormatException] unless [allowShortOpaqueStubs] is true
///   and [bytes] is shorter than 12 bytes (for synthetic unit-test fixtures).
({Uint8List bytes, String mimeType, bool transcoded}) normalizeImageForUpload(
  Uint8List bytes, {
  required String declaredMimeType,
  bool allowShortOpaqueStubs = false,
}) {
  final detected = detectSupportedImageMimeFromBytes(bytes);
  if (detected != null) {
    return (bytes: bytes, mimeType: detected, transcoded: false);
  }

  if (allowShortOpaqueStubs &&
      bytes.length < 12 &&
      !isKnownUnsupportedImageContainer(bytes)) {
    return (
      bytes: bytes,
      mimeType: declaredMimeType.toLowerCase(),
      transcoded: false,
    );
  }

  if (bytes.length >= 12) {
    try {
      final decoder = image.findDecoderForData(bytes);
      if (decoder != null) {
        final decoded = decoder.decode(bytes);
        if (decoded != null) {
          return (
            bytes: Uint8List.fromList(image.encodePng(decoded)),
            mimeType: 'image/png',
            transcoded: true,
          );
        }
      }
    } catch (_) {
      // Malformed or unrecognized payloads fall through to the format error.
    }
  }

  throw const FormatException('Unsupported or invalid image file.');
}

bool _matchesPng(List<int> bytes) {
  const sig = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
  if (bytes.length < sig.length) return false;
  for (var i = 0; i < sig.length; i++) {
    if (bytes[i] != sig[i]) return false;
  }
  return true;
}

bool _matchesJpeg(List<int> bytes) {
  return bytes.length >= 3 &&
      bytes[0] == 0xFF &&
      bytes[1] == 0xD8 &&
      bytes[2] == 0xFF;
}

bool _matchesGif(List<int> bytes) {
  if (bytes.length < 6) return false;
  final header = ascii.decode(bytes.sublist(0, 6), allowInvalid: true);
  return header == 'GIF87a' || header == 'GIF89a';
}

bool _matchesWebp(List<int> bytes) {
  if (bytes.length < 12) return false;
  return ascii.decode(bytes.sublist(0, 4), allowInvalid: true) == 'RIFF' &&
      ascii.decode(bytes.sublist(8, 12), allowInvalid: true) == 'WEBP';
}
