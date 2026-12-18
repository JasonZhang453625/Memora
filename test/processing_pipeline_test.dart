import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:memora/data/models/folder.dart';
import 'package:memora/data/models/article_attachment.dart';
import 'package:memora/data/models/image_understanding_document.dart';
import 'package:memora/data/models/memory_document.dart';
import 'package:memora/data/models/passage.dart';
import 'package:memora/data/models/settings.dart';
import 'package:memora/data/models/source_platform.dart';
import 'package:memora/data/repositories/article_repository.dart';
import 'package:memora/data/services/auth_service.dart';
import 'package:memora/data/services/content_extractor.dart';
import 'package:memora/data/services/attachment_store.dart';
import 'package:memora/data/services/image_understanding_service.dart';
import 'package:memora/data/services/hosted_ai_service.dart';
import 'package:memora/data/services/hosted_task_run_service.dart';
import 'package:memora/data/services/hosted_task_run_store.dart';
import 'package:memora/data/services/http_client.dart';
import 'package:memora/data/services/metadata_service.dart';
import 'package:memora/data/services/processing_pipeline.dart';
import 'package:memora/shared/providers/passage_providers.dart';

/// Helper to create an [AppHttpClient] backed by a [MockClient].
AppHttpClient mockHttp(Future<http.Response> Function(http.Request) handler) {
  return AppHttpClient(client: MockClient(handler));
}

