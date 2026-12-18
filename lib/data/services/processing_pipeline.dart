import '../../shared/utils/app_log.dart';
import '../../shared/utils/url_helpers.dart';
import 'dart:developer' as developer;
import 'dart:io';
import 'package:cryptography/cryptography.dart';
import 'package:uuid/uuid.dart';
import '../models/article_attachment.dart';
import '../models/memory_document.dart';
import '../models/passage.dart';
import '../models/settings.dart';
import '../models/folder.dart';
import '../../shared/providers/article_providers.dart';
import 'attachment_store.dart';
import 'content_extractor.dart';
import 'hosted_ai_service.dart';
import 'hosted_task_run_service.dart';
import 'image_mime_utils.dart';
import 'image_understanding_service.dart';
import 'local_file_importer.dart';
import 'metadata_service.dart';
import 'page_loader.dart';

/// Orchestrates the sequential processing of an Article through all
/// knowledge-ification stages: metadata → content → summary → tags → folder.
///
/// Each stage updates the Article's [processingStatus] and [processingStage]
/// in Hive so the UI can reflect progress and failures are never lost.
///
/// Page snapshots are separate from user text. The transient cache only
/// carries the summary input, which can also include documents and images.
class ProcessingPipeline {
  /// Cap text sent to tag/folder AI prompts when the body is very long.
  static const int _aiContextMaxChars = 6000;

  final ArticlesNotifier _articles;
  final AppSettings? Function() _getSettings;
  final List<Folder> Function() _getFolders;
  final MetadataService _metadata;
  final ContentExtractor _extractor;
  final HostedAiService? _aiGateway;
  final ImageUnderstandingGateway? _imageUnderstanding;
  final AttachmentStore _attachments;

  /// Mutable — refreshed from getters at the start of each [process] call.
  AppSettings? _settings;

  /// Per-article fetched page, scoped to a single pipeline run.
  /// Stage 1 fetches once; Stage 2 parses the same final HTML.
  final Map<String, FetchedPage> _fetchedPageCache = <String, FetchedPage>{};

  /// Per-article extracted content, scoped to a single pipeline run.
  /// Cleared as soon as the summary stage finishes (or fails).
  final Map<String, String> _contentCache = <String, String>{};

  ProcessingPipeline({
    required ArticlesNotifier articles,
    required AppSettings? Function() getSettings,
    required List<Folder> Function() getFolders,
    MetadataService? metadata,
    ContentExtractor? extractor,
    HostedAiService? aiGateway,
    ImageUnderstandingGateway? imageUnderstanding,
    AttachmentStore? attachmentStore,
  }) : _articles = articles,
       _getSettings = getSettings,
       _getFolders = getFolders,
       _metadata = metadata ?? MetadataService(),
       _extractor = extractor ?? ContentExtractor(),
       _aiGateway = aiGateway,
       _imageUnderstanding = imageUnderstanding,
       _attachments = attachmentStore ?? AttachmentStore();

  /// Process a single article through all stages. Returns the final article.
  Future<Article?> process(Article article) async {
    _settings = _getSettings();

    var current = article;

    final isResume = current.processingStatus == ProcessingStatus.processing;
    final hasSummary = current.hasSummary && !current.regenerateMemory;

    // Mark as processing (skip if already processing = resuming).
    if (!isResume) {
      current = current.copyWith(
        processingStatus: ProcessingStatus.processing,
        processingStage: ProcessingStage.metadata,
      );
      await _articles.saveProgress(current);
    }

    // Stage 1: Metadata (always redo — needs _fetchedPageCache for content)
    current = await _stageMetadata(current);
    if (current.processingStatus == ProcessingStatus.failed) {
      await _articles.saveProgress(current);
      return current;
    }

    // Stage 2: Content extraction (always redo — _contentCache lost on restart)
    current = await _stageContent(current);
    if (current.processingStatus == ProcessingStatus.failed) {
      await _articles.saveProgress(current);
      return current;
    }

    // Stage 3: AI summary — skip if already persisted (most expensive stage)
    if (!hasSummary) {
      current = await _stageSummary(current);
      if (current.processingStatus == ProcessingStatus.failed) {
        await _articles.saveProgress(current);
        return current;
      }
    } else {
      _contentCache.remove(current.id);
      await _notifyStage(current, ProcessingStage.summary);
    }

    return _finishClassification(article, current);
  }

