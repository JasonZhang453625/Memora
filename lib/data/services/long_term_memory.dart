import 'dart:convert';

import 'package:hive/hive.dart';
import 'package:uuid/uuid.dart';

import '../models/chat_message_record.dart';
import '../models/passage.dart';
import '../models/source_platform.dart';
import '../repositories/chat_repository.dart';
import 'account_vault.dart';
import 'device_embedding_service.dart';
import 'memory_evaluator.dart';
import 'memory_patterns.dart';
import 'memory_retriever.dart';
import 'personal_context.dart';
import 'recall_policy.dart';
import 'memory_sync_state.dart';
import 'sync_conflict_service.dart';

part 'personal_memory_sync.dart';

/// Only the chosen tool and a revision go over the wire at run creation.
/// A device lease never grants the model control over a value or target.
class MemoryPlan {
  final String tool;
  final String revision;
  final bool direct;
  final bool optional;
  final bool automatic;
  final int? clauseStart;
  final bool settings;
  final String? introduction;
  final List<MemoryClaim> claims;
  final String? target;
  final String? control;
  final int? page;
  final String? failure;
  final String? evidence;
  const MemoryPlan(
    this.tool,
    this.revision, {
    required this.direct,
    this.optional = false,
    this.automatic = false,
    this.clauseStart,
    this.settings = false,
    this.introduction,
    this.claims = const [],
    this.target,
    this.control,
    this.page,
    this.failure,
    this.evidence,
  });

  /// A pending observation and the ability to find the original chat later
  /// are independent. Only one evidence source goes to the model in a run.
  bool get observeStatement => automatic && optional && tool == 'remember';
  bool get tryChatHistory =>
      tool == 'recall' &&
      target == null &&
      !settings &&
      page == null &&
      introduction == null &&
      failure == null &&
      (evidence?.isEmpty ?? true);

  Map<String, dynamic> get wire => {
    'tool': tool,
    'revision': revision,
    'direct': direct,
    if (optional) 'optional': true,
    if (clauseStart != null) 'clause': [clauseStart, claims.single.text.length],
  };
}

class LongTermMemory {
  static const tools = {'remember', 'recall', 'update_memory', 'forget_memory'};
  static const boxName = MemorySyncState.boxName;
  static const _limit = 100;
  static const _pageSize = 10;
  static const _all = '*';
  static final _remember = RegExp(
    r'^(?:请你?|麻烦你?|你|我希望你|我想让你)?(?:帮我|替我|给我)?(?:一定要|以后|长期|永远)?(?:记住|记一下|记下来|记下|记得|牢记|存入长期记忆|保存到长期记忆)(?:一下|这件事)?[，,：: ]*|^(?:please )?remember (?:that )?',
    caseSensitive: false,
  );
  static final _forget = RegExp(
    r'^(?:请你?|帮我|麻烦你?|我希望你|我想让你)?(?:永久)?(?:忘记|忘掉|忘了|删除|清除|清空|不要再记住|别再记)(?:关于)?[，,：: ]*|^(?:please )?forget (?:about )?',
    caseSensitive: false,
  );
  static final _clear = RegExp(
    r'^(?:我的|关于我的|我)?(?:全部|所有|一切)?长期记忆$|^(?:记忆|我的记忆|关于我的一切|我的一切|全部记忆|所有记忆|所有关于我的记忆|我的所有记忆|我的全部记忆|all my memories|everything about me)$',
    caseSensitive: false,
  );
  static final _listing = RegExp(
    r'^(?:请你?|帮我)?(?:查看|列出|显示|看看|告诉我|你|关于我[，, ]*你)?(?:都|还)?(?:记住了什么|记住了哪些(?:关于我的)?|记得什么|记得我什么|对我了解多少|知道我什么|记得关于我的什么|关于我的记忆|我的长期记忆|长期记忆|所有长期记忆|记住了我的哪些信息|记住了我什么|记住了关于我的什么|what do you (?:know|remember) about me|list my memories)(?:信息|内容|关于我的事)?(?:第(\d+)页)?$',
    caseSensitive: false,
  );
  static final _settings = RegExp(
    r'^(?:请问|告诉我)?(?:你(?:可以|能|会|支持)(?:编辑|修改|更新|管理)(?:本地|长期|我的)?记忆吗|你(?:能|可以|有|是否有|有没有|支持|会)?(?:跨对话|跨会话|永久|长期)?(?:记住我|记住我的信息|记住我的名字|记忆|长期记忆|记住|记得我)(?:吗|么)|(?:怎么|如何)(?:让你|使用|开启|关闭|管理)(?:长期记忆|自动记忆|记住我)|(?:查看)?(?:我的)?记忆设置|自动记忆(?:开启了吗|开着吗|状态)|do you have (?:a )?(?:long.term )?memory|can you remember me)$',
    caseSensitive: false,
  );
  static final _control = RegExp(
    r'^(?:请你?|帮我)?(开启|启用|打开|允许|关闭|关掉|停用|停止|禁用)(?:从)?(笔记|聊天|对话)?(?:中)?(?:的)?自动(?:长期)?(?:记忆|学习)$',
  );
  static final _more = RegExp(
    r'(?:[，,。；;！!\n]\s*|并且|同时|然后|再帮我|并)(?=(?:再|并|同时|然后|帮我|请|还要|顺便|也|根据|结合|用|去|查|联网|搜索|看看|分析|推荐|创建|新建|修改|编辑|阅读|总结|写|告诉我|回答|翻译|把|给我|你|提醒|and |please ))',
    caseSensitive: false,
  );
  static final _bareRecall = RegExp(
    r'^(?:(?:请|你|你还|请你|能否|能不能|你能|你知道|请问|告诉我|你记得|你还记得|你知道我|还记得|你是否记得)[，, ]*){0,3}(?:我叫(?:什么|啥)(?:名字)?|我的?(?:名字|姓名|称呼|昵称)(?:是什么|叫什么|叫啥|是啥)?|我是谁|怎么称呼我|我吗|我住在哪(?:里|儿)?|我(?:最|平时|通常|一般)?喜欢什么(?:颜色|食物|运动|饮品|饮料|动物|电影|音乐)?|what.?s my name|what is my name|who am i|what do you call me)(?:吗|呢|呀|啊)?$',
    caseSensitive: false,
  );
  static final _task = RegExp(
    r'联网|查询|推荐|提取|搜索|请写|写一|总结|分析|根据|结合|然后|附件|天气|价格|多少钱|实时|新闻|最新|股价|涨幅|事实依据|[，,；;。]|and (?:then|search|write)',
    caseSensitive: false,
  );

