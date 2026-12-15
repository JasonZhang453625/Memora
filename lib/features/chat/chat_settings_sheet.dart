import 'package:flutter/material.dart';

import '../../shared/utils/locale_strings.dart';
import '../../shared/widgets/glass_menu.dart';

/// Liquid Glass Menu for chat settings (answer length, knowledge source, and
/// web search toggle), matching `GlassMenu` in `liquidglass.onemorethink.dev/docs`.
class ChatSettingsSheet extends StatefulWidget {
  final LocaleStrings s;
  final int answerLength;
  final int knowledgeSource;
  final Future<void> Function(int answerLength, int knowledgeSource) onChanged;

  /// Whether the session-level Agent web-search tool is enabled.
  final bool webSearchEnabled;

  /// Whether the selected AI path exposes a web-search tool.
  final bool webSearchAvailable;

  /// Whether Hosted Agent capabilities are currently being refreshed.
  final bool webSearchLoading;

  /// Mode-specific explanation shown when web search is unavailable.
  final String? webSearchUnavailableMessage;

  final ValueChanged<bool>? onToggleWebSearch;
  final bool recallEnabled;
  final ValueChanged<bool>? onToggleRecall;

  const ChatSettingsSheet({
    super.key,
    required this.s,
    required this.answerLength,
    required this.knowledgeSource,
    required this.onChanged,
    this.webSearchEnabled = false,
    this.webSearchAvailable = false,
    this.webSearchLoading = false,
    this.webSearchUnavailableMessage,
    this.onToggleWebSearch,
    this.recallEnabled = false,
    this.onToggleRecall,
  });

  @override
  State<ChatSettingsSheet> createState() => _ChatSettingsSheetState();
}

class _ChatSettingsSheetState extends State<ChatSettingsSheet> {
  late int _answerLength;
  late int _knowledgeSource;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _answerLength = widget.answerLength;
    _knowledgeSource = widget.knowledgeSource;
  }

  @override
  void didUpdateWidget(ChatSettingsSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_saving) {
      if (oldWidget.answerLength != widget.answerLength) {
        _answerLength = widget.answerLength;
      }
      if (oldWidget.knowledgeSource != widget.knowledgeSource) {
        _knowledgeSource = widget.knowledgeSource;
      }
    }
  }

  Future<void> _select({int? answerLength, int? knowledgeSource}) async {
    final nextLength = answerLength ?? _answerLength;
    final nextSource = knowledgeSource ?? _knowledgeSource;
    if (nextLength == _answerLength && nextSource == _knowledgeSource) return;
    setState(() {
      _answerLength = nextLength;
      _knowledgeSource = nextSource;
      _saving = true;
    });
    try {
      await widget.onChanged(nextLength, nextSource);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.s;
    final colorScheme = Theme.of(context).colorScheme;

    return GlassMenuSurface(
      key: const ValueKey('chat-settings-sheet'),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            GlassMenuLabel(s.chatAnswerLength),
            GlassMenuRadioItem(
              key: const ValueKey('chat-settings-length-short'),
              icon: Icons.short_text_rounded,
              label: s.chatShort,
              selected: _answerLength == 0,
              onTap: () => _select(answerLength: 0),
            ),
            GlassMenuRadioItem(
              key: const ValueKey('chat-settings-length-detailed'),
              icon: Icons.notes_rounded,
              label: s.chatDetailed,
              selected: _answerLength == 1,
              onTap: () => _select(answerLength: 1),
            ),
            const GlassMenuSeparator(),
            GlassMenuLabel(s.chatKnowledgeSource),
            GlassMenuRadioItem(
              key: const ValueKey('chat-settings-source-kb'),
              icon: Icons.library_books_rounded,
              label: s.chatKnowledgeBaseOnly,
              selected: _knowledgeSource == 0,
              onTap: () => _select(knowledgeSource: 0),
            ),
            GlassMenuRadioItem(
              key: const ValueKey('chat-settings-source-general'),
              icon: Icons.public_rounded,
              label: s.chatKbPlusGeneral,
              selected: _knowledgeSource == 1,
              onTap: () => _select(knowledgeSource: 1),
            ),
            if (widget.onToggleWebSearch != null) ...[
              const GlassMenuSeparator(),
              GlassMenuSwitchItem(
                key: const ValueKey('chat-tools-web-search'),
                leading: widget.webSearchLoading
                    ? const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator.adaptive(
                          strokeWidth: 2,
                        ),
                      )
                    : Icon(
                        Icons.travel_explore_rounded,
                        size: 18,
                        color: widget.webSearchEnabled
                            ? colorScheme.primary
                            : null,
                      ),
                label: s.chatToolsWebSearch,
                subtitle: widget.webSearchAvailable
                    ? null
                    : (widget.webSearchUnavailableMessage ??
                          s.webSearchNotConfigured),
                value: widget.webSearchEnabled,
                onChanged: widget.webSearchAvailable
                    ? widget.onToggleWebSearch
                    : null,
              ),
            ],
            if (widget.onToggleRecall != null) ...[
              const GlassMenuSeparator(),
              GlassMenuSwitchItem(
                key: const ValueKey('chat-settings-recall'),
                leading: const Icon(Icons.forum_outlined, size: 18),
                label: s.isChinese ? '跨对话参考' : 'Use past chats',
                value: widget.recallEnabled,
                onChanged: widget.onToggleRecall,
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                child: Text(
                  s.isChinese
                      ? '仅在「知识库 + 通用」文字问答且关闭联网时，AI 可收到本账号在此设备开启后说过的相关原话。关闭后保留聊天，重新开启时从头开始。此开关只控制聊天记录。普通文字问答仍可将本账号相关收藏的标题、日期和片段发给托管 AI。'
                      : 'AI may receive relevant excerpts from new chats on this device and account. Text only, with general knowledge on and web search off. Switching off keeps your chats. Switching back on starts fresh. This setting only covers chats. Text questions may still send relevant saved titles, dates and excerpts from your library to hosted AI.',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
