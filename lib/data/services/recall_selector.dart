import 'dart:math';

import '../models/chat_message_record.dart';
import '../models/passage.dart';
import 'device_embedding_service.dart';
import 'embedding_service.dart';
import 'index_service.dart';
import 'personal_context.dart';
import 'recall_policy.dart';

final _historical = RegExp(
  r'之前|过去|以前|最早|当时|上次|原来|那时|曾经|去年|最初|历史|回顾|当初|previous|used to|original|earlier|first|before',
  caseSensitive: false,
);
final _explanation = RegExp(
  r'你怎么知道|你是怎么知道|我什么时候说|哪次对话|我说过吗|依据是什么|哪里看到|这条出处|'
  r'how (?:do|did) you know|when did i say|where did you get',
  caseSensitive: false,
);

final _words = RegExp(r'[a-z0-9]{2,}|[\u3400-\u9fff]+');
final _stop =
    ('my in is the of it on to and for how with what can you me have that was are about do this at am '
            '怎么 什么 我的 帮我 请问 一下 如何 自己 是我 我想 现在 你的 如果 我是 这个 那个 的时 时候 可以 建议 有关 应该 用我 适合 我该 给我 能不 个人')
        .split(' ')
        .toSet();

Set<String> _terms(String text) {
  final result = <String>{};
  for (final match in _words.allMatches(text.toLowerCase())) {
    final word = match[0]!;
    if (word.codeUnitAt(0) < 256) {
      if (!_stop.contains(word)) result.add(word);
    } else {
      for (var i = 1; i < word.length; i++) {
        final pair = word.substring(i - 1, i + 1);
        if (!_stop.contains(pair)) result.add(pair);
      }
    }
  }
  return result;
}

double _similarity(List<double>? query, List<double>? target) {
  if (query == null || target == null) return 0;
  final result = cosineSimilarity(query, target);
  return result.isFinite ? result : 0;
}

Future<Article?> _article(
  String question,
  List<Article> articles,
  DateTime now,
  List<double>? vector,
  Map<String, IndexRecord> records,
  bool Function() cancelled,
) async {
  final terms = _terms(question);
  Article? best;
  var first = 0.0;
  var second = 0.0;
  final slice = Stopwatch()..start();
  for (final article in articles) {
    // A device may have thousands of entries. Let the UI handle input
    // between batches without copying the entire index to another isolate.
    if (slice.elapsedMilliseconds >= 6) {
      await Future<void>.delayed(Duration.zero);
      if (cancelled()) return null;
      slice.reset();
    }
    if (!allowsArticle(article, now)) continue;
    final direct =
        question.contains(article.title) ||
        article.tags.any(
          (tag) => tag.trim().length >= 3 && question.contains(tag.trim()),
        ) ||
        _terms(article.title).intersection(terms).length >= 3;
    final record = records[article.id];
    final score =
        record != null &&
            vector != null &&
            record.model == DeviceEmbeddingService.modelId
        ? _similarity(vector, record.vector)
        : 0.0;
    final lexical = direct ? 0.75 : 0.0;
    // Only a potential top-two result needs its full content fingerprint.
    if (max(score, lexical) <= second) continue;
    final rank =
        score > lexical &&
            record?.fingerprint ==
                contentFingerprint(
                  article.title,
                  article.retrievalText,
                  article.tags,
                )
        ? score
        : lexical;
    if (rank > first) {
      second = first;
      first = rank;
      best = article;
    } else if (rank > second) {
      second = rank;
    }
  }
  if (best == null ||
      first < 0.50 ||
      (first < 0.57 && first - second < 0.06) ||
      (first < 0.75 && first - second < 0.025)) {
    return null;
  }
  return resolveRecallArticle(
    articles,
    best.title.trim(),
    articleRevision(best),
    now,
  );
}

final _explicitSearch = RegExp(
  r'收藏|保存|查找|搜|那篇|资料|文章|存过|saved|recall',
  caseSensitive: false,
);
final _goalPlanning = RegExp(
  r'计划|规划|安排|方向|准备|打算|备考|\b(?:plan|planning|prepare|direction)\b',
  caseSensitive: false,
);

// A related field alone is too weak a basis for steering a personal plan.
// Require some shared subject matter before attaching a single saved source.
bool _sharesSubject(String question, Article article) {
  final body = article.retrievalText;
  final lead = body.substring(0, min(body.length, 240));
  final topics = _terms(question);
  return topics.intersection(_terms(article.title)).isNotEmpty ||
      article.tags.any((tag) => topics.intersection(_terms(tag)).isNotEmpty) ||
      topics.intersection(_terms(lead)).isNotEmpty;
}

final _openPlan = RegExp(
  r'^(?:接下来|现在|然后|那|之后)?我?(?:应该|该)?(?:先|怎么|如何)?(?:做|准备|安排|计划)(?:什么|哪一步)[？?。!！]*$',
);

