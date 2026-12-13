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
import 'summary_regeneration_provider.dart';
import 'reader_screen.dart';

class SummaryScreen extends ConsumerWidget {
  final Article article;

  const SummaryScreen({super.key, required this.article});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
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

    return Scaffold(
      appBar: AppBar(
        centerTitle: false,
        titleSpacing: 4,
        title: Text(
          s.articleDetails,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        actions: [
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
                  content: Text(s.deleteConfirm),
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
      body: SummaryContent(article: a),
    );
  }
}

class SummaryContent extends ConsumerWidget {
  final Article article;

  const SummaryContent({super.key, required this.article});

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
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 40),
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
                const SizedBox(height: 10),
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
                          child: Tooltip(
                            message: a.url,
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(minHeight: 48),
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
                                      style: theme.textTheme.labelLarge
                                          ?.copyWith(color: accent),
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
                SizedBox(height: a.hasSourceLink ? 4 : 12),
                if (hasNotes) _ContentCard(child: _NoteText(text: a.notes)),
                if (hasNotes && showAi) const SizedBox(height: 16),
                if (showAi) _ContentCard(child: _SummarySection(article: a)),
                if (!hasNotes && !showAi)
                  Text(
                    zh
                        ? '暂无正文，点击上方铅笔添加笔记。'
                        : 'Use the pencil above to add a note.',
                  ),
                if (tags.isNotEmpty) ...[
                  const SizedBox(height: 16),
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
                if (a.hasSourceLink) ...[
                  const SizedBox(height: 24),
                  FilledButton.icon(
                    onPressed: () =>
                        context.push(AppRoutes.readerWithId(a.id), extra: a),
                    icon: const Icon(Icons.chrome_reader_mode_rounded),
                    label: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Text(s.readOriginal),
                    ),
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
        padding: const EdgeInsets.fromLTRB(18, 14, 18, 20),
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
    tooltip: ref.watch(stringsProvider).isChinese ? '编辑笔记' : 'Edit note',
    icon: const Icon(Icons.edit_outlined),
    onPressed: () => context.push(
      AppRoutes.detailWithId(article.id),
      extra: article.unified(),
    ),
  );
}

class _NoteText extends ConsumerStatefulWidget {
  final String text;

  const _NoteText({required this.text});
  @override
  ConsumerState<_NoteText> createState() => _NoteTextState();
}

class _NoteTextState extends ConsumerState<_NoteText> {
  bool raw = false;
  static final markdown = RegExp(
    r'^(?:#{1,6} |[-*+] |\d+\. |~~~|```|> )',
    multiLine: true,
  );
  @override
  Widget build(BuildContext context) {
    final zh = ref.watch(stringsProvider).isChinese;
    final formatted = markdown.hasMatch(widget.text);
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Icon(Icons.edit_note_rounded, size: 22),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                zh ? '我的笔记' : 'My note',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            if (formatted)
              TextButton(
                style: TextButton.styleFrom(
                  foregroundColor: theme.colorScheme.onSurfaceVariant,
                ),
                onPressed: () => setState(() => raw = !raw),
                child: Text(
                  raw
                      ? (zh ? '排版阅读' : 'Preview')
                      : (zh ? '原始文字' : 'Plain text'),
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        if (formatted && !raw)
          _ReadingText(widget.text)
        else
          SelectableText(
            widget.text,
            style: _readingStyle(theme),
          ),
      ],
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
    final body = _readingStyle(Theme.of(context));
    return MarkdownBody(
      data: data,
      selectable: true,
      softLineBreak: true,
      // Reading a note must not fetch remote images or access file URLs.
      sizedImageBuilder: (image) => Text(image.alt ?? image.uri.toString()),
      styleSheet: MarkdownStyleSheet(
        p: body,
        listBullet: body,
        strong: body?.copyWith(fontWeight: FontWeight.bold),
        blockSpacing: 14,
        listIndent: 24,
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
    // Regeneration is handed off to the durable processing queue. The
    // controller's in-memory flag ends once that enqueue succeeds, before the
    // worker necessarily advances to ProcessingStage.summary, so pending and
    // all active processing states must continue to render as generating.
    final pipelineGenerating =
        widget.article.processingStatus == ProcessingStatus.pending ||
        widget.article.processingStatus == ProcessingStatus.processing;
    final regenerating = _isRegenerating() || pipelineGenerating;

    final generated =
        widget.article.memory?.generation?.generatedAt ??
        widget.article.lastProcessedAt;
    final zh = s.isChinese;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(
              Icons.auto_awesome_rounded,
              size: 19,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                zh ? '链接内容总结' : 'Link summary',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            if (summary.isNotEmpty && regenerating)
              const SizedBox.square(
                dimension: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            else if (summary.isNotEmpty &&
                aiConfigured &&
                widget.article.hasSummarySource)
              IconButton(
                tooltip: zh ? '重新生成总结' : 'Regenerate summary',
                onPressed: _regenerate,
                icon: const Icon(Icons.refresh_rounded),
              ),
          ],
        ),
        const SizedBox(height: 12),
        if (summary.isNotEmpty) ...[
          _ReadingText(summary),
          if (generated != null)
            Padding(
              padding: const EdgeInsets.only(top: 16),
              child: Text(
                '${s.aiMemoryGeneratedAt} · ${formatDateTime(generated.toLocal())}',
                style: theme.textTheme.bodySmall,
              ),
            ),
        ] else if (regenerating ||
            aiConfigured && widget.article.hasSummarySource)
          OutlinedButton.icon(
            onPressed: regenerating ? null : _regenerate,
            icon: regenerating
                ? const SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.auto_awesome_rounded),
            label: Text(regenerating ? s.generatingSummary : s.generateSummary),
          )
        else
          Text(s.aiSummaryNotAvailable),
      ],
    );
  }
}
