import 'dart:isolate';
import 'dart:math';
import 'passage_chunks.dart';

/// Output of a background Isolate retrieval computation.
///
/// Matches are offsets into the caller's article snapshot.
class RetrievalComputeOutput {
  final List<String> resultIds;
  final String method;
  final List<String> candidateIds;
  final Map<String, List<PassageSpan>> matches;

  const RetrievalComputeOutput({
    required this.resultIds,
    required this.method,
    required this.candidateIds,
    this.matches = const {},
  });
}

/// Runs retrieval computation in a background Isolate to avoid janking the UI.
///
/// The caller supplies the query vector and Hive records. Cosine similarity,
/// keyword scoring and RRF fusion execute in the spawned isolate.
///
/// Use only sendable values, never Hive boxes or platform services.
Future<RetrievalComputeOutput> runRetrievalInIsolate({
  required String query,
  required List<double> queryVector,
  required String embeddingModel,
  required List<Map<String, dynamic>> records,
  required List<Map<String, dynamic>> articles,
  double minRelevance = 0.3,
  int topK = 5,
}) {
  assert(
    records.every(
      (m) =>
          m['articleId'] is String &&
          m['model'] is String &&
          m['vector'] is List<double>,
    ),
    'records must have articleId (String), model (String), vector (List<double>)',
  );
  assert(
    articles.every(
      (m) =>
          m['id'] is String &&
          m['title'] is String &&
          (m['summary'] is String) &&
          m['tags'] is List,
    ),
    'articles must have id, title, summary (String), tags (List)',
  );

  final input = {
    'query': query,
    'queryVector': queryVector,
    'embeddingModel': embeddingModel,
    'records': records,
    'articles': articles,
    'minRelevance': minRelevance,
    'topK': topK,
  };

  return Isolate.run(() => _runRetrievalCompute(input))
  // The computation is normally milliseconds. A hard deadline guarantees
  // the caller can never wait forever — e.g. if the OS froze the app
  // mid-spawn while backgrounded, which would otherwise leave the chat
  // answer stuck in the "sending" state indefinitely.
  .timeout(const Duration(seconds: 30));
}

/// Last-resort retrieval path used when spawning or running the background
/// isolate fails. It deliberately ignores vector data and keeps the
/// deterministic keyword search available on the current isolate.
RetrievalComputeOutput runKeywordRetrievalInProcess({
  required String query,
  required List<Map<String, dynamic>> articles,
  int topK = 5,
}) {
  return _runRetrievalCompute({
    'query': query,
    'queryVector': const <double>[],
    'embeddingModel': '',
    'records': const <Map<String, dynamic>>[],
    'articles': articles,
    'minRelevance': 0.3,
    'topK': topK,
  });
}

RetrievalComputeOutput _runRetrievalCompute(Map<String, dynamic> input) {
  final query = input['query'] as String;
  final queryVector = (input['queryVector'] as List).cast<double>();
  final embeddingModel = input['embeddingModel'] as String;
  final records = (input['records'] as List).cast<Map<String, dynamic>>();
  final articles = (input['articles'] as List).cast<Map<String, dynamic>>();
  final minRelevance = input['minRelevance'] as double;
  final topK = input['topK'] as int;

  final keywords = _KeywordQuery(query);
  final keywordRanked = keywords.rank(articles, topK);

  final semantic = <String, PassageSpan>{};
  final vectorRanked = _vectorRetrieve(
    semantic,
    queryVector,
    embeddingModel,
    records,
    articles,
    minRelevance,
    topK,
  );

  final ids = _rrfFuseIds(vectorRanked, keywordRanked, topK);
  final matches = <String, List<PassageSpan>>{};
  final byId = {for (final article in articles) article['id']: article};
  for (final id in ids) {
    final source = byId[id]?['source'] as PassageSource?;
    if (source == null) continue;
    final spans = <PassageSpan>[];
    final vector = semantic[id];
    if (keywordRanked.any((row) => row.first == id)) {
      final lexical = keywords.bestPassage(source);
      if (lexical != null) spans.add(lexical);
    }
    if (vector != null && !spans.any(vector.overlaps)) spans.add(vector);
    if (spans.isNotEmpty) matches[id] = spans;
  }
  return RetrievalComputeOutput(
    resultIds: ids,
    candidateIds: ids,
    matches: matches,
    method: ids.isEmpty
        ? 'none'
        : vectorRanked.isEmpty
        ? 'keyword'
        : keywordRanked.isEmpty
        ? 'vector'
        : 'hybrid',
  );
}

