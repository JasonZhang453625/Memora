import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import 'glass_backdrop.dart';
import 'glass_physics.dart';
import 'glass_surface.dart';

/// Semantic type for a [GlassToastCard], matching `glass-toast.tsx`.
enum GlassToastType { plain, success, info, warning, error, loading }

/// Data payload for a single Liquid Glass toast notification.
class GlassToastItem {
  final String id;
  final String title;
  final String? description;
  final GlassToastType type;
  final Duration duration;
  final String? actionLabel;
  final VoidCallback? onAction;
  final Widget? icon;

  const GlassToastItem({
    required this.id,
    required this.title,
    this.description,
    this.type = GlassToastType.plain,
    this.duration = const Duration(seconds: 5),
    this.actionLabel,
    this.onAction,
    this.icon,
  });
}

/// Imperative controller managing the active Liquid Glass toast stack.
class GlassToasterController extends ChangeNotifier {
  static const int maxVisible = 3;
  static const Duration leaveDuration = Duration(milliseconds: 150);

  int _seq = 0;
  final List<_ManagedToast> _entries = <_ManagedToast>[];
  bool _expanded = false;

  List<GlassToastItem> get items =>
      List<GlassToastItem>.unmodifiable(_entries.map((e) => e.item));

  bool get expanded => _expanded && _entries.length > 1;
  int get count => _entries.length;
  int get stayingCount => _entries.where((e) => !e.leaving).length;

  /// Enqueues a toast and returns its unique id.
  String show({
    required String title,
    String? description,
    GlassToastType type = GlassToastType.plain,
    Duration duration = const Duration(seconds: 5),
    String? actionLabel,
    VoidCallback? onAction,
    Widget? icon,
    bool clearExisting = false,
  }) {
    if (clearExisting) {
      clearImmediate();
    }
    final id = 'glass-toast-${++_seq}';
    final item = GlassToastItem(
      id: id,
      title: title,
      description: description,
      type: type,
      duration: duration,
      actionLabel: actionLabel,
      onAction: onAction,
      icon: icon,
    );
    final managed = _ManagedToast(item: item);
    if (duration > Duration.zero && type != GlassToastType.loading) {
      managed.timer = Timer(duration, () => dismiss(id));
    }
    _entries.insert(0, managed);
    notifyListeners();
    return id;
  }

  /// Toggles expanded list mode when multiple toasts are stacked.
  void setExpanded(bool value) {
    final next = value && _entries.length > 1;
    if (_expanded == next) return;
    _expanded = next;
    notifyListeners();
  }

  /// Dismisses a single toast with its leave transition.
  void dismiss(String id, {Offset swipeVelocityOffset = Offset.zero}) {
    final index = _entries.indexWhere((e) => e.item.id == id);
    if (index == -1) return;
    final entry = _entries[index];
    if (entry.leaving) return;
    entry.timer?.cancel();
    entry.timer = null;
    entry.leaving = true;
    entry.leaveSwipeOffset = swipeVelocityOffset;
    if (stayingCount < 2) {
      _expanded = false;
    }
    notifyListeners();
    entry.leaveTimer = Timer(leaveDuration, () {
      _entries.removeWhere((e) => e.item.id == id);
      if (_entries.length < 2) {
        _expanded = false;
      }
      notifyListeners();
    });
  }

  /// Dismisses all active toasts with their leave transition.
  void clear() {
    if (_entries.isEmpty) return;
    _expanded = false;
    for (final entry in List<_ManagedToast>.from(_entries)) {
      dismiss(entry.item.id);
    }
  }

  /// Immediately removes all toasts and cancels timers without animation.
  void clearImmediate() {
    for (final entry in _entries) {
      entry.dispose();
    }
    _entries.clear();
    _expanded = false;
    notifyListeners();
  }

  @override
  void dispose() {
    for (final entry in _entries) {
      entry.dispose();
    }
    _entries.clear();
    super.dispose();
  }
}

class _ManagedToast {
  final GlassToastItem item;
  Timer? timer;
  Timer? leaveTimer;
  bool leaving = false;
  Offset leaveSwipeOffset = Offset.zero;

  _ManagedToast({required this.item});

