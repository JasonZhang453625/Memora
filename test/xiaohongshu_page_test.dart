import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:memora/data/models/source_platform.dart';
import 'package:memora/data/services/content_extractor.dart';
import 'package:memora/data/services/http_client.dart';
import 'package:memora/data/services/metadata_service.dart';
import 'package:memora/data/services/page_loader.dart';
import 'package:memora/shared/utils/url_helpers.dart';

const _short = 'http://xhslink.com/o/Test123';
const _target = 'https://www.xiaohongshu.com/discovery/item/123abc';
const _desktop = 'https://www.xiaohongshu.com/explore/123abc';
const _mobilePage = r'''
<title>小红书</title>
<body>打开 App 观看视频
<script>window.__INITIAL_STATE__ = {
  "global":{"unused":undefined,"literal":"captcha"},
  "noteData":{"data":{
    "noteData":{
      "noteId":"123abc","title":"山路","type":"video",
      "desc":"第一站\n第二站 \"undefined\" #爬山[话题]# ☀️",
      "imageList":[{"url":"http:\u002F\u002Fsns-webpic-qc.xhscdn.com/photo?q=1\u0026w=2"}]
    },
    "commentData":{"comments":[{"desc":"评论不要入库"}]}
  }}
};</script></body>''';

FetchedPage _page(String body, {String url = _target}) => FetchedPage(
  body: body,
  finalUrl: url,
  source: PageLoadSource.http,
  statusCode: 200,
);

class _Loader implements PageLoader {
  _Loader(this.page);
  final FetchedPage? page;
  final calls = <String>[];

  @override
  Future<FetchedPage?> fetch(
    String url, {
    PageLoadRequirement requirement = PageLoadRequirement.usableContent,
  }) async {
    calls.add(url);
    return page;
  }

  @override
  void dispose() {}
}

