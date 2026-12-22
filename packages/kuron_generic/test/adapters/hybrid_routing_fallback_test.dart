// Hybrid-source routing follow-ups (hentaicosplay shape):
// 1. Legacy bare-slug content ids (pre-composite `image/<slug>` ids)
//    resolve through the config-driven `bareSlugFallbackPrefix`:
//    `/{id}` detail/chapter URLs for a bare slug become
//    `/image/<slug>`, while composite ids pass through unchanged.
// 2. Keyword search honors the selected category route: a category
//    declaring `search`/`searchPage` patterns routes text queries to
//    them (e.g. Videos → `/search-video/keyword/{query}/`) instead of
//    always using the generic `search` pattern.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/src/adapters/generic_scraper_adapter.dart';
import 'package:kuron_generic/src/parsers/generic_html_parser.dart';
import 'package:kuron_generic/src/routing/search_query_routing.dart';
import 'package:kuron_generic/src/url_builder/generic_url_builder.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

const _baseUrl = 'https://hybrid.test';

Map<String, dynamic> _listBlock(String href) => {
  'container': '.card',
  'fields': {
    'id': {'selector': 'a.series', 'attribute': 'href', 'transform': 'slug'},
    'title': {'selector': '.ttl'},
  },
  'pagination': {'next': '.pager a.next'},
};

Map<String, dynamic> _scraper() => {
  'urlPatterns': {
    'home': {'url': '/search/', 'list': _listBlock('/image/a1/')},
    'homePage': {'url': '/search/page/{page}/', 'inherits': 'home'},
    'videoHome': {'url': '/search-video/', 'list': _listBlock('/video/v1/')},
    'videoHomePage': {
      'url': '/search-video/page/{page}/',
      'inherits': 'videoHome',
    },
    'search': {'url': '/search/keyword/{query}/', 'inherits': 'home'},
    'searchPage': {
      'url': '/search/keyword/{query}/page/{page}/',
      'inherits': 'home',
    },
    'videoSearch': {
      'url': '/search-video/keyword/{query}/',
      'inherits': 'videoHome',
    },
    'videoSearchPage': {
      'url': '/search-video/keyword/{query}/page/{page}/',
      'inherits': 'videoHome',
    },
    'detail': '/{id}',
    'chapter': '/{id}',
  },
  'routing': {
    'defaultCategory': 'Images',
    'bareSlugFallbackPrefix': 'image',
    'categoryPatterns': {
      'Images': {
        'firstPage': 'home',
        'paged': 'homePage',
        'search': 'search',
        'searchPage': 'searchPage',
      },
      'Videos': {
        'firstPage': 'videoHome',
        'paged': 'videoHomePage',
        'search': 'videoSearch',
        'searchPage': 'videoSearchPage',
      },
    },
  },
  'selectors': {
    'detail': {
      'fields': {
        'title': {'selector': 'h1', 'transform': 'cleanText'},
      },
    },
  },
};

Map<String, dynamic> _config() => {
  'source': 'hybrid',
  'baseUrl': _baseUrl,
  'scraper': _scraper(),
};

String _listHtml() {
  final buf = StringBuffer('<html><body>');
  for (var i = 1; i <= 3; i++) {
    buf.write(
      '<div class="card">'
      '<a class="series" href="$_baseUrl/image/a$i/"></a>'
      '<h4 class="ttl">Item $i</h4></div>',
    );
  }
  buf.write('</body></html>');
  return buf.toString();
}

