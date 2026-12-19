import 'memory_retriever.dart';
import 'memory_sync_state.dart';

typedef ProfilePoint = ({String text, List<MemoryFact> sources});
typedef ProfileTopic = ({String title, List<ProfilePoint> points});

/// A view over current, account-bound facts. A sentence is unusable
/// without all the exact server sequences on which it was based.
class PersonalProfile {
  static const version = 1;
  static const maxFacts = 512;
  static const maxPoints = 48;

  static List<ProfileTopic> read(
    String owner,
    Map state,
    Iterable<MemoryFact> live,
  ) {
    final profile = state['personalProfile'];
    final seq = state['syncSequences'];
    if (profile is! Map ||
        profile['version'] != version ||
        profile['head'] != state['syncCursor'].toString() ||
        seq is! Map ||
        state['paused'] == true ||
        (state['syncPending'] as Map?)?.isNotEmpty == true) {
      return const [];
    }
    final facts = <String, MemoryFact>{};
    for (final fact in live) {
      final n = seq[MemorySyncState.item(owner, fact.key)];
      if (n is! int || n <= 0 || n > (state['syncCursor'] as int? ?? 0)) {
        continue;
      }
      if (facts.containsKey('$n')) return const [];
      facts['$n'] = fact;
    }
    final sections = profile['sections'];
    if (sections is! List || sections.length > 12) return const [];
    final result = <ProfileTopic>[];
    final titles = <String>{};
    var count = 0;
    for (final raw in sections) {
      if (raw is! Map) return const [];
      final title = raw['title'], items = raw['items'];
      if (title is! String ||
          !_valid(title, 36) ||
          !titles.add(title) ||
          items is! List ||
          items.isEmpty) {
        return const [];
      }
      count += items.length;
      if (count > maxPoints) return const [];
      final points = <ProfilePoint>[];
      for (final item in items) {
        if (item is! Map) return const [];
        final label = item['text'], refs = item['refs'];
        if (label is! String ||
            !_valid(label, 160) ||
            refs is! List ||
            refs.isEmpty ||
            refs.length > 4 ||
            refs.toSet().length != refs.length) {
          return const [];
        }
        final sources = refs
            .map((r) => facts[r])
            .whereType<MemoryFact>()
            .toList();
        if (sources.length != refs.length) break;
        points.add((text: label, sources: sources));
      }
      // The title itself can disclose a subject whose last citation expired.
      if (points.length == items.length) {
        result.add((title: title, points: points));
      }
    }
    return result;
  }

  static bool _valid(String s, int max) =>
      s.isNotEmpty &&
      s.length <= max &&
      s.trim() == s &&
      !RegExp(r'[\x00-\x1f\x7f\u2028-\u202e\u2066-\u2069]').hasMatch(s);
}
