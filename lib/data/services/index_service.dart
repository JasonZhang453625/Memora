import 'dart:developer' as developer;
import 'dart:typed_data';

import 'package:hive_flutter/hive_flutter.dart';

import '../models/passage.dart';
import 'account_vault.dart';
import 'device_embedding_service.dart';
import 'embedding_service.dart';
import 'passage_chunks.dart';

/// A single entry in the local vector index. Stored in a separate Hive box,
/// never exported to JSON backup.
class IndexRecord {
  final String articleId;
  final String model;
  final int fingerprint;
  final List<double> vector;
  final String? passageFingerprint;
  final List<IndexedPassage> passages;

  const IndexRecord({
    required this.articleId,
    required this.model,
    required this.fingerprint,
    required this.vector,
    this.passageFingerprint,
    this.passages = const [],
  });
}

class IndexRecordAdapter extends TypeAdapter<IndexRecord> {
  @override
  final int typeId = 6; // Unique typeId not used by other adapters

  @override
  IndexRecord read(BinaryReader reader) {
    final numOfFields = reader.readByte();
    final fields = <int, dynamic>{};
    for (int i = 0; i < numOfFields; i++) {
      fields[reader.readByte()] = reader.read();
    }
    return IndexRecord(
      articleId: fields[0] as String,
      model: fields[1] as String,
      fingerprint: fields[2] as int,
      vector: (fields[3] as List).cast<double>(),
      passageFingerprint: fields[4] as String?,
      passages: (fields[5] as List? ?? const [])
          .cast<List>()
          .map(IndexedPassage.decode)
          .toList(),
    );
  }

  @override
  void write(BinaryWriter writer, IndexRecord obj) {
    writer
      ..writeByte(6)
      ..writeByte(0)
      ..write(obj.articleId)
      ..writeByte(1)
      ..write(obj.model)
      ..writeByte(2)
      ..write(obj.fingerprint)
      ..writeByte(3)
      ..write(obj.vector)
      ..writeByte(4)
      ..write(obj.passageFingerprint)
      ..writeByte(5)
      ..write(obj.passages.map((p) => p.encode()).toList());
  }
}

/// Manages the local vector index stored in Hive.
class IndexService {
  final _vault = AccountVault.current;
  static const String _boxName = 'vector_index';
  Box<IndexRecord>? _box;

  Future<Box<IndexRecord>> _openBox() async {
    if (!Hive.isAdapterRegistered(IndexRecordAdapter().typeId)) {
      Hive.registerAdapter(IndexRecordAdapter());
    }
    _box ??= await _vault.openBox<IndexRecord>(_boxName);
    return _box!;
  }

  /// Public accessor for the underlying Hive box. Used by providers that
  /// need to listen for mutations (e.g. `box.watch()` for live UI updates).
  Future<Box<IndexRecord>> openBox() => _openBox();

  /// Get all index records.
  Future<List<IndexRecord>> getAll() async {
    final box = await _openBox();
    return box.values.toList();
  }

  /// Get the index record for a specific article.
  Future<IndexRecord?> get(String articleId) async {
    final box = await _openBox();
    return box.get(articleId);
  }

  /// Add or update an index record.
  Future<void> put(IndexRecord record) async {
    final box = await _openBox();
    await box.put(record.articleId, record);
  }

  /// Delete an index record.
  Future<void> delete(String articleId) async {
    final box = await _openBox();
    await box.delete(articleId);
  }

  /// Remove all index records whose articleId is not in [validIds].
  /// Returns the number of orphaned records removed.
  Future<int> removeOrphans(Set<String> validIds) async {
    final box = await _openBox();
    final orphans = box.keys.where((key) => !validIds.contains(key)).toList();
    for (final key in orphans) {
      await box.delete(key);
    }
    return orphans.length;
  }

  /// Delete all index entries.
  Future<void> clear() async {
    final box = await _openBox();
    await box.clear();
  }

  /// Number of indexed records.
  Future<int> count() async {
    final box = await _openBox();
    return box.length;
  }

  /// Build the embedding input text: title + canonical memory text + tags.
  static String buildEmbeddingInput(Article article) {
    final parts = <String>[
      article.title,
      article.retrievalText,
      article.tags.join(', '),
    ];
    return parts.where((p) => p.isNotEmpty).join('\n');
  }

  void dispose() {}
}

