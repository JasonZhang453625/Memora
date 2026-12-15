import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../shared/providers/locale_provider.dart';
import '../../shared/utils/url_helpers.dart';
import '../../shared/widgets/glass_surface.dart';

/// Result returned by [ShareSaveSheet] when the user confirms.
class ShareSaveResult {
  final String notes;

  const ShareSaveResult({required this.notes});
}

/// Bottom sheet shown when a URL is shared into the app.
///
/// Optional text remains separate from the automatically generated summary.
class ShareSaveSheet extends ConsumerStatefulWidget {
  final String url;
  final int imageCount;

  const ShareSaveSheet({super.key, required this.url, this.imageCount = 0});

  static Future<ShareSaveResult?> show(BuildContext context, String url) {
    return showModalBottomSheet<ShareSaveResult>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => ShareSaveSheet(url: url),
    );
  }

  static Future<ShareSaveResult?> showImages(
    BuildContext context,
    int imageCount,
  ) {
    return showModalBottomSheet<ShareSaveResult>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => ShareSaveSheet(
        url: 'local-images://selection',
        imageCount: imageCount,
      ),
    );
  }

  @override
  ConsumerState<ShareSaveSheet> createState() => _ShareSaveSheetState();
}

class _ShareSaveSheetState extends ConsumerState<ShareSaveSheet> {
  late final TextEditingController _thoughtsController;

  @override
  void initState() {
    super.initState();
    _thoughtsController = TextEditingController();
  }

  @override
  void dispose() {
    _thoughtsController.dispose();
    super.dispose();
  }

  void _submit() {
    Navigator.of(context).pop(ShareSaveResult(notes: _thoughtsController.text));
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(stringsProvider);
    final theme = Theme.of(context);
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final domain = widget.imageCount > 0
        ? '${s.selectImages}  ${widget.imageCount}/9'
        : extractDomain(widget.url);

    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: Container(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
        decoration: BoxDecoration(
          color: theme.scaffoldBackgroundColor,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(bottom: 16),
                decoration: BoxDecoration(
                  color: theme.colorScheme.outline.withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
            ),
            Text(s.shareSaveTitle, style: theme.textTheme.titleLarge),
            const SizedBox(height: 6),
            Text(
              domain,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurface.withValues(alpha: 0.65),
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 18),
            Text(
              s.isChinese
                  ? 'AI 自动总结分享的内容。'
                  : 'AI summarizes the shared content.',
            ),
            if (widget.imageCount > 0) ...[
              const SizedBox(height: 12),
              Text(
                s.imagePrivacyNotice,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            const SizedBox(height: 18),
            Text(s.shareThoughtsLabel, style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            TextField(
              controller: _thoughtsController,
              maxLines: 4,
              minLines: 2,
              textInputAction: TextInputAction.newline,
              decoration: InputDecoration(
                hintText: s.shareThoughtsHint,
                alignLabelWithHint: true,
              ),
            ),
            const SizedBox(height: 18),
            Row(
              children: [
                Expanded(
                  child: GlassButton(
                    key: const ValueKey('share-save-cancel-button'),
                    size: GlassButtonSize.lg,
                    material: GlassMaterial.clear,
                    pull: false,
                    onPressed: () => Navigator.of(context).pop(),
                    child: Text(s.cancel),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: GlassButton(
                    key: const ValueKey('share-save-confirm-button'),
                    size: GlassButtonSize.lg,
                    material: GlassMaterial.tinted,
                    tintColor: theme.colorScheme.primary,
                    foregroundColor: Colors.white,
                    pull: false,
                    onPressed: _submit,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(Icons.save_rounded, size: 18),
                        const SizedBox(width: 8),
                        Text(s.shareSaveAction),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
