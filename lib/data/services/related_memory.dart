import '../models/passage.dart';
import '../models/source_platform.dart';

/// Only saved web material participates. Neither chat nor note text is read.
typedef RelatedMemory = ({String recentId, String favoriteId});

final _sensitive = RegExp(
  r'病|诊|药|疗|健康|性取向|怀孕|抑郁|焦虑|心理|情绪|自杀|宗教|政治|家暴|感情|分手|'
  r'电话|住址|密码|账号|身份证|邮箱|财务|贷款|银行|工资|债务|转账|促销|限时|特价|现价|报价|折扣|'
  r'medical|health|illness|anxiety|depress|pregnan|therapy|medication|account|'
  r'disease|suicid|password|bank|phone|salary|discount|[0-9]{7}|@',
  caseSensitive: false,
);

Set<String> _topics(Article article) => article.tags
    .map((tag) => tag.trim().toLowerCase())
    .where((tag) => tag.length >= 3 && tag.length <= 30)
    .toSet();

bool _eligible(Article article) =>
    article.source != SourcePlatform.local &&
    article.hasSourceLink &&
    !article.isLocalAttachment &&
    article.summaryFeedback != -1 &&
    article.processingStatus == ProcessingStatus.completed &&
    article.hasPublishedMemory &&
    !_sensitive.hasMatch(
      [article.title, ...article.tags, article.retrievalText].join(' '),
    );

/// Check dates and tag overlap before reading potentially long favorites.
RelatedMemory? relatedMemory(Iterable<Article> articles, DateTime now) {
  final recent = <Article>[];
  final cutoff = now.subtract(const Duration(hours: 48));
  for (final article in articles) {
    if (!article.createdAt.isBefore(cutoff) &&
        !article.createdAt.isAfter(now) &&
        article.tags.length >= 2) {
      recent.add(article);
    }
  }
  if (recent.isEmpty) return null;
  final topics = recent.expand(_topics).toSet();
  if (topics.length < 2) return null;
  final favorites = <String, List<Article>>{};
  final oldest = now.subtract(const Duration(days: 365));
  final newest = now.subtract(const Duration(days: 28));
  for (final old in articles) {
    if (!old.isFavorite ||
        old.createdAt.isBefore(oldest) ||
        old.createdAt.isAfter(newest)) {
      continue;
    }
    final overlap = _topics(old)..retainAll(topics);
    if (overlap.length < 2) continue;
    for (final tag in overlap) {
      (favorites[tag] ??= []).add(old);
    }
  }
  if (favorites.isEmpty) return null;

  int newestFirst(Article a, Article b) {
    final order = b.createdAt.compareTo(a.createdAt);
    return order == 0 ? a.id.compareTo(b.id) : order;
  }

  for (final fresh in recent..sort(newestFirst)) {
    final tags = _topics(fresh);
    if (tags.length < 2 || !_eligible(fresh)) continue;
    final matches = <Article, Set<String>>{};
    for (final tag in tags) {
      for (final old in favorites[tag] ?? const <Article>[]) {
        (matches[old] ??= {}).add(tag);
      }
    }
    final content = '${fresh.title} ${fresh.retrievalText}'.toLowerCase();
    final candidates =
        matches.entries.where((e) => e.value.length >= 2).toList()
          ..sort((a, b) => newestFirst(a.key, b.key));
    for (final entry in candidates) {
      final old = entry.key;
      final shared = entry.value;
      if (old.id == fresh.id ||
          old.url == fresh.url ||
          old.title.trim() == fresh.title.trim() ||
          !shared.any(content.contains) ||
          !_eligible(old) ||
          old.retrievalText.trim() == fresh.retrievalText.trim()) {
        continue;
      }
      final text = '${old.title} ${old.retrievalText}'.toLowerCase();
      if (shared.any(text.contains)) {
        return (recentId: fresh.id, favoriteId: old.id);
      }
    }
  }
  return null;
}