/// Rebuilds the index for all completed articles.
/// Skips articles whose fingerprint and model already match the existing
/// record, so switching embedding model or editing content triggers a
/// fresh vector while leaving unchanged articles untouched.
/// Returns the number of current records, including those already indexed.
Future<int> rebuildIndex({
  required List<Article> articles,
  required EmbeddingService embedding,
  required IndexService index,
  bool Function()? isCurrent,
  int batchSize = 20,
}) async {
  if (batchSize < 1) throw ArgumentError.value(batchSize, 'batchSize');
  final existingRecords = {
    for (final r in await index.getAll()) r.articleId: r,
  };
  int count = 0;

  // Collect articles that need a fresh embedding so we can batch them.
  final toEmbed = <_IndexCandidate>[];
  for (final article in articles) {
    if (!article.hasPublishedMemory) continue;

    final currentFp = contentFingerprint(
      article.title,
      article.retrievalText,
      article.tags,
    );
    final existing = existingRecords[article.id];

    final sameParent =
        existing != null &&
        existing.fingerprint == currentFp &&
        existing.model == embedding.model &&
        (embedding is! DeviceEmbeddingService ||
            existing.vector.length == DeviceEmbeddingService.dimensions);
    // Only the closed offline encoder may see source passages.
    if (embedding is DeviceEmbeddingService) {
      if (isCurrent?.call() == false || !embedding.isConfigured) return count;
      final source = PassageSource.fromArticle(article);
      final fingerprint = source.fingerprint;
      final samePassages =
          existing != null &&
          existing.model == embedding.model &&
          existing.passageFingerprint == fingerprint &&
          existing.passages.every(
            (p) => p.vector.length == DeviceEmbeddingService.dimensions,
          );
      if (sameParent && samePassages) {
        count++;
        continue;
      }
      final parent = sameParent
          ? existing.vector
          : (await embedding.embed(
              IndexService.buildEmbeddingInput(article),
            ))?.vector;
      if (parent == null) continue;
      final passages = <IndexedPassage>[];
      var complete = true;
      if (samePassages) {
        passages.addAll(existing.passages);
      } else {
        for (final span in source.split()) {
          if (isCurrent?.call() == false) return count;
          final result = await embedding.embed(span.excerpt(source));
          if (result == null) {
            complete = false;
            break;
          }
          passages.add(
            IndexedPassage(span, Float32List.fromList(result.vector)),
          );
        }
      }
      if (isCurrent?.call() == false) return count;
      await index.put(
        IndexRecord(
          articleId: article.id,
          model: embedding.model,
          fingerprint: currentFp,
          vector: parent,
          passageFingerprint: complete ? fingerprint : null,
          passages: complete ? passages : const [],
        ),
      );
      count++;
      continue;
    }
    if (sameParent) {
      count++;
      continue;
    }

    toEmbed.add(_IndexCandidate(article: article, fingerprint: currentFp));
  }

  // Non-device encoders retain the parent-only batch path.
  for (int i = 0; i < toEmbed.length; i += batchSize) {
    if (isCurrent?.call() == false || !embedding.isConfigured) return count;
    final batch = toEmbed.sublist(i, (i + batchSize).clamp(0, toEmbed.length));
    final inputs = batch
        .map((c) => IndexService.buildEmbeddingInput(c.article))
        .toList();
    final results = await embedding.embedBatch(inputs);

    for (int j = 0; j < batch.length; j++) {
      if (isCurrent?.call() == false) return count;
      final result = results[j];
      if (result == null) continue;
      final candidate = batch[j];
      await index.put(
        IndexRecord(
          articleId: candidate.article.id,
          model: result.model,
          fingerprint: candidate.fingerprint,
          vector: result.vector,
        ),
      );
      count++;
    }
  }

  // Clean up orphans — articles that were deleted or are no longer completed.
  final validIds = articles
      .where((a) => a.hasPublishedMemory)
      .map((a) => a.id)
      .toSet();
  if (isCurrent?.call() == false) return count;
  final removedOrphans = await index.removeOrphans(validIds);
  if (removedOrphans > 0) {
    developer.log(
      'removed $removedOrphans orphaned index records',
      name: 'memora.index',
    );
  }

  developer.log('rebuilt index: $count articles', name: 'memora.index');
  return count;
}

class _IndexCandidate {
  final Article article;
  final int fingerprint;
  const _IndexCandidate({required this.article, required this.fingerprint});
}