  /// Full-text save path: metadata → extract body → store body as summary
  /// (no AI compression) → tags → folder.
  ///
  /// Title still comes from metadata. Tags/folder still use AI when configured.
  /// User thoughts remain in [Article.notes] and are never overwritten.
  Future<Article?> processFullText(Article article) async {
    _settings = _getSettings();

    var current = article.copyWith(
      processingStatus: ProcessingStatus.processing,
      processingStage: ProcessingStage.metadata,
    );
    await _articles.saveProgress(current);

    current = await _stageMetadata(current);
    if (current.processingStatus == ProcessingStatus.failed) {
      await _articles.saveProgress(current);
      return current;
    }

    current = await _stageContent(current);
    if (current.processingStatus == ProcessingStatus.failed) {
      await _articles.saveProgress(current);
      return current;
    }

    // Promote extracted body to summary without AI summarization.
    await _notifyStage(current, ProcessingStage.summary);
    final body = _contentCache.remove(current.id) ?? '';
    if (body.trim().isEmpty) {
      current = _fail(current, 'summary', 'Could not extract page content');
      await _articles.saveProgress(current);
      return current;
    }
    current = current.copyWith(
      summary: Article.clearValue,
      memory: MemoryDocument.fullText(
        body: body.trim(),
        format: 'plain',
        generation: MemoryGeneration(
          method: 'full_text',
          generatedAt: DateTime.now(),
        ),
      ),
      isFullText: true,
    );
    await _articles.saveProgress(current);

    return _finishClassification(article, current);
  }

  /// Continues a durable queued job after an app restart.
  ///
  /// The extracted page snapshot is stored separately from the user's text.
  /// Raw HTML and in-flight requests remain transient.
  Future<Article?> resume(Article article) async {
    // Sync transports attachment metadata, not the files. Only a device with
    // the originals may advance a pending job and publish its result.
    for (final entry in article.attachments.where((file) => !file.isImage)) {
      if (!AttachmentStore.belongsToArticle(article.id, entry.localPath) ||
          await _attachments.resolve(entry.localPath) == null) {
        return null;
      }
    }
    if (article.isLocalImage) {
      for (final image in article.imageAttachments) {
        if (await _attachments.resolve(image.localPath) == null) return null;
      }
    }
    if (article.attachments.isEmpty &&
        article.localFilePath != null &&
        await _attachments.resolve(article.localFilePath) == null) {
      return null;
    }
    final savedFullText =
        article.isFullText &&
        article.memory?.kind == MemoryKind.fullText &&
        (article.processingStage == ProcessingStage.tags ||
            article.processingStage == ProcessingStage.folderSuggestion);
    if (!article.regenerateMemory &&
        (savedFullText || article.hasSummary && !article.isFullText)) {
      _settings = _getSettings();
      return _finishClassification(
        article,
        article.copyWith(processingStatus: ProcessingStatus.processing),
      );
    }
    if (article.isLocalImage) {
      return processImages(article);
    }
    if (article.attachments.any((item) => !item.isImage)) {
      return _processSources(article);
    }
    if (article.isLocalAttachment && article.localFilePath != null) {
      return _resumeLocalAttachment(article);
    }
    if (!article.hasSourceLink && article.originalText.isNotEmpty) {
      return processFile(article, article.originalText);
    }
    // A pending web task already has a persisted source snapshot. Do not
    // refetch a changed or unavailable page to observe a paid run.
    if (!article.isFullText &&
        !article.regenerateMemory &&
        article.hostedTaskGeneration != null &&
        article.originalText.isNotEmpty) {
      return processFile(article, article.originalText);
    }
    return article.isFullText ? processFullText(article) : process(article);
  }

