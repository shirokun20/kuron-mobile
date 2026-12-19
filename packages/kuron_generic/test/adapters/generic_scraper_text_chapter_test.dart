import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:kuron_generic/src/adapters/generic_scraper_adapter.dart';
import 'package:kuron_generic/src/parsers/generic_html_parser.dart';
import 'package:kuron_generic/src/url_builder/generic_url_builder.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

class _StubHttpClientAdapter implements HttpClientAdapter {
  _StubHttpClientAdapter(this._routes);

  final Map<String, ({String body, String? redirectTo})> _routes;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final key = options.uri.toString();
    final route = _routes[key];
    if (route == null) {
      throw DioException(
        requestOptions: options,
        type: DioExceptionType.badResponse,
        response: Response<dynamic>(requestOptions: options, statusCode: 404),
      );
    }
    final redirects = route.redirectTo == null
        ? <RedirectRecord>[]
        : [RedirectRecord(302, 'GET', Uri.parse(route.redirectTo!))];
    final responseBody = ResponseBody.fromString(
      route.body,
      200,
      headers: {
        Headers.contentTypeHeader: ['text/html; charset=utf-8'],
      },
    );
    responseBody.redirects = redirects;
    return responseBody;
  }

  @override
  void close({bool force = false}) {}
}

const _baseUrl = 'https://reader.example.com';

Map<String, dynamic> _buildConfig({dynamic textChapter}) => {
  'source': 'example',
  'baseUrl': _baseUrl,
  'scraper': {
    'enabled': true,
    'urlPatterns': {'detail': '/comics/{id}/', 'chapter': '/{id}/'},
    'selectors': {
      'reader': {
        'tsReaderRegex': r'ts_reader\.run\((\{.*?\})\);',
        'images': {'selector': '#readerarea img', 'attribute': 'src'},
        'textChapter': ?textChapter,
        'contentFilter': {
          'hideSelectors': ['.chapter_top_adv'],
        },
      },
    },
  },
};

GenericScraperAdapter _buildAdapter(
  Map<String, ({String body, String? redirectTo})> routes,
) {
  final dio = Dio()..httpClientAdapter = _StubHttpClientAdapter(routes);
  return GenericScraperAdapter(
    dio: dio,
    urlBuilder: const GenericUrlBuilder(baseUrl: _baseUrl),
    parser: GenericHtmlParser(logger: Logger(level: Level.off)),
    logger: Logger(level: Level.off),
    sourceId: 'example',
  );
}

const _novelHtml =
    '''
<!doctype html>
<html>
  <body>
    <div class="chapter_top_adv">Sponsored</div>
    <div id="readerarea" class="rdminimal novel-reader">
      <p>Paragraph one of prose.</p>
      <p>Paragraph two of prose.</p>
    </div>
    <script>
      ts_reader.run({"post_id":10,"prevUrl":"$_baseUrl/series-ch-1/","nextUrl":"$_baseUrl/series-ch-3/","sources":[{"source":"Server ?","images":[]}],"is_novel":true});
    </script>
  </body>
</html>
''';

const _comicHtml = '''
<!doctype html>
<html>
  <body>
    <div id="readerarea" class="rdminimal">
      <img src="https://cdn.example.com/ch1/001.jpg" />
      <img src="https://cdn.example.com/ch1/002.jpg" />
    </div>
    <script>
      ts_reader.run({"post_id":11,"sources":[{"source":"Server 1","images":["https://cdn.example.com/ch1/001.jpg","https://cdn.example.com/ch1/002.jpg"]}],"is_novel":false});
    </script>
  </body>
</html>
''';

const _emptyBrokenHtml = '''
<!doctype html>
<html>
  <body>
    <div id="readerarea" class="rdminimal"></div>
    <script>
      ts_reader.run({"post_id":12,"sources":[{"source":"Server 1","images":[]}],"is_novel":false});
    </script>
  </body>
</html>
''';

const _videoHtml = '''
<!doctype html>
<html>
  <body>
    <div id="readerarea" class="rdminimal novel-reader">
      <p>Chapter text should not steal a video chapter.</p>
      <video><source src="https://cdn.example.com/stream/master.m3u8" /></video>
    </div>
    <script>
      ts_reader.run({"post_id":13,"sources":[{"source":"Server 1","images":[]}],"is_novel":true});
    </script>
  </body>
</html>
''';

