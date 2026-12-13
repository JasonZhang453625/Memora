import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memora/data/models/article_attachment.dart';
import 'package:memora/data/models/passage.dart';
import 'package:memora/data/models/source_platform.dart';
import 'package:memora/features/home/widgets/passage_card.dart';
import 'package:memora/shared/widgets/source_icon.dart';

void main() {
  group('SourceIcon brand SVG paths', () {
    const brandKinds = [
      SourceIconKind.wechat,
      SourceIconKind.zhihu,
      SourceIconKind.x,
      SourceIconKind.bilibili,
      SourceIconKind.xiaohongshu,
    ];

    for (final kind in brandKinds) {
      test('parses ${kind.name} SVG path within 24x24 viewBox', () {
        final path = sourceIconBrandPath(kind);
        var minX = double.infinity;
        var minY = double.infinity;
        var maxX = double.negativeInfinity;
        var maxY = double.negativeInfinity;
        for (final metric in path.computeMetrics()) {
          final steps = (metric.length / 0.5).ceil().clamp(2, 200);
          for (var i = 0; i <= steps; i++) {
            final tangent = metric.getTangentForOffset(metric.length * i / steps);
            if (tangent == null) continue;
            final p = tangent.position;
            if (p.dx < minX) minX = p.dx;
            if (p.dy < minY) minY = p.dy;
            if (p.dx > maxX) maxX = p.dx;
            if (p.dy > maxY) maxY = p.dy;
          }
        }
        expect(maxX - minX, greaterThan(8));
        expect(maxY - minY, greaterThan(6));
        expect(minX, greaterThanOrEqualTo(-0.2));
        expect(minY, greaterThanOrEqualTo(-0.2));
        expect(maxX, lessThanOrEqualTo(24.2));
        expect(maxY, lessThanOrEqualTo(24.2));
      });
    }
  });

  group('SourceIconKind.fromArticle', () {
    test('maps AI chat memory to localChat', () {
      final article = Article(
        id: 'chat-1',
        url: 'memora://chat/msg-123',
        title: '生成个代码给我',
        source: SourcePlatform.local,
        notes: '```dart\nvoid main() {}\n```',
      );
      expect(SourceIconKind.fromArticle(article), SourceIconKind.localChat);
    });

    test('maps local image memory to localImage', () {
      final article = Article(
        id: 'img-1',
        url: 'file:///tmp/photo.jpg',
        title: 'Screenshot',
        source: SourcePlatform.local,
        attachments: [
          ArticleAttachment(
            id: 'att-1',
            order: 0,
            kind: ArticleAttachmentKind.image,
            originalFileName: 'photo.jpg',
            localPath: 'attachments/img-1/photo.jpg',
            mimeType: 'image/jpeg',
            byteLength: 1024,
            sha256: 'abc',
          ),
        ],
      );
      expect(SourceIconKind.fromArticle(article), SourceIconKind.localImage);
    });

    test('maps local PDF memory to localPdf', () {
      final article = Article(
        id: 'pdf-1',
        url: 'file:///tmp/paper.pdf',
        title: 'Paper',
        source: SourcePlatform.local,
        localFilePath: 'attachments/pdf-1/paper.pdf',
        localMimeType: 'application/pdf',
      );
      expect(SourceIconKind.fromArticle(article), SourceIconKind.localPdf);
    });

    test('maps local text note to localNote', () {
      final article = Article(
        id: 'note-1',
        url: '',
        title: 'Quick note',
        source: SourcePlatform.local,
        notes: 'Remember this idea',
      );
      expect(SourceIconKind.fromArticle(article), SourceIconKind.localNote);
    });

    test('maps web platforms to their brand icon kinds', () {
      for (final platform in SourcePlatform.values) {
        if (platform == SourcePlatform.local) continue;
        final article = Article(
          id: 'p-${platform.name}',
          url: 'https://example.com',
          title: platform.displayName,
          source: platform,
        );
        expect(
          SourceIconKind.fromArticle(article),
          SourceIconKind.fromPlatform(platform),
        );
      }
    });
  });

  group('SourceIcon widget rendering', () {
    testWidgets('renders all SourceIconKind variants in light and dark mode', (
      tester,
    ) async {
      for (final brightness in [Brightness.light, Brightness.dark]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(brightness: brightness),
            home: Scaffold(
              body: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final kind in SourceIconKind.values)
                    SourceIcon(kind: kind, size: 20),
                ],
              ),
            ),
          ),
        );
        expect(find.byType(SourceIcon), findsNWidgets(SourceIconKind.values.length));
      }
    });

    testWidgets('ArticleCard displays localChat icon for AI chat memory', (
      tester,
    ) async {
      final chatArticle = Article(
        id: 'chat-card-1',
        url: 'memora://chat/msg-456',
        title: '生成个代码给我',
        source: SourcePlatform.local,
        notes: 'Hello',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ArticleCard(
              article: chatArticle,
              onTap: () {},
            ),
          ),
        ),
      );

      final iconWidget = tester.widget<SourceIcon>(find.byType(SourceIcon));
      expect(iconWidget.kind, SourceIconKind.localChat);
    });

    testWidgets('ArticleCard displays X brand icon for X article', (
      tester,
    ) async {
      final xArticle = Article(
        id: 'x-card-1',
        url: 'https://x.com/user/status/123',
        title: 'Post on X',
        source: SourcePlatform.x,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ArticleCard(
              article: xArticle,
              onTap: () {},
            ),
          ),
        ),
      );

      final iconWidget = tester.widget<SourceIcon>(find.byType(SourceIcon));
      expect(iconWidget.kind, SourceIconKind.x);
      expect(find.byIcon(Icons.arrow_outward_rounded), findsNothing);
    });
  });
}