  final Box<dynamic> _box;
  final String _owner;
  final String _userId;
  final AccountVault _vault;
  final DateTime Function() _clock;
  LongTermMemory._(
    this._box,
    this._owner,
    this._userId,
    this._vault,
    this._clock,
  );
  static Future<LongTermMemory> open(
    String userId, {
    DateTime Function()? clock,
    DateTime? firstTurnAt,
  }) async {
    final vault = AccountVault.current;
    if (userId.trim().isEmpty || !vault.permits(userId)) {
      throw StateError('Invalid memory owner.');
    }
    final box = await vault.openBox<dynamic>(boxName);
    if (!identical(vault, AccountVault.current)) {
      throw StateError('Memory owner changed.');
    }
    final local = LongTermMemory._(
      box,
      MemorySyncState.owner(userId),
      userId,
      vault,
      clock ?? DateTime.now,
    );
    // Start at the first new turn on this device. A stored opt-out must
    // survive relaunches, upgrades, empty profiles and account switching.
    if (!box.containsKey(local._owner)) {
      final start = firstTurnAt?.millisecondsSinceEpoch ?? local._now;
      await box.put(local._owner, {'chatSince': start - 1});
      if (!local.active) throw StateError('Memory owner changed.');
    }
    return local;
  }

  bool get active =>
      identical(_vault, AccountVault.current) && _vault.permits(_userId);
  Map<String, dynamic> get _state {
    if (!active) throw StateError('Memory owner changed.');
    return Map<String, dynamic>.from(
      _box.get(_owner, defaultValue: const {}) as Map,
    );
  }

  int get _now => _clock().millisecondsSinceEpoch;
  String get revision => _state['revision'] as String? ?? 'initial';
  int get historySince => _state['historySince'] as int? ?? 0;
  Set<String> get hiddenHistory =>
      Set<String>.from(_state['hidden'] as List? ?? const []);
  bool get paused => _state['paused'] == true;
  bool get _serverLearning => _state['serverLearning'] == true;
  bool get chatLearning => !paused && _state['chatSince'] != null;
  bool get noteLearning => !paused && _state['noteSince'] != null;

  /// A general pause is non-destructive and also fences outstanding leases.
  /// Unlike disabling an individual learner it preserves its previous choices.
  static bool? pauseCommand(String text) {
    final match = RegExp(
      r'^(?:请你?|帮我)?(暂停|停用|关闭|禁用|关掉|恢复|开启|打开|启用)(?:我的)?(?:长期)?记忆(?:功能)?$',
    ).firstMatch(MemoryEvaluator.clean(text));
    if (match == null) return null;
    return const {'暂停', '停用', '关闭', '禁用', '关掉'}.contains(match[1]);
  }

  Future<void> setPaused(bool value) async {
    if (paused == value) return;
    final state = _state;
    state['paused'] = value;
    state.remove('receipt');
    state.remove('request');
    state.remove('digest');
    // Do not backfill the interval spent paused, including late chat replies.
    final now = _now;
    state['blockedBefore'] = now;
    if (!value) {
      if (state['chatSince'] != null) state['chatSince'] = now;
      if (state['noteSince'] != null) state['noteCursor'] = now;
    }
    await _commit(state, facts);
  }

  Map<String, MemoryFact> get facts {
    final data = _state['facts'] as Map? ?? const {};
    return {
      for (final e in data.entries)
        e.key as String: MemoryFact.fromMap(e.key as String, e.value as Map),
    };
  }

  static String _digest(String text) =>
      const Uuid().v5(Namespace.url.value, text);
  static bool usedBy(ChatMessageRecord record) => record.toolEvents.any(
    (e) => tools.any((tool) => e.contains('"tool":"$tool"')),
  );
  static bool isMemoryCommand(String text) {
    final s = MemoryEvaluator.clean(text);
    return _remember.hasMatch(s) ||
        _forget.hasMatch(s) ||
        _control.hasMatch(s) ||
        _listing.hasMatch(s.replaceFirst(RegExp(r'[？?]$'), ''));
  }

  /// Privacy controls must still work when hosted chat is out of quota.
  /// Leave ordinary personal questions and mixed tasks to the agent.
  static bool isManagementRequest(
    String text, {
    bool includeCapabilities = true,
  }) {
    if (text.length > 4000) return false;
    final s = MemoryEvaluator.clean(text);
    final q = s.replaceFirst(RegExp(r'[？?]+$'), '');
    return _listing.hasMatch(q) ||
        (includeCapabilities && _settings.hasMatch(q) && q != '你记得我吗') ||
        _control.hasMatch(s) ||
        (_forget.hasMatch(s) &&
            !MemoryEvaluator.isQuestion(s) &&
            !MemoryEvaluator.isNote(s));
  }

  /// Bind local commands to the original user and the current attempt, just
  /// like a leased tool. Never create a hosted run for a list or withdrawal.
  Future<({String tool, String text, bool succeeded})?> manage({
    required ChatMessageRecord attempt,
    required ChatRepository repository,
    required List<Article>? articles,
    required String device,
    String? historyEpoch,
    required void Function() guard,
    required bool chinese,
  }) async {
    final question = attempt.query ?? '';
    if (!isManagementRequest(question)) return null;
    final user = boundUser(repository, attempt);
    final request = attempt.aiRunRequestKey;
    if (user == null ||
        request == null ||
        request.isEmpty ||
        attempt.aiRunId != null ||
        attempt.role != ChatMessageRole.assistant) {
      throw StateError('Missing source for memory management.');
    }
    if (user.attachments.isNotEmpty ||
        user.attachmentContext != null ||
        user.attachmentIdsForCleanup.isNotEmpty) {
      return null;
    }
    void check() {
      guard();
      final live = repository.getMessage(attempt.id);
      if (!active ||
          live == null ||
          live.status != ChatMessageStatus.sending ||
          live.aiRunRequestKey != request ||
          live.aiRunId != null ||
          live.errorCode == 'hosted_cancel_requested' ||
          live.query != question ||
          boundUser(repository, live)?.id != user.id) {
        throw StateError('Inactive memory command.');
      }
    }

    check();
    final before = plan(question);
    if (before == null || !before.direct) return null;
    if (before.page != null) {
      if (noteLearning && articles == null) {
        throw StateError('Notes not ready.');
      }
      await maintain(
        repository: repository,
        articles: articles,
        device: device,
        guard: check,
      );
      check();
    }
    final action = plan(question);
    if (action == null ||
        !action.direct ||
        !(action.page != null ||
            action.control != null ||
            action.settings ||
            action.tool == 'forget_memory')) {
      return null;
    }
    final reply = await execute(
      question: question,
      tool: action.tool,
      revision: action.revision,
      requestId: request,
      guard: check,
      repository: repository,
      user: user,
      attempt: attempt,
      withdrawalScope: historyEpoch == null
          ? null
          : RecallScope(
              userId: _userId,
              deviceId: device,
              threadId: attempt.threadId,
              epoch: historyEpoch,
            ),
    );
    check();
    final value = reply['text'] as String? ?? '';
    final status = reply['status'];
    final text = switch (status) {
      'listed' =>
        chinese ? '我记得这些。\n\n$value' : 'Here is what I remember.\n\n$value',
      'settings' => value,
      'saved' =>
        chinese
            ? '$value。'
            : 'Automatic learning is enabled for future ${action.control == 'note' ? 'notes' : 'chats'}.',
      'forgotten' =>
        chinese
            ? '已忘记$value。原聊天和笔记仍然保留。'
            : action.control == null
            ? 'Forgotten on this device. Original chats and notes are unchanged.'
            : 'Automatic learning for ${action.control == 'note' ? 'notes' : 'chats'} is off. The learned items were removed.',
      'empty' => chinese ? '这件事我还没有印象。' : 'I don’t recall that yet.',
      'ambiguous' =>
        chinese
            ? '还不能确定是哪条记忆。请说得具体一些，这次没有修改。'
            : 'Which memory did you mean? Nothing was changed.',
      _ =>
        chinese
            ? '长期记忆已变化，这次操作没有执行。请重新确认。'
            : 'Memory changed. This request was not applied.',
    };
    return (
      tool: action.tool,
      text: text,
      succeeded: const {
        'settings',
        'listed',
        'saved',
        'forgotten',
        'empty',
      }.contains(status),
    );
  }

