import 'dart:developer' as developer;
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

import 'default_page_loader.dart';
import 'http_client.dart';
import 'page_loader.dart';
import 'x_page_support.dart';

class ContentExtractor {
  final PageLoader _loader;
  final bool _ownsLoader;

  ContentExtractor({
    PageLoader? loader,
    AppHttpClient? http,
    bool ownsLoader = true,
  }) : assert(loader == null || http == null),
       _loader = loader ?? http ?? createDefaultPageLoader(),
       _ownsLoader = ownsLoader;

  Future<String?> extract(String url) async {
    final page = await _loader.fetch(url);
    developer.log(
      'status: ${page?.statusCode}, source: ${page?.source.name}, '
      'finalUrl: ${pageLogUrl(page?.finalUrl ?? url)}',
      name: 'memora.extractor',
    );
    if (page == null) return null;

    final text = await extractFromFetchedPage(page);
    developer.log(
      'extracted text length: ${text?.length ?? 0}',
      name: 'memora.extractor',
    );
    return text;
  }

  /// Extract content from an already-fetched page (avoids a second HTTP call).
  String? fromFetchedPage(FetchedPage page) {
    if (!page.isHtml || fetchedPageLooksBlocked(page)) return null;
    return page.xhsNote?.content ??
        _extractText(page.body, pageUrl: page.finalUrl);
  }

  /// Extracts page content and, for a post that embeds an X Article card,
  /// follows the card's canonical status page to prefer its full article text.
  Future<String?> extractFromFetchedPage(FetchedPage page) async {
    if (XStatusTarget.tryParse(page.finalUrl) == null) {
      return fromFetchedPage(page);
    }
    if (!page.isHtml || fetchedPageLooksBlocked(page)) return null;
    final initialContent = fromFetchedPage(page);
    final xAssessment = assessXPage(page.body, page.finalUrl);
    final embeddedArticleUrl = xAssessment.embeddedArticleStatusUrl;
    if (embeddedArticleUrl == null || xAssessment.hasCompleteArticleBody) {
      return initialContent;
    }

    try {
      final embeddedPage = await _loader.fetch(
        embeddedArticleUrl,
        requirement: PageLoadRequirement.completeArticleBody,
      );
      if (embeddedPage == null) return initialContent;
      final embeddedAssessment = assessXPage(
        embeddedPage.body,
        embeddedPage.finalUrl,
      );
      final embeddedContent = fromFetchedPage(embeddedPage);
      if (embeddedAssessment.hasCompleteArticleBody &&
          embeddedContent != null &&
          embeddedContent.isNotEmpty) {
        developer.log(
          'using embedded X Article body: $embeddedArticleUrl',
          name: 'memora.extractor',
        );
        return embeddedContent;
      }
    } catch (error, stackTrace) {
      developer.log(
        'embedded X Article load failed: $embeddedArticleUrl',
        name: 'memora.extractor',
        error: error,
        stackTrace: stackTrace,
      );
    }
    return initialContent;
  }

  String? _extractText(String htmlBody, {required String pageUrl}) {
    final xAssessment = assessXPage(htmlBody, pageUrl);
    if (xAssessment.isXStatusPage) {
      return xAssessment.content;
    }

    final document = html_parser.parse(htmlBody);

    // Remove non-content elements
    for (final tag in [
      'script',
      'style',
      'nav',
      'header',
      'footer',
      'aside',
      'noscript',
      'svg',
    ]) {
      for (final el in document.querySelectorAll(tag)) {
        el.remove();
      }
    }

    // Try common article containers first
    for (final selector in [
      '.J-lemma-content', // Baidu Baike
      'article',
      '[role="main"]',
      'main',
      '.post-content',
      '.article-content',
      '.entry-content',
      '#content',
    ]) {
      final el = document.querySelector(selector);
      if (el != null) {
        final text = _extractStructuredText(el);
        if (text.length > 200) return text;
      }
    }

    // Fallback: extract all paragraph text
    final paragraphs = document.querySelectorAll('p');
    if (paragraphs.isNotEmpty) {
      final text = paragraphs
          .map((p) => p.text.trim())
          .where((t) => t.isNotEmpty)
          .join('\n\n');
      if (text.length > 100) return _cleanText(text);
    }

    // Last resort: body text
    final body = document.body;
    final text = body == null ? '' : _extractStructuredText(body);
    return text.length > 100 ? text : null;
  }

  static const Set<String> _headingTags = {'h1', 'h2', 'h3', 'h4', 'h5', 'h6'};
  static const Set<String> _blockTags = {
    'p',
    'div',
    'section',
    'article',
    'blockquote',
    'pre',
    'tr',
    'figcaption',
    'ul',
    'ol',
    'table',
    'dl',
    'dt',
    'dd',
    'hr',
  };

  /// Preserve headings, paragraphs, and list breaks so downstream chunking and
  /// summarization retain the document's section structure instead of a flat
  /// wall of concatenated text.
  String _extractStructuredText(dom.Element root) {
    final buffer = StringBuffer();
    void walk(dom.Node node) {
      if (node is dom.Text) {
        final normalized = node.text.replaceAll(RegExp(r'\s+'), ' ');
        if (normalized.isNotEmpty) {
          buffer.write(normalized);
        }
        return;
      }
      if (node is! dom.Element) return;
      final tag = node.localName?.toLowerCase() ?? '';
      if (tag == 'br') {
        buffer.write('\n');
        return;
      }
      if (_headingTags.contains(tag)) {
        final level = int.tryParse(tag.substring(1)) ?? 2;
        final prefix = '#' * level.clamp(1, 4);
        buffer.write('\n\n$prefix ');
        for (final child in node.nodes) {
          walk(child);
        }
        buffer.write('\n\n');
        return;
      }
      if (tag == 'li') {
        buffer.write('\n- ');
        for (final child in node.nodes) {
          walk(child);
        }
        buffer.write('\n');
        return;
      }
      if (_blockTags.contains(tag)) {
        buffer.write('\n\n');
        for (final child in node.nodes) {
          walk(child);
        }
        buffer.write('\n\n');
        return;
      }
      for (final child in node.nodes) {
        walk(child);
      }
    }

    walk(root);
    return _cleanText(buffer.toString());
  }

  String _cleanText(String text) {
    // Normalize horizontal whitespace per line while keeping paragraph breaks.
    final lines = text
        .replaceAll('\r\n', '\n')
        .split('\n')
        .map((line) => line.replaceAll(RegExp(r'[ \t]+'), ' ').trim())
        .toList();
    return lines
        .join('\n')
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')
        .replaceAll(RegExp(r'^#{1,4}\s*$', multiLine: true), '')
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')
        .trim();
  }

  void dispose() {
    if (_ownsLoader) _loader.dispose();
  }
}
