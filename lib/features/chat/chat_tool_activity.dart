import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../shared/utils/locale_strings.dart';
import 'chat_tool_log.dart';
import 'chat_working_indicator.dart';

/// One stable line above the answer. The sheet receives updates while it is
/// open, even when the assistant switches from calling tools to writing.
class ChatToolActivity extends StatefulWidget {
  const ChatToolActivity({
    super.key,
    required this.events,
    required this.pending,
    required this.waiting,
    required this.strings,
  });

  final List<String> events;
  final bool pending;
  final bool waiting;
  final LocaleStrings strings;

  @override
  State<ChatToolActivity> createState() => _ChatToolActivityState();
}

class _ChatToolActivityState extends State<ChatToolActivity> {
  late _Activity activity = _read();
  final _updates = StreamController<_Activity>.broadcast();

  _Activity _read() => _Activity(
    // Personal recall is part of answering. Keep its event for privacy and
    // history checks, while showing changes and other tools normally.
    ChatToolLog(
      widget.events,
    ).calls.where((call) => call.tool != 'recall').toList(),
    widget.pending,
    widget.strings.isChinese,
  );

  @override
  void didUpdateWidget(ChatToolActivity oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pending != widget.pending ||
        oldWidget.strings != widget.strings ||
        !listEquals(oldWidget.events, widget.events)) {
      activity = _read();
      _updates.add(activity);
    }
  }

  @override
  void dispose() {
    _updates.close();
    super.dispose();
  }

  void _showDetails() {
    showModalBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (_) => StreamBuilder<_Activity>(
        stream: _updates.stream,
        initialData: activity,
        builder: (_, snapshot) => _ToolSheet(activity: snapshot.requireData),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final enabled = activity.calls.isNotEmpty;
    if (!enabled && !widget.waiting) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final active = activity.active;
    final status = active != null
        ? ChatWorkStage.gathering
        : enabled
        ? ChatWorkStage.organizing
        : ChatWorkStage.thinking;

    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        key: const ValueKey('chat-tool-activity'),
        onTap: enabled ? _showDetails : null,
        borderRadius: BorderRadius.circular(12),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: enabled ? 48 : 0),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Flexible(
                child: widget.waiting
                    ? ChatWorkingIndicator(
                        strings: widget.strings,
                        stage: status,
                        activityLabel: active == null
                            ? null
                            : activity.label(active).progress,
                      )
                    : _Summary(activity: activity),
              ),
              if (enabled)
                Flexible(
                  child: Semantics(
                    label: activity.hint,
                    excludeSemantics: true,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 26),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              activity.count,
                              textAlign: TextAlign.end,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: _ocean(scheme),
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(width: 2),
                          Icon(
                            Icons.chevron_right_rounded,
                            size: 17,
                            color: _ocean(scheme),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Summary extends StatelessWidget {
  const _Summary({required this.activity});
  final _Activity activity;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.onSurface.withValues(alpha: 0.76);
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 26),
      child: Row(
        children: [
          SizedBox(
            width: 26,
            child: Icon(
              activity.icon,
              size: 18,
              color: _ocean(theme.colorScheme),
            ),
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              activity.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(color: color),
            ),
          ),
        ],
      ),
    );
  }
}

typedef _ToolLabel = ({
  IconData icon,
  String name,
  String progress,
  String group,
});

class _Activity {
  _Activity(this.calls, this.pending, this.zh);
  final List<ChatToolCall> calls;
  final bool pending;
  final bool zh;
  late final ChatToolCall? active = pending
      ? calls.reversed
            .where((c) => c.state == ChatToolState.started)
            .firstOrNull
      : null;

  String get count {
    final n = calls.length;
    if (zh) return '$n 次调用';
    return n == 1 ? '1 call' : '$n calls';
  }

  String get total {
    final n = calls.length;
    if (calls.every((call) => call.state == ChatToolState.completed)) {
      return zh ? '已完成 $n 次' : '$count completed';
    }
    return zh ? '共 $n 次' : count;
  }

  String get hint {
    final details = zh ? '查看调用详情' : 'View tool activity';
    return '$details${zh ? '，' : ', '}$count';
  }

