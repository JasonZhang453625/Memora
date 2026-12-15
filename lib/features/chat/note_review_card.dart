import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../config/routes.dart';
import '../../data/models/chat_message_record.dart';
import '../../data/models/note_proposal.dart';
import '../../data/models/passage.dart';
import '../../data/services/agent_client_tool_store.dart';
import '../../data/services/note_editor.dart';
import '../../data/services/hosted_agent_service.dart';
import '../../data/services/sync_outbox_service.dart';
import '../../shared/providers/article_providers.dart';
import '../../shared/providers/auth_provider.dart';
import '../../shared/providers/locale_provider.dart';
import '../../shared/providers/settings_providers.dart';
import '../../shared/providers/sync_providers.dart';
import 'note_difference.dart';

typedef _Run = ({String user, String device, String run});
final _cloudApi = Provider<HostedAgentControlService>(
  (ref) => HostedAgentControlService(
    getSession: () => ref.read(currentSessionProvider),
    refreshSession: () => ref.read(authControllerProvider.notifier).refresh(),
  ),
);

final _cloudReview = FutureProvider.autoDispose.family<NoteProposal, _Run>((
  ref,
  key,
) {
  final session = ref.watch(currentSessionProvider);
  if (session?.user.id != key.user ||
      session?.device.id != key.device ||
      session?.device.userId != key.user) {
    throw const NoteChangeError('denied');
  }
  return ref
      .read(_cloudApi)
      .cloudNote(runId: key.run, owner: key.user, device: key.device);
});

final _reviews = StreamProvider.autoDispose
    .family<(NoteEditor, List<NoteProposal>), _Run>((ref, key) async* {
      final journal = await NoteEditor.open(
        AgentToolRunBinding(
          ownerUserId: key.user,
          ownerDeviceId: key.device,
          runId: key.run,
        ),
      );
      if (!journal.enabled) return;
      await for (final drafts in journal.watch()) {
        yield (journal, drafts);
      }
    });

