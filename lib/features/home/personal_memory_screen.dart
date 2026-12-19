import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../config/routes.dart';
import '../../data/services/account_vault.dart';
import '../../data/services/memory_retriever.dart';
import '../../data/services/memory_sync_state.dart';
import '../../data/services/personal_profile.dart';
import '../../shared/providers/auth_provider.dart';
import '../../shared/providers/locale_provider.dart';
import '../../shared/providers/sync_providers.dart';
import '../../shared/widgets/glass_physics.dart';
import '../../shared/widgets/glass_surface.dart';

String _title(bool zh) => zh ? '关于我' : 'About me';

class PersonalMemoryCard extends ConsumerStatefulWidget {
  const PersonalMemoryCard({super.key});

  @override
  ConsumerState<PersonalMemoryCard> createState() => _PersonalMemoryCardState();
}

class _PersonalMemoryCardState extends ConsumerState<PersonalMemoryCard>
    with SingleTickerProviderStateMixin {
  static const _borderRadius = 24.0;
  static const _restHeight = 72.0;

  late final Ticker _ticker;
  Duration? _lastTick;

  final GlassSpring _press = GlassSpring(0.0);
  final GlassSpring _scale = GlassSpring(1.0);
  final GlassPressLightState _light = GlassPressLightState();

  int? _activePointer;
  Offset? _downPosition;
  bool _hovered = false;
  bool _pressed = false;
  Offset _lightDir = const Offset(0.7, -0.7);
  double _lightLean = 0.0;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_onTick);
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  void _wake() {
    if (!mounted) return;
    if (!_ticker.isActive) {
      _lastTick = null;
      _ticker.start();
    }
  }

  void _onTick(Duration elapsed) {
    final dt = _lastTick == null
        ? 1.0 / 60.0
        : (elapsed - _lastTick!).inMicroseconds / 1e6;
    _lastTick = elapsed;

    final reducedMotion = mounted && MediaQuery.disableAnimationsOf(context);
    final targetPress = !reducedMotion && _pressed ? 1.0 : 0.0;
    final targetScale = reducedMotion
        ? 1.0
        : (_pressed
              ? 0.985
              : _hovered
              ? 1.008
              : 1.0);

    var moving = false;
    if (reducedMotion) {
      _press.snap(0.0);
      _scale.snap(1.0);
      _light.reset();
    } else {
      if (_press.step(targetPress, GlassSprings.press, dt)) moving = true;
      if (_scale.step(targetScale, GlassSprings.press, dt)) moving = true;
      if (_light.step(dt, reducedMotion: false)) moving = true;
    }

    if (!moving && _ticker.isActive) {
      _ticker.stop();
      _lastTick = null;
    }
    if (mounted) setState(() {});
  }

  void _handlePointerDown(PointerDownEvent event) {
    if (_activePointer != null) return;
    final box = context.findRenderObject();
    final size = box is RenderBox && box.hasSize
        ? box.size
        : const Size(320, _restHeight);
    final localFromCenter =
        event.localPosition - Offset(size.width * 0.5, size.height * 0.5);

    _activePointer = event.pointer;
    _downPosition = event.position;
    _pressed = true;
    if (localFromCenter.distance > 1.0) {
      _lightDir = localFromCenter / localFromCenter.distance;
      _lightLean = 0.35;
    }

    if (!MediaQuery.disableAnimationsOf(context)) {
      _light.pressDown(localFromCenter, size, isButton: true);
      _wake();
    }
    setState(() {});
  }

  void _handlePointerMove(PointerMoveEvent event) {
    if (_activePointer != event.pointer) return;
    final down = _downPosition;
    if (down != null && (event.position - down).distance > 14.0) {
      _releasePointer();
    }
  }

  void _releasePointer() {
    if (_activePointer == null && !_pressed) return;
    _activePointer = null;
    _downPosition = null;
    _pressed = false;
    if (!_hovered) _lightLean = 0.0;
    _light.release();
    if (mounted && !MediaQuery.disableAnimationsOf(context)) {
      _wake();
    } else if (mounted) {
      setState(() {});
    }
  }

  void _handleHoverMove(PointerHoverEvent event) {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    final delta =
        event.localPosition -
        Offset(box.size.width * 0.5, box.size.height * 0.5);
    if (delta.distance > 1.0) {
      setState(() {
        _lightDir = delta / delta.distance;
        _lightLean = 0.36;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final zh = ref.watch(stringsProvider).isChinese;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final pc = _press.x.clamp(0.0, 1.0);
    final scaleVal = _scale.x.clamp(0.95, 1.03);

    final optics = GlassOptics(
      bevel: glassLerp(54.0, 60.0, pc),
      refract: 38.0,
      dispersion: 0.14,
      bendCurve: 1.9,
      bendDepth: 1.15,
      frostBlur: 4.2,
      tintCover: dark ? 0.42 : 0.56,
      saturation: 1.45,
      rim: dark ? 0.64 : 0.66,
      topRefl: dark ? 0.20 : 0.04,
      inner: dark ? 0.08 : 0.025,
      caustic: 0.09,
      shadowOpacity: 0.0,
      shadowSoftness: 0.0,
      shadowOffset: 0.0,
      shadowFlush: true,
      outlineColor: dark ? Colors.white : const Color(0xFF4A789B),
      outlineAlpha: dark ? 0.22 : 0.15,
      outlineWidth: 0.9,
    );

    final tintColor = dark
        ? const Color(0xFF1D2936)
        : Color.lerp(Colors.white, colors.primary, 0.05)!;

    Widget card = RepaintBoundary(
      child: GlassSurface(
        material: GlassMaterial.clear,
        optics: optics,
        tintColor: tintColor,
        borderRadius: _borderRadius,
        restHeight: _restHeight,
        canvasOverflow: const EdgeInsets.all(4),
        glowCenter: _light.glowLocal,
        glowRadius: _light.glowRadius,
        glowAmount: _light.glowAmount,
        lightCenter: _light.lightLocal,
        lightRadius: _light.lightRadius,
        lightStrength: _light.lightStrength,
        lightDir: _lightDir,
        lightLean: _lightLean,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(_borderRadius),
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: dark
                    ? [
                        Colors.white.withValues(alpha: 0.08),
                        Colors.white.withValues(alpha: 0.01),
                        colors.primary.withValues(alpha: 0.05),
                      ]
                    : [
                        Colors.white.withValues(alpha: 0.42),
                        Colors.white.withValues(alpha: 0.06),
                        colors.primary.withValues(alpha: 0.06),
                      ],
                stops: const [0.0, 0.52, 1.0],
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              child: Row(
                children: [
                  Image.asset(
                    'assets/branding/memora_logo.png',
                    width: 32,
                    height: 32,
                    fit: BoxFit.contain,
                    excludeFromSemantics: true,
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          _title(zh),
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          zh
                              ? 'Memora 记住的关于你的事'
                              : 'What Memora remembers about you',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Icon(
                    Icons.chevron_right_rounded,
                    color: colors.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    if ((scaleVal - 1.0).abs() > 0.001) {
      card = Transform.scale(scale: scaleVal, child: card);
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Semantics(
        button: true,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) {
            _hovered = true;
            if (!MediaQuery.disableAnimationsOf(context)) {
              _wake();
            } else {
              setState(() {});
            }
          },
          onHover: _handleHoverMove,
          onExit: (_) {
            _hovered = false;
            _lightLean = 0.0;
            if (!MediaQuery.disableAnimationsOf(context)) {
              _wake();
            } else {
              setState(() {});
            }
          },
          child: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: _handlePointerDown,
            onPointerMove: _handlePointerMove,
            onPointerUp: (_) => _releasePointer(),
            onPointerCancel: (_) => _releasePointer(),
            child: GestureDetector(
              key: const ValueKey('personal-memory-card'),
              behavior: HitTestBehavior.opaque,
              onTap: () => context.push(AppRoutes.personalMemory),
              onTapCancel: _releasePointer,
              child: card,
            ),
          ),
        ),
      ),
    );
  }
}

typedef _Snapshot = ({
  List<MemoryFact> facts,
  List<ProfileTopic> topics,
  bool disputed,
  bool paused,
  bool pending,
});

// Reading this page must never initialize a learner or create sync events.
final _snapshot = FutureProvider.autoDispose.family<_Snapshot, String>((
  ref,
  account,
) async {
  final vault = AccountVault.current;
  final outbox = ref.watch(syncOutboxProvider);
  final sourceChanges = outbox.agentSourceChanges.listen(
    (_) => ref.invalidateSelf(),
  );
  ref.onDispose(sourceChanges.cancel);
  final changes = MemorySyncState.changes
      .where((id) => id == account)
      .listen((_) => ref.invalidateSelf());
  ref.onDispose(changes.cancel);
  final state = await MemorySyncState.read(vault, account);
  final sources = state['syncSourceIds'] as Map?;
  final pendingSources = sources == null
      ? null
      : await outbox.pendingAgentChanges(account, readOnly: true);
  final blocked = pendingSources?.blockedSources ?? const <String>{};
  if (!identical(vault, AccountVault.current) || !vault.permits(account)) {
    throw StateError('Account changed');
  }
  final disputed = Set<String>.from(state['syncDisputed'] as List? ?? const []);
  final conflicts = state['syncConflicts'] as Map? ?? const {};
  final now = DateTime.now().millisecondsSinceEpoch;
  final facts = <MemoryFact>[];
  for (final entry in (state['facts'] as Map? ?? const {}).entries) {
    final key = entry.key as String;
    final id = MemorySyncState.item(account, key);
    if (disputed.contains(id) || conflicts.containsKey(id)) continue;
    final fact = MemoryFact.fromMap(key, entry.value as Map);
    if (blocked.isNotEmpty && !fact.explicit) {
      final ids =
          (sources?[id] as List?)?.whereType<String>() ?? const <String>[];
      if (ids.any(blocked.contains) ||
          blocked.contains(fact.origin) ||
          blocked.contains(fact.questionId) ||
          fact.support.any(blocked.contains) ||
          (ids.isEmpty &&
              pendingSources?.withdrawal == true &&
              fact.source != 'note')) {
        continue;
      }
    }
    if (!fact.expired(now)) facts.add(fact);
  }
  facts.sort((a, b) => b.at.compareTo(a.at));
  final nextExpiry = facts
      .map((f) => f.expiresAt)
      .whereType<int>()
      .fold<int?>(null, (n, t) => n == null || t < n ? t : n);
  if (nextExpiry != null) {
    final timer = Timer(
      Duration(milliseconds: nextExpiry - now),
      ref.invalidateSelf,
    );
    ref.onDispose(timer.cancel);
  }
  final doc = state['personalProfile'];
  return (
    facts: facts,
    topics: PersonalProfile.read(account, state, facts),
    pending: doc is Map && doc['pending'] == true,
    disputed: disputed.isNotEmpty || conflicts.isNotEmpty,
    paused: state['paused'] == true,
  );
});

class PersonalMemoryScreen extends ConsumerWidget {
  const PersonalMemoryScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(stringsProvider);
    final zh = s.isChinese;
    final account = ref.watch(
      currentSessionProvider.select((session) => session?.user.id),
    );
    return Scaffold(
      appBar: AppBar(title: Text(_title(zh))),
      body: SafeArea(
        child: account == null
            ? Center(
                child: FilledButton(
                  onPressed: () => context.push(AppRoutes.settingsLogin),
                  child: Text(
                    zh ? '登录后查看个人记忆' : 'Sign in to view personal memories',
                  ),
                ),
              )
            : ref
                  .watch(_snapshot(account))
                  .when(
                    skipLoadingOnRefresh: false,
                    loading: () =>
                        const Center(child: CircularProgressIndicator()),
                    error: (_, _) => Center(
                      child: TextButton(
                        onPressed: () => ref.invalidate(_snapshot(account)),
                        child: Text(s.retry),
                      ),
                    ),
                    data: (data) => ListView(
                      key: ValueKey(account),
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
                      children: [
                        if (data.paused)
                          ListTile(
                            leading: const Icon(Icons.pause_circle_outline),
                            title: Text(
                              zh
                                  ? '长期记忆已暂停，已保存的内容仍会保留。'
                                  : 'Memory is paused. Saved memories are retained.',
                            ),
                          ),
                        if (data.disputed)
                          ListTile(
                            leading: const Icon(Icons.sync_problem_rounded),
                            title: Text(
                              zh ? '有记忆待确认' : 'Some memories need confirmation',
                            ),
                            subtitle: Text(
                              zh
                                  ? '可在对话中更正，或查看同步冲突。'
                                  : 'Correct it in chat or review sync conflicts.',
                            ),
                            trailing: const Icon(Icons.chevron_right_rounded),
                            onTap: () =>
                                context.push(AppRoutes.settingsSyncConflicts),
                          ),
                        if (data.pending && !data.paused)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                            child: Text(
                              zh
                                  ? '正在整理最近的对话'
                                  : 'Organizing recent conversations',
                              style: Theme.of(context).textTheme.bodyMedium
                                  ?.copyWith(
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.onSurfaceVariant,
                                  ),
                            ),
                          ),
                        if (data.facts.isNotEmpty)
                          ..._profileRows(data, zh)
                        else if (!data.disputed && !data.pending)
                          Padding(
                            padding: const EdgeInsets.only(top: 48, bottom: 12),
                            child: Text(
                              zh ? '还没有个人记忆' : 'No personal memories yet',
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                          ),
                        Padding(
                          padding: const EdgeInsets.all(14),
                          child: Text(
                            zh
                                ? '想让我记住、更正或忘记什么，直接在对话里告诉我就好。'
                                : 'Ask me in chat to remember, correct, or forget something.',
                            style: Theme.of(context).textTheme.bodyMedium
                                ?.copyWith(
                                  color: Theme.of(
                                    context,
                                  ).colorScheme.onSurfaceVariant,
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

class _ProfileSection extends StatelessWidget {
  const _ProfileSection({required this.topic, required this.zh});
  final ProfileTopic topic;
  final bool zh;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: GlassCard(
        borderRadius: 22,
        showShadow: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (topic.title.isNotEmpty)
                Semantics(
                  header: true,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(18, 10, 18, 6),
                    child: Text(
                      topic.title,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: theme.colorScheme.onSurface,
                      ),
                    ),
                  ),
                ),
              for (final (i, p) in topic.points.indexed) ...[
                if (i != 0)
                  Divider(
                    height: 1,
                    thickness: .7,
                    indent: 18,
                    endIndent: 18,
                    color: theme.colorScheme.onSurface.withValues(alpha: .1),
                  ),
                if (p.sources.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 12,
                    ),
                    child: Text(p.text, style: theme.textTheme.bodyLarge),
                  )
                else
                  ExpansionTile(
                    key: ObjectKey(p.sources),
                    iconColor: theme.colorScheme.primary,
                    collapsedIconColor: theme.colorScheme.onSurfaceVariant
                        .withValues(alpha: .74),
                    shape: const Border(),
                    collapsedShape: const Border(),
                    tilePadding: const EdgeInsets.symmetric(horizontal: 18),
                    title: Text(
                      p.text,
                      style: theme.textTheme.bodyLarge?.copyWith(height: 1.5),
                    ),
                    childrenPadding: const EdgeInsets.fromLTRB(18, 0, 18, 14),
                    expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        p.sources.every((f) => f.source == 'pattern')
                            ? (zh
                                  ? '多次对话中的线索'
                                  : 'Patterns across conversations')
                            : (zh ? '依据的内容' : 'Supporting memories'),
                        style: theme.textTheme.labelLarge?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      for (final f in p.sources)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            f.text,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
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
    );
  }
}

Iterable<Widget> _profileRows(_Snapshot data, bool zh) sync* {
  final represented = {
    for (final t in data.topics)
      for (final p in t.points)
        for (final f in p.sources) f.key,
  };
  final remaining = data.facts
      .where((f) => !represented.contains(f.key))
      .toList();
  final identities = remaining.where((f) => f.identity).toList();
  ProfilePoint raw(MemoryFact f) => (text: f.evidence, sources: <MemoryFact>[]);
  if (data.topics.isNotEmpty && identities.isNotEmpty) {
    yield _ProfileSection(
      topic: (
        title: zh ? '基本信息' : 'About you',
        points: identities.map(raw).toList(),
      ),
      zh: zh,
    );
    remaining.removeWhere((f) => f.identity);
  }
  for (final topic in data.topics) {
    yield _ProfileSection(zh: zh, topic: topic);
  }
  // Keep an unabridged fallback, including newly synced and legacy facts.
  // Bound the amount of text a single lazy list child has to lay out.
  for (var first = 0; first < remaining.length; first += 8) {
    yield _ProfileSection(
      zh: zh,
      topic: (
        title: data.topics.isNotEmpty && first == 0
            ? (zh ? '其他记忆' : 'Other memories')
            : '',
        points: remaining.skip(first).take(8).map(raw).toList(),
      ),
    );
  }
}