  static bool handlesReset(String text) {
    final command = MemoryEvaluator.clean(text);
    return _forget.hasMatch(command) &&
        _clear.hasMatch(command.replaceFirst(_forget, ''));
  }

  // The older conversation reset must not intercept a targeted withdrawal
  // or silently discard all history for an ambiguous command.
  static bool handlesWithdrawal(String text) =>
      handlesReset(text) ||
      RegExp(
            r'^(?:我的)?(?:目标|计划|偏好)$',
          ).hasMatch(MemoryEvaluator.clean(text).replaceFirst(_forget, '')) &&
          isManagementRequest(text);

  Future<void> _commit(
    Map<String, dynamic> state,
    Map<String, MemoryFact> entries, {
    String? forget,
    String? reset,
    bool fromSync = false,
  }) {
    if (!active) throw StateError('Memory owner changed.');
    if (!fromSync) _stageChanges(state, entries, forget: forget, reset: reset);
    state['revision'] = const Uuid().v4();
    state['facts'] = {for (final f in entries.values) f.key: f.toMap()};
    return _saveSyncState(state);
  }

  static bool _validChat(
    ChatMessageRecord answer,
    String owner,
    String device,
  ) {
    return answer.aiRunOwnerUserId == owner &&
        answer.aiRunOwnerDeviceId == device &&
        answer.role == ChatMessageRole.assistant &&
        answer.status == ChatMessageStatus.completed &&
        answer.aiRunId?.isNotEmpty == true &&
        answer.feedback != -1 &&
        !answer.isNoResult &&
        answer.errorCode == null &&
        // The source is the authenticated user turn, never retrieved text,
        // the answer or the tool payload. A search need not block learning.
        answer.query?.isNotEmpty == true &&
        !MemoryEvaluator.isNote(answer.query!) &&
        !isMemoryCommand(answer.query!);
  }

  /// Remembering a previous message is allowed only when the user explicitly
  /// points at the immediately preceding, same-device self disclosure.
  static final _noNote = RegExp(
    r'^(?:我)?(?:不想|不用|不要|无需|别)(?:创建|新建|写|建|做|存成|保存为)笔记[，,。 ]*(?:只想让你|只要|只需|只|请你?)?(?=(?:帮我)?记(?:住|一下|下来|下))|[，,。 ]+(?:我)?(?:不想|不用|不要|无需|别)(?:创建|新建|写|建|做|存成|保存为)笔记$',
  );
  static final _previous = RegExp(
    r'^(?:我不想创建笔记[，, ]*只想让你|不要创建笔记[，, ]*只要|请你?|帮我)?记住(?:我刚才说的(?:话)?|我上(?:一)?句(?:话)?|刚才那句(?:话)?|上面那句(?:话)?)?$',
  );
  String? previousDisclosure(
    String question,
    ChatRepository? repo,
    ChatMessageRecord attempt,
    String device,
  ) {
    if (repo == null || !_previous.hasMatch(MemoryEvaluator.clean(question))) {
      return null;
    }
    final thread = repo.getMessages(attempt.threadId);
    final index = thread.indexWhere((m) => m.id == attempt.id);
    if (index < 3) return null;
    final prior = thread[index - 2], user = thread[index - 3];
    if (prior.role != ChatMessageRole.assistant ||
        prior.status != ChatMessageStatus.completed ||
        prior.aiRunOwnerDeviceId != device ||
        prior.aiRunOwnerUserId != _userId ||
        prior.feedback == -1 ||
        user.role != ChatMessageRole.user ||
        user.content != prior.query ||
        user.attachments.isNotEmpty ||
        user.attachmentContext != null ||
        user.attachmentIdsForCleanup.isNotEmpty ||
        user.createdAt.millisecondsSinceEpoch <= historySince ||
        hiddenHistory.contains(user.id)) {
      return null;
    }
    final raw = MemoryEvaluator.clean(user.content.replaceFirst(_remember, ''));
    if (!RegExp(r'^(?:我|my |i )', caseSensitive: false).hasMatch(raw) ||
        MemoryEvaluator.evaluate(raw) == null) {
      return null;
    }
    return raw;
  }

  /// Suppress only matching historical turns. This runs on replacement or
  /// withdrawal, not on ordinary reads. Store opaque IDs, never erased values.
  void _hide(
    Map<String, dynamic> state,
    Iterable<MemoryFact> removed,
    ChatRepository? repo,
  ) {
    final old = removed.toList();
    if (old.isEmpty) return;
    if (repo is! ClientToolChatRepository) {
      state['historySince'] = _now;
      return;
    }
    final blocked = Set<String>.from(state['hidden'] as List? ?? const []);
    final needles = old.map((fact) => fact.text.toLowerCase()).toSet();
    for (final value in old) {
      blocked.addAll(value.support);
      if (value.questionId != null) blocked.add(value.questionId!);
      if (value.origin != null && value.source == 'chat') {
        blocked.add(value.origin!);
      }
    }
    for (final row in (repo as ClientToolChatRepository).visibleMessages) {
      final text = row.content.toLowerCase();
      if (needles.any(text.contains)) blocked.add(row.id);
      if (blocked.length > 2048) {
        state['historySince'] = _now;
        blocked.clear();
        break;
      }
    }
    state['hidden'] = blocked.toList();
  }

