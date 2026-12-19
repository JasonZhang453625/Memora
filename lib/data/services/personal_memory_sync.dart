part of 'long_term_memory.dart';

/// Each request carries only changed subjects. The response is either
/// unchanged or the complete negotiated snapshot, so a device
/// does not have to replay superseded personal information to catch up.
typedef MemorySyncBatch = ({int cursor, List<Map<String, dynamic>> events});

typedef MemorySyncResult = ({
  int pushed,
  int applied,
  int conflicts,
  bool more,
});

Map<String, dynamic> _map(dynamic data) => MemorySyncState.map(data);
int _sequence(dynamic value) {
  final seq = value is String ? int.tryParse(value) : null;
  if (seq == null || seq < 0) {
    throw const FormatException('Invalid memory cursor.');
  }
  return seq;
}

String _group(String source) => source == 'pattern' ? 'chat' : source;

Map<String, dynamic> _portable(MemoryFact fact) => {
  'key': fact.key,
  ...fact.toMap(),
};

MemoryFact _fact(String account, String id, dynamic raw) {
  final data = _map(raw);
  final key = data['key'], text = data['text'];
  if (key is! String ||
      key.trim().isEmpty ||
      key.length > 222 ||
      key == '*' ||
      MemorySyncState.item(account, key) != id ||
      text is! String ||
      text.trim().isEmpty ||
      text.length > 220 ||
      MemoryCommands.isUnsafe(text) ||
      MemoryCommands.isUnsafe(key) ||
      !const {'chat', 'explicit', 'pattern', 'note'}.contains(data['source']) ||
      !const {
        'identity',
        'fact',
        'style',
        'goal',
        'preference',
      }.contains(data['kind']) ||
      data['at'] is! int ||
      (data['at'] as int) < 0 ||
      data.keys.any(
        (k) => !const {
          'text',
          'key',
          'kind',
          'source',
          'origin',
          'at',
          'digest',
          'questionId',
          'support',
        }.contains(k),
      )) {
    throw const FormatException('Invalid personal memory.');
  }
  final fact = MemoryFact.fromMap(key, data);
  if ((fact.source == 'chat' && fact.questionId == null) ||
      ((fact.source == 'chat' || fact.source == 'note') &&
          (fact.origin == null || fact.digest == null)) ||
      (fact.source == 'pattern' &&
          !const {4, 6}.contains(fact.support.length))) {
    throw const FormatException('Invalid memory provenance.');
  }
  return fact;
}

bool _same(MemoryFact? a, MemoryFact? b) =>
    identical(a, b) ||
    (a != null &&
        b != null &&
        a.key == b.key &&
        jsonEncode(a.toMap()) == jsonEncode(b.toMap()));

extension PersonalMemorySync on LongTermMemory {
  String _id(String key) => MemorySyncState.item(_userId, key);
  int get memoryCursor => _state['syncCursor'] as int? ?? 0;
  bool get hasProfileSnapshot =>
      _state['profileVersion'] == PersonalProfile.version &&
      _state['syncSequences'] is Map;

  bool _applyProfile(
    Map<String, dynamic> state,
    Map<String, dynamic> reply,
    Map<String, MemoryFact> data, {
    Map<String, int>? sequences,
  }) {
    final old = state.remove('personalProfile');
    final prior = state['profileVersion'];
    if (reply['personalProfileVersion'] != PersonalProfile.version) {
      state.remove('profileVersion');
      state.remove('syncSequences');
      state.remove('syncSourceIds');
      return prior != null || old != null;
    }
    if (sequences != null) {
      state['syncSequences'] = sequences;
      state['profileVersion'] = PersonalProfile.version;
    }
    final profile = reply['profile'];
    if (profile is Map &&
        profile['version'] == PersonalProfile.version &&
        profile['head'] == state['syncCursor'].toString() &&
        state['profileVersion'] == PersonalProfile.version &&
        state['paused'] != true &&
        state['chatSince'] != null &&
        _map(state['syncPending']).isEmpty) {
      final disputed = Set<String>.from(
        state['syncDisputed'] as List? ?? const [],
      );
      final conflicts = _map(state['syncConflicts']);
      final live = data.values.where(
        (f) =>
            !disputed.contains(_id(f.key)) &&
            !conflicts.containsKey(_id(f.key)) &&
            !f.expired(_now),
      );
      final next = {
        'version': PersonalProfile.version,
        'head': profile['head'],
        'sections': profile['sections'],
        'pending': profile['pending'] == true,
      };
      state['personalProfile'] = next;
      final checked = PersonalProfile.read(_userId, state, live);
      if (profile['sections'] is! List ||
          checked.length != (profile['sections'] as List).length) {
        state.remove('personalProfile');
      }
    }
    return prior != state['profileVersion'] ||
        jsonEncode(old) != jsonEncode(state['personalProfile']);
  }