/// Phase 1.4 service tests for [ProcessingPipeline].
///
/// Covers per-stage success/failure outcomes without hitting the network or
/// real Hive. Writes go through [ArticlesNotifier] backed by an in-memory
/// repository wired in via [ProviderContainer] overrides.
///
/// The AI summary success path requires HTTP-level stubbing of chat
/// completions and is intentionally out of scope here. The failure branch
/// ("AI not configured") is the deterministic, user-visible one and is
/// what these tests lock down.
void main() {
  late _InMemoryArticleRepository repo;
  late ProviderContainer container;

  setUp(() {
    repo = _InMemoryArticleRepository();
    container = ProviderContainer(
      overrides: [
        hiveInitProvider.overrideWith((ref) async {}),
        articleRepositoryProvider.overrideWith((ref) async => repo),
      ],
    );
  });

  tearDown(() => container.dispose());

  Article seedArticle({String id = 'p1'}) => Article(
    id: id,
    url: 'https://example.com/post',
    title: 'placeholder',
    source: SourcePlatform.web,
    createdAt: DateTime.utc(2026),
    processingStatus: ProcessingStatus.pending,
  );

  Future<ArticlesNotifier> seedAndGetNotifier(Article seed) async {
    await repo.add(seed);
    final notifier = container.read(articlesProvider.notifier);
    await container.read(articleRepositoryProvider.future);
    return notifier;
  }

  http.Response htmlResponse(String body) =>
      http.Response(body, 200, headers: {'content-type': 'text/html'});

  group('Stage 1: metadata', () {
    test('success applies og:title and og:image to the article', () async {
      const html =
          '<html><head>'
          '<meta property="og:title" content="Real Title" />'
          '<meta property="og:image" content="https://cdn.example.com/c.png" />'
          '</head></html>';
      final notifier = await seedAndGetNotifier(seedArticle());
      final pipeline = ProcessingPipeline(
        articles: notifier,
        getSettings: () => null,
        getFolders: () => const <Folder>[],
        metadata: MetadataService(
          http: mockHttp((_) async => htmlResponse(html)),
        ),
        extractor: ContentExtractor(
          http: mockHttp(
            (_) async => htmlResponse('<html><body><p>body</p></body></html>'),
          ),
        ),
      );

      final result = await pipeline.process(seedArticle());
      expect(result, isNotNull);
      expect(result!.title, 'Real Title');
      expect(result.coverImageUrl, 'https://cdn.example.com/c.png');
    });

    test('network failure is reported at the metadata stage', () async {
      final notifier = await seedAndGetNotifier(seedArticle());
      final pipeline = ProcessingPipeline(
        articles: notifier,
        getSettings: () => null,
        getFolders: () => const <Folder>[],
        metadata: MetadataService(
          http: mockHttp((_) async => throw Exception('dns failure')),
        ),
        extractor: ContentExtractor(
          http: mockHttp((_) async => http.Response('boom', 500)),
        ),
      );

      final result = await pipeline.process(seedArticle());
      expect(result, isNotNull);
      expect(result!.title, 'placeholder');
      expect(result.processingStatus, ProcessingStatus.failed);
      expect(result.processingError, startsWith('metadata:'));
    });
  });

  group('Stage 2: content extraction', () {
    test('Rednote saves just the target text and cover, keeping private notes', () async {
      final seed = seedArticle().copyWith(
        url: 'http://xhslink.com/o/Share',
        source: SourcePlatform.xiaohongshu,
        notes: '我的备注',
      );
      var calls = 0;
      final pipeline = ProcessingPipeline(
        articles: await seedAndGetNotifier(seed),
        getSettings: () => AppSettings(),
        getFolders: () => const <Folder>[],
        metadata: MetadataService(http: mockHttp((_) async {
          calls++;
          return http.Response.bytes(utf8.encode('''
            <title>小红书</title>
            <script>window.__INITIAL_STATE__={"noteData":{"data":{
              "noteData":{"title":"山路","desc":"向北走 #旅行[话题]#",
                "imageList":[{"url":"http://img.xhscdn.com/1.jpg"}]},
              "commentData":{"comments":[{"desc":"路人的评论"}]}
            }}}</script>'''), 200, headers: {'content-type':'text/html'});
        })),
      );
      addTearDown(pipeline.dispose);
      final result = await pipeline.processFullText(seed);
      expect(calls, 1);
      expect(result?.processingStatus, ProcessingStatus.completed);
      final saved = repo.getById(seed.id)!;
      expect(saved.title, '山路');
      expect(saved.coverImageUrl, 'https://img.xhscdn.com/1.jpg');
      expect(saved.originalText, '山路\n\n向北走 #旅行');
      expect(saved.notes, '我的备注');
    });

    test('HTTP non-200 marks the article failed at content stage', () async {
      final notifier = await seedAndGetNotifier(seedArticle());
      final pipeline = ProcessingPipeline(
        articles: notifier,
        getSettings: () => null,
        getFolders: () => const <Folder>[],
        metadata: MetadataService(
          http: mockHttp(
            (_) async =>
                htmlResponse('<html><head><title>X</title></head></html>'),
          ),
        ),
        extractor: ContentExtractor(
          http: mockHttp((_) async => http.Response('nope', 500)),
        ),
      );

      final result = await pipeline.process(seedArticle());
      expect(result, isNotNull);
      expect(result!.processingStatus, ProcessingStatus.failed);
      expect(result.processingError, startsWith('content:'));
      expect(result.lastProcessedAt, isNotNull);
    });

    test('empty body marks the article failed at content stage', () async {
      final notifier = await seedAndGetNotifier(seedArticle());
      final pipeline = ProcessingPipeline(
        articles: notifier,
        getSettings: () => null,
        getFolders: () => const <Folder>[],
        metadata: MetadataService(
          http: mockHttp(
            (_) async =>
                htmlResponse('<html><head><title>X</title></head></html>'),
          ),
        ),
        extractor: ContentExtractor(
          http: mockHttp(
            (_) async => htmlResponse('<html><body></body></html>'),
          ),
        ),
      );

      final result = await pipeline.process(seedArticle());
      expect(result, isNotNull);
      expect(result!.processingStatus, ProcessingStatus.failed);
      expect(result.processingError, contains('content:'));
    });
  });

  group('Stage 3: AI summary', () {
    test('failure when AI is not configured (no hosted gateway)', () async {
      final notifier = await seedAndGetNotifier(seedArticle());
      final pipeline = ProcessingPipeline(
        articles: notifier,
        getSettings: () => AppSettings(),
        getFolders: () => const <Folder>[],
        metadata: MetadataService(
          http: mockHttp(
            (_) async => htmlResponse(
              '<html><head><title>X</title></head>'
              '<body><article>$_longArticleText</article></body></html>',
            ),
          ),
        ),
        extractor: ContentExtractor(
          http: mockHttp((_) async => htmlResponse(_longArticleHtml)),
        ),
      );

      final result = await pipeline.process(seedArticle());
      expect(result, isNotNull);
      expect(result!.processingStatus, ProcessingStatus.failed);
      expect(result.processingError, startsWith('summary:'));
      expect(result.processingError, contains('not configured'));
    });

    test('hosted summary persists every structured v4 final field', () async {
      final seed = seedArticle(
        id: 'hosted-summary',
      ).copyWith(tags: ['Keep me'], suggestedFolderId: 'stale-folder');
      final notifier = await seedAndGetNotifier(seed);
      final tasks = _PipelineTaskGateway();
      final hosted = HostedAiService(
        getSession: () => null,
        refreshSession: () async => null,
        model: 'mimo-v2.5-pro',
        purpose: HostedAiPurpose.summary,
        taskGateway: tasks,
      );
      final pipeline = ProcessingPipeline(
        articles: notifier,
        getSettings: () => AppSettings(languageIndex: 2),
        getFolders: () => const <Folder>[],
        aiGateway: hosted,
      );

      final first = await pipeline.processFile(seed, 'Stable article body.');

      expect(first?.title, 'Generated title');
      expect(first?.memory?.overview, 'Structured overview');
      expect(first?.memory?.keyPoints, hasLength(1));
      expect(first?.memory?.keyPoints.single.topic, 'Runtime');
      expect(first?.memory?.keyPoints.single.content, 'Pi runs the task.');
      expect(first?.memory?.conclusion, 'Structured conclusion');
      expect(first?.tags, ['Keep me', 'Pi']);
      expect(first?.suggestedFolderId, isNull);
      expect(first?.hostedTaskGeneration, isNull);
      expect(first?.memory?.generation?.promptVersion, 'pi-summary-v1');
      expect(tasks.calls.map((call) => call.profile), [
        HostedTaskProfile.summaryFinal,
        HostedTaskProfile.memoryTags,
      ]);
      expect(
        tasks.calls.where(
          (call) => call.profile == HostedTaskProfile.memoryTags,
        ),
        hasLength(1),
      );
      expect(
        tasks.calls.take(2).map((call) => call.operation?.generation).toSet(),
        hasLength(1),
      );
      expect(tasks.calls.take(2).map((call) => call.operation?.stage), [
        'summary.final',
        'memory.tags',
      ]);

      final replay = await pipeline.processFile(seed, 'Stable article body.');

      expect(replay?.memory?.keyPoints, hasLength(1));
      expect(tasks.calls.map((call) => call.profile), [
        HostedTaskProfile.summaryFinal,
        HostedTaskProfile.memoryTags,
        HostedTaskProfile.summaryFinal,
        HostedTaskProfile.memoryTags,
      ]);
      expect(
        tasks.calls.where(
          (call) => call.profile == HostedTaskProfile.memoryTags,
        ),
        hasLength(2),
      );
      for (var index = 0; index < 2; index++) {
        expect(
          tasks.calls[index].idempotencyKey,
          isNot(tasks.calls[index + 2].idempotencyKey),
        );
      }
      expect(
        tasks.calls.first.operation?.generation,
        isNot(tasks.calls[2].operation?.generation),
      );
    });
  });

  group('Retry semantics', () {
    test('retry bumps retryCount and re-runs from scratch', () async {
      final notifier = await seedAndGetNotifier(seedArticle());
      final pipeline = ProcessingPipeline(
        articles: notifier,
        getSettings: () => null,
        getFolders: () => const <Folder>[],
        metadata: MetadataService(
          http: mockHttp(
            (_) async =>
                htmlResponse('<html><head><title>X</title></head></html>'),
          ),
        ),
        extractor: ContentExtractor(
          http: mockHttp((_) async => http.Response('nope', 500)),
        ),
      );

      final failed = await pipeline.process(seedArticle());
      expect(failed!.processingStatus, ProcessingStatus.failed);
      expect(failed.retryCount, 0);

      final retried = await pipeline.retry(failed);
      expect(retried, isNotNull);
      expect(retried!.retryCount, 1);
      expect(retried.processingStatus, ProcessingStatus.failed);
      expect(retried.processingError, startsWith('content:'));
    });

    test(
      'rotating a dead hosted generation deletes its old side metadata',
      () async {
        final failed = seedArticle().copyWith(
          processingStatus: ProcessingStatus.failed,
          processingError: 'summary: invalid task result',
          hostedTaskGeneration: 'dead-generation',
        );
        final notifier = await seedAndGetNotifier(failed);
        final store = _RotationTrackingTaskRunStore();
        final tasks = HostedTaskRunService(
          getSession: _pipelineAuthSession,
          refreshSession: () async => null,
          model: 'mimo-v2.5-pro',
          maxBodyBytes: 1024 * 1024,
          runStore: store,
        );
        final hosted = HostedAiService(
          getSession: _pipelineAuthSession,
          refreshSession: () async => null,
          model: 'mimo-v2.5-pro',
          purpose: HostedAiPurpose.summary,
          taskGateway: tasks,
        );
        final pipeline = ProcessingPipeline(
          articles: notifier,
          getSettings: () => AppSettings(languageIndex: 2),
          getFolders: () => const <Folder>[],
          aiGateway: hosted,
          metadata: MetadataService(
            http: mockHttp(
              (_) async => htmlResponse('<html><title>X</title></html>'),
            ),
          ),
          extractor: ContentExtractor(
            http: mockHttp((_) async => http.Response('unavailable', 500)),
          ),
        );

        final result = await pipeline.retry(failed);

        expect(store.finalized, ['p1::dead-generation']);
        expect(result?.hostedTaskGeneration, isNot('dead-generation'));
      },
    );
  });

  group('Durable resume semantics', () {
    ProcessingPipeline configured(
      ArticlesNotifier notifier,
      _PipelineTaskGateway tasks, {
      bool combined = false,
      int verbosity = 0,
      List<Folder>? folders,
    }) => ProcessingPipeline(
      articles: notifier,
      getSettings: () => AppSettings(summaryVerbosityIndex: verbosity),
      getFolders: () => folders ?? [Folder(id: 'folder-ai', name: 'AI')],
      metadata: MetadataService(
        http: mockHttp((_) async => htmlResponse(_longArticleHtml)),
      ),
      aiGateway: HostedAiService(
        getSession: () => null,
        refreshSession: () async => null,
        model: 'test',
        purpose: HostedAiPurpose.summary,
        taskGateway: tasks,
        supportsArticleSummary: combined,
      ),
    );

    for (final combined in [true, false]) {
      final path = combined ? 'combined task' : 'separate folder task';
      test('$path never overrides an existing choice', () async {
        final a = seedArticle().copyWith(folderId: 'chosen');
        final notifier = await seedAndGetNotifier(a);
        final tasks = _PipelineTaskGateway();
        final p = configured(notifier, tasks, combined: combined);
        final result = await p.processFile(a, 'Source');
        expect(result!.folderId, 'chosen');
        expect(result.suggestedFolderId, isNull);
        expect(result.hasSummary, isTrue);
        if (combined) {
          expect(tasks.calls.single.input['folders'], isEmpty);
        } else {
          expect(
            tasks.calls.map((c) => c.profile),
            isNot(contains(HostedTaskProfile.memoryFolder)),
          );
        }
      });

      test('$path respects a move while the classifier is running', () async {
        final a = seedArticle();
        final notifier = await seedAndGetNotifier(a);
        final tasks = _PipelineTaskGateway(
          beforeFolderResult: () async {
            final live = repo.getById(a.id)!;
            await notifier.updateDetails(
              live,
              live.copyWith(folderId: 'chosen'),
            );
          },
        );
        final p = configured(notifier, tasks, combined: combined);
        final result = await p.processFile(a, 'Source');
        expect(result!.folderId, 'chosen');
        expect(repo.getById(a.id)!.folderId, 'chosen');
        expect(result.suggestedFolderId, isNull);
        expect(result.hasSummary, isTrue);
      });

      test(
        '$path discards a deleted target without losing the summary',
        () async {
          final a = seedArticle().copyWith(suggestedFolderId: 'old');
          final notifier = await seedAndGetNotifier(a);
          final folders = [Folder(id: 'folder-ai', name: 'AI')];
          final tasks = _PipelineTaskGateway(
            beforeFolderResult: () async {
              folders.clear();
            },
          );
          final p = configured(
            notifier,
            tasks,
            combined: combined,
            folders: folders,
          );
          final result = await p.processFile(a, 'Source');
          expect(folders, isEmpty);
          expect(result!.processingStatus, ProcessingStatus.completed);
          expect(result.folderId, isNull);
          expect(result.suggestedFolderId, isNull);
          expect(result.hasSummary, isTrue);
        },
      );

      for (final match in [null, 'unsolicited']) {
        test(
          '$path leaves a missing or unknown match ($match) unfiled',
          () async {
            final a = seedArticle().copyWith(suggestedFolderId: 'folder-ai');
            final notifier = await seedAndGetNotifier(a);
            final tasks = _PipelineTaskGateway(folderId: match);
            final p = configured(notifier, tasks, combined: combined);
            final result = await p.processFile(a, 'Source');
            expect(result!.processingStatus, ProcessingStatus.completed);
            expect(result.folderId, isNull);
            expect(result.suggestedFolderId, isNull);
            expect(result.hasSummary, isTrue);
          },
        );
      }
    }

    test(
      'full text folder retry preserves tags and does not fetch the source',
      () async {
        final seed = seedArticle();
        final notifier = await seedAndGetNotifier(seed);
        final tasks = _PipelineTaskGateway(
          failureProfile: HostedTaskProfile.memoryFolder,
        );
        await configured(
          notifier,
          tasks,
        ).processFile(seed, 'original text', fullText: true);
        final saved = repo.getById(seed.id)!;
        expect(saved.tags, ['Pi']);
        expect(saved.processingStage, ProcessingStage.folderSuggestion);
        final next = _PipelineTaskGateway();
        final result = await configured(notifier, next).retry(saved);
        expect(result!.memory?.body, 'original text');
        expect(result.folderId, 'folder-ai');
        expect(next.calls.single.profile, HostedTaskProfile.memoryFolder);
      },
    );

    for (final length in [6853, 24001]) {
      test('one durable request for a source of $length characters', () async {
        final a = seedArticle().copyWith(
          tags: ['manual'],
          notes: 'private',
          hasCustomTitle: true,
        );
        final notifier = await seedAndGetNotifier(a);
        final gateway = _PipelineTaskGateway();
        final pipeline = configured(
          notifier,
          gateway,
          combined: true,
          verbosity: length == 6853 ? 0 : 1,
        );
        final result = await pipeline.processFile(a, '文' * length);
        expect(result!.processingStatus, ProcessingStatus.completed);
        expect(result.title, a.title);
        expect(result.tags, ['manual', 'Pi']);
        expect(result.folderId, 'folder-ai');
        expect(repo.getById(a.id)!.folderId, 'folder-ai');
        expect(result.suggestedFolderId, isNull);
        expect(result.hasPublishedMemory, isTrue);
        expect(container.read(summaryReadyProvider)?.articleId, a.id);
        final request = gateway.calls.single;
        expect(request.profile, HostedTaskProfile.summaryArticle);
        expect(request.input['style'], length == 6853 ? 'brief' : 'detailed');
        expect(request.input['content'], '文' * length);
        expect(request.input['existingTags'], ['manual']);
        expect(jsonEncode(request.input), isNot(contains('private')));
      });
    }

    test(
      'web failure keeps the correct stage and provider error code',
      () async {
        final a = seedArticle();
        final notifier = await seedAndGetNotifier(a);
        final tasks = _PipelineTaskGateway(
          failureProfile: HostedTaskProfile.summaryArticle,
        );
        await configured(notifier, tasks, combined: true).process(a);
        final failed = repo.getById(a.id)!;
        expect(failed.processingStage, ProcessingStage.summary);
        expect(
          failed.processingError,
          startsWith('summary: task_observation_timeout:'),
        );
      },
    );

    for (final stage in [
      HostedTaskProfile.memoryTags,
      HostedTaskProfile.memoryFolder,
    ]) {
      test(
        'retry of $stage preserves published summary and completed stages',
        () async {
          final a = seedArticle().copyWith(
            url: '',
            source: SourcePlatform.local,
            originalText: 'stored source',
          );
          final notifier = await seedAndGetNotifier(a);
          final tasks = _PipelineTaskGateway(
            failureProfile: stage,
            failureRetryable: stage == HostedTaskProfile.memoryFolder,
          );
          await configured(notifier, tasks).resume(a);
          final failed = repo.getById(a.id)!;
          expect(failed.processingStatus, ProcessingStatus.failed);
          expect(failed.hasPublishedMemory, isTrue);
          expect(
            failed.processingStage,
            stage == HostedTaskProfile.memoryFolder
                ? ProcessingStage.folderSuggestion
                : ProcessingStage.tags,
          );
          final tags = tasks.calls.firstWhere(
            (c) => c.profile == HostedTaskProfile.memoryTags,
          );
          expect(tags.input.containsKey('content'), isFalse);
          final retry = _PipelineTaskGateway();
          final done = await configured(notifier, retry).retry(failed);
          expect(done!.processingStatus, ProcessingStatus.completed);
          expect(done.tags, ['Pi']);
          expect(done.folderId, 'folder-ai');
          expect(done.suggestedFolderId, isNull);
          expect(retry.calls.map((c) => c.profile), [
            if (stage == HostedTaskProfile.memoryTags)
              HostedTaskProfile.memoryTags,
            HostedTaskProfile.memoryFolder,
          ]);
        },
      );
    }

    test(
      'synced files and images without originals keep their pending state',
      () async {
        final file = seedArticle(id: 'file').copyWith(
          source: SourcePlatform.local,
          localFilePath: 'attachments/file/doc.txt',
          localMimeType: 'text/plain',
        );
        final image = seedArticle(id: 'photo').copyWith(
          source: SourcePlatform.local,
          attachments: [_imageAttachment('attachments/photo/image.jpg')],
        );
        final notifier = await seedAndGetNotifier(file);
        await repo.add(image);
        final pipeline = ProcessingPipeline(
          articles: notifier,
          getSettings: () => AppSettings(),
          getFolders: () => [],
          attachmentStore: _MissingStore(),
        );
        addTearDown(pipeline.dispose);
        for (final article in [file, image]) {
          expect(await pipeline.resume(article), isNull);
          expect(
            repo.getById(article.id)?.processingStatus,
            ProcessingStatus.pending,
          );
        }
      },
    );

    test(
      'resume preserves a queued full-text job instead of converting it to an AI memory',
      () async {
        final queued = seedArticle().copyWith(
          isFullText: true,
          processingStatus: ProcessingStatus.processing,
          processingStage: ProcessingStage.content,
        );
        final notifier = await seedAndGetNotifier(queued);
        final pipeline = ProcessingPipeline(
          articles: notifier,
          getSettings: () => AppSettings(),
          getFolders: () => const <Folder>[],
          metadata: MetadataService(
            http: mockHttp((_) async => htmlResponse(_longArticleHtml)),
          ),
          extractor: ContentExtractor(
            http: mockHttp((_) async => htmlResponse(_longArticleHtml)),
          ),
        );

        final result = await pipeline.resume(queued);

        expect(result?.processingStatus, ProcessingStatus.completed);
        expect(result?.isFullText, isTrue);
        expect(
          result?.memory?.body,
          contains('sufficiently long article body'),
        );
      },
    );

    test('late stage writes cannot overwrite the completed state', () async {
      final delayedRepo = _InMemoryArticleRepository(
        delayedStage: ProcessingStage.content,
        updateDelay: const Duration(milliseconds: 50),
      );
      final delayedContainer = ProviderContainer(
        overrides: [
          hiveInitProvider.overrideWith((ref) async {}),
          articleRepositoryProvider.overrideWith((ref) async => delayedRepo),
        ],
      );
      addTearDown(delayedContainer.dispose);

      final seed = seedArticle();
      await delayedRepo.add(seed);
      final notifier = delayedContainer.read(articlesProvider.notifier);
      await delayedContainer.read(articleRepositoryProvider.future);
      final pipeline = ProcessingPipeline(
        articles: notifier,
        getSettings: () => AppSettings(),
        getFolders: () => const <Folder>[],
        metadata: MetadataService(
          http: mockHttp((_) async => htmlResponse(_longArticleHtml)),
        ),
        extractor: ContentExtractor(
          http: mockHttp((_) async => htmlResponse(_longArticleHtml)),
        ),
      );

      final result = await pipeline.processFullText(seed);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      final persisted = delayedRepo.getById(seed.id);

      expect(result?.processingStatus, ProcessingStatus.completed);
      expect(persisted?.processingStatus, ProcessingStatus.completed);
      expect(persisted?.processingStage, isNull);
    });
  });

  group('Stage 4 & 5: tags and folder suggestion recovery', () {
    test(
      'failed summary short-circuits the pipeline — no tags or folder suggestion',
      () async {
        // When the summary stage fails the pipeline returns immediately;
        // tags and folder suggestion never run, so neither field is written.
        final notifier = await seedAndGetNotifier(seedArticle());
        final pipeline = ProcessingPipeline(
          articles: notifier,
          getSettings: () => AppSettings(),
          getFolders: () => const <Folder>[],
          metadata: MetadataService(
            http: mockHttp(
              (_) async => htmlResponse(
                '<html><head><title>X</title></head>'
                '<body><article>$_longArticleText</article></body></html>',
              ),
            ),
          ),
          extractor: ContentExtractor(
            http: mockHttp((_) async => htmlResponse(_longArticleHtml)),
          ),
        );

        final result = await pipeline.process(seedArticle());
        expect(result!.processingStatus, ProcessingStatus.failed);
        expect(result.tags, isEmpty);
        expect(result.suggestedFolderId, isNull);
      },
    );

    test(
      'hosted folder task files once and preserves the folder on replay',
      () async {
        final seed = seedArticle(id: 'hosted-folder');
        final notifier = await seedAndGetNotifier(seed);
        final tasks = _PipelineTaskGateway();
        final hosted = HostedAiService(
          getSession: () => null,
          refreshSession: () async => null,
          model: 'mimo-v2.5-pro',
          purpose: HostedAiPurpose.summary,
          taskGateway: tasks,
        );
        final pipeline = ProcessingPipeline(
          articles: notifier,
          getSettings: () => AppSettings(languageIndex: 2),
          getFolders: () => [Folder(id: 'folder-ai', name: 'AI')],
          aiGateway: hosted,
        );

        final first = await pipeline.processFile(
          seed,
          'Stable full text for hosted task classification.',
          fullText: true,
        );
        final replay = await pipeline.processFile(
          seed,
          'Stable full text for hosted task classification.',
          fullText: true,
        );

        expect(first?.folderId, 'folder-ai');
        expect(first?.suggestedFolderId, isNull);
        expect(replay?.folderId, 'folder-ai');
        expect(replay?.suggestedFolderId, isNull);
        expect(tasks.calls.map((call) => call.profile), [
          HostedTaskProfile.memoryTags,
          HostedTaskProfile.memoryFolder,
          HostedTaskProfile.memoryTags,
        ]);
        expect(
          tasks.calls[0].idempotencyKey,
          isNot(tasks.calls[2].idempotencyKey),
        );
        expect(
          tasks.calls.every(
            (call) => !call.idempotencyKey.contains('Stable full text'),
          ),
          isTrue,
        );
      },
    );

    test(
      'hosted task failures retain the generation for durable retry',
      () async {
        final seed = seedArticle(id: 'hosted-tags-failure');
        final notifier = await seedAndGetNotifier(seed);
        final tasks = _PipelineTaskGateway(
          failureProfile: HostedTaskProfile.memoryTags,
        );
        final hosted = HostedAiService(
          getSession: () => null,
          refreshSession: () async => null,
          model: 'mimo-v2.5-pro',
          purpose: HostedAiPurpose.summary,
          taskGateway: tasks,
        );
        final pipeline = ProcessingPipeline(
          articles: notifier,
          getSettings: () => AppSettings(languageIndex: 2),
          getFolders: () => [Folder(id: 'folder-ai', name: 'AI')],
          aiGateway: hosted,
        );

        final result = await pipeline.processFile(
          seed,
          'Stable full text for hosted task classification.',
          fullText: true,
        );

        expect(result?.processingStatus, ProcessingStatus.failed);
        expect(result?.processingError, startsWith('tags:'));
        expect(result?.processingError, contains('task_observation_timeout'));
        expect(result?.hostedTaskGeneration, isNotNull);
        expect(tasks.calls.map((call) => call.profile), [
          HostedTaskProfile.memoryTags,
        ]);
      },
    );

    test(
      'retryable hosted folder observation retains the generation',
      () async {
        final seed = seedArticle(id: 'hosted-folder-retryable');
        final notifier = await seedAndGetNotifier(seed);
        final tasks = _PipelineTaskGateway(
          failureProfile: HostedTaskProfile.memoryFolder,
        );
        final hosted = HostedAiService(
          getSession: () => null,
          refreshSession: () async => null,
          model: 'mimo-v2.5-pro',
          purpose: HostedAiPurpose.summary,
          taskGateway: tasks,
        );
        final pipeline = ProcessingPipeline(
          articles: notifier,
          getSettings: () => AppSettings(languageIndex: 2),
          getFolders: () => [Folder(id: 'folder-ai', name: 'AI')],
          aiGateway: hosted,
        );

        final result = await pipeline.processFile(
          seed,
          'Stable full text for hosted task classification.',
          fullText: true,
        );

        expect(result?.processingStatus, ProcessingStatus.failed);
        expect(result?.processingError, startsWith('folder:'));
        expect(result?.hostedTaskGeneration, isNotNull);
        expect(tasks.calls.map((call) => call.profile), [
          HostedTaskProfile.memoryTags,
          HostedTaskProfile.memoryFolder,
        ]);
      },
    );

    test('terminal hosted folder failure stays optional', () async {
      final seed = seedArticle(id: 'hosted-folder-terminal');
      final notifier = await seedAndGetNotifier(seed);
      final tasks = _PipelineTaskGateway(
        failureProfile: HostedTaskProfile.memoryFolder,
        failureRetryable: false,
      );
      final hosted = HostedAiService(
        getSession: () => null,
        refreshSession: () async => null,
        model: 'mimo-v2.5-pro',
        purpose: HostedAiPurpose.summary,
        taskGateway: tasks,
      );
      final pipeline = ProcessingPipeline(
        articles: notifier,
        getSettings: () => AppSettings(languageIndex: 2),
        getFolders: () => [Folder(id: 'folder-ai', name: 'AI')],
        aiGateway: hosted,
      );

      final result = await pipeline.processFile(
        seed,
        'Stable full text for hosted task classification.',
        fullText: true,
      );

      expect(result?.processingStatus, ProcessingStatus.completed);
      expect(result?.processingError, isNull);
      expect(result?.hostedTaskGeneration, isNull);
      expect(result?.suggestedFolderId, isNull);
    });
  });

  group('Shared resilient page load', () {
    test('manual title survives page metadata and hosted summary', () async {
      final seed = seedArticle(id: 'custom-title').copyWith(
        title: '我的研究资料',
        hasCustomTitle: true,
        notes: '私人备注',
        tags: ['手动'],
        folderId: 'research',
      );
      final notifier = await seedAndGetNotifier(seed);
      final loader = _CountingPageLoader(
        FetchedPage(
          statusCode: 200,
          contentType: 'text/html',
          body:
              '<html><head><title>Page title</title></head><body><article>$_longArticleText</article></body></html>',
          finalUrl: seed.url,
          source: PageLoadSource.webView,
        ),
      );
      final pipeline = ProcessingPipeline(
        articles: notifier,
        getSettings: () => AppSettings(languageIndex: 2),
        getFolders: () => const <Folder>[],
        metadata: MetadataService(loader: loader, ownsLoader: false),
        extractor: ContentExtractor(loader: loader, ownsLoader: false),
        aiGateway: HostedAiService(
          getSession: () => null,
          refreshSession: () async => null,
          model: 'mimo-v2.5-pro',
          purpose: HostedAiPurpose.summary,
          taskGateway: _PipelineTaskGateway(),
        ),
      );
      addTearDown(loader.dispose);
      addTearDown(pipeline.dispose);
      await pipeline.resume(seed);
      final saved = repo.getById(seed.id)!;
      expect(saved.hasPublishedMemory, isTrue);
      expect(saved.title, seed.title);
      expect(saved.notes, seed.notes);
      expect(
        saved.originalText,
        contains(_longArticleText.trim().substring(0, 25)),
      );
      expect(saved.tags, contains('手动'));
      expect(saved.folderId, seed.folderId);
      expect(saved.memory?.overview, 'Structured overview');
    });

    test(
      'linked page + document + image share a single summary and never use personal text',
      () async {
        final file = File(
          '${Directory.systemTemp.path}/memora-source-${DateTime.now().microsecondsSinceEpoch}.txt',
        );
        await file.writeAsString('Document excerpt for unified notes.');
        addTearDown(file.delete);
        final seed = seedArticle(id: 'mix').copyWith(
          notes: 'PRIVATE_WRITING',
          attachments: [
            ArticleAttachment(
              id: 'img',
              order: 0,
              localPath: 'attachments/mix/test.jpg',
              mimeType: 'image/jpeg',
              originalFileName: 'test.jpg',
              byteLength: 4,
              sha256: 'a' * 64,
            ),
            ArticleAttachment(
              id: 'txt',
              order: 1,
              kind: ArticleAttachmentKind.document,
              localPath: 'attachments/mix/test.txt',
              mimeType: 'text/plain',
              originalFileName: 'test.txt',
              byteLength: 4,
              sha256: 'b' * 64,
            ),
          ],
        );
        final notifier = await seedAndGetNotifier(seed);
        final loader = _CountingPageLoader(
          FetchedPage(
            statusCode: 200,
            contentType: 'text/html',
            body:
                '<html><body><article>Page snapshot. $_longArticleText</article></body></html>',
            finalUrl: seed.url,
            source: PageLoadSource.webView,
          ),
        );
        final gateway = _PipelineTaskGateway();
        final pipeline = ProcessingPipeline(
          articles: notifier,
          getSettings: () => AppSettings(),
          getFolders: () => [],
          metadata: MetadataService(loader: loader, ownsLoader: false),
          extractor: ContentExtractor(loader: loader, ownsLoader: false),
          imageUnderstanding: _FakeImageUnderstandingGateway(),
          attachmentStore: _FakeAttachmentStore(file),
          aiGateway: HostedAiService(
            getSession: () => null,
            refreshSession: () async => null,
            model: 'mimo-v2.5-pro',
            purpose: HostedAiPurpose.summary,
            taskGateway: gateway,
          ),
        );
        addTearDown(pipeline.dispose);
        addTearDown(loader.dispose);
        final result = await pipeline.resume(seed);
        expect(result?.processingStatus, ProcessingStatus.completed);
        final saved = repo.getById(seed.id)!;
        expect(saved.notes, seed.notes);
        expect(saved.originalText, contains('Page snapshot.'));
        expect(saved.originalText, isNot(contains('Document excerpt')));
        expect(saved.attachments, hasLength(2));
        expect(saved.hasSummary, isTrue);
        final inputs = jsonEncode(gateway.calls.map((c) => c.input).toList());
        expect(inputs, contains('完整图片内容'));
        expect(inputs, contains('Document excerpt'));
        expect(inputs, contains('Page snapshot.'));
        expect(inputs, isNot(contains('PRIVATE_WRITING')));
      },
    );

    test('metadata and content stages reuse one fetched page', () async {
      final notifier = await seedAndGetNotifier(seedArticle());
      final loader = _CountingPageLoader(
        FetchedPage(
          statusCode: 200,
          contentType: 'text/html',
          body:
              '<html><head><title>One Fetch</title></head>'
              '<body><article>$_longArticleText</article></body></html>',
          finalUrl: 'https://example.com/final',
          source: PageLoadSource.webView,
        ),
      );
      final pipeline = ProcessingPipeline(
        articles: notifier,
        getSettings: () => AppSettings(),
        getFolders: () => const <Folder>[],
        metadata: MetadataService(loader: loader, ownsLoader: false),
        extractor: ContentExtractor(loader: loader, ownsLoader: false),
      );

      final result = await pipeline.process(seedArticle());

      expect(loader.fetchCount, 1);
      expect(result!.title, 'One Fetch');
      expect(result.processingError, startsWith('summary:'));
      pipeline.dispose();
      loader.dispose();
    });

    test('verification page fails before the MiMo stage', () async {
      final notifier = await seedAndGetNotifier(seedArticle());
      final loader = _CountingPageLoader(
        const FetchedPage(
          statusCode: 200,
          contentType: 'text/html',
          body:
              '<html><head><title>安全验证</title></head>'
              '<body>请输入验证码后继续访问</body></html>',
          finalUrl: 'https://example.com/verify',
          source: PageLoadSource.webView,
        ),
      );
      final pipeline = ProcessingPipeline(
        articles: notifier,
        getSettings: () => AppSettings(),
        getFolders: () => const <Folder>[],
        metadata: MetadataService(loader: loader, ownsLoader: false),
        extractor: ContentExtractor(loader: loader, ownsLoader: false),
      );

      final result = await pipeline.process(seedArticle());

      expect(loader.fetchCount, 1);
      expect(result!.processingError, startsWith('content:'));
      pipeline.dispose();
      loader.dispose();
    });
  });

  group('Image understanding stage', () {
    test(
      'full-text image memory persists result and reuses it on retry',
      () async {
        final temp = await Directory.systemTemp.createTemp(
          'memora-pipeline-image-',
        );
        final image = File('${temp.path}/image.jpg');
        await image.writeAsBytes([1, 2, 3, 4]);
        final attachment = _imageAttachment(image.path);
        final article = Article(
          id: 'image-full-text',
          url: 'local-images://image-full-text',
          title: 'Image',
          source: SourcePlatform.local,
          attachments: [attachment],
          isFullText: true,
          processingStatus: ProcessingStatus.pending,
        );
        final notifier = await seedAndGetNotifier(article);
        final gateway = _FakeImageUnderstandingGateway();
        final pipeline = ProcessingPipeline(
          articles: notifier,
          getSettings: () => null,
          getFolders: () => const <Folder>[],
          imageUnderstanding: gateway,
          attachmentStore: _FakeAttachmentStore(image),
        );

        try {
          final first = await pipeline.processImages(article);
          expect(first, isNotNull);
          expect(first!.processingStatus, ProcessingStatus.completed);
          expect(first.memory?.kind, MemoryKind.fullText);
          expect(first.memory?.body, contains('完整图片内容'));
          expect(first.memory?.generation?.method, 'image_understanding');
          expect(first.imageUnderstanding?.requestId, 'request-1');
          expect(gateway.calls, 1);

          final second = await pipeline.processImages(first);
          expect(second?.processingStatus, ProcessingStatus.completed);
          expect(gateway.calls, 1);
        } finally {
          pipeline.dispose();
          await temp.delete(recursive: true);
        }
      },
    );

    test(
      'AI-memory failure keeps understanding result for later retry',
      () async {
        final temp = await Directory.systemTemp.createTemp(
          'memora-pipeline-image-',
        );
        final image = File('${temp.path}/image.jpg');
        await image.writeAsBytes([1, 2, 3, 4]);
        final attachment = _imageAttachment(image.path);
        final article = Article(
          id: 'image-ai-memory',
          url: 'local-images://image-ai-memory',
          title: 'Image',
          source: SourcePlatform.local,
          attachments: [attachment],
          processingStatus: ProcessingStatus.pending,
        );
        final notifier = await seedAndGetNotifier(article);
        final gateway = _FakeImageUnderstandingGateway();
        final pipeline = ProcessingPipeline(
          articles: notifier,
          getSettings: () => null,
          getFolders: () => const <Folder>[],
          imageUnderstanding: gateway,
          attachmentStore: _FakeAttachmentStore(image),
        );

        try {
          final first = await pipeline.processImages(article);
          expect(first?.processingStatus, ProcessingStatus.failed);
          expect(first?.processingError, startsWith('summary:'));
          expect(first?.imageUnderstanding?.requestId, 'request-1');
          expect(gateway.calls, 1);

          final retried = await pipeline.retry(first!);
          expect(retried?.processingStatus, ProcessingStatus.failed);
          expect(retried?.imageUnderstanding?.requestId, 'request-1');
          expect(gateway.calls, 1);
        } finally {
          pipeline.dispose();
          await temp.delete(recursive: true);
        }
      },
    );

    test(
      'reconciles persisted mismatched image mimeType before retrying upload',
      () async {
        final temp = await Directory.systemTemp.createTemp(
          'memora-pipeline-mime-',
        );
        final image = File('${temp.path}/disguised.jpg');
        final pngBytes = <int>[
          0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
          0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        ];
        await image.writeAsBytes(pngBytes);
        final attachment = _imageAttachment(
          image.path,
        ).copyWith(byteLength: pngBytes.length);
        final article = Article(
          id: 'image-mime-fix',
          url: 'local-images://image-mime-fix',
          title: 'Image',
          source: SourcePlatform.local,
          attachments: [attachment],
          isFullText: true,
          processingStatus: ProcessingStatus.failed,
          processingStage: ProcessingStage.imageUnderstanding,
          processingError:
              'image_understanding: invalid_input: Native image bytes must match the declared MIME type.',
        );
        final notifier = await seedAndGetNotifier(article);
        final gateway = _FakeImageUnderstandingGateway();
        final pipeline = ProcessingPipeline(
          articles: notifier,
          getSettings: () => null,
          getFolders: () => const <Folder>[],
          imageUnderstanding: gateway,
          attachmentStore: _FakeAttachmentStore(image),
        );

        try {
          final retried = await pipeline.retry(article);
          expect(retried?.processingStatus, ProcessingStatus.completed);
          expect(retried?.attachments.single.mimeType, 'image/png');
          expect(gateway.calls, 1);
        } finally {
          pipeline.dispose();
          await temp.delete(recursive: true);
        }
      },
    );
  });
}

