import 'dart:async';
import 'dart:math' as math;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../data/services/note_importer.dart';
import '../../data/models/source_platform.dart';
import '../../data/services/metadata_service.dart';
import '../../data/services/local_image_importer.dart';
import '../../data/services/attachment_store.dart';
import '../../shared/providers/passage_providers.dart';
import '../../shared/providers/locale_provider.dart';
import '../../shared/utils/url_helpers.dart';
import '../../shared/utils/snackbar_helpers.dart';
import '../../shared/widgets/animated_dropdown.dart';
import '../../shared/widgets/glass_surface.dart';
import '../../shared/widgets/memora_wave.dart';
import 'add_memory_transition.dart';
import 'widgets/url_input_field.dart';
import 'widgets/tag_input.dart';
import 'widgets/draft_attachments.dart';

class AddArticleScreen extends ConsumerStatefulWidget {
  /// Optional URL to pre-fill (e.g. detected from the clipboard).
  final String? initialUrl;

  /// Lets the underlying library prepare the destination before the pop.
  final ValueChanged<String>? onSaved;

  const AddArticleScreen({super.key, this.initialUrl, this.onSaved});

  @override
  ConsumerState<AddArticleScreen> createState() => _AddArticleScreenState();
}

enum _SaveState { idle, saving, saved }

class _AddArticleScreenState extends ConsumerState<AddArticleScreen> {
  final _formKey = GlobalKey<FormState>();
  final _urlController = TextEditingController();
  final _titleController = TextEditingController();
  final _notesController = TextEditingController();
  final _tagController = TextEditingController();
  final _metadataService = MetadataService();

  List<String> _tags = [];
  SourcePlatform _detectedPlatform = SourcePlatform.web;
  String? _fetchedCoverUrl;
  bool _fetchingMetadata = false;
  _SaveState _saveState = _SaveState.idle;
  bool get _saving => _saveState != _SaveState.idle;
  bool _expanded = false;
  bool _hasBody = false;
  final List<PlatformFile> _files = [];
  String? _automaticTitle;
  bool get _hasAttachment => _files.isNotEmpty || _selectedImages.isNotEmpty;
  Timer? _fetchDebounce;
  String _lastFetchedUrl = '';
  String? _selectedFolderId;
  final List<PlatformFile> _selectedImages = [];
  bool _picking = false;

  @override
  void initState() {
    super.initState();
    final initial = widget.initialUrl?.trim();
    if (initial != null && initial.isNotEmpty) {
      _urlController.text = initial;
      _detectedPlatform = SourcePlatform.fromUrl(initial);
      _fetchMetadata(cleanUrl(initial));
    }
  }

  @override
  void dispose() {
    _fetchDebounce?.cancel();
    _urlController.dispose();
    _titleController.dispose();
    _notesController.dispose();
    _tagController.dispose();
    _metadataService.dispose();
    super.dispose();
  }

  void _onUrlChanged(String url) {
    setState(() {
      _detectedPlatform = SourcePlatform.fromUrl(url);
      if (_titleController.text == _automaticTitle) _titleController.clear();
      _automaticTitle = null;
      _fetchedCoverUrl = null;
      _lastFetchedUrl = '';
      _fetchingMetadata = false;
    });
    _fetchDebounce?.cancel();
    final cleaned = cleanUrl(url.trim());
    if (isValidUrl(cleaned) && cleaned != _lastFetchedUrl) {
      _fetchDebounce = Timer(const Duration(milliseconds: 600), () {
        _fetchMetadata(cleaned);
      });
    }
  }

  Future<void> _fetchMetadata(String url) async {
    _lastFetchedUrl = url;
    setState(() => _fetchingMetadata = true);
    try {
      final meta = await _metadataService.fetch(url);
      if (!mounted || url != _lastFetchedUrl) return;
      if (meta.title != null && _titleController.text.trim().isEmpty) {
        _automaticTitle = meta.title;
        _titleController.text = meta.title!;
      }
      if (meta.imageUrl != null) {
        setState(() => _fetchedCoverUrl = meta.imageUrl);
      }
    } catch (_) {
      // Metadata fetch is best-effort; the user can still save manually.
    } finally {
      if (mounted && url == _lastFetchedUrl) {
        setState(() => _fetchingMetadata = false);
      }
    }
  }

