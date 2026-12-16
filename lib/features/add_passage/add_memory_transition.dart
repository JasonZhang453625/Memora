import 'dart:ui' as ui;

import 'package:flutter/material.dart';

class AddMemoryTransition {
  static const contentCurve = Interval(0.30, 1, curve: Curves.easeOutQuad);
  static const _backgroundCurve = Interval(0, 0.42, curve: Curves.easeOutQuad);

  static Color background(ThemeData theme) =>
      theme.brightness == Brightness.dark
      ? theme.scaffoldBackgroundColor
      : const Color(0xfff0f6fd);

  AddMemoryTransition({required this.onSaved, this.initialUrl});

  final String? initialUrl;
  final ValueChanged<String> onSaved;
  final card = GlobalKey();

  Widget build(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondary,
    Widget child,
  ) {
    if (MediaQuery.disableAnimationsOf(context)) return child;
    final color = background(Theme.of(context));
    return AnimatedBuilder(
      animation: animation,
      child: child,
      builder: (context, child) {
        final t = contentCurve.transform(animation.value);
        final sigma = 14 * (1 - t);
        return ColoredBox(
          color: color.withValues(
            alpha: _backgroundCurve.transform(animation.value),
          ),
          child: Opacity(
            key: const ValueKey('add-memory-content'),
            opacity: t,
            child: ImageFiltered(
              enabled: sigma > 0,
              imageFilter: ui.ImageFilter.blur(
                sigmaX: sigma,
                sigmaY: sigma,
                tileMode: ui.TileMode.clamp,
              ),
              child: child,
            ),
          ),
        );
      },
    );
  }
}