/// Tiny in-memory [ArticleRepository] for service-level tests — no Hive.
class _InMemoryArticleRepository implements ArticleRepository {
  final List<Article> _articles = [];
  final ProcessingStage? delayedStage;
  final Duration updateDelay;

  _InMemoryArticleRepository({
    this.delayedStage,
    this.updateDelay = Duration.zero,
  });

  @override
  Future<void> init() async {}

  @override
  List<Article> getAll() =>
      List<Article>.of(_articles)
        ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));

  @override
  Article? getById(String id) {
    for (final a in _articles) {
      if (a.id == id) return a;
    }
    return null;
  }

  @override
  Future<void> add(Article article) async => _articles.add(article);

  @override
  Future<int> importAll(Iterable<Article> articles) async {
    _articles.addAll(articles);
    return articles.length;
  }

  @override
  Future<void> update(Article article) async {
    if (article.processingStage == delayedStage &&
        updateDelay > Duration.zero) {
      await Future<void>.delayed(updateDelay);
    }
    final i = _articles.indexWhere((a) => a.id == article.id);
    if (i >= 0) {
      _articles[i] = article;
    } else {
      _articles.add(article);
    }
  }

  @override
  Future<void> delete(String id) async =>
      _articles.removeWhere((a) => a.id == id);

  @override
  List<Article> search(String query) => getAll();

  @override
  List<Article> filterBySource(String sourceName) => getAll();

  @override
  Future<void> unsetFolder(String folderId) async {}

  @override
  Future<void> unsetFolderBatch(String folderId) async {}
}

