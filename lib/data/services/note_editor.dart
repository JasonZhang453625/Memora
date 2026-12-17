import 'account_vault.dart';
import 'dart:convert';
import 'package:cryptography/cryptography.dart';
import 'package:hive/hive.dart';

import '../models/folder.dart';
import '../models/note_proposal.dart';
import '../models/passage.dart';
import 'agent_client_tool_store.dart';
import 'note_listing.dart';
import 'rag_context_builder.dart';
import 'sync_outbox_service.dart';
import 'sync_protocol.dart';

/// Local review journal, separate from transient tool receipts and sync.
/// A completed tool only stages a proposal. No repository write capability is
/// available to the executor.
class NoteEditor {
  static const boxName = 'note_reviews_v1';
  final AgentToolRunBinding binding;
  final Box<String> _box;

  const NoteEditor._(this.binding, this._box);
  String get _key => stablePayloadHash(binding.storageKey);
  static Future<NoteEditor> open(
    AgentToolRunBinding binding, {
    AccountVault? vault,
  }) async {
    final store = vault ?? AccountVault.current;
    if (!store.permits(binding.ownerUserId)) {
      throw StateError('Account changed');
    }
    return NoteEditor._(binding, await store.openBox<String>(boxName));
  }

  Map<String, dynamic>? _read() {
    final raw = _box.get(_key);
    if (raw == null) return null;
    final record = jsonDecode(raw) as Map<String, dynamic>;
    return record['owner'] == binding.storageKey ? record : null;
  }

  Future<void> authorize(String threadId, {String? previousRunId}) async {
    if (_box.containsKey(_key)) {
      if (!belongsToThread(threadId)) throw const NoteChangeError('denied');
      return;
    }
    String? previousId;
    if (previousRunId != null && previousRunId != binding.runId) {
      final previous = NoteEditor._(
        AgentToolRunBinding(
          ownerUserId: binding.ownerUserId,
          ownerDeviceId: binding.ownerDeviceId,
          runId: previousRunId,
        ),
        _box,
      )._read();
      if (previous?['thread'] == threadId) {
        // The proposal target wins over any other note read for context.
        // A creation only has a usable target after the user saves it.
        final draft = (previous!['drafts'] as Map).values.singleOrNull;
        if (draft == null) {
          previousId = previous['selected'] as String?;
        } else if (draft['before'] != null ||
            draft['state'] == NoteDecision.applied.name) {
          previousId = draft['after']['id'] as String?;
        }
      }
    }
    await _box.put(
      _key,
      jsonEncode({
        'previous': ?previousId,
        'owner': binding.storageKey,
        'thread': threadId,
        'drafts': <String, dynamic>{},
      }),
    );
  }

  bool get enabled => _box.containsKey(_key) && _read() != null;
  bool belongsToThread(String threadId) => _read()?['thread'] == threadId;

  Future<void> forgetRun() async {
    if (enabled) await _box.delete(_key);
  }

  static Future<void> forgetThread(String thread, {AccountVault? vault}) async {
    final box = await (vault ?? AccountVault.current).openBox<String>(boxName);
    final keys = box.keys.where((key) {
      final raw = box.get(key);
      return raw != null && jsonDecode(raw)['thread'] == thread;
    }).toList();
    if (keys.isNotEmpty) await box.deleteAll(keys);
  }

  List<NoteProposal> get drafts {
    final record = _read();
    if (record == null) return const [];
    return (record['drafts'] as Map<String, dynamic>).values
        .map((raw) => NoteProposal.decode(raw))
        .toList();
  }

  Stream<List<NoteProposal>> watch() async* {
    yield drafts;
    await for (final _ in _box.watch(key: _key)) {
      yield drafts;
    }
  }

  Future<void> decide(NoteProposal proposal, NoteDecision decision) async {
    final record = _read();
    final draft = record?['drafts'][proposal.callId];
    if (record == null ||
        draft == null ||
        draft['edit'] != proposal.editId ||
        draft['state'] != proposal.decision.name) {
      throw const NoteChangeError('revision_conflict');
    }
    final allowed = switch (proposal.decision) {
      NoteDecision.pending => {NoteDecision.applying, NoteDecision.declined},
      NoteDecision.applying => {NoteDecision.applied, NoteDecision.stale},
      NoteDecision.applied => {NoteDecision.undoing},
      NoteDecision.undoing => {NoteDecision.undone, NoteDecision.applied},
      _ => <NoteDecision>{},
    };
    if (!allowed.contains(decision)) {
      throw const NoteChangeError('invalid_change');
    }
    draft['state'] = decision.name;
    await _box.put(_key, jsonEncode(record));
  }

  /// Hive stores Article's three DateTime fields in milliseconds. The JSON
  /// journal and server shadow can retain microseconds across a restart.
  /// Normalize only these clock fields, never the user content or stored data.
  static String snapshot(
    Map<String, dynamic>? payload, {
    bool ignoreUpdatedAt = false,
  }) {
    if (payload == null) return 'null';
    Object? millis(Object? value) => value is String
        ? DateTime.tryParse(value)?.millisecondsSinceEpoch ?? value
        : value;
    final data = Map<String, dynamic>.of(payload);
    if (ignoreUpdatedAt) data.remove('updatedAt');
    for (final key in ['createdAt', 'updatedAt']) {
      if (data.containsKey(key)) data[key] = millis(data[key]);
    }
    final processing = data['processing'];
    if (processing is Map && processing.containsKey('lastProcessedAt')) {
      data['processing'] = {
        ...processing,
        'lastProcessedAt': millis(processing['lastProcessedAt']),
      };
    }
    return canonicalJsonEncode(data);
  }