void main() {
  final extractor = ContentExtractor(loader: _Loader(null));

  test('XHS paste, domains and signed queries are preserved safely', () {
    expect(
      sharedUrl('山路 $_short复制后打开【小红书】查看'),
      'https://xhslink.com/o/Test123',
    );
    expect(
      sharedUrl('图文 http://xhslink.cn/a/Aa01，复制本条信息'),
      'https://xhslink.cn/a/Aa01',
    );
    expect(
      SourcePlatform.fromUrl('https://xhslink.cn/o/123'),
      SourcePlatform.xiaohongshu,
    );
    const signed = '$_desktop?xsec_token=a%2Bb%3D&xsec_source=app_share#test';
    expect(sharedUrl('笔记 $signed 复制后打开'), signed);
    expect(pageLogUrl(signed), 'www.xiaohongshu.com');
    expect(
      cleanUrl('http://xhslink.com.example.org/a'),
      'http://xhslink.com.example.org/a',
    );
    expect(
      SourcePlatform.fromUrl('https://notxhslink.cn/o/123'),
      SourcePlatform.web,
    );
  });

  test(
    'every short link hop keeps mobile headers and redirects resolve on the new host',
    () async {
      final seen = <http.Request>[];
      final client = AppHttpClient(
        client: MockClient((req) async {
          seen.add(req);
          if (seen.length == 1) {
            return http.Response(
              '',
              302,
              headers: {
                'location': 'https://www.xiaohongshu.com/explore/123abc',
              },
            );
          }
          if (seen.length == 2) {
            return http.Response(
              '',
              307,
              headers: {
                'location':
                    '/discovery/item/123abc?xsec_token=a%2Bb%3D&source=app',
              },
            );
          }
          return http.Response.bytes(
            utf8.encode(_mobilePage),
            200,
            headers: {'content-type': 'text/html'},
          );
        }),
      );
      final fallback = _Loader(null);
      final loader = ResilientPageLoader(primary: client, fallback: fallback);
      addTearDown(loader.dispose);
      final page = await loader.fetch(_short);
      expect(seen.map((r) => r.url.toString()), [
        'https://xhslink.com/o/Test123',
        _desktop,
        '$_target?xsec_token=a%2Bb%3D&source=app',
      ]);
      for (final request in seen) {
        expect(request.headers['user-agent'], contains('Mobile'));
        expect(request.followRedirects, isFalse);
      }
      expect(fallback.calls, isEmpty);
      expect(page?.finalUrl, seen.last.url.toString());
      expect(fetchedPageLooksBlocked(page!), isFalse);
      expect(fetchedPageHasUsableDocument(page), isTrue);
      final meta = MetadataService(
        loader: loader,
        ownsLoader: false,
      ).fromFetchedPage(page);
      expect(meta.title, '山路');
      expect(meta.imageUrl, 'https://sns-webpic-qc.xhscdn.com/photo?q=1&w=2');
      expect(
        await extractor.extractFromFetchedPage(page),
        '山路\n\n第一站\n第二站 "undefined" #爬山 ☀️',
      );
    },
  );

  test('short links do not follow unrelated hosts or loop', () async {
    for (final location in [
      'https://xhslink.com/o/Test123',
      'https://xiaohongshu.com.evil.invalid/post',
      'javascript:foo',
    ]) {
      var calls = 0;
      final client = AppHttpClient(
        client: MockClient((req) async {
          calls++;
          return http.Response('', 302, headers: {'location': location});
        }),
      );
      addTearDown(client.dispose);
      expect(await client.fetch(_short), isNull);
      expect(calls, 1);
    }
  });

  test(
    'the desktop state must match the target, never the first or last recommendation',
    () {
      const body = '''
    <script>window.__INITIAL_STATE__={"note":{"noteDetailMap":{
      "another":{"note":{"desc":"评论"}},
      "123abc":{"note":{"title":"短帖","desc":"三行以内","imageList":[{"infoList":[{"url":"//cdn.xhscdn.com/abc"}]}]}},
      "unrelated":{"note":{"title":"推荐"}}
    }}}</script>''';
      for (final url in [
        _desktop,
        'https://www.xiaohongshu.com/user/profile/author/123abc',
      ]) {
        expect(extractor.fromFetchedPage(_page(body, url: url)), '短帖\n\n三行以内');
        expect(
          parseHtmlMetadata(body, url).imageUrl,
          'https://cdn.xhscdn.com/abc',
        );
      }
      expect(
        extractor.fromFetchedPage(
          _page(body, url: 'https://www.xiaohongshu.com/explore/missing'),
        ),
        isNull,
      );
      expect(
        extractor.fromFetchedPage(
          _page(_mobilePage, url: 'https://www.xiaohongshu.com/explore/other'),
        ),
        isNull,
      );
    },
  );

  test(
    'untitled note uses the first line once and keeps the body below 100 chars',
    () {
      const body =
          r'''<script>window.__INITIAL_STATE__={"noteData":{"data":{"noteData":{"title":"","desc":"🌊 看海\n周末"}}}}</script>''';
      expect(parseHtmlMetadata(body, _target).title, '🌊 看海');
      expect(extractor.fromFetchedPage(_page(body)), '🌊 看海\n周末');
      expect(fetchedPageHasUsableContentForUrl(_page(body), _short), isTrue);
    },
  );

  test(
    'mobile WebView fallback accepts a short rendered note after an empty shell',
    () async {
      final direct = _Loader(_page('<body>${'登录后查看其他内容' * 40}</body>'));
      final fallback = _Loader(
        _page('''
      <script>window.__INITIAL_STATE__={bad-json}</script>
      <div id="detail-title">城市散步</div>
      <div id="detail-desc">老街<br>小巷<span>#周末</span><script>noise</script></div>
      <div class="comments">路人评论</div>'''),
      );
      final loader = ResilientPageLoader(primary: direct, fallback: fallback);
      expect(
        await ContentExtractor(loader: loader).extract(_short),
        '城市散步\n\n老街\n小巷#周末',
      );
      expect(fallback.calls.single, 'https://xhslink.com/o/Test123');
    },
  );

  test(
    'login, app-only, home and off-site redirects never become post text',
    () async {
      for (final url in [
        'https://www.xiaohongshu.com/404/sec_foo',
        'https://www.xiaohongshu.com/login',
        'https://www.xiaohongshu.com/',
        _target,
        'https://example.com/post',
      ]) {
        final body =
            '<title>小红书</title><div class="desc">当前内容仅支持在小红书 APP 内查看</div>${'推荐登录热门笔记' * 40}';
        final page = _page(body, url: url);
        final loader = ResilientPageLoader(
          primary: _Loader(page),
          fallback: _Loader(page),
        );
        expect(await loader.fetch(_short), isNull);
        if (isXiaohongshuUrl(url)) {
          expect(extractor.fromFetchedPage(page), isNull);
          expect(parseHtmlMetadata(body, url).isEmpty, isTrue);
        }
      }
    },
  );
}
