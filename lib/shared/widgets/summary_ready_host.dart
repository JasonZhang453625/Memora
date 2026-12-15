import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../config/routes.dart';
import '../../data/models/passage.dart';
import '../providers/article_providers.dart';
import '../providers/display_providers.dart';
import '../providers/locale_provider.dart';
import '../utils/breakpoints.dart';
import 'glass_toast.dart';

/// Lives above routes, so closing the composer or leaving a note does not
/// drop its receipt. Background completions wait for a visible app window.
class SummaryReadyHost extends ConsumerStatefulWidget {
  const SummaryReadyHost({
    super.key,
    required this.router,
    required this.child,
  });

  final GoRouter router;
  final Widget child;

  @override
  ConsumerState<SummaryReadyHost> createState() => _SummaryReadyHostState();
}

class _SummaryReadyHostState extends ConsumerState<SummaryReadyHost>
    with WidgetsBindingObserver {
  final _pending = <String, SummaryReady>{};
  Timer? _timer;
  bool _keyboard = false;
  String? _toast;
  int _count = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
    _schedule();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _schedule();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }

  void _schedule() {
    if (_pending.isEmpty || _keyboard) return;
    _timer ??= Timer(const Duration(milliseconds: 360), _flush);
  }

  Article? _current(SummaryReady item) {
    return ref
        .read(articlesProvider)
        .valueOrNull
        ?.where(
          (a) =>
              a.id == item.articleId &&
              a.createdAt.isAtSameMomentAs(item.createdAt) &&
              a.hasSummary,
        )
        .firstOrNull;
  }

  bool _alreadyViewing(Article a) {
    final route = widget.router.state;
    return route.matchedLocation == AppRoutes.summaryWithId(a.id) ||
        route.matchedLocation == AppRoutes.knowledge &&
            MediaQuery.sizeOf(context).width >= desktopBreakpoint &&
            ref.read(selectedArticleIdProvider) == a.id;
  }

  void _flush() {
    _timer = null;
    final state = WidgetsBinding.instance.lifecycleState;
    if (_keyboard || state != null && state != AppLifecycleState.resumed) {
      return;
    }

    final ready = _pending.values
        .where((item) => _current(item) != null)
        .toList();
    _pending.clear();
    if (ready.isEmpty) return;
    final item = ready.last;
    final article = _current(item)!;
    final zh = ref.read(stringsProvider).isChinese;
    final controller = GlassToast.maybeControllerOf(context)!;
    // Only fold our own receipts together, never dismiss unrelated feedback.
    if (controller.items.any((entry) => entry.id == _toast)) {
      controller.dismiss(_toast!);
    } else {
      _count = 0;
    }
    _count += ready.length;
    final multiple = _count > 1;
    final here = _alreadyViewing(article);
    final title = article.title.trim().replaceAll(RegExp(r'\s+'), ' ');
    final preview = title.characters.take(26).toString();
    _toast = controller.show(
      title: multiple
          ? (zh ? '$_count 条记忆的摘要已完成' : '$_count summaries ready')
          : (zh ? '摘要已完成' : 'Summary ready'),
      description: here || title.isEmpty
          ? null
          : (preview == title ? title : '$preview…'),
      icon: Icon(
        Icons.check_circle_rounded,
        color: Theme.of(context).colorScheme.primary,
        size: 22,
      ),
      actionLabel: here
          ? null
          : multiple
          ? (zh ? '查看最新' : 'View latest')
          : (zh ? '查看' : 'View'),
      onAction: here
          ? null
          : () {
              if (!mounted) return;
              final latest = _current(item);
              if (latest == null || _alreadyViewing(latest)) return;
              widget.router.push(
                AppRoutes.summaryWithId(latest.id),
                extra: latest,
              );
            },
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(summaryReadyProvider, (_, next) {
      if (next == null) return;
      _pending[next.articleId] = next;
      _schedule();
    });
    return widget.child;
  }
}