  Future<void> _saveSyncState(Map<String, dynamic> state) async {
    if (!active) throw StateError('Memory account changed.');
    await _box.put(_owner, state);
    MemorySyncState.notify(_userId);
  }

  void _stageChanges(
    Map<String, dynamic> state,
    Map<String, MemoryFact> next, {
    String? forget,
    String? reset,
    Set<String> localExpiry = const {},
  }) {
    final before = _state;
    final initial = !before.containsKey('syncPending');
    final cursor = before['syncCursor'] as int? ?? 0;
    final pending = _map(before['syncPending']);
    final conflicts = _map(before['syncConflicts']);
    final remote = Set<String>.from(before['syncRemote'] as List? ?? const []);
    final prior = facts;
    void stage(String id, String op, [Map<String, dynamic>? data]) {
      MemorySyncState.stage(pending, id, op, cursor, data);
      conflicts.remove(id);
    }

    if (forget == LongTermMemory._all) {
      pending.clear();
      conflicts.clear();
      remote.clear();
      stage('clear', 'reset');
    } else {
      if (reset != null) {
        pending.removeWhere(
          (_, event) =>
              _map(event['data'])['source'] != null &&
              _group(event['data']['source'] as String) == reset,
        );
        stage(reset, 'reset');
      }
      for (final entry in prior.entries) {
        if (next.containsKey(entry.key)) continue;
        remote.remove(entry.key);
        final id = _id(entry.key);
        conflicts.remove(id);
        if (!localExpiry.contains(entry.key) &&
            _group(entry.value.source) != reset) {
          stage(id, forget == entry.key ? 'forget' : 'invalidate');
        }
      }
      for (final f in next.values) {
        if (!initial && _same(f, prior[f.key])) continue;
        remote.remove(f.key);
        stage(_id(f.key), 'upsert', _portable(f));
      }
      if (forget != null && !prior.containsKey(forget)) {
        stage(_id(forget), 'forget');
      }
      final hidden = Set<String>.from(state['hidden'] as List? ?? const []);
      final withdrawn = Set<String>.from(
        state['withdrawn'] as List? ?? const [],
      );
      if (!initial) {
        hidden.removeAll(
          (before['hidden'] as List? ?? const []).cast<String>(),
        );
        withdrawn.removeAll(
          (before['withdrawn'] as List? ?? const []).cast<String>(),
        );
      }
      if (hidden.isNotEmpty || withdrawn.isNotEmpty) {
        final earlier = _map(pending['history']?['data']);
        List<String> append(String name, Set<String> delta) {
          final values = {
            ...(earlier[name] as List? ?? const []).cast<String>(),
            ...delta,
          }.toList();
          return values.length <= 2048
              ? values
              : values.sublist(values.length - 2048);
        }

        stage('history', 'hide', {
          'hidden': append('hidden', hidden),
          'withdrawn': append('withdrawn', withdrawn),
        });
      }
    }
    state['syncRemote'] = remote.toList();
    state['syncPending'] = pending;
    state['syncConflicts'] = conflicts;
  }

  /// Upgrade an existing local-only profile once. Never export pending
  /// observations, device permissions, run credentials or tool receipts.
  Future<MemorySyncBatch> prepareMemorySync() async {
    var state = _state;
    if (!state.containsKey('syncPending')) {
      _stageChanges(state, facts);
      await _saveSyncState(state);
      state = _state;
    }
    final pending = _map(state['syncPending']);
    final order = ['clear', 'chat', 'note', 'history'];
    final events = <Map<String, dynamic>>[
      for (final id in order)
        if (pending.containsKey(id)) _map(pending.remove(id)),
      for (final value in pending.values)
        if (value['op'] != 'upsert') _map(value),
      for (final value in pending.values)
        if (value['op'] == 'upsert') _map(value),
    ];
    return (cursor: memoryCursor, events: events.take(50).toList());
  }