  late final bool sameTool = calls.every((c) => c.tool == calls.first.tool);
  IconData get icon =>
      sameTool ? label(calls.first).icon : Icons.layers_outlined;
  String get title {
    if (active != null) return label(active!).progress;
    if (sameTool) return label(calls.first).name;
    final groups = calls.map((c) => label(c).group).toSet();
    return groups.join(zh ? '、' : ' · ');
  }

  _ToolLabel label(ChatToolCall call) {
    final memory = zh ? '记忆库' : 'Memory';
    final files = zh ? '附件' : 'Files';
    _ToolLabel item(
      IconData icon,
      String cn,
      String en,
      String doing,
      String group,
    ) => (
      icon: icon,
      name: zh ? cn : en,
      progress: zh ? '正在$cn…' : '$doing…',
      group: group,
    );

    return switch (call.tool) {
      'read_url' => item(
        Icons.language_rounded,
        '阅读网页',
        'Read web page',
        'Reading web page',
        zh ? '网页' : 'Web',
      ),
      'web_search' => item(
        Icons.public_rounded,
        '联网搜索',
        'Web search',
        'Searching the web',
        zh ? '网页' : 'Web',
      ),
      'remember' => item(
        Icons.bookmark_add_outlined,
        '保存长期记忆',
        'Save memory',
        'Saving memory',
        memory,
      ),
      'update_memory' => item(
        Icons.edit_outlined,
        '更新长期记忆',
        'Update memory',
        'Updating memory',
        memory,
      ),
      'forget_memory' => item(
        Icons.bookmark_remove_outlined,
        '忘记个人信息',
        'Forget memory',
        'Forgetting memory',
        memory,
      ),
      'memory_search' || 'local_search' => item(
        Icons.manage_search_rounded,
        '检索记忆',
        'Memory search',
        'Searching memories',
        memory,
      ),
      'read_article' => item(
        Icons.article_outlined,
        '阅读文章',
        'Read article',
        'Reading an article',
        memory,
      ),
      'list_notes' => item(
        Icons.notes_rounded,
        '查找笔记',
        'Find notes',
        'Finding notes',
        memory,
      ),
      'read_note' => item(
        Icons.edit_note_rounded,
        '阅读笔记',
        'Read note',
        'Reading a note',
        memory,
      ),
      'list_note_folders' => item(
        Icons.folder_open_rounded,
        '查看文件夹',
        'List folders',
        'Checking folders',
        memory,
      ),
      'propose_note' => item(
        Icons.draw_outlined,
        '拟定笔记修改',
        'Draft note changes',
        'Drafting changes',
        memory,
      ),
      'read_xlsx' => item(
        Icons.table_chart_outlined,
        '读取表格',
        'Read spreadsheet',
        'Reading a spreadsheet',
        files,
      ),
      'search_xlsx' => item(
        Icons.table_view_outlined,
        '搜索表格',
        'Search spreadsheet',
        'Searching a spreadsheet',
        files,
      ),
      'read_pdf' => item(
        Icons.picture_as_pdf_outlined,
        '阅读 PDF',
        'Read PDF',
        'Reading a PDF',
        files,
      ),
      'search_pdf' => item(
        Icons.find_in_page_outlined,
        '搜索 PDF',
        'Search PDF',
        'Searching a PDF',
        files,
      ),
      'read_docx' => item(
        Icons.description_outlined,
        '阅读文档',
        'Read document',
        'Reading a document',
        files,
      ),
      'search_docx' => item(
        Icons.find_in_page_outlined,
        '搜索文档',
        'Search document',
        'Searching a document',
        files,
      ),
      _ => item(
        Icons.extension_outlined,
        '调用工具',
        'Tool activity',
        'Using a tool',
        zh ? '其他工具' : 'Tools',
      ),
    };
  }
}

Color _ocean(ColorScheme scheme) => Color.lerp(
  scheme.onSurface,
  scheme.primary,
  scheme.brightness == Brightness.dark ? 0.91 : 0.53,
)!;

/// Group reads by tool and outcome, never by the search query. Within each
/// group, keep every query paired with the sources from that call alone.
typedef _ToolRow = ({ChatToolCall call, int? count});

