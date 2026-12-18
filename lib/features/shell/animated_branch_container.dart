import 'package:flutter/material.dart';

class AnimatedShellBranchContainer extends StatefulWidget {
  static const Duration defaultDuration = Duration(milliseconds: 300);
  static const double slideOffsetFraction = 0.08;

  static ValueKey<String> branchKey(int index) =>
      ValueKey('shell-branch-$index');

  static ValueKey<String> branchOpacityKey(int index) =>
      ValueKey('shell-branch-opacity-$index');

  final int currentIndex;
  final List<Widget> children;
  final Duration duration;

  const AnimatedShellBranchContainer({
    super.key,
    required this.currentIndex,
    required this.children,
    this.duration = defaultDuration,
  });

  @override
  State<AnimatedShellBranchContainer> createState() =>
      _AnimatedShellBranchContainerState();
}

class _AnimatedShellBranchContainerState
    extends State<AnimatedShellBranchContainer>
    with SingleTickerProviderStateMixin {
  static const Curve _slideCurve = Curves.easeOutCubic;
  static const Curve _outgoingOpacityCurve = Interval(
    0.0,
    0.48,
    curve: Curves.easeOut,
  );
  static const Curve _incomingOpacityCurve = Interval(
    0.16,
    1.0,
    curve: Curves.easeOutCubic,
  );

  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: widget.duration,
    value: 1.0,
  );

  int? _previousIndex;
  int _direction = 1;

  @override
  void initState() {
    super.initState();
    _controller.addStatusListener(_onAnimationStatus);
  }

  void _onAnimationStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed &&
        mounted &&
        _previousIndex != null) {
      setState(() => _previousIndex = null);
    }
  }

  @override
  void didUpdateWidget(AnimatedShellBranchContainer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.duration != oldWidget.duration) {
      _controller.duration = widget.duration;
    }
    if (widget.currentIndex != oldWidget.currentIndex) {
      if (MediaQuery.disableAnimationsOf(context)) {
        _controller.stop();
        _controller.value = 1.0;
        _previousIndex = null;
      } else {
        _previousIndex = oldWidget.currentIndex;
        _direction = widget.currentIndex > oldWidget.currentIndex ? 1 : -1;
        _controller.forward(from: 0.0);
      }
    }
  }

  @override
  void dispose() {
    _controller.removeStatusListener(_onAnimationStatus);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dir =
        (Directionality.of(context) == TextDirection.rtl
                ? -_direction
                : _direction)
            .toDouble();
    final background = Theme.of(context).scaffoldBackgroundColor;

    return ClipRect(
      child: ColoredBox(
        color: background,
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, _) {
            final prev = _previousIndex;
            final hasValidPrev =
                prev != null &&
                prev >= 0 &&
                prev < widget.children.length &&
                prev != widget.currentIndex;
            final animating = hasValidPrev && _controller.value < 1.0;
            final t = _controller.value;
            final slideT = _slideCurve.transform(t);
            final outOpacity = (1.0 - _outgoingOpacityCurve.transform(t)).clamp(
              0.0,
              1.0,
            );
            final inOpacity = _incomingOpacityCurve.transform(t).clamp(
              0.0,
              1.0,
            );

            return Stack(
              fit: StackFit.expand,
              children: [
                for (var i = 0; i < widget.children.length; i++)
                  _buildBranch(
                    index: i,
                    isCurrent: i == widget.currentIndex,
                    isOutgoing: animating && i == prev,
                    animating: animating,
                    dir: dir,
                    slideT: slideT,
                    inOpacity: inOpacity,
                    outOpacity: outOpacity,
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildBranch({
    required int index,
    required bool isCurrent,
    required bool isOutgoing,
    required bool animating,
    required double dir,
    required double slideT,
    required double inOpacity,
    required double outOpacity,
  }) {
    final visible = isCurrent || isOutgoing;
    final Offset translation;
    final double opacity;

    if (animating && isCurrent) {
      translation = Offset(
        AnimatedShellBranchContainer.slideOffsetFraction * dir * (1.0 - slideT),
        0.0,
      );
      opacity = inOpacity;
    } else if (isOutgoing) {
      translation = Offset(
        -AnimatedShellBranchContainer.slideOffsetFraction * dir * slideT,
        0.0,
      );
      opacity = outOpacity;
    } else {
      translation = Offset.zero;
      opacity = 1.0;
    }

    return Offstage(
      offstage: !visible,
      child: TickerMode(
        enabled: isCurrent,
        child: IgnorePointer(
          ignoring: !isCurrent,
          child: FractionalTranslation(
            key: AnimatedShellBranchContainer.branchKey(index),
            translation: translation,
            child: Opacity(
              key: AnimatedShellBranchContainer.branchOpacityKey(index),
              opacity: opacity,
              child: widget.children[index],
            ),
          ),
        ),
      ),
    );
  }
}