  // A new server may publish account-wide revocation controls even when
  // there is no new fact. Never let an older generation turn learning on.
  bool _applyAccountPolicy(Map<String, dynamic> state, dynamic value) {
    if (value == null) return false;
    if (value is! Map ||
        value['version'] != 1 ||
        value['epoch'] is! int ||
        value['paused'] is! bool ||
        value['chatEnabled'] is! bool ||
        value['noteEnabled'] is! bool ||
        value['historySince'] is! int) {
      throw const FormatException('Invalid account memory policy.');
    }
    final epoch = value['epoch'] as int;
    final since = value['historySince'] as int;
    if (epoch <= 0 || since < 0) {
      throw const FormatException('Invalid account memory generation.');
    }
    if (epoch <= (state['cloudPolicyEpoch'] as int? ?? 0)) return false;
    state['cloudPolicyEpoch'] = epoch;
    if (value['pauseControlled'] == true) state['paused'] = value['paused'];
    if (value['chatControlled'] == true && value['chatEnabled'] == true) {
      state['chatSince'] ??= _now;
    } else if (value['chatEnabled'] == false) {
      state.remove('chatSince');
      state.remove('patterns');
    }
    // Cloud note consent never grants the legacy parser a new right to
    // scan a device. A revocation also stops any older local enrollment.
    if (value['noteControlled'] == true && value['noteEnabled'] != true) {
      state.remove('noteSince');
      state.remove('noteCursor');
    }
    if (since > (state['historySince'] as int? ?? 0)) {
      state['historySince'] = since;
    }
    for (final k in ['request', 'receipt', 'digest', 'tool']) {
      state.remove(k);
    }
    return true;
  }

  // Scope the fallback read mode to the negotiated account vault.
  bool _applyEvaluator(Map<String, dynamic> state, Map<String, dynamic> reply) {
    final version = reply['agentMemoryEvaluatorVersion'];
    if (version != null && (version is! int || version < 1)) {
      throw const FormatException('Invalid memory evaluator version.');
    }
    final managed = version is int && version >= 2;
    if (managed == (state['serverLearning'] == true)) return false;
    if (managed) {
      state['serverLearning'] = true;
      state.remove('patterns');
    } else {
      state.remove('serverLearning');
      // A rollback must not rescan notes collected while cloud learning
      // was in charge, even if this device had a legacy note grant.
      if (state['noteSince'] != null) state['noteCursor'] = _now;
    }
    return true;
  }

