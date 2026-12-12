import 'dart:convert';

import 'package:uuid/uuid.dart';

import 'folder.dart';
import 'memory_document.dart';
import 'passage.dart';
import 'source_platform.dart';

enum NoteDecision {
  pending,
  applying,
  applied,
  declined,
  stale,
  undoing,
  undone,
}

/// Local-only review state. The model supplies operations, never complete
/// Article records, local paths, callbacks, or the decision.
class NoteProposal {
  final String callId;
  final String editId;
  final Article? before;
  final Article after;
  final String oldFolder;
  final String newFolder;
  final NoteDecision decision;

  const NoteProposal({
    required this.callId,
    required this.editId,
    this.before,
    required this.after,
    required this.oldFolder,
    required this.newFolder,
    this.decision = NoteDecision.pending,
  });

  static const tools = {'read_note', 'list_note_folders', 'propose_note'};
  static const fields = {'text', 'summary', 'original'};
  static const anchors = {'replace', 'insert_before', 'insert_after'};
  static final revisionPattern = RegExp(r'^[a-f0-9]{64}$');

  static void validate(String tool, Map<String, dynamic> args) {
    Never invalid() =>
        throw const FormatException('Invalid note tool arguments');
    bool bounded(Object? s, int max, {bool empty = true}) =>
        s is String && s.length <= max && (empty || s.trim().isNotEmpty);
    void only(Map map, Set<String> keys) {
      if (map.keys.any((key) => !keys.contains(key))) invalid();
    }

    if (tool == 'list_note_folders') {
      if (args.isNotEmpty) invalid();
      return;
    }
    final ref = args['article_ref'];
    if (tool == 'read_note' || args['action'] == 'edit') {
      if (ref is! String ||
          !RegExp(r'^ar_[A-Za-z0-9_-]{22,64}$').hasMatch(ref)) {
        invalid();
      }
    }
    if (tool == 'read_note') {
      only(args, {'field', 'article_ref', 'offset'});
      final offset = args.containsKey('offset') ? args['offset'] : 0;
      if (!{...fields, 'info'}.contains(args['field']) ||
          offset is! int ||
          offset < 0 ||
          offset > 4194304) {
        invalid();
      }
      return;
    }
    only(args, {
      'action',
      'title',
      'link',
      'folder',
      'tags',
      'operations',
      'article_ref',
      'revision',
    });
    if (tool != 'propose_note' || jsonEncode(args).length > 64000) invalid();
    if (args['action'] == 'create') {
      if (args.containsKey('article_ref') ||
          args.containsKey('revision') ||
          !bounded(args['title'], 500, empty: false)) {
        invalid();
      }
    } else if (args['action'] != 'edit' ||
        args['revision'] is! String ||
        !revisionPattern.hasMatch(args['revision'] as String)) {
      invalid();
    }
    if (args.containsKey('title') &&
        !bounded(args['title'], 500, empty: false)) {
      invalid();
    }
    if (args.containsKey('folder') && !bounded(args['folder'], 200)) invalid();
    if (args.containsKey('link')) {
      final link = args['link'];
      if (link is! String || !bounded(link, 2048)) invalid();
      if (link.isNotEmpty) {
        final uri = Uri.tryParse(link);
        if (uri == null ||
            !(link.startsWith('https://') || link.startsWith('http://')) ||
            uri.host.isEmpty ||
            uri.userInfo.isNotEmpty ||
            link.contains(RegExp(r'\s'))) {
          invalid();
        }
      }
    }
    if (args.containsKey('tags')) {
      final tags = args['tags'];
      if (tags is! List ||
          tags.length > 40 ||
          !tags.every((t) => bounded(t, 100, empty: false))) {
        invalid();
      }
    }
    if (!args.containsKey('operations')) return;
    final operations = args['operations'];
    if (operations is! List || operations.isEmpty || operations.length > 12) {
      invalid();
    }
    for (final op in operations) {
      if (op is! Map) invalid();
      only(op, {'type', 'field', 'text', 'old_text'});
      if (!fields.contains(op['field']) ||
          !bounded(op['text'], 32000) ||
          !{'set', 'append', 'prepend', ...anchors}.contains(op['type'])) {
        invalid();
      }
      if (anchors.contains(op['type'])
          ? !bounded(op['old_text'], 8000, empty: false)
          : op.containsKey('old_text')) {
        invalid();
      }
    }
  }

  static String patch(String source, Map op) {
    final text = op['text'] as String;
    final type = op['type'];
    if (type == 'set') return text;
    if (type == 'append') return source + text;
    if (type == 'prepend') return text + source;
    final anchor = op['old_text'] as String;
    final first = source.indexOf(anchor);
    if (first < 0 || source.lastIndexOf(anchor) != first) {
      throw const NoteChangeError('ambiguous_anchor');
    }
    final replacement = switch (type) {
      'replace' => text,
      'insert_before' => text + anchor,
      'insert_after' => anchor + text,
      _ => throw const NoteChangeError('invalid_change'),
    };
    return source.replaceRange(first, first + anchor.length, replacement);
  }

