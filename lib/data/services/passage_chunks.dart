import 'dart:typed_data';

import '../models/memory_document.dart';
import '../models/passage.dart';

/// UTF-16 offsets, without another copy of the article in Hive.
class PassageSpan {
  final bool original;
  final int start;
  final int end;
  final String label;

  const PassageSpan(this.original, this.start, this.end, [this.label = '']);

  List<Object> encode() => [original, start, end, label];
  factory PassageSpan.decode(List values) => PassageSpan(
    values[0] as bool,
    values[1] as int,
    values[2] as int,
    values[3] as String,
  );

  String excerpt(PassageSource source, {int padding = 0}) {
    final text = original ? source.original : source.published;
    if (start < 0 || end <= start || end > text.length) return '';
    var left = (start - padding).clamp(0, start);
    var right = (end + padding).clamp(end, text.length);
    if (left > 0 && _lowSurrogate(text.codeUnitAt(left))) left--;
    if (right < text.length && _lowSurrogate(text.codeUnitAt(right))) right++;
    return text.substring(left, right).trim();
  }

  String key(String fingerprint) =>
      [fingerprint, original, start, end].join('/');

  bool overlaps(PassageSpan other) =>
      original == other.original && start < other.end && end > other.start;
}

bool _lowSurrogate(int c) => c >= 0xdc00 && c <= 0xdfff;

class IndexedPassage {
  final PassageSpan span;
  final Float32List vector;
  const IndexedPassage(this.span, this.vector);

  List<Object> encode() => [span.encode(), Uint8List.sublistView(vector)];

  factory IndexedPassage.decode(List values) {
    // Hive can return a byte view with an unaligned offset.
    final bytes = Uint8List.fromList(values[1] as Uint8List);
    return IndexedPassage(
      PassageSpan.decode(values[0] as List),
      Float32List.view(bytes.buffer),
    );
  }
}

/// Only published material and persisted source text. Never read Article.notes.
class PassageSource {
  final String published;
  final String original;
  final List<PassageSpan> sections;
  const PassageSource(this.published, this.original, this.sections);

  factory PassageSource.fromArticle(Article article) {
    final memory = article.memory;
    final sections = <PassageSpan>[];
    final buffer = StringBuffer();
    if (memory != null && memory.kind == MemoryKind.aiMemory) {
      for (final part in memory.retrievalSections) {
        if (buffer.isNotEmpty) buffer.writeln();
        final start = buffer.length;
        buffer.write(part.text);
        sections.add(PassageSpan(false, start, buffer.length, part.label));
      }
    }
    final text = buffer.isEmpty ? article.retrievalText : buffer.toString();
    return PassageSource(
      text,
      article.originalText == text ? '' : article.originalText,
      sections,
    );
  }

  // Include section boundaries even when joined text is identical.
  String get fingerprint => [
    'v1',
    published.length,
    published.hashCode,
    original.length,
    original.hashCode,
    for (final s in sections) s.end.toString() + s.label,
  ].join('/');

  Iterable<PassageSpan> split() sync* {
    if (sections.isNotEmpty) {
      for (final s in sections) {
        yield* _split(published, s);
      }
    } else if (published.length > _maximum &&
        published.runes.take(_maximum + 1).length > _maximum) {
      // Short plain text already has a full-coverage parent embedding.
      yield* _split(published, PassageSpan(false, 0, published.length));
    }
    if (original.isNotEmpty) {
      yield* _split(original, PassageSpan(true, 0, original.length, '原文'));
    }
  }
}

// Conservative WordPiece budget. Count Unicode scalars, never UTF-16 halves.
const _maximum = 384;
const _minimum = 256;
const _overlap = 56;
final _heading = RegExp(r'[ \t]*(?:#{1,6}\s|第[一二三四五六七八九十百千零〇\d]+[章节篇部])');
final _sentence = RegExp(r'[。！？!?；;]|\.(?=\s)');

Iterable<PassageSpan> _split(String text, PassageSpan section) sync* {
  var start = section.start;
  final offsets = Uint32List(_maximum + 1);
  while (start < section.end) {
    offsets[0] = start;
    var count = 0;
    var cursor = start;
    while (cursor < section.end && count < _maximum) {
      cursor++;
      if (cursor < section.end && _lowSurrogate(text.codeUnitAt(cursor))) {
        cursor++;
      }
      offsets[++count] = cursor;
    }
    var cut = count;
    var hardBoundary = false;
    if (cursor < section.end) {
      var priority = 0;
      for (var i = count; i >= _minimum; i--) {
        final pos = offsets[i];
        final prev = text.codeUnitAt(pos - 1);
        if (prev == 12 ||
            (prev == 10 && _heading.matchAsPrefix(text, pos) != null)) {
          cut = i;
          hardBoundary = true;
          break;
        }
        final rank = prev == 10
            ? (text.codeUnitAt(pos - 2) == 10 ? 3 : 2)
            : (_sentence.matchAsPrefix(text, pos - 1) != null ? 1 : 0);
        if (rank > priority) {
          cut = i;
          priority = rank;
        }
      }
    }
    final end = offsets[cut];
    if (text.substring(start, end).trim().isNotEmpty) {
      yield PassageSpan(section.original, start, end, section.label);
    }
    if (end == section.end) break;
    start = hardBoundary ? end : offsets[cut - _overlap];
  }
}
