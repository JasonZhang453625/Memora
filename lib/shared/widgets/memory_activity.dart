import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../config/routes.dart';
import '../../data/models/passage.dart';
import '../providers/ai_providers.dart';
import '../providers/article_providers.dart';
import '../providers/auth_provider.dart';
import '../providers/folder_providers.dart';
import '../providers/locale_provider.dart';
import '../providers/pipeline_provider.dart';
import '../utils/processing_error_messages.dart';
import '../utils/snackbar_helpers.dart';
import 'memora_wave.dart';

enum _Phase {
  queued('等待处理', 'Queued', icon: Icons.schedule_rounded),
  signIn('已保存到访客资料库', 'Saved as a guest', icon: Icons.person_outline_rounded),
  unavailable('等待 AI 服务', 'Waiting for AI', icon: Icons.cloud_off_outlined),
  originalDevice(
    '等待原设备处理',
    'Waiting for original device',
    icon: Icons.devices_rounded,
  ),
  opening('正在打开网页', 'Opening page', wave: WaveForm.lift),
  reading('正在阅读正文', 'Reading page', wave: WaveForm.breaker),
  document('正在阅读文件', 'Reading document', wave: WaveForm.breaker),
  sources('正在阅读资料', 'Reading sources', wave: WaveForm.breaker),
  image('正在识别图片', 'Reading images', wave: WaveForm.gathering),
  summary('正在生成摘要', 'Writing summary', wave: WaveForm.crest),
  combined('正在生成摘要并归类', 'Summarizing and organizing', wave: WaveForm.crest),
  fullText('正在保存原文', 'Saving text', wave: WaveForm.flick),
  tags('正在整理标签', 'Organizing tags', wave: WaveForm.flick),
  folder('正在归类', 'Organizing', wave: WaveForm.organizing),
  indexing('正在建立索引', 'Indexing', wave: WaveForm.ripple),
  retry('待重试', 'Retry available', icon: Icons.refresh_rounded);

  const _Phase(this.zh, this.en, {this.wave, this.icon});
  final String zh;
  final String en;
  final WaveForm? wave;
  final IconData? icon;
}

_Phase _phase(WidgetRef ref, Article article) {
  if (article.processingStatus == ProcessingStatus.failed) return _Phase.retry;
  if (article.isLocalAttachment &&
      ref.watch(
        missingSourceFilesProvider.select((ids) => ids.contains(article.id)),
      )) {
    return _Phase.originalDevice;
  }
  final gateway = ref.watch(summaryAiGatewayProvider);
  final waitingForVision =
      article.isLocalImage &&
      article.imageUnderstanding == null &&
      ref.watch(imageUnderstandingServiceProvider) == null;
  if (waitingForVision || !article.isFullText && gateway == null) {
    final auth = ref.watch(authControllerProvider);
    if (auth.isLoading) return _Phase.queued;
    if (auth.valueOrNull == null) return _Phase.signIn;
    if (ref.watch(hostedAiCapabilitiesProvider).isLoading) return _Phase.queued;
    return _Phase.unavailable;
  }
  // A retry can retain a classification checkpoint even while queued.
  if (article.processingStatus == ProcessingStatus.pending) {
    return _Phase.queued;
  }
  return switch (article.processingStage) {
    ProcessingStage.metadata => _Phase.opening,
    ProcessingStage.content when article.isLocalAttachment =>
      article.hasSourceLink ? _Phase.sources : _Phase.document,
    ProcessingStage.content => _Phase.reading,
    ProcessingStage.imageUnderstanding => _Phase.image,
    ProcessingStage.summary when article.isFullText => _Phase.fullText,
    ProcessingStage.summary
        when gateway?.supportsArticleSummary == true &&
            article.folderId == null &&
            ref.watch(foldersProvider).valueOrNull?.isNotEmpty == true =>
      _Phase.combined,
    ProcessingStage.summary => _Phase.summary,
    ProcessingStage.tags => _Phase.tags,
    ProcessingStage.folderSuggestion => _Phase.folder,
    ProcessingStage.indexing => _Phase.indexing,
    null => _Phase.queued,
  };
}

/// The list and the reader render the same persisted step. A queued or
/// blocked item has a still icon, so only the active worker animates.
class MemoryActivity extends ConsumerStatefulWidget {
  const MemoryActivity({
    super.key,
    required this.article,
    this.compact = false,
  });

  final Article article;
  final bool compact;

  @override
  ConsumerState<MemoryActivity> createState() => _MemoryActivityState();
}

class _MemoryActivityState extends ConsumerState<MemoryActivity> {
  bool _retrying = false;

