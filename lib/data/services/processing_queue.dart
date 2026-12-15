import 'dart:async';
import 'dart:math' as math;
import '../../shared/utils/app_log.dart';

import '../models/passage.dart';

typedef ProcessingQueueSave = Future<void> Function(Article article);
typedef ProcessingQueueProcess = Future<Article?> Function(Article article);
typedef ProcessingQueueEligibility = bool Function(Article article);
typedef ProcessingQueuePrepareRetry = Future<Article> Function(Article article);
typedef ProcessingQueueRetryEligibility = bool Function(Article article);
typedef ProcessingQueueRetryDelay = Duration Function(int attempt);

/// Returns whether a failed [Article] is eligible for automatic retry.
///
/// Transient background/network/timeout errors and recoverable stage failures
/// return true, while deterministic validation, payload-size, quota, config,
/// cancellation, and local-file errors stop immediately.
bool isRetryableProcessingFailure(Article article) {
  if (article.processingStatus != ProcessingStatus.failed) return false;
  final error = (article.processingError ?? '').trim().toLowerCase();
  if (error.isEmpty) return true;
  if (error.startsWith('queue:')) return false;

  const nonRetryablePatterns = [
    'hosted_task_request_too_large',
    'request_too_large',
    'payload_too_large',
    'exceeds the supported length',
    'invalid_idempotency_key',
    'invalid_input',
    'bad request',
    'invalid request',
    'task_profile_mismatch',
    'hosted_task_binding_mismatch',
    'idempotency_conflict',
    'task_cancelled',
    'agent_cancelled',
    'hosted_task_identity_invalid',
    'hosted_task_account_changed',
    'hosted_task_auth_required',
    'login_required',
    'forbidden',
    'provider_auth_failed',
    'backend_not_configured',
    'ai not configured',
    'service is not configured',
    'service not configured',
    'image understanding service is not configured',
    'daily_quota_exceeded',
    'no extractable text in pdf',
    'no extractable text in local file',
    'no readable document text',
    'legacy image has no upload fingerprint',
    'attachment_changed',
    'local image is unavailable',
  ];
  if (nonRetryablePatterns.any(error.contains)) return false;
  if (RegExp(r'(^|\D)(400|403|404|409|413|422)(\D|$)').hasMatch(error)) {
    return false;
  }
  return true;
}

/// A single-worker queue backed by each article's persisted processing state.
///
/// The queue itself is deliberately in-memory: pending/processing markers are
/// saved before a job starts, so a new queue created after an app restart can
/// recover all unfinished jobs with [resume].
class ProcessingQueue {
  static const int defaultMaxAutoRetries = 3;
  static const List<Duration> _defaultRetryDelays = [
    Duration(seconds: 2),
    Duration(seconds: 5),
    Duration(seconds: 10),
  ];

  static Duration defaultAutoRetryDelay(int attempt) {
    if (attempt <= 1) return _defaultRetryDelays[0];
    if (attempt >= _defaultRetryDelays.length) {
      return _defaultRetryDelays.last;
    }
    return _defaultRetryDelays[attempt - 1];
  }

  final List<Article> Function() _getArticles;
  final ProcessingQueueSave _save;
  final ProcessingQueueProcess _process;
  final ProcessingQueueEligibility _canProcess;
  final ProcessingQueuePrepareRetry _prepareRetry;
  final int _maxAutoRetries;
  final ProcessingQueueRetryEligibility _canAutoRetry;
  final ProcessingQueueRetryDelay _autoRetryDelay;

  bool _draining = false;
  bool _enqueueing = false;
  bool _disposed = false;
  bool _inForeground = true;
  Future<void>? _drainFuture;
  final Set<String> _runningIds = <String>{};
  final Set<String> _cooldownIds = <String>{};
  final Set<String> _deferredUntilForeground = <String>{};
  final Set<String> _backgroundRetriedIds = <String>{};
  final Map<String, Timer> _retryTimers = <String, Timer>{};
  final Map<String, int> _manualRetryBaseline = <String, int>{};
  final Map<String, int> _inMemoryAutoAttempts = <String, int>{};

  ProcessingQueue({
    required List<Article> Function() getArticles,
    required ProcessingQueueSave save,
    required ProcessingQueueProcess process,
    required ProcessingQueueEligibility canProcess,
    required ProcessingQueuePrepareRetry prepareRetry,
    int maxAutoRetries = 0,
    ProcessingQueueRetryEligibility? canAutoRetry,
    ProcessingQueueRetryDelay? autoRetryDelay,
  }) : _getArticles = getArticles,
       _save = save,
       _process = process,
       _canProcess = canProcess,
       _prepareRetry = prepareRetry,
       _maxAutoRetries = maxAutoRetries < 0 ? 0 : maxAutoRetries,
       _canAutoRetry = canAutoRetry ?? isRetryableProcessingFailure,
       _autoRetryDelay = autoRetryDelay ?? defaultAutoRetryDelay;

  /// Marks every job durable before starting the worker. This makes a batch
  /// safe to resume even if the process is terminated between two jobs.
  Future<void> enqueueAll(Iterable<Article> articles) async {
    if (_disposed) return;
    _enqueueing = true;
    try {
      for (final article in articles.toList(growable: false)) {
        _resetRetryTracking(article.id);
        await _save(
          article.copyWith(
            processingStatus: ProcessingStatus.pending,
            processingStage: Article.clearValue,
            processingError: Article.clearValue,
          ),
        );
      }
    } finally {
      _enqueueing = false;
    }
    resume();
  }

  Future<void> enqueue(Article article) => enqueueAll([article]);

