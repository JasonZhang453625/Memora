import 'dart:async';
import 'dart:collection';
import 'dart:developer' as developer;
import 'dart:io' show File, Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';
import 'package:uuid/uuid.dart';

import '../../data/models/passage.dart';
import '../../data/models/source_platform.dart';
import '../../data/services/attachment_store.dart';
import '../../data/services/image_mime_utils.dart';
import '../../data/services/local_image_importer.dart';
import '../../data/services/note_importer.dart';
import '../../shared/providers/locale_provider.dart';
import '../../shared/providers/passage_providers.dart';
import '../../shared/providers/pipeline_provider.dart';
import '../../shared/providers/settings_providers.dart';
import '../../shared/utils/app_log.dart';
import '../../shared/utils/snackbar_helpers.dart';
import '../../shared/utils/url_helpers.dart';
import 'share_save_sheet.dart';

/// Handles share intents (URLs, images, PDFs, backup files) received from other
/// apps.
///
/// Mounted at the app root (inside [GlassToasterOverlay] and above routes) so
/// share intake stays active across navigation and cold/warm resumes. Pass
/// [navigatorKey] when mounted above the [Navigator] so modal sheets open on
/// the root navigator.
class ShareHandler extends ConsumerStatefulWidget {
  final Widget child;
  final bool? receiveIntents;
  final bool? useAndroidNativeChannel;
  final GlobalKey<NavigatorState>? navigatorKey;

  const ShareHandler({
    super.key,
    required this.child,
    this.receiveIntents,
    this.useAndroidNativeChannel,
    this.navigatorKey,
  });

  @override
  ConsumerState<ShareHandler> createState() => _ShareHandlerState();
}

