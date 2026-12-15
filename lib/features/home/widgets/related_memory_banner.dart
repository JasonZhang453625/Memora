import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../config/routes.dart';
import '../../../data/services/related_memory.dart';
import '../../../shared/providers/article_providers.dart';
import '../../../shared/providers/sync_providers.dart';
import '../../../shared/providers/auth_provider.dart';
import '../../../shared/providers/locale_provider.dart';
import '../../../shared/providers/recall_preferences_provider.dart';

/// This tab stays mounted in an IndexedStack, including behind other routes.
class RelatedMemoryBanner extends ConsumerWidget {
  const RelatedMemoryBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = GoRouter.maybeOf(context);
    if (router == null ||
        !TickerMode.valuesOf(context).enabled ||
        ModalRoute.isCurrentOf(context) != true) {
      return const SizedBox.shrink();
    }
    final settings = ref.watch(recallPreferencesProvider);
    if (settings == null || !settings.suggestions) {
      return const SizedBox.shrink();
    }
    return ListenableBuilder(
      listenable: router.routerDelegate,
      builder: (context, _) {
        final route = router.routerDelegate.currentConfiguration;
        if (route.isEmpty ||
            route.last.matchedLocation != AppRoutes.knowledge) {
          return const SizedBox.shrink();
        }
        return _Suggestion(key: ValueKey(settings.owner));
      },
    );
  }
}

class _Suggestion extends ConsumerStatefulWidget {
  const _Suggestion({super.key});

  @override
  ConsumerState<_Suggestion> createState() => _SuggestionState();
}

class _SuggestionState extends ConsumerState<_Suggestion>
    with WidgetsBindingObserver {
  RelatedMemory? _shown;
  bool _pending = false;
  bool get _foreground =>
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    setState(() {
      if (state != AppLifecycleState.resumed) _shown = null;
    });
  }

  bool get _ownsLibrary => ref
      .read(syncStateProvider)
      .permitsVaultAccess(
        ref.read(currentSessionProvider)?.user.id,
        automatic: true,
      );

  bool _current(RelatedMemory pair) {
    if (!mounted ||
        !_foreground ||
        !_ownsLibrary ||
        !TickerMode.valuesOf(context).enabled) {
      return false;
    }
    final route = GoRouter.of(context).routerDelegate.currentConfiguration;
    if (route.isEmpty || route.last.matchedLocation != AppRoutes.knowledge) {
      return false;
    }
    final settings = ref.read(recallPreferencesProvider);
    if (settings == null ||
        !settings.suggestions ||
        widget.key != ValueKey(settings.owner)) {
      return false;
    }
    final repo = ref.read(articleRepositoryProvider).asData?.value;
    final recent = repo?.getById(pair.recentId);
    final favorite = repo?.getById(pair.favoriteId);
    return recent != null &&
        favorite != null &&
        relatedMemory([recent, favorite], DateTime.now()) == pair;
  }

  void _schedule() {
    if (_pending) return;
    _pending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        if (!mounted || !_foreground) return;
        try {
          await ref.read(syncStateProvider).loadVaultAccess();
        } catch (_) {
          return;
        }
        if (!mounted || !_foreground || !_ownsLibrary) return;
        final articles = ref.read(articlesProvider).asData?.value;
        if (articles == null) return;
        final now = DateTime.now();
        final candidate = relatedMemory(articles, now);
        if (candidate == null || !_current(candidate)) return;
        final claimed = await ref
            .read(recallPreferencesProvider.notifier)
            .claimSuggestion(now);
        if (claimed && _current(candidate)) setState(() => _shown = candidate);
      } finally {
        _pending = false;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!_foreground) return const SizedBox.shrink();
    final settings = ref.watch(recallPreferencesProvider);
    final pair = _shown;
    if (pair == null && settings?.due(DateTime.now()) != true) {
      return const SizedBox.shrink();
    }
    final articles = ref.watch(articlesProvider);
    if (!articles.hasValue || articles.isLoading || articles.hasError) {
      return const SizedBox.shrink();
    }
    if (pair == null) {
      _schedule();
      return const SizedBox.shrink();
    }
    if (!_current(pair)) return const SizedBox.shrink();

    final zh = ref.watch(stringsProvider).isChinese;
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Material(
        color: colors.secondaryContainer,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: Row(
          children: [
            Expanded(
              child: TextButton.icon(
                key: const ValueKey('open-related-memory'),
                icon: const Icon(Icons.history_rounded, size: 20),
                label: Text(
                  zh
                      ? '新收藏和一条星标记忆有关，回顾一下'
                      : 'Revisit a favorite related to a recent save',
                ),
                style: TextButton.styleFrom(
                  foregroundColor: colors.onSecondaryContainer,
                  alignment: Alignment.centerLeft,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 12,
                  ),
                ),
                onPressed: () {
                  final valid = _current(pair);
                  setState(() => _shown = null);
                  if (valid) {
                    context.push(
                      AppRoutes.summaryWithId(
                        Uri.encodeComponent(pair.favoriteId),
                      ),
                    );
                  }
                },
              ),
            ),
            IconButton(
              tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
              onPressed: () => setState(() => _shown = null),
              icon: Icon(
                Icons.close_rounded,
                size: 18,
                color: colors.onSecondaryContainer,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
