import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

enum WaveForm { crest, lift, breaker, flick, ripple, gathering, organizing }

class WaveFrame {
  const WaveFrame(this.current, this.next, this.beat, this.mix);

  final WaveForm current;
  final WaveForm next;
  final double beat;
  final double mix;
}

/// A single wave held for the lifetime of a real task stage. Only the small
/// painted mark moves. Text, layout and semantics do not tick with it.
class MemoraWave extends StatefulWidget {
  const MemoraWave({super.key, required this.form, this.size = 22, this.ink});

  final WaveForm form;
  final double size;
  final Color? ink;

  @override
  State<MemoraWave> createState() => _MemoraWaveState();
}

class _MemoraWaveState extends State<MemoraWave>
    with SingleTickerProviderStateMixin {
  late final _motion = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2600),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _motion.value = 0;
    } else if (!_motion.isAnimating) {
      _motion.repeat();
    }
  }

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final form = widget.form;
    return RepaintBoundary(
      child: CustomPaint(
        size: Size.square(widget.size),
        painter: MemoraWavePainter(
          _motion,
          Theme.of(context).colorScheme,
          (phase) => WaveFrame(form, form, (phase * 1.3).clamp(0, 1), 0),
          ink: widget.ink,
        ),
      ),
    );
  }
}

class MemoraWavePainter extends CustomPainter {
  MemoraWavePainter(this.motion, this.scheme, this.frameAt, {this.ink})
    : super(repaint: motion);

  final Animation<double> motion;
  final ColorScheme scheme;
  final WaveFrame Function(double phase) frameAt;
  final Color? ink;

  static List<_Cubic> _outline(WaveForm form) => switch (form) {
    WaveForm.crest => _crest,
    WaveForm.lift || WaveForm.gathering => _lift,
    WaveForm.breaker => _breaker,
    WaveForm.flick => _flick,
    WaveForm.ripple || WaveForm.organizing => _ripple,
  };

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.scale(size.width / 26);
    final frame = frameAt(motion.value);
    final dark = scheme.brightness == Brightness.dark;
    final blue = scheme.primary;
    final paint = Paint()
      ..color = ink ?? blue
      ..shader = ink != null
          ? null
          : ui.Gradient.linear(
              const Offset(-7, 8),
              const Offset(7, -9),
              [
                Color.lerp(scheme.onSurface, blue, dark ? 0.89 : 0.54)!,
                blue,
                Color.lerp(blue, const Color(0xFF35E5C7), dark ? 0.96 : 0.68)!,
              ],
              const [0, 0.57, 1],
            );