  void dispose() {
    timer?.cancel();
    timer = null;
    leaveTimer?.cancel();
    leaveTimer = null;
  }
}

/// Public entry point for showing Liquid Glass toasts anywhere with a [BuildContext].
abstract final class GlassToast {
  static final Map<OverlayState, _FallbackHost> _fallbackHosts =
      <OverlayState, _FallbackHost>{};

  static GlassToasterController? maybeControllerOf(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<_GlassToasterScope>()
        ?.controller;
  }

  static GlassToasterController _resolveController(BuildContext context) {
    final inherited = context
        .getInheritedWidgetOfExactType<_GlassToasterScope>()
        ?.controller;
    if (inherited != null) return inherited;

    final overlay = Overlay.of(context, rootOverlay: true);
    final existing = _fallbackHosts[overlay];
    if (existing != null && existing.entry.mounted) {
      return existing.controller;
    }
    final controller = GlassToasterController();
    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (_) => GlassToasterViewport(
        controller: controller,
        ownsController: true,
        onDisposed: () => _fallbackHosts.remove(overlay),
      ),
    );
    final host = _FallbackHost(controller: controller, entry: entry);
    _fallbackHosts[overlay] = host;
    controller.addListener(() {
      if (controller.count == 0 && entry.mounted) {
        entry.remove();
        _fallbackHosts.remove(overlay);
      }
    });
    overlay.insert(entry);
    return controller;
  }

  static String show(
    BuildContext context, {
    required String title,
    String? description,
    GlassToastType type = GlassToastType.plain,
    Duration duration = const Duration(seconds: 5),
    String? actionLabel,
    VoidCallback? onAction,
    Widget? icon,
    bool clearExisting = false,
  }) {
    return _resolveController(context).show(
      title: title,
      description: description,
      type: type,
      duration: duration,
      actionLabel: actionLabel,
      onAction: onAction,
      icon: icon,
      clearExisting: clearExisting,
    );
  }

  static String success(
    BuildContext context, {
    required String title,
    String? description,
    Duration duration = const Duration(seconds: 5),
    String? actionLabel,
    VoidCallback? onAction,
    bool clearExisting = false,
  }) => show(
    context,
    title: title,
    description: description,
    type: GlassToastType.success,
    duration: duration,
    actionLabel: actionLabel,
    onAction: onAction,
    clearExisting: clearExisting,
  );

  static String info(
    BuildContext context, {
    required String title,
    String? description,
    Duration duration = const Duration(seconds: 5),
    String? actionLabel,
    VoidCallback? onAction,
    bool clearExisting = false,
  }) => show(
    context,
    title: title,
    description: description,
    type: GlassToastType.info,
    duration: duration,
    actionLabel: actionLabel,
    onAction: onAction,
    clearExisting: clearExisting,
  );

  static String warning(
    BuildContext context, {
    required String title,
    String? description,
    Duration duration = const Duration(seconds: 5),
    String? actionLabel,
    VoidCallback? onAction,
    bool clearExisting = false,
  }) => show(
    context,
    title: title,
    description: description,
    type: GlassToastType.warning,
    duration: duration,
    actionLabel: actionLabel,
    onAction: onAction,
    clearExisting: clearExisting,
  );

  static String error(
    BuildContext context, {
    required String title,
    String? description,
    Duration duration = const Duration(seconds: 5),
    String? actionLabel,
    VoidCallback? onAction,
    bool clearExisting = false,
  }) => show(
    context,
    title: title,
    description: description,
    type: GlassToastType.error,
    duration: duration,
    actionLabel: actionLabel,
    onAction: onAction,
    clearExisting: clearExisting,
  );

  static void clear(BuildContext context) {
    context
        .getInheritedWidgetOfExactType<_GlassToasterScope>()
        ?.controller
        .clear();
  }
}

class _FallbackHost {
  final GlassToasterController controller;
  final OverlayEntry entry;
  const _FallbackHost({required this.controller, required this.entry});
}

class _GlassToasterScope extends InheritedWidget {
  final GlassToasterController controller;

  const _GlassToasterScope({required this.controller, required super.child});

  @override
  bool updateShouldNotify(_GlassToasterScope oldWidget) =>
      controller != oldWidget.controller;
}