/// Only a bound local journal or a typed, authenticated cloud review can
/// render actions. Assistant prose has no write authority.
class ChatNoteCards extends ConsumerWidget {
  final ChatMessageRecord record;
  final Widget fallback;
  const ChatNoteCards({
    super.key,
    required this.record,
    this.fallback = const SizedBox.shrink(),
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(currentSessionProvider);
    if (session == null ||
        session.user.id != record.aiRunOwnerUserId ||
        session.device.id != record.aiRunOwnerDeviceId ||
        record.aiRunId == null ||
        !record.usesDeviceClientTools ||
        record.status != ChatMessageStatus.completed) {
      return fallback;
    }
    if (record.cloudLibrary) {
      if (!record.cloudAgent ||
          !record.cloudReview ||
          session.device.userId != session.user.id) {
        return fallback;
      }
      final key = (
        user: session.user.id,
        device: session.device.id,
        run: record.aiRunId!,
      );
      final review = ref.watch(_cloudReview(key));
      return Column(
        children: [
          fallback,
          if (review.hasValue)
            NoteReviewCard._cloud(
              key: ValueKey(review.requireValue.editId),
              cloud: key,
              draft: review.requireValue,
            )
          else if (review.hasError)
            TextButton(
              onPressed: () => ref.invalidate(_cloudReview(key)),
              child: Text(
                ref.watch(stringsProvider).isChinese
                    ? '重新加载笔记修改'
                    : 'Reload note review',
              ),
            )
          else
            const LinearProgressIndicator(),
        ],
      );
    }
    final stream = ref.watch(
      _reviews((
        user: session.user.id,
        device: session.device.id,
        run: record.aiRunId!,
      )),
    );
    if (stream.hasError) return fallback;
    final data = stream.valueOrNull;
    if (data == null ||
        data.$2.isEmpty ||
        !data.$1.belongsToThread(record.threadId)) {
      return fallback;
    }
    // Older servers returned only a UI receipt. Current replies may contain
    // explanations, citations and answers beyond the proposed changes.
    final reply = record.content.trim();
    return Column(
      children: [
        if (reply.isNotEmpty &&
            reply != '已生成笔记编辑卡片，请在发起编辑的设备上查看和确认。' &&
            reply !=
                'Review the note card on the device that started this edit.')
          fallback,
        for (final draft in data.$2)
          NoteReviewCard(
            key: ValueKey(draft.editId),
            editor: data.$1,
            draft: draft,
          ),
      ],
    );
  }
}

enum _Sync { local, waiting, retry, conflict, synced, changed }

final _syncState = StreamProvider.autoDispose
    .family<_Sync, ({String owner, String id})>((ref, key) async* {
      if (!ref.watch(cloudSyncEnabledProvider)) {
        yield _Sync.local;
        return;
      }
      final outbox = ref.watch(syncOutboxProvider);
      final shadow = ref.watch(syncShadowProvider);
      final current = ref
          .watch(articlesProvider)
          .valueOrNull
          ?.where((a) => a.id == key.id)
          .firstOrNull;
      await for (final _ in outbox.watchCount(accountId: key.owner)) {
        final entries = await outbox.forEntity(
          accountId: key.owner,
          collection: SyncCollections.articles,
          itemId: key.id,
        );
        if (entries.any((item) => item.status == SyncOutboxStatus.conflict)) {
          yield _Sync.conflict;
        } else if (entries.any(
          (item) => item.status == SyncOutboxStatus.failed,
        )) {
          yield _Sync.retry;
        } else if (entries.isNotEmpty) {
          yield _Sync.waiting;
        } else {
          final saved = await shadow.get(
            accountId: key.owner,
            collection: SyncCollections.articles,
            itemId: key.id,
          );
          if (saved == null) {
            yield _Sync.waiting;
          } else if (current == null
              ? saved.deleted
              : !saved.deleted &&
                    NoteEditor.snapshot(saved.payload) ==
                        NoteEditor.snapshot(current.toJson())) {
            yield _Sync.synced;
          } else {
            yield _Sync.changed;
          }
        }
      }
    });

class NoteReviewCard extends ConsumerStatefulWidget {
  final NoteEditor? editor;
  final NoteProposal draft;
  final _Run? _cloud;
  const NoteReviewCard({
    super.key,
    required NoteEditor this.editor,
    required this.draft,
  }) : _cloud = null;
  const NoteReviewCard._cloud({
    super.key,
    required _Run cloud,
    required this.draft,
  }) : _cloud = cloud,
       editor = null;
  @override
  ConsumerState<NoteReviewCard> createState() => _NoteReviewCardState();
}

class _NoteReviewCardState extends ConsumerState<NoteReviewCard> {
  NoteProposal? _resolved;
  bool _busy = false;
  bool _expanded = false;
  String? _error;
  final _comparison = GlobalKey();

  void _toggleComparison() {
    FocusScope.of(context).unfocus();
    setState(() => _expanded = !_expanded);
    if (!_expanded) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_expanded) return;
      final card = context.findRenderObject();
      final fields = _comparison.currentContext?.findRenderObject();
      final position = Scrollable.maybeOf(
        context,
        axis: Axis.vertical,
      )?.position;
      if (card == null || fields == null || position == null) return;
      final viewport = RenderAbstractViewport.maybeOf(card);
      if (viewport == null || !position.hasContentDimensions) return;

