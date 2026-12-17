import 'dart:convert';
import 'package:cryptography/cryptography.dart';

import '../models/folder.dart';
import '../models/passage.dart';
import 'agent_client_tool_store.dart';
import 'rag_context_builder.dart';

class NoteListing {
  static final _cursor = RegExp(r'^[1-9]\d{0,8}_[a-f0-9]{32}$');
  static const _types = {'note', 'web', 'file'};
  static const _times = {'created_at', 'updated_at'};
  static final _date = RegExp(
    r'^\d{4}-\d\d-\d\dT\d\d:\d\d(:\d\d(\.\d{1,6})?)?(Z|[+-]\d\d:\d\d)$',
  );
  static bool _validDate(Object? v) =>
      v is String &&
      _date.hasMatch(v) &&
      DateTime.tryParse(v) != null &&
      DateTime.tryParse(
            '${v.substring(0, 10)}T00:00:00Z',
          )?.toIso8601String().startsWith(v.substring(0, 10)) ==
          true;
  static bool _text(Object? v, int n) =>
      v is String && v.trim().isNotEmpty && v.length <= n;
  static Never _invalid() =>
      throw const FormatException('Invalid note listing');

  static void validate(Map<String, dynamic> args) {
    for (final e in args.entries) {
      final v = e.value;
      final valid = switch (e.key) {
        'type' => v == 'all' || _types.contains(v),
        'sort_by' || 'time_field' => _times.contains(v),
        'order' => v == 'asc' || v == 'desc',
        'start_time' || 'end_time' => _validDate(v),
        'limit' => v is int && v >= 1 && v <= 20,
        'previous' => v is bool && (!v || args.length == 1),
        'cursor' => v is String && _cursor.hasMatch(v),
        'folder' => v == '' || _text(v, 256),
        'query' => _text(v, 500),
        'tags' =>
          v is List &&
              v.isNotEmpty &&
              v.length <= 20 &&
              v.every((t) => _text(t, 100)),
        _ => false,
      };
      if (!valid) _invalid();
    }
    if (args['start_time'] != null &&
        args['end_time'] != null &&
        !DateTime.parse(
          args['start_time'],
        ).isBefore(DateTime.parse(args['end_time']))) {
      _invalid();
    }
  }

  static void validateResult(Map<String, dynamic> page) {
    final more = page['truncated'];
    if (page['schemaVersion'] != 1 ||
        more is! bool ||
        utf8.encode(jsonEncode(page)).length > 24576) {
      _invalid();
    }
    if (page['status'] != 'ok') {
      if (more ||
          page.length != 3 ||
          !{
            'denied',
            'stale_cursor',
            'ambiguous_folder',
            'not_found',
          }.contains(page['status'])) {
        _invalid();
      }
      return;
    }
    final rows = page['results'];
    final total = page['total'];
    final cursor = page['cursor'];
    if (page.length != (more ? 6 : 5) ||
        rows is! List ||
        rows.length > 20 ||
        total is! int ||
        total < rows.length ||
        total > 0 && rows.isEmpty ||
        more &&
            (total <= rows.length ||
                cursor is! String ||
                !_cursor.hasMatch(cursor))) {
      _invalid();
    }
    final refs = <String>{};
    for (final row in rows) {
      if (row is! Map ||
          row.length != 5 ||
          row['article_ref'] is! String ||
          !AgentClientToolStore.articleRefPattern.hasMatch(
            row['article_ref'],
          ) ||
          !refs.add(row['article_ref']) ||
          !_text(row['title'], 320) ||
          !_types.contains(row['type']) ||
          !_validDate(row['created_at']) ||
          !_validDate(row['updated_at'])) {
        _invalid();
      }
    }
  }

  static String _type(Article a) => a.hasSourceLink
      ? 'web'
      : a.isLocalAttachment
      ? 'file'
      : 'note';