  Future<void> _retry() async {
    if (_retrying) return;
    final current = ref
        .read(articlesProvider)
        .valueOrNull
        ?.where((item) => item.id == widget.article.id)
        .firstOrNull;
    if (current == null ||
        current.processingStatus != ProcessingStatus.failed) {
      return;
    }
    setState(() => _retrying = true);
    try {
      await ref.read(processingQueueProvider).retry(current);
    } catch (_) {
      if (mounted) {
        showAppSnackBar(
          context,
          message: ref.read(stringsProvider).isChinese
              ? '未能重新开始，请稍后重试'
              : 'Could not restart. Try again later.',
        );
      }
    } finally {
      if (mounted) setState(() => _retrying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final a = widget.article;
    final s = ref.watch(stringsProvider);
    final zh = s.isChinese;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final phase = _phase(ref, a);
    final compact = widget.compact;
    final moving = phase.wave != null;
    final color = MediaQuery.highContrastOf(context)
        ? colors.onSurface
        : moving
        ? Color.lerp(colors.onSurface, colors.primary, dark ? .56 : .38)!
        : colors.onSurface.withValues(alpha: .74);
    final still = MediaQuery.disableAnimationsOf(context);
    final label = zh ? phase.zh : phase.en;
    final row = Row(
      key: ValueKey(phase),
      children: [
        if (moving)
          MemoraWave(form: phase.wave!, size: compact ? 17 : 25)
        else
          Icon(phase.icon, size: compact ? 15 : 21, color: color),
        SizedBox(width: compact ? 5 : 8),
        Expanded(
          child: Text(
            label,
            maxLines: compact ? 1 : null,
            overflow: compact ? TextOverflow.ellipsis : null,
            style:
                (compact
                        ? theme.textTheme.bodySmall
                        : theme.textTheme.titleSmall)
                    ?.copyWith(color: color, fontWeight: FontWeight.w600),
          ),
        ),
      ],
    );
    final headline = Semantics(
      container: true,
      liveRegion: !compact,
      excludeSemantics: true,
      label: label,
      child: AnimatedSwitcher(
        duration: still ? Duration.zero : const Duration(milliseconds: 190),
        reverseDuration: still
            ? Duration.zero
            : const Duration(milliseconds: 100),
        child: row,
      ),
    );
    if (compact) return headline;

    final detail = switch (phase) {
      _Phase.signIn =>
        zh
            ? '访客记忆仅保存在本机。如需 AI 整理，请登录后在账号中重新添加。'
            : 'Guest memories stay on this device. To use AI, sign in and add this item again.',
      _Phase.unavailable =>
        zh ? '记忆已保存，AI 服务暂时不可用。' : 'Saved. AI is temporarily unavailable.',
      _Phase.originalDevice =>
        zh
            ? '附件只保存在添加它的设备上，请在那台设备上打开记忆海。'
            : 'Open Memora on the device where you added these files.',
      _Phase.retry =>
        zh
            ? localizedProcessingError(
                s,
                a.processingError,
                fallbackStage: a.processingStage,
              )
            : (a.hasSummary
                  ? 'The previous summary is still available.'
                  : 'Your memory is saved. Processing stopped before the summary was ready.'),
      _ when a.regenerateMemory && a.hasSummary =>
        zh
            ? '新摘要完成前，仍可阅读上一版。'
            : 'You can read the previous summary while it updates.',
      _ when !a.hasSummary && !a.isFullText =>
        zh
            ? '可以先离开，摘要完成后会在应用内提醒你。'
            : 'You can leave this page. We’ll let you know in the app when the summary is ready.',
      _ => null,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        headline,
        if (moving && !a.hasSummary && !a.isFullText) ...[
          const SizedBox(height: 18),
          const _SummaryLines(),
        ],
        if (detail != null) ...[
          const SizedBox(height: 12),
          Text(
            detail,
            style: theme.textTheme.bodySmall?.copyWith(
              height: 1.55,
              color: colors.onSurface.withValues(alpha: .72),
            ),
          ),
        ],
        if (phase == _Phase.retry)
          TextButton.icon(
            onPressed: _retrying ? null : _retry,
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: Text(s.retry),
          ),
        if (phase == _Phase.signIn)
          TextButton(
            onPressed: () => context.push(AppRoutes.settingsLogin),
            child: Text(zh ? '去登录' : 'Sign in'),
          ),
        if (phase == _Phase.unavailable)
          TextButton(
            onPressed: () => ref.invalidate(hostedAiCapabilitiesProvider),
            child: Text(zh ? '重新连接' : 'Reconnect'),
          ),
      ],
    );
  }
}

/// Text baselines catch a single soft highlight. Their lengths are fixed,
/// independent of elapsed time or the number of pipeline stages.
class _SummaryLines extends StatefulWidget {
  const _SummaryLines();

  @override
  State<_SummaryLines> createState() => _SummaryLinesState();
}

class _SummaryLinesState extends State<_SummaryLines>
    with SingleTickerProviderStateMixin {
  late final _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2600),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.highContrastOf(context)) {
      _pulse.value = 0;
    } else if (!_pulse.isAnimating) {
      _pulse.repeat();
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: RepaintBoundary(
      child: CustomPaint(
        size: const Size(double.infinity, 48),
        painter: _LinePainter(_pulse, Theme.of(context).colorScheme),
      ),
    ),
  );
}

class _LinePainter extends CustomPainter {
  _LinePainter(this.motion, this.colors) : super(repaint: motion);
  final Animation<double> motion;
  final ColorScheme colors;

  @override
  void paint(Canvas canvas, Size size) {
    final base = Color.lerp(
      colors.onSurface,
      colors.primary,
      .34,
    )!.withValues(alpha: colors.brightness == Brightness.dark ? .15 : .095);
    final x = size.width * (motion.value * 1.95 - .45);
    final paint = Paint()
      ..strokeWidth = 7
      ..strokeCap = StrokeCap.round
      ..shader =
          LinearGradient(
            colors: [base, colors.primary.withValues(alpha: .23), base],
          ).createShader(
            Rect.fromLTWH(
              x - size.width * .32,
              0,
              size.width * .64,
              size.height,
            ),
          );
    const lengths = [.91, .99, .58];
    for (var i = 0; i < lengths.length; i++) {
      final y = 4.0 + i * 20;
      canvas.drawLine(
        Offset(3.5, y),
        Offset((size.width - 4) * lengths[i], y),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_LinePainter old) =>
      old.colors != colors || old.motion != motion;
}