/// Root overlay wrapper that hosts [GlassToasterViewport] above [child].
class GlassToasterOverlay extends StatefulWidget {
  final Widget child;
  final GlassToasterController? controller;

  const GlassToasterOverlay({super.key, required this.child, this.controller});

  @override
  State<GlassToasterOverlay> createState() => _GlassToasterOverlayState();
}

class _GlassToasterOverlayState extends State<GlassToasterOverlay> {
  late GlassToasterController _controller;
  late bool _ownsController;

  @override
  void initState() {
    super.initState();
    _ownsController = widget.controller == null;
    _controller = widget.controller ?? GlassToasterController();
  }

  @override
  void didUpdateWidget(covariant GlassToasterOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.controller != oldWidget.controller) {
      if (_ownsController) _controller.dispose();
      _ownsController = widget.controller == null;
      _controller = widget.controller ?? GlassToasterController();
    }
  }

  @override
  void dispose() {
    if (_ownsController) {
      _controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _GlassToasterScope(
      controller: _controller,
      child: Stack(
        fit: StackFit.expand,
        children: [
          widget.child,
          GlassToasterViewport(controller: _controller),
        ],
      ),
    );
  }
}

/// Positioned top-center iOS-style Liquid Glass toast notification stack.
class GlassToasterViewport extends StatefulWidget {
  final GlassToasterController controller;
  final bool ownsController;
  final VoidCallback? onDisposed;

  const GlassToasterViewport({
    super.key,
    required this.controller,
    this.ownsController = false,
    this.onDisposed,
  });

  @override
  State<GlassToasterViewport> createState() => _GlassToasterViewportState();
}

