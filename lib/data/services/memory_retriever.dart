import 'memory_commands.dart';

class MemoryFact {
  final String key;
  final String text;
  final String kind;
  final String source;
  final int at;
  final String? origin;
  final String? digest;
  final String? questionId;
  final List<String> support;
  const MemoryFact(
    this.key,
    this.text,
    this.kind,
    this.source,
    this.at, {
    this.origin,
    this.digest,
    this.questionId,
    this.support = const [],
  });

  factory MemoryFact.fromMap(String key, Map data) => MemoryFact(
    key,
    data['text'] as String,
    data['kind'] as String,
    data['source'] as String,
    data['at'] as int,
    origin: data['origin'] as String?,
    digest: data['digest'] as String?,
    questionId: data['questionId'] as String?,
    support: List<String>.from(data['support'] as List? ?? const []),
  );
  Map<String, dynamic> toMap() => {
    'text': text,
    'kind': kind,
    'source': source,
    'at': at,
    'origin': ?origin,
    'digest': ?digest,
    'questionId': ?questionId,
    if (support.isNotEmpty) 'support': support,
  };
  bool get explicit => source == 'explicit';
  bool get identity =>
      key == MemoryCommands.name || key == MemoryCommands.alias;
  int? get expiresAt => explicit
      ? null
      : at +
            Duration(
              days: source == 'pattern' && kind == 'preference' ? 42 : 180,
            ).inMilliseconds +
            1;
  bool expired(int now) => !explicit && now >= expiresAt!;
  String get line {
    if (text.toLowerCase() == key ||
        text.toLowerCase().contains(key) ||
        (kind == 'preference' &&
            key.startsWith('偏好') &&
            text.startsWith('我')) ||
        (kind == 'goal' && key.startsWith('目标') && text.startsWith('我'))) {
      return text;
    }
    return '$key：$text';
  }

  // Keep timestamps for freshness and ordering only. Never serialize the
  // storage date into a chat response or model-visible memory.
  String get evidence => source == 'pattern' ? '$line（多次选择）' : line;
}

/// Cap disclosure before a device receipt is built. Identity, style and
/// subject-specific recall are separate so a greeting cannot dump a profile.
class MemoryRetriever {
  static final identity = RegExp(
    r'我叫(?:什么|啥)|我的?(?:姓名|名字|称呼|昵称)|怎么称呼我|你叫我什么|我是谁|你(?:还)?记得我吗|my name|who am i|what .*call me',
    caseSensitive: false,
  );
  static final residenceQuestion = RegExp(
    r'^(?:(?:你还记得|你知道|请问|告诉我|你记得)[，, ]*)?我(?:现在|目前|平时)?(?:住在?(?:哪(?:里|儿|个城市|座城市)?|什么地方|什么城市)|的?(?:居住地|常住城市|居住城市|常住地|城市)(?:是什么|在哪|是哪(?:里|儿|个城市|座城市)?)?|居住在哪(?:里|儿|个城市)?)(?:吗|呀|啊|呢)?$|^where do i (?:currently )?live$',
    caseSensitive: false,
  );

  // Exact field lookups are a read operation on an older peer, not a guess
  // about whether a user is disclosing a fact.
  static String? identityKey(String question, Map<String, MemoryFact> facts) {
    if (!identity.hasMatch(question)) return null;
    final alias = RegExp(
      r'称呼|昵称|叫我|call me',
      caseSensitive: false,
    ).hasMatch(question);
    return alias && facts.containsKey(MemoryCommands.alias)
        ? MemoryCommands.alias
        : MemoryCommands.name;
  }

  /// Called only after the hosted model requested a compatibility tool.
  /// Return a single strongly matching item. Never personalize by a topic
  /// dictionary, infer preferences, or return identity from fuzzy matches.
  static String literal(String question, Iterable<MemoryFact> rows) {
    final query = question.toLowerCase();
    final matches = rows.where(
      (row) =>
          !row.identity &&
          row.kind != 'style' &&
          row.source != 'pattern' &&
          row.key.length >= 2 &&
          query.contains(row.key),
    );
    return matches.length == 1 ? matches.single.evidence : '';
  }
}