  /// Rotates terminal Hosted task state before durably re-enqueueing a job.
  Future<void> retry(Article article) async {
    if (_disposed) return;
    _resetRetryTracking(article.id);
    final prepared = await _prepareRetry(article);
    _manualRetryBaseline[prepared.id] = prepared.retryCount;
    // Keep the saved stage when retrying a classification checkpoint.
    // A fresh enqueue still clears stale progress.
    await _save(
      prepared.copyWith(
        processingStatus: ProcessingStatus.pending,
        processingError: Article.clearValue,
      ),
    );
    resume();
  }

  /// Updates whether the app is in the foreground.
  ///
  /// Returning to the foreground wakes jobs whose automatic retries were held
  /// while OS background restrictions prevented completion.
  void setForeground(bool inForeground) {
    if (_disposed) return;
    final wasForeground = _inForeground;
    _inForeground = inForeground;
    if (inForeground) {
      _backgroundRetriedIds.clear();
      _deferredUntilForeground.clear();
      if (!wasForeground) {
        for (final timer in _retryTimers.values) {
          timer.cancel();
        }
        _retryTimers.clear();
        _cooldownIds.clear();
      }
      resume();
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final timer in _retryTimers.values) {
      timer.cancel();
    }
    _retryTimers.clear();
    _cooldownIds.clear();
    _deferredUntilForeground.clear();
    _backgroundRetriedIds.clear();
  }

  /// Re-scans durable state. It is safe to call at startup, after a settings
  /// update, and whenever new articles are added.
  void resume() {
    if (_disposed || _enqueueing) {
      return;
    }
    if (_draining) return;
    _draining = true;
    _drainFuture = _drain();
  }

  Future<void> get whenIdle async {
    while (_draining) {
      await _drainFuture;
    }
  }

  Future<void> _drain() async {
    // A null result defers this job until another resume (e.g. a synced
    // attachment without a local file). Do not spin or block later jobs.
    final deferred = <String>{};
    try {
      while (!_disposed) {
        Article? next;
        for (final article in _getArticles()) {
          final isQueued =
              article.processingStatus == ProcessingStatus.pending ||
              article.processingStatus == ProcessingStatus.processing;
          if (!deferred.contains(article.id) &&
              !_cooldownIds.contains(article.id) &&
              !_deferredUntilForeground.contains(article.id) &&
              !_runningIds.contains(article.id) &&
              isQueued &&
              _canProcess(article)) {
            next = article;
            break;
          }
        }
        if (next == null) return;

        _runningIds.add(next.id);
        try {
          final result = await _process(next);
          if (result == null) {
            deferred.add(next.id);
          } else if (result.processingStatus == ProcessingStatus.completed) {
            _resetRetryTracking(next.id);
          } else if (result.processingStatus == ProcessingStatus.failed) {
            await _maybeScheduleAutoRetry(result);
          }
        } catch (error, stackTrace) {
          AppLog.error(
            'queue',
            'article ${next.id} crashed the queue: $error',
            stackTrace,
          );
          // The pipeline normally persists its own failures. This fallback
          // prevents an unexpected exception from leaving a pending record in
          // an infinite restart loop.
          await _save(
            next.copyWith(
              processingStatus: ProcessingStatus.failed,
              processingError: 'queue: $error',
              lastProcessedAt: DateTime.now(),
            ),
          );
        } finally {
          _runningIds.remove(next.id);
        }
      }
    } finally {
      _draining = false;
      _drainFuture = null;
    }
  }

  Future<void> _maybeScheduleAutoRetry(Article failed) async {
    if (_disposed || _maxAutoRetries <= 0 || !_canAutoRetry(failed)) {
      return;
    }
    final baseline = _manualRetryBaseline[failed.id] ?? 0;
    final inMemory = _inMemoryAutoAttempts[failed.id] ?? 0;
    final attemptsUsed = math.max(
      failed.retryCount >= baseline ? failed.retryCount - baseline : 0,
      inMemory,
    );
    if (attemptsUsed >= _maxAutoRetries) {
      return;
    }

    final nextAttempt = attemptsUsed + 1;
    final prepared = await _prepareRetry(failed);
    if (_disposed) return;

    _inMemoryAutoAttempts[failed.id] = nextAttempt;
    await _save(
      prepared.copyWith(
        processingStatus: ProcessingStatus.pending,
        processingError: Article.clearValue,
      ),
    );
    if (_disposed) return;

    // Allow one quick retry while backgrounded in case background networking
    // works. If that fails while still backgrounded, keep the item pending
    // until foreground resume so remaining retries are not wasted while idle.
    if (!_inForeground && _backgroundRetriedIds.contains(failed.id)) {
      _deferredUntilForeground.add(failed.id);
      return;
    }
    if (!_inForeground) {
      _backgroundRetriedIds.add(failed.id);
    }

    final delay = _autoRetryDelay(nextAttempt);
    if (delay <= Duration.zero) {
      return;
    }

    _cancelScheduledRetry(failed.id);
    _cooldownIds.add(failed.id);
    _retryTimers[failed.id] = Timer(delay, () {
      _retryTimers.remove(failed.id);
      _cooldownIds.remove(failed.id);
      if (!_disposed) resume();
    });
  }

  void _cancelScheduledRetry(String id) {
    _retryTimers.remove(id)?.cancel();
    _cooldownIds.remove(id);
  }

  void _resetRetryTracking(String id) {
    _cancelScheduledRetry(id);
    _deferredUntilForeground.remove(id);
    _backgroundRetriedIds.remove(id);
    _manualRetryBaseline.remove(id);
    _inMemoryAutoAttempts.remove(id);
  }
}
