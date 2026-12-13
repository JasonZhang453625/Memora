import 'dart:async';
import 'dart:io';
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
import 'widgets/url_input_field.dart';
import 'widgets/tag_input.dart';

class AddArticleScreen extends ConsumerStatefulWidget {
  /// Optional URL to pre-fill (e.g. detected from the clipboard).
  final String? initialUrl;

  const AddArticleScreen({super.key, this.initialUrl});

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
  List<PlatformFile> _selectedImages = [];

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
    if (_saving) return;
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
    setState(() => _saveState = _SaveState.saving);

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
    } catch (e) {
      if (!mounted) return;
      setState(() => _saveState = _SaveState.idle);
      final s = ref.read(stringsProvider);
      showAppSnackBar(context, message: '${s.saveFailed}: $e');
      return;
    }
    if (!mounted) return;
    unawaited(HapticFeedback.lightImpact());
    setState(() => _saveState = _SaveState.saved);
    if (MediaQuery.disableAnimationsOf(context)) _finishSave();
  }

  void _finishSave() {
    if (ModalRoute.isCurrentOf(context) == true) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _pickImages() async {
    final s = ref.read(stringsProvider);
    if (kIsWeb) {
      showAppSnackBar(
        context,
        message: '${s.selectImages}: ${s.pdfNotSupportedOnWeb}',
      );
      return;
    }

    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['png', 'jpg', 'jpeg', 'gif', 'webp'],
      allowMultiple: true,
    );
    if (result == null || !mounted) return;
    final existingPaths = _selectedImages.map((file) => file.path).toSet();
    final additions = result.files
        .where(
          (file) => file.path != null && !existingPaths.contains(file.path),
        )
        .toList();
    final available = maxImagesPerMemory - _selectedImages.length;
    if (available <= 0) {
      showAppSnackBar(context, message: s.imageSelectionLimit);
      return;
    }
    if (additions.length > available) {
      showAppSnackBar(context, message: s.imageSelectionLimit);
    }
    setState(() {
      _selectedImages = [..._selectedImages, ...additions.take(available)];
    });
  }

  void _removeImage(int index) {
    setState(() {
      _selectedImages = [..._selectedImages]..removeAt(index);
    });
  }

  void _reorderImages(int oldIndex, int newIndex) {
    setState(() {
      if (newIndex > oldIndex) newIndex -= 1;
      final reordered = [..._selectedImages];
      final item = reordered.removeAt(oldIndex);
      reordered.insert(newIndex, item);
      _selectedImages = reordered;
    });
  }

  Future<void> _openBulkImport() async {
    final urls = await showModalBottomSheet<List<String>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => const _BulkImportSheet(),
    );
    if (urls == null || urls.isEmpty) return;

    try {
      final count = await ref.read(articlesProvider.notifier).addMany(urls);
      if (!mounted) return;
      final s = ref.read(stringsProvider);
      showAppSnackBar(
        context,
        message: count == urls.length
            ? '${s.addedNArticles} $count'
            : '${s.addedNArticles} $count · ${s.alreadySaved} ${urls.length - count}',
      );
      Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      final s = ref.read(stringsProvider);
      showAppSnackBar(context, message: '${s.saveFailed}: $e');
    }
  }

  Future<void> _pickFile() async {
    final s = ref.read(stringsProvider);
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['txt', 'md', 'pdf'],
        allowMultiple: true,
      );
      if (!mounted || result == null) return;
      final existing = _files.map((f) => f.path).toSet();
      setState(() {
        _files.addAll(
          result.files.where((f) => f.path != null && existing.add(f.path)),
        );
      });
    } catch (e) {
      if (mounted) showAppSnackBar(context, message: '${s.fileReadError}: $e');
    }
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
    return Scaffold(
      backgroundColor: dark
          ? theme.scaffoldBackgroundColor
          : const Color(0xfff0f6fd),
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
        actions: [
          PopupMenuButton<String>(
            enabled: !_saving,
            icon: const Icon(Icons.more_horiz_rounded, size: 26),
            onSelected: (value) {
              if (value == 'bulk') {
                _openBulkImport();
                return;
              }
            },
            itemBuilder: (_) => [
              PopupMenuItem(value: 'bulk', child: Text(s.addMultipleUrls)),
            ],
          ),
          const SizedBox(width: 6),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Expanded(
              child: LayoutBuilder(
                builder: (context, viewportConstraints) {
                  final minNoteHeight =
                      MediaQuery.sizeOf(context).height < 700 ? 120.0 : 158.0;
                  // Reserve space for scroll padding, URL field, note toolbar,
                  // AI hint row, and collapsed Title/Tags/Folder selector so
                  // the note box stops growing right above the Save button.
                  final maxNoteHeight = math.max(
                    minNoteHeight,
                    viewportConstraints.maxHeight - 292.0,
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
                      if (_selectedImages.isNotEmpty)
                        _SelectedImagesPanel(
                          images: _selectedImages,
                          onAdd: _pickImages,
                          onRemove: _removeImage,
                          onReorder: _reorderImages,
                        ),
                      for (final file in _files)
                        ListTile(
                          leading: const Icon(Icons.insert_drive_file_outlined),
                          title: Text(
                            file.name,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: IconButton(
                            tooltip: s.isChinese ? '移除附件' : 'Remove attachment',
                            onPressed: _saving
                                ? null
                                : () => setState(() => _files.remove(file)),
                            icon: const Icon(Icons.close),
                          ),
                        ),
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
                                  minLines:
                                      MediaQuery.sizeOf(context).height < 700
                                      ? 5
                                      : 6,
                                  maxLines: null,
                                  textAlignVertical: TextAlignVertical.top,
                                  cursorColor: cyan,
                                  style: TextStyle(fontSize: 17, color: ink),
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
                            Row(
                              children: [
                                IconButton(
                                  tooltip: s.selectImages,
                                  onPressed: _saving ? null : _pickImages,
                                  icon: const Icon(Icons.image_outlined),
                                  color: ink,
                                ),
                                IconButton(
                                  tooltip: s.importFile,
                                  onPressed: _saving ? null : _pickFile,
                                  icon: const Icon(Icons.attach_file_rounded),
                                  color: ink,
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(7, 16, 7, 22),
                        child: Row(
                          children: [
                            Icon(
                              plainNote
                                  ? Icons.article_outlined
                                  : Icons.auto_awesome_rounded,
                              size: 22,
                              color: cyan,
                            ),
                            const SizedBox(width: 11),
                            Expanded(
                              child: Text(
                                s.isChinese
                                    ? (plainNote
                                          ? '文字按原样保存。'
                                          : 'AI 自动总结链接和附件，保留你写的文字。')
                                    : (plainNote
                                          ? 'Your text is saved as written.'
                                          : 'AI summarizes links and files. Your text stays unchanged.'),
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
                  foregroundColor: const Color(0xff081e45),
                  size: GlassButtonSize.xl,
                  dimension:
                      (MediaQuery.textScalerOf(context).scale(17) * 1.4 + 20)
                          .clamp(54.0, double.infinity)
                          .toDouble(),
                  pull: false,
                  swell: !reducedMotion,
                  disabledOpacity: 1,
                  padding: EdgeInsets.zero,
                  onPressed: _saving ? null : _save,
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
    final content = Semantics(
      liveRegion: state != _SaveState.idle,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (state == _SaveState.saving)
              const SizedBox.square(
                dimension: 24,
                child: Padding(
                  padding: EdgeInsets.all(2),
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Color(0xff081e45),
                  ),
                ),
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
    if (!saved || MediaQuery.disableAnimationsOf(context)) return content;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0.0, end: 1.0),
      duration: const Duration(milliseconds: 200),
      onEnd: onConfirmed,
      child: content,
      builder: (context, progress, child) {
        final spread = Curves.easeOutCubic.transform(progress);
        return Stack(
          fit: StackFit.expand,
          alignment: Alignment.center,
          children: [
            FractionallySizedBox(
              widthFactor: 0.18 + 0.82 * spread,
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  shape: const StadiumBorder(),
                  color: Colors.white.withValues(alpha: 0.32 * (1 - progress)),
                ),
              ),
            ),
            Transform.scale(scale: 0.97 + 0.03 * spread, child: child),
          ],
        );
      },
    );
  }
}

class _SelectedImagesPanel extends ConsumerWidget {
  final List<PlatformFile> images;
  final VoidCallback onAdd;
  final ValueChanged<int> onRemove;
  final void Function(int oldIndex, int newIndex) onReorder;

  const _SelectedImagesPanel({
    required this.images,
    required this.onAdd,
    required this.onRemove,
    required this.onReorder,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(stringsProvider);
    final theme = Theme.of(context);
    return GlassCard(
      borderRadius: 20,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.photo_library_outlined, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${s.selectImages}  ${images.length}/$maxImagesPerMemory',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              TextButton.icon(
                onPressed: images.length >= maxImagesPerMemory ? null : onAdd,
                icon: const Icon(Icons.add_rounded, size: 18),
                label: Text(s.add),
              ),
            ],
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 112,
            child: ReorderableListView.builder(
              scrollDirection: Axis.horizontal,
              buildDefaultDragHandles: false,
              itemCount: images.length,
              onReorder: onReorder,
              proxyDecorator: (child, _, animation) => FadeTransition(
                opacity: animation.drive(Tween(begin: 0.85, end: 1.0)),
                child: Material(
                  elevation: 6,
                  borderRadius: BorderRadius.circular(14),
                  child: child,
                ),
              ),
              itemBuilder: (context, index) {
                final image = images[index];
                return Padding(
                  key: ValueKey('${image.path}-${image.name}'),
                  padding: const EdgeInsets.only(right: 10),
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      ReorderableDragStartListener(
                        index: index,
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(14),
                          child: Image.file(
                            File(image.path!),
                            width: 92,
                            height: 104,
                            fit: BoxFit.cover,
                            cacheWidth: 276,
                            errorBuilder: (_, _, _) => Container(
                              width: 92,
                              height: 104,
                              color: theme.colorScheme.surfaceContainerHighest,
                              child: const Icon(Icons.broken_image_outlined),
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        top: -7,
                        right: -7,
                        child: IconButton.filled(
                          onPressed: () => onRemove(index),
                          icon: const Icon(Icons.close_rounded, size: 16),
                          style: IconButton.styleFrom(
                            minimumSize: const Size(28, 28),
                            maximumSize: const Size(28, 28),
                            padding: EdgeInsets.zero,
                            backgroundColor: theme.colorScheme.error,
                            foregroundColor: theme.colorScheme.onError,
                          ),
                        ),
                      ),
                      Positioned(
                        left: 6,
                        bottom: 6,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.65),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            '${index + 1}',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 8),
          Text(
            s.imagePrivacyNotice,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _FolderDropdown extends ConsumerWidget {
  final String? selectedFolderId;
  final ValueChanged<String?> onChanged;

  const _FolderDropdown({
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
          null: s.noFolder,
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

/// Bottom sheet for pasting multiple URLs at once. Pops with the parsed,
/// validated, de-duplicated URL list (or null if cancelled).
class _BulkImportSheet extends ConsumerStatefulWidget {
  const _BulkImportSheet();

  @override
  ConsumerState<_BulkImportSheet> createState() => _BulkImportSheetState();
}

class _BulkImportSheetState extends ConsumerState<_BulkImportSheet> {
  final _controller = TextEditingController();
  int _validCount = 0;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_recount);
  }

  void _recount() {
    final count = parseUrlList(_controller.text).length;
    if (count != _validCount) {
      setState(() => _validCount = count);
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_recount);
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    Navigator.of(context).pop(parseUrlList(_controller.text));
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(stringsProvider);
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: Container(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
        decoration: BoxDecoration(
          color: Theme.of(context).scaffoldBackgroundColor,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              s.bulkImportTitle,
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 4),
            Text(
              s.bulkImportDesc,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _controller,
              maxLines: 6,
              minLines: 4,
              autofocus: true,
              keyboardType: TextInputType.multiline,
              decoration: const InputDecoration(
                hintText: 'https://x.com/...\nhttps://bilibili.com/...',
                alignLabelWithHint: true,
              ),
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _validCount == 0 ? null : _submit,
                icon: const Icon(Icons.playlist_add_check_rounded),
                label: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Text(
                    _validCount == 0
                        ? s.addNUrls
                        : '${s.addNUrls} $_validCount URL${_validCount == 1 ? '' : 's'}',
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
