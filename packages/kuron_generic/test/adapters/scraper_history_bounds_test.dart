import 'package:dio/dio.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/src/adapters/generic_scraper_adapter.dart';
import 'package:kuron_generic/src/parsers/generic_html_parser.dart';
import 'package:kuron_generic/src/url_builder/generic_url_builder.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

const _baseUrl = 'https://bounds.test';

String _pageHtml(List<String> slugs, {String nextHref = '/page/2/'}) {
  final buf = StringBuffer('<html><body>');
  buf.write('<input type="hidden" name="search_nonce" value="nonce-abc-123">');
  for (final slug in slugs) {
    buf.write(
      '<div class="utao">'
      '<a class="series" href="$_baseUrl/manga/$slug/"></a>'
      '<div class="luf"><a href="$_baseUrl/manga/$slug/"><h4>$slug</h4></a></div>'
      '</div>',
    );
  }
  buf.write('<div class="hpage"><a class="r" href="$nextHref">Next</a></div>');
  buf.write('</body></html>');
  return buf.toString();
}

Map<String, dynamic> _searchConfig() => {
  'source': 'bounds',
  'baseUrl': _baseUrl,
  'scraper': {
    'urlPatterns': {
      'search': {
        'url': '/search/{query}/',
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
          'pagination': {'alt': '.hpage a.r'},
        },
      },
    },
  },
};

Map<String, dynamic> _postSearchConfig(int nonceIndex) => {
  'source': 'bounds',
  'baseUrl': _baseUrl,
  'scraper': {
    'urlPatterns': {
      'search': {
        'method': 'post',
        'url': '/search/',
        'form': {'q': '{query}', 'nonce': '{nonce}'},
        'nonce': {
          'url': '/nonce/$nonceIndex/',
          'pattern': "search_nonce[^>]*?value=['\"]([^'\"]+)",
        },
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
          'pagination': {'alt': '.hpage a.r'},
        },
      },
    },
  },
};

GenericScraperAdapter _buildAdapter(Dio dio) => GenericScraperAdapter(
  dio: dio,
  urlBuilder: const GenericUrlBuilder(baseUrl: _baseUrl),
  parser: GenericHtmlParser(logger: Logger()),
  logger: Logger(),
  sourceId: 'bounds',
);

/// Catch-all stub: every GET/POST resolves with list HTML so thousands of
/// distinct query URLs work without per-URL stubs.
Dio _buildCatchAllDio() {
  final dio = Dio(BaseOptions(baseUrl: _baseUrl));
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        handler.resolve(
          Response(
            requestOptions: options,
            statusCode: 200,
            data: _pageHtml(const ['alpha', 'beta', 'gamma', 'delta', 'epsi']),
            headers: Headers.fromMap({
              Headers.contentTypeHeader: ['text/html; charset=utf-8'],
            }),
          ),
        );
      },
    ),
  );
  return dio;
}

void main() {
  group('scraper query-history bounds', () {
    test('1000+ unique filter queries stay bounded', () async {
      final adapter = _buildAdapter(_buildCatchAllDio());
      final config = _searchConfig();

      const queryCount = 1100;
      for (var i = 0; i < queryCount; i++) {
        final result = await adapter.search(
          SearchFilter(query: 'query-$i'),
          config,
        );
        expect(result.items, hasLength(5));
        expect(result.hasNextPage, isTrue);
      }

      expect(
        adapter.paginationCursorCacheSizeForTesting,
        lessThanOrEqualTo(
          GenericScraperAdapter.maxPaginationCursorEntriesForTesting,
        ),
      );
      expect(
        adapter.prevPageIdsCacheSizeForTesting,
        lessThanOrEqualTo(GenericScraperAdapter.maxPrevPageIdEntriesForTesting),
      );
      // 1100 distinct keys against a 256-entry cap: eviction must have run.
      expect(adapter.paginationCursorCacheSizeForTesting, lessThan(queryCount));
      expect(adapter.prevPageIdsCacheSizeForTesting, lessThan(queryCount));
    });

    test('evicted query still returns items via safe re-fetch', () async {
      final adapter = _buildAdapter(_buildCatchAllDio());
      final config = _searchConfig();

      for (var i = 0; i < 1100; i++) {
        await adapter.search(SearchFilter(query: 'query-$i'), config);
      }
      // 'query-0' was evicted long ago: results still correct (overlap
      // guard simply skips when previous IDs are gone).
      final reread = await adapter.search(
        const SearchFilter(query: 'query-0'),
        config,
      );
      expect(reread.items, hasLength(5));
    });

    test('overlap guard fires for a fresh duplicate page run', () async {
      final adapter = _buildAdapter(_buildCatchAllDio());
      final config = _searchConfig();

      await adapter.search(const SearchFilter(query: 'dupes'), config);
      final page2 = await adapter.search(
        const SearchFilter(query: 'dupes', page: 2),
        config,
      );
      // Catch-all serves identical IDs on both pages: guard stops pagination
      // but keeps the (deduplicated) items.
      expect(page2.items, hasLength(5));
      expect(page2.hasNextPage, isFalse);
    });

    test('nonce cache evicts LRU and re-fetches after eviction', () async {
      final adapter = _buildAdapter(_buildCatchAllDio());

      const bootstrapCount = 100;
      for (var i = 0; i < bootstrapCount; i++) {
        final result = await adapter.search(
          SearchFilter(query: 'post-$i'),
          _postSearchConfig(i),
        );
        expect(result.items, hasLength(5));
      }

      expect(
        adapter.searchNonceCacheSizeForTesting,
        lessThanOrEqualTo(
          GenericScraperAdapter.maxSearchNonceEntriesForTesting,
        ),
      );
      expect(adapter.searchNonceCacheSizeForTesting, lessThan(bootstrapCount));

      // First bootstrap URL was evicted: search still succeeds via a fresh
      // bootstrap GET instead of failing on a stale/missing nonce.
      final retry = await adapter.search(
        const SearchFilter(query: 'post-0-again'),
        _postSearchConfig(0),
      );
      expect(retry.items, hasLength(5));
      expect(
        adapter.searchNonceCacheSizeForTesting,
        lessThanOrEqualTo(
          GenericScraperAdapter.maxSearchNonceEntriesForTesting,
        ),
      );
    });
  });
}