  static String folderName(String? id, List<Folder> folders) =>
      folders.where((f) => f.id == id).firstOrNull?.name ?? '';

  factory NoteProposal.build({
    required String callId,
    required Article? current,
    required Map<String, dynamic> args,
    required List<Folder> folders,
  }) {
    validate('propose_note', args);
    if ((args['action'] == 'create') != (current == null)) {
      throw const NoteChangeError('not_found');
    }
    if (current?.processingStatus == ProcessingStatus.processing ||
        current?.processingStatus == ProcessingStatus.pending) {
      throw const NoteChangeError('busy');
    }
    const uuid = Uuid();
    final base =
        current ??
        Article(
          id: uuid.v4(),
          url: '',
          title: '',
          source: SourcePlatform.local,
        );
    final values = {
      'text': base.notes,
      'original': base.originalText,
      'summary': base.displayMemoryMarkdown,
    };
    for (final op in (args['operations'] as List? ?? const []).cast<Map>()) {
      final field = op['field'] as String;
      values[field] = patch(values[field]!, op);
    }
    var folder = base.folderId;
    if (args.containsKey('folder')) {
      final name = (args['folder'] as String).trim();
      final matches = folders.where((f) => f.name == name);
      if (name.isNotEmpty && matches.length != 1) {
        throw const NoteChangeError('folder_not_found');
      }
      folder = name.isEmpty ? null : matches.single.id;
    }
    final link = args['link'] as String? ?? base.link;
    final changeLink = link != base.link;
    final summarize = changeLink && link.isNotEmpty;
    final summary = values['summary']!;
    final changeSummary = summary != base.displayMemoryMarkdown;
    if (summarize &&
        (changeSummary || base.originalText != values['original'])) {
      throw const NoteChangeError('invalid_change');
    }
    final editId = uuid.v4();
    final next = base.copyWith(
      localEditId: editId,
      title: (args['title'] as String?)?.trim() ?? base.title,
      hasCustomTitle: args.containsKey('title') || base.hasCustomTitle,
      tags: (args['tags'] as List?)
          ?.cast<String>()
          .map((s) => s.trim())
          .toSet()
          .toList(),
      folderId: folder ?? Article.clearValue,
      url: changeLink ? link : base.url,
      source: changeLink
          ? (link.isEmpty ? SourcePlatform.local : SourcePlatform.fromUrl(link))
          : base.source,
      coverImageUrl: changeLink ? Article.clearValue : base.coverImageUrl,
      notes: values['text'],
      originalText: summarize ? '' : values['original'],
      memory: changeSummary
          ? (summary.trim().isEmpty
                ? Article.clearValue
                : MemoryDocument.legacyMarkdown(
                    body: summary,
                    revision: (base.memory?.revision ?? 0) + 1,
                  ))
          : base.memory,
      summary: changeSummary ? Article.clearValue : base.summary,
      summaryFeedback: changeSummary
          ? Article.clearValue
          : base.summaryFeedback,
      processingStatus: summarize
          ? ProcessingStatus.pending
          : base.processingStatus,
      processingError: summarize ? Article.clearValue : base.processingError,
      processingStage: summarize ? Article.clearValue : base.processingStage,
      hostedTaskGeneration: summarize
          ? Article.clearValue
          : base.hostedTaskGeneration,
      regenerateMemory: summarize ? base.hasSummary : base.regenerateMemory,
    );
    final draft = NoteProposal(
      callId: callId,
      editId: editId,
      before: current,
      after: next,
      oldFolder: folderName(base.folderId, folders),
      newFolder: folderName(folder, folders),
    );
    if (draft.changes.isEmpty) {
      throw const NoteChangeError('invalid_change');
    }
    return draft;
  }

  Map<String, (String, String)> get changes {
    final pairs = {
      'title': (before?.title ?? '', after.title),
      'link': (before?.link ?? '', after.link),
      'text': (before?.notes ?? '', after.notes),
      'summary': (
        before?.displayMemoryMarkdown ?? '',
        after.displayMemoryMarkdown,
      ),
      'original': (before?.originalText ?? '', after.originalText),
      'tags': (before?.tags.join(' · ') ?? '', after.tags.join(' · ')),
      'folder': (oldFolder, newFolder),
    };
    return pairs..removeWhere((_, pair) => pair.$1 == pair.$2);
  }

  Map<String, dynamic> encode([NoteDecision? state]) => {
    'call': callId,
    'edit': editId,
    'before': before?.toJson(),
    'after': after.toJson(),
    'oldFolder': oldFolder,
    'newFolder': newFolder,
    'state': (state ?? decision).name,
  };

  factory NoteProposal.decode(Map<String, dynamic> data) => NoteProposal(
    callId: data['call'],
    editId: data['edit'],
    oldFolder: data['oldFolder'],
    newFolder: data['newFolder'],
    before: data['before'] == null ? null : Article.fromJson(data['before']),
    after: Article.fromJson(data['after']).copyWith(localEditId: data['edit']),
    decision: NoteDecision.values.byName(data['state']),
  );
}

class NoteChangeError implements Exception {
  final String code;
  const NoteChangeError(this.code);
}