List<List<Object>> _vectorRetrieve(
  Map<String, PassageSpan> semantic,
  List<double> queryVector,
  String embeddingModel,
  List<Map<String, dynamic>> records,
  List<Map<String, dynamic>> articles,
  double minRelevance,
  int topK,
) {
  final articleIds = articles.map((a) => a['id'] as String).toSet();
  final scored = <List<Object>>[];
  for (final record in records) {
    final articleId = record['articleId'] as String;
    final model = record['model'] as String;
    if (!articleIds.contains(articleId)) continue;
    if (model != embeddingModel) continue;
    final vector = (record['vector'] as List).cast<double>();
    var score = _cosineSimilarity(queryVector, vector);
    var best = double.negativeInfinity;
    for (final part
        in record['passages'] as List<IndexedPassage>? ??
            const <IndexedPassage>[]) {
      if (part.vector.length != queryVector.length) continue;
      final similarity = _cosineSimilarity(queryVector, part.vector);
      if (similarity >= minRelevance && similarity > best) {
        best = similarity;
        semantic[articleId] = part.span;
        score = max(score, similarity);
      }
    }
    if (score >= minRelevance) {
      scored.add([articleId, score]);
    }
  }
  if (scored.isEmpty) return [];
  scored.sort((a, b) => (b[1] as double).compareTo(a[1] as double));
  return scored.take(topK).toList();
}

class _KeywordQuery {
  final List<String> words;
  final pairs = <String>{};
  late final int minimumHits;

  _KeywordQuery(String query)
    : words = query
          .toLowerCase()
          .split(RegExp(r'\s+'))
          .where((w) => w.isNotEmpty)
          .toList() {
    final lower = query.toLowerCase();
    // A Chinese question usually has no spaces. Use overlapping pairs for
    // candidate generation, before reranking, without matching lone characters.
    // Bound substring scans when the user pastes an entire document.
    const maxPairs = 64;
    for (final run in RegExp(r'[\u3400-\u9fff]+').allMatches(lower)) {
      final text = run[0]!;
      for (var i = 1; i < text.length; i++) {
        pairs.add(text.substring(i - 1, i + 1));
        if (pairs.length == maxPairs) break;
      }
      if (pairs.length == maxPairs) break;
    }
    // As questions get longer, two pairs from one short word are too weak.
    minimumHits = (pairs.length / 4).ceil().clamp(2, 4);
  }

  List<List<Object>> rank(List<Map<String, dynamic>> articles, int topK) {
    if (words.isEmpty) return [];
    final scored = <List<Object>>[];
    for (final article in articles) {
      final score = _score(
        (article['summary'] as String).toLowerCase(),
        original:
            (article['source'] as PassageSource?)?.original.toLowerCase() ?? '',
        titleLower: (article['title'] as String).toLowerCase(),
        tagsLower: (article['tags'] as List)
            .cast<String>()
            .map((t) => t.toLowerCase())
            .toList(),
      );
      if (score > 0) scored.add([article['id'] as String, score]);
    }
    scored.sort((a, b) => (b[1] as int).compareTo(a[1] as int));
    return scored.take(topK).toList();
  }

  PassageSpan? bestPassage(PassageSource source) {
    var best = 0;
    PassageSpan? match;
    for (final span in source.split()) {
      final score = _score(span.excerpt(source).toLowerCase());
      if (score > best) {
        best = score;
        match = span;
      }
    }
    return match;
  }

  int _score(
    String summaryLower, {
    String original = '',
    String titleLower = '',
    List<String> tagsLower = const [],
  }) {
    var score = 0;
    bool contains(String term) =>
        summaryLower.contains(term) || original.contains(term);
    for (final word in words) {
      if (titleLower.contains(word)) score += 3;
      if (contains(word)) score += 2;
      if (tagsLower.any((t) => t.contains(word))) score += 2;
    }

    if (pairs.length >= 2) {
      var hits = 0;
      var titleHits = 0;
      for (final pair in pairs) {
        if (titleLower.contains(pair)) {
          hits++;
          titleHits++;
        } else if (tagsLower.any((t) => t.contains(pair)) || contains(pair)) {
          hits++;
        }
      }
      if (hits >= minimumHits) {
        if (score > 0) score += pairs.length * 2;
        score += hits + titleHits;
      }
    }

    return score;
  }
}

List<String> _rrfFuseIds(
  List<List<Object>> vectorRanked,
  List<List<Object>> keywordRanked,
  int topK,
) {
  const k = 60;
  final scores = <String, double>{};
  final seen = <String>{};

  for (int i = 0; i < vectorRanked.length; i++) {
    final id = vectorRanked[i][0] as String;
    scores[id] = (scores[id] ?? 0) + 1 / (k + i);
    seen.add(id);
  }

  for (int i = 0; i < keywordRanked.length; i++) {
    final id = keywordRanked[i][0] as String;
    scores[id] = (scores[id] ?? 0) + 1 / (k + i);
    seen.add(id);
  }

  final fused = seen.toList()
    ..sort((a, b) => (scores[b] ?? 0).compareTo(scores[a] ?? 0));

  return fused.take(topK).toList();
}

double _cosineSimilarity(List<double> a, List<double> b) {
  if (a.length != b.length) return 0.0;
  double dot = 0, normA = 0, normB = 0;
  for (int i = 0; i < a.length; i++) {
    dot += a[i] * b[i];
    normA += a[i] * a[i];
    normB += b[i] * b[i];
  }
  if (normA == 0 || normB == 0) return 0.0;
  return dot / (sqrt(normA) * sqrt(normB));
}