  /// Recheck the original source at the transport boundary. Forgetting a
  /// single subject need not invalidate all other in-flight conversations.
  bool permitsStatements(Iterable<RecallStatement> statements) {
    if (statements.isEmpty) return true;
    if (!active || !chatLearning) return false;
    final hidden = hiddenHistory;
    final since = historySince;
    return statements.every(
      (s) =>
          s.at.millisecondsSinceEpoch > since &&
          !hidden.contains(s.questionId) &&
          !hidden.contains(s.answerId),
    );
  }

  // Some personal facts are available only through their original chat.
  // Withdraw a literal subject with no model, no embedding and no copy of
  // the text. Never guess between different statements or withdraw a later
  // disclosure on retry of an old command.
  String? _withdrawStatement(
    Map<String, dynamic> state,
    String subject,
    RecallScope? scope,
    ChatRepository? repo,
    int? issued,
  ) {
    if (scope == null ||
        scope.userId != _userId ||
        scope.epoch == null ||
        repo == null ||
        issued == null ||
        !chatLearning ||
        subject.length < 2 ||
        subject.length > 80) {
      return 'empty';
    }
    final hidden = hiddenHistory;
    final since = historySince;
    final hits = scope
        .statements(repo, _clock(), forWithdrawal: true)
        .where(
          (s) =>
              s.kind != RecallKind.inquiry &&
              s.at.millisecondsSinceEpoch > since &&
              !hidden.contains(s.questionId) &&
              !hidden.contains(s.answerId) &&
              s.text.toLowerCase().contains(subject),
        )
        .toList();
    if (hits.isEmpty) return 'empty';
    if (hits.any((s) => s.at.millisecondsSinceEpoch > issued)) {
      return 'conflict';
    }
    if (hits.map((s) => s.text).toSet().length > 1) return 'ambiguous';
    for (final s in hits) {
      hidden.addAll([s.questionId, s.answerId]);
    }
    if (hidden.length > 2048) {
      state['historySince'] = _now;
      hidden.clear();
    }
    state['hidden'] = hidden.toList();
    return null;
  }

  static ChatMessageRecord? boundUser(
    ChatRepository repo,
    ChatMessageRecord answer,
  ) {
    final thread = repo.getMessages(answer.threadId);
    final index = thread.indexWhere((m) => m.id == answer.id);
    if (index <= 0) return null;
    final user = thread[index - 1];
    if (user.role != ChatMessageRole.user ||
        user.threadId != answer.threadId ||
        user.status != ChatMessageStatus.completed ||
        user.content != answer.query) {
      return null;
    }
    return user;
  }

  /// The only chat input to the learner is the matching first-party message,
  /// never assistant output. Called after a successful final repository write.
  static Future<void> observeAnswer(
    ChatRepository repo,
    ChatMessageRecord answer, {
    DateTime Function()? clock,
  }) async {
    final owner = answer.aiRunOwnerUserId, device = answer.aiRunOwnerDeviceId;
    if (answer.cloudAgent ||
        owner == null ||
        device == null ||
        !_validChat(answer, owner, device) ||
        !AccountVault.current.isBoxOpen(boxName)) {
      return;
    }
    final memory = await open(owner, clock: clock);
    final since = memory._state['chatSince'] as int?;
    if (memory.paused ||
        memory._serverLearning ||
        since == null ||
        answer.createdAt.millisecondsSinceEpoch <= since) {
      return;
    }
    final saved = repo.getMessage(answer.id);
    if (saved == null ||
        saved.query != answer.query ||
        !_validChat(saved, owner, device)) {
      return;
    }
    final user = boundUser(repo, answer);
    if (user == null ||
        user.createdAt.millisecondsSinceEpoch <= since ||
        user.attachments.isNotEmpty ||
        user.attachmentContext != null ||
        user.attachmentIdsForCleanup.isNotEmpty) {
      return;
    }
    final data = memory.facts;
    final state = memory._state;
    final pending = MemoryPatterns.observe(
      state: state,
      facts: data,
      text: user.content,
      thread: answer.threadId,
      user: user.id,
      answer: answer.id,
      at: answer.createdAt.millisecondsSinceEpoch,
      now: memory._now,
    );
    final merged = memory._merge(
      data,
      state,
      'chat',
      answer.id,
      answer.query!,
      answer.createdAt.millisecondsSinceEpoch,
      questionId: user.id,
      repository: repo,
    );
    final published =
        pending && memory._reconcilePatterns(state, data, repo, device);
    if (merged || published) {
      await memory._commit(state, data);
    } else if (pending && memory.active) {
      // An unconfirmed observation does not invalidate a concurrent read.
      await memory._box.put(memory._owner, state);
    }
  }

  bool _reconcilePatterns(
    Map<String, dynamic> state,
    Map<String, MemoryFact> entries,
    ChatRepository repo,
    String device,
  ) {
    if (state['patterns'] == null) return false;
    final before = entries.values.where((e) => e.source == 'pattern').toList();
    final changed = MemoryPatterns.reconcile(
      state: state,
      facts: entries,
      now: _now,
      limit: _limit,
      valid: (ref, code) {
        final record = repo.getMessage(ref['answer'] as String);
        final user = repo.getMessage(ref['user'] as String);
        return record != null &&
            user != null &&
            _validChat(record, _userId, device) &&
            record.threadId == ref['thread'] &&
            user.threadId == record.threadId &&
            repo.getThread(record.threadId) != null &&
            record.createdAt.millisecondsSinceEpoch == ref['at'] &&
            user.role == ChatMessageRole.user &&
            user.status == ChatMessageStatus.completed &&
            user.content == record.query &&
            user.attachments.isEmpty &&
            user.attachmentContext == null &&
            user.attachmentIdsForCleanup.isEmpty &&
            MemoryPatterns.choice(user.content) == code;
      },
    );
    if (changed) {
      _hide(state, before.where((f) => entries[f.key]?.text != f.text), repo);
    }
    return changed;
  }

  bool _merge(
    Map<String, MemoryFact> entries,
    Map<String, dynamic> state,
    String source,
    String id,
    String text,
    int at, {
    String? questionId,
    ChatRepository? repository,
  }) {
    if (at <= (state['blockedBefore'] as int? ?? 0) || at > _now) return false;
    var changed = false;
    for (final claim in MemoryEvaluator.learn(text)) {
      if (source == 'note' &&
          (state['withdrawn'] as List?)?.contains(
                _digest(jsonEncode([id, claim.text])),
              ) ==
              true) {
        continue;
      }
      final current = entries[claim.key];
      if (current != null && (current.explicit || current.at >= at)) continue;
      if (current == null && entries.length >= _limit) break;
      final fact = MemoryFact(
        claim.key,
        claim.text,
        claim.kind,
        source,
        at,
        origin: id,
        digest: _digest(text),
        questionId: questionId,
      );
      if (fact.expired(_now)) continue;
      MemoryPatterns.discard(state, claim.key);
      entries[claim.key] = fact;
      if (current != null && current.text != fact.text) {
        _hide(state, [current], repository);
      }
      changed = true;
    }
    return changed;
  }