  Future<MemorySyncResult> acceptMemorySync(
    MemorySyncBatch sent,
    Map<String, dynamic> reply, {
    required String device,
    ChatRepository? repository,
  }) async {
    if (!active ||
        reply['accountId'] != _userId ||
        reply['deviceId'] != device ||
        reply['personalMemoryVersion'] != 1 ||
        reply['protocolVersion'] != 3 ||
        sent.cursor != memoryCursor) {
      throw const FormatException(
        'Memory response identity or version changed.',
      );
    }
    final head = _sequence(reply['cursor']);
    final responses = reply['results'];
    if (head < sent.cursor ||
        responses is! List ||
        responses.length != sent.events.length) {
      throw const FormatException('Incomplete memory response.');
    }
    if (reply['unchanged'] == true) {
      if (head != sent.cursor || sent.events.isNotEmpty) {
        throw const FormatException('Invalid memory acknowledgement.');
      }
      final state = _state;
      final engineChanged = _applyEvaluator(state, reply);
      final policyChanged = _applyAccountPolicy(state, reply['agentPolicy']);
      final profileChanged = _applyProfile(state, reply, facts);
      if (policyChanged || engineChanged || profileChanged) {
        await _commit(state, facts, fromSync: true);
      }
      return (pushed: 0, applied: 0, conflicts: 0, more: false);
    }
    final rows = reply['items'];
    if (rows is! List ||
        rows.length >
            (reply['personalProfileVersion'] == PersonalProfile.version
                ? PersonalProfile.maxFacts
                : LongTermMemory._limit) ||
        reply['history'] is! Map) {
      throw const FormatException('Missing personal memory snapshot.');
    }
    final server = <String, MemoryFact>{};
    final updatedInPlace = <String>{};
    final disputed = <String>{};
    final settled = <String>{};
    final priorDisputes = Set<String>.from(
      _state['syncDisputed'] as List? ?? const [],
    );
    final revisions = <String, int>{}, sequences = <String, int>{};
    final sourceIds = <String, List<String>>{};
    for (final row in rows) {
      final id = row['itemId'] as String;
      final seq = _sequence(row['serverSeq']);
      final version = _sequence(row['entityRevision']);
      if (server.containsKey(id) || seq > head || seq == 0 || version == 0) {
        throw const FormatException('Invalid personal memory version.');
      }
      server[id] = _fact(_userId, id, row['data']);
      if (row['disputed'] == true) {
        disputed.add(id);
      } else if (row['disputed'] == false && priorDisputes.contains(id)) {
        settled.add(id);
      } else if (row.containsKey('disputed') && row['disputed'] is! bool) {
        throw const FormatException('Invalid disputed memory marker.');
      }
      if (row['recreated'] == false) updatedInPlace.add(id);
      revisions[id] = version;
      sequences[id] = seq;
      final sources = row['sourceIds'];
      if (reply['personalProfileVersion'] == PersonalProfile.version &&
          sources != null) {
        if (sources is! List ||
            sources.length > 36 ||
            sources.any((v) => v is! String || v.isEmpty || v.length > 128)) {
          throw const FormatException('Invalid memory source references.');
        }
        sourceIds[id] = List<String>.from(sources);
      }
    }
    final barriers = _map(reply['barriers']);
    final reset = <String>{};
    for (final name in ['clear', 'chat', 'note']) {
      final value = _sequence(barriers[name]);
      if (value > head) throw const FormatException('Invalid memory reset.');
      if (value > sent.cursor) reset.add(name);
    }
    final results = <String, String>{};
    for (final r in responses) {
      final id = r['clientEventId'] as String;
      final status = r['status'] as String;
      if (results.containsKey(id) ||
          !const {
            'applied',
            'duplicate',
            'conflict',
            'superseded',
            'full',
          }.contains(status)) {
        throw const FormatException('Invalid memory exchange result.');
      }
      results[id] = status;
    }

    final state = _state;
    final pending = _map(state['syncPending']);
    final conflicts = _map(state['syncConflicts']);
    final remote = Set<String>.from(state['syncRemote'] as List? ?? const []);
    final before = facts;
    final local = <String, MemoryFact>{
      for (final f in before.values) _id(f.key): f,
    };
    var pushed = 0;
    final ownReset = <String>{};
    for (final event in sent.events) {
      final id = event['itemId'] as String;
      final status = results[event['clientEventId']];
      if (status == null) throw const FormatException('Missing memory result.');
      if (status == 'applied' &&
          event['op'] == 'upsert' &&
          !_same(server[id], _fact(_userId, id, event['data']))) {
        throw const FormatException('Missing acknowledged memory.');
      }
      final applied = status == 'applied' || status == 'duplicate';
      if (applied) pushed++;
      if (event['op'] == 'reset' && applied && reset.contains(id)) {
        ownReset.add(id);
      }
      if (pending[id]?['clientEventId'] != event['clientEventId']) {
        // The user edited the field while this request was in flight. Only
        // rebase over our own confirmed write, never over a peer deletion.
        if (status == 'applied' &&
            pending.containsKey(id) &&
            (event['op'] == 'upsert' &&
                    _same(server[id], _fact(_userId, id, event['data'])) ||
                event['op'] == 'forget' && server[id] == null)) {
          pending[id] = {..._map(pending[id]), 'baseCursor': head.toString()};
        }
        continue;
      }
      pending.remove(id);
      if (status == 'conflict' || status == 'full') {
        if (event['op'] != 'upsert' ||
            (status == 'conflict' && server[id] == null)) {
          throw const FormatException('Invalid memory conflict.');
        }
        final value = SyncConflictRecord.create(
          accountId: _userId,
          collection: MemorySyncState.collection,
          itemId: id,
          localMutationId: event['clientEventId'] as String,
          baseEntityRevision: _map(state['syncVersions'])[id] as int? ?? 0,
          remoteEntityRevision: revisions[id] ?? 0,
          remoteServerSeq: sequences[id] ?? head,
          basePayload: null,
          localPayload: _map(event['data']),
          remotePayload: server[id] == null ? null : _portable(server[id]!),
          localDeleted: false,
          remoteDeleted: server[id] == null,
          conflictPaths: [status == 'full' ? '容量已满' : '记忆内容'],
        );
        conflicts[id] = value.toJson();
      }
    }

    // Fence every old page as soon as a remote reset arrives. If the
    // app exits before the next request, stale facts must already be gone.
    final external = reset.difference(ownReset);
    pending.removeWhere((id, event) {
      final base = _sequence(event['baseCursor']);
      final source = event['data']?['source'] as String?;
      final group = source == null ? id : _group(source);
      return (external.contains('clear') &&
              base < _sequence(barriers['clear'])) ||
          (external.contains(group) && base < _sequence(barriers[group]));
    });
    final clearPending = pending.containsKey('clear');
    final cleared = external.contains('clear');
    if (cleared) {
      state.remove('patterns');
      state.remove('hidden');
      state.remove('withdrawn');
      state['historySince'] = _now;
      state['blockedBefore'] = _now;
      state['noteCursor'] = _now;
      conflicts.clear();
    }
    if (external.contains('chat')) {
      state.remove('patterns');
      state['historySince'] = _now;
      state['blockedBefore'] = _now;
    }
    if (external.contains('note')) {
      state['noteCursor'] = _now;
    }
    for (final id in pending.keys.toList()) {
      final change = _map(pending[id]);
      final source = change['data']?['source'] as String?;
      final group = source == null ? null : _group(source);
      // Rebase unsent pages only up to the reset we authored, never up
      // to someone else's edits that landed after a lost acknowledgement.
      final boundary = ownReset.contains(group) ? group : 'clear';
      if (ownReset.contains(boundary)) {
        pending[id] = {...change, 'baseCursor': barriers[boundary]};
      }
    }
    final history = _map(reply['history']);
    if (!clearPending) {
      for (final key in ['hidden', 'withdrawn']) {
        final ids = List<String>.from(history[key] as List);
        if (ids.length > 2048 ||
            ids.any((id) => id.isEmpty || id.length > 128)) {
          throw const FormatException('Invalid memory withdrawal.');
        }
        final combined = {
          ...(state[key] as List? ?? const []).cast<String>(),
          ...ids,
        };
        if (key == 'hidden' && combined.length > 2048) {
          state['historySince'] = _now;
          combined.clear();
        }
        state[key] = combined.toList();
      }
      if (history['reset'] == true && state['syncHistoryReset'] != true) {
        state['historySince'] = _now;
        state['syncHistoryReset'] = true;
      }
    }
    final withdrawn = Set<String>.from(state['withdrawn'] as List? ?? const []);
    final next = <String, MemoryFact>{};
    final replaced = <MemoryFact>[];
    var applied = 0;
    for (final id in {...local.keys, ...server.keys, ...conflicts.keys}) {
      final old = local[id];
      final cloud = server[id];
      if (pending.containsKey(id) ||
          clearPending ||
          (cloud != null && pending.containsKey(_group(cloud.source)))) {
        if (old != null) next[old.key] = old;
        continue;
      }
      final conflict = conflicts[id];
      if (conflict != null &&
          cloud == null &&
          conflict['remoteDeleted'] != true) {
        conflicts.remove(id);
      } else if (conflict != null &&
          cloud != null &&
          conflict['remoteServerSeq'] != sequences[id]) {
        // A later edit must not silently discard the unsent alternative.
        // Never carry it across a deletion, even one followed by re-creation.
        final localChoice = _map(conflict['localPayload']);
        if (!settled.contains(id) &&
            updatedInPlace.contains(id) &&
            localChoice['text'] != cloud.text) {
          conflicts[id] = {
            ..._map(conflict),
            'id': const Uuid().v4(),
            'remoteEntityRevision': revisions[id],
            'remoteServerSeq': sequences[id],
            'remotePayload': _portable(cloud),
            'remoteDeleted': false,
            'conflictPaths': ['记忆内容'],
          };
        } else {
          conflicts.remove(id);
        }
      }
      if (cloud != null) next[cloud.key] = cloud;
      if (_same(old, cloud)) continue;
      applied++;
      if (old != null) {
        replaced.add(old);
        remote.remove(old.key);
        if (old.source == 'note') {
          withdrawn.add(
            LongTermMemory._digest(jsonEncode([old.origin, old.text])),
          );
        }
      }
      if (cloud != null) {
        remote.add(cloud.key);
      }
    }
    if (replaced.isNotEmpty) {
      _hide(state, replaced, repository);
      state['blockedBefore'] = _now;
    }
    state['withdrawn'] = withdrawn.toList();
    final disputeChanged =
        disputed.length != priorDisputes.length ||
        !priorDisputes.containsAll(disputed);
    state['syncDisputed'] = disputed.toList();
    state['syncVersions'] = revisions;
    if (reply['personalProfileVersion'] == PersonalProfile.version) {
      state['syncSourceIds'] = sourceIds;
    }
    state['syncConflicts'] = conflicts;
    state['syncPending'] = pending;
    state['syncRemote'] = remote.toList();
    state['syncCursor'] = head;
    final engineChanged = _applyEvaluator(state, reply);
    final policyChanged = _applyAccountPolicy(state, reply['agentPolicy']);
    final profileChanged = _applyProfile(
      state,
      reply,
      next,
      sequences: sequences,
    );
    final affected =
        profileChanged ||
        engineChanged ||
        policyChanged ||
        disputeChanged ||
        applied > 0 ||
        external.isNotEmpty ||
        jsonEncode(state['hidden'] ?? []) !=
            jsonEncode(_state['hidden'] ?? []) ||
        state['historySince'] != _state['historySince'];
    if (affected) {
      for (final k in ['request', 'receipt', 'digest', 'tool']) {
        state.remove(k);
      }
      await _commit(state, next, fromSync: true);
    } else {
      await _saveSyncState(state);
    }
    return (
      pushed: pushed,
      applied: applied,
      conflicts: conflicts.length,
      more: pending.isNotEmpty,
    );
  }

