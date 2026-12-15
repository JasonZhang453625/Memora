import '../../data/services/account_vault.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:hive/hive.dart';
import 'package:uuid/uuid.dart';

import '../../data/models/passage.dart';
import '../../data/repositories/passage_repository.dart';
import '../../shared/providers/article_providers.dart';

enum BodySaveIssue { write, queue, changed, deleted }

/// A private local draft, never part of an Article, backup or sync payload.
class NoteBodySession extends ChangeNotifier {
  static const boxName = 'note_body_drafts';
  static Future<NoteBodySession> open(
    Article article,
    ArticlesNotifier articles,
  ) async {
    final owner = articles.noteAccountId;
    final key = const Uuid().v5(
      Namespace.url.value,
      'memora:body:${owner ?? ""}:${article.id}:${article.createdAt.millisecondsSinceEpoch}',
    );
    Box? box;
    try {
      if (AccountVault.current.isBoxOpen(HiveArticleRepository.boxName) ||
          AccountVault.current.isBoxOpen(boxName)) {
        box = await AccountVault.current.openBox(boxName);
      }
    } catch (_) {
      // A draft storage error must not disable manual saving.
    }
    final session = NoteBodySession._(article, articles, owner, key, box);
    if (!session.dirty && box?.containsKey(key) == true) {
      await session.clearDraft();
    }
    return session;
  }

  NoteBodySession._(
    this.article,
    this._articles,
    this._owner,
    this._key,
    this._box,
  ) : _baseline = article.notes {
    final stored = _box?.get(_key);
    String text = article.notes;
    if (stored is Map && stored['text'] is String && stored['base'] is String) {
      _queuePending = stored['pending'] == true;
      if (stored['text'] != article.notes || _queuePending) {
        _baseline = stored['base'] as String;
        text = stored['text'] as String;
        _persisted = text;
        if (_queuePending) issue = BodySaveIssue.queue;
      }
    }
    _history.add(_value(_baseline));
    if (text != _baseline) {
      _history.add(_value(text));
      _cursor++;
    }
    controller = TextEditingController.fromValue(_history.last)
      ..addListener(_changed);
  }

  static TextEditingValue _value(String text) => TextEditingValue(
    text: text,
    selection: TextSelection.collapsed(offset: text.length),
  );

  final Article article;
  final ArticlesNotifier _articles;
  final String? _owner;
  final String _key;
  final Box? _box;
  late final TextEditingController controller;
  final focus = FocusNode();
  final _history = <TextEditingValue>[];
  int _cursor = 0;
  final _group = Stopwatch();
  int _lastDelta = 0;
  Timer? _idle;
  String _baseline;
  String? _persisted;
  bool _restoring = false;
  bool _disposed = false;
  bool _composing = false;
  bool _queuePending = false;
  bool draftFailed = false;
  BodySaveIssue? issue;
  String? latest;
  Future<void> _writes = Future.value();

  bool get dirty => controller.text != _baseline || _queuePending;
  bool get queueOnly => _queuePending && controller.text == _baseline;
  bool get draftSaved => dirty && _persisted == controller.text && !_composing;
  bool get canUndo => !_composing && _cursor > 0;
  bool get canRedo => !_composing && _cursor + 1 < _history.length;

  void _changed() {
    if (_restoring) return;
    final value = controller.value;
    final composing =
        value.isComposingRangeValid && !value.composing.isCollapsed;
    final wasComposing = _composing;
    _composing = composing;
    if (composing) {
      _group.stop();
      if (!wasComposing) notifyListeners();
      return;
    }
    final previous = _history[_cursor];
    if (previous.text == value.text) {
      if (value.selection.isValid && previous.selection != value.selection) {
        _group.reset();
        _group.stop();
        _history[_cursor] = value;
      }
      if (wasComposing) _schedule();
      return;
    }
    final delta = value.text.length - previous.text.length;
    final single =
        delta.abs() == 1 &&
        previous.selection.isValid &&
        previous.selection.isCollapsed &&
        value.selection.baseOffset == previous.selection.baseOffset + delta &&
        !(delta > 0 &&
            value.text.substring(
                  previous.selection.baseOffset,
                  value.selection.baseOffset,
                ) ==
                '\n');
    if (single &&
        delta == _lastDelta &&
        _group.isRunning &&
        _group.elapsedMilliseconds < 450) {
      _history[_cursor] = value;
    } else {
      _history.removeRange(_cursor + 1, _history.length);
      _history.add(value);
      if (_history.length > 80) _history.removeAt(0);
      _cursor = _history.length - 1;
    }
    _group.reset();
    _group.stop();
    _lastDelta = delta;
    if (single && !wasComposing) _group.start();
    _schedule();
  }

  void undo() {
    if (canUndo) _restore(_cursor - 1);
  }

  void redo() {
    if (canRedo) _restore(_cursor + 1);
  }

  void _restore(int index) {
    _group.reset();
    _group.stop();
    _restoring = true;
    _cursor = index;
    controller.value = _history[index];
    _restoring = false;
    _schedule();
  }

  void _schedule() {
    _idle?.cancel();
    if (issue == BodySaveIssue.write) issue = null;
    _idle = Timer(const Duration(milliseconds: 800), flushDraft);
    notifyListeners();
  }

  // Serialize local snapshots so an old write cannot resurrect a discarded draft.
  Future<void> flushDraft() {
    _idle?.cancel();
    if (_disposed) return _writes;
    // A lifecycle flush during IME composition saves only committed text.
    final text = _history[_cursor].text;
    final base = _baseline;
    final pending = _queuePending;
    _writes = _writes.then((_) async {
      try {
        final box = _box;
        if (box == null) throw StateError('No draft store');
        if (text == base && !pending) {
          await box.delete(_key);
          _persisted = null;
        } else {
          await box.put(_key, {'text': text, 'base': base, 'pending': pending});
          _persisted = text;
        }
        draftFailed = false;
      } catch (_) {
        draftFailed = true;
      }
      if (!_disposed) notifyListeners();
    });
    return _writes;
  }

  Future<bool> clearDraft() async {
    _idle?.cancel();
    await _writes;
    try {
      await _box?.delete(_key);
      _persisted = null;
      return true;
    } catch (_) {
      draftFailed = true;
      if (!_disposed) notifyListeners();
      return false;
    }
  }

  Future<bool> discard() async {
    if (!_queuePending) return clearDraft();
    // Keep the retry marker even if later edits are discarded.
    controller.value = _value(_baseline);
    await flushDraft();
    return !draftFailed;
  }

  /// Only called after an explicit Save decision. Re-check on every retry.
  Future<bool> commit({bool replace = false}) async {
    final text = controller.text;
    final expected = replace ? latest! : _baseline;
    await flushDraft();
    if (_disposed) return false;
    try {
      await _articles.saveNoteText(
        article: article,
        owner: _owner,
        expected: expected,
        text: text,
      );
      _baseline = text;
      _queuePending = false;
      issue = null;
      return await clearDraft();
    } on NoteTextConflict catch (e) {
      latest = e.latest;
      issue = latest == null ? BodySaveIssue.deleted : BodySaveIssue.changed;
    } on NoteTextQueueFailure {
      _baseline = text;
      _queuePending = true;
      issue = BodySaveIssue.queue;
      await flushDraft();
    } catch (_) {
      issue = BodySaveIssue.write;
    }
    if (!_disposed) notifyListeners();
    return false;
  }

  @override
  void dispose() {
    _disposed = true;
    _idle?.cancel();
    focus.dispose();
    controller.dispose();
    super.dispose();
  }
}
