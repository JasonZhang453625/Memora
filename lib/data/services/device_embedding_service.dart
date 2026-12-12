import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'embedding_service.dart';

/// Closed implementation: device tools must never send a query to an embedding API.
final class DeviceEmbeddingService extends EmbeddingService {
  static const channel = MethodChannel('app.memora/embedding');
  static const modelId = 'bge-small-zh-v1.5-int8-75c43b0-cls-v1';
  static const dimensions = 512;

  DeviceEmbeddingService() : super(baseUrl: '', apiKey: '', model: modelId);

  bool _unavailable = false;

  @override
  bool get isConfigured =>
      !_unavailable &&
      !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.android;

  @override
  Future<EmbeddingResult?> embed(String text) async {
    if (!isConfigured || text.trim().isEmpty) return null;
    // Bound the platform message even for multi-megabyte imported documents.
    const span = 4096;
    final middle = (text.length - span) ~/ 2;
    final input = text.length <= 3 * span
        ? text
        : [
            text.substring(0, span),
            text.substring(middle, middle + span),
            text.substring(text.length - span),
          ].join('\n');
    try {
      final vector = await channel
          .invokeMethod<Float64List>('embed', input)
          .timeout(timeout);
      if (vector == null ||
          vector.length != dimensions ||
          vector.any((x) => !x.isFinite) ||
          !vector.any((x) => x != 0)) {
        return null;
      }
      return EmbeddingResult(vector: vector, model: model);
    } on MissingPluginException {
      _unavailable = true;
    } on PlatformException catch (error) {
      if (error.code == 'runtime') _unavailable = true;
    } on TimeoutException {
      // A busy or unavailable engine must not block keyword search.
    }
    return null;
  }

  @override
  Future<List<EmbeddingResult?>> embedBatch(List<String> texts) async => [
    for (final text in texts) await embed(text),
  ];
}
