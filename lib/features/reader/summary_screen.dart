import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:go_router/go_router.dart';
import '../../data/models/article_attachment.dart';
import '../../data/models/passage.dart';
import '../../config/routes.dart';
import '../../shared/providers/locale_provider.dart';
import '../../shared/providers/passage_providers.dart';
import '../../shared/providers/settings_providers.dart';
import '../../shared/utils/date_formatter.dart';
import '../../shared/utils/snackbar_helpers.dart';
import '../../shared/widgets/memory_activity.dart';
import 'summary_regeneration_provider.dart';
import 'reader_screen.dart';
import 'note_body_session.dart';

class SummaryScreen extends ConsumerStatefulWidget {
  final Article article;
  final bool startEditing;
  const SummaryScreen({
    super.key,
    required this.article,
    this.startEditing = false,
  });

  @override
  ConsumerState<SummaryScreen> createState() => _SummaryScreenState();
}

class _SummaryScreenState extends ConsumerState<SummaryScreen>
    with WidgetsBindingObserver {
  NoteBodySession? _editor;
  bool _finishing = false;

  bool _opening = false;
  bool _requested = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final latest = ref
        .read(articlesProvider)
        .valueOrNull
        ?.where((a) => a.id == widget.article.id)
        .firstOrNull;
    _open((latest ?? widget.article).unified(), editing: widget.startEditing);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _editor?.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_finishing &&
        (state == AppLifecycleState.paused ||
            state == AppLifecycleState.hidden)) {
      _editor?.flushDraft();
    }
  }

  Future<void> _open(Article article, {bool editing = true}) async {
    if (_editor != null) return;
    _requested |= editing;
    if (_opening) return;
    _opening = true;
    final session = await NoteBodySession.open(
      article,
      ref.read(articlesProvider.notifier),
    );
    _opening = false;
    if (!mounted || (!_requested && !session.dirty)) {
      session.dispose();
      return;
    }
    setState(() => _editor = session);
  }

  Future<void> _waitForKeyboardDismiss() async {
    FocusManager.instance.primaryFocus?.unfocus();
    if (!mounted || MediaQuery.viewInsetsOf(context).bottom <= 0) return;
    final deadline = DateTime.now().add(const Duration(milliseconds: 350));
    while (mounted &&
        MediaQuery.viewInsetsOf(context).bottom > 0 &&
        DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 16));
    }
    if (!mounted) return;
    await Future<void>.delayed(const Duration(milliseconds: 16));
  }

  Future<void> _finish() async {
    final editor = _editor;
    if (editor == null || _finishing) return;
    setState(() => _finishing = true);
    FocusScope.of(context).unfocus();
    editor.controller.clearComposing();
    final s = ref.read(stringsProvider);
    final zh = s.isChinese;
    try {
      if (!editor.dirty) {
        if (await editor.clearDraft() && mounted) Navigator.pop(context);
        return;
      }
      editor.flushDraft();
      await _waitForKeyboardDismiss();
      if (!mounted) return;
      final retryQueue = editor.queueOnly;
      final save = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(
            retryQueue
                ? (zh ? '重试加入同步队列？' : 'Retry sync queue?')
                : (zh ? '保存笔记修改？' : 'Save changes to your note?'),
          ),
          content: Text(
            retryQueue
                ? (zh
                      ? '修改已保存在本机，尚未加入同步队列。'
                      : 'Saved locally but not queued for sync.')
                : (zh
                      ? '保存后会更新正文。已开启同步时，修改会自动同步。'
                      : 'Saving updates this memory and queues it for sync when enabled.'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(zh ? '继续编辑' : 'Keep editing'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(
                retryQueue ? (zh ? '稍后重试' : 'Later') : (zh ? '不保存' : 'Discard'),
              ),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(retryQueue ? s.retry : s.save),
            ),
          ],
        ),
      );
      if (!mounted || save == null) return;
      if (!save) {
        if ((retryQueue || await editor.discard()) && mounted) {
          Navigator.pop(context);
        }
        return;
      }
      var replace = false;
      while (mounted) {
        final ok = await editor.commit(replace: replace);
        if (!mounted) return;
        if (ok) {
          Navigator.pop(context);
          return;
        }
        if (editor.issue == null) return;
        final action = await _resolve(editor);
        if (!mounted || action == null) return;
        if (action == 'later') {
          Navigator.pop(context);
          return;
        }
        if (action == 'discard') {
          if (await editor.clearDraft() && mounted) Navigator.pop(context);
          return;
        }
        replace = editor.issue == BodySaveIssue.changed;
      }
    } finally {
      if (mounted && ModalRoute.isCurrentOf(context) == true) {
        setState(() => _finishing = false);
        editor.focus.requestFocus();
      }
    }
  }

  Future<String?> _resolve(NoteBodySession editor) async {
    final zh = ref.read(stringsProvider).isChinese;
    final issue = editor.issue;
    if (issue == null) return null;
    final conflict = issue == BodySaveIssue.changed;
    final deleted = issue == BodySaveIssue.deleted;
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(_issueLabel(issue, zh)),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (conflict) ...[
                Text(
                  zh ? '最新正文' : 'Latest text',
                  style: Theme.of(ctx).textTheme.titleSmall,
                ),
                SelectableText(editor.latest!),
                const Divider(),
                Text(
                  zh ? '我的草稿' : 'My draft',
                  style: Theme.of(ctx).textTheme.titleSmall,
                ),
              ] else
                Text(
                  deleted
                      ? (zh ? '可复制草稿后退出。' : 'Copy your draft before leaving.')
                      : (zh
                            ? '可重试保存，或复制下方文字。'
                            : 'Retry or copy the text below.'),
                ),
              SelectableText(editor.controller.text),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(zh ? '继续编辑' : 'Keep editing'),
          ),
          if (issue == BodySaveIssue.queue)
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'later'),
              child: Text(zh ? '稍后重试' : 'Later'),
            )
          else
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'discard'),
              child: Text(
                conflict
                    ? (zh ? '使用最新正文' : 'Use latest')
                    : (zh ? '放弃未保存的修改' : 'Discard unsaved changes'),
              ),
            ),
          if (!deleted)
            FilledButton(
              onPressed: () => Navigator.pop(ctx, 'save'),
              child: Text(
                conflict
                    ? (zh ? '用草稿覆盖' : 'Replace with draft')
                    : (zh ? '重试' : 'Retry'),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final article = widget.article;
    final editor = _editor;
    final s = ref.watch(stringsProvider);

    // Watch the provider so the page auto-refreshes when the background
    // summarization finishes and updates the article.
    final articlesAsync = ref.watch(articlesProvider);
    final latest = articlesAsync.maybeWhen(
      data: (list) => list.where((a) => a.id == article.id).firstOrNull,
      orElse: () => null,
    );
    // Fall back to the route-passed article if provider hasn't loaded yet.
    final a = (latest ?? article).unified();

    return PopScope(
      canPop: editor == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && editor != null) _finish();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: editor == null ? null : BackButton(onPressed: _finish),
          leadingWidth: 48,
          centerTitle: false,
          titleSpacing: 4,
          title: Text(
            s.articleDetails,
            style: Theme.of(context).textTheme.titleMedium,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          actions: [
            NoteHistoryButtons(editor: editor, locked: _finishing),
            NoteAttachmentsButton(article: a),
            EditNoteButton(article: a),
            IconButton(
              icon: const Icon(Icons.delete_outline_rounded, color: Colors.red),
              tooltip: s.delete,
              onPressed: () async {
                final confirmed = await showDialog<bool>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    title: Text(s.deleteArticle),
                    content: Text(
                      editor?.dirty == true
                          ? (s.isChinese
                                ? '这条记忆和未保存的草稿将一起删除。'
                                : 'This will delete the memory and its unsaved draft.')
                          : s.deleteConfirm,
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.of(ctx).pop(false),
                        child: Text(s.cancel),
                      ),
                      FilledButton(
                        onPressed: () => Navigator.of(ctx).pop(true),
                        style: FilledButton.styleFrom(
                          backgroundColor: Colors.red,
                        ),
                        child: Text(s.delete),
                      ),
                    ],
                  ),
                );
                if (confirmed == true && context.mounted) {
                  try {
                    await ref.read(articlesProvider.notifier).delete(a.id);
                    await editor?.clearDraft();
                    if (context.mounted) Navigator.of(context).pop();
                  } catch (e) {
                    if (!context.mounted) return;
                    final s2 = ref.read(stringsProvider);
                    showAppSnackBar(context, message: '${s2.saveFailed}: $e');
                  }
                }
              },
            ),
          ],
        ),
        body: SummaryContent(
          article: a,
          editor: editor,
          onEdit: _open,
          finishing: _finishing,
          onResolve: _finish,
        ),
      ),
    );
  }
}

