import 'dart:convert';

import '../models/chat_message_record.dart';
import '../models/passage.dart';
import '../repositories/chat_repository.dart';
import 'rag_context_builder.dart';
import 'recall_policy.dart';

/// No second store. Resolve the original user message through its successful
/// assistant attempt. On edit the new attempt dates the newly learned text.
typedef RecallStatement = ({
  String answerId,
  String runId,
  String questionId,
  String text,
  DateTime at,
  RecallKind kind,
});

class RecallScope {
  final String userId;
  final String deviceId;
  final String threadId;
  final String? epoch;

  const RecallScope({
    required this.userId,
    required this.deviceId,
    required this.threadId,
    required this.epoch,
  });

  bool owns(ChatMessageRecord answer) =>
      answer.aiRunOwnerUserId == userId &&
      answer.aiRunOwnerDeviceId == deviceId;

  bool includes(ChatMessageRecord answer) {
    if (answer.threadId != threadId ||
        (answer.aiRunOwnerUserId != null &&
            answer.aiRunOwnerUserId != userId) ||
        (answer.aiRunOwnerDeviceId != null &&
            answer.aiRunOwnerDeviceId != deviceId)) {
      return false;
    }
    final recall = answer.recall;
    return recall == null ||
        (owns(answer) && (recall.epoch == null || recall.epoch == epoch));
  }

  RecallStatement? _resolve(
    ChatRepository repo,
    ChatMessageRecord answer,
    DateTime now, {
    bool forWithdrawal = false,
  }) {
    final origin = answer.recall;
    final questionId = origin?.questionId;
    if (epoch == null ||
        origin?.epoch != epoch ||
        questionId == null ||
        (!forWithdrawal && answer.threadId == threadId) ||
        answer.role != ChatMessageRole.assistant ||
        !owns(answer) ||
        !answer.usesDeviceClientTools ||
        answer.aiRunProtocolVersion != 4 ||
        (answer.aiRunKnowledgeMode != 'hybrid' &&
            answer.aiRunKnowledgeMode != 'only') ||
        answer.aiRunId?.trim().isNotEmpty != true ||
        answer.aiRunRequestKey?.trim().isNotEmpty != true ||
        answer.status != ChatMessageStatus.completed ||
        answer.content.trim().isEmpty ||
        answer.feedback == -1 ||
        answer.errorCode != null ||
        answer.isNoResult ||
        answer.webUrls.isNotEmpty ||
        answer.createdAt.isAfter(now) ||
        answer.toolEvents.any(
          (event) =>
              event.contains('note') ||
              event.contains('web_search') ||
              event.contains('read_url'),
        )) {
      return null;
    }
    final user = repo.getMessage(questionId);
    if (user == null ||
        user.threadId != answer.threadId ||
        user.role != ChatMessageRole.user ||
        user.status != ChatMessageStatus.completed ||
        user.createdAt.isAfter(answer.createdAt) ||
        user.attachments.isNotEmpty ||
        user.attachmentIdsForCleanup.isNotEmpty ||
        user.attachmentContext != null ||
        user.content != answer.query) {
      return null;
    }
    final kind = legacyStatementKind(user.content);
    if (kind == null) return null;
    return (
      answerId: answer.id,
      runId: answer.aiRunId!,
      questionId: questionId,
      text: user.content,
      at: answer.createdAt,
      kind: kind,
    );
  }

  List<RecallStatement> statements(
    ChatRepository repo,
    DateTime now, {
    bool forWithdrawal = false,
  }) {
    if (epoch == null || repo is! ClientToolChatRepository) return const [];
    final result = <RecallStatement>[];
    final seen = <String>{};
    final duplicates = <String>{};
    for (final answer in (repo as ClientToolChatRepository).visibleMessages) {
      if (answer.recall?.epoch != epoch) continue;
      final item = _resolve(repo, answer, now, forWithdrawal: forWithdrawal);
      if (item == null) continue;
      for (final id in [item.runId, item.questionId, answer.aiRunRequestKey!]) {
        if (!seen.add(id)) duplicates.add(id);
      }
      result.add(item);
    }
    if (duplicates.isNotEmpty) {
      result.removeWhere(
        (item) =>
            duplicates.contains(item.runId) ||
            duplicates.contains(item.questionId) ||
            duplicates.contains(
              repo.getMessage(item.answerId)?.aiRunRequestKey,
            ),
      );
    }
    result.sort((a, b) => b.at.compareTo(a.at));
    return result;
  }