  Future<void> _save() async {
    if (_saving || _picking) return;
    if (!_formKey.currentState!.validate()) return;
    final body = _notesController.text;
    final url = cleanUrl(_urlController.text);
    if (!_hasAttachment && url.isEmpty && body.trim().isEmpty) {
      final s = ref.read(stringsProvider);
      showAppSnackBar(
        context,
        message: s.isChinese
            ? '请粘贴链接、输入内容或添加附件'
            : 'Add a link, text or attachment.',
      );
      return;
    }
    final tag = _tagController.text.trim();
    if (tag.isNotEmpty && !_tags.contains(tag)) _tags = [..._tags, tag];
    _tagController.clear();
    FocusScope.of(context).unfocus();
    _fetchDebounce?.cancel();
    setState(() => _saveState = _SaveState.saving);

    final String savedId;
    try {
      final title = _titleController.text.trim();
      final notifier = ref.read(articlesProvider.notifier);
      final article = await NoteImporter().prepare(
        link: url,
        text: body,
        title: title,
        customTitle: title.isNotEmpty && title != _automaticTitle,
        tags: List.of(_tags),
        coverImageUrl: _fetchedCoverUrl,
        folderId: _selectedFolderId,
        images: [
          for (final file in _selectedImages)
            LocalImageCandidate(
              path: file.path!,
              fileName: file.name,
              mimeType: mimeFromPath(file.name)!,
            ),
        ],
        documents: [
          for (final file in _files) (path: file.path!, name: file.name),
        ],
      );
      await notifier.add(article);
      savedId = article.id;
    } catch (e) {
      if (!mounted) return;
      setState(() => _saveState = _SaveState.idle);
      final s = ref.read(stringsProvider);
      showAppSnackBar(context, message: '${s.saveFailed}: $e');
      return;
    }
    if (!mounted) return;
    widget.onSaved?.call(savedId);
    unawaited(HapticFeedback.lightImpact());
    setState(() => _saveState = _SaveState.saved);
    if (MediaQuery.disableAnimationsOf(context)) _finishSave();
  }