  static bool _plainNote(Article a) =>
      a.source == SourcePlatform.local &&
      a.url.isEmpty &&
      !a.isLocalAttachment &&
      a.originalText.isEmpty &&
      a.localEditId == null &&
      a.notes.trim().isNotEmpty &&
      a.notes.length <= 4096;

  /// Do not run a second model per turn. Recheck at most the stored origins
  /// and process only changed note bodies after explicit opt-in. Missing source
  /// collections indicate a cold start, never a deletion.
  Future<void> maintain({
    required ChatRepository? repository,
    required List<Article>? articles,
    required String device,
    required void Function() guard,
  }) async {
    guard();
    final state = _state;
    final noteSince = state['noteSince'] as int?;
    if (paused) return;
    final remote = Set<String>.from(state['syncRemote'] as List? ?? const []);
    final notes = _serverLearning || noteSince == null || articles == null
        ? null
        : {
            for (final a in articles)
              if (a.createdAt.millisecondsSinceEpoch > noteSince &&
                  _plainNote(a))
                a.id: a,
          };
    final data = facts;
    final before = {...data};
    data.removeWhere((_, f) {
      if (f.explicit) return false;
      if (f.expired(_now)) return true;
      // A peer has portable messages, not the originating device lease.
      // Server-side source checks cover deletes, edits and negative feedback.
      if (remote.contains(f.key)) {
        if (f.source == 'chat') {
          final question = repository?.getMessage(f.questionId!);
          final answer = repository?.getMessage(f.origin!);
          return answer?.feedback == -1 ||
              (question != null && _digest(question.content) != f.digest);
        }
        if (f.source == 'note') {
          final note = articles?.where((a) => a.id == f.origin).firstOrNull;
          return note != null && _digest(note.notes) != f.digest;
        }
        return false;
      }
      if (f.source == 'pattern') return false;
      if (f.source == 'note') {
        if (notes == null) return false;
        final a = notes[f.origin];
        return a == null || _digest(a.notes) != f.digest;
      }
      if (repository == null) return false;
      final m = repository.getMessage(f.origin!);
      if (m != null) {
        final user = f.questionId == null
            ? boundUser(repository, m)
            : repository.getMessage(f.questionId!);
        if (user == null ||
            user.role != ChatMessageRole.user ||
            user.threadId != m.threadId ||
            user.content != m.query) {
          return true;
        }
      }
      if (m != null &&
          m.status == ChatMessageStatus.sending &&
          m.aiRunRequestKey?.isNotEmpty == true &&
          m.aiRunOwnerUserId == _userId &&
          m.aiRunOwnerDeviceId == device &&
          _digest(m.query ?? '') == f.digest) {
        return false;
      }
      // Recorded facts with an acknowledged remote version survive a
      // rotated device ID. Unverified local attempts stay device-bound.
      final synced =
          (state['syncVersions'] as Map?)?.containsKey(_id(f.key)) == true;
      return m == null ||
          !_validChat(
            m,
            _userId,
            synced ? (m.aiRunOwnerDeviceId ?? device) : device,
          ) ||
          _digest(m.query!) != f.digest;
    });
    var changed = before.length != data.length;
    if (changed) {
      _hide(
        state,
        before.values.where((f) => !data.containsKey(f.key)),
        repository,
      );
      state.remove('receipt');
      state.remove('request');
      state.remove('digest');
    }
    if (!_serverLearning &&
        repository != null &&
        _reconcilePatterns(state, data, repository, device)) {
      changed = true;
    }
    if (notes != null) {
      final cursor = state['noteCursor'] as int? ?? noteSince!;
      var next = cursor;
      for (final a in notes.values) {
        final at = a.updatedAt.millisecondsSinceEpoch;
        if (at <= cursor || at > _now) continue;
        next = at > next ? at : next;
        // A synchronized note is not a second independent disclosure.
        if (remote.isNotEmpty &&
            data.values.any(
              (fact) =>
                  remote.contains(fact.key) &&
                  fact.source == 'note' &&
                  fact.origin == a.id &&
                  fact.digest == _digest(a.notes),
            )) {
          continue;
        }
        if (_merge(
          data,
          state,
          'note',
          a.id,
          a.notes,
          at,
          repository: repository,
        )) {
          changed = true;
        }
      }
      if (next != cursor) {
        state['noteCursor'] = next;
        changed = true;
      }
    }
    if (changed) {
      guard();
      await _commit(state, data);
    }
  }