/// HTML body whose <article> text exceeds 200 chars so [ContentExtractor]
/// returns a real (non-null) string and the pipeline advances to the summary
/// stage. The repetition is intentional — it's the deterministic way to clear
/// the extractor's length threshold without writing fake prose.
const String _longArticleText =
    'This is a sufficiently long article body for the content extractor to '
    'consider it real prose. It needs to exceed two hundred characters so '
    'the extractor returns a non-null string and the pipeline proceeds past '
    'the content stage into the summary stage, where we assert the AI-not-'
    'configured failure. Padding padding padding padding padding padding.';

const String _longArticleHtml =
    '<html><body><article>$_longArticleText</article></body></html>';

class _CountingPageLoader implements PageLoader {
  final FetchedPage? page;
  int fetchCount = 0;
  bool disposed = false;

  _CountingPageLoader(this.page);

  @override
  Future<FetchedPage?> fetch(
    String url, {
    PageLoadRequirement requirement = PageLoadRequirement.usableContent,
  }) async {
    fetchCount++;
    return page;
  }

  @override
  void dispose() {
    disposed = true;
  }
}

ArticleAttachment _imageAttachment(String path) {
  return ArticleAttachment(
    id: 'attachment-1',
    order: 0,
    localPath: path,
    mimeType: 'image/jpeg',
    originalFileName: 'image.jpg',
    byteLength: 4,
    sha256: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
  );
}

