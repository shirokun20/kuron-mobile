// Phase 2.5 / 2.6: series-parent chapter guard + tagsFromSeries.
//
// - `addCurrentPageAsChapter` must NOT prepend a synthetic `"1"` chapter on
//   series parent pages (`/tv/...`) when real episode chapters exist.
// - `detail.tagsFromSeries` borrows taxonomy from the linked series page
//   when the episode page has no tags (anihentai).
library;

import 'package:dio/dio.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:kuron_generic/src/adapters/generic_scraper_adapter.dart';
import 'package:kuron_generic/src/parsers/generic_html_parser.dart';
import 'package:kuron_generic/src/url_builder/generic_url_builder.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

const _baseUrl = 'https://detail.test';

Map<String, dynamic> _config({
  required String detailPattern,
  Map<String, dynamic>? tagsFromSeries,
}) {
  final detail = <String, dynamic>{
    'fields': {
      'title': {'selector': 'h1.title'},
      'genres': {
        'selector': '.genre a',
        'multi': true,
      },
    },
    'chapters': {
      'container': 'ul.eps li a',
      'fields': {
        'id': {'selector': 'self', 'attribute': 'href'},
        'title': {'selector': 'self'},
      },
      'addCurrentPageAsChapter': true,
    },
  };
  if (tagsFromSeries != null) detail['tagsFromSeries'] = tagsFromSeries;
  return {
    'source': 'detail-guard',
    'baseUrl': _baseUrl,
    'scraper': {
      'urlPatterns': {
        'detail': detailPattern,
        'chapter': detailPattern,
      },
      'selectors': {'detail': detail},
    },
  };
}

GenericScraperAdapter _buildAdapter(Dio dio) => GenericScraperAdapter(
  dio: dio,
  urlBuilder: const GenericUrlBuilder(baseUrl: _baseUrl),
  parser: GenericHtmlParser(logger: Logger(level: Level.off)),
  logger: Logger(level: Level.off),
  sourceId: 'detail-guard',
);

void _stub(DioAdapter m, String path, String html) {
  m.onGet(
    '$_baseUrl$path',
    (s) => s.reply(200, html, headers: {
      Headers.contentTypeHeader: ['text/html; charset=utf-8'],
    }),
  );
}

const _seriesBody = '''
<h1 class="title">Series Title</h1>
<ul class="eps">
  <li><a href="https://detail.test/tv/slug/eps-1/">Episode 1</a></li>
  <li><a href="https://detail.test/tv/slug/eps-2/">Episode 2</a></li>
</ul>
''';

void main() {
  group('addCurrentPageAsChapter series-parent guard (Phase 2.6)', () {
    test('skips synthetic "1" when episode chapters exist', () async {
      final dio = Dio(BaseOptions(baseUrl: _baseUrl));
      final m = DioAdapter(dio: dio, matcher: const UrlRequestMatcher());
      final adapter = _buildAdapter(dio);
      _stub(
        m,
        '/tv/slug/',
        '<html><body>$_seriesBody</body></html>',
      );

      final result = await adapter.fetchDetail(
        'slug',
        _config(detailPattern: '/tv/{id}/'),
      );
      final chapters = result.content.chapters ?? [];
      expect(chapters.map((c) => c.title).toList(), [
        'Episode 1',
        'Episode 2',
      ]);
      expect(chapters.any((c) => c.title == '1'), isFalse);
    });

    test('still adds synthetic "1" for non-series parents', () async {
      final dio = Dio(BaseOptions(baseUrl: _baseUrl));
      final m = DioAdapter(dio: dio, matcher: const UrlRequestMatcher());
      final adapter = _buildAdapter(dio);
      _stub(
        m,
        '/manga/slug/',
        '<html><body>'
        '<h1 class="title">Oneshot</h1>'
        '<ul class="eps">'
        '<li><a href="https://detail.test/manga/slug/eps-1/">Episode 1</a></li>'
        '</ul></body></html>',
      );

      final result = await adapter.fetchDetail(
        'slug',
        _config(detailPattern: '/manga/{id}/'),
      );
      final titles = (result.content.chapters ?? []).map((c) => c.title).toList();
      expect(titles.first, '1');
      expect(titles, hasLength(2));
    });

    test('adds synthetic "1" when no episode-like chapters exist', () async {
      final dio = Dio(BaseOptions(baseUrl: _baseUrl));
      final m = DioAdapter(dio: dio, matcher: const UrlRequestMatcher());
      final adapter = _buildAdapter(dio);
      _stub(
        m,
        '/tv/slug/',
        '<html><body>'
        '<h1 class="title">Series Title</h1>'
        '<ul class="eps">'
        '<li><a href="https://detail.test/watch/trailer-9/">Trailer</a></li>'
        '</ul></body></html>',
      );

      final result = await adapter.fetchDetail(
        'slug',
        _config(detailPattern: '/tv/{id}/'),
      );
      final titles = (result.content.chapters ?? []).map((c) => c.title).toList();
      expect(titles.first, '1');
    });
  });

  group('tagsFromSeries secondary fetch (Phase 2.5)', () {
    test('borrows missing genres from the linked series page', () async {
      final dio = Dio(BaseOptions(baseUrl: _baseUrl));
      final m = DioAdapter(dio: dio, matcher: const UrlRequestMatcher());
      final adapter = _buildAdapter(dio);
      _stub(
        m,
        '/hentai/ep-1/',
        '<html><body>'
        '<h1 class="title">Episode 1</h1>'
        '<a class="series-link" href="https://detail.test/hentai/series-slug/">'
        'Series</a></body></html>',
      );
      _stub(
        m,
        '/hentai/series-slug/',
        '<html><body>'
        '<h1 class="title">Series</h1>'
        '<div class="genre"><a>Action</a><a>Drama</a></div>'
        '</body></html>',
      );

      final result = await adapter.fetchDetail(
        'ep-1',
        _config(
          detailPattern: '/hentai/{id}/',
          tagsFromSeries: {
            'enabled': true,
            'linkSelector': 'a.series-link',
          },
        ),
      );
      final tagNames = result.content.tags.map((t) => t.name).toList();
      expect(tagNames, containsAll(['Action', 'Drama']));
    });

    test('disabled tagsFromSeries leaves episode tagless', () async {
      final dio = Dio(BaseOptions(baseUrl: _baseUrl));
      final m = DioAdapter(dio: dio, matcher: const UrlRequestMatcher());
      final adapter = _buildAdapter(dio);
      _stub(
        m,
        '/hentai/ep-1/',
        '<html><body>'
        '<h1 class="title">Episode 1</h1>'
        '<a class="series-link" href="https://detail.test/hentai/series-slug/">'
        'Series</a></body></html>',
      );

      final result = await adapter.fetchDetail(
        'ep-1',
        _config(detailPattern: '/hentai/{id}/'),
      );
      expect(result.content.tags, isEmpty);
    });
  });
}