  MemoryPlan? plan(
    String question, {
    bool attachments = false,
    String? previous,
  }) {
    if (!active || question.trim().isEmpty || question.length > 4000) {
      return null;
    }
    final data = facts;
    final v = revision;
    final clean = MemoryEvaluator.clean(question);
    if (_previous.hasMatch(clean) && previous == null) {
      return MemoryPlan(
        'remember',
        v,
        direct: !attachments,
        failure: 'ambiguous',
      );
    }
    final normalized = clean.replaceFirst(_noNote, '');
    final raw = _previous.hasMatch(clean)
        ? '记住$previous'
        : _remember.hasMatch(normalized)
        ? normalized
        : clean;
    var q = raw.replaceFirst(RegExp(r'[？?]+$'), '').trim();
    MemoryPlan fail(String tool, [String reason = 'denied']) =>
        MemoryPlan(tool, v, direct: !attachments, failure: reason);
    if (_settings.hasMatch(q) && q != '你记得我吗') {
      return MemoryPlan('recall', v, direct: !attachments, settings: true);
    }
    if (paused && !_forget.hasMatch(raw)) {
      if (isMemoryCommand(raw) ||
          _bareRecall.hasMatch(q) ||
          (MemoryRetriever.profileQuestion.hasMatch(q) &&
              MemoryEvaluator.isQuestion(raw) &&
              !_task.hasMatch(q))) {
        return MemoryPlan('recall', v, direct: !attachments, settings: true);
      }
      return null;
    }
    final control = _control.firstMatch(raw);
    if (control != null) {
      final enable = RegExp(r'开启|启用|打开|允许').hasMatch(control[1]!);
      final source = control[2] == '笔记' ? 'note' : 'chat';
      return MemoryPlan(
        enable ? 'remember' : 'forget_memory',
        v,
        direct: !attachments,
        control: source,
      );
    }
    final listing = _listing.firstMatch(q);
    if (listing != null) {
      return MemoryPlan(
        'recall',
        v,
        direct: !attachments,
        page: int.tryParse(listing[1] ?? '1') ?? 0,
      );
    }
    final del = _forget.firstMatch(raw);
    if (del != null &&
        !MemoryEvaluator.isQuestion(raw) &&
        !MemoryEvaluator.isNote(raw)) {
      final target = raw.substring(del.end).trim();
      if (_clear.hasMatch(target)) {
        if ((target == '记忆' || target == '我的记忆') && !del[0]!.contains('清空')) {
          return fail('forget_memory', 'ambiguous');
        }
        return MemoryPlan(
          'forget_memory',
          v,
          direct: !attachments,
          target: _all,
        );
      }
      final key = MemoryEvaluator.canonical(target);
      if (key.isNotEmpty &&
          (del[0]!.contains('忘') ||
              del[0]!.contains('记') ||
              q.contains('记忆') ||
              q.toLowerCase().contains('forget'))) {
        final matches = data.values
            .where(
              (f) => f.key.contains(key) || f.text.toLowerCase().contains(key),
            )
            .toList();
        if (data.containsKey(key) ||
            (_state['patterns'] as Map?)?.containsKey(key) == true ||
            key == MemoryEvaluator.name ||
            key == '城市' ||
            key == MemoryEvaluator.alias) {
          return MemoryPlan(
            'forget_memory',
            v,
            direct: !attachments,
            target: key,
          );
        }
        if (matches.length == 1) {
          return MemoryPlan(
            'forget_memory',
            v,
            direct: !attachments,
            target: matches.single.key,
          );
        }
        if (matches.isNotEmpty) return fail('forget_memory', 'ambiguous');
        if (del[0]!.contains('忘') ||
            q.contains('记忆') ||
            q.toLowerCase().contains('forget')) {
          if (key.length < 2 || key.length > 80) {
            return fail('forget_memory', 'empty');
          }
          return MemoryPlan(
            'forget_memory',
            v,
            direct: !attachments,
            target: key,
          );
        }
      }
    }
    if (paused) return null;
    final explicit = raw.startsWith('你记得') || raw.startsWith('你还记得')
        ? null
        : _remember.firstMatch(raw);
    final body = explicit == null ? raw : raw.substring(explicit.end).trim();
    final split = _more.firstMatch(body);
    final part = MemoryEvaluator.clean(
      split == null ? body : body.substring(0, split.start),
    );
    final direct = split == null && !attachments;
    final request = explicit != null && !MemoryEvaluator.isQuestion(part);
    MemoryPlan? consider;
    String? task;
    if (!_serverLearning &&
        !request &&
        !attachments &&
        !MemoryEvaluator.isNote(raw) &&
        chatLearning &&
        !MemoryEvaluator.isDurableStyle(part) &&
        !MemoryEvaluator.isEdit(part)) {
      final assessment = MemoryEvaluator.assess(raw);
      final candidates = assessment.claims;
      final candidate = assessment.candidate;
      if (candidates.isNotEmpty || candidate != null) {
        task = assessment.remaining;
      }
      if (direct &&
          task == '' &&
          candidate == null &&
          candidates.isNotEmpty &&
          candidates.map((c) => c.key).toSet().length == candidates.length &&
          candidates.every(
            (c) =>
                c.key != MemoryEvaluator.alias && data[c.key]?.explicit != true,
          )) {
        return MemoryPlan(
          candidates.any((c) => data.containsKey(c.key))
              ? 'update_memory'
              : 'remember',
          v,
          direct: true,
          automatic: true,
          claims: candidates,
        );
      }
      if (candidate != null) {
        final existing = data[candidate.key];
        if (existing?.explicit != true && existing?.text != candidate.text) {
          final start = question.trim().indexOf(candidate.text);
          if (start >= 0) {
            consider = MemoryPlan(
              'remember',
              v,
              direct: false,
              optional: true,
              automatic: true,
              clauseStart: MemoryEvaluator.standalone(raw) ? null : start,
              claims: [candidate],
            );
          }
        }
      }
    }
    if (!MemoryEvaluator.isNote(part) &&
        !MemoryEvaluator.excludesMemory(raw) &&
        !MemoryEvaluator.isQuestion(part)) {
      final edit = MemoryEvaluator.isEdit(part);
      final parsed = MemoryEvaluator.evaluate(part, explicit: true);
      final correcting =
          parsed != null &&
          data.containsKey(parsed.key) &&
          (edit || RegExp(r'其实|更正|说错了|不对|现在|改为|改名|不再|已经').hasMatch(part));
      if (!request &&
          direct &&
          parsed?.key == MemoryEvaluator.name &&
          !edit &&
          !correcting &&
          !chatLearning) {
        return MemoryPlan(
          'recall',
          v,
          direct: true,
          introduction: parsed!.text,
        );
      }
      final address =
          parsed?.key == MemoryEvaluator.alias ||
          RegExp(
            r'^我改名(?:叫|为|成)[^，,]{1,48}[，,]\s*(?:以后)?(?:请)?叫我',
          ).hasMatch(part);
      final write =
          request ||
          correcting ||
          address ||
          MemoryEvaluator.isDurableStyle(part) ||
          (edit && parsed?.key == MemoryEvaluator.name);
      if (write) {
        final chunks = part
            .replaceFirst(RegExp(r'^我改名了[，, ]+(?=(?:以后)?(?:叫我|我叫|我现在叫))'), '')
            .split(
              RegExp(
                r'[，,。；;]\s*(?=(?:我(?:的|叫|喜欢|爱|偏好|不|习惯|住在|目前|正在|最)|以后|my |i ))',
                caseSensitive: false,
              ),
            );
        final claims = <String, MemoryClaim>{};
        if (chunks.length > 5) return fail('remember');
        for (final chunk in chunks) {
          final claim = MemoryEvaluator.evaluate(chunk, explicit: true);
          if (claim == null || claims.containsKey(claim.key)) {
            return fail('remember');
          }
          claims[claim.key] = claim;
        }
        final update = claims.keys.any(data.containsKey);
        return MemoryPlan(
          update ? 'update_memory' : 'remember',
          v,
          direct: direct,
          claims: claims.values.toList(),
        );
      }
    }
    // A request that was declined for privacy must not become a note proposal.
    if (request && !MemoryEvaluator.isNote(part)) return fail('remember');
    if (MemoryEvaluator.excludesMemory(raw) ||
        mentionsOtherPerson(q) ||
        RegExp(r'不要使用|别用记忆|不参考|不要参考|不使用记忆|别参考').hasMatch(raw)) {
      return null;
    }
    if (task != null) {
      q = task.replaceFirst(RegExp(r'[？?]+$'), '').trim();
      if (q.isEmpty) return consider;
    }
    // A city of study, hometown or destination is not the user's residence.
    // After withdrawal don't fall back to a similar field or old chat.
    if (MemoryRetriever.residenceQuestion.hasMatch(q)) {
      return MemoryPlan(
        'recall',
        v,
        direct: !attachments,
        target: '城市',
        evidence: data['城市']?.evidence,
      );
    }
    // Ask about an exact user-defined field without guessing from a
    // related topic or treating a verified personal fact as general knowledge.
    final field = RegExp(
      r'^(?:请问|你还记得|告诉我)?我的([^，。！？,!?]{1,22}?)(?:是什么|叫啥|叫什么|是啥|在哪(?:里|儿)?|是哪(?:个|座)?城市)(?:吗|呀|啊|呢)?$',
    ).firstMatch(q);
    if (field != null && !_task.hasMatch(q)) {
      final key = MemoryEvaluator.canonical(field[1]!);
      final exact = data[key];
      if (exact != null && !exact.identity) {
        return MemoryPlan(
          'recall',
          v,
          direct: !attachments,
          target: key,
          evidence: exact.evidence,
        );
      }
    }
    final aboutName = MemoryRetriever.identity.hasMatch(q);
    final bare = _bareRecall.hasMatch(q);
    final aboutSelf = MemoryRetriever.profileQuestion.hasMatch(q);
    final relevant =
        aboutName ||
        bare ||
        aboutSelf ||
        MemoryRetriever.greeting.hasMatch(q) ||
        MemoryRetriever.contextual.hasMatch(q) ||
        RegExp(r'我|自己|\b(my|me|i)\b', caseSensitive: false).hasMatch(q);
    final isolated =
        direct &&
        task == null &&
        !_task.hasMatch(q) &&
        !MemoryEvaluator.isNote(q);
    final pastQuestion =
        RegExp(
          r'^(?:你还记得)?我(?:之前|上次|以前|先前|当时|曾经).{0,56}(?:什么|哪|谁|几|多少|怎么说)',
        ).hasMatch(q) &&
        !RegExp(r'文章|网页|笔记|收藏|资料|搜|查|文件|保存的|推荐|根据|计划一下').hasMatch(q);
    final personalQuestion =
        bare ||
        pastQuestion ||
        ((aboutName || aboutSelf) &&
            MemoryEvaluator.isQuestion(raw) &&
            RegExp(
              r'名字|姓名|称呼|我住|我(?:是)?做(?:什么|哪)|我的(?:生日|专业|职业|工作|目标|家乡|项目|计划|宠物|偏好|回答风格|回答方式|称呼|昵称|饮品甜度|常用语言|城市|母语)|我(?:最|平时|通常|一般)?(?:喜欢|爱喝|爱吃|偏好|习惯|喝|点|吃)',
            ).hasMatch(q));
    final ranked = MemoryRetriever.rank(q, data.values).where(
      (item) =>
          (relevant || item.kind == 'style') &&
          (!aboutName || !bare || item.identity) &&
          (!personalQuestion ||
              item.kind != 'style' ||
              RegExp(r'回答风格|回答方式|回复方式').hasMatch(q)),
    );
    final excerpt = MemoryRetriever.excerpt(ranked);
    if (consider != null &&
        !personalQuestion &&
        !aboutName &&
        !aboutSelf &&
        !MemoryRetriever.contextual.hasMatch(q)) {
      return consider;
    }
    if (excerpt.isNotEmpty || bare || aboutName || personalQuestion) {
      return MemoryPlan(
        'recall',
        v,
        direct: isolated && personalQuestion,
        evidence: excerpt,
      );
    }
    if (consider != null) return consider;
    if (data.isNotEmpty &&
        task == null &&
        (aboutSelf || MemoryRetriever.contextual.hasMatch(q)) &&
        MemoryEvaluator.evaluate(raw) == null &&
        !MemoryEvaluator.isNote(q) &&
        !MemoryEvaluator.isUnsafe(q)) {
      return MemoryPlan('recall', v, direct: false, optional: true);
    }
    return null;
  }

