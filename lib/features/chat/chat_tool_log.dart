import 'dart:convert';

import '../../data/services/hosted_agent_service.dart';
import '../../data/services/long_term_memory.dart';

enum ChatToolState { started, completed, failed }

/// Public activity metadata only. Never store model reasoning, raw arguments,
/// device references, results, or server errors in the activity log.
class ChatToolCall {
  const ChatToolCall({
    required this.tool,
    required this.state,
    this.callId,
    this.query,
    this.sourceCount,
  });

  final String tool;
  final ChatToolState state;
  final String? callId;
  final String? query;
  final int? sourceCount;

  String encode() => jsonEncode({
    'tool': tool,
    'state': state.name,
    'callId': ?callId,
    'query': ?query,
    'sourceCount': ?sourceCount,
  });
}

/// A call keeps its original position when a parallel call finishes first.
/// Live SSE, recovery and saved chat history share the same reconciliation.
class ChatToolLog {
  ChatToolLog([Iterable<String> saved = const []]) {
    for (final raw in saved) {
      try {
        final data = jsonDecode(raw);
        if (data is! Map<String, dynamic>) continue;
        final state = switch (data['state']) {
          'started' => ChatToolState.started,
          'completed' => ChatToolState.completed,
          'failed' => ChatToolState.failed,
          _ => null,
        };
        if (state != null) _put(data, state, restoring: true);
      } on FormatException {
        // One damaged record must not block a conversation from resuming.
      }
    }
  }

  final _calls = <ChatToolCall>[];
  final _byId = <String, int>{};
  List<ChatToolCall> get calls => List.unmodifiable(_calls);
  List<String>? _encoded;
  List<String> get encoded =>
      _encoded ??= List.unmodifiable(_calls.map((call) => call.encode()));

  bool record(HostedAgentEvent event) {
    // The device receipt finishes a search even if it found nothing. An
    // automatic preflight has no model-issued tool.call.started event.
    if (event.type == 'client_tool.completed') {
      final tool = event.data['tool'];
      final id = _text(event.data['callId']);
      if (id == null ||
          (tool != 'memory_search' &&
              tool != 'local_search' &&
              tool != 'read_article' &&
              !LongTermMemory.tools.contains(tool) &&
              tool != 'list_notes' &&
              tool != 'read_note' &&
              tool != 'list_note_folders' &&
              tool != 'propose_note')) {
        return false;
      }
      return _put({'tool': tool, 'callId': id}, ChatToolState.completed);
    }
    final state = switch (event.type) {
      'tool.call.started' => ChatToolState.started,
      'tool.call.completed' => ChatToolState.completed,
      'tool.call.failed' => ChatToolState.failed,
      _ => null,
    };
    return state != null && _put(event.data, state);
  }

  static String? _text(Object? value) =>
      value is String && value.trim().isNotEmpty ? value.trim() : null;

  bool _put(
    Map<String, dynamic> data,
    ChatToolState state, {
    bool restoring = false,
  }) {
    final tool = _text(data['tool']);
    if (tool == null) return false;
    final id = _text(data['callId']);
    int? index = _byId[id];
    // Older pending messages did not persist their IDs. Only consume one
    // unresolved legacy entry; never coalesce multiple calls by tool name.
    if (!restoring && index == null && state != ChatToolState.started) {
      final legacy = _calls.indexWhere(
        (call) =>
            call.callId == null &&
            call.state == ChatToolState.started &&
            call.tool == tool,
      );
      if (legacy >= 0) index = legacy;
    }
    final prior = index == null ? null : _calls[index];
    if (prior != null &&
        (prior.tool != tool || prior.state != ChatToolState.started)) {
      return false;
    }
    final sources = data['sourceCount'];
    final call = ChatToolCall(
      tool: tool,
      callId: id,
      state: state,
      query: tool == 'web_search' ? _text(data['query']) ?? prior?.query : null,
      sourceCount:
          state == ChatToolState.completed &&
              sources is num &&
              sources.isFinite &&
              sources >= 1
          ? sources.toInt()
          : null,
    );
    if (id != null) _byId[id] = index ?? _calls.length;
    if (index == null) {
      _calls.add(call);
    } else {
      _calls[index] = call;
    }
    _encoded = null;
    return true;
  }
}
