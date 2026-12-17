import 'package:flutter_test/flutter_test.dart';
import 'package:memora/data/services/content_extractor.dart';
import 'package:memora/data/services/page_loader.dart';

class _NoopPageLoader implements PageLoader {
  @override
  Future<FetchedPage?> fetch(
    String url, {
    PageLoadRequirement requirement = PageLoadRequirement.usableContent,
  }) async => null;

  @override
  void dispose() {}
}

void main() {
  test(
    'ContentExtractor preserves headings, paragraphs, and list items while removing svg/script noise',
    () {
      final extractor = ContentExtractor(loader: _NoopPageLoader());
      final html = '''
<!doctype html>
<html>
  <body>
    <nav>Top Navigation Noise</nav>
    <article>
      <h1>AI for scientific discovery</h1>
      <svg><text>Chart SVG noise</text></svg>
      <script>console.log("ignore me");</script>
      <p>First paragraph introducing the core research question with sufficient length to exceed the container extraction threshold cleanly.</p>
      <h2>Key findings</h2>
      <ul>
        <li>Finding one covers disciplinary adoption across formal sciences and experimental laboratories.</li>
        <li>Finding two highlights the contrast between high-value tasks and actual AI usage shares.</li>
      </ul>
      <p>Closing discussion on long-term constraints and safety checkpoints.</p>
    </article>
  </body>
</html>
''';
      final page = FetchedPage(
        finalUrl: 'https://example.com/research/report',
        statusCode: 200,
        contentType: 'text/html; charset=utf-8',
        body: html,
        source: PageLoadSource.http,
      );

      final extracted = extractor.fromFetchedPage(page);

      expect(extracted, isNotNull);
      expect(extracted, contains('# AI for scientific discovery'));
      expect(extracted, contains('## Key findings'));
      expect(extracted, contains('- Finding one covers disciplinary adoption'));
      expect(extracted, contains('- Finding two highlights the contrast'));
      expect(extracted, contains('\n\n'));
      expect(extracted, isNot(contains('Top Navigation Noise')));
      expect(extracted, isNot(contains('Chart SVG noise')));
      expect(extracted, isNot(contains('ignore me')));
    },
  );
}