  /// Prepares a failed article for a fresh serialized queue attempt.
  ///
  /// A terminal Hosted task binding must rotate to a new generation before it
  /// is enqueued. Otherwise every UI retry only observes the same failed run.
  Future<Article> prepareRetry(Article article) async {
    var generation = article.hostedTaskGeneration;
    final ai = _aiGateway;
    if (ai != null && generation != null) {
      try {
        final replayable = await ai.hasReplayableTaskGeneration(
          articleId: article.id,
          generation: generation,
        );
        if (!replayable) {
          await ai.finalizeTaskGeneration(
            articleId: article.id,
            generation: generation,
          );
          generation = const Uuid().v4();
        }
      } catch (_) {
        // Fail closed: if local recovery metadata cannot be inspected, retain
        // the generation so a retry cannot create a duplicate paid task.
      }
    }
    return article.copyWith(
      processingStatus: ProcessingStatus.pending,
      processingError: Article.clearValue,
      processingStage: article.processingError?.startsWith('folder:') == true
          ? ProcessingStage.folderSuggestion
          : article.processingStage,
      retryCount: article.retryCount + 1,
      hostedTaskGeneration: generation,
    );
  }

  /// Retry a failed article immediately outside [ProcessingQueue].
  ///
  /// UI callers should prefer `ProcessingQueue.retry` so work remains
  /// serialized with every other durable pipeline job.
  Future<Article?> retry(Article article) async {
    return resume(await prepareRetry(article));
  }

  Future<Article?> _resumeLocalAttachment(Article article) async {
    article = article.copyWith(
      processingStatus: ProcessingStatus.processing,
      processingStage: ProcessingStage.content,
    );
    await _articles.saveProgress(article);
    try {
      final importer = LocalFileImporter(attachments: _attachments);
      final text = await importer.reExtract(article);
      if (text.trim().isEmpty) {
        final failed = _fail(
          article,
          'content',
          article.isLocalPdf
              ? 'No extractable text in PDF (may be a scanned document)'
              : 'No extractable text in local file',
        );
        await _articles.saveProgress(failed);
        return failed;
      }
      return processFile(article, text, fullText: article.isFullText);
    } catch (e) {
      final failed = _fail(article, 'content', e);
      await _articles.saveProgress(failed);
      return failed;
    }
  }