class _GlassToasterViewportState extends State<GlassToasterViewport> {
  static const double _pilePeek = 10.0;
  static const double _listGap = 10.0;
  static const double _headerHeight = 44.0;
  static const double _headerGap = 10.0;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onChanged);
  }

  @override
  void didUpdateWidget(covariant GlassToasterViewport oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onChanged);
      widget.controller.addListener(_onChanged);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onChanged);
    if (widget.ownsController) {
      widget.controller.dispose();
      widget.onDisposed?.call();
    }
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final entries = widget.controller._entries;
    if (entries.isEmpty) return const SizedBox.shrink();

    final topInset = math.max(
      MediaQuery.paddingOf(context).top,
      MediaQuery.viewPaddingOf(context).top,
    );
    final screenWidth = MediaQuery.sizeOf(context).width;
    final toastWidth = math.min(400.0, math.max(220.0, screenWidth - 24.0));
    final expanded = widget.controller.expanded;
    final visibleCount = expanded
        ? entries.length
        : math.min(entries.length, GlassToasterController.maxVisible);
    final visible = entries.take(visibleCount).toList(growable: false);
    final zh = Localizations.maybeLocaleOf(context)?.languageCode == 'zh';

    final topOffset = topInset + 8.0;

    return Positioned(
      top: topOffset,
      left: 12.0,
      right: 12.0,
      child: Center(
        child: SizedBox(
          width: toastWidth,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (expanded && entries.length > 1)
                Padding(
                  padding: const EdgeInsets.only(bottom: _headerGap),
                  child: SizedBox(
                    height: _headerHeight,
                    child: _ToastListHeader(
                      title: zh ? '通知' : 'Notifications',
                      lessLabel: zh ? '收起' : 'Show less',
                      clearLabel: zh ? '清空' : 'Clear',
                      onLess: () => widget.controller.setExpanded(false),
                      onClear: widget.controller.clear,
                    ),
                  ),
                ),
              if (expanded)
                for (var i = 0; i < visible.length; i++) ...[
                  if (i > 0) const SizedBox(height: _listGap),
                  _AnimatedGlassToastSlot(
                    key: ValueKey(visible[i].item.id),
                    entry: visible[i],
                    stackIndex: i,
                    expanded: true,
                    totalVisible: visible.length,
                    onTapPile: null,
                    onDismiss: (offset) => widget.controller.dismiss(
                      visible[i].item.id,
                      swipeVelocityOffset: offset,
                    ),
                  ),
                ]
              else
                Stack(
                  clipBehavior: Clip.none,
                  alignment: Alignment.topCenter,
                  children: [
                    // Render back-to-front so index 0 (newest) paints on top.
                    for (var i = visible.length - 1; i >= 0; i--)
                      if (i == 0)
                        _AnimatedGlassToastSlot(
                          key: ValueKey(visible[i].item.id),
                          entry: visible[i],
                          stackIndex: i,
                          expanded: false,
                          totalVisible: visible.length,
                          onTapPile: entries.length > 1
                              ? () => widget.controller.setExpanded(true)
                              : null,
                          onDismiss: (offset) => widget.controller.dismiss(
                            visible[i].item.id,
                            swipeVelocityOffset: offset,
                          ),
                        )
                      else
                        Positioned(
                          top: i * _pilePeek,
                          left: 0,
                          right: 0,
                          child: _AnimatedGlassToastSlot(
                            key: ValueKey(visible[i].item.id),
                            entry: visible[i],
                            stackIndex: i,
                            expanded: false,
                            totalVisible: visible.length,
                            onTapPile: entries.length > 1
                                ? () => widget.controller.setExpanded(true)
                                : null,
                            onDismiss: (offset) => widget.controller.dismiss(
                              visible[i].item.id,
                              swipeVelocityOffset: offset,
                            ),
                          ),
                        ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ToastListHeader extends StatelessWidget {
  final String title;
  final String lessLabel;
  final String clearLabel;
  final VoidCallback onLess;
  final VoidCallback onClear;

  const _ToastListHeader({
    required this.title,
    required this.lessLabel,
    required this.clearLabel,
    required this.onLess,
    required this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final fg = dark ? Colors.white : const Color(0xFF171717);
    return Padding(
      padding: const EdgeInsets.only(left: 8, right: 2),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: fg,
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          GlassButton(
            size: GlassButtonSize.sm,
            pull: false,
            onPressed: onLess,
            child: Text(lessLabel),
          ),
          const SizedBox(width: 8),
          GlassButton(
            size: GlassButtonSize.sm,
            pull: false,
            onPressed: onClear,
            child: Text(clearLabel),
          ),
        ],
      ),
    );
  }
}

class _AnimatedGlassToastSlot extends StatefulWidget {
  final _ManagedToast entry;
  final int stackIndex;
  final bool expanded;
  final int totalVisible;
  final VoidCallback? onTapPile;
  final ValueChanged<Offset> onDismiss;

  const _AnimatedGlassToastSlot({
    super.key,
    required this.entry,
    required this.stackIndex,
    required this.expanded,
    required this.totalVisible,
    required this.onTapPile,
    required this.onDismiss,
  });

  @override
  State<_AnimatedGlassToastSlot> createState() =>
      _AnimatedGlassToastSlotState();
}

class _AnimatedGlassToastSlotState extends State<_AnimatedGlassToastSlot>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  Duration? _lastTick;
  final GlassSpring _arriveScale = GlassSpring(0.9);
  final GlassSpring _swipeX = GlassSpring(0.0);
  final GlassSpring _swipeY = GlassSpring(-16.0);
  bool _dragging = false;
  double _opacity = 0.0;
  bool _started = false;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_onTick);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _started = true;
      if (MediaQuery.disableAnimationsOf(context)) {
        _arriveScale.snap(1.0);
        _opacity = 1.0;
        setState(() {});
      } else {
        _opacity = 1.0;
        _wake();
      }
    });
  }

  @override
  void didUpdateWidget(covariant _AnimatedGlassToastSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.entry.leaving && !oldWidget.entry.leaving) {
      _dragging = false;
      _wake();
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  void _wake() {
    if (!mounted || _ticker.isActive) return;
    _lastTick = null;
    _ticker.start();
  }

  void _onTick(Duration elapsed) {
    final dt = _lastTick == null
        ? 1.0 / 60.0
        : (elapsed - _lastTick!).inMicroseconds / 1e6;
    _lastTick = elapsed;

    if (MediaQuery.disableAnimationsOf(context)) {
      _arriveScale.snap(widget.entry.leaving ? 1.03 : 1.0);
      _swipeY.snap(0.0);
      _opacity = widget.entry.leaving ? 0.0 : 1.0;
      _ticker.stop();
      setState(() {});
      return;
    }

    var moving = false;
    final targetScale = widget.entry.leaving ? 1.03 : 1.0;
    if (_arriveScale.step(targetScale, GlassSprings.press, dt)) {
      moving = true;
    }
    if (!_dragging) {
      final targetX = widget.entry.leaving
          ? widget.entry.leaveSwipeOffset.dx
          : 0.0;
      final targetY = widget.entry.leaving
          ? widget.entry.leaveSwipeOffset.dy
          : 0.0;
      if (_swipeX.step(targetX, GlassSprings.slide, dt)) moving = true;
      if (_swipeY.step(targetY, GlassSprings.slide, dt)) moving = true;
    }

    if (!moving && _ticker.isActive) {
      _ticker.stop();
      _lastTick = null;
    }
    if (mounted) setState(() {});
  }

  void _onPanStart(DragStartDetails details) {
    if (widget.entry.leaving) return;
    _dragging = true;
  }

  void _onPanUpdate(DragUpdateDetails details) {
    if (!_dragging || widget.entry.leaving) return;
    setState(() {
      _swipeX.snap(_swipeX.x + details.delta.dx);
      final nextY = _swipeY.x + details.delta.dy;
      _swipeY.snap(nextY < 0 ? nextY : glassRubberBand(nextY, 24));
    });
  }

  void _onPanEnd(DragEndDetails details) {
    if (!_dragging) return;
    _dragging = false;
    final vx = details.velocity.pixelsPerSecond.dx;
    final vy = details.velocity.pixelsPerSecond.dy;
    final dismissHorizontal = _swipeX.x.abs() > 56 || vx.abs() > 420;
    final dismissUp = _swipeY.x < -36 || vy < -420;
    if (dismissHorizontal) {
      final dir = _swipeX.x != 0 ? _swipeX.x.sign : vx.sign;
      widget.onDismiss(Offset(dir * 260, _swipeY.x));
    } else if (dismissUp) {
      widget.onDismiss(Offset(_swipeX.x, -120));
    } else {
      _wake();
    }
  }

  @override
  Widget build(BuildContext context) {
    final stackScale = widget.expanded
        ? 1.0
        : (1.0 - widget.stackIndex * 0.05).clamp(0.85, 1.0);
    final isFront = widget.expanded || widget.stackIndex == 0;
    final leaving = widget.entry.leaving;
    final effectiveOpacity = !_started
        ? 0.0
        : (leaving ? 0.0 : _opacity);

    return IgnorePointer(
      ignoring: leaving || (!isFront && widget.onTapPile == null),
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: !isFront ? widget.onTapPile : widget.onTapPile,
        onPanStart: isFront ? _onPanStart : null,
        onPanUpdate: isFront ? _onPanUpdate : null,
        onPanEnd: isFront ? _onPanEnd : null,
        child: AnimatedOpacity(
          opacity: effectiveOpacity,
          duration: leaving
              ? GlassToasterController.leaveDuration
              : const Duration(milliseconds: 200),
          curve: Curves.easeOut,
          child: Transform.translate(
            offset: Offset(_swipeX.x, _swipeY.x),
            child: Transform.scale(
              scale: _arriveScale.x * stackScale,
              alignment: Alignment.topCenter,
              child: GlassToastCard(
                item: widget.entry.item,
                showContent: isFront,
                showCornerClose: isFront && !leaving,
                onDismiss: () => widget.onDismiss(Offset.zero),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A single Liquid Glass toast card matching `GlassToast` in
/// `liquidglass.onemorethink.dev/docs/toast`.
class GlassToastCard extends StatelessWidget {
  static const double cardBorderRadius = 24.0;
  static const double minBannerHeight = 68.0;
  static const double backdropBlurSigma = 36.0;

  final GlassToastItem item;
  final bool showContent;
  final bool showCornerClose;
  final VoidCallback onDismiss;

  const GlassToastCard({
    super.key,
    required this.item,
    this.showContent = true,
    this.showCornerClose = true,
    required this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;
    final fg = dark ? Colors.white : const Color(0xFF171717);
    final cornerBg = dark ? const Color(0xFF262626) : Colors.white;
    final cornerFg = dark ? const Color(0xFFD4D4D4) : const Color(0xFF525252);

    return Material(
      type: MaterialType.transparency,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(cardBorderRadius),
              child: BackdropFilter(
                filter: ui.ImageFilter.blur(
                  sigmaX: backdropBlurSigma,
                  sigmaY: backdropBlurSigma,
                  tileMode: ui.TileMode.clamp,
                ),
                child: const SizedBox.expand(),
              ),
            ),
          ),
          GlassBackdropScope(
            controller: null,
            child: GlassSurface(
              material: GlassMaterial.clear,
              optics: GlassOptics.toast(dark: dark, outlineColor: primary),
              tintColor: dark ? const Color(0xFF10161E) : Colors.white,
              borderRadius: cardBorderRadius,
              restHeight: minBannerHeight,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: minBannerHeight),
                child: AnimatedOpacity(
                  opacity: showContent ? 1.0 : 0.0,
                  duration: const Duration(milliseconds: 180),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 14, 14),
                    child: Row(
                      mainAxisSize: MainAxisSize.max,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        if (item.icon != null) ...[
                          item.icon!,
                          const SizedBox(width: 12),
                        ] else if (item.type != GlassToastType.plain) ...[
                          _ToastTypeIcon(type: item.type, color: fg),
                          const SizedBox(width: 12),
                        ],
                        Expanded(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                item.title,
                                style: TextStyle(
                                  color: fg,
                                  fontSize: 14.5,
                                  height: 1.35,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              if (item.description != null &&
                                  item.description!.isNotEmpty) ...[
                                const SizedBox(height: 3),
                                Text(
                                  item.description!,
                                  style: TextStyle(
                                    color: fg.withValues(alpha: 0.72),
                                    fontSize: 13,
                                    height: 1.35,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        if (item.actionLabel != null &&
                            item.onAction != null) ...[
                          const SizedBox(width: 10),
                          _ToastActionPill(
                            label: item.actionLabel!,
                            foreground: fg,
                            onPressed: () {
                              item.onAction?.call();
                              onDismiss();
                            },
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (showCornerClose)
            Positioned(
              top: -6,
              left: -6,
              child: Semantics(
                button: true,
                label: MaterialLocalizations.of(context).closeButtonTooltip,
                child: GestureDetector(
                  key: const ValueKey('glass-toast-close-button'),
                  onTap: onDismiss,
                  child: Container(
                    width: 22,
                    height: 22,
                    decoration: BoxDecoration(
                      color: cornerBg,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: primary.withValues(alpha: dark ? 0.65 : 0.55),
                        width: 1.0,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: dark ? 0.30 : 0.12),
                          blurRadius: 6,
                          offset: const Offset(0, 2),
                        ),
                      ],
                    ),
                    child: Icon(Icons.close_rounded, size: 12, color: cornerFg),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _ToastActionPill extends StatelessWidget {
  final String label;
  final Color foreground;
  final VoidCallback onPressed;

  const _ToastActionPill({
    required this.label,
    required this.foreground,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: foreground.withValues(alpha: 0.10),
      borderRadius: BorderRadius.circular(999),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onPressed,
        child: Container(
          height: 32,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          alignment: Alignment.center,
          child: Text(
            label,
            style: TextStyle(
              color: foreground,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }
}

class _ToastTypeIcon extends StatelessWidget {
  final GlassToastType type;
  final Color color;

  const _ToastTypeIcon({required this.type, required this.color});

  @override
  Widget build(BuildContext context) {
    if (type == GlassToastType.loading) {
      return SizedBox(
        width: 20,
        height: 20,
        child: CircularProgressIndicator(
          strokeWidth: 2,
          color: color.withValues(alpha: 0.85),
        ),
      );
    }
    final iconData = switch (type) {
      GlassToastType.success => Icons.check_circle_outline_rounded,
      GlassToastType.info => Icons.info_outline_rounded,
      GlassToastType.warning => Icons.warning_amber_rounded,
      GlassToastType.error => Icons.error_outline_rounded,
      _ => Icons.info_outline_rounded,
    };
    return Icon(iconData, size: 22, color: color.withValues(alpha: 0.85));
  }
}
