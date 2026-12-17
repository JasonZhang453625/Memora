import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../data/models/source_platform.dart';
import '../../../shared/providers/locale_provider.dart';
import '../../../shared/utils/url_helpers.dart';
import '../../../shared/widgets/source_icon.dart';

class UrlInputField extends ConsumerWidget {
  final TextEditingController controller;
  final ValueChanged<String> onChanged;
  final SourcePlatform detectedPlatform;

  /// Called when reading the clipboard fails (e.g. permission denied), so the
  /// parent can surface a message. Optional.
  final VoidCallback? onPasteError;

  const UrlInputField({
    super.key,
    required this.controller,
    required this.onChanged,
    required this.detectedPlatform,
    this.onPasteError,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(stringsProvider);
    return Row(
      children: [
        Transform.rotate(
          angle: -0.78,
          child: Icon(
            Icons.link_rounded,
            size: 24,
            color: Theme.of(context).iconTheme.color,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: TextFormField(
            controller: controller,
            decoration: InputDecoration(
              isCollapsed: true,
              filled: false,
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              errorBorder: InputBorder.none,
              focusedErrorBorder: InputBorder.none,

              hintText: s.isChinese ? '粘贴链接…' : 'Paste a link…',
              hintStyle: Theme.of(context).textTheme.bodyLarge,
            ),
            keyboardType: TextInputType.url,
            autocorrect: false,
            onChanged: (value) {
              // System paste bypasses the clipboard button below.
              final link = sharedUrl(value);
              if (link != null &&
                  link != value &&
                  isXiaohongshuUrl(link) &&
                  value.contains('://')) {
                controller.text = link;
                onChanged(link);
              } else {
                onChanged(value);
              }
            },
            validator: (value) =>
                value != null &&
                    value.trim().isNotEmpty &&
                    !isValidUrl(cleanUrl(value))
                ? s.pleaseEnterValidUrl
                : null,
          ),
        ),
        if (detectedPlatform != SourcePlatform.web)
          Tooltip(
            message: detectedPlatform.displayName,
            child: SourceIcon.platform(
              detectedPlatform,
              size: 18,
            ),
          ),
        TextButton.icon(
          style: TextButton.styleFrom(
            foregroundColor: Theme.of(context).iconTheme.color,
            padding: const EdgeInsets.symmetric(horizontal: 6),
          ),
          icon: const Icon(Icons.content_paste_rounded, size: 21),
          label: Text(s.isChinese ? '粘贴' : 'Paste'),
          onPressed: () async {
            try {
              final data = await Clipboard.getData('text/plain');
              if (!context.mounted) return;
              final text = data?.text;
              if (text == null || text.trim().isEmpty) {
                onPasteError?.call();
                return;
              }
              controller.text = sharedUrl(text) ?? text;
              onChanged(controller.text);
            } catch (_) {
              onPasteError?.call();
            }
          },
        ),
      ],
    );
  }
}
