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
final _planning = RegExp(
  r'安排|决定|选|该|建议|规划|计划|方向|优先|备考|制定|准备|时间|取舍|打算|plan|choose|should',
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

// Common task words can help match a title, but by themselves tell us
// very little about which of the user's past statements applies.
final _generic =
    ('自己 例子 怎么 如何 的时 时候 适合 帮忙 什么 这样 这次 计划 安排 我的 需要 感觉 上次 过去 之前 曾经 我现 我最 有什 为什 希望 事情 '
            '我还 朋友 同学 今天 明天 以前 一直 现在 能否 喜欢 我平 最近 目标 想要 常用 习惯 偏好 准备 我已 我们 正在 每次 推荐 每天 '
            '先做 一下 开始 应该 原来 可以 平时 之后 学生 类别 过的 参加 一种 问题 简单 时间 方式 学习 熟悉 我正 工作 实习 今年 目前 活动 '
            '建议 可能 仅仅 通常 那个 这些 there your any has want would when plans plan was from last about should which will like before did could now')
        .split(' ')
        .toSet();

Set<String> _topics(String s) => _terms(s)..removeAll(_generic);

final _personalRequest = RegExp(
  r'我|自己|准备|打算|计划|目标|适合|上次|你还记得|以前|方向|之前|备考|怎么安排|如何安排|怎么选|讲解|解释|举例|例子|帮忙|'
  r'\b(i|my|me|explain|plan|previous|last|we|us|prefer)\b',
  caseSensitive: false,
);
final _styleQuestion = RegExp(
  r'例子|举例|解释|讲解|讲讲|风格|语言|示例|回答|熟悉|说明|表达|代码|explain|example|code',
  caseSensitive: false,
);
final _stylePreference = RegExp(
  r'举例|解释|讲解|示例|回答|代码|编程|语言|风格|类比|表达|example|explain|code',
  caseSensitive: false,
);
final _change = RegExp(r'更正|纠正|我自己|我本人|改为|不再|变了|换成|决定|确定');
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
  final topics = _topics(question);
  return topics.intersection(_topics(article.title)).isNotEmpty ||
      article.tags.any((tag) => topics.intersection(_topics(tag)).isNotEmpty) ||
      topics.intersection(_topics(lead)).isNotEmpty;
}

final _openPlan = RegExp(
  r'^(?:接下来|现在|然后|那|之后)?我?(?:应该|该)?(?:先|怎么|如何)?(?:做|准备|安排|计划)(?:什么|哪一步)[？?。!！]*$',
);

typedef _Ranked = ({RecallStatement item, double score});

final _genericInquiry = '己的 资格 申请 条件 我要 背景 是否 报名 方向 备考 考试 要求 属于 哪些 什么 我能 我的'
    .split(' ')
    .toSet();

/// Questions are never a new decision. Two distinct later questions on a
/// competing topic can justify a clarification when planning next steps.
List<RecallStatement> _conflicting(
  RecallStatement plan,
  List<_Ranked> inquiries,
  Set<String> anchors,
) {
  final recent = inquiries.where((r) => r.item.at.isAfter(plan.at)).toList();
  if (recent.length < 2) return const [];
  final probes = recent
      .where(
        (r) =>
            r.score >= 0.40 ||
            anchors.intersection(_topics(r.item.text)).isNotEmpty,
      )
      .toList();
  if (probes.isEmpty) return const [];
  final confirmed = plan.text
      .split(RegExp(r'[，。；,;]|但|不过|然而'))
      .where(
        (part) =>
            !mentionsOtherPerson(part) && !RegExp(r'不|排除|放弃|仅供').hasMatch(part),
      )
      .join(' ');
  final current = _topics(confirmed);
  Set<String> sharedTopics(RecallStatement a, RecallStatement b) =>
      _topics(a.text).intersection(_topics(b.text))..removeAll(_genericInquiry);
  // A broad planning question can be far from the wording of a specific
  // earlier inquiry. Only bridge it through a strongly shared new subject.
  for (final match in probes) {
    for (final other in recent) {
      if (match.item.text == other.item.text || probes.contains(other)) {
        continue;
      }
      final shared = sharedTopics(match.item, other.item);
      if (shared.length >= 2 && shared.intersection(current).isEmpty) {
        return [match.item, other.item];
      }
    }
  }
  if (probes.length < 2) return const [];
  final topics = _topics(plan.text);
  final later = probes
      .where((r) {
        final words = _topics(r.item.text);
        return r.score >= 0.49 ||
            topics.intersection(words).isNotEmpty ||
            probes.any(
              (other) =>
                  other != r &&
                  _topics(other.item.text).intersection(words).isNotEmpty,
            );
      })
      .take(2)
      .map((r) => r.item)
      .toList();
  if (later.length < 2 || later.first.text == later.last.text) return const [];
  final shared = sharedTopics(later.first, later.last);
  if (shared.isEmpty) {
    final exclusive = RegExp(r'帮|给|替|代收|别人|唯一|只[想考选准做]|不[去买考选想做]|放弃|排除');
    return exclusive.hasMatch(plan.text) ? later : const [];
  }
  return shared.intersection(current).isEmpty ? later : const [];
}

