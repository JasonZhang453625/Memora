import 'dart:math' as math;

import 'device_embedding_service.dart';
import 'memory_evaluator.dart';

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
      key == MemoryEvaluator.name || key == MemoryEvaluator.alias;
  bool expired(int now) =>
      !explicit &&
      now - at >
          Duration(
            days: kind == 'goal' || source == 'pattern' ? 30 : 180,
          ).inMilliseconds;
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
  static final profileQuestion = RegExp(
    r'你还记得|我(?:最|平时|通常|一般|目前|现在)?(?:的|喜欢|爱吃|讨厌|偏好|平时|习惯|住|在哪|准备|正在|打算|之前|叫什么|喝|点|吃|是做|做什么工作)|关于我|适合我|根据我|帮我规划|我的目标|我的计划|what (?:do i|is my)|where do i|my (?:favorite|preference|goal)',
    caseSensitive: false,
  );
  static final greeting = RegExp(
    r'^(?:你好|嗨|早上好|晚上好|hi|hello)[!！。,.， ]*$',
    caseSensitive: false,
  );
  static final contextual = RegExp(
    r'推荐|适合|建议|规划|计划|怎么选|选什么|吃什么|喝什么|学什么|复习|练习|偏好|口味|习惯|安排|之前|还记得|根据我|\b(recommend|plan|prefer|suggest)\b',
    caseSensitive: false,
  );
  static final _personalPreference = RegExp(
    r'(?:我(?:一般|平时|最)?(?:喜欢什么|喜欢哪些|有什么偏好|偏好什么|爱好是什么)|我的(?:爱好|偏好|兴趣)(?:是什么|有哪些)?|what do i like)(?:吗|呢|呀|啊)?[？?。!！ ]*$',
    caseSensitive: false,
  );
  static final _goals = RegExp(
    r'我的(?:目标|计划|项目)|我(?:最近|之前)?(?:计划|正在|想学|在做|打算)|我的进度|安排|规划|复习|备考|my (?:goal|project)',
    caseSensitive: false,
  );
  static final _domains = <RegExp>[
    RegExp(
      r'吃|喝|餐|口味|食品|食物|菜|辣|素食|咖啡|拿铁|甜度|糖分|牛奶|茶|饮品|饮料|饮食|零食|早餐|午饭|晚饭|美食|点单|food|drink|coffee',
      caseSensitive: false,
    ),
    RegExp(r'职业|工作岗位|做什么工作|行业|从事|工作内容|job|profession', caseSensitive: false),
    RegExp(r'作息|时间安排|早起|睡觉|起床|几点|工作日|周末|通勤'),
    RegExp(
      r'配色|颜色|色系|色彩|壁纸|色调|[红黄蓝紫绿橙白黑灰粉棕]色|colour|color',
      caseSensitive: false,
    ),
    RegExp(r'书单|读书|阅读|小说|书籍|读什么|文学|图书'),
    RegExp(r'学习|考试|备考|考研|复习|专业|课程|练习|学什么'),
    RegExp(r'跑步|健身|运动|锻炼|游泳|骑行|球类|训练'),
    RegExp(r'旅行|出行|出游|旅游|行程|旅行地|目的地'),
    RegExp(r'编程|代码|开发|项目|技术栈|框架|软件|coding|code', caseSensitive: false),
    RegExp(
      r'城市(?!规划|建设|管理|发展|设计)|住在|住哪|居住地|居住|本地附近|我所在|我家在哪|where do i live',
      caseSensitive: false,
    ),
    RegExp(r'宠物|猫|狗|毛孩子|小狗|小猫'),
  ];
  static Set<String> _terms(String text) {
    final s = text.toLowerCase().replaceAll(
      RegExp(r'记住|记得|请问|我|的|什么|之前|喜欢|最|是|吗|你|一下|[，。？！、 ]'),
      '',
    );
    return {
      for (final m in RegExp(
        r'[a-z0-9]+|(?=([\u3400-\u9fff]{2}))',
      ).allMatches(s))
        m[1] ?? m[0]!,
    };
  }

  static List<MemoryFact> rank(String q, Iterable<MemoryFact> facts) {
    final id = identity.hasMatch(q);
    final onlyName = RegExp(
      r'名字|姓名|我叫(?:什么|啥)|my name',
      caseSensitive: false,
    ).hasMatch(q);
    final onlyAlias = RegExp(
      r'怎么称呼我|昵称|你叫我|称呼|call me',
      caseSensitive: false,
    ).hasMatch(q);
    final hello = greeting.hasMatch(q);
    final terms = _terms(q);
    final ranked = <MemoryFact, int>{};
    for (final fact in facts) {
      if (fact.identity) {
        if (onlyName && !onlyAlias && fact.key == MemoryEvaluator.alias) {
          continue;
        }
        if (onlyAlias &&
            !onlyName &&
            fact.key == MemoryEvaluator.name &&
            facts.any((f) => f.key == MemoryEvaluator.alias)) {
          continue;
        }
        if (id || hello) {
          ranked[fact] = fact.key == MemoryEvaluator.alias ? 102 : 101;
        }
        continue;
      }
      if (hello) continue;
      if (fact.kind == 'style' &&
          (RegExp(
                r'只(?:返回|输出)|严格按照|原样|翻译|不要参考|这次|此次|不(?:要|用)|(?:请|用|按).{0,5}(?:列表|表格|长文|短文|分点|详细|简洁|简短|英文|中文)',
              ).hasMatch(q) ||
              (fact.source == 'pattern' &&
                  !RegExp(
                    r'比较|区别|总结|整理|对比|归纳|解释|介绍|分析|讲解|回答风格|回答方式|格式|怎么回答|讲一下|方案|compare|summari[sz]e|explain',
                    caseSensitive: false,
                  ).hasMatch(q)))) {
        continue;
      }
      if (fact.source == 'pattern' &&
          fact.kind == 'preference' &&
          !RegExp(r'饮品|饮料|喝|奶茶|咖啡|拿铁|甜度|糖|点单').hasMatch(q)) {
        continue;
      }
      final line = fact.line;
      final hits = _terms(line).intersection(terms).length;
      final exact =
          q.toLowerCase().contains(fact.key) ||
          (fact.text.length >= 2 && q.contains(fact.text));
      final topical = _domains.any((d) => d.hasMatch(q) && d.hasMatch(line));
      final preference =
          fact.kind == 'preference' && _personalPreference.hasMatch(q);
      final goal = fact.kind == 'goal' && _goals.hasMatch(q);
      final style = fact.kind == 'style';
      if (exact ||
          hits > 0 ||
          (topical &&
              (contextual.hasMatch(q) || profileQuestion.hasMatch(q))) ||
          preference ||
          goal ||
          style) {
        ranked[fact] =
            (exact ? 60 : 0) +
            math.min<int>(hits * 8, 40) +
            (topical ? 20 : 0) +
            (style ? 15 : 0) +
            (goal || preference ? 10 : 0) +
            (fact.explicit ? 5 : 0);
      }
    }
    return ranked.keys.toList()..sort((a, b) {
      final byScore = ranked[b]!.compareTo(ranked[a]!);
      return byScore != 0 ? byScore : b.at.compareTo(a.at);
    });
  }

  static String excerpt(Iterable<MemoryFact> matches) {
    final rows = <String>[];
    var length = 0;
    for (final fact in matches.take(4)) {
      final row = fact.evidence;
      if (length + row.length > 720) break;
      rows.add(row);
      length += row.length + 1;
    }
    return rows.join('\n');
  }

  /// Only a user-specific question with no lexical hit can trigger this path.
  /// The closed service type prevents a remote embedding fallback.
  static Future<String> semantic(
    String question,
    Iterable<MemoryFact> facts,
    DeviceEmbeddingService embedding,
  ) async {
    if (!embedding.isConfigured) return '';
    final candidates =
        facts
            .where(
              (v) => !v.identity && v.kind != 'style' && v.source != 'pattern',
            )
            .toList()
          ..sort((a, b) => b.at.compareTo(a.at));
    if (candidates.isEmpty) return '';
    final elapsed = Stopwatch()..start();
    final query = (await embedding.embed(question))?.vector;
    if (query == null) return '';
    double best = 0.64;
    MemoryFact? match;
    for (final fact in candidates.take(8)) {
      if (elapsed.elapsedMilliseconds > 1200) break;
      final v = (await embedding.embed(fact.line))?.vector;
      if (v == null) continue;
      double xy = 0, xx = 0, yy = 0;
      for (var i = 0; i < v.length; i++) {
        xy += v[i] * query[i];
        xx += v[i] * v[i];
        yy += query[i] * query[i];
      }
      final score = xy / math.sqrt(xx * yy);
      if (score > best) {
        best = score;
        match = fact;
      }
    }
    return match?.evidence ?? '';
  }
}