  void _finishSave() {
    if (ModalRoute.isCurrentOf(context) == true) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _pickAttachments({required bool images}) async {
    if (_picking || _saving) return;
    final s = ref.read(stringsProvider);
    if (kIsWeb) {
      showAppSnackBar(
        context,
        message: s.isChinese
            ? '网页版暂不支持导入本地附件'
            : 'Local attachments are unavailable on the web.',
      );
      return;
    }
    final target = images ? _selectedImages : _files;
    final extensions = images
        ? const ['png', 'jpg', 'jpeg', 'gif', 'webp']
        : const ['txt', 'md', 'pdf'];
    FocusScope.of(context).unfocus();
    setState(() => _picking = true);
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: extensions,
        allowMultiple: true,
      );
      if (!mounted || result == null) return;
      final paths = target.map((file) => file.path).toSet();
      final additions = <PlatformFile>[];
      var rejected = false;
      for (final file in result.files) {
        if (file.path == null ||
            file.path!.isEmpty ||
            mimeFromPath(file.name) == null ||
            !extensions.contains(file.extension?.toLowerCase())) {
          rejected = true;
          continue;
        }
        if (paths.add(file.path)) additions.add(file);
      }
      final available = images
          ? maxImagesPerMemory - target.length
          : additions.length;
      if (additions.length > available) {
        showAppSnackBar(context, message: s.imageSelectionLimit);
      } else if (rejected) {
        showAppSnackBar(context, message: s.fileReadError);
      }
      setState(() => target.addAll(additions.take(available)));
    } catch (_) {
      if (mounted) showAppSnackBar(context, message: s.fileReadError);
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  void _reorderImages(int oldIndex, int newIndex) {
    setState(() {
      if (newIndex > oldIndex) newIndex -= 1;
      final item = _selectedImages.removeAt(oldIndex);
      _selectedImages.insert(newIndex, item);
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(stringsProvider);
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final ink = dark ? theme.colorScheme.onSurface : const Color(0xff081e45);
    final muted = dark
        ? theme.colorScheme.onSurfaceVariant
        : const Color(0xff52617c);
    const cyan = Color(0xff00bff7);
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    final detailsDuration = reducedMotion
        ? Duration.zero
        : Duration(milliseconds: _expanded ? 260 : 200);
    final hasUrl = _urlController.text.trim().isNotEmpty;
    final panel = BoxDecoration(
      color: dark
          ? theme.colorScheme.surfaceContainer
          : const Color(0xd9fcfcff),
      borderRadius: BorderRadius.circular(19),
      border: Border.all(
        color: dark ? Colors.white12 : const Color(0xffe2ebf6),
      ),
      boxShadow: const [
        BoxShadow(
          color: Color(0x0b375e96),
          blurRadius: 14,
          offset: Offset(0, 6),
        ),
      ],
    );
    final hint = theme.textTheme.bodyLarge!.copyWith(
      fontSize: 16,
      fontWeight: FontWeight.w500,
      color: muted,
    );
    final plainNote = !hasUrl && !_hasAttachment && _hasBody;
    final manual =
        _tags.isNotEmpty ||
        _selectedFolderId != null ||
        (_titleController.text.trim().isNotEmpty &&
            _titleController.text != _automaticTitle);
    final composer = Scaffold(
      backgroundColor: AddMemoryTransition.background(theme),
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        toolbarHeight: 72,
        leadingWidth: 64,
        foregroundColor: ink,
        leading: const BackButton(),
        centerTitle: false,
        titleSpacing: 10,
        title: Text(
          s.addArticle,
          style: TextStyle(
            color: ink,
            fontSize: 23,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      body: _ComposerBody(
        child: Column(
          children: [
            Expanded(
              child: LayoutBuilder(
                builder: (context, viewportConstraints) {
                  final minNoteHeight = _hasAttachment
                      ? 84.0
                      : MediaQuery.sizeOf(context).height < 700
                      ? 120.0
                      : 158.0;
                  // Reserve space for scroll padding, URL field, note toolbar,
                  // AI hint row, and collapsed Title/Tags/Folder selector so
                  // the note box stops growing right above the Save button.
                  final maxNoteHeight = math.max(
                    minNoteHeight,
                    viewportConstraints.maxHeight -
                        292.0 -
                        (_selectedImages.isEmpty ? 0 : 112) -
                        _files.length * 56,
                  );
                  return SingleChildScrollView(
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                    child: Form(
                      key: _formKey,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Container(
                            constraints: const BoxConstraints(minHeight: 62),
                            decoration: panel,
                            padding: const EdgeInsets.fromLTRB(14, 5, 9, 5),
                            alignment: Alignment.center,
                            child: Theme(
                              data: theme.copyWith(
                                iconTheme: IconThemeData(color: ink),
                                textTheme: theme.textTheme.copyWith(
                                  bodyLarge: hint,
                                ),
                              ),
                              child: UrlInputField(
                                controller: _urlController,
                                onChanged: _onUrlChanged,
                                detectedPlatform: _detectedPlatform,
                                onPasteError: () {
                                  if (mounted) {
                                    showAppSnackBar(
                                      context,
                                      message: s.clipboardReadError,
                                    );
                                  }
                                },
                              ),
                            ),
                          ),
                          const SizedBox(height: 14),
                          Container(
                            decoration: panel,
                            padding: const EdgeInsets.fromLTRB(9, 18, 9, 3),
                            child: Column(
                              children: [
                                ConstrainedBox(
                                  constraints: BoxConstraints(
                                    minHeight: minNoteHeight,
                                    maxHeight: maxNoteHeight,
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                    ),
                                    child: TextField(
                                      controller: _notesController,
                                      onChanged: (text) {
                                        final hasBody = text.trim().isNotEmpty;
                                        if (hasBody != _hasBody) {
                                          setState(() => _hasBody = hasBody);
                                        }
                                      },
                                      minLines: _hasAttachment
                                          ? 3
                                          : MediaQuery.sizeOf(context).height <
                                                700
                                          ? 5
                                          : 6,
                                      maxLines: null,
                                      textAlignVertical: TextAlignVertical.top,
                                      cursorColor: cyan,
                                      style: TextStyle(
                                        fontSize: 17,
                                        color: ink,
                                      ),
                                      decoration: InputDecoration(
                                        isCollapsed: true,
                                        filled: false,
                                        border: InputBorder.none,
                                        enabledBorder: InputBorder.none,
                                        focusedBorder: InputBorder.none,
                                        errorBorder: InputBorder.none,
                                        focusedErrorBorder: InputBorder.none,

                                        hintText: hasUrl || _hasAttachment
                                            ? (s.isChinese
                                                  ? '写下你想记住的内容（可选）…'
                                                  : 'Add an optional note…')
                                            : s.isChinese
                                            ? '写下你想记住的内容…'
                                            : 'Write what you want to remember…',
                                        hintStyle: hint.copyWith(fontSize: 17),
                                      ),
                                    ),
                                  ),
                                ),
                                if (_hasAttachment)
                                  DraftAttachments(
                                    images: _selectedImages,
                                    documents: _files,
                                    onRemove: (file) => setState(() {
                                      _selectedImages.remove(file);
                                      _files.remove(file);
                                    }),
                                    onReorder: _reorderImages,
                                  ),
                                Row(
                                  children: [
                                    IconButton(
                                      tooltip: s.selectImages,
                                      onPressed:
                                          _saving ||
                                              _picking ||
                                              _selectedImages.length >=
                                                  maxImagesPerMemory
                                          ? null
                                          : () =>
                                                _pickAttachments(images: true),
                                      icon: const Icon(Icons.image_outlined),
                                      color: ink,
                                    ),
                                    IconButton(
                                      tooltip: s.importFile,
                                      onPressed: _saving || _picking
                                          ? null
                                          : () =>
                                                _pickAttachments(images: false),
                                      icon: const Icon(
                                        Icons.attach_file_rounded,
                                      ),
                                      color: ink,
                                    ),
                                    if (_hasAttachment)
                                      Expanded(
                                        child: Text(
                                          [
                                            if (_selectedImages.isNotEmpty)
                                              s.isChinese
                                                  ? '图片 ${_selectedImages.length}/$maxImagesPerMemory'
                                                  : 'Photos ${_selectedImages.length}/$maxImagesPerMemory',
                                            if (_files.isNotEmpty)
                                              s.isChinese
                                                  ? '文件 ${_files.length}'
                                                  : 'Files ${_files.length}',
                                          ].join(' · '),
                                          textAlign: TextAlign.end,
                                          style: theme.textTheme.bodySmall
                                              ?.copyWith(color: muted),
                                        ),
                                      ),
                                    const SizedBox(width: 8),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(7, 16, 7, 22),
                            child: Row(
                              children: [
                                if (plainNote)
                                  const Icon(
                                    Icons.article_outlined,
                                    size: 22,
                                    color: cyan,
                                  )
                                else
                                  CustomPaint(
                                    size: const Size.square(26),
                                    painter: MemoraWavePainter(
                                      const AlwaysStoppedAnimation(0),
                                      theme.colorScheme,
                                      (_) => const WaveFrame(
                                        WaveForm.crest,
                                        WaveForm.crest,
                                        0,
                                        0,
                                      ),
                                    ),
                                  ),
                                SizedBox(width: plainNote ? 11 : 7),
                                Expanded(
                                  child: Text(
                                    s.isChinese
                                        ? (plainNote
                                              ? '文字按原样保存。'
                                              : 'AI 自动总结链接和附件。')
                                        : (plainNote
                                              ? 'Your text is saved as written.'
                                              : 'AI summarizes links and files.'),
                                    style: TextStyle(
                                      fontSize: 14,
                                      color: muted,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          DecoratedBox(
                            decoration: panel,
                            child: Column(
                              children: [
                                Material(
                                  color: Colors.transparent,
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(19),
                                    onTap: () {
                                      FocusScope.of(context).unfocus();
                                      setState(() => _expanded = !_expanded);
                                    },
                                    child: Container(
                                      constraints: const BoxConstraints(
                                        minHeight: 54,
                                      ),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 14,
                                        vertical: 10,
                                      ),
                                      child: Row(
                                        children: [
                                          Icon(
                                            Icons.tune_rounded,
                                            size: 23,
                                            color: ink,
                                          ),
                                          const SizedBox(width: 16),
                                          Expanded(
                                            child: Text(
                                              s.isChinese
                                                  ? '标题、标签与文件夹'
                                                  : 'Title, tags & folder',
                                              style: TextStyle(
                                                fontSize: 16,
                                                fontWeight: FontWeight.w700,
                                                color: ink,
                                              ),
                                            ),
                                          ),
                                          if (!manual && !plainNote)
                                            AnimatedOpacity(
                                              duration: detailsDuration,
                                              opacity: _expanded ? 0 : 1,
                                              child: Text(
                                                s.isChinese ? '自动整理' : 'Auto',
                                                style: TextStyle(
                                                  fontSize: 14,
                                                  color: muted,
                                                ),
                                              ),
                                            ),
                                          const SizedBox(width: 6),
                                          AnimatedRotation(
                                            turns: _expanded ? .5 : 0,
                                            duration: detailsDuration,
                                            curve: Curves.easeInOutCubic,
                                            child: Icon(
                                              Icons.keyboard_arrow_down,
                                              color: muted,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                                TweenAnimationBuilder<double>(
                                  tween: Tween(end: _expanded ? 1.0 : 0.0),
                                  duration: detailsDuration,
                                  curve: Curves.easeInOutCubic,
                                  builder: (context, value, child) {
                                    if (value == 0 && !_expanded) {
                                      return const SizedBox.shrink();
                                    }
                                    return ClipRect(
                                      child: Align(
                                        alignment: Alignment.topCenter,
                                        heightFactor: value,
                                        child: IgnorePointer(
                                          ignoring: !_expanded,
                                          child: Opacity(
                                            opacity: value,
                                            child: child,
                                          ),
                                        ),
                                      ),
                                    );
                                  },
                                  child: Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                      14,
                                      8,
                                      14,
                                      16,
                                    ),
                                    child: Column(
                                      children: [
                                        TextFormField(
                                          controller: _titleController,
                                          decoration: InputDecoration(
                                            labelText: s.title,
                                            hintText: _fetchingMetadata
                                                ? s.fetchingTitle
                                                : s.enterTitle,
                                          ),
                                        ),
                                        const SizedBox(height: 16),
                                        TagInput(
                                          controller: _tagController,
                                          tags: _tags,
                                          onAdd: (tag) {
                                            if (!_tags.contains(tag)) {
                                              setState(
                                                () => _tags = [..._tags, tag],
                                              );
                                            }
                                          },
                                          onRemove: (tag) => setState(
                                            () => _tags = _tags
                                                .where((t) => t != tag)
                                                .toList(),
                                          ),
                                        ),
                                        const SizedBox(height: 16),
                                        _FolderDropdown(
                                          autoFile: hasUrl || _hasAttachment,
                                          selectedFolderId: _selectedFolderId,
                                          onChanged: (id) => setState(
                                            () => _selectedFolderId = id,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(15, 8, 15, 16),
              child: SizedBox(
                width: double.infinity,
                child: GlassButton(
                  material: GlassMaterial.tinted,
                  tintColor: cyan,
                  foregroundColor: Colors.white,
                  size: GlassButtonSize.xl,
                  dimension:
                      (MediaQuery.textScalerOf(context).scale(17) * 1.4 + 20)
                          .clamp(54.0, double.infinity)
                          .toDouble(),
                  pull: false,
                  swell: !reducedMotion,
                  disabledOpacity: 1,
                  padding: EdgeInsets.zero,
                  onPressed: _saving || _picking ? null : _save,
                  child: _SaveFeedback(
                    state: _saveState,
                    onConfirmed: _finishSave,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    // Hold the route only during the local write. The user can leave as
    // soon as the note is safe, independently of any background AI work.
    return PopScope<void>(
      canPop: _saveState != _SaveState.saving,
      child: AbsorbPointer(absorbing: _saving, child: composer),
    );
  }
}

class _ComposerBody extends StatelessWidget {
  const _ComposerBody({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final content = SafeArea(top: false, child: child);
    final animation = ModalRoute.of(context)?.animation;
    if (animation == null || MediaQuery.disableAnimationsOf(context)) {
      return content;
    }
    return AnimatedBuilder(
      animation: animation,
      child: content,
      builder: (context, child) => Transform.translate(
        offset: Offset(
          0,
          12 * (1 - AddMemoryTransition.contentCurve.transform(animation.value)),
        ),
        child: child,
      ),
    );
  }
}

class _SaveFeedback extends ConsumerWidget {
  final _SaveState state;
  final VoidCallback onConfirmed;

  const _SaveFeedback({required this.state, required this.onConfirmed});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(stringsProvider);
    final saved = state == _SaveState.saved;
    final label = switch (state) {
      _SaveState.idle => s.saveArticle,
      _SaveState.saving => s.saveAnswerSaving,
      _SaveState.saved => s.isChinese ? '已保存' : 'Saved',
    };
    final still = MediaQuery.disableAnimationsOf(context);
    final content = Semantics(
      liveRegion: state != _SaveState.idle,
      label: label,
      excludeSemantics: true,
      child: AnimatedSwitcher(
        duration: still ? Duration.zero : const Duration(milliseconds: 160),
        reverseDuration: still
            ? Duration.zero
            : const Duration(milliseconds: 90),
        switchInCurve: Curves.easeOutCubic,
        transitionBuilder: (child, animation) => FadeTransition(
          opacity: animation,
          child: SlideTransition(
            position: Tween(
              begin: const Offset(0, .16),
              end: Offset.zero,
            ).animate(animation),
            child: child,
          ),
        ),
        child: Row(
          key: ValueKey(state),
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (state == _SaveState.saving)
              const MemoraWave(
                form: WaveForm.crest,
                size: 24,
                ink: Colors.white,
              )
            else
              Icon(
                saved
                    ? Icons.bookmark_added_rounded
                    : Icons.bookmark_border_rounded,
                size: 24,
              ),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                label,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
      ),
    );
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0.0, end: saved ? 1.0 : 0.0),
      duration: still ? Duration.zero : const Duration(milliseconds: 330),
      onEnd: saved ? onConfirmed : null,
      child: SizedBox.expand(child: content),
      builder: (context, progress, child) => ClipRRect(
        borderRadius: BorderRadius.circular(99),
        child: CustomPaint(painter: _SaveWave(progress), child: child),
      ),
    );
  }
}

/// A single, tapering crest passes behind the confirmation on local commit.
class _SaveWave extends CustomPainter {
  const _SaveWave(this.progress);
  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    if (progress == 0 || progress == 1) return;
    final x =
        size.width * (1.55 * Curves.easeOutQuad.transform(progress) - .25);
    final h = size.height;
    final path = Path()
      ..moveTo(0, h)
      ..lineTo(0, 0)
      ..lineTo(x + h * .55, 0)
      ..cubicTo(x, .1 * h, x + .25 * h, h, x - .6 * h, h)
      ..close();
    canvas.drawPath(
      path,
      Paint()..color = Colors.white.withValues(alpha: .32 * (1 - progress)),
    );
  }

  @override
  bool shouldRepaint(_SaveWave old) => old.progress != progress;
}

class _FolderDropdown extends ConsumerWidget {
  final bool autoFile;
  final String? selectedFolderId;
  final ValueChanged<String?> onChanged;

  const _FolderDropdown({
    required this.autoFile,
    required this.selectedFolderId,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final foldersAsync = ref.watch(foldersProvider);
    final s = ref.watch(stringsProvider);

    return foldersAsync.when(
      loading: () => const SizedBox.shrink(),
      error: (_, e) => const SizedBox.shrink(),
      data: (folders) {
        final folderNames = <String?, String>{
          null: autoFile && folders.isNotEmpty
              ? (s.isChinese ? '自动归类' : 'Auto-file')
              : s.noFolder,
          for (final folder in folders) folder.id: folder.name,
        };
        final options = <String?>[null, ...folders.map((f) => f.id)];
        final current = folderNames.containsKey(selectedFolderId)
            ? selectedFolderId
            : null;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(left: 4, bottom: 6),
              child: Text(
                s.folder,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            AnimatedDropdownButton<String?>(
              value: current,
              options: options,
              labelOf: (id) => folderNames[id] ?? s.noFolder,
              onChanged: onChanged,
            ),
          ],
        );
      },
    );
  }
}
