import 'package:flutter/widgets.dart' show StringCharacters;

/// UTF-16 offsets align with String.substring. The boundaries are grapheme
/// boundaries, including when one side contains an emoji or combining mark.
typedef NoteRange = ({int start, int end});
typedef NoteDifference = ({NoteRange before, NoteRange after});

/// Match corresponding lines for independent edits in the same field. Bound
/// the work for very long documents or large rewrites. A single replacement
/// is always a lossless fallback, including for insertions and deletions.
List<NoteDifference> noteDifferences(
  String before,
  String after, {
  bool metadata = false,
}) {
  if (before == after) return const [];
  if (metadata) {
    return [
      (
        before: (start: 0, end: before.length),
        after: (start: 0, end: after.length),
      ),
    ];
  }
  final whole = _trimCommon(before, after, 0, 0);
  final old = before.substring(whole.before.start, whole.before.end);
  final updated = after.substring(whole.after.start, whole.after.end);
  if (!old.contains('\n') ||
      !updated.contains('\n') ||
      old.length + updated.length > 256 * 1024) {
    return [whole];
  }
  final left = old.split('\n');
  final right = updated.split('\n');
  if (left.length != right.length || left.length > 4096) return [whole];
  final edits = <NoteDifference>[];
  var a = whole.before.start;
  var b = whole.after.start;
  for (var i = 0; i < left.length; i++) {
    if (left[i] != right[i]) {
      if (edits.length == 48) return [whole];
      edits.add(_trimCommon(left[i], right[i], a, b));
    }
    a += left[i].length + 1;
    b += right[i].length + 1;
  }
  return edits;
}

NoteDifference _trimCommon(
  String before,
  String after,
  int oldStart,
  int newStart,
) {
  final a = before.characters;
  final b = after.characters;
  final left = a.iterator;
  final right = b.iterator;
  var start = 0;
  while (left.moveNext() && right.moveNext() && left.current == right.current) {
    start += left.current.length;
  }
  final endA = a.iteratorAtEnd;
  final endB = b.iteratorAtEnd;
  var tail = 0;
  while (endA.moveBack() &&
      endB.moveBack() &&
      endA.current == endB.current &&
      tail + start + endA.current.length <= before.length &&
      tail + start + endA.current.length <= after.length) {
    tail += endA.current.length;
  }
  return (
    before: (start: oldStart + start, end: oldStart + before.length - tail),
    after: (start: newStart + start, end: newStart + after.length - tail),
  );
}