class _MissingStore extends AttachmentStore {
  @override
  Future<File?> resolve(String? relativePath) async => null;
}

class _FakeAttachmentStore extends AttachmentStore {
  final File file;

  _FakeAttachmentStore(this.file);

  @override
  Future<File?> resolve(String? relativePath) async => file;
}

class _FakeImageUnderstandingGateway implements ImageUnderstandingGateway {
  int calls = 0;

  @override
  Future<ImageUnderstandingDocument> understand({
    required String articleId,
    required List<ImageUnderstandingUpload> images,
    required String locale,
  }) async {
    calls++;
    final attachment = images.single.attachment;
    return ImageUnderstandingDocument(
      requestId: 'request-1',
      provider: 'sensenova',
      model: 'sensenova-6.7-flash-lite',
      promptVersion: imageUnderstandingPromptVersion,
      generatedAt: DateTime.utc(2026, 8, 1),
      sourceImages: [
        ImageUnderstandingSourceImage(
          attachmentId: attachment.id,
          order: attachment.order,
          sha256: attachment.sha256,
        ),
      ],
      suggestedTitle: '',
      documentType: 'screenshot',
      pages: [
        ImageUnderstandingPage(
          attachmentId: attachment.id,
          order: attachment.order,
          transcriptionMarkdown: '完整图片内容',
          visualDescription: 'Screenshot',
        ),
      ],
      combinedMarkdown: '# 图片转写\n\n完整图片内容',
    );
  }
}

