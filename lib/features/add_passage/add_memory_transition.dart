import 'dart:math' as math;
import 'package:flutter/material.dart';

/// The return target changes only after the local write succeeds. Back and
/// cancelled edits always close towards the button that opened the composer.
class AddMemoryTransition {
  AddMemoryTransition({
    required this.button,
    required this.onSaved,
    this.initialUrl,
  });

  final String? initialUrl;
  final Rect? button;
  final ValueChanged<String> onSaved;
  final card = GlobalKey();
  Rect? _landing;

  static Rect? boundsOf(GlobalKey key) {
    final box = key.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    final rect = box.localToGlobal(Offset.zero) & box.size;
    return rect.isFinite && !rect.isEmpty ? rect : null;
  }

  Widget build(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondary,
    Widget child,
  ) {
    if (MediaQuery.disableAnimationsOf(context)) return child;
    final viewport = Offset.zero & MediaQuery.sizeOf(context);
    final colors = Theme.of(context).colorScheme;
    final fallback = Rect.fromCenter(
      center: viewport.bottomCenter - const Offset(0, 46),
      width: 96,
      height: 52,
    );
    return AnimatedBuilder(
      animation: animation,
      child: child,
      builder: (context, child) {
        if (animation.isCompleted) return child!;
        final closing = animation.status == AnimationStatus.reverse;
        if (closing) _landing ??= boundsOf(card);
        final target = _landing ?? button;
        final anchor = target != null && viewport.contains(target.center)
            ? target
            : fallback;
        final t = Curves.fastOutSlowIn.transform(animation.value);
        final frame = Rect.lerp(anchor, viewport, t)!;
        final background = Color.lerp(
          _landing == null
              ? (colors.brightness == Brightness.dark
                    ? colors.primary
                    : colors.onSurface)
              : Color.alphaBlend(
                  colors.primary.withValues(alpha: .14),
                  colors.surface,
                ),
          Theme.of(context).scaffoldBackgroundColor,
          Curves.easeOut.transform(t),
        )!;
        // Keep the layout full-size, and scale the entire form inside the
        // moving bounds so the clip never cuts through a line of text.
        final scale = math.min(
          frame.width / viewport.width,
          frame.height / viewport.height,
        );
        return ClipRRect(
          clipper: _CaptureClipper(
            frame,
            (_landing == null ? 26 : 20) * (1 - t),
          ),
          child: ColoredBox(
            color: background.withValues(alpha: (t / .38).clamp(0.0, 1.0)),
            child: Transform.translate(
              offset: frame.center - viewport.center,
              child: Transform.scale(
                scale: scale,
                child: Opacity(
                  opacity: const Interval(
                    .52,
                    .96,
                    curve: Curves.easeOut,
                  ).transform(t),
                  child: child,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _CaptureClipper extends CustomClipper<RRect> {
  const _CaptureClipper(this.rect, this.radius);

  final Rect rect;
  final double radius;

  @override
  RRect getClip(Size size) =>
      RRect.fromRectAndRadius(rect, Radius.circular(radius));

  @override
  bool shouldReclip(_CaptureClipper old) =>
      old.rect != rect || old.radius != radius;
}