  /// Understands a durable ordered image set, persists the canonical result,
  /// then feeds its Markdown projection into the existing text pipeline.
  Future<Article?> processImages(Article article) async {
    _settings = _getSettings();

    var current = article.copyWith(
      processingStatus: ProcessingStatus.processing,
      processingStage: ProcessingStage.imageUnderstanding,
      processingError: Article.clearValue,
    );
    await _articles.saveProgress(current);

    final images =
        current.attachments.where((attachment) => attachment.isImage).toList()
          ..sort((a, b) => a.order.compareTo(b.order));
    if (images.isEmpty) {
      final failed = _fail(
        current,
        'image_understanding',
        'This legacy image has no upload fingerprint. Add it again to process it.',
      );
      await _articles.saveProgress(failed);
      return failed;
    }

    var understanding = current.imageUnderstanding;
    final gateway = _imageUnderstanding;
    final identityMatches =
        gateway is! IdentifiedImageUnderstandingGateway ||
        (understanding?.provider == gateway.provider &&
            understanding?.model == gateway.model);
    final canReuse =
        identityMatches &&
        (understanding?.matchesAttachments(
              images,
              expectedPromptVersion: imageUnderstandingPromptVersion,
            ) ??
            false);
    if (!canReuse) {
      if (gateway == null) {
        final failed = _fail(
          current,
          'image_understanding',
          'Image understanding service is not configured',
        );
        await _articles.saveProgress(failed);
        return failed;
      }
      try {
        final uploads = <ImageUnderstandingUpload>[];
        final updatedAttachments = List<ArticleAttachment>.from(
          current.attachments,
        );
        var attachmentsUpdated = false;
        for (var attachment in images) {
          final file = await _attachments.resolve(attachment.localPath);
          if (file == null) {
            throw StateError(
              'Local image is unavailable: ${attachment.originalFileName}',
            );
          }
          var bytes = await File(file.path).readAsBytes();
          final detectedMime = detectSupportedImageMimeFromBytes(bytes);
          var itemUpdated = false;
          if (detectedMime != null) {
            if (detectedMime != attachment.mimeType.toLowerCase()) {
              attachment = attachment.copyWith(mimeType: detectedMime);
              itemUpdated = true;
            }
          } else if (bytes.length >= 12) {
            try {
              final normalized = normalizeImageForUpload(
                bytes,
                declaredMimeType: attachment.mimeType,
              );
              if (normalized.transcoded) {
                bytes = normalized.bytes;
                final baseName = attachment.originalFileName
                    .replaceFirst(RegExp(r'\.[^.]+$'), '')
                    .trim();
                final pngName =
                    '${attachment.order.toString().padLeft(2, '0')}_${baseName.isNotEmpty ? baseName : 'image'}.png';
                final newPath = await _attachments.saveBytesForArticle(
                  articleId: current.id,
                  fileName: pngName,
                  bytes: bytes,
                );
                final digest = await Sha256().hash(bytes);
                final hex = digest.bytes
                    .map((b) => b.toRadixString(16).padLeft(2, '0'))
                    .join();
                attachment = attachment.copyWith(
                  localPath: newPath,
                  mimeType: normalized.mimeType,
                  byteLength: bytes.length,
                  sha256: hex,
                );
                itemUpdated = true;
              }
            } on FormatException {
              // Preserve synthetic test stubs or let standard validation fail.
            }
          }
          if (itemUpdated) {
            attachmentsUpdated = true;
            final index = updatedAttachments.indexWhere(
              (item) => item.id == attachment.id,
            );
            if (index >= 0) {
              updatedAttachments[index] = attachment;
            }
          }
          uploads.add(
            ImageUnderstandingUpload(attachment: attachment, bytes: bytes),
          );
        }
        if (attachmentsUpdated) {
          current = current.copyWith(attachments: updatedAttachments);
          await _articles.saveProgress(current);
        }
        understanding = await gateway.understand(
          articleId: current.id,
          images: uploads,
          locale: _imageUnderstandingLocale(),
        );
        final suggestedTitle = understanding.suggestedTitle.trim();
        current = current.copyWith(
          title: current.title.trim().isEmpty && suggestedTitle.isNotEmpty
              ? suggestedTitle
              : current.title,
          imageUnderstanding: understanding,
        );
        // This write is the retry boundary. Later stages must reuse it.
        await _articles.saveProgress(current);
      } catch (error) {
        final failed = _fail(current, 'image_understanding', error);
        await _articles.saveProgress(failed);
        return failed;
      }
    }

    final markdown = understanding?.combinedMarkdown.trim() ?? '';
    if (markdown.isEmpty) {
      final failed = _fail(
        current,
        'image_understanding',
        'Image understanding returned no content',
      );
      await _articles.saveProgress(failed);
      return failed;
    }

    if (current.hasSourceLink ||
        current.attachments.any((file) => !file.isImage)) {
      return _processSources(current, imageText: markdown);
    }
    return processFile(
      current,
      markdown,
      fullText: current.isFullText,
      fullTextFormat: 'markdown',
      fullTextGeneration: current.isFullText
          ? MemoryGeneration(
              method: 'image_understanding',
              provider: understanding!.provider,
              model: understanding.model,
              promptVersion: understanding.promptVersion,
              generatedAt: understanding.generatedAt,
            )
          : null,
    );
  }

