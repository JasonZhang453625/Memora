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

RetrievalComputeOutput runKeywordRetrievalInProcess({
  required String query,
  required List<Map<String, dynamic>> articles,
  int topK = 5,
}) {
  final keywords = _KeywordQuery(query);
  final keywordRanked = keywords.rank(articles, topK);

  final ids = keywordRanked.map((row) => row.first as String).toList();
  final matches = <String, List<PassageSpan>>{};
  final byId = {for (final article in articles) article['id']: article};
  for (final id in ids) {
    final source = byId[id]?['source'] as PassageSource?;
    if (source == null) continue;
    final match = keywords.bestPassage(source);
    if (match != null) matches[id] = [match];
  }
  return RetrievalComputeOutput(
    resultIds: ids,
    candidateIds: ids,
    matches: matches,
    method: ids.isEmpty ? 'none' : 'keyword',
  );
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
