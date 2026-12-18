import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

class MemoryDetailTransition {
  static const Duration forwardDuration = Duration(milliseconds: 500);
  static const Duration reverseDuration = Duration(milliseconds: 320);

  static const ValueKey<String> veilKey = ValueKey('memory-detail-veil');
  static const ValueKey<String> contentKey = ValueKey('memory-detail-content');

  static const Curve _forwardVeilCurve = Interval(
    0.0,
    0.42,
    curve: Curves.easeOutCubic,
  );
  static const Curve _forwardContentCurve = Interval(
    0.24,
    1.0,
    curve: Curves.easeOutCubic,
  );
  static const Curve _reverseContentCurve = Interval(
    0.32,
    1.0,
    curve: Curves.easeInCubic,
  );
  static const Curve _reverseVeilCurve = Interval(
    0.0,
    0.56,
    curve: Curves.easeInOutCubic,
  );

  static CustomTransitionPage<void> page({
    required BuildContext context,
    required GoRouterState state,
    required Widget child,
  }) {
    final still = MediaQuery.disableAnimationsOf(context);
    return CustomTransitionPage<void>(
      key: state.pageKey,
      child: child,
      transitionDuration: still ? Duration.zero : forwardDuration,
      reverseTransitionDuration: still ? Duration.zero : reverseDuration,
      transitionsBuilder: build,
    );
  }

  static Widget build(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (MediaQuery.disableAnimationsOf(context)) return child;

    final secondaryCurved = CurvedAnimation(
      parent: secondaryAnimation,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    final background = Theme.of(context).scaffoldBackgroundColor;

    return SlideTransition(
      position: Tween<Offset>(
        begin: Offset.zero,
        end: const Offset(-0.04, 0),
      ).animate(secondaryCurved),
      child: AnimatedBuilder(
        animation: animation,
        child: child,
        builder: (context, child) {
          final reversing = animation.status == AnimationStatus.reverse;
          final v = animation.value;
          final veilAlpha = (reversing ? _reverseVeilCurve : _forwardVeilCurve)
              .transform(v);
          final contentT =
              (reversing ? _reverseContentCurve : _forwardContentCurve)
                  .transform(v);
          return ColoredBox(
            key: veilKey,
            color: background.withValues(alpha: veilAlpha),
            child: Opacity(
              key: contentKey,
              opacity: contentT,
              child: FractionalTranslation(
                translation: Offset(0.035 * (1 - contentT), 0),
                child: child,
              ),
            ),
          );
        },
      ),
    );
  }
}