    final from = _outline(frame.current);
    final to = _outline(frame.next);
    // The M folds through a bead on its way to the lifted drop. The bead
    // only appears during the handoff and never gets a label of its own.
    if (frame.current == WaveForm.crest && frame.mix > 0) {
      final x = frame.mix * 2 - 1;
      final k = x * x * (2 - x.abs());
      _drawBetween(canvas, paint, _drop, x < 0 ? from : to, k, 0);
      _details(canvas, paint, x < 0 ? frame.current : frame.next, k, 0);
    } else {
      _drawBetween(canvas, paint, from, to, frame.mix, frame.beat);
      _details(canvas, paint, frame.current, 1 - frame.mix, frame.beat);
      if (frame.mix > 0) _details(canvas, paint, frame.next, frame.mix, 0);
    }
    canvas.restore();
  }

  void _details(
    Canvas canvas,
    Paint paint,
    WaveForm form,
    double scale,
    double beat,
  ) {
    if (scale <= 0) return;
    final phase = math.pi * 2 * beat;
    final pulse = (1 - math.cos(phase)) / 2;
    final sway = math.sin(phase) * pulse;
    switch (form) {
      case WaveForm.crest:
        for (var i = 0; i < 3; i++) {
          final local = ((beat - i * 0.1) / 0.8).clamp(0.0, 1.0);
          final hop = 0.5 - 0.5 * math.cos(2 * math.pi * local);
          final x = (i - 1) * (2.6 + 1.6 * scale) + 0.55 * hop;
          final y = -5.1 - ((i == 1 ? 5.4 : 4.0) + 1.15 * hop) * scale;
          canvas.drawCircle(
            Offset(x, y),
            (i == 1 ? 1.28 : 0.78) * scale,
            paint,
          );
        }
      case WaveForm.lift:
      case WaveForm.breaker:
        final curl = form == WaveForm.breaker;
        canvas.save();
        canvas.translate(
          (curl ? -2.5 : 0.0) - pulse * 0.6,
          (curl ? -1.2 : 0.0) - 0.6 * sway,
        );
        canvas.scale(scale, scale);
        final trace = Path()
          ..moveTo(-8, 3)
          ..cubicTo(-7.1, -5, -3.2, -5.6, 2.3 + 1.4 * pulse, -9)
          ..cubicTo(-5.2, -6.8, -8.7, -3.8, -8, 3);
        canvas.drawPath(trace, paint);
        canvas.restore();
        if (curl) {
          canvas.drawCircle(
            Offset(1.6 + sway, -10.4 - pulse),
            1.14 * scale,
            paint,
          );
          canvas.drawCircle(
            Offset(5.7 + pulse, -9.5 + sway),
            0.63 * scale,
            paint,
          );
        }
      case WaveForm.flick:
        canvas.save();
        canvas.translate(0.85 * sway, 6.8 - scale * 1.5 + 0.68 * pulse);
        canvas.scale(scale, scale);
        final trace = Path()
          ..moveTo(-8.8, 2.8)
          ..cubicTo(-1.6, 3.2, 4.8, 1.3, 10.4, -5.3 - pulse)
          ..cubicTo(6.8, 1.9, -1.4, 5.5, -8.8, 2.8);
        canvas.drawPath(trace, paint);
        canvas.restore();
      case WaveForm.ripple:
        break;
      case WaveForm.gathering:
        for (var i = 0; i < 3; i++) {
          final distance = 1 - 0.24 * pulse;
          canvas.drawCircle(
            Offset(-9 + i * 1.9, (-1 - 3.0 * i) * distance),
            0.8 + i * 0.18,
            paint,
          );
        }
      case WaveForm.organizing:
        canvas.save();
        canvas.translate(0, 6.8 + sway);
        canvas.scale(0.74, 0.55);
        _drawBetween(canvas, paint, _ripple, _ripple, 0, beat);
        canvas.restore();
    }
  }

  // Each outline uses the same ten clockwise cubic segments. The final
  // segment ends at the starting point, keeping the join closed at any phase.
  static const _lift = [
    (-5.6, -0.5, -3.8, -2.0, -1.8, -3.5),
    (0.1, -4.9, 2.1, -5.9, 3.8, -7.4),
    (4.7, -8.2, 5.4, -9.2, 5.8, -10.1),
    (5.7, -7.4, 4.5, -5.3, 4.1, -3.0),
    (3.4, 0.0, 5.9, 2.5, 4.7, 5.2),
    (3.9, 7.0, 2.0, 8.0, -0.1, 7.8),
    (2.2, 6.9, 2.6, 4.5, 1.4, 2.8),
    (1.3, 5.9, -1.2, 7.2, -3.4, 5.9),
    (-4.7, 5.1, -5.5, 3.7, -5.6, 2.2),
    (-5.7, 1.9, -5.7, 1.5, -5.6, 1.0),
  ];
  static const _breaker = [
    (-5.1, 4.6, -6.1, -0.8, -2.2, -4.4),
    (0.1, -6.6, 3.0, -8.2, 6.2, -7.2),
    (9.4, -6.6, 11.0, -3.5, 10.2, -1.4),
    (9.4, -3.2, 7.5, -4.0, 5.8, -3.2),
    (2.5, -1.4, 5.3, 3.1, 11.7, 2.2),
    (8.3, 4.8, 5.1, 5.0, 2.6, 3.6),
    (0.8, 2.8, 0.3, 1.0, 0.7, -0.8),
    (-0.8, 0.1, -1.2, 3.9, -3.6, 5.5),
    (-5.8, 7.2, -8.5, 7.1, -10.0, 6.6),
    (-10.7, 6.5, -11.3, 6.3, -11.9, 6.1),
  ];
  static const _flick = [
    (-9.2, -2.7, -6.0, -2.8, -3.7, -1.6),
    (-2.1, -0.8, -0.4, 0.7, 1.4, -0.6),
    (4.4, -2.7, 6.9, -7.5, 12.0, -8.8),
    (9.1, -6.8, 8.6, -3.4, 6.2, -0.3),
    (5.0, 1.3, 3.9, 2.8, 1.6, 3.6),
    (0.8, 4.0, -0.5, 4.9, -1.3, 5.5),
    (-2.0, 4.0, -2.2, 3.0, -3.5, 1.4),
    (-4.9, -0.3, -6.5, -0.9, -8.3, -1.2),
    (-9.5, -1.3, -10.2, -1.3, -11.0, -1.2),
    (-11.5, -1.1, -11.9, -1.0, -12.1, -0.9),
  ];
  static const _ripple = [
    (-8.0, 2.3, -7.0, -1.2, -6.0, -2.0),
    (-6.0, -2.0, -6.0, -2.0, -6.0, -2.0),
    (-5.5, -3.0, -4.2, -4.3, -2.8, -4.3),
    (-0.2, -4.3, 1.1, -1.0, 4.0, -1.0),
    (7.0, -1.0, 8.0, -2.0, 11.0, -4.0),
    (10.0, -1.0, 9.0, 2.0, 6.9, 3.0),
    (5.7, 3.9, 4.8, 4.3, 3.8, 4.3),
    (1.0, 4.3, 0.0, 1.2, -3.1, 1.2),
    (-4.4, 1.2, -5.6, 3.0, -7.7, 3.2),
    (-9.0, 3.5, -10.0, 3.3, -11.0, 2.7),
  ];
  static const _crest = [
    (-6.2, 5.3, -8.5, -4.0, -4.0, -4.4),
    (-6.0, -5.0, -9.0, -2.6, -9.7, -0.1),
    (-9.7, -4.1, -6.8, -7.0, -4.0, -7.0),
    (-0.7, -7.0, -0.8, -1.6, 0.6, -0.3),
    (2.7, -3.3, 4.2, -6.3, 9.7, -6.6),
    (6.0, -3.6, 6.6, 5.5, 12.0, 5.8),
    (6.2, 8.4, 2.8, 4.3, 3.7, -0.8),
    (2.7, 1.0, 1.7, 4.45, 0.0, 4.45),
    (-2.25, 4.45, -2.2, -2.7, -3.6, -2.7),
    (-5.3, -2.7, -3.4, 9.7, -12.0, 5.6),
  ];
  static final _drop = List.generate(_ripple.length, (i) {
    final step = 2 * math.pi / _ripple.length;
    final a = math.pi + step * i;
    final b = a + step;
    final handle = 4 * math.tan(step / 4);
    final p = Offset.fromDirection(a, 3);
    final q = Offset.fromDirection(b, 3);
    final c1 = p + Offset.fromDirection(a + math.pi / 2, handle);
    final c2 = q - Offset.fromDirection(b + math.pi / 2, handle);
    return (c1.dx, c1.dy, c2.dx, c2.dy, q.dx, q.dy);
  });

  static void _drawBetween(
    Canvas canvas,
    Paint paint,
    List<_Cubic> from,
    List<_Cubic> to,
    double amount,
    double beat,
  ) {
    // A small travelling displacement reaches the two ends at different
    // times. Its value and velocity vanish at the start and end of a hold.
    final phase = beat * math.pi * 2;
    final amplitude = 0.43 * (1 - math.cos(phase));
    double mix(double a, double b) => a + (b - a) * amount;
    double y(double x, double a, double b) =>
        mix(a, b) + amplitude * math.sin(phase - x * 0.23);
    final wave = Path()
      ..moveTo(
        mix(from.last.$5, to.last.$5),
        y(from.last.$5, from.last.$6, to.last.$6),
      );
    for (var i = 0; i < from.length; i++) {
      final a = from[i];
      final b = to[i];
      wave.cubicTo(
        mix(a.$1, b.$1),
        y(a.$1, a.$2, b.$2),
        mix(a.$3, b.$3),
        y(a.$3, a.$4, b.$4),
        mix(a.$5, b.$5),
        y(a.$5, a.$6, b.$6),
      );
    }
    canvas.drawPath(wave, paint);
  }

  @override
  bool shouldRepaint(MemoraWavePainter oldDelegate) =>
      oldDelegate.scheme != scheme ||
      oldDelegate.motion != motion ||
      oldDelegate.frameAt != frameAt ||
      oldDelegate.ink != ink;
}

typedef _Cubic = (double, double, double, double, double, double);
