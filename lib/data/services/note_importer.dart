import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:uuid/uuid.dart';

import '../../shared/utils/file_content_utils.dart';
import '../models/article_attachment.dart';
import '../models/passage.dart';
import '../models/source_platform.dart';
import 'attachment_store.dart';
import 'local_image_importer.dart';
import 'pdf_content_extractor.dart';

/// One capture produces one note. Copy all files before publishing the
/// article so the serial worker never sees an incomplete set of inputs.
class NoteImporter {
  final AttachmentStore store;
  NoteImporter({AttachmentStore? store}) : store = store ?? AttachmentStore();

  Future<Article> prepare({
    required String link,
    required String text,
    required String title,
    required bool customTitle,
    required List<String> tags,
    String? folderId,
    String? coverImageUrl,
    List<LocalImageCandidate> images = const [],
    List<({String path, String name})> documents = const [],
  }) async {
    const uuid = Uuid();
    final imageNote = images.isEmpty
        ? null
        : await LocalImageImporter(attachments: store).prepare(images: images);
    final id = imageNote?.id ?? uuid.v4();
    final files = [...?imageNote?.attachments];
    String? heading;
    try {
      for (final doc in documents) {
        final mime = mimeFromPath(doc.name);
        if (!const {
          'application/pdf',
          'text/plain',
          'text/markdown',
        }.contains(mime)) {
          throw const FormatException('Unsupported document');
        }
        final relative = await store.saveForArticle(
          articleId: id,
          sourcePath: doc.path,
          preferredName: 'doc_${files.length}_${doc.name}',
        );
        final file = await store.resolve(relative);
        if (file == null || await file.length() == 0) {
          throw const FormatException('Empty or missing document');
        }
        if (link.isEmpty && files.isEmpty) {
          if (mime == 'text/markdown' && title.isEmpty) {
            final head = await file
                .openRead(0, (await file.length()).clamp(0, 16384))
                .transform(const Utf8Decoder(allowMalformed: true))
                .join();
            final candidate = extractMarkdownTitle(head);
            if (candidate.isNotEmpty) {
              heading = String.fromCharCodes(candidate.runes.take(200));
            }
          }
          if (mime == 'application/pdf' && coverImageUrl == null) {
            try {
              final cover = await PdfContentExtractor().renderCoverJpeg(
                file.path,
              );
              if (cover != null && cover.isNotEmpty) {
                coverImageUrl = await store.saveBytesForArticle(
                  articleId: id,
                  fileName: 'cover.jpg',
                  bytes: cover,
                );
              }
            } catch (_) {
              // A missing preview must not prevent storing a readable PDF.
            }
          }
        }
        final sink = Sha256().newHashSink();
        await for (final chunk in file.openRead()) {
          sink.add(chunk);
        }
        sink.close();
        final digest = await sink.hash();
        files.add(
          ArticleAttachment(
            id: uuid.v4(),
            order: files.length,
            kind: ArticleAttachmentKind.document,
            originalFileName: doc.name,
            localPath: relative,
            mimeType: mime!,
            byteLength: await file.length(),
            sha256: digest.bytes
                .map((b) => b.toRadixString(16).padLeft(2, '0'))
                .join(),
          ),
        );
      }
      final firstDoc = files.where((file) => !file.isImage).firstOrNull;
      final fallback = link.isNotEmpty
          ? link
          : heading ??
                firstDoc?.originalFileName ??
                imageNote?.title ??
                String.fromCharCodes(
                  text.trim().split('\n').first.runes.take(40),
                );
      return Article(
        id: id,
        url: link,
        title: title.isEmpty ? fallback : title,
        hasCustomTitle: customTitle,
        source: link.isEmpty
            ? SourcePlatform.local
            : SourcePlatform.fromUrl(link),
        tags: tags,
        notes: text,
        coverImageUrl: coverImageUrl,
        folderId: folderId,
        attachments: files,
        localFilePath: firstDoc?.localPath,
        localMimeType: firstDoc?.mimeType,
        processingStatus: link.isEmpty && files.isEmpty
            ? ProcessingStatus.completed
            : ProcessingStatus.pending,
      );
    } catch (_) {
      if (files.isNotEmpty || documents.isNotEmpty) {
        await store.deleteForArticle(id);
      }
      rethrow;
    }
  }
}
