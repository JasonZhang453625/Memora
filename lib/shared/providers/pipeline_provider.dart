import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../data/services/backup_service.dart';
import '../../data/services/chat_attachment_pipeline.dart';
import '../../data/services/content_extractor.dart';
import '../../data/services/hosted_ai_capabilities.dart';
import '../../data/services/image_understanding_service.dart';
import '../../data/services/metadata_service.dart';
import '../../data/services/processing_queue.dart';
import '../../data/services/processing_pipeline.dart';
import 'article_providers.dart';
import 'attachment_providers.dart';
import 'filter_providers.dart';
import 'folder_providers.dart';
import 'ai_providers.dart';
import 'page_loader_provider.dart';
import 'settings_providers.dart';
import 'auth_provider.dart';

final imageUnderstandingServiceProvider = Provider<ImageUnderstandingGateway?>((
  ref,
) {
  final settings = ref.watch(settingsProvider).valueOrNull;
  if (settings == null || !ref.watch(hostedAiEnabledProvider)) return null;
  final capabilities = ref.watch(hostedAiCapabilitiesProvider).valueOrNull;
  final model = resolveHostedVisionModel(
    capabilities,
    settings.hostedVisionModel,
  );
  if (model == null) return null;
  final service = ImageUnderstandingService(
    getSession: () => ref.read(currentSessionProvider),
    refreshSession: () => ref.read(authControllerProvider.notifier).refresh(),
    provider: imageProviderForModel(model),
    model: model,
  );
  ref.onDispose(service.dispose);
  return service;
});

final chatAttachmentPipelineProvider = Provider<ChatAttachmentPipeline>((ref) {
  return ChatAttachmentPipeline(store: ref.watch(attachmentStoreProvider));
});

final processingPipelineProvider = Provider<ProcessingPipeline>((ref) {
  final articles = ref.watch(articlesProvider.notifier);
  final embedding = ref.watch(embeddingServiceProvider);
  final index = ref.watch(indexServiceProvider);
  final aiGateway = ref.watch(summaryAiGatewayProvider);
  final imageUnderstanding = ref.watch(imageUnderstandingServiceProvider);

  final pageLoader = ref.read(pageLoaderProvider);

  var disposed = false;
  final pipeline = ProcessingPipeline(
    articles: articles,
    getSettings: () => disposed ? null : ref.read(settingsProvider).valueOrNull,
    getFolders: () =>
        disposed ? const [] : ref.read(foldersProvider).valueOrNull ?? const [],
    metadata: MetadataService(loader: pageLoader, ownsLoader: false),
    extractor: ContentExtractor(loader: pageLoader, ownsLoader: false),
    embedding: embedding,
    index: index,
    aiGateway: aiGateway,
    imageUnderstanding: imageUnderstanding,
  );
  ref.onDispose(() {
    disposed = true;
    pipeline.dispose();
  });
  return pipeline;
});

/// A synced note can arrive without its local-only files. This is device
/// state, so do not overwrite or sync the original device's processing stage.
final missingSourceFilesProvider = StateProvider<Set<String>>(
  (ref) => const {},
);

/// Application-scoped worker for durable article processing.
///
/// Pending and in-progress records are discovered whenever articles or AI
/// settings load. The queue serializes work and uses the persisted state to
/// resume automatically after an app restart.
final processingQueueProvider = Provider<ProcessingQueue>((ref) {
  var disposed = false;
  late final ProcessingQueue queue;
  ref.onDispose(() {
    disposed = true;
    queue.dispose();
  });
  queue = ProcessingQueue(
    getArticles: () => disposed
        ? const []
        : ref.read(articlesProvider).valueOrNull ?? const [],
    save: (article) async {
      if (!disposed) {
        await ref.read(articlesProvider.notifier).saveQueueState(article);
      }
    },
    process: (article) async {
      // A cold start can resume the queue before the local folders box opens.
      // An unloaded list must not turn into a request with no candidates.
      if (article.folderId == null && ref.read(foldersProvider).isLoading) {
        // Folder classification is optional. A failed folder read must not
        // prevent a summary from being created.
        try {
          await ref.read(foldersProvider.notifier).initialLoad;
        } catch (_) {
          // An unavailable list supplies no candidates.
        }
        if (disposed) return null;
      }
      final result = await ref.read(processingPipelineProvider).resume(article);
      if (!disposed && article.isLocalAttachment) {
        final missing = ref.read(missingSourceFilesProvider.notifier);
        if (result == null && !missing.state.contains(article.id)) {
          missing.state = {...missing.state, article.id};
        } else if (result != null && missing.state.contains(article.id)) {
          missing.state = {...missing.state}..remove(article.id);
        }
      }
      return result;
    },
    prepareRetry: (article) =>
        ref.read(processingPipelineProvider).prepareRetry(article),
    maxAutoRetries: ProcessingQueue.defaultMaxAutoRetries,
    canAutoRetry: isRetryableProcessingFailure,
    canProcess: (article) {
      if (article.isLocalImage) {
        if (ref.read(imageUnderstandingServiceProvider) == null &&
            article.imageUnderstanding == null) {
          return false;
        }
        if (article.isFullText) return true;
      } else if (article.isFullText) {
        return true;
      }
      return ref.read(summaryAiGatewayProvider) != null;
    },
  );

  ref.listen(articlesProvider, (_, next) {
    if (next.valueOrNull != null) queue.resume();
  }, fireImmediately: true);
  ref.listen(settingsProvider, (_, next) {
    if (next.valueOrNull != null) queue.resume();
  }, fireImmediately: true);
  ref.listen(authControllerProvider, (_, next) {
    if (next.valueOrNull != null) queue.resume();
  }, fireImmediately: true);
  return queue;
});

final backupServiceProvider = Provider<BackupService>((ref) {
  return BackupService(
    getAllArticles: () {
      final repo = ref.read(articleRepositoryProvider).requireValue;
      return repo.getAll();
    },
    importArticles: (articles) async {
      return ref.read(articlesProvider.notifier).importAll(articles.cast());
    },
    getFilterGroups: () => ref.read(filterGroupsProvider).valueOrNull ?? [],
    importFilterGroups: (groups) async {
      return ref.read(filterGroupsProvider.notifier).importAll(groups.cast());
    },
    addFolder: (folder) async {
      await ref.read(foldersProvider.notifier).add(folder as dynamic);
    },
    replaceSettings: (settings) async {
      await ref
          .read(settingsProvider.notifier)
          .replaceWith(settings as dynamic);
    },
    getFolders: () => ref.read(foldersProvider).valueOrNull ?? [],
    getSettings: () => ref.read(settingsProvider).valueOrNull,
  );
});
