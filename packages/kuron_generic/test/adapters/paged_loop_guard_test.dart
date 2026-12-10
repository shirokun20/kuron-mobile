// Phase 1.3: exact-duplicate loop guard for `mode: paged`.
//
// Sources that repeat the identical page forever (sfmcompile serves the
// same IDs through `/page/999/`) must stop pagination even below the
// overlap-guard item-count threshold.
library;

import 'package:dio/dio.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/src/adapters/generic_scraper_adapter.dart';
import 'package:kuron_generic/src/parsers/generic_html_parser.dart';
import 'package:kuron_generic/src/url_builder/generic_url_builder.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

const _baseUrl = 'https://paged.test';

Map<String, dynamic> _config() => {
  'source': 'paged',
  'baseUrl': _baseUrl,
  'scraper': {
    'urlPatterns': {
      'home': {
        'url': '/',
        'list': {
          'container': '.utao',
          'fields': {
            'id': {
              'selector': 'a.series',
              'attribute': 'href',
              'transform': 'slug',
            },
            'title': {'selector': '.luf > a > h4'},
          },
          'pagination': {
            'mode': 'paged',
            'next': '.hpage a.r',
          },
        },
      },
      'homePage': {
        'url': '/page/{page}/',
        'inherits': 'home',
      },
    },
  },
};

String _pageHtml(List<String> slugs, {String nextHref = '/page/999/'}) {
  final buf = StringBuffer('<html><body>');
  for (final slug in slugs) {
    buf.write(
      '<div class="utao">'
      '<a class="series" href="$_baseUrl/manga/$slug/"></a>'
      '<div class="luf"><a href="$_baseUrl/manga/$slug/"><h4>$slug</h4></a></div>'
      '</div>',
    );
  }
  buf.write(
    '<div class="hpage"><a class="r" href="$nextHref">Next</a></div>'
    '</body></html>',
  );
  return buf.toString();
}

GenericScraperAdapter _buildAdapter(Dio dio) => GenericScraperAdapter(
  dio: dio,
  urlBuilder: const GenericUrlBuilder(baseUrl: _baseUrl),
  parser: GenericHtmlParser(logger: Logger(level: Level.off)),
  logger: Logger(level: Level.off),
  sourceId: 'paged',
);

void _stub(DioAdapter m, String path, String html) {
  m.onGet(
    '$_baseUrl$path',
    (s) => s.reply(200, html, headers: {
      Headers.contentTypeHeader: ['text/html; charset=utf-8'],
    }),
  );
}

void main() {
  group('mode:paged exact-duplicate loop guard (sfmcompile)', () {
    test('identical small page stops pagination but keeps items', () async {
      final dio = Dio(BaseOptions(baseUrl: _baseUrl));
      final m = DioAdapter(dio: dio, matcher: const UrlRequestMatcher());
      final adapter = _buildAdapter(dio);
      final ids = ['manga-1', 'manga-2', 'manga-3'];
      _stub(m, '/', _pageHtml(ids, nextHref: '/page/2/'));
      _stub(m, '/page/2/', _pageHtml(ids));

      await adapter.search(const SearchFilter(query: '', page: 1), _config());
      final r2 = await adapter.search(
        const SearchFilter(query: '', page: 2),
        _config(),
      );
      expect(r2.items, hasLength(3));
      expect(r2.hasNextPage, isFalse);
    });

    test('fresh page keeps paginating in paged mode', () async {
      final dio = Dio(BaseOptions(baseUrl: _baseUrl));
      final m = DioAdapter(dio: dio, matcher: const UrlRequestMatcher());
      final adapter = _buildAdapter(dio);
      _stub(m, '/', _pageHtml(['manga-1', 'manga-2', 'manga-3'], nextHref: '/page/2/'));
      _stub(m, '/page/2/', _pageHtml(['manga-4', 'manga-5', 'manga-6']));

      await adapter.search(const SearchFilter(query: '', page: 1), _config());
      final r2 = await adapter.search(
        const SearchFilter(query: '', page: 2),
        _config(),
      );
      expect(r2.items, hasLength(3));
      expect(r2.hasNextPage, isTrue);
    });
  });
}