List<_ToolRow> _rows(List<ChatToolCall> calls) {
  final groups = <(ChatToolState, String), List<ChatToolCall>>{};
  for (final call in calls.reversed) {
    (groups[(call.state, call.tool)] ??= []).add(call);
  }
  return [
    for (final state in const [
      ChatToolState.started,
      ChatToolState.failed,
      ChatToolState.completed,
    ])
      for (final group in groups.values)
        if (group.first.state == state) ...[
          (call: group.first, count: group.length),
          for (final call in group)
            if (call.query != null || call.sourceCount != null)
              (call: call, count: null),
        ],
  ];
}

class _ToolSheet extends StatelessWidget {
  const _ToolSheet({required this.activity});
  final _Activity activity;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final zh = activity.zh;
    final rows = _rows(activity.calls);
    return ConstrainedBox(
      key: const ValueKey('chat-tool-sheet'),
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.68,
      ),
      child: Material(
        color: colors.surfaceContainerLow,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        clipBehavior: Clip.antiAlias,
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                margin: const EdgeInsets.only(top: 12, bottom: 8),
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: colors.onSurfaceVariant.withValues(alpha: 0.28),
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
              Padding(
                padding: const EdgeInsetsDirectional.only(start: 22, end: 10),
                child: Row(
                  children: [
                    Expanded(
                      child: Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 10,
                        children: [
                          Text(
                            zh ? '工具调用' : 'Tool activity',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                              fontSize: 18,
                            ),
                          ),
                          Text(
                            activity.total,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 4),
                    IconButton(
                      tooltip: MaterialLocalizations.of(
                        context,
                      ).closeButtonTooltip,
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close_rounded, size: 21),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: ListView.builder(
                  key: const ValueKey('chat-tool-history'),
                  shrinkWrap: true,
                  primary: false,
                  padding: const EdgeInsets.fromLTRB(22, 6, 22, 22),
                  itemCount: rows.length,
                  itemBuilder: (_, i) {
                    return _ToolLine(activity: activity, row: rows[i]);
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ToolLine extends StatelessWidget {
  const _ToolLine({required this.activity, required this.row});
  final _Activity activity;
  final _ToolRow row;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final zh = activity.zh;
    final call = row.call;
    final count = row.count;
    final muted = colors.onSurface.withValues(alpha: 0.74);
    if (count == null) {
      final sources = call.sourceCount;
      return Padding(
        padding: const EdgeInsetsDirectional.only(start: 33, top: 5, bottom: 5),
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          runSpacing: 3,
          children: [
            if (call.query != null)
              Text(
                call.query!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: muted,
                  height: 1.45,
                  fontSize: 13,
                ),
              ),
            if (sources != null)
              Text(
                zh
                    ? '$sources 个来源'
                    : sources == 1
                    ? '1 source'
                    : '$sources sources',
                style: theme.textTheme.bodySmall?.copyWith(color: muted),
              ),
          ],
        ),
      );
    }

    final label = activity.label(call);
    final state = switch (call.state) {
      ChatToolState.started =>
        activity.pending
            ? (zh ? '进行中' : 'Running')
            : (zh ? '未完成' : 'Unfinished'),
      ChatToolState.failed => zh ? '失败' : 'Failed',
      ChatToolState.completed => null,
    };
    final accent = switch (call.state) {
      ChatToolState.failed => colors.error,
      ChatToolState.started when activity.pending => _ocean(colors),
      _ => muted,
    };
    return Padding(
      padding: const EdgeInsets.only(top: 14, bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(label.icon, size: 20, color: accent),
          ),
          const SizedBox(width: 13),
          Expanded(
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 3,
              children: [
                Text(
                  count == 1 ? label.name : '${label.name} × $count',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colors.onSurface,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                if (state != null)
                  Text(
                    state,
                    style: theme.textTheme.bodySmall?.copyWith(color: accent),
                  ),
                if (label.icon == Icons.extension_outlined)
                  Text(
                    call.tool,
                    style: theme.textTheme.bodySmall?.copyWith(color: muted),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