class _RotationTrackingTaskRunStore implements HostedTaskRunStore {
  final List<String> finalized = [];

  @override
  Future<HostedTaskRunBinding?> readBinding(
    String scopeHash,
    String idempotencyKey,
  ) async => null;

  @override
  Future<HostedTaskRunBinding?> readBindingForOperation({
    required String scopeHash,
    required String articleId,
    required String generation,
    required String stage,
  }) async => null;

  @override
  Future<void> writeBinding(
    String scopeHash,
    HostedTaskRunBinding binding,
  ) async {}

  @override
  Future<bool> recordTokenUsage(
    String scopeHash,
    String runId,
    int totalTokens,
  ) async => true;

  @override
  Future<bool> hasReplayableBindings({
    required String scopeHash,
    required String articleId,
    required String generation,
  }) async => false;

  @override
  Future<void> finalizeGeneration({
    required String scopeHash,
    required String articleId,
    required String generation,
  }) async {
    finalized.add('$articleId::$generation');
  }

  @override
  Future<void> close() async {}
}

AuthSession _pipelineAuthSession() {
  final payload = base64Url.encode(
    utf8.encode(
      jsonEncode({
        'sessionId': '11111111-1111-4111-8111-111111111111',
        'deviceId': '22222222-2222-4222-8222-222222222222',
      }),
    ),
  );
  return AuthSession(
    accessToken: 'header.${payload.replaceAll('=', '')}.signature',
    refreshToken: 'refresh',
    refreshTokenExpiresAt: null,
    user: const AuthUser(
      id: 'user-1',
      email: 'user@example.com',
      displayName: null,
      status: 'active',
      plan: 'free',
      storageUsedBytes: '0',
    ),
    device: const AuthDevice(
      id: 'device-1',
      userId: 'user-1',
      deviceName: 'test',
      platform: 'test',
      appVersion: '1.0.0',
    ),
  );
}