  /// Summarize the linked page, ordered images and documents together.
  /// User-authored text is never included. Missing files on another device
  /// must not cause a partial summary to replace the owner's complete one.
  Future<Article?> _processSources(Article article, {String? imageText}) async {
    var current = article;
    final inputs = <String>[];
    final importer = LocalFileImporter(attachments: _attachments);
    try {
      for (final file in article.attachments.where((f) => !f.isImage)) {
        if (!AttachmentStore.belongsToArticle(article.id, file.localPath) ||
            await _attachments.resolve(file.localPath) == null) {
          return null;
        }
        if (inputs.isEmpty) {
          current = current.copyWith(
            processingStatus: ProcessingStatus.processing,
            processingStage: ProcessingStage.content,
          );
          await _articles.saveProgress(current);
        }
        final text = await importer.reExtract(
          article.copyWith(
            localFilePath: file.localPath,
            localMimeType: file.mimeType,
          ),
        );
        if (text.trim().isEmpty) {
          throw const FormatException('No readable document text');
        }
        inputs.add(text);
      }
      if (imageText != null) inputs.insert(0, imageText);
      if (article.hasSourceLink) {
        current = current.copyWith(
          processingStatus: ProcessingStatus.processing,
        );
        current = await _stageMetadata(current);
        if (current.processingStatus != ProcessingStatus.failed) {
          current = await _stageContent(current);
        }
        if (current.processingStatus == ProcessingStatus.failed) {
          await _articles.saveProgress(current);
          return current;
        }
        _contentCache.remove(current.id);
        inputs.insert(0, current.originalText);
      }
      return processFile(current, inputs.join('\n\n---\n\n'));
    } catch (error) {
      final failed = _fail(current, 'content', error);
      await _articles.saveProgress(failed);
      return failed;
    }
  }

  /// Process a file-based article: skip metadata/content stages and inject
  /// [content] directly into the pipeline.
  ///
  /// When [fullText] is true, store the extracted body as the knowledge text
  /// without AI summarization (still runs tags/folder if AI is configured).
  Future<Article?> processFile(
    Article article,
    String content, {
    bool fullText = false,
    String? fullTextFormat,
    MemoryGeneration? fullTextGeneration,
  }) async {
    _settings = _getSettings();

    var current = article;

    if (!fullText && article.hasSummary && !article.regenerateMemory) {
      return _finishClassification(
        article,
        article.copyWith(processingStatus: ProcessingStatus.processing),
      );
    }
    if (fullText) {
      current = current.copyWith(
        processingStatus: ProcessingStatus.processing,
        processingStage: ProcessingStage.summary,
        summary: Article.clearValue,
        memory: MemoryDocument.fullText(
          body: content,
          format:
              fullTextFormat ??
              (article.localMimeType == 'text/markdown' ? 'markdown' : 'plain'),
          generation:
              fullTextGeneration ??
              MemoryGeneration(
                method: 'full_text',
                generatedAt: DateTime.now(),
              ),
        ),
        isFullText: true,
      );
      await _articles.saveProgress(current);
    } else {
      current = current.copyWith(
        processingStatus: ProcessingStatus.processing,
        processingStage: ProcessingStage.summary,
      );
      await _articles.saveProgress(current);

      // Inject the file content directly — bypass metadata and content stages.
      _contentCache[current.id] = content;

      // Stage 3: AI summary
      current = await _stageSummary(current);
      if (current.processingStatus == ProcessingStatus.failed) {
        await _articles.saveProgress(current);
        return current;
      }
    }

    return _finishClassification(article, current);
  }

  Future<Article> _finishClassification(
    Article started,
    Article current,
  ) async {
    if (current.memory?.generation?.promptVersion == 'pi-article-v1') {
      return _complete(started, current);
    }

    // Publish the legacy summary independently of the optional tasks.
    // Save generated tags before folder selection, using the same edit merge
    // as completion so retries never resurrect a removed user tag.
    final hasResult =
        current.hasSummary || current.memory?.kind == MemoryKind.fullText;
    final resumeFolder =
        current.processingStage == ProcessingStage.folderSuggestion &&
        hasResult &&
        !current.regenerateMemory;
    if (!resumeFolder) {
      if (hasResult) {
        final published = await _articles.saveProgress(
          current.copyWith(processingStage: ProcessingStage.tags),
          started: started,
        );
        if (published != null) {
          started = current = published;
        } else if (!current.url.startsWith('memora://chat/')) {
          return _complete(started, current);
        }
      }
      current = await _stageTags(current);
      if (current.processingStatus == ProcessingStatus.failed) {
        await _articles.saveProgress(current);
        return current;
      }
      if (hasResult && _folderCandidatesFor(current).isNotEmpty) {
        final tagged = await _articles.saveProgress(
          current.copyWith(processingStage: ProcessingStage.folderSuggestion),
          started: started,
        );
        if (tagged != null) {
          started = current = tagged;
        } else if (!current.url.startsWith('memora://chat/')) {
          return _complete(started, current);
        }
      }
    }
    current = await _stageAutoFile(current);
    if (current.processingStatus == ProcessingStatus.failed) {
      await _articles.saveProgress(current);
      return current;
    }
    return _complete(started, current);
  }

