import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../shared/providers/locale_provider.dart';

class TagInput extends ConsumerWidget {
  final TextEditingController controller;
  final List<String> tags;
  final ValueChanged<String> onAdd;
  final ValueChanged<String> onRemove;

  const TagInput({
    super.key,
    required this.controller,
    required this.tags,
    required this.onAdd,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(stringsProvider);
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 220);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextFormField(
          controller: controller,
          decoration: InputDecoration(
            labelText: s.tags,
            hintText: s.typeAndPressEnter,
          ),
          // Keep the keyboard open for consecutive tags.
          onEditingComplete: () {},
          onFieldSubmitted: (value) {
            final text = value.trim();
            if (text.isNotEmpty) {
              onAdd(text);
              controller.clear();
            }
          },
        ),
        AnimatedSize(
          duration: duration,
          curve: Curves.easeOutCubic,
          alignment: AlignmentDirectional.topStart,
          child: SizedBox(
            width: double.infinity,
            child: Padding(
              padding: EdgeInsets.only(top: tags.isEmpty ? 0 : 8),
              child: Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  for (final tag in tags)
                    TweenAnimationBuilder<double>(
                      key: ValueKey(tag),
                      tween: Tween(begin: 0.0, end: 1.0),
                      duration: duration,
                      curve: Curves.easeOutCubic,
                      builder: (context, progress, child) => Opacity(
                        opacity: progress,
                        child: Transform.scale(
                          scale: 0.9 + 0.1 * progress,
                          child: child,
                        ),
                      ),
                      child: Chip(
                        label: Text(tag, overflow: TextOverflow.ellipsis),
                        deleteIcon: const Icon(Icons.close, size: 16),
                        onDeleted: () => onRemove(tag),
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}