  static Map<String, dynamic> result(String status, [String text = '']) => {
    'schemaVersion': 1,
    'status': status,
    'truncated': false,
    if (text.isNotEmpty) 'text': text,
  };
  static bool validResult(String tool, Map<String, dynamic> value) {
    final status = value['status'], text = value['text'];
    if (!tools.contains(tool) ||
        value['schemaVersion'] != 1 ||
        value['truncated'] != false ||
        !value.keys.every(
          (k) => const {
            'schemaVersion',
            'status',
            'truncated',
            'text',
          }.contains(k),
        )) {
      return false;
    }
    if (const {
      'denied',
      'empty',
      'conflict',
      'full',
      'ambiguous',
    }.contains(status)) {
      return !value.containsKey('text');
    }
    if (text is! String ||
        text.trim().isEmpty ||
        text.length > 3200 ||
        RegExp(
          r'[\x00-\x09\x0b-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]',
        ).hasMatch(text)) {
      return false;
    }
    return status ==
            const {
              'recall': 'found',
              'forget_memory': 'forgotten',
              'remember': 'saved',
              'update_memory': 'updated',
            }[tool] ||
        tool == 'recall' &&
            (status == 'listed' ||
                status == 'settings' ||
                status == 'introduction');
  }

  bool receiptCurrent(String tool, String requestId, String expected) {
    if (!active) return false;
    if (tool == 'recall') return revision == expected;
    final state = _state;
    return state['request'] == requestId && state['tool'] == tool;
  }