class NoteHistoryButtons extends ConsumerWidget {
  final NoteBodySession? editor;
  final bool locked;
  const NoteHistoryButtons({super.key, this.editor, this.locked = false});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final zh = ref.watch(stringsProvider).isChinese;
    Widget buttons() {
      final undo = !locked && editor?.canUndo == true;
      final redo = !locked && editor?.canRedo == true;
      final active = Theme.of(context).colorScheme.onSurface;
      final disabled = active.withValues(alpha: 0.38);
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: zh ? '撤回' : 'Undo',
            onPressed: undo ? editor!.undo : null,
            icon: Icon(Icons.undo_rounded, color: undo ? active : disabled),
          ),
          IconButton(
            tooltip: zh ? '重做' : 'Redo',
            onPressed: redo ? editor!.redo : null,
            icon: Icon(Icons.redo_rounded, color: redo ? active : disabled),
          ),
        ],
      );
    }

    if (editor == null) return buttons();
    return ListenableBuilder(listenable: editor!, builder: (_, _) => buttons());
  }
}

class SummaryContent extends ConsumerWidget {
  final Article article;

  final NoteBodySession? editor;
  final ValueChanged<Article>? onEdit;
  final bool finishing;
  final VoidCallback? onResolve;
  const SummaryContent({
    super.key,
    required this.article,
    this.editor,
    this.onEdit,
    this.finishing = false,
    this.onResolve,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);

    final s = ref.watch(stringsProvider);

    final articlesAsync = ref.watch(articlesProvider);
    final latest = articlesAsync.maybeWhen(
      data: (list) => list.where((a) => a.id == article.id).firstOrNull,
      orElse: () => null,
    );
    final a = (latest ?? article).unified();

    final regeneratingTags =
        ref.watch(
          summaryRegenerationProvider.select((ids) => ids.contains(article.id)),
        )
        ? ref.watch(
            summaryRegenerationTagsProvider.select(
              (tags) => tags[article.id] ?? const <String>[],
            ),
          )
        : const <String>[];

    void edit(Article current) {
      if (onEdit != null) {
        onEdit!(current);
        return;
      }
      // A full route protects the draft if the master pane changes selection.
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => SummaryScreen(article: current, startEditing: true),
        ),
      );
    }

    final tags = {...a.tags, ...regeneratingTags};
    final hasNotes = a.notes.trim().isNotEmpty;
    final showAi =
        a.hasSummary ||
        a.hasSummarySource ||
        a.processingStatus != ProcessingStatus.completed;
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.7);
    final accent = Color.lerp(
      theme.colorScheme.primary,
      theme.colorScheme.onSurface,
      0.42,
    )!;
    final zh = s.isChinese;
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        key: ValueKey(a.id),
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SelectableText(
                  a.title,
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                    height: 1.35,
                  ),
                ),
                SizedBox(height: a.hasSourceLink ? 2 : 6),
                Row(
                  children: [
                    if (a.hasSourceLink)
                      Expanded(
                        child: InkWell(
                          onTap: () => context.push(
                            AppRoutes.readerWithId(a.id),
                            extra: a,
                          ),
                          onLongPress: () async {
                            await Clipboard.setData(ClipboardData(text: a.url));
                            if (context.mounted) {
                              showAppSnackBar(context, message: s.urlCopied);
                            }
                          },
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 36),
                            child: Row(
                              children: [
                                Icon(
                                  Icons.link_rounded,
                                  color: accent,
                                  size: 20,
                                ),
                                const SizedBox(width: 6),
                                Flexible(
                                  child: Text(
                                    Uri.tryParse(a.url)?.host ?? a.url,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.labelLarge?.copyWith(
                                      color: accent,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 4),
                                Icon(
                                  Icons.north_east_rounded,
                                  size: 16,
                                  color: accent,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    Expanded(
                      child: Text(
                        formatDateTime(a.createdAt.toLocal()),
                        textAlign: TextAlign.end,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: muted,
                        ),
                      ),
                    ),
                  ],
                ),
                SizedBox(height: a.hasSourceLink ? 4 : 8),
                if (editor != null)
                  _ContentCard(
                    child: _BodyField(
                      editor: editor!,
                      updatedAt: a.updatedAt,
                      finishing: finishing,
                      onResolve: onResolve!,
                    ),
                  )
                else if (hasNotes)
                  _ContentCard(
                    child: _NoteText(
                      text: a.notes,
                      updatedAt: a.updatedAt,
                      onEdit: () => edit(a),
                    ),
                  )
                else
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton.icon(
                      onPressed: () => edit(a),
                      icon: const Icon(Icons.edit_note_rounded),
                      label: Text(zh ? '添加笔记' : 'Add note'),
                    ),
                  ),
                if ((hasNotes || editor != null) && showAi)
                  const SizedBox(height: 16),
                if (showAi)
                  Padding(
                    padding: const EdgeInsets.only(top: 4, bottom: 4),
                    child: _SummarySection(article: a),
                  ),
                if (tags.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final tag in tags)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: theme.brightness == Brightness.dark
                                ? Colors.white.withValues(alpha: 0.08)
                                : const Color(0xFFF2F6F9),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: theme.brightness == Brightness.dark
                                  ? Colors.white.withValues(alpha: 0.18)
                                  : theme.colorScheme.outline.withValues(
                                      alpha: 0.5,
                                    ),
                            ),
                          ),
                          child: Text(
                            tag,
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ContentCard extends StatelessWidget {
  const _ContentCard({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      color: theme.cardTheme.color ?? theme.colorScheme.surface,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 12, 18, 16),
        child: child,
      ),
    );
  }
}

class NoteAttachmentsButton extends ConsumerWidget {
  final Article article;
  const NoteAttachmentsButton({super.key, required this.article});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final files = article.attachments;
    if (files.isEmpty) return const SizedBox.shrink();
    final zh = ref.watch(stringsProvider).isChinese;
    final label = zh ? '附件' : 'Attachments';
    final colors = Theme.of(context).colorScheme;
    return IconButton(
      tooltip: '$label (${files.length})',
      icon: Badge.count(
        count: files.length,
        backgroundColor: colors.onSurface,
        textColor: colors.surface,
        child: const Icon(Icons.attach_file_rounded),
      ),
      onPressed: () async {
        final file = await showModalBottomSheet<ArticleAttachment>(
          context: context,
          useSafeArea: true,
          showDragHandle: true,
          isScrollControlled: true,
          builder: (sheet) {
            final theme = Theme.of(sheet);
            return SafeArea(
              top: false,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(sheet).height * 0.65,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                      child: Text(
                        '$label (${files.length})',
                        style: theme.textTheme.titleLarge,
                      ),
                    ),
                    Flexible(
                      child: ListView.builder(
                        shrinkWrap: true,
                        padding: const EdgeInsets.only(bottom: 16),
                        itemCount: files.length,
                        itemBuilder: (_, index) {
                          final item = files[index];
                          final icon = item.isImage
                              ? Icons.image_outlined
                              : switch (item.mimeType) {
                                  'application/pdf' =>
                                    Icons.picture_as_pdf_outlined,
                                  'text/markdown' => Icons.code_rounded,
                                  _ => Icons.description_outlined,
                                };
                          return ListTile(
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 20,
                            ),
                            leading: Icon(icon),
                            title: Text(
                              item.originalFileName,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            trailing: const Icon(Icons.chevron_right_rounded),
                            onTap: () => Navigator.pop(sheet, item),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
        if (file == null || !context.mounted) return;
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => ReaderScreen(
              article: article.copyWith(
                url: '',
                title: file.originalFileName,
                attachments: [file],
                localFilePath: file.localPath,
                localMimeType: file.mimeType,
              ),
            ),
          ),
        );
      },
    );
  }
}

class EditNoteButton extends ConsumerWidget {
  final Article article;
  const EditNoteButton({super.key, required this.article});
  @override
  Widget build(BuildContext context, WidgetRef ref) => IconButton(
    tooltip: ref.watch(stringsProvider).isChinese
        ? '编辑记忆信息'
        : 'Edit memory info',
    icon: const Icon(Icons.edit_outlined),
    onPressed: () => context.push(
      AppRoutes.detailWithId(article.id),
      extra: article.unified(),
    ),
  );
}

String _issueLabel(BodySaveIssue issue, bool zh) => switch (issue) {
  BodySaveIssue.write => zh ? '保存失败' : 'Save failed',
  BodySaveIssue.queue =>
    zh ? '已存本机，同步排队失败' : 'Saved locally. Sync queue failed.',
  BodySaveIssue.changed => zh ? '正文已在别处修改' : 'Note changed elsewhere',
  BodySaveIssue.deleted => zh ? '这条记忆已删除' : 'Memory deleted',
};

class _BodyField extends ConsumerWidget {
  final NoteBodySession editor;
  final DateTime updatedAt;
  final bool finishing;
  final VoidCallback onResolve;
  const _BodyField({
    required this.editor,
    required this.updatedAt,
    required this.finishing,
    required this.onResolve,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final zh = ref.watch(stringsProvider).isChinese;
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListenableBuilder(
          listenable: editor,
          builder: (context, _) {
            final issue = editor.issue;
            return Row(
              children: [
                Icon(
                  Icons.edit_note_rounded,
                  size: 22,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    zh ? '笔记' : 'Note',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                if (issue != null)
                  TextButton(
                    onPressed: finishing ? null : onResolve,
                    child: Text(zh ? '处理' : 'Review'),
                  ),
              ],
            );
          },
        ),
        const SizedBox(height: 6),
        TextField(
          key: const ValueKey('note-body-field'),
          controller: editor.controller,
          focusNode: editor.focus,
          autofocus: true,
          readOnly: finishing,
          minLines: 3,
          maxLines: null,
          keyboardType: TextInputType.multiline,
          textInputAction: TextInputAction.newline,
          style: _readingStyle(theme),
          decoration: InputDecoration(
            isCollapsed: true,
            filled: false,
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
            hintText: zh ? '写下你的想法…' : 'Write a note…',
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Text(
            '${zh ? '我的记忆编辑时间' : 'Memory edited'} · ${formatDateTime(updatedAt.toLocal())}',
            style: theme.textTheme.bodySmall,
          ),
        ),
      ],
    );
  }
}

class _NoteText extends ConsumerWidget {
  final String text;
  final DateTime updatedAt;
  final VoidCallback onEdit;

  const _NoteText({
    required this.text,
    required this.updatedAt,
    required this.onEdit,
  });

  static final markdown = RegExp(
    r'^(?:#{1,6} |[-*+] |\d+\. |~~~|```|> )',
    multiLine: true,
  );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final zh = ref.watch(stringsProvider).isChinese;
    final formatted = markdown.hasMatch(text);
    final theme = Theme.of(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onEdit,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                Icons.edit_note_rounded,
                size: 22,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  zh ? '笔记' : 'Note',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          if (formatted)
            IgnorePointer(child: _ReadingText(text))
          else
            SelectableText(
              text,
              onTap: onEdit,
              style: _readingStyle(theme),
            ),
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              '${zh ? '我的记忆编辑时间' : 'Memory edited'} · ${formatDateTime(updatedAt.toLocal())}',
              style: theme.textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
  }
}

TextStyle? _readingStyle(ThemeData theme) =>
    theme.textTheme.bodyLarge?.copyWith(fontSize: 15, height: 1.55);

class _ReadingText extends StatelessWidget {
  final String data;
  const _ReadingText(this.data);
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final body = _readingStyle(theme);
    return MarkdownBody(
      data: data,
      selectable: true,
      softLineBreak: true,
      // Reading a note must not fetch remote images or access file URLs.
      sizedImageBuilder: (image) => Text(image.alt ?? image.uri.toString()),
      styleSheet: MarkdownStyleSheet(
        p: body,
        h1: theme.textTheme.titleLarge?.copyWith(
          fontSize: 18,
          fontWeight: FontWeight.w700,
          height: 1.4,
        ),
        h2: theme.textTheme.titleMedium?.copyWith(
          fontSize: 17,
          fontWeight: FontWeight.w700,
          height: 1.4,
        ),
        h3: theme.textTheme.titleMedium?.copyWith(
          fontSize: 15.5,
          fontWeight: FontWeight.w700,
          height: 1.45,
        ),
        h3Padding: const EdgeInsets.only(top: 10, bottom: 2),
        listBullet: body,
        listBulletPadding: const EdgeInsets.only(right: 6),
        strong: body?.copyWith(fontWeight: FontWeight.bold),
        blockSpacing: 10,
        listIndent: 18,
        horizontalRuleDecoration: BoxDecoration(
          border: Border(
            top: BorderSide(
              color: theme.colorScheme.outlineVariant.withValues(alpha: 0.6),
            ),
          ),
        ),
      ),
    );
  }
}

class _SummarySection extends ConsumerStatefulWidget {
  final Article article;

  const _SummarySection({required this.article});

  @override
  ConsumerState<_SummarySection> createState() => _SummarySectionState();
}

class _SummarySectionState extends ConsumerState<_SummarySection> {
  Future<void> _regenerate() async {
    final settings = ref.read(settingsProvider).valueOrNull;
    if (settings == null || ref.read(summaryAiGatewayProvider) == null) {
      return;
    }

    final result = await ref
        .read(summaryRegenerationProvider.notifier)
        .regenerate(widget.article, settings);
    if (!mounted || result.succeeded) return;

    final s = ref.read(stringsProvider);
    final detail = result.error;
    showAppSnackBar(
      context,
      message: detail == null ? s.summaryFailed : '${s.summaryFailed}\n$detail',
    );
  }

  bool _isRegenerating() {
    return ref.watch(
      summaryRegenerationProvider.select(
        (articleIds) => articleIds.contains(widget.article.id),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    final summary = widget.article.displayMemoryMarkdown;
    final aiConfigured = ref.watch(summaryAiGatewayProvider) != null;
    final s = ref.watch(stringsProvider);
    final a = widget.article;
    final scheduling = _isRegenerating();
    final busy = scheduling || a.processingStatus != ProcessingStatus.completed;
    final zh = s.isChinese;
    final generated = a.memory?.generation?.generatedAt ?? a.lastProcessedAt;
    final activity = MemoryActivity(
      article: scheduling && a.processingStatus == ProcessingStatus.completed
          ? a.copyWith(
              processingStatus: ProcessingStatus.pending,
              regenerateMemory: a.hasSummary,
            )
          : a,
    );
    // Swap only the empty placeholder. A published summary remains readable
    // while classification, a retry or regeneration continues.
    return AnimatedSwitcher(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 220),
      layoutBuilder: (current, previous) => Stack(
        alignment: AlignmentDirectional.topStart,
        children: [...previous, ?current],
      ),
      child: busy && summary.isEmpty
          ? activity
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ConstrainedBox(
                  constraints: BoxConstraints(
                    minHeight: summary.isEmpty ? 0 : 48,
                  ),
                  child: busy
                      ? Center(child: activity)
                      : Row(
                          children: [
                            Icon(
                              Icons.auto_awesome_rounded,
                              size: 19,
                              color: theme.colorScheme.primary,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                a.hasSourceLink
                                    ? (zh ? '链接内容总结' : 'Link summary')
                                    : (zh ? '内容摘要' : 'Summary'),
                                style: theme.textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                            if (summary.isNotEmpty &&
                                aiConfigured &&
                                a.hasSummarySource)
                              IconButton(
                                tooltip: zh ? '重新生成总结' : 'Regenerate summary',
                                onPressed: _regenerate,
                                icon: const Icon(Icons.refresh_rounded),
                              ),
                          ],
                        ),
                ),
                const SizedBox(height: 8),
                if (summary.isNotEmpty) ...[
                  _ReadingText(summary),
                  if (generated != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(
                        '${s.aiMemoryGeneratedAt} · ${formatDateTime(generated.toLocal())}',
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                ] else if (aiConfigured && a.hasSummarySource)
                  OutlinedButton.icon(
                    onPressed: _regenerate,
                    icon: const Icon(Icons.auto_awesome_rounded),
                    label: Text(s.generateSummary),
                  )
                else
                  Text(s.aiSummaryNotAvailable),
              ],
            ),
    );
  }
}