  Future<Article> _complete(Article started, Article current) async {
    final completed = current.copyWith(
      processingStatus: ProcessingStatus.completed,
      suggestedFolderId: Article.clearValue,
      processingStage: Article.clearValue,
      processingError: Article.clearValue,
      lastProcessedAt: DateTime.now(),
      hostedTaskGeneration: Article.clearValue,
    );
    _fetchedPageCache.remove(current.id);
    final saved = await _articles.saveProgress(completed, started: started);
    await _finalizeHostedGeneration(current.id, current.hostedTaskGeneration);
    // Chat drafts are processed before being added to the repository.
    if (saved == null) return completed;
    return saved;
  }

  // ── Stage implementations ──────────────────────────────────────────────

  Future<Article> _stageMetadata(Article article) async {
    await _notifyStage(article, ProcessingStage.metadata);
    try {
      final page = await _metadata.fetchPage(article.url);
      if (page == null) {
        if (isXiaohongshuUrl(article.url)) {
          return _fail(
            article,
            'metadata',
            'No readable Xiaohongshu post. Copy a fresh share link or import screenshots for app-only posts.',
          );
        }
        return _fail(article, 'metadata', 'Could not load original page');
      }

      _fetchedPageCache[article.id] = page;
      final meta = _metadata.fromFetchedPage(page);
      return article.copyWith(
        title:
            (!article.hasCustomTitle &&
                meta.title != null &&
                meta.title!.isNotEmpty)
            ? meta.title!
            : article.title,
        coverImageUrl: meta.imageUrl ?? article.coverImageUrl,
      );
    } catch (e) {
      return _fail(article, 'metadata', e);
    }
  }

  Future<Article> _stageContent(Article article) async {
    await _notifyStage(article, ProcessingStage.content);
    try {
      final page = _fetchedPageCache.remove(article.id);
      final content = page == null
          ? null
          : await _extractor.extractFromFetchedPage(page);

      if (content == null || content.isEmpty) {
        return _fail(article, 'content', 'Could not extract page content');
      }
      _contentCache[article.id] = content;
      return article.copyWith(originalText: content);
    } catch (e) {
      return _fail(article, 'content', e);
    }
  }

  Future<Article> _stageSummary(Article article) async {
    article = article.copyWith(processingStage: ProcessingStage.summary);
    final live = await _notifyStage(article, ProcessingStage.summary);
    final settings = _settings;
    final ai = _aiGateway;
    if (settings == null || ai == null || !ai.isConfigured) {
      _contentCache.remove(article.id);
      return _fail(article, 'summary', 'AI not configured');
    }

    final taskLanguage = hostedTaskSummaryLanguageForIndex(
      settings.languageIndex,
    );

    try {
      final cachedContent = _contentCache.remove(article.id);
      if (cachedContent == null || cachedContent.isEmpty) {
        return _fail(
          article,
          'summary',
          'Could not extract page content for summarization',
        );
      }

      final operation = await _hostedOperation(
        article: article,
        stage: 'summary',
        model: ai.model,
        language: taskLanguage.wireName,
      );
      final folders = _folderCandidatesFor(live ?? article);
      final result = await ai.summarizeWithTitleTask(
        article.title,
        cachedContent,
        language: taskLanguage,
        detailed: settings.summaryVerbosityIndex == 1,
        existingTags: article.tags,
        folders: folders,
        operationKey: operation.key,
        operation: operation.context,
      );

      if (result.memory == null ||
          result.memory!.toRetrievalText().trim().isEmpty) {
        return _fail(
          article,
          'summary',
          ai.lastError ?? 'AI returned empty summary',
        );
      }

      // Update title if AI provided a meaningful one (not just the domain).
      String? newTitle;
      if (result.title != null && result.title!.isNotEmpty) {
        final looksLikeDomain =
            result.title!.contains('.') && !result.title!.contains(' ');
        if (!looksLikeDomain) {
          newTitle = result.title;
        }
      }

      final generatedMemory = result.memory!.withGeneration(
        MemoryGeneration(
          method: 'llm',
          provider: 'memora-hosted',
          model: ai.model,
          promptVersion: result.includesClassification
              ? 'pi-article-v1'
              : 'pi-summary-v1',
          generatedAt: DateTime.now(),
        ),
      );
      final summarized = article.copyWith(
        title: article.hasCustomTitle
            ? article.title
            : newTitle ?? article.title,
        tags: {...article.tags, ...result.tags}.toList(),
        suggestedFolderId: Article.clearValue,
        summary: Article.clearValue,
        memory: generatedMemory,
        isFullText: false,
      );
      return result.includesClassification
          ? _autoFile(summarized, result.suggestedFolderId, folders)
          : summarized;
    } catch (e) {
      return _fail(article, 'summary', e);
    }
  }

