import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:memora/data/models/passage.dart';
import 'package:memora/data/models/source_platform.dart';
import 'package:memora/data/services/processing_queue.dart';

void main() {
  Article article(
    String id, {
    ProcessingStatus status = ProcessingStatus.completed,
  }) {
    return Article(
      id: id,
      url: 'https://example.com/$id',
      title: id,
      source: SourcePlatform.web,
      processingStatus: status,
    );
  }

  test(
    'a deferred remote attachment does not block the next job or spin',
    () async {
      final records = {
        for (final id in ['remote', 'ready'])
          id: article(id, status: ProcessingStatus.pending),
      };
      final processed = <String>[];
      final queue = ProcessingQueue(
        getArticles: () => records.values.toList(),
        save: (value) async => records[value.id] = value,
        prepareRetry: (value) async => value,
        canProcess: (_) => true,
        process: (value) async {
          processed.add(value.id);
          if (processed.length == 1) return null;
          return records[value.id] = value.copyWith(
            processingStatus: ProcessingStatus.completed,
          );
        },
      );
      queue.resume();
      await queue.whenIdle;
      expect(processed, ['remote', 'ready']);
      expect(records['remote']!.processingStatus, ProcessingStatus.pending);
      queue.resume();
      await queue.whenIdle;
      expect(processed, ['remote', 'ready', 'remote']);
    },
  );

  test(
    'enqueueAll persists every item as pending before the first job finishes',
    () async {
      final records = <String, Article>{
        'one': article('one'),
        'two': article('two'),
      };
      final firstRun = Completer<void>();
      final started = Completer<void>();
      final queue = ProcessingQueue(
        getArticles: () => records.values.toList(),
        save: (value) async => records[value.id] = value,
        prepareRetry: (value) async => value,
        canProcess: (_) => true,
        process: (value) async {
          if (!started.isCompleted) started.complete();
          await firstRun.future;
          final completed = value.copyWith(
            processingStatus: ProcessingStatus.completed,
          );
          records[value.id] = completed;
          return completed;
        },
      );

      await queue.enqueueAll(records.values);
      await started.future;

      expect(records['one']!.processingStatus, ProcessingStatus.pending);
      expect(records['two']!.processingStatus, ProcessingStatus.pending);

      firstRun.complete();
      await queue.whenIdle;
    },
  );

  test(
    'enqueueAll defers re-entrant resume signals until the batch is durable',
    () async {
      final records = <String, Article>{
        'one': article('one'),
        'two': article('two'),
      };
      var savedCount = 0;
      final observedSaveCounts = <int>[];
      late ProcessingQueue queue;
      queue = ProcessingQueue(
        getArticles: () => records.values.toList(),
        save: (value) async {
          records[value.id] = value;
          savedCount++;
          queue.resume();
        },
        prepareRetry: (value) async => value,
        canProcess: (_) => true,
        process: (value) async {
          observedSaveCounts.add(savedCount);
          final completed = value.copyWith(
            processingStatus: ProcessingStatus.completed,
          );
          records[value.id] = completed;
          return completed;
        },
      );

      await queue.enqueueAll(records.values);
      await queue.whenIdle;

      expect(observedSaveCounts.first, 2);
    },
  );

  test(
    'resume processes persisted pending and interrupted jobs serially',
    () async {
      final records = <String, Article>{
        'interrupted': article(
          'interrupted',
          status: ProcessingStatus.processing,
        ),
        'queued': article('queued', status: ProcessingStatus.pending),
      };
      final processed = <String>[];
      final queue = ProcessingQueue(
        getArticles: () => records.values.toList(),
        save: (value) async => records[value.id] = value,
        prepareRetry: (value) async => value,
        canProcess: (_) => true,
        process: (value) async {
          processed.add(value.id);
          final completed = value.copyWith(
            processingStatus: ProcessingStatus.completed,
            processingStage: Article.clearValue,
          );
          records[value.id] = completed;
          return completed;
        },
      );

      queue.resume();
      await queue.whenIdle;

      expect(processed, ['interrupted', 'queued']);
      expect(
        records.values.every(
          (value) => value.processingStatus == ProcessingStatus.completed,
        ),
        isTrue,
      );
    },
  );

  test(
    'resume leaves jobs waiting until their prerequisites are ready',
    () async {
      final records = <String, Article>{
        'waiting': article('waiting', status: ProcessingStatus.pending),
      };
      var ready = false;
      var runs = 0;
      final queue = ProcessingQueue(
        getArticles: () => records.values.toList(),
        save: (value) async => records[value.id] = value,
        prepareRetry: (value) async => value,
        canProcess: (_) => ready,
        process: (value) async {
          runs++;
          final completed = value.copyWith(
            processingStatus: ProcessingStatus.completed,
          );
          records[value.id] = completed;
          return completed;
        },
      );

      queue.resume();
      await queue.whenIdle;
      expect(runs, 0);
      expect(records['waiting']!.processingStatus, ProcessingStatus.pending);

      ready = true;
      queue.resume();
      await queue.whenIdle;
      expect(runs, 1);
    },
  );

  test(
    'an unexpected worker error is persisted as failed so it cannot loop forever',
    () async {
      final records = <String, Article>{
        'broken': article('broken', status: ProcessingStatus.pending),
      };
      final queue = ProcessingQueue(
        getArticles: () => records.values.toList(),
        save: (value) async => records[value.id] = value,
        prepareRetry: (value) async => value,
        canProcess: (_) => true,
        process: (_) async => throw StateError('worker crashed'),
      );

      queue.resume();
      await queue.whenIdle;

      expect(records['broken']!.processingStatus, ProcessingStatus.failed);
      expect(records['broken']!.processingError, contains('worker crashed'));
    },
  );

  test('retry prepares a fresh attempt before the queue persists it', () async {
    final failed = article('failed', status: ProcessingStatus.failed).copyWith(
      processingError: 'folder: task_observation_timeout',
      processingStage: ProcessingStage.folderSuggestion,
      retryCount: 4,
      hostedTaskGeneration: 'failed-generation',
    );
    final records = <String, Article>{'failed': failed};
    var prepareCalls = 0;
    final queue = ProcessingQueue(
      getArticles: () => records.values.toList(),
      save: (value) async => records[value.id] = value,
      prepareRetry: (value) async {
        prepareCalls++;
        return value.copyWith(
          retryCount: value.retryCount + 1,
          hostedTaskGeneration: 'fresh-generation',
        );
      },
      canProcess: (_) => false,
      process: (_) async => null,
    );

    await queue.retry(failed);

    expect(prepareCalls, 1);
    expect(records['failed']!.processingStatus, ProcessingStatus.pending);
    expect(records['failed']!.processingError, isNull);
    expect(records['failed']!.retryCount, 5);
    expect(
      records['failed']!.processingStage,
      ProcessingStage.folderSuggestion,
    );
    expect(records['failed']!.hostedTaskGeneration, 'fresh-generation');
  });

  group('Automatic retry', () {
    test(
      'auto-retries retryable failures up to maxAutoRetries and recovers',
      () async {
        final records = <String, Article>{
          'doc': article('doc', status: ProcessingStatus.pending),
        };
        var attempts = 0;
        final queue = ProcessingQueue(
          getArticles: () => records.values.toList(),
          save: (value) async => records[value.id] = value,
          prepareRetry: (value) async =>
              value.copyWith(retryCount: value.retryCount + 1),
          canProcess: (_) => true,
          maxAutoRetries: ProcessingQueue.defaultMaxAutoRetries,
          autoRetryDelay: (_) => Duration.zero,
          process: (value) async {
            attempts++;
            final updated = attempts < 3
                ? value.copyWith(
                    processingStatus: ProcessingStatus.failed,
                    processingError: 'summary: task_observation_timeout',
                  )
                : value.copyWith(
                    processingStatus: ProcessingStatus.completed,
                    processingError: Article.clearValue,
                  );
            records[value.id] = updated;
            return updated;
          },
        );
        addTearDown(queue.dispose);

        queue.resume();
        await queue.whenIdle;

        expect(attempts, 3);
        expect(records['doc']!.processingStatus, ProcessingStatus.completed);
        expect(records['doc']!.retryCount, 2);
      },
    );

    test(
      'stops after maxAutoRetries failures and leaves item failed for manual retry',
      () async {
        final records = <String, Article>{
          'doc': article('doc', status: ProcessingStatus.pending),
        };
        var attempts = 0;
        final queue = ProcessingQueue(
          getArticles: () => records.values.toList(),
          save: (value) async => records[value.id] = value,
          prepareRetry: (value) async =>
              value.copyWith(retryCount: value.retryCount + 1),
          canProcess: (_) => true,
          maxAutoRetries: ProcessingQueue.defaultMaxAutoRetries,
          autoRetryDelay: (_) => Duration.zero,
          process: (value) async {
            attempts++;
            final failed = value.copyWith(
              processingStatus: ProcessingStatus.failed,
              processingError: 'summary: task_observation_failed',
            );
            records[value.id] = failed;
            return failed;
          },
        );
        addTearDown(queue.dispose);

        queue.resume();
        await queue.whenIdle;

        expect(attempts, 4);
        expect(records['doc']!.processingStatus, ProcessingStatus.failed);
        expect(records['doc']!.retryCount, 3);

        // Manual retry starts a fresh auto-retry budget too.
        await queue.retry(records['doc']!);
        await queue.whenIdle;
        expect(attempts, 8);
        expect(records['doc']!.retryCount, 7);
      },
    );

    test('does not auto-retry deterministic non-retryable failures', () async {
      final records = <String, Article>{
        'too-large': article('too-large', status: ProcessingStatus.pending),
        'cancelled': article('cancelled', status: ProcessingStatus.pending),
      };
      var attempts = 0;
      final queue = ProcessingQueue(
        getArticles: () => records.values.toList(),
        save: (value) async => records[value.id] = value,
        prepareRetry: (value) async =>
            value.copyWith(retryCount: value.retryCount + 1),
        canProcess: (_) => true,
        maxAutoRetries: ProcessingQueue.defaultMaxAutoRetries,
        autoRetryDelay: (_) => Duration.zero,
        process: (value) async {
          attempts++;
          final failed = value.copyWith(
            processingStatus: ProcessingStatus.failed,
            processingError: value.id == 'too-large'
                ? 'summary: hosted_task_request_too_large: too big'
                : 'summary: task_cancelled',
          );
          records[value.id] = failed;
          return failed;
        },
      );
      addTearDown(queue.dispose);

      queue.resume();
      await queue.whenIdle;

      expect(attempts, 2);
      expect(records['too-large']!.processingStatus, ProcessingStatus.failed);
      expect(records['too-large']!.retryCount, 0);
      expect(records['cancelled']!.processingStatus, ProcessingStatus.failed);
      expect(records['cancelled']!.retryCount, 0);
    });

    test(
      'cooldown delay keeps item pending without blocking other queued jobs',
      () async {
        final records = <String, Article>{
          'first': article('first', status: ProcessingStatus.pending),
          'second': article('second', status: ProcessingStatus.pending),
        };
        var firstAttempts = 0;
        var secondAttempts = 0;
        final queue = ProcessingQueue(
          getArticles: () => records.values.toList(),
          save: (value) async => records[value.id] = value,
          prepareRetry: (value) async =>
              value.copyWith(retryCount: value.retryCount + 1),
          canProcess: (_) => true,
          maxAutoRetries: ProcessingQueue.defaultMaxAutoRetries,
          autoRetryDelay: (_) => const Duration(milliseconds: 30),
          process: (value) async {
            if (value.id == 'second') {
              secondAttempts++;
              final done = value.copyWith(
                processingStatus: ProcessingStatus.completed,
              );
              records[value.id] = done;
              return done;
            }
            firstAttempts++;
            final updated = firstAttempts == 1
                ? value.copyWith(
                    processingStatus: ProcessingStatus.failed,
                    processingError: 'summary: task_observation_timeout',
                  )
                : value.copyWith(
                    processingStatus: ProcessingStatus.completed,
                  );
            records[value.id] = updated;
            return updated;
          },
        );
        addTearDown(queue.dispose);

        queue.resume();
        await queue.whenIdle;

        expect(firstAttempts, 1);
        expect(secondAttempts, 1);
        expect(records['second']!.processingStatus, ProcessingStatus.completed);
        expect(records['first']!.processingStatus, ProcessingStatus.pending);
        expect(records['first']!.retryCount, 1);

        await Future<void>.delayed(const Duration(milliseconds: 60));
        await queue.whenIdle;

        expect(firstAttempts, 2);
        expect(records['first']!.processingStatus, ProcessingStatus.completed);
      },
    );

    test(
      'defers remaining retries while backgrounded and completes on foreground resume',
      () async {
        final records = <String, Article>{
          'bg': article('bg', status: ProcessingStatus.pending),
        };
        var inForeground = false;
        var attempts = 0;
        final queue = ProcessingQueue(
          getArticles: () => records.values.toList(),
          save: (value) async => records[value.id] = value,
          prepareRetry: (value) async =>
              value.copyWith(retryCount: value.retryCount + 1),
          canProcess: (_) => true,
          maxAutoRetries: ProcessingQueue.defaultMaxAutoRetries,
          autoRetryDelay: (_) => Duration.zero,
          process: (value) async {
            attempts++;
            final updated = inForeground
                ? value.copyWith(processingStatus: ProcessingStatus.completed)
                : value.copyWith(
                    processingStatus: ProcessingStatus.failed,
                    processingError: 'summary: task_observation_timeout',
                  );
            records[value.id] = updated;
            return updated;
          },
        );
        addTearDown(queue.dispose);

        queue.setForeground(false);
        queue.resume();
        await queue.whenIdle;

        // Initial attempt + 1 background retry, then held pending for foreground.
        expect(attempts, 2);
        expect(records['bg']!.processingStatus, ProcessingStatus.pending);
        expect(records['bg']!.retryCount, 2);

        // Returning to foreground immediately runs and completes the summary.
        inForeground = true;
        queue.setForeground(true);
        await queue.whenIdle;

        expect(attempts, 3);
        expect(records['bg']!.processingStatus, ProcessingStatus.completed);
      },
    );
  });
}