class _RecordingAdapter implements HttpClientAdapter {
  final List<Uri> requests = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final uri = options.uri;
    requests.add(uri);
    final body = uri.path.contains('search')
        ? _listHtml()
        : '<html><body><h1>Some Title</h1></body></html>';
    return ResponseBody.fromString(
      body,
      200,
      headers: {
        Headers.contentTypeHeader: ['text/html; charset=utf-8'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

({GenericScraperAdapter adapter, _RecordingAdapter recorder}) _build() {
  final recorder = _RecordingAdapter();
  final dio = Dio(BaseOptions(baseUrl: _baseUrl))..httpClientAdapter = recorder;
  final adapter = GenericScraperAdapter(
    dio: dio,
    urlBuilder: const GenericUrlBuilder(baseUrl: _baseUrl),
    parser: GenericHtmlParser(logger: Logger(level: Level.off)),
    logger: Logger(level: Level.off),
    sourceId: 'hybrid',
  );
  return (adapter: adapter, recorder: recorder);
}

SearchQueryRouting _routing() => SearchQueryRouting(
  logger: Logger(level: Level.off),
  sourceId: 'hybrid',
);

void main() {
  group('normalizeBareContentId', () {
    final scraper = _scraper();

    test('bare slug gets the configured prefix', () {
      expect(
        _routing().normalizeBareContentId('legacy-slug', scraper),
        'image/legacy-slug',
      );
    });

    test('composite ids pass through unchanged', () {
      expect(
        _routing().normalizeBareContentId('image/abc', scraper),
        'image/abc',
      );
      expect(
        _routing().normalizeBareContentId('video/abc', scraper),
        'video/abc',
      );
    });

    test('urls, paths, and junk pass through unchanged', () {
      final r = _routing();
      expect(
        r.normalizeBareContentId('https://x.test/abc', scraper),
        'https://x.test/abc',
      );
      expect(r.normalizeBareContentId('/image/abc', scraper), '/image/abc');
      expect(r.normalizeBareContentId('a b', scraper), 'a b');
      expect(r.normalizeBareContentId('', scraper), '');
    });

    test('no configured prefix leaves bare slugs unchanged', () {
      final bare = <String, dynamic>{'routing': <String, dynamic>{}};
      expect(
        _routing().normalizeBareContentId('legacy-slug', bare),
        'legacy-slug',
      );
      expect(
        _routing().normalizeBareContentId('legacy-slug', null),
        'legacy-slug',
      );
    });
  });

  group('resolveSearchPatternKey (per-category keyword routing)', () {
    final scraper = _scraper();
    final urlPatterns = (scraper['urlPatterns'] as Map).cast<String, dynamic>();

    test('selected Videos category routes keyword search to videoSearch', () {
      final r = _routing();
      expect(
        r.resolveSearchPatternKey(
          filter: const SearchFilter(query: 'cos', category: 'Videos'),
          scraper: scraper,
          urlPatternsCfg: urlPatterns,
        ),
        'videoSearch',
      );
      expect(
        r.resolveSearchPatternKey(
          filter: const SearchFilter(query: 'cos', category: 'Videos', page: 2),
          scraper: scraper,
          urlPatternsCfg: urlPatterns,
        ),
        'videoSearchPage',
      );
    });

    test('Images/default category keeps the generic search patterns', () {
      final r = _routing();
      expect(
        r.resolveSearchPatternKey(
          filter: const SearchFilter(query: 'cos', category: 'Images'),
          scraper: scraper,
          urlPatternsCfg: urlPatterns,
        ),
        'search',
      );
      expect(
        r.resolveSearchPatternKey(
          filter: const SearchFilter(query: 'cos'),
          scraper: scraper,
          urlPatternsCfg: urlPatterns,
        ),
        'search',
      );
    });

    test('category route without search keys falls back to search', () {
      final legacy = <String, dynamic>{
        'routing': <String, dynamic>{
          'categoryPatterns': <String, dynamic>{
            'Videos': <String, dynamic>{
              'firstPage': 'videoHome',
              'paged': 'videoHomePage',
            },
          },
        },
      };
      expect(
        _routing().resolveSearchPatternKey(
          filter: const SearchFilter(query: 'cos', category: 'Videos'),
          scraper: legacy,
          urlPatternsCfg: urlPatterns,
        ),
        'search',
      );
    });
  });

  group('effectiveTemplateForPage (override-aware guard input)', () {
    test('page override replaces base template only for its page', () {
      final r = _routing();
      final patterns = <String, dynamic>{
        'home': {
          'url': '/items/',
          'pageOverrides': {'2': '/items/page-two/'},
        },
        'plain': '/x/{page}/',
      };
      final forTwo = r.effectiveTemplateForPage(patterns, 'home', 2);
      expect(forTwo.template, '/items/page-two/');
      expect(forTwo.overrideApplied, isTrue);

      final forThree = r.effectiveTemplateForPage(patterns, 'home', 3);
      expect(forThree.template, '/items/');
      expect(forThree.overrideApplied, isFalse);

      final plain = r.effectiveTemplateForPage(patterns, 'plain', 2);
      expect(plain.template, '/x/{page}/');
      expect(plain.overrideApplied, isFalse);
    });
  });

  group('pageBaseFromPagination shared alias resolution', () {
    test('pageBase wins over startPage; absent yields null', () {
      final r = _routing();
      expect(r.pageBaseFromPagination({'pageBase': 0}), 0);
      expect(r.pageBaseFromPagination({'startPage': 0}), 0);
      expect(r.pageBaseFromPagination({'pageBase': 1, 'startPage': 0}), 1);
      expect(r.pageBaseFromPagination({'pageBase': 0, 'startPage': 1}), 0);
      expect(r.pageBaseFromPagination({'next': '.n'}), isNull);
      expect(r.pageBaseFromPagination(null), isNull);
    });

    test('chain resolution agrees with the shared helper', () {
      final r = _routing();
      final patterns = <String, dynamic>{
        'search': {
          'url': '/search',
          'list': {
            'pagination': {'startPage': 0},
          },
        },
        'searchPage': {'url': '/search', 'inherits': 'search'},
      };
      expect(
        r.resolvePatternPageBase(patterns, 'searchPage'),
        r.pageBaseFromPagination({'startPage': 0}),
      );
      expect(r.resolvePatternPageBase(patterns, 'searchPage'), 0);
    });

    test('nearest chain map wins across aliases: child startPage beats parent pageBase', () {
      final r = _routing();
      final patterns = <String, dynamic>{
        'search': {
          'url': '/s',
          'list': {
            'pagination': {'pageBase': 0},
          },
        },
        'searchPage': {
          'url': '/s',
          'inherits': 'search',
          'list': {
            'pagination': {'startPage': 1},
          },
        },
      };
      // Chain rule (GET/form/raw/fallback all share it): the child's
      // startPage is the nearest declaration and wins.
      expect(r.resolvePatternPageBase(patterns, 'searchPage'), 1);
      // Within a single merged map the alias tie-break still applies.
      expect(r.pageBaseFromPagination({'pageBase': 0, 'startPage': 1}), 0);
    });
  });

  group('ensurePageQueryForStandardSearch inherited pageBase', () {
    test(
      'searchPage inheriting startPage:0 from search emits shifted page',
      () {
        final patterns = <String, dynamic>{
          'search': {
            'url': '/search',
            'list': {
              'pagination': {'startPage': 0},
            },
          },
          'searchPage': {'url': '/search', 'inherits': 'search'},
        };
        final out = _routing().ensurePageQueryForStandardSearch(
          resolvedUrl: 'https://hybrid.test/search',
          patternKey: 'searchPage',
          filter: const SearchFilter(query: 'cos', page: 2),
          rawConfig: {
            'scraper': {'urlPatterns': patterns},
          },
          urlPatternsCfg: patterns,
        );
        // Fallback param name is `paged`; UI page 2 on a 0-indexed site is
        // site page 1 — the inherited base must not be lost.
        expect(out, endsWith('paged=1'));
      },
    );

    test('resolvePatternPageBase walks chains, nearest wins, cycle-safe', () {
      final r = _routing();
      final patterns = <String, dynamic>{
        'leaf': {'inherits': 'mid'},
        'mid': {
          'inherits': 'root',
          'list': {
            'pagination': {'pageBase': 1},
          },
        },
        'root': {
          'list': {
            'pagination': {'startPage': 0},
          },
        },
        'cycleA': {'inherits': 'cycleB'},
        'cycleB': {'inherits': 'cycleA'},
      };
      // Nearest definition wins over the inherited 0.
      expect(r.resolvePatternPageBase(patterns, 'leaf'), 1);
      // Direct + inherited 0-indexed bases resolve.
      expect(r.resolvePatternPageBase(patterns, 'root'), 0);
      patterns['leafOnly'] = {'inherits': 'root'};
      expect(r.resolvePatternPageBase(patterns, 'leafOnly'), 0);
      // Cycles terminate with the 1-indexed default.
      expect(r.resolvePatternPageBase(patterns, 'cycleA'), 1);
      expect(r.resolvePatternPageBase(patterns, 'missing'), 1);
    });
  });

  group('adapter integration', () {
    test('detail fetch prefixes a legacy bare slug with image/', () async {
      final (:adapter, :recorder) = _build();

      await adapter.fetchDetail('legacy-slug', _config());

      expect(recorder.requests.single.path, '/image/legacy-slug');
    });

    test('detail fetch leaves composite ids untouched', () async {
      final (:adapter, :recorder) = _build();

      await adapter.fetchDetail('video/some-clip', _config());

      expect(recorder.requests.single.path, '/video/some-clip');
    });

    test(
      'keyword search with Videos category hits the video search URL',
      () async {
        final (:adapter, :recorder) = _build();

        await adapter.search(
          const SearchFilter(query: 'cos', category: 'Videos'),
          _config(),
        );

        expect(recorder.requests.single.path, '/search-video/keyword/cos/');
      },
    );

    test('category route with only searchPage is not dropped', () {
      final r = _routing();
      expect(
        r.parseCategoryRoute({'searchPage': 'videoSearchPage'}),
        isNotNull,
      );
      expect(
        r.parseCategoryRoute({'searchPage': 'videoSearchPage'})?['searchPage'],
        'videoSearchPage',
      );

      final scraper = <String, dynamic>{
        'routing': <String, dynamic>{
          'categoryPatterns': <String, dynamic>{
            'Videos': <String, dynamic>{'searchPage': 'videoSearchPage'},
          },
        },
      };
      final patterns = <String, dynamic>{
        'search': '/s?q={query}',
        'videoSearchPage': '/vs?q={query}&p={page}',
      };
      // Page 2 uses the declared searchPage even without a search pattern.
      expect(
        r.resolveSearchPatternKey(
          filter: const SearchFilter(query: 'x', category: 'Videos', page: 2),
          scraper: scraper,
          urlPatternsCfg: patterns,
        ),
        'videoSearchPage',
      );
      // Page 1 has no declared search pattern: generic fallback.
      expect(
        r.resolveSearchPatternKey(
          filter: const SearchFilter(query: 'x', category: 'Videos'),
          scraper: scraper,
          urlPatternsCfg: patterns,
        ),
        'search',
      );
    });

    test(
      'keyword search without category keeps the image search URL',
      () async {
        final (:adapter, :recorder) = _build();

        await adapter.search(const SearchFilter(query: 'cos'), _config());

        expect(recorder.requests.single.path, '/search/keyword/cos/');
      },
    );
  });
}