Future<List<RecallStatement>> _statements(
  String question,
  List<RecallStatement> statements,
  DateTime now,
  DeviceEmbeddingService? embedding,
  List<double>? vector,
  bool Function() cancelled,
) async {
  if (statements.isEmpty || !_personalRequest.hasMatch(question)) {
    return const [];
  }
  final historical = _historical.hasMatch(question);
  final planning = _planning.hasMatch(question);
  final examples = _styleQuestion.hasMatch(question);
  bool matchesStyle(RecallStatement item) =>
      examples &&
      item.kind == RecallKind.preference &&
      _stylePreference.hasMatch(item.text);
  final anchors = _topics(question);
  int overlap(RecallStatement item) =>
      anchors.intersection(_topics(item.text)).length;
  final recent = statements
      .where(
        (item) =>
            historical ||
            now.difference(item.at).inDays <=
                (item.kind == RecallKind.inquiry ? 90 : 365),
      )
      .toList(growable: false);
  // Prefer specific matches and reserve room for a correction or a new
  // direction. Never embed the full conversation archive on a chat turn.
  final prior = historical ? recent.reversed : recent;
  final choices = recent.where(
    (item) =>
        item.kind == RecallKind.correction ||
        item.kind == RecallKind.goal ||
        item.kind == RecallKind.preference,
  );
  final shortlist = {
    ...prior
        .where(
          (i) =>
              i.kind != RecallKind.inquiry &&
              (matchesStyle(i) || overlap(i) > 0),
        )
        .take(5),
    ...choices.where((i) => i.kind == RecallKind.correction).take(2),
    if (planning && !historical)
      ...recent.where((i) => i.kind == RecallKind.inquiry).take(3),
    ...choices.take(4),
    ...recent.take(3),
  }.take(10);
  final settled = <RecallStatement, double>{};
  final fallback = <_Ranked>[];
  final questions = <_Ranked>[];
  for (final item in shortlist) {
    if (cancelled()) return const [];
    final hit = overlap(item);
    if (item.kind != RecallKind.inquiry && (hit >= 2 || matchesStyle(item))) {
      settled[item] = 0.90;
      continue;
    }
    final score = vector == null
        ? 0.0
        : _similarity(vector, (await embedding?.embed(item.text))?.vector);
    if (item.kind == RecallKind.inquiry) {
      questions.add((item: item, score: score));
    } else if (hit > 0 && (vector == null || score >= 0.45)) {
      settled[item] = score;
    } else if (score >= 0.64 ||
        (score >= (planning ? 0.46 : 0.54) &&
            item.kind == RecallKind.correction &&
            _change.hasMatch(item.text))) {
      fallback.add((item: item, score: score));
    }
  }
  if (settled.values.any((score) => score >= 0.90)) {
    settled.removeWhere((_, score) => score < 0.57);
  }
  if (settled.isEmpty && fallback.isNotEmpty) {
    fallback.sort((a, b) => b.score.compareTo(a.score));
    settled[fallback.first.item] = fallback.first.score;
  }
  if (settled.isEmpty) return const [];
  final topics = settled.keys.expand((item) => _topics(item.text)).toSet();
  final ordered = [
    ...settled.keys,
    for (final r in fallback)
      if (r.item.kind == RecallKind.correction &&
          !settled.containsKey(r.item) &&
          topics.intersection(_topics(r.item.text)).isNotEmpty)
        r.item,
  ]..sort((a, b) => historical ? a.at.compareTo(b.at) : b.at.compareTo(a.at));
  return [
    ...ordered.take(2),
    if (planning && !historical)
      ..._conflicting(ordered.first, questions, anchors),
    ...ordered.skip(2),
  ];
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
