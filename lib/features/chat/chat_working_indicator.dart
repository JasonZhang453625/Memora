import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../shared/utils/locale_strings.dart';

enum ChatWorkStage { thinking, gathering, organizing }

enum _Form {
  crest,
  lift,
  breaker,
  flick,
  ripple,
  gathering,
  organizing;

  String label(LocaleStrings s) => switch (this) {
    crest => s.chatWorkingThinking,
    lift => s.isChinese ? '推敲中…' : 'Reasoning…',
    breaker => s.isChinese ? '分析中…' : 'Analyzing…',
    flick => s.isChinese ? '构思中…' : 'Planning…',
    ripple => s.isChinese ? '梳理中…' : 'Reviewing…',
    gathering => s.chatWorkingRetrieving,
    organizing => s.chatWorkingBoiling,
  };
}

/// Both the word and outline sample this timeline, including after dropped frames.
class _Moment {
  static const sequence = [
    _Form.crest,
    _Form.lift,
    _Form.breaker,
    _Form.flick,
    _Form.ripple,
  ];
  static const holdMs = 2000;
  static const changeMs = 600;
  static const stepMs = holdMs + changeMs;
  static final period = Duration(milliseconds: stepMs * sequence.length);

  final _Form current;
  final _Form next;
  final double beat;
  final double mix;

  const _Moment(this.current, this.next, this.beat, this.mix);

  factory _Moment.at(double phase, ChatWorkStage stage) {
    final time = phase * sequence.length;
    final step = time.floor() % sequence.length;
    final ms = (time - time.floor()) * stepMs;
    final beat = (ms / holdMs).clamp(0.0, 1.0);
    if (stage != ChatWorkStage.thinking) {
      final form = stage == ChatWorkStage.gathering
          ? _Form.gathering
          : _Form.organizing;
      return _Moment(form, form, beat, 0);
    }
    final change = ((ms - holdMs) / changeMs).clamp(0.0, 1.0);
    return _Moment(
      sequence[step],
      sequence[(step + 1) % sequence.length],
      beat,
      change * change * (3 - 2 * change),
    );
  }
}

class ChatWorkingIndicator extends StatefulWidget {
  const ChatWorkingIndicator({
    super.key,
    required this.strings,
    this.stage = ChatWorkStage.thinking,
    this.activityLabel,
  });

  final LocaleStrings strings;
  final ChatWorkStage stage;
  final String? activityLabel;

  @override
  State<ChatWorkingIndicator> createState() => _ChatWorkingIndicatorState();
}

