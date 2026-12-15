import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../shared/providers/locale_provider.dart';

class DraftAttachments extends ConsumerWidget {
  const DraftAttachments({
    super.key,
    required this.images,
    required this.documents,
    required this.onRemove,
    required this.onReorder,
  });

  final List<PlatformFile> images;
  final List<PlatformFile> documents;
  final ValueChanged<PlatformFile> onRemove;
  final ReorderCallback onReorder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final zh = ref.watch(stringsProvider).isChinese;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final remove = zh ? '移除附件' : 'Remove attachment';
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 8, 6, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (images.isNotEmpty)
            SizedBox(
              height: 92,
              child: ReorderableListView.builder(
                primary: false,
                scrollDirection: Axis.horizontal,
                buildDefaultDragHandles: false,
                itemCount: images.length,
                onReorder: onReorder,
                proxyDecorator: (child, _, _) =>
                    Material(type: MaterialType.transparency, child: child),
                itemBuilder: (context, index) {
                  final image = images[index];
                  return Padding(
                    key: ValueKey(image.path),
                    padding: const EdgeInsets.only(right: 8),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(13),
                      child: SizedBox.square(
                        dimension: 92,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            ReorderableDelayedDragStartListener(
                              index: index,
                              child: GestureDetector(
                                onTap: () => _preview(context, image, zh),
                                child: ColoredBox(
                                  color: colors.surfaceContainerHighest,
                                  child: Image.file(
                                    File(image.path!),
                                    semanticLabel: image.name,
                                    fit: BoxFit.cover,
                                    cacheWidth: 288,
                                    errorBuilder: (_, _, _) =>
                                        const Icon(Icons.broken_image_outlined),
                                  ),
                                ),
                              ),
                            ),
                            if (images.length > 1)
                              Positioned(
                                left: 6,
                                bottom: 6,
                                child: IgnorePointer(
                                  child: Badge(
                                    backgroundColor: Colors.black54,
                                    textColor: Colors.white,
                                    label: Text('${index + 1}'),
                                  ),
                                ),
                              ),
                            Positioned(
                              top: 0,
                              right: 0,
                              width: 40,
                              height: 40,
                              child: IconButton(
                                tooltip: '$remove · ${image.name}',
                                onPressed: () => onRemove(image),
                                padding: const EdgeInsets.fromLTRB(9, 5, 5, 9),
                                icon: const CircleAvatar(
                                  radius: 13,
                                  backgroundColor: Colors.black54,
                                  child: Icon(
                                    Icons.close_rounded,
                                    size: 17,
                                    color: Colors.white,
                                  ),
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
          if (images.length > 1)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                zh ? '长按拖动排序' : 'Hold and drag to reorder',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ),
          for (final file in documents)
            Container(
              margin: const EdgeInsets.only(top: 6),
              padding: const EdgeInsets.only(left: 12),
              decoration: BoxDecoration(
                color: colors.surfaceContainerHighest.withValues(alpha: .55),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  Icon(
                    switch (file.extension?.toLowerCase()) {
                      'pdf' => Icons.picture_as_pdf_outlined,
                      'md' => Icons.code_rounded,
                      _ => Icons.description_outlined,
                    },
                    size: 21,
                    color: colors.onSurfaceVariant,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Tooltip(
                      message: file.name,
                      child: Text(
                        file.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '$remove · ${file.name}',
                    onPressed: () => onRemove(file),
                    icon: const Icon(Icons.close_rounded, size: 19),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  void _preview(BuildContext context, PlatformFile image, bool zh) {
    showDialog<void>(
      context: context,
      useSafeArea: false,
      builder: (dialog) => Dialog.fullscreen(
        backgroundColor: Colors.black,
        child: Stack(
          fit: StackFit.expand,
          children: [
            InteractiveViewer(
              maxScale: 5,
              child: Image.file(
                File(image.path!),
                fit: BoxFit.contain,
                semanticLabel: image.name,
                errorBuilder: (_, _, _) => Center(
                  child: Text(
                    zh ? '无法预览图片' : 'Preview unavailable',
                    style: const TextStyle(color: Colors.white),
                  ),
                ),
              ),
            ),
            const SafeArea(
              child: Align(
                alignment: Alignment.topLeft,
                child: CloseButton(color: Colors.white),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