  Future<Map<String, dynamic>> execute({
    required String question,
    required String tool,
    required String revision,
    required String requestId,
    required void Function() guard,
    DeviceEmbeddingService? embedding,
    ChatMessageRecord? attempt,
    ChatRepository? repository,
    ChatMessageRecord? user,
    RecallScope? withdrawalScope,
    bool attachments = false,
  }) async {
    guard();
    if (!active || requestId.isEmpty || !tools.contains(tool)) {
      return result('denied');
    }
    final state = _state;
    final fingerprint = _digest(jsonEncode([tool, question, revision]));
    if (state['request'] == requestId) {
      if (state['digest'] != fingerprint) return result('denied');
      return Map<String, dynamic>.from(state['receipt'] as Map);
    }
    if (revision != this.revision) return result('conflict');
    final p = plan(
      question,
      attachments: attachments,
      previous: attempt == null
          ? null
          : previousDisclosure(
              question,
              repository,
              attempt,
              attempt.aiRunOwnerDeviceId ?? '',
            ),
    );
    if (p == null || p.tool != tool) return result('denied');
    if (p.failure != null) return result(p.failure!);
    final data = facts;
    if (tool == 'recall') {
      if (p.introduction != null) {
        return result('introduction', p.introduction!);
      }
      if (p.settings) {
        if (paused) {
          return result('settings', '长期记忆已暂停，这次没有使用或添加记忆。说“恢复长期记忆”可以恢复之前的设置。');
        }
        return result(
          'settings',
          '可以。我能在当前账号里跨对话记住信息。两台设备都完成云同步后，就能共用长期记忆。你可以说“记住我最喜欢的颜色是蓝色”“查看长期记忆”“忘记我的颜色偏好”。\n\n'
              '聊天自动记忆目前${chatLearning ? "已开启" : "已关闭"}，笔记自动记忆${noteLearning ? "已开启" : "已关闭"}。'
              '说“这次不要记”可跳过本次学习。“暂停长期记忆”会保留既有条目并停止使用，之后可说“恢复长期记忆”。'
              '说“关闭自动记忆”会停止本机聊天学习，移除的自动记忆会随账号同步。说“开启自动记忆”或“开启笔记自动记忆”可以分别开启。',
        );
      }
      if (p.page != null) {
        final page = p.page!;
        if (page < 1 || page > 10 || data.length <= (page - 1) * _pageSize) {
          return result('empty');
        }
        final items = data.values.toList()
          ..sort((a, b) => b.at.compareTo(a.at));
        final rows = items
            .skip((page - 1) * _pageSize)
            .take(_pageSize)
            .map((e) => '• ${e.evidence}')
            .toList();
        if (data.length > page * _pageSize) rows.add('下一页：查看长期记忆第${page + 1}页');
        return result('listed', rows.join('\n'));
      }
      var evidence = p.evidence ?? '';
      if (evidence.isEmpty &&
          !p.direct &&
          p.target == null &&
          embedding != null &&
          !MemoryRetriever.identity.hasMatch(question) &&
          !MemoryEvaluator.isUnsafe(question)) {
        evidence = await MemoryRetriever.semantic(
          question,
          data.values,
          embedding,
        ).timeout(const Duration(seconds: 2), onTimeout: () => '');
        guard();
        if (!active || revision != this.revision) return result('conflict');
      }
      return evidence.isEmpty ? result('empty') : result('found', evidence);
    }
    // Retries retain their original creation time but get a new run and a
    // fresh revision. A valid new lease must not resurrect an older request.
    final issued = (user ?? attempt)?.createdAt.millisecondsSinceEpoch;
    if (issued != null &&
        (issued <= (state['blockedBefore'] as int? ?? 0) ||
            (p.control != null &&
                issued <= (state['${p.control}ControlAt'] as int? ?? 0)) ||
            p.claims.any((claim) => (data[claim.key]?.at ?? 0) > issued) ||
            tool == 'forget_memory' &&
                data.values.any(
                  (fact) =>
                      (p.control != null ||
                          p.target == _all ||
                          p.target == fact.key) &&
                      fact.at > issued,
                ))) {
      return result('conflict');
    }
    final now = _now;
    late Map<String, dynamic> receipt;
    if (p.control != null) {
      state['${p.control}ControlAt'] = now;
      final key = '${p.control}Since';
      final label = p.control == 'chat' ? '聊天' : '笔记';
      if (tool == 'remember') {
        state[key] ??= now;
        receipt = result('saved', '已开启$label自动记忆，只从今后的$label中学习稳定的自述');
      } else {
        state.remove(key);
        if (p.control == 'note') state.remove('noteCursor');
        if (p.control == 'chat') state.remove('patterns');
        bool selected(MemoryFact f) =>
            f.source == p.control ||
            (p.control == 'chat' && f.source == 'pattern');
        _hide(state, data.values.where(selected), repository);
        data.removeWhere((_, f) => selected(f));
        receipt = result('forgotten', '从$label自动学到的内容，并关闭了$label自动记忆');
      }
    } else if (tool == 'forget_memory') {
      final erased = data.values
          .where((f) => p.target == _all || p.target == f.key)
          .toList();
      final withdrawn = Set<String>.from(
        state['withdrawn'] as List? ?? const [],
      );
      for (final fact in erased.where((f) => f.source == 'note')) {
        withdrawn.add(_digest(jsonEncode([fact.origin, fact.text])));
      }
      state['withdrawn'] = withdrawn.toList();
      var withdrewExcerpt = false;
      if (p.target == _all) {
        data.clear();
        state.remove('patterns');
        state['historySince'] = now;
        state.remove('hidden');
      } else if (data.remove(p.target) == null &&
          (state['patterns'] as Map?)?.containsKey(p.target) != true) {
        if (p.target == '城市') return result('empty');
        final failure = _withdrawStatement(
          state,
          p.target!,
          withdrawalScope,
          repository,
          issued,
        );
        if (failure != null) return result(failure);
        withdrewExcerpt = true;
      }
      if (p.target != _all) {
        MemoryPatterns.discard(state, p.target!);
        _hide(state, erased, repository);
      }
      state['blockedBefore'] = now;
      receipt = result(
        'forgotten',
        p.target == _all
            ? '全部长期记忆'
            : withdrewExcerpt
            ? '指定的话题，之后不会再引用相关原话'
            : '指定的长期记忆',
      );
    } else {
      if (p.claims.isEmpty) return result('denied');
      if (p.automatic &&
          (_serverLearning ||
              attempt == null ||
              attempt.query != question ||
              attempt.aiRunOwnerUserId != _userId ||
              attempt.aiRunRequestKey != requestId ||
              attempt.aiRunId == null ||
              attempt.status != ChatMessageStatus.sending ||
              attempt.createdAt.millisecondsSinceEpoch <=
                  (state['chatSince'] as int))) {
        return result('denied');
      }
      final lines = <String>[];
      final replaced = <MemoryFact>[];
      for (final claim in p.claims) {
        if (data.length >= _limit && !data.containsKey(claim.key)) {
          return result('full');
        }
        final fact = MemoryFact(
          claim.key,
          claim.text,
          claim.kind,
          p.automatic ? 'chat' : 'explicit',
          p.automatic ? attempt!.createdAt.millisecondsSinceEpoch : now,
          origin: p.automatic ? attempt!.id : null,
          digest: p.automatic ? _digest(question) : null,
          questionId: p.automatic ? user?.id : null,
        );
        final old = data[claim.key];
        if (old != null && old.text != fact.text) replaced.add(old);
        MemoryPatterns.discard(state, claim.key);
        data[claim.key] = fact;
        lines.add(fact.line);
      }
      _hide(state, replaced, repository);
      receipt = result(
        tool == 'remember' ? 'saved' : 'updated',
        lines.join('，'),
      );
    }
    if (!validResult(tool, receipt)) return result('denied');
    state.addAll({
      'request': requestId,
      'tool': tool,
      'receipt': receipt,
      'digest': fingerprint,
    });
    guard();
    await _commit(
      state,
      data,
      forget: tool == 'forget_memory' && p.control == null ? p.target : null,
      reset: tool == 'forget_memory' ? p.control : null,
    );
    return receipt;
  }
}