  Future<void> resolveMemoryConflict(
    SyncConflictRecord conflict, {
    required bool keepLocal,
  }) async {
    final state = _state;
    final records = _map(state['syncConflicts']);
    final saved = records[conflict.itemId];
    if (conflict.accountId != _userId ||
        conflict.collection != MemorySyncState.collection ||
        saved == null ||
        saved['id'] != conflict.id ||
        saved['remoteServerSeq'] != conflict.remoteServerSeq) {
      throw StateError('记忆已变更，请刷新同步冲突。');
    }
    records.remove(conflict.itemId);
    state['syncConflicts'] = records;
    if (!keepLocal) {
      // A current server flags contested fields. Acknowledge the exact
      // existing value through a v1 write so all peers can use it again.
      // Older servers do not expose this flag and need no extra write.
      if ((state['syncDisputed'] as List?)?.contains(conflict.itemId) == true) {
        final current = _fact(_userId, conflict.itemId, saved['remotePayload']);
        final pending = _map(state['syncPending']);
        if (pending.containsKey(conflict.itemId) ||
            !_same(facts[current.key], current)) {
          throw StateError('记忆已变更，请刷新同步冲突。');
        }
        MemorySyncState.stage(
          pending,
          conflict.itemId,
          'upsert',
          memoryCursor,
          _portable(current),
        );
        state['syncPending'] = pending;
      }
      await _saveSyncState(state);
      return;
    }
    final target = _fact(_userId, conflict.itemId, saved['localPayload']);
    final data = facts;
    if (data.length >= _capacity && !data.containsKey(target.key)) {
      throw StateError('长期记忆已满，请先释放空间。');
    }
    data[target.key] = target;
    state['blockedBefore'] = _now;
    for (final k in ['request', 'receipt', 'digest', 'tool']) {
      state.remove(k);
    }
    await _commit(state, data);
  }
}