  bool stillValid(ChatRepository repo, RecallStatement item, DateTime now) {
    final answer = repo.getMessage(item.answerId);
    return answer != null && _resolve(repo, answer, now) == item;
  }

  /// A device request can outlive the originating screen and process.
  /// Resolve its dependencies once. Subsequent transport checks use the
  /// original message IDs and do not scan the entire chat history on each IO.
  PersonalContext? restore(
    ChatRecall recall,
    ChatRepository repo,
    Iterable<Article> articles,
    DateTime now,
  ) {
    if (recall.epoch != epoch || recall.sources.isEmpty) return null;
    final remaining = recall.sources.toSet();
    final articleId = recall.lookupArticleId;
    Article? article;
    if (articleId != null) {
      article = articles.where((a) => a.id == articleId).singleOrNull;
      if (article == null || !remaining.remove(articleRevision(article))) {
        return null;
      }
    }
    final history = <Article>[];
    for (final id in recall.historyArticleIds) {
      final other = articles.where((a) => a.id == id).singleOrNull;
      if (other == null || !remaining.remove(articleRevision(other))) {
        return null;
      }
      history.add(other);
    }
    final items = remaining.isEmpty
        ? const <RecallStatement>[]
        : statements(repo, now).where((item) => remaining.contains(item.runId));
    final restored = PersonalContext.build(
      now: now,
      candidates: items,
      history: history,
      article: article,
    );
    if (restored == null || restored.sources.length != recall.sources.length) {
      return null;
    }
    return restored;
  }
}

String _day(DateTime time) => time.toLocal().toIso8601String().substring(0, 10);

/// Keep local source identifiers out of the request. The server asks the
/// creating device for one revision before it can cite a saved article.
class PersonalContext {
  final List<RecallStatement> statements;
  final String? articleId;
  final Map<String, String>? lookup;
  final Map<String, dynamic> evidence;

  // Only the primary lookup goes on the wire. The other revisions guard
  // replay of the previous turn and never become new model citations.
  final Map<String, String> historyRevisions;

  PersonalContext._(
    this.statements,
    this.articleId,
    this.lookup,
    this.evidence,
    this.historyRevisions,
  );

  List<String> get sources => [
    for (final item in statements) item.runId,
    if (lookup != null) lookup!['revision']!,
    ...historyRevisions.values,
  ];

  static PersonalContext? build({
    required DateTime now,
    required Iterable<RecallStatement> candidates,
    Article? article,
    Iterable<Article> history = const [],
  }) {
    final lookup = article == null
        ? null
        : {
            'title': article.title.trim(),
            'at': _day(article.createdAt),
            'revision': articleRevision(article),
          };
    final selected = <RecallStatement>[];
    final rows = <Map<String, String>>[];
    final evidence = <String, dynamic>{
      'version': 1,
      'as_of': _day(now),
      'statements': rows,
      'lookup': ?lookup,
    };
    for (final item in candidates) {
      if (selected.length == 4) break;
      if (selected.contains(item) || item.at.isAfter(now)) continue;
      rows.add({
        'at': _day(item.at),
        'kind': item.kind.name,
        'text': item.text,
      });
      if (RagContextBuilder.estimateTokens(jsonEncode(rows)) > 398 ||
          RagContextBuilder.estimateTokens(jsonEncode(evidence)) > 512) {
        rows.removeLast();
        continue;
      }
      selected.add(item);
    }
    if (rows.isEmpty && lookup == null) return null;
    return PersonalContext._(selected, article?.id, lookup, evidence, {
      for (final other in history) other.id: articleRevision(other),
    });
  }

  bool isCurrent(
    RecallScope scope,
    ChatRepository repo,
    Iterable<Article> articles,
    DateTime now,
  ) {
    if (!statements.every((item) => scope.stillValid(repo, item, now))) {
      return false;
    }
    for (final entry in historyRevisions.entries) {
      final other = articles.where((a) => a.id == entry.key).singleOrNull;
      if (other == null ||
          !allowsRecallEvidence(other, now) ||
          entry.value != articleRevision(other)) {
        return false;
      }
    }
    final cue = lookup;
    return cue == null ||
        resolveRecallArticle(articles, cue['title']!, cue['revision']!, now) !=
            null;
  }
}