class _ShareHandlerState extends ConsumerState<ShareHandler>
    with WidgetsBindingObserver {
  static const _androidShareChannel = MethodChannel('app.memora/share');
  static const _androidShareEvents = EventChannel('app.memora/share_events');

  StreamSubscription<List<SharedMediaFile>>? _shareSub;
  StreamSubscription<dynamic>? _androidShareSub;
  final Queue<List<SharedMediaFile>> _pendingShares = Queue();
  bool _sheetOpen = false;
  bool _uiReady = false;
  bool _drainingShares = false;
  bool _drainScheduled = false;
  bool _syncingAndroidShares = false;
  bool _resyncAndroidShares = false;
  AppLifecycleState? _lifecycleState;

  bool get _receivesIntents =>
      widget.receiveIntents ??
      (!kIsWeb && (Platform.isAndroid || Platform.isIOS));

  bool get _usesAndroidNativeChannel =>
      widget.useAndroidNativeChannel ?? (!kIsWeb && Platform.isAndroid);

  bool get _isAppResumed {
    final state = _lifecycleState ?? WidgetsBinding.instance.lifecycleState;
    return state == null || state == AppLifecycleState.resumed;
  }

  bool get _canPresentShare =>
      mounted && _uiReady && _isAppResumed && !_sheetOpen;

  BuildContext? get _presentationContext {
    final navKey = widget.navigatorKey;
    if (navKey != null) {
      final navContext = navKey.currentContext;
      return (navContext != null && navContext.mounted) ? navContext : null;
    }
    return mounted ? context : null;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _lifecycleState = WidgetsBinding.instance.lifecycleState;
    if (_receivesIntents) {
      if (_usesAndroidNativeChannel) {
        _listenForAndroidShares();
        unawaited(_syncPendingAndroidShares());
      } else {
        _listenForShareIntents();
        unawaited(_handleInitialShare());
        unawaited(_handleInitialBackupFile());
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _uiReady = true;
        unawaited(_drainSharedMediaQueue());
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _shareSub?.cancel();
    _androidShareSub?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _lifecycleState = state;
    if (state != AppLifecycleState.resumed) return;
    if (_receivesIntents && _usesAndroidNativeChannel) {
      unawaited(_syncPendingAndroidShares());
    }
    _scheduleDrain();
  }

  // ── Android native buffered share channel ──

  void _listenForAndroidShares() {
    _androidShareSub = _androidShareEvents.receiveBroadcastStream().listen(
      (_) {
        unawaited(_syncPendingAndroidShares());
      },
      onError: (Object error, StackTrace stackTrace) {
        developer.log(
          'android share event stream failed',
          name: 'memora.share',
          error: error,
          stackTrace: stackTrace,
        );
      },
    );
  }

  Future<void> _syncPendingAndroidShares() async {
    if (!mounted) return;
    if (_syncingAndroidShares) {
      _resyncAndroidShares = true;
      return;
    }
    _syncingAndroidShares = true;
    try {
      do {
        _resyncAndroidShares = false;
        final rawBatches = await _androidShareChannel
            .invokeMethod<List<dynamic>>('drainPendingShares');
        if (!mounted) return;
        if (rawBatches == null || rawBatches.isEmpty) continue;
        for (final rawBatch in rawBatches) {
          final parsed = _parseNativeShareBatch(rawBatch);
          if (parsed.isNotEmpty) {
            _enqueueSharedMedia(parsed);
          }
        }
      } while (_resyncAndroidShares && mounted);
    } catch (error, stackTrace) {
      developer.log(
        'failed to drain pending android shares',
        name: 'memora.share',
        error: error,
        stackTrace: stackTrace,
      );
    } finally {
      _syncingAndroidShares = false;
    }
  }

  List<SharedMediaFile> _parseNativeShareBatch(dynamic rawBatch) {
    if (rawBatch is! List) return const [];
    final items = <SharedMediaFile>[];
    for (final rawItem in rawBatch) {
      if (rawItem is! Map) continue;
      final path = rawItem['path']?.toString();
      if (path == null || path.isEmpty) continue;
      final mimeType = rawItem['mimeType']?.toString();
      final typeStr = rawItem['type']?.toString();
      items.add(
        SharedMediaFile(
          path: path,
          type: _parseSharedMediaType(typeStr),
          mimeType: mimeType,
        ),
      );
    }
    return items;
  }

  SharedMediaType _parseSharedMediaType(String? raw) {
    switch (raw) {
      case 'image':
        return SharedMediaType.image;
      case 'video':
        return SharedMediaType.video;
      case 'url':
        return SharedMediaType.url;
      case 'file':
        return SharedMediaType.file;
      case 'text':
      default:
        return SharedMediaType.text;
    }
  }

  // ── Cold-start share (non-Android / plugin fallback) ──

  Future<void> _handleInitialShare() async {
    try {
      final initial = await ReceiveSharingIntent.instance.getInitialMedia();
      _enqueueSharedMedia(initial);
    } catch (error, stackTrace) {
      developer.log(
        'failed to read initial share intent',
        name: 'memora.share',
        error: error,
        stackTrace: stackTrace,
      );
    } finally {
      try {
        await ReceiveSharingIntent.instance.reset();
      } catch (error, stackTrace) {
        developer.log(
          'failed to reset initial share intent',
          name: 'memora.share',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
  }

  // ── Cold-start backup file (ACTION_VIEW .json) ──

  Future<void> _handleInitialBackupFile() async {
    try {
      const channel = MethodChannel('app.articlehub/backup');
      final path = await channel.invokeMethod<String>('getInitialBackupFile');
      if (path != null && path.isNotEmpty && mounted) {
        await _handleBackupFile(path);
      }
    } catch (error, stackTrace) {
      AppLog.warn('share.initialBackup', error, stackTrace);
    }
  }

  // ── Warm share (non-Android / plugin fallback) ──

  void _listenForShareIntents() {
    _shareSub = ReceiveSharingIntent.instance.getMediaStream().listen(
      (media) {
        _enqueueSharedMedia(media);
      },
      onError: (Object error, StackTrace stackTrace) {
        developer.log(
          'share intent stream failed',
          name: 'memora.share',
          error: error,
          stackTrace: stackTrace,
        );
      },
    );
  }

  void _enqueueSharedMedia(List<SharedMediaFile> media) {
    if (media.isEmpty || !mounted) return;
    _pendingShares.add(List.unmodifiable(media));
    if (_canPresentShare) {
      unawaited(_drainSharedMediaQueue());
    } else {
      _scheduleDrain();
    }
  }

  void _scheduleDrain() {
    if (!mounted || _pendingShares.isEmpty) return;
    if (_drainScheduled) return;
    _drainScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _drainScheduled = false;
      if (!mounted) return;
      unawaited(_drainSharedMediaQueue());
    });
    // addPostFrameCallback does not request a frame on its own; without this,
    // an idle app resuming from background may never run the callback until
    // the user touches the screen.
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _drainSharedMediaQueue() async {
    if (_drainingShares || !_canPresentShare || _pendingShares.isEmpty) return;
    if (_presentationContext == null) {
      _scheduleDrain();
      return;
    }
    _drainingShares = true;
    try {
      while (_pendingShares.isNotEmpty && _canPresentShare) {
        if (_presentationContext == null) {
          _scheduleDrain();
          break;
        }
        final media = _pendingShares.removeFirst();
        try {
          await _handleSharedMedia(media);
        } catch (error, stackTrace) {
          developer.log(
            'shared media handling failed',
            name: 'memora.share',
            error: error,
            stackTrace: stackTrace,
          );
        }
      }
    } finally {
      _drainingShares = false;
      if (_pendingShares.isNotEmpty && _canPresentShare) {
        _scheduleDrain();
      }
    }
  }

  Future<void> _handleSharedMedia(List<SharedMediaFile> media) async {
    for (final file in media) {
      if (file.path.endsWith('.json') &&
          !RegExp(r'https?://', caseSensitive: false).hasMatch(file.path)) {
        await _handleBackupFile(file.path);
        return;
      }
    }

    // Prefer local PDF files for import.
    for (final file in media) {
      final path = file.path;
      final mime = file.mimeType;
      final looksPdf =
          (mime != null && mime == 'application/pdf') || isPdfPath(path);
      if (!looksPdf) continue;
      // Skip if path is actually a URL string.
      if (path.startsWith('http://') || path.startsWith('https://')) continue;
      await _saveSharedPdf(path);
      return;
    }

    final sharedImages = <LocalImageCandidate>[];
    for (final file in media) {
      final path = file.path;
      if (path.startsWith('http://') || path.startsWith('https://')) continue;
      var mime = (file.mimeType ?? mimeFromPath(path))?.toLowerCase();
      if (mime == 'image/jpg') {
        mime = 'image/jpeg';
      } else if (mime == null || mime == 'image/*') {
        mime = await detectSupportedImageMimeFromFile(path) ?? mimeFromPath(path);
      }
      if (mime == null ||
          !supportedImageUnderstandingMimeTypes.contains(mime)) {
        continue;
      }
      sharedImages.add(
        LocalImageCandidate(
          path: path,
          fileName: path.replaceAll('\\', '/').split('/').last,
          mimeType: mime,
        ),
      );
    }
    if (sharedImages.isNotEmpty) {
      await _saveSharedImages(sharedImages);
      return;
    }

    final url = _extractUrlFromMedia(media);
    if (url != null) await _promptSave(url);
  }

  Future<void> _saveSharedImages(List<LocalImageCandidate> images) async {
    final navContext = _presentationContext;
    if (!mounted || navContext == null || _sheetOpen) return;
    final s = ref.read(stringsProvider);
    final selected = images.take(maxImagesPerMemory).toList();
    if (images.length > maxImagesPerMemory) {
      showAppSnackBar(context, message: s.imageSelectionLimit);
    }
    _sheetOpen = true;
    try {
      final result = await ShareSaveSheet.showImages(
        navContext,
        selected.length,
      );
      if (result == null || !mounted) return;
      final prepared = await NoteImporter().prepare(
        images: selected,
        link: '',
        title: '',
        customTitle: false,
        text: result.notes,
        tags: const [],
      );
      await ref.read(articlesProvider.notifier).add(prepared);
      if (mounted) showAppSnackBar(context, message: s.savedProcessing);
    } catch (error) {
      if (mounted) {
        showAppSnackBar(context, message: '${s.fileReadError}: $error');
      }
    } finally {
      _sheetOpen = false;
    }
  }

  Future<void> _saveSharedPdf(String path) async {
    if (!mounted) return;
    final s = ref.read(stringsProvider);
    if (_sheetOpen) return;
    _sheetOpen = true;
    try {
      showAppSnackBar(context, message: s.pdfExtracting);
      final prepared = await NoteImporter().prepare(
        link: '',
        text: '',
        title: '',
        customTitle: false,
        tags: const [],
        documents: [(path: path, name: File(path).uri.pathSegments.last)],
      );
      await ref.read(articlesProvider.notifier).add(prepared);
      if (!mounted) return;
      showAppSnackBar(context, message: s.savedProcessing);
    } catch (e) {
      if (mounted) {
        showAppSnackBar(context, message: '${s.fileReadError}: $e');
      }
    } finally {
      _sheetOpen = false;
    }
  }

  // ── Backup import ──

  Future<void> _handleBackupFile(String path) async {
    if (!mounted) return;
    try {
      final backup = ref.read(backupServiceProvider);
      final result = await backup.importBackupFromFile(path);
      if (result != null && mounted) {
        ref.invalidate(articlesProvider);
        ref.invalidate(settingsProvider);
        final s = ref.read(stringsProvider);
        showAppSnackBar(
          context,
          message: '${s.imported} ${result.articles} ${s.nWithoutSummary}',
        );
      }
      final file = File(path);
      if (file.existsSync()) {
        await file.delete();
      }
    } catch (error, stackTrace) {
      AppLog.warn('share.importBackup', error, stackTrace);
      if (mounted) {
        showAppSnackBar(context, message: 'Failed to import backup file');
      }
    }
  }

  // ── URL extraction from shared media ──

  String? _extractUrlFromMedia(List<SharedMediaFile> media) {
    for (final file in media) {
      for (final raw in [file.path, file.message]) {
        final text = raw?.trim();
        if (text == null || text.isEmpty) continue;
        final url = sharedUrl(text);
        if (url != null) return url;
      }
    }
    return null;
  }

  // ── Share prompt + save ──

  Future<void> _promptSave(String url) async {
    final navContext = _presentationContext;
    final s = ref.read(stringsProvider);
    final cleaned = cleanUrl(url);
    if (!isValidUrl(cleaned) || !mounted || navContext == null) return;

    final existing = ref.read(articlesProvider).valueOrNull;
    final duplicate = existing?.where((a) => a.url == cleaned).firstOrNull;
    if (duplicate != null) {
      showAppSnackBar(
        context,
        message: '${s.alreadySaved}: ${duplicate.title}',
      );
      return;
    }

    if (_sheetOpen) return;
    _sheetOpen = true;
    try {
      final result = await ShareSaveSheet.show(navContext, cleaned);
      if (result == null || !mounted) return;
      await _saveShared(cleaned, result);
    } finally {
      _sheetOpen = false;
    }
  }

  Future<void> _saveShared(String cleaned, ShareSaveResult result) async {
    final s = ref.read(stringsProvider);

    final article = Article(
      id: const Uuid().v4(),
      url: cleaned,
      title: extractDomain(cleaned),
      source: SourcePlatform.fromUrl(cleaned),
      notes: result.notes,
      processingStatus: ProcessingStatus.pending,
    );

    await ref.read(articlesProvider.notifier).add(article);

    if (!mounted) return;
    showAppSnackBar(context, message: s.savedProcessing);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
