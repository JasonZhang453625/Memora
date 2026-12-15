import 'memory_evaluator.dart';
import 'memory_retriever.dart';

/// Low-risk repeated choices. A single formatting request is neither a
/// standing instruction nor a fact. Only opaque references and a bounded
/// choice code are retained until there are independent observations.
class MemoryPatterns {
  static const _window = Duration(days: 30);
  static final _choices = <String, ({String key, String text, RegExp match})>{
    'table': (
      key: '回答风格',
      text: '多次要求用表格整理，可在适合比较时优先用表格',
      match: RegExp(
        r'(?:用|以|做成|整理成|列成|输出为|转成)(?:一张|个|一个)?表格|(?:in|as) a table\b',
        caseSensitive: false,
      ),
    ),
    'bullets': (
      key: '回答风格',
      text: '多次要求分点列出，可在适合时用列表',
      match: RegExp(
        r'分点(?:列|说明|讲|回答|说|写|总结)|用列表|(?:in|use) bullet points\b',
        caseSensitive: false,
      ),
    ),
    'short': (
      key: '回答风格',
      text: '多次要求简短回答，可在适合时先说重点',
      match: RegExp(
        r'简短(?:点|些|说|回答|一点)|(?:回答|说|写)(?:得)?简(?:短|洁)(?:点|些|一点)|只说重点|长话短说|keep it brief\b',
        caseSensitive: false,
      ),
    ),
    'example': (
      key: '回答风格',
      text: '多次要求举例，可在解释概念时附一个例子',
      match: RegExp(
        r'举(?:个|一个|两个|例)(?:例子|例|说明|解释|讲解)|用例子(?:讲|说明|解释)|give me an example\b',
        caseSensitive: false,
      ),
    ),
    'unsweetened': (
      key: '饮品甜度',
      text: '多次选择无糖饮品，点饮料时可优先考虑无糖选项',
      match: RegExp(
        r'(?:给我|我要|我想点|帮我点|来)(?:一杯|杯)?(?:无糖|不加糖)(?:的)?(?:奶茶|拿铁|咖啡|茶|饮料)',
      ),
    ),
    'lightSugar': (
      key: '饮品甜度',
      text: '多次选择少糖饮品，点饮料时可优先考虑少糖选项',
      match: RegExp(
        r'(?:给我|我要|我想点|帮我点|来)(?:一杯|杯)?(?:少糖|三分糖)(?:的)?(?:奶茶|拿铁|咖啡|茶|饮料)',
      ),
    ),
  };

  static String? choice(String text) {
    if (!MemoryEvaluator.eligibleSource(text) ||
        MemoryEvaluator.isNote(text) ||
        RegExp(
          r'不(?:要|用|想|需要)|别|无需|偶尔|临时|(?:本|这|仅)(?:次|回|一回|一次)|不用再|代(?:替|人)|仅限|只限|(?:从不|不再)|\b(?:no|not|never|once|this time)\b',
          caseSensitive: false,
        ).hasMatch(text)) {
      return null;
    }
    final codes = _choices.entries.where((e) => e.value.match.hasMatch(text));
    return codes.length == 1 ? codes.single.key : null;
  }

  static Map<String, dynamic> _pending(Map<String, dynamic> state) =>
      Map<String, dynamic>.from(state['patterns'] as Map? ?? const {});

  static void discard(Map<String, dynamic> state, String key) {
    final pending = _pending(state);
    if (pending.remove(key) != null) state['patterns'] = pending;
  }

  /// Repeated updates to one answer and multiple turns in a single thread
  /// can never promote a preference. A conflicting choice starts again.
  static bool observe({
    required Map<String, dynamic> state,
    required Map<String, MemoryFact> facts,
    required String text,
    required String thread,
    required String user,
    required String answer,
    required int at,
    required int now,
  }) {
    if (at <= (state['blockedBefore'] as int? ?? 0) ||
        at > now ||
        now - at > _window.inMilliseconds) {
      return false;
    }
    final code = choice(text);
    if (code == null) return false;
    final key = _choices[code]!.key;
    final existing = facts[key];
    if (existing != null && existing.source != 'pattern') return false;
    final pending = _pending(state);
    final previous = Map<String, dynamic>.from(
      pending[key] as Map? ?? const {},
    );
    final observations = List<Map>.from(previous['refs'] as List? ?? const []);
    if (observations.any(
      (r) => r['answer'] == answer || (r['at'] as int) > at,
    )) {
      return false;
    }
    if (previous['code'] != code) observations.clear();
    observations.removeWhere((r) => r['thread'] == thread);
    observations.add({
      'thread': thread,
      'user': user,
      'answer': answer,
      'at': at,
    });
    observations.sort((a, b) => (b['at'] as int).compareTo(a['at'] as int));
    pending[key] = {'code': code, 'refs': observations.take(3).toList()};
    state['patterns'] = pending;
    return true;
  }

  /// Re-derive the observation from both original messages before use.
  /// Returning to fewer than two independent sources withdraws the belief.
  static bool reconcile({
    required Map<String, dynamic> state,
    required Map<String, MemoryFact> facts,
    required int now,
    required int limit,
    required bool Function(Map evidence, String code) valid,
  }) {
    final pending = _pending(state);
    var changed = false;
    for (final key in pending.keys.toList()) {
      final prior = facts[key];
      if (prior != null && prior.source != 'pattern') {
        pending.remove(key);
        changed = true;
        continue;
      }
      final item = Map<String, dynamic>.from(pending[key] as Map);
      final code = item['code'] as String;
      final spec = _choices[code];
      final evidence = List<Map>.from(item['refs'] as List);
      final refs = evidence
          .where(
            (r) =>
                spec?.key == key &&
                (r['at'] as int) <= now &&
                now - (r['at'] as int) <= _window.inMilliseconds &&
                valid(r, code),
          )
          .toList();
      if (refs.length != evidence.length) {
        if (refs.isEmpty) {
          pending.remove(key);
        } else {
          pending[key] = {'code': code, 'refs': refs};
        }
        changed = true;
      }
      if (refs.map((r) => r['thread']).toSet().length < 2) {
        if (facts.remove(key) != null) changed = true;
        continue;
      }
      if (prior == null && facts.length >= limit) continue;
      final ids = [
        for (final r in refs) ...[r['user'] as String, r['answer'] as String],
      ];
      if (spec == null ||
          prior != null &&
              prior.text == spec.text &&
              prior.support.join(',') == ids.join(',')) {
        continue;
      }
      facts[key] = MemoryFact(
        key,
        spec.text,
        key == '回答风格' ? 'style' : 'preference',
        'pattern',
        refs.first['at'] as int,
        support: ids,
      );
      changed = true;
    }
    if (changed) state['patterns'] = pending;
    return changed;
  }
}