// Compatibility only. These messages already carry a device-owned v1
// provenance reference. A question cannot be promoted to a fact, and two
// old questions cannot overturn an earlier statement.
Future<List<RecallStatement>> _statements(
  String question,
  List<RecallStatement> statements,
  DateTime now,
  DeviceEmbeddingService? embedding,
  List<double>? vector,
  bool Function() cancelled,
) async {
  if (statements.isEmpty || _openPlan.hasMatch(question)) return const [];
  final history = _historical.hasMatch(question);
  final terms = _terms(question);
  final candidates =
      statements
          .where(
            (s) =>
                s.kind != RecallKind.inquiry &&
                !s.at.isAfter(now) &&
                (history || now.difference(s.at).inDays <= 365),
          )
          .toList()
        ..sort((a, b) => history ? a.at.compareTo(b.at) : b.at.compareTo(a.at));
  final exact = <RecallStatement>[];
  final remainder = <RecallStatement>[];
  for (final item in candidates) {
    if (cancelled()) return const [];
    if (terms.intersection(_terms(item.text)).length >= 2) {
      exact.add(item);
    } else if (remainder.length < 8) {
      remainder.add(item);
    }
  }
  if (exact.isNotEmpty) return exact.take(3).toList();
  if (vector == null || embedding == null) return const [];
  final ranked = <({RecallStatement item, double score})>[];
  for (final item in remainder) {
    if (cancelled()) return const [];
    final score = _similarity(
      vector,
      (await embedding.embed(item.text))?.vector,
    );
    if (score >= 0.64) ranked.add((item: item, score: score));
  }
  ranked.sort((a, b) => b.score.compareTo(a.score));
  if (ranked.isEmpty ||
      (ranked.length > 1 && ranked.first.score - ranked[1].score < 0.05)) {
    return const [];
  }
  return [ranked.first.item];
}

/// A missing or stale index can only remove semantic matches. The type of
/// the encoder prevents an API embedding service from seeing chat excerpts.
Future<PersonalContext?> selectRecall({
  required String question,
  required List<Article> articles,
  required List<RecallStatement> statements,
  required DeviceEmbeddingService? embedding,
  required IndexService index,
  required DateTime now,
  ChatMessageRecord? previous,
  bool Function()? isCancelled,
}) async {
  bool cancelled() => isCancelled?.call() == true;
  if (cancelled()) return null;
  if (!allowsRecall(question) || (articles.isEmpty && statements.isEmpty)) {
    return null;
  }
  // A short follow-up must stay on the last answer. If its evidence is
  // gone, an unrelated semantic neighbour cannot stand in for that source.
  if (isRecallFollowUp(question) ||
      (previous != null && _explanation.hasMatch(question))) {
    final prior = previous?.recall?.sources;
    if (previous == null ||
        previous.role != ChatMessageRole.assistant ||
        previous.status != ChatMessageStatus.completed ||
        previous.feedback == -1 ||
        previous.errorCode != null ||
        previous.isNoResult ||
        prior == null ||
        prior.isEmpty) {
      return null;
    }
    final ids = {
      ...previous.articleIds,
      ?previous.recall?.lookupArticleId,
      ...previous.recall!.historyArticleIds,
    };
    final byId = {
      for (final a in articles)
        if (ids.contains(a.id)) a.id: a,
    };
    final matched = <Article>[];
    for (final id in ids) {
      final a = byId[id];
      if (a != null &&
          allowsRecallEvidence(a, now) &&
          prior.contains(articleRevision(a))) {
        matched.add(a);
      }
    }
    return PersonalContext.build(
      now: now,
      article: matched.firstOrNull,
      history: matched.skip(1),
      candidates: statements.where((item) => prior.contains(item.runId)),
    );
  }
  final records = <String, IndexRecord>{};
  final searchArticles = articles.isNotEmpty && !_openPlan.hasMatch(question);
  if (searchArticles && embedding?.isConfigured == true) {
    try {
      final all = await index.getAll();
      if (cancelled()) return null;
      for (final record in all) {
        records[record.articleId] = record;
      }
    } catch (_) {
      // Keyword matching remains available without the rebuildable index.
    }
  }
  final vector = records.isEmpty && statements.isEmpty
      ? null
      : (await embedding?.embed(question))?.vector;
  if (cancelled()) return null;
  var article = searchArticles
      ? await _article(question, articles, now, vector, records, cancelled)
      : null;
  final matches = await _statements(
    question,
    statements,
    now,
    embedding,
    vector,
    cancelled,
  );
  if (cancelled()) return null;
  if (article != null && !_explicitSearch.hasMatch(question)) {
    final unrelatedPlan =
        _goalPlanning.hasMatch(question) && !_sharesSubject(question, article);
    final forSomeoneElse = matches.any(
      (i) => i.kind != RecallKind.inquiry && mentionsOtherPerson(i.text),
    );
    if (unrelatedPlan || forSomeoneElse) article = null;
  }
  return PersonalContext.build(now: now, article: article, candidates: matches);
}