  Future<Article> _stageTags(Article article) async {
    article = article.copyWith(processingStage: ProcessingStage.tags);
    final live =
        article.hasSummary || article.memory?.kind == MemoryKind.fullText
        ? article
        : await _notifyStage(article, ProcessingStage.tags);
    if (live == null && !article.url.startsWith('memora://chat/')) {
      return article;
    }
    final settings = _settings;
    final ai = _aiGateway;
    if (settings == null || ai == null || !ai.isConfigured) {
      return article;
    }

    try {
      final summary = article.retrievalText;
      if (summary.isEmpty) return article;

      final tags = await _generateTags(article, _truncateForAi(summary));
      if (tags.isNotEmpty) {
        final existing = Set<String>.from(article.tags);
        final merged = [...article.tags];
        for (final tag in tags) {
          if (existing.add(tag)) merged.add(tag);
        }
        article = article.copyWith(tags: merged);
      }
      return article;
    } catch (e) {
      if (e is HostedTaskRunException) {
        return _fail(article, 'tags', e);
      }
      developer.log('tag generation failed: $e', name: 'memora.pipeline');
      return article;
    }
  }

  Future<List<String>> _generateTags(Article article, String summary) async {
    final ai = _aiGateway!;
    final settings = _settings!;
    final language = hostedTaskSummaryLanguageForIndex(settings.languageIndex);
    final operation = await _hostedOperation(
      article: article,
      stage: 'tags',
      model: ai.model,
      language: language.wireName,
    );
    return ai.generateTagsTask(
      title: article.title,
      summary: summary,
      content: '',
      existingTags: article.tags,
      language: language,
      operationKey: operation.key,
      operation: operation.context,
    );
  }

  List<HostedTaskFolderCandidate> _folderCandidatesFor(Article article) {
    if (article.folderId != null) return const [];
    return _getFolders()
        .where((f) => f.id.trim().isNotEmpty && f.name.trim().isNotEmpty)
        .map((f) => HostedTaskFolderCandidate(id: f.id, name: f.name))
        .toList(growable: false);
  }

  /// Both hosted paths can choose an existing folder. Check the request
  /// snapshot and the live library, since a folder can disappear in flight.
  Article _autoFile(
    Article article,
    String? id,
    List<HostedTaskFolderCandidate> offered,
  ) {
    if (article.folderId != null || id == null) return article;
    final candidate = offered.where((f) => f.id == id).firstOrNull;
    if (candidate == null ||
        !_getFolders().any((f) => f.id == id && f.name == candidate.name)) {
      return article;
    }
    return article.copyWith(folderId: id);
  }

