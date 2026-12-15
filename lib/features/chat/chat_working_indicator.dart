import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../shared/utils/locale_strings.dart';
import '../../shared/widgets/memora_wave.dart';

enum ChatWorkStage { thinking, gathering, organizing }

extension on WaveForm {
  String label(LocaleStrings s) => switch (this) {
    WaveForm.crest => s.chatWorkingThinking,
    WaveForm.lift => s.isChinese ? '推敲中…' : 'Reasoning…',
    WaveForm.breaker => s.isChinese ? '分析中…' : 'Analyzing…',
    WaveForm.flick => s.isChinese ? '构思中…' : 'Planning…',
    WaveForm.ripple => s.isChinese ? '梳理中…' : 'Reviewing…',
    WaveForm.gathering => s.chatWorkingRetrieving,
    WaveForm.organizing => s.chatWorkingBoiling,
  };
}

/// Both the word and outline sample this timeline, including after dropped frames.
class _Moment extends WaveFrame {
  static const sequence = [
    WaveForm.crest,
    WaveForm.lift,
    WaveForm.breaker,
    WaveForm.flick,
    WaveForm.ripple,
  ];
  static const holdMs = 2000;
  static const changeMs = 600;
  static const stepMs = holdMs + changeMs;
  static final period = Duration(milliseconds: stepMs * sequence.length);

  const _Moment(super.current, super.next, super.beat, super.mix);

  factory _Moment.at(double phase, ChatWorkStage stage) {
    final time = phase * sequence.length;
    final step = time.floor() % sequence.length;
    final ms = (time - time.floor()) * stepMs;
    final beat = (ms / holdMs).clamp(0.0, 1.0);
    if (stage != ChatWorkStage.thinking) {
      final form = stage == ChatWorkStage.gathering
          ? WaveForm.gathering
          : WaveForm.organizing;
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
                  painter: MemoraWavePainter(
                    _motion,
                    theme.colorScheme,
                    (phase) => _Moment.at(phase, stage),
                  ),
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
