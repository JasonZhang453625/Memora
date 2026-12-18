import 'dart:isolate';
import '../models/passage.dart';
import 'retrieval_isolate.dart';
import 'passage_chunks.dart';

/// The result of a retrieval operation.
class RetrievalResult {
  final List<Article> articles;
  final RetrievalMethod method;
  final Duration duration;
  final List<String> candidateIds;
  final Map<String, List<PassageSpan>> matches;

  const RetrievalResult({
    required this.articles,
    required this.method,
    required this.duration,
    this.candidateIds = const [],
    this.matches = const {},
  });
}

enum RetrievalMethod { vector, keyword, hybrid, none }

// Keep Hive-backed Article instances outside the isolate closure.
Future<RetrievalComputeOutput> _legacyKeywords(
  String query,
  List<Map<String, dynamic>> articles,
) => Isolate.run(
  () =>
      runKeywordRetrievalInProcess(query: query, articles: articles, topK: 10),
).timeout(const Duration(seconds: 30));

/// Keyword-only compatibility for device leases issued before the upgrade.
/// New conversations use the server's memory_search tool.
class RetrievalService {
  const RetrievalService();

  Future<RetrievalResult> retrieveLocalOnly(
    String query,
    List<Article> articles,
  ) async {
    final stopwatch = Stopwatch()..start();

    final sources = {
      for (final a in articles) a.id: PassageSource.fromArticle(a),
    };
    final articleMaps = articles
        .map(
          (a) => {
            'id': a.id,
            'title': a.title,
            'summary': sources[a.id]!.published,
            'source': sources[a.id]!,
            'tags': a.tags,
          },
        )
        .toList();

    final byId = {for (final a in articles) a.id: a};
    final output = await _legacyKeywords(query, articleMaps);
    stopwatch.stop();

    final resultArticles = output.resultIds
        .map((id) => byId[id])
        .where((a) => a != null)
        .cast<Article>()
        .toList();

    final method = resultArticles.isEmpty
        ? RetrievalMethod.none
        : RetrievalMethod.keyword;
    return RetrievalResult(
      articles: resultArticles,
      method: method,
      duration: stopwatch.elapsed,
      candidateIds: output.candidateIds,
      matches: output.matches,
    );
  }
}
