import 'dart:math' as math;

import 'package:flutter/material.dart';

class RedeemAction extends StatelessWidget {
  const RedeemAction({
    super.key,
    required this.merge,
    required this.success,
    required this.pending,
    required this.done,
    required this.label,
    required this.onTap,
  });

  final Animation<double> merge, success;
  final bool pending, done;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      label: label,
      button: true,
      enabled: onTap != null,
      onTap: onTap,
      excludeSemantics: true,
      child: GestureDetector(
        key: const ValueKey('redeem-code-submit'),
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedBuilder(
          animation: Listenable.merge([merge, success]),
          builder: (context, _) {
            final m = Curves.easeInOutCubic.transform(merge.value);
            final t = success.value;
            final swell = math.sin(
              math.pi * const Interval(0, .6).transform(t),
            );
            return Transform.scale(
              scaleX: 1 + .04 * swell,
              scaleY: 1 + .12 * swell,
              child: CustomPaint(
                painter: _Glass(m, t),
                child: SizedBox(
                  height: 56,
                  child: Row(
                    children: [
                      const SizedBox(width: 16),
                      Expanded(
                        child: Center(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: AnimatedSwitcher(
                              duration: const Duration(milliseconds: 180),
                              child: Text(
                                label,
                                key: ValueKey(label),
                                style: const TextStyle(
                                  fontSize: 17,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      SizedBox(width: 28 - 12 * m),
                      SizedBox.square(
                        dimension: 56,
                        child: Center(
                          child: done
                              ? null
                              : pending
                              ? const SizedBox.square(
                                  dimension: 21,
                                  child: CircularProgressIndicator(
                                    color: Colors.white,
                                    strokeWidth: 2.5,
                                  ),
                                )
                              : const Icon(
                                  Icons.arrow_forward_rounded,
                                  color: Colors.white,
                                ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _Glass extends CustomPainter {
  const _Glass(this.merge, this.progress);
  final double merge, progress;

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    final r = size.height / 2;
    final center = Offset(size.width - r, r);
    final edge = size.width - (size.height + 12) * (1 - merge);
    final body = Path()
      ..addRRect(RRect.fromLTRBR(0, 0, edge, size.height, Radius.circular(r)));
    final drop = Path()..addOval(Rect.fromCircle(center: center, radius: r));
    var shape = Path.combine(PathOperation.union, body, drop);
    if (merge > 0 && merge < 1) {
      // Grow a curved neck before the two rounded ends overlap.
      final h = r * math.sqrt(merge);
      final x = edge - r;
      final mid = (x + center.dx) / 2;
      final bend = (center.dx - x) * .31;
      final bridge = Path()
        ..moveTo(x, 0)
        ..cubicTo(x + bend, 0, x + bend, r - h, mid, r - h)
        ..cubicTo(center.dx - bend, r - h, center.dx - bend, 0, center.dx, 0)
        ..lineTo(center.dx, 2 * r)
        ..cubicTo(center.dx - bend, 2 * r, center.dx - bend, r + h, mid, r + h)
        ..cubicTo(x + bend, r + h, x + bend, 2 * r, x, 2 * r)
        ..close();
      shape = Path.combine(PathOperation.union, shape, bridge);
    }
    canvas.drawShadow(shape, const Color(0x66004BBF), 5, false);
    canvas.drawPath(
      shape,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color(0xFF56AEFF),
            Color(0xFF0A6CFF),
            Color(0xFF005AE2),
            Color(0xFF318AFF),
          ],
          stops: [0, .15, .85, 1],
        ).createShader(bounds),
    );
    canvas.drawPath(
      shape,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = Colors.white54,
    );
    if (progress == 0) return;
    final p = const Interval(0, .65, curve: Curves.easeOut).transform(progress);
    canvas.drawPath(
      shape,
      Paint()
        ..shader = RadialGradient(
          radius: .25 + 4 * p,
          colors: [
            Colors.white.withValues(alpha: .46 * (1 - p)),
            Colors.transparent,
          ],
        ).createShader(bounds),
    );
    final check = Path()
      ..moveTo(center.dx - 10, r)
      ..relativeLineTo(7, 7)
      ..relativeLineTo(14, -15);
    final metric = check.computeMetrics().first;
    canvas.drawPath(
      metric.extractPath(
        0,
        metric.length *
            const Interval(0, .26, curve: Curves.easeOut).transform(progress),
      ),
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_Glass old) =>
      old.merge != merge || old.progress != progress;
}

class RedemptionWave extends CustomPainter {
  RedemptionWave(this.origin, this.progress) : super(repaint: progress);
  final Offset origin;
  final Animation<double> progress;

  @override
  void paint(Canvas canvas, Size size) {
    final t = const Interval(
      .12,
      1,
      curve: Curves.easeInOutCubic,
    ).transform(progress.value);
    if (t <= 0 || t >= 1) return;
    final reach = Offset(
      math.max(origin.dx, size.width - origin.dx),
      math.max(origin.dy, size.height - origin.dy),
    ).distance;
    final radius = 34 + t * reach * 1.38;
    final opacity = (t * 15).clamp(0.0, 1.0) * ((1 - t) * 5).clamp(0.0, 1.0);
    final circle = Rect.fromCircle(center: origin, radius: radius);
    canvas.drawCircle(
      origin,
      radius,
      Paint()
        ..color = Colors.white.withValues(alpha: opacity)
        ..shader = const RadialGradient(
          colors: [
            Color(0x000A6CFF),
            Color(0x493291FF),
            Color(0xB10A6CFF),
            Color(0xEE0054DB),
            Color(0xDC56C7FF),
            Color(0x003291FF),
          ],
          stops: [.46, .66, .78, .86, .90, 1],
        ).createShader(circle),
    );
  }

  @override
  bool shouldRepaint(RedemptionWave old) =>
      old.origin != origin || old.progress != progress;
}
