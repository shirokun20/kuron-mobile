// Phase 2.1: `tagSearch` routing must not require `genreSearch`.
//
// Sources with only a plain-tag taxonomy (hstream, aihuangdou) expose
// `tagSearch` alone; a `tag`-typed includeTags entry must still route to
// it instead of falling through to an unconfigured pattern.
library;

import 'package:dio/dio.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/src/adapters/generic_scraper_adapter.dart';
import 'package:kuron_generic/src/parsers/generic_html_parser.dart';
import 'package:kuron_generic/src/url_builder/generic_url_builder.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

const _baseUrl = 'https://tagsonly.example.com';

const _listHtml = '''
<html><body>
<div class="bsx">
  <a href="https://tagsonly.example.com/v/one/">
    <div class="tt">One</div>
  </a>
</div>
<div class="pagination"><a class="next" href="/tag/3d/page/2/">Next</a></div>
</body></html>
''';

Map<String, dynamic> _configWith(List<String> patterns) {
  const listBlock = {
    'container': 'div.bsx',
    'fields': {
      'id': {
        'selector': 'a[href]',
        'attribute': 'href',
        'transform': 'slug',
      },
      'title': {'selector': '.tt'},
    },
    'pagination': {'next': '.pagination .next'},
  };
  const urls = {
    'tagSearch': '/tag/{tag}/',
    'genreSearch': '/genre/{tag}/',
  };
  return {
    'source': 'tagsonly',
    'baseUrl': _baseUrl,
    'scraper': {
      'urlPatterns': {
        for (final p in patterns) p: {'url': urls[p], 'list': listBlock},
      },
      'selectors': {
        'detail': {'fields': {}},
      },
    },
  };
}

(GenericScraperAdapter, DioAdapter) _buildAdapter(Dio dio) {
  final adapter = GenericScraperAdapter(
    dio: dio,
    urlBuilder: const GenericUrlBuilder(baseUrl: _baseUrl),
    parser: GenericHtmlParser(logger: Logger(level: Level.off)),
    logger: Logger(level: Level.off),
    sourceId: 'tagsonly',
  );
  return (adapter, DioAdapter(dio: dio, matcher: const UrlRequestMatcher()));
}

void _stub(DioAdapter dioAdapter, String url) {
  dioAdapter.onGet(
    url,
    (s) => s.reply(200, _listHtml, headers: {
      Headers.contentTypeHeader: ['text/html; charset=utf-8'],
    }),
  );
}

void main() {
  group('tagSearch without genreSearch (Phase 2.1)', () {
    test('tag type routes to tagSearch when genreSearch is missing', () async {
      final dio = Dio(BaseOptions(baseUrl: _baseUrl));
      final (adapter, dioAdapter) = _buildAdapter(dio);
      _stub(dioAdapter, '$_baseUrl/tag/3d/');

      final result = await adapter.search(
        const SearchFilter(
          query: '',
          page: 1,
          includeTags: [
            FilterItem(id: 0, name: 'tag:3d', type: 'tag'),
          ],
        ),
        _configWith(const ['tagSearch']),
      );

      expect(result.items, hasLength(1));
      expect(result.items.first.title, 'One');
    });

    test('genre type falls back to tagSearch when genreSearch is missing',
        () async {
      final dio = Dio(BaseOptions(baseUrl: _baseUrl));
      final (adapter, dioAdapter) = _buildAdapter(dio);
      _stub(dioAdapter, '$_baseUrl/tag/action/');

      final result = await adapter.search(
        const SearchFilter(
          query: '',
          page: 1,
          includeTags: [
            FilterItem(id: 0, name: 'genre:action', type: 'genre'),
          ],
        ),
        _configWith(const ['tagSearch']),
      );

      expect(result.items, hasLength(1));
    });

    test('genre type still prefers genreSearch when both exist', () async {
      final dio = Dio(BaseOptions(baseUrl: _baseUrl));
      final (adapter, dioAdapter) = _buildAdapter(dio);
      _stub(dioAdapter, '$_baseUrl/genre/action/');

      final result = await adapter.search(
        const SearchFilter(
          query: '',
          page: 1,
          includeTags: [
            FilterItem(id: 0, name: 'genre:action', type: 'genre'),
          ],
        ),
        _configWith(const ['tagSearch', 'genreSearch']),
      );

      expect(result.items, hasLength(1));
    });
  });
}