  Future<Article> _stageAutoFile(Article article) async {
    final candidates = _folderCandidatesFor(article);
    if (candidates.isEmpty) return article;
    article = article.copyWith(
      processingStage: ProcessingStage.folderSuggestion,
    );
    final live = await _notifyStage(article, ProcessingStage.folderSuggestion);
    if (live != null && live.folderId != null) return live;
    if (live == null && !article.url.startsWith('memora://chat/')) {
      return article;
    }
    final settings = _settings;
    final ai = _aiGateway;
    if (settings == null || ai == null || !ai.isConfigured) {
      developer.log(
        'folder suggestion: skipped (AI not configured)',
        name: 'memora.pipeline',
      );
      return article;
    }

    try {
      final language = hostedTaskSummaryLanguageForIndex(
        settings.languageIndex,
      );
      final operation = await _hostedOperation(
        article: article,
        stage: 'folder',
        model: ai.model,
        language: language.wireName,
      );
      final selectedId = await ai.suggestFolderTask(
        title: article.title,
        summary: _truncateForAi(article.retrievalText),
        tags: article.tags,
        folders: candidates,
        language: language,
        operationKey: operation.key,
        operation: operation.context,
      );
      return _autoFile(article, selectedId, candidates);
    } catch (e) {
      if (e is HostedTaskRunException && e.retryable) {
        return _fail(article, 'folder', e);
      }
      developer.log('folder suggestion failed: $e', name: 'memora.pipeline');
      return article;
    }
  }

  // ── Helpers ────────────────────────────────────────────────────────────

  String _truncateForAi(String text) {
    if (text.length <= _aiContextMaxChars) return text;
    return text.substring(0, _aiContextMaxChars);
  }

  Future<({String key, HostedTaskOperationContext context})> _hostedOperation({
    required Article article,
    required String stage,
    required String model,
    required String language,
  }) async {
    var generation = article.hostedTaskGeneration?.trim();
    if (generation == null || generation.isEmpty) {
      generation = const Uuid().v4();
      article.hostedTaskGeneration = generation;
      // This write is the logical task boundary. It must commit before a POST
      // so process-death recovery derives the same operation key.
      await _articles.saveProgress(article);
    }
    final key = await buildHostedTaskOperationKey(
      articleId: article.id,
      stage: stage,
      generation: generation,
      model: model,
      language: language,
    );
    return (
      key: key,
      context: HostedTaskOperationContext(
        articleId: article.id,
        generation: generation,
        stage: stage,
      ),
    );
  }

  Future<void> _finalizeHostedGeneration(
    String articleId,
    String? generation,
  ) async {
    final ai = _aiGateway;
    if (ai == null || generation == null) return;
    try {
      // Article generation was already cleared and persisted. A cleanup
      // failure can leave only harmless orphan metadata, never a duplicate run.
      await ai.finalizeTaskGeneration(
        articleId: articleId,
        generation: generation,
      );
    } catch (error) {
      developer.log(
        'hosted task generation cleanup failed: $error',
        name: 'memora.pipeline',
      );
    }
  }

  Future<Article?> _notifyStage(Article article, ProcessingStage stage) {
    return _articles.saveProgress(article.copyWith(processingStage: stage));
  }

  Article _fail(Article article, String stage, Object error) {
    final detail = switch (error) {
      HostedTaskRunException() => '${error.code}: ${error.message}',
      ImageUnderstandingException() => '${error.code}: ${error.message}',
      _ => '$error',
    };
    final msg = '$stage: $detail';
    developer.log('pipeline failed: $msg', name: 'memora.pipeline');
    AppLog.error('pipeline', 'article ${article.id} failed at $msg');
    // Drop any cached content for this article — we won't get to use it.
    _fetchedPageCache.remove(article.id);
    _contentCache.remove(article.id);
    return article.copyWith(
      processingStatus: ProcessingStatus.failed,
      processingStage: switch (stage) {
        'metadata' => ProcessingStage.metadata,
        'content' => ProcessingStage.content,
        'summary' => ProcessingStage.summary,
        'tags' => ProcessingStage.tags,
        'folder' => ProcessingStage.folderSuggestion,
        'image_understanding' => ProcessingStage.imageUnderstanding,
        _ => article.processingStage,
      },
      processingError: msg,
      lastProcessedAt: DateTime.now(),
    );
  }

  String _imageUnderstandingLocale() {
    return _settings?.languageIndex == 2 ? 'en-US' : 'zh-CN';
  }

  void dispose() {
    _fetchedPageCache.clear();
    _contentCache.clear();
    _metadata.dispose();
    _extractor.dispose();
  }
}
