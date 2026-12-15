import 'dart:io';
import 'package:flutter/material.dart';
import '../../../data/models/passage.dart';
import '../../../data/services/attachment_store.dart';
import '../../../shared/utils/date_formatter.dart';
import '../../../shared/widgets/source_icon.dart';
import '../../../shared/widgets/memory_activity.dart';

class ArticleCard extends StatelessWidget {
  final Article article;
  final VoidCallback onTap;
  final bool isSelected;
  final GlobalKey? arrivalKey;
  final bool highlight;

  const ArticleCard({
    super.key,
    required this.article,
    required this.onTap,
    this.isSelected = false,
    this.arrivalKey,
    this.highlight = false,
  });

  @override
  Widget build(BuildContext context) {
    final accentColor = article.source.accentColor;
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final cardBg = isSelected
        ? theme.colorScheme.primaryContainer.withValues(alpha: 0.3)
        : theme.colorScheme.surface;
    final metadata = formatRelative(
      article.createdAt,
      chinese: Localizations.localeOf(context).languageCode == 'zh',
    );

    final tile = Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: Ink(
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: isSelected
                  ? accentColor.withValues(alpha: 0.5)
                  : accentColor.withValues(alpha: 0.18),
              width: isSelected ? 1.5 : 1.0,
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: accentColor.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Center(child: SourceIcon.article(article, size: 18)),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              article.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          if (article.isFavorite) ...[
                            const SizedBox(width: 6),
                            const Icon(
                              Icons.star_rounded,
                              color: Color(0xFFF5B301),
                              size: 16,
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 3),
                      if (article.processingStatus !=
                          ProcessingStatus.completed)
                        MemoryActivity(article: article, compact: true)
                      else
                        Text(
                          metadata,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: isDark
                                ? Colors.white54
                                : const Color(0xFF6C8594),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                    ],
                  ),
                ),
                if (article.isLocalImage ||
                    article.isLocalPdf ||
                    article.coverImageUrl != null) ...[
                  const SizedBox(width: 8),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: _coverThumb(article),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: arrivalKey == null
          ? tile
          : AnimatedContainer(
              key: arrivalKey,
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : const Duration(milliseconds: 930),
              curve: Curves.easeOutCubic,
              foregroundDecoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                color: theme.colorScheme.primary.withValues(
                  alpha: highlight ? .16 : 0,
                ),
              ),
              child: tile,
            ),
    );
  }

  Widget _coverThumb(Article article) {
    // Local image body itself.
    if (article.isLocalImage) {
      return _LocalThumb(path: article.imageAttachments.first.localPath);
    }
    // PDF cover saved as local relative path in coverImageUrl.
    final cover = article.coverImageUrl;
    if (cover != null &&
        !cover.startsWith('http://') &&
        !cover.startsWith('https://')) {
      return _LocalThumb(path: cover);
    }
    if (cover != null) {
      return Image.network(
        cover,
        width: 48,
        height: 48,
        fit: BoxFit.cover,
        cacheWidth: 144,
        cacheHeight: 144,
        errorBuilder: (_, e, s) => const SizedBox.shrink(),
      );
    }
    // PDF without cover yet.
    return Container(
      width: 48,
      height: 48,
      color: const Color(0xFFE8EEF2),
      child: const Icon(Icons.picture_as_pdf_rounded, size: 22),
    );
  }
}

class _LocalThumb extends StatefulWidget {
  final String? path;
  const _LocalThumb({required this.path});

  @override
  State<_LocalThumb> createState() => _LocalThumbState();
}

class _LocalThumbState extends State<_LocalThumb> {
  late final Future<File?> _future;

  @override
  void initState() {
    super.initState();
    _future = AttachmentStore().resolve(widget.path);
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<File?>(
      future: _future,
      builder: (context, snapshot) {
        final file = snapshot.data;
        if (file == null) {
          return const SizedBox(width: 48, height: 48);
        }
        return Image.file(
          file,
          width: 48,
          height: 48,
          fit: BoxFit.cover,
          cacheWidth: 144,
          cacheHeight: 144,
          errorBuilder: (_, e, s) => const SizedBox(width: 48, height: 48),
        );
      },
    );
  }
}