void main() {
  group('GenericScraperAdapter textChapter opt-in', () {
    const validMarker = <String, dynamic>{
      'selector': '#readerarea.novel-reader',
      'tsReaderFlag': 'is_novel',
    };

    test('text marker positive: returns textPageUrl with prev/next preserved and zero images/video', () async {
      final adapter = _buildAdapter({
        '$_baseUrl/series-ch-2/': (body: _novelHtml, redirectTo: null),
      });

      final data = await adapter.fetchChapterImages(
        'series-ch-2',
        _buildConfig(textChapter: validMarker),
      );

      expect(data, isNotNull);
      expect(data!.images, isEmpty);
      expect(data.hasVideo, isFalse);
      expect(data.isTextChapter, isTrue);
      expect(data.textPageUrl, '$_baseUrl/series-ch-2/');
      expect(data.prevChapterId, 'series-ch-1');
      expect(data.nextChapterId, 'series-ch-3');
    });

    test(
      'empty broken comic negative: returns empty images and null textPageUrl',
      () async {
        final adapter = _buildAdapter({
          '$_baseUrl/broken-ch-1/': (body: _emptyBrokenHtml, redirectTo: null),
        });

        final data = await adapter.fetchChapterImages(
          'broken-ch-1',
          _buildConfig(textChapter: validMarker),
        );

        expect(data, isNotNull);
        expect(data!.images, isEmpty);
        expect(data.hasVideo, isFalse);
        expect(data.textPageUrl, isNull);
        expect(data.isTextChapter, isFalse);
      },
    );

    test('comic and video negatives keep native behavior even when textChapter configured', () async {
      final adapter = _buildAdapter({
        '$_baseUrl/comic-ch-1/': (body: _comicHtml, redirectTo: null),
        '$_baseUrl/video-ch-1/': (body: _videoHtml, redirectTo: null),
      });
      final cfg = _buildConfig(textChapter: validMarker);

      final comic = await adapter.fetchChapterImages('comic-ch-1', cfg);
      expect(comic!.images, [
        'https://cdn.example.com/ch1/001.jpg',
        'https://cdn.example.com/ch1/002.jpg',
      ]);
      expect(comic.textPageUrl, isNull);
      expect(comic.isTextChapter, isFalse);

      final video = await adapter.fetchChapterImages('video-ch-1', cfg);
      expect(video!.images, isEmpty);
      expect(video.hasVideo, isTrue);
      expect(video.textPageUrl, isNull);
      expect(video.isTextChapter, isFalse);
    });

    test('mixed series routes comic chapters natively and novel chapters via textPageUrl on same config', () async {
      final adapter = _buildAdapter({
        '$_baseUrl/ch-1-comic/': (body: _comicHtml, redirectTo: null),
        '$_baseUrl/ch-2-novel/': (body: _novelHtml, redirectTo: null),
      });
      final cfg = _buildConfig(textChapter: validMarker);

      final ch1 = await adapter.fetchChapterImages('ch-1-comic', cfg);
      final ch2 = await adapter.fetchChapterImages('ch-2-novel', cfg);

      expect(ch1!.images, hasLength(2));
      expect(ch1.isTextChapter, isFalse);
      expect(ch2!.images, isEmpty);
      expect(ch2.isTextChapter, isTrue);
      expect(ch2.textPageUrl, '$_baseUrl/ch-2-novel/');
    });

    test('missing or malformed textChapter leaves novel HTML unrouted (fail closed)', () async {
      final adapter = _buildAdapter({
        '$_baseUrl/series-ch-2/': (body: _novelHtml, redirectTo: null),
      });

      for (final badMarker in [
        null,
        'novel',
        42,
        const <String, dynamic>{},
        const {'selector': ''},
      ]) {
        final data = await adapter.fetchChapterImages(
          'series-ch-2',
          _buildConfig(textChapter: badMarker),
        );
        expect(
          data!.textPageUrl,
          isNull,
          reason: 'failed closed for $badMarker',
        );
        expect(data.isTextChapter, isFalse);
      }
    });

    test('rejects off-origin redirect response fail-closed', () async {
      final adapter = _buildAdapter({
        '$_baseUrl/series-ch-2/': (
          body: _novelHtml,
          redirectTo: 'https://evil.invalid/phish/',
        ),
      });

      final data = await adapter.fetchChapterImages(
        'series-ch-2',
        _buildConfig(textChapter: validMarker),
      );

      expect(data!.textPageUrl, isNull);
      expect(data.isTextChapter, isFalse);
    });
  });
}
