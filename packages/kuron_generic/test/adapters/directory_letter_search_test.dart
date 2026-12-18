// Directory `letterSearch` routing: `{letter}` placeholder interpolation,
// `letterTransform` (upper/lower), and coverless A–Z slug id extraction.
//
// Covers `ui.directory` mode `letter` (anichin shape): the cubit fetches
// `raw:patternKey=letterSearch&letter=<L>` and the adapter must resolve it
// to the configured `letterSearch` URL with the transformed letter.
library;

import 'package:dio/dio.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/src/adapters/generic_scraper_adapter.dart';
import 'package:kuron_generic/src/parsers/generic_html_parser.dart';
import 'package:kuron_generic/src/routing/search_query_routing.dart';
import 'package:kuron_generic/src/url_builder/generic_url_builder.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

const _baseUrl = 'https://letter.example.com';

const _listHtml = '''
<html><body>
<ul class="acn-azlist">
  <li><a href="https://letter.example.com/seri/naruto/">Naruto</a></li>
  <li><a href="https://letter.example.com/seri/solo-leveling/">Solo Leveling</a></li>
</ul>
</body></html>
''';

const _listBlock = {
  'container': 'ul.acn-azlist li',
  'fields': {
    // NOTE: no `coverUrl` field — directory `text` layout is coverless.
    'id': {'selector': 'a[href]', 'attribute': 'href', 'transform': 'slug'},
    'title': {'selector': 'a'},
  },
};

Map<String, dynamic> _configWithLetter({
  required String letterUrl,
  String? letterTransform,
}) {
  final letterSearch = <String, dynamic>{'url': letterUrl, 'list': _listBlock};
  if (letterTransform != null) {
    letterSearch['letterTransform'] = letterTransform;
  }
  return {
    'source': 'anichinlike',
    'baseUrl': _baseUrl,
    'scraper': {
      'urlPatterns': {
        'directory': {'url': '/az-lists/', 'list': _listBlock},
        'letterSearch': letterSearch,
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
    sourceId: 'anichinlike',
  );
  return (adapter, DioAdapter(dio: dio, matcher: const UrlRequestMatcher()));
}

void _stub(DioAdapter dioAdapter, String url) {
  dioAdapter.onGet(
    url,
    (s) => s.reply(
      200,
      _listHtml,
      headers: {
        Headers.contentTypeHeader: ['text/html; charset=utf-8'],
      },
    ),
  );
}

SearchQueryRouting _routing() => SearchQueryRouting(
  logger: Logger(level: Level.off),
  sourceId: 'anichinlike',
);

void main() {
  group('SearchQueryRouting.applyLetterTransform', () {
    test('upper / lower / absent / unknown', () {
      final routing = _routing();
      expect(routing.applyLetterTransform('s', 'upper'), 'S');
      expect(routing.applyLetterTransform('S', 'lower'), 's');
      expect(routing.applyLetterTransform('S', null), 'S');
      expect(routing.applyLetterTransform('S', 'weird'), 'S');
      expect(routing.applyLetterTransform('s', ' UPPER '), 'S');
    });
  });

  group('directory letterSearch ({letter} in query template)', () {
    test('letter is upper-transformed into abjad={letter}', () async {
      final dio = Dio(BaseOptions(baseUrl: _baseUrl));
      final (adapter, dioAdapter) = _buildAdapter(dio);
      _stub(dioAdapter, '$_baseUrl/az-lists/?abjad=S');

      final result = await adapter.search(
        const SearchFilter(
          query: 'raw:patternKey=letterSearch&letter=s',
          page: 1,
        ),
        _configWithLetter(
          letterUrl: '/az-lists/?abjad={letter}',
          letterTransform: 'upper',
        ),
      );

      // Coverless rows still extract clean slug ids and titles.
      expect(result.items, hasLength(2));
      expect(result.items.map((e) => e.id), ['naruto', 'solo-leveling']);
      expect(result.items.map((e) => e.title), ['Naruto', 'Solo Leveling']);
      for (final item in result.items) {
        expect(item.coverUrl, isEmpty);
      }
    });

    test('no transform keeps the letter as typed', () async {
      final dio = Dio(BaseOptions(baseUrl: _baseUrl));
      final (adapter, dioAdapter) = _buildAdapter(dio);
      _stub(dioAdapter, '$_baseUrl/az-lists/?abjad=s');

      final result = await adapter.search(
        const SearchFilter(
          query: 'raw:patternKey=letterSearch&letter=s',
          page: 1,
        ),
        _configWithLetter(letterUrl: '/az-lists/?abjad={letter}'),
      );

      expect(result.items, hasLength(2));
      expect(result.items.first.id, 'naruto');
    });
  });

  group('directory letterSearch ({letter} in path template)', () {
    test('letter is lower-transformed into the path', () async {
      final dio = Dio(BaseOptions(baseUrl: _baseUrl));
      final (adapter, dioAdapter) = _buildAdapter(dio);
      _stub(dioAdapter, '$_baseUrl/a-z/s/');

      final result = await adapter.search(
        const SearchFilter(
          query: 'raw:patternKey=letterSearch&letter=S',
          page: 1,
        ),
        _configWithLetter(
          letterUrl: '/a-z/{letter}/',
          letterTransform: 'lower',
        ),
      );

      expect(result.items, hasLength(2));
      expect(result.items.map((e) => e.id), ['naruto', 'solo-leveling']);
    });
  });
}