class _ChatWorkingIndicatorState extends State<ChatWorkingIndicator>
    with SingleTickerProviderStateMixin {
  late final _motion = AnimationController(
    vsync: this,
    duration: _Moment.period,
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
    final theme = Theme.of(context);
    final still = MediaQuery.disableAnimationsOf(context);
    final plain = still || MediaQuery.highContrastOf(context);
    final stage = widget.stage;
    final strings = widget.strings;
    final activity = widget.activityLabel;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Semantics(
        // Only announce actual tool changes, not decorative verb changes.
        container: true,
        label: activity ?? _Moment.at(0, stage).current.label(strings),
        liveRegion: true,
        excludeSemantics: true,
        child: RepaintBoundary(
          child: AnimatedSwitcher(
            duration: still ? Duration.zero : const Duration(milliseconds: 180),
            layoutBuilder: _alignWords,
            // Fill the answer column even before a tool card gives it width.
            child: Row(
              key: ValueKey((stage, activity)),
              children: [
                CustomPaint(
                  size: const Size.square(26),
                  painter: _CurrentPainter(_motion, theme.colorScheme, stage),
                ),
                const SizedBox(width: 7),
                Flexible(
                  child: AnimatedBuilder(
                    animation: _motion,
                    builder: (context, _) {
                      final moment = _Moment.at(_motion.value, stage);
                      final word = activity ?? moment.current.label(strings);
                      final next = activity ?? moment.next.label(strings);
                      if (plain) {
                        return Text(
                          moment.mix < 0.5 ? word : next,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: theme.colorScheme.onSurface,
                          ),
                        );
                      }
                      return _LitWord(
                        key: ValueKey(moment.mix < 0.5 ? word : next),
                        word: word,
                        next: next,
                        beat: moment.beat,
                        change: ((moment.mix - 0.06) / 0.88).clamp(0.0, 1.0),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static Widget _alignWords(Widget? current, List<Widget> previous) => Stack(
    alignment: AlignmentDirectional.centerStart,
    children: [...previous, ?current],
  );
}

class _LitWord extends StatelessWidget {
  const _LitWord({
    super.key,
    required this.word,
    required this.next,
    required this.beat,
    required this.change,
  });
  final String word;
  final String next;
  final double beat;
  final double change;

  Widget _roll(String current, String incoming, TextStyle? style) {
    if (change == 0 || current == incoming) return Text(current, style: style);
    if (change == 1) return Text(incoming, style: style);
    Widget line(String text, double offset) => Opacity(
      opacity: 1 - offset.abs(),
      child: FractionalTranslation(
        translation: Offset(0, offset),
        child: Text(text, style: style),
      ),
    );
    return ClipRect(
      child: Stack(
        alignment: AlignmentDirectional.centerStart,
        children: [line(current, -change), line(incoming, 1 - change)],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    final body = theme.textTheme.bodyMedium;
    final ink = Color.lerp(
      scheme.onSurface,
      scheme.primary,
      dark ? 0.09 : 0.08,
    )!;
    final light = Color.lerp(
      scheme.onSurface,
      scheme.primary,
      dark ? 0.93 : 0.58,
    )!;
    final style = body?.copyWith(color: ink, fontWeight: FontWeight.w500);
    String stripDots(String value) =>
        value.endsWith('…') ? value.substring(0, value.length - 1) : value;
    final letters = stripDots(word);
    final incoming = stripDots(next);
    // Keep longer labels shaped as a single paragraph for wrapping and kerning.
    final liftLetters =
        letters.length == 3 && incoming.length == 3 && letters.endsWith('中');
    final sweep = 1.94 - 2.56 * beat;
    double lift(double position) {
      final distance = (position - sweep) * 3.8;
      return math.exp(-distance * distance);
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: ShaderMask(
            blendMode: BlendMode.srcIn,
            shaderCallback: (bounds) {
              final width = math.min(42.0, bounds.width * 0.52);
              final x = bounds.width * sweep;
              return ui.Gradient.linear(
                Offset(x - width, 0),
                Offset(x + width, 0),
                [ink, light, light, ink],
                const [0, 0.42, 0.58, 1],
              );
            },
            child: liftLetters
                ? Wrap(
                    children: [
                      for (var i = 0; i < letters.length; i++)
                        Transform.translate(
                          offset: Offset(
                            0,
                            -1.45 * lift((i + 0.5) / letters.length),
                          ),
                          child: _roll(letters[i], incoming[i], style),
                        ),
                    ],
                  )
                : _roll(letters, incoming, style),
          ),
        ),
        if (word.endsWith('…'))
          for (var i = 0; i < 3; i++)
            _Dot(pulse: lift(1.06 + i * 0.15), ink: ink, light: light),
      ],
    );
  }
}

class _Dot extends StatelessWidget {
  const _Dot({required this.pulse, required this.ink, required this.light});
  final double pulse;
  final Color ink;
  final Color light;

  @override
  Widget build(BuildContext context) {
    return Transform.translate(
      offset: Offset(0, 3.5 - 2.5 * pulse),
      child: Transform.scale(
        scale: 0.78 + 0.4 * pulse,
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 1.2),
          width: 2.6,
          height: 2.6,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: Color.lerp(ink.withValues(alpha: 0.52), light, pulse),
          ),
        ),
      ),
    );
  }
}

class _CurrentPainter extends CustomPainter {
  _CurrentPainter(this.motion, this.scheme, this.stage)
    : super(repaint: motion);

  final Animation<double> motion;
  final ColorScheme scheme;
  final ChatWorkStage stage;

  static List<_Cubic> _outline(_Form form) => switch (form) {
    _Form.crest => _crest,
    _Form.lift || _Form.gathering => _lift,
    _Form.breaker => _breaker,
    _Form.flick => _flick,
    _Form.ripple || _Form.organizing => _ripple,
  };

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.scale(size.width / 26);
    final frame = _Moment.at(motion.value, stage);
    final dark = scheme.brightness == Brightness.dark;
    final blue = scheme.primary;
    final paint = Paint()
      ..shader = ui.Gradient.linear(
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
    if (frame.current == _Form.crest && frame.mix > 0) {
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
    _Form form,
    double scale,
    double beat,
  ) {
    if (scale <= 0) return;
    final phase = math.pi * 2 * beat;
    final pulse = (1 - math.cos(phase)) / 2;
    final sway = math.sin(phase) * pulse;
    switch (form) {
      case _Form.crest:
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
      case _Form.lift:
      case _Form.breaker:
        final curl = form == _Form.breaker;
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
      case _Form.flick:
        canvas.save();
        canvas.translate(0.85 * sway, 6.8 - scale * 1.5 + 0.68 * pulse);
        canvas.scale(scale, scale);
        final trace = Path()
          ..moveTo(-8.8, 2.8)
          ..cubicTo(-1.6, 3.2, 4.8, 1.3, 10.4, -5.3 - pulse)
          ..cubicTo(6.8, 1.9, -1.4, 5.5, -8.8, 2.8);
        canvas.drawPath(trace, paint);
        canvas.restore();
      case _Form.ripple:
        break;
      case _Form.gathering:
        for (var i = 0; i < 3; i++) {
          final distance = 1 - 0.24 * pulse;
          canvas.drawCircle(
            Offset(-9 + i * 1.9, (-1 - 3.0 * i) * distance),
            0.8 + i * 0.18,
            paint,
          );
        }
      case _Form.organizing:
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
  bool shouldRepaint(_CurrentPainter oldDelegate) =>
      oldDelegate.scheme != scheme ||
      oldDelegate.motion != motion ||
      oldDelegate.stage != stage;
}

typedef _Cubic = (double, double, double, double, double, double);