  static Future<Map<String, dynamic>> execute({
    required bool allowAnnotations,
    required Map<String, dynamic> args,
    required List<Article> articles,
    required List<Folder> folders,
    required AgentToolRunBinding binding,
    required AgentClientToolStore refs,
    required String? previousId,
    required Future<void> Function(String?) select,
    required int maxBytes,
    required int maxTokens,
    void Function()? guard,
  }) async {
    Map<String, dynamic> status(String code) => {
      'schemaVersion': 1,
      'status': code,
      'truncated': false,
    };
    final previous = args['previous'] == true;
    final folder = args['folder'] as String?;
    String? folderId;
    if (folder != null && folder.isNotEmpty) {
      final matches = folders.where((f) => f.name == folder).toList();
      if (matches.isEmpty) return status('not_found');
      if (matches.length > 1) return status('ambiguous_folder');
      folderId = matches.single.id;
    }
    final updated = args['sort_by'] == 'updated_at';
    final filterUpdated =
        (args['time_field'] ?? args['sort_by']) == 'updated_at';
    final start = DateTime.tryParse(args['start_time'] ?? '');
    final end = DateTime.tryParse(args['end_time'] ?? '');
    final tags = (args['tags'] as List? ?? const []).cast<String>();
    final query = (args['query'] as String?)?.trim().toLowerCase();
    final type = args['type'] ?? 'all';
    final matches = articles.where((a) {
      if (previous) return a.id == previousId;
      final time = filterUpdated ? a.updatedAt : a.createdAt;
      if (start != null && time.isBefore(start) ||
          end != null && !time.isBefore(end)) {
        return false;
      }
      if (type != 'all' && _type(a) != type) return false;
      if (folder != null && (a.folderId ?? '') != (folderId ?? '')) {
        return false;
      }
      if (!tags.every(a.tags.contains)) return false;
      return query == null ||
          [
            a.title,
            a.link,
            ...a.tags,
            if (allowAnnotations || (!a.hasSummarySource && !a.hasMemory))
              a.notes,
            a.retrievalText,
            a.originalText,
          ].any((s) => s.toLowerCase().contains(query));
    }).toList();
    if (previous && matches.isEmpty) return status('not_found');
    DateTime time(Article a) => updated ? a.updatedAt : a.createdAt;
    matches.sort((a, b) {
      final cmp = time(a).compareTo(time(b));
      return cmp == 0
          ? a.id.compareTo(b.id)
          : args['order'] == 'asc'
          ? cmp
          : -cmp;
    });
    // Bind pagination to this run, filter set and ordering without sending IDs.
    final cursor = args['cursor'] as String?;
    final filters = Map<String, dynamic>.of(args)..remove('cursor');
    final digest = await Sha256().hash(
      utf8.encode(
        canonicalJsonEncode([
          binding.storageKey,
          filters,
          for (final a in matches) [a.id, time(a).millisecondsSinceEpoch],
        ]),
      ),
    );
    final hash = digest.bytes
        .take(16)
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    final offset = cursor == null ? 0 : int.parse(cursor.split('_').first);
    if (cursor != null &&
        (!cursor.endsWith(hash) || offset >= matches.length)) {
      return status('stale_cursor');
    }
    final rows = <Map<String, dynamic>>[];
    Map<String, dynamic> page() {
      final next = offset + rows.length;
      return {
        ...status('ok'),
        'total': matches.length,
        'results': rows,
        'truncated': next < matches.length,
        if (next < matches.length) 'cursor': '${next}_$hash',
      };
    }

    bool fits() {
      final json = jsonEncode(page());
      return utf8.encode(json).length <= maxBytes &&
          RagContextBuilder.estimateTokens(json) <= maxTokens;
    }

    for (final a in matches.skip(offset).take(args['limit'] ?? 10)) {
      guard?.call();
      final title = a.title.trim().isEmpty
          ? '(Untitled)'
          : String.fromCharCodes(a.title.trim().runes.take(160)).trim();
      final ref = await refs.createArticleReference(
        binding: binding,
        articleId: a.id,
        title: title,
      );
      rows.add({
        'article_ref': ref.articleRef,
        'title': title,
        'type': _type(a),
        'created_at': a.createdAt.toUtc().toIso8601String(),
        'updated_at': a.updatedAt.toUtc().toIso8601String(),
      });
      if (!fits()) {
        rows.removeLast();
        break;
      }
    }
    if (rows.isEmpty && matches.isNotEmpty || !fits()) return status('denied');
    guard?.call();
    await select(
      offset == 0 &&
              rows.length == 1 &&
              (matches.length == 1 || args['limit'] == 1)
          ? matches.first.id
          : null,
    );
    return page();
  }
}