      // The floating header and composer overlay the ListView's viewport.
      // Respect the same space the list reserves at its two ends. For older
      // turns leave room for the jump button, too. Long diffs start at the
      // first changed field instead of skipping directly to the decision.
      final list = context.findAncestorWidgetOfExactType<ListView>();
      final padding =
          list?.padding?.resolve(Directionality.of(context)) ?? EdgeInsets.zero;
      final start = viewport.getOffsetToReveal(fields, 0).offset - padding.top;
      final end = viewport.getOffsetToReveal(card, 1).offset + padding.bottom;
      final target = (end + kMinInteractiveDimension)
          .clamp(position.minScrollExtent, position.maxScrollExtent)
          .toDouble();
      final offset = start.clamp(position.minScrollExtent, target).toDouble();
      if (position.pixels >= offset && position.pixels <= start) return;
      if (MediaQuery.disableAnimationsOf(context)) {
        position.jumpTo(offset);
      } else {
        position.animateTo(
          offset,
          duration: const Duration(milliseconds: 230),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  Future<void> _act({bool reject = false, bool undo = false}) async {
    if (_busy) return;
    final zh = ref.read(stringsProvider).isChinese;
    final draft = _resolved ?? widget.draft;
    final editor = widget.editor;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (undo && draft.decision == NoteDecision.applied) {
        final yes = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(zh ? '撤销这次修改？' : 'Undo this change?'),
            content: Text(
              draft.before == null
                  ? (zh
                        ? '将删除刚创建的《${draft.after.title}》，并同步这一操作。'
                        : 'Delete “${draft.after.title}” and queue this deletion for sync.')
                  : (zh
                        ? '将恢复《${draft.after.title}》的上一版，并将恢复操作加入同步队列。'
                        : 'Restore the previous version of “${draft.after.title}” and queue it for sync.'),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(zh ? '取消' : 'Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(zh ? '确认撤销' : 'Undo'),
              ),
            ],
          ),
        );
        if (yes != true || !mounted) return;
      }
      final cloud = widget._cloud;
      if (cloud != null) {
        final user = ref.read(currentSessionProvider);
        bool owns() =>
            mounted &&
            ref.read(currentSessionProvider)?.user.id == cloud.user &&
            ref.read(currentSessionProvider)?.device.id == cloud.device;
        if (!owns() || user?.device.userId != cloud.user) {
          throw const NoteChangeError('denied');
        }
        final access = ref.read(syncStateProvider);
        await access.loadVaultAccess();
        if (!owns() ||
            !access.permitsVaultAccess(cloud.user, automatic: true)) {
          throw const NoteChangeError('denied');
        }
        if (!reject) {
          final changes = await ref
              .read(syncOutboxProvider)
              .forEntity(
                accountId: cloud.user,
                collection: SyncCollections.articles,
                itemId: draft.after.id,
              );
          if (!owns() || changes.isNotEmpty) {
            throw const NoteChangeError('revision_conflict');
          }
        }
        final saved = await ref
            .read(_cloudApi)
            .cloudNote(
              runId: cloud.run,
              owner: cloud.user,
              device: cloud.device,
              editId: draft.editId,
              action: reject
                  ? 'decline'
                  : undo
                  ? 'undo'
                  : 'apply',
            );
        if (!owns()) return;
        setState(() => _resolved = saved);
        ref.invalidate(_cloudReview(cloud));
        if (!reject &&
            saved.decision != NoteDecision.stale &&
            ref.read(cloudSyncEnabledProvider)) {
          try {
            await ref.read(syncNowProvider.future);
          } catch (_) {
            // The server decision already committed. Never resend the edit
            // as a local write if the following pull is offline.
          }
        }
      } else if (reject) {
        await editor!.decide(draft, NoteDecision.declined);
      } else {
        await ref
            .read(articlesProvider.notifier)
            .confirmNote(editor!, draft, undo: undo);
      }
    } on NoteChangeError {
      if (mounted) {
        setState(
          () => _error = zh
              ? '版本或授权已变化，未覆盖现有内容。请重新发起编辑。'
              : 'Version or access changed. Request a fresh edit.',
        );
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = widget._cloud != null
              ? (zh
                    ? '暂时无法确认云端结果，请重试。'
                    : 'Cloud result unavailable. Retry to verify.')
              : zh
              ? '保存或同步排队中断，请继续完成。'
              : 'Saving or sync queueing was interrupted. Resume to finish.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final zh = ref.watch(stringsProvider).isChinese;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final d = _resolved ?? widget.draft;
    final pending = d.decision == NoteDecision.pending;
    final saved = d.decision == NoteDecision.applied;
    final undoing = d.decision == NoteDecision.undoing;
    final undone = d.decision == NoteDecision.undone;
    final create = d.before == null;
    final interrupted = undoing || d.decision == NoteDecision.applying;
    final label = switch (d.decision) {
      NoteDecision.pending =>
        create
            ? (zh ? '新建笔记 · 待确认' : 'Create note · Review')
            : (zh ? '修改笔记 · 待确认' : 'Edit note · Review'),
      NoteDecision.declined => zh ? '已拒绝 · 未写入' : 'Declined · No changes',
      NoteDecision.stale => zh ? '笔记已变化 · 未写入' : 'Outdated · No changes',
      NoteDecision.applying || NoteDecision.undoing =>
        _busy ? (zh ? '保存中' : 'Saving') : (zh ? '操作中断' : 'Interrupted'),
      NoteDecision.applied =>
        create
            ? (zh ? '已创建笔记' : 'Note created')
            : (zh ? '已修改笔记' : 'Note updated'),
      NoteDecision.undone => zh ? '已撤销' : 'Undone',
    };
    final edits = d.changes.entries.toList();
    final dark = theme.brightness == Brightness.dark;
    final ink = dark ? const Color(0xff8bdfff) : const Color(0xff005d85);
    final available =
        widget._cloud == null ||
        ref
                .watch(articlesProvider)
                .valueOrNull
                ?.any((a) => a.id == d.after.id) ==
            true;
    final canView = available && (saved || undone && !create);
    return Container(
      constraints: const BoxConstraints(maxWidth: 760),
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 20),
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 10),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(
          color: pending
              ? ink.withValues(alpha: 0.35)
              : colors.onSurface.withValues(alpha: 0.15),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                saved
                    ? Icons.check_circle_outline
                    : pending
                    ? Icons.edit_note_rounded
                    : Icons.history_rounded,
                color: ink,
                size: 21,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    label,
                    style: theme.textTheme.labelLarge?.copyWith(color: ink),
                  ),
                ),
              ),
              if (_busy)
                const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            d.after.title,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w700,
            ),
            maxLines: _expanded ? null : 2,
            overflow: _expanded ? null : TextOverflow.ellipsis,
          ),
          if (saved || undone)
            if (widget.editor != null)
              _SyncLine(editor: widget.editor!, draft: d)
            else
              Text(
                ref.watch(cloudSyncEnabledProvider)
                    ? (zh ? '云端已更新' : 'Updated in the cloud')
                    : (zh
                          ? '云端已更新，手动同步后本机可见'
                          : 'Updated in the cloud. Sync to update this device.'),
                style: theme.textTheme.bodySmall,
              ),
          if (!(_expanded || pending) && edits.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                edits.map((e) => _field(e.key, zh)).join(' · '),
                style: theme.textTheme.bodySmall,
              ),
            ),
          if (pending && d.after.processingStatus == ProcessingStatus.pending)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                zh
                    ? '确认后会抓取新链接并自动更新原文和 AI 总结。'
                    : 'Saving fetches the link and updates the original and AI summary.',
              ),
            ),
          if (pending || _expanded)
            Column(
              key: _comparison,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final edit in edits)
                  if (!create || edit.key != 'title' || _expanded)
                    _FieldChange(
                      field: _field(edit.key, zh),
                      before: edit.value.$1,
                      after: edit.value.$2,
                      expanded: _expanded,
                      zh: zh,
                      metadata: !NoteProposal.fields.contains(edit.key),
                    ),
              ],
            ),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              style: TextButton.styleFrom(
                foregroundColor: ink,
                padding: EdgeInsets.zero,
              ),
              icon: Icon(_expanded ? Icons.expand_less : Icons.expand_more),
              onPressed: _toggleComparison,
              label: Text(
                _expanded
                    ? (zh ? '收起对比' : 'Collapse')
                    : (zh ? '查看完整对比' : 'Show full changes'),
              ),
            ),
          ),
          if (_error != null)
            Text(
              _error!,
              style: theme.textTheme.bodySmall?.copyWith(color: colors.error),
            ),
          if (pending || canView || interrupted) ...[
            Divider(
              height: 12,
              color: colors.onSurface.withValues(alpha: 0.13),
            ),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 10,
              runSpacing: 6,
              children: [
                if (pending)
                  TextButton(
                    onPressed: _busy ? null : () => _act(reject: true),
                    style: TextButton.styleFrom(
                      foregroundColor: colors.onSurfaceVariant,
                    ),
                    child: Text(zh ? '拒绝' : 'Decline'),
                  ),
                if (saved)
                  TextButton(
                    onPressed: _busy ? null : () => _act(undo: true),
                    style: TextButton.styleFrom(
                      foregroundColor: colors.onSurfaceVariant,
                    ),
                    child: Text(zh ? '撤销' : 'Undo'),
                  ),
                if (canView)
                  TextButton(
                    onPressed: () =>
                        context.push(AppRoutes.summaryWithId(d.after.id)),
                    style: TextButton.styleFrom(foregroundColor: ink),
                    child: Text(zh ? '打开笔记' : 'Open note'),
                  ),
                if (pending || interrupted)
                  FilledButton(
                    onPressed: _busy ? null : () => _act(undo: undoing),
                    style: FilledButton.styleFrom(
                      backgroundColor: ink,
                      foregroundColor: colors.surface,
                    ),
                    child: Text(
                      interrupted
                          ? (zh ? '继续完成' : 'Resume')
                          : create
                          ? (zh ? '确认创建' : 'Create note')
                          : (zh ? '确认修改' : 'Apply changes'),
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

String _field(String key, bool zh) => switch (key) {
  'title' => zh ? '标题' : 'Title',
  'original' => zh ? '页面原文' : 'Original',
  'summary' => zh ? 'AI 总结' : 'AI summary',
  'link' => zh ? '链接' : 'Link',
  'tags' => zh ? '标签' : 'Tags',
  'folder' => zh ? '文件夹' : 'Folder',
  _ => zh ? '笔记正文' : 'Note text',
};

class _FieldChange extends StatelessWidget {
  final String field, before, after;
  final bool expanded, zh, metadata;
  const _FieldChange({
    required this.field,
    required this.before,
    required this.after,
    required this.expanded,
    required this.zh,
    required this.metadata,
  });
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final edits = noteDifferences(before, after, metadata: metadata);
    Widget line(String source, bool added, [NoteRange? range]) {
      final dark = theme.brightness == Brightness.dark;
      final color = added
          ? (dark ? const Color(0xff83dfc3) : const Color(0xff056149))
          : (dark ? const Color(0xffffb9b2) : const Color(0xff9c3233));
      final highlight = TextStyle(
        color: color,
        backgroundColor: color.withValues(alpha: 0.09),
      );
      final spans = <InlineSpan>[];
      if (source.isEmpty) {
        spans.add(TextSpan(text: zh ? '（空）' : '(empty)', style: highlight));
      } else if (range == null) {
        var cursor = 0;
        for (final pair in edits) {
          final part = added ? pair.after : pair.before;
          if (cursor < part.start) {
            spans.add(TextSpan(text: source.substring(cursor, part.start)));
          }
          if (part.start < part.end) {
            spans.add(
              TextSpan(
                text: source.substring(part.start, part.end),
                style: highlight,
              ),
            );
          }
          cursor = part.end;
        }
        if (cursor < source.length) {
          spans.add(TextSpan(text: source.substring(cursor)));
        }
      } else {
        final change = source.substring(range.start, range.end);
        var snippet = change.characters.take(150).toString();
        // Include the context of short replacements such as "3" → "5".
        final lineStart = range.start == 0
            ? 0
            : source.lastIndexOf('\n', range.start - 1) + 1;
        final lineEnd = source.indexOf('\n', range.end);
        final prefix = source.substring(lineStart, range.start);
        final suffix = source.substring(
          range.end,
          lineEnd == -1 ? source.length : lineEnd,
        );
        final lead = prefix.characters.takeLast(24).toString();
        final end = suffix.characters.take(24).toString();
        final truncated = snippet.length < change.length;
        if (change.trim().isEmpty) {
          snippet = snippet
              .replaceAll('\r\n', '\n')
              .replaceAll('\n', '↵')
              .replaceAll('\t', '⇥')
              .replaceAll(' ', '·');
        }
        spans.addAll([
          TextSpan(text: lead.length < prefix.length ? '…$lead' : lead),
          TextSpan(text: snippet, style: highlight),
          TextSpan(
            text: truncated
                ? '…'
                : end.length < suffix.length
                ? '$end…'
                : end,
          ),
        ]);
      }
      return Padding(
        padding: const EdgeInsets.only(top: 5),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 22,
              child: Text(
                added ? '+' : '−',
                semanticsLabel: added
                    ? (zh ? '修改后' : 'After')
                    : (zh ? '修改前' : 'Before'),
                style: TextStyle(
                  color: color,
                  fontWeight: FontWeight.bold,
                  fontSize: 16,
                ),
              ),
            ),
            Expanded(
              child: SelectableText.rich(
                TextSpan(
                  style: theme.textTheme.bodyMedium?.copyWith(
                    height: 1.55,
                    color: theme.colorScheme.onSurface,
                  ),
                  children: spans,
                ),
              ),
            ),
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            field,
            style: theme.textTheme.labelMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          if (expanded) ...[
            line(before, false),
            line(after, true),
          ] else ...[
            for (final edit in edits.take(3)) ...[
              if (edit.before.start < edit.before.end)
                line(before, false, edit.before),
              if (edit.after.start < edit.after.end)
                line(after, true, edit.after),
            ],
            if (edits.length > 3)
              Text(
                zh
                    ? '另有 ${edits.length - 3} 处修改，展开查看'
                    : '${edits.length - 3} more changes. Expand to review.',
                style: theme.textTheme.bodySmall,
              ),
          ],
        ],
      ),
    );
  }
}

class _SyncLine extends ConsumerWidget {
  final NoteEditor editor;
  final NoteProposal draft;
  const _SyncLine({required this.editor, required this.draft});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final zh = ref.watch(stringsProvider).isChinese;
    final state = ref.watch(
      _syncState((owner: editor.binding.ownerUserId, id: draft.after.id)),
    );
    final deleted =
        draft.decision == NoteDecision.undone && draft.before == null;
    final local = deleted
        ? (zh ? '本机已删除' : 'Deleted locally')
        : (zh ? '已保存在本机' : 'Saved locally');
    final text = switch (state.valueOrNull) {
      _Sync.local => zh ? '$local · 云同步已关闭' : '$local · Cloud sync off',
      _Sync.synced => zh ? '已同步到云端' : 'Synced to cloud',
      _Sync.conflict =>
        zh ? '存在同步冲突，请在账号页处理' : 'Resolve sync conflict in Account',
      _Sync.retry => zh ? '$local · 等待重试' : '$local · Waiting to retry',
      _Sync.changed => zh ? '云端版本待核对' : 'Cloud version unverified',
      _ => zh ? '$local · 待同步' : '$local · Sync pending',
    };
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Text(
        deleted ||
                state.valueOrNull == _Sync.local ||
                draft.after.attachments.isEmpty
            ? text
            : '$text · ${zh ? '仅同步附件信息' : 'Attachment metadata only'}',
        style: Theme.of(context).textTheme.bodySmall,
      ),
    );
  }
}