  Future<String> _revision(Article article) async {
    // Run-scoped, never expose a real article id or a stable cross-run handle.
    final bytes = await Sha256().hash(
      utf8.encode('${binding.storageKey}\u0000${snapshot(article.toJson())}'),
    );
    return bytes.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  Future<Map<String, dynamic>> execute({
    required String tool,
    required String callId,
    required Map<String, dynamic> args,
    required List<Article> articles,
    required List<Folder> folders,
    required AgentClientToolStore refs,
    required bool allowAnnotations,
    required int maxBytes,
    required int maxTokens,
    void Function()? guard,
  }) async {
    if (tool == 'list_notes') {
      NoteListing.validate(args);
    } else {
      NoteProposal.validate(tool, args);
    }
    final ref = args['article_ref'] as String?;
    Map<String, dynamic> result(String status) => {
      'schemaVersion': 1,
      'status': status,
      'truncated': false,
      if (tool == 'read_note') 'article_ref': ref,
    };
    guard?.call();
    if (!enabled) return result('denied');
    Future<void> select(String? id) async {
      guard?.call();
      final record = _read();
      if (record == null) throw const NoteChangeError('denied');
      record['selected'] = id;
      await _box.put(_key, jsonEncode(record));
    }

    if (tool == 'list_notes') {
      return NoteListing.execute(
        allowAnnotations: allowAnnotations,
        args: args,
        articles: articles,
        folders: folders,
        binding: binding,
        refs: refs,
        previousId: _read()?['previous'] as String?,
        select: select,
        maxBytes: maxBytes,
        maxTokens: maxTokens,
        guard: guard,
      );
    }
    Article? current;
    if (ref != null) {
      final reference = await refs.resolveArticleReference(
        binding: binding,
        articleRef: ref,
      );
      guard?.call();
      current = articles.where((a) => a.id == reference?.articleId).firstOrNull;
      if (current == null) return result('not_found');
      if (tool == 'read_note' &&
          args['field'] == 'text' &&
          !allowAnnotations &&
          (current.hasSummarySource || current.hasMemory)) {
        return result('denied');
      }
    }
    if (tool == 'list_note_folders' || tool == 'read_note') {
      final response = result('ok');
      final String source;
      if (current == null) {
        source = folders.map((f) => f.name).join('\n');
      } else {
        response['revision'] = await _revision(current);
        guard?.call();
        source = switch (args['field']) {
          'text' => current.notes,
          'summary' => current.displayMemoryMarkdown,
          'original' => current.originalText,
          _ => jsonEncode({
            'title': current.title,
            'tags': current.tags,
            'folder': NoteProposal.folderName(current.folderId, folders),
            'link': current.link,
            'attachments': current.attachments.length,
          }),
        };
      }
      final offset = args['offset'] as int? ?? 0;
      final chars = source.runes.skip(offset).take(8001).toList();
      void setLength(int n) {
        response['text'] = String.fromCharCodes(chars.take(n));
        if (ref != null) response['next_offset'] = offset + n;
        response['truncated'] = n < chars.length;
      }

      bool fits() {
        final encoded = jsonEncode(response);
        return utf8.encode(encoded).length <= maxBytes &&
            RagContextBuilder.estimateTokens(encoded) <= maxTokens;
      }

      var low = 0;
      var high = chars.length.clamp(0, 8000);
      while (low < high) {
        final mid = (low + high + 1) ~/ 2;
        setLength(mid);
        if (fits()) {
          low = mid;
        } else {
          high = mid - 1;
        }
      }
      setLength(low);
      if (!fits() || low == 0 && chars.isNotEmpty) return result('denied');
      if (current != null) await select(current.id);
      return response;
    }
    try {
      if (current != null && args['revision'] != await _revision(current)) {
        return result('revision_conflict');
      }
      guard?.call();
      final record = _read();
      if (record == null) return result('denied');
      final proposals = record['drafts'] as Map<String, dynamic>;
      if (!proposals.containsKey(callId)) {
        if (proposals.isNotEmpty) return result('invalid_change');
        final draft = NoteProposal.build(
          callId: callId,
          current: current,
          args: args,
          folders: folders,
        );
        // The v3 endpoint limits the complete entity envelope, including ids.
        final envelope = SyncProtocol.wrapPayload(
          accountId: binding.ownerUserId,
          collection: SyncCollections.articles,
          itemId: draft.after.id,
          data: draft.after.toJson(),
        );
        if (utf8.encode(jsonEncode(envelope)).length > 4 * 1024 * 1024) {
          return result('invalid_change');
        }
        proposals[callId] = draft.encode();
        await _box.put(_key, jsonEncode(record));
        guard?.call();
      }
      return result('pending_review');
    } on NoteChangeError catch (e) {
      return result(e.code);
    }
  }
}