class _PipelineTaskCall {
  final HostedTaskProfile profile;
  final Map<String, dynamic> input;
  final String idempotencyKey;
  final HostedTaskOperationContext? operation;

  const _PipelineTaskCall(
    this.profile,
    this.input,
    this.idempotencyKey,
    this.operation,
  );
}

class _PipelineTaskGateway implements HostedTaskGateway {
  final List<_PipelineTaskCall> calls = [];
  final HostedTaskProfile? failureProfile;
  final bool failureRetryable;
  final String? folderId;
  final Future<void> Function()? beforeFolderResult;

  _PipelineTaskGateway({
    this.failureProfile,
    this.failureRetryable = true,
    this.folderId = 'folder-ai',
    this.beforeFolderResult,
  });

  @override
  Future<HostedTaskRunResult> run({
    required HostedTaskProfile profile,
    required Map<String, dynamic> input,
    required String idempotencyKey,
    HostedTaskOperationContext? operation,
  }) async {
    calls.add(_PipelineTaskCall(profile, input, idempotencyKey, operation));
    if (profile == failureProfile) {
      throw HostedTaskRunException(
        code: 'task_observation_timeout',
        message: 'Resume this hosted task later.',
        retryable: failureRetryable,
      );
    }
    if (profile == HostedTaskProfile.summaryArticle ||
        profile == HostedTaskProfile.memoryFolder) {
      await beforeFolderResult?.call();
    }
    final Map<String, dynamic> result = switch (profile) {
      HostedTaskProfile.summaryChunk => {
        'schemaVersion': 1,
        'summaryMarkdown': 'Chunk summary',
      },
      HostedTaskProfile.summaryArticle || HostedTaskProfile.summaryFinal => {
        if (profile == HostedTaskProfile.summaryArticle) ...{
          'tags': ['Pi', 'Pi'],
          'folderId': folderId,
        },
        'schemaVersion': 1,
        'title': 'Generated title',
        'overview': 'Structured overview',
        'keyPoints': [
          {'topic': 'Runtime', 'content': 'Pi runs the task.'},
        ],
        'conclusion': 'Structured conclusion',
      },
      HostedTaskProfile.memoryTags => {
        'schemaVersion': 1,
        'tags': ['Pi'],
      },
      HostedTaskProfile.memoryFolder => {
        'schemaVersion': 1,
        'folderId': (input['folders'] as List).isEmpty ? null : folderId,
        'reason': 'Best match',
      },
      _ => throw StateError('Unexpected task profile: $profile'),
    };
    return HostedTaskRunResult(
      runId: 'run-${calls.length}',
      profile: profile,
      profileVersion: 1,
      resultSchemaVersion: 1,
      result: result,
    );
  }
}
