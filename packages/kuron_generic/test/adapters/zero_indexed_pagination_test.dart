// 0-indexed scraper pagination (`pagination.startPage: 0`, xvideos-style
// `p={page}`): UI page 1 is site page 0. A cold-cache page-2 request
// misses the cursor cache, so the `{page}` template fallback must emit
// the shifted site page (`p=1`), not the raw UI page (`p=2` skips one).
// Warm sequential paging must keep using the cached real next-href.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/src/adapters/generic_adapter.dart';
import 'package:kuron_generic/src/adapters/generic_scraper_adapter.dart';
import 'package:kuron_generic/src/parsers/generic_html_parser.dart';
import 'package:kuron_generic/src/url_builder/generic_url_builder.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

const _baseUrl = 'https://zero.test';

Map<String, dynamic> _listBlock({required bool zeroIndexed}) => {
  'container': '.card',
  'fields': {
    'id': {'selector': 'a.series', 'attribute': 'href', 'transform': 'slug'},
    'title': {'selector': '.ttl'},
  },
  'pagination': {'next': '.pager a.next', if (zeroIndexed) 'startPage': 0},
};

Map<String, dynamic> _config({required bool zeroIndexed}) => {
  'source': 'zero',
  'baseUrl': _baseUrl,
  'scraper': {
    'urlPatterns': {
      'search': {
        'url': '/?k={query}',
        'list': _listBlock(zeroIndexed: zeroIndexed),
      },
      'searchPage': {'url': '/?k={query}&p={page}', 'inherits': 'search'},
    },
  },
};

String _pageHtml(int sitePage) {
  final buf = StringBuffer('<html><body>');
  for (var i = 1; i <= 6; i++) {
    buf.write(
      '<div class="card">'
      '<a class="series" href="$_baseUrl/v/s$sitePage-item$i/"></a>'
      '<h4 class="ttl">s$sitePage-item$i</h4></div>',
    );
  }
  buf.write(
    '<div class="pager"><a class="next" href="/?k=x&p=${sitePage + 1}">Next</a></div>'
    '</body></html>',
  );
  return buf.toString();
}

/// Site keyed by raw `p` param (absent = site page 0), records requests.
class _RecordingAdapter implements HttpClientAdapter {
  final List<Uri> requests = [];
  final List<dynamic> bodies = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final uri = options.uri;
    requests.add(uri);
    bodies.add(options.data);
    final sitePage = int.tryParse(uri.queryParameters['p'] ?? '0') ?? 0;
    return ResponseBody.fromString(
      _pageHtml(sitePage),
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
    sourceId: 'zero',
  );
  return (adapter: adapter, recorder: recorder);
}

List<String> _ids(AdapterSearchResult r) => r.items.map((e) => e.id).toList();

/// Serves [_pageHtml] keyed by the trailing numeric path segment
/// (`/items/2/`, `/search/page/2/` → site page 2).
class _PathPageAdapter implements HttpClientAdapter {
  final List<Uri> requests = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options.uri);
    final match = RegExp(r'/(\d+)/?$').firstMatch(options.uri.path);
    final page = match == null ? 1 : int.parse(match.group(1)!);
    return ResponseBody.fromString(
      _pageHtml(page),
      200,
      headers: {
        Headers.contentTypeHeader: ['text/html; charset=utf-8'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

String _cursorHtml(String label, String? nextHref) {
  final buf = StringBuffer('<html><body>');
  for (var i = 1; i <= 6; i++) {
    buf.write(
      '<div class="card">'
      '<a class="series" href="$_baseUrl/v/$label$i/"></a>'
      '<h4 class="ttl">$label$i</h4></div>',
    );
  }
  if (nextHref != null) {
    buf.write(
      '<div class="pager"><a class="next" href="$nextHref">Next</a></div>',
    );
  }
  buf.write('</body></html>');
  return buf.toString();
}

/// Cursor-only site: ignores page params, page 1 links to `?cursor=abc`.
class _CursorRawAdapter implements HttpClientAdapter {
  final List<Uri> requests = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options.uri);
    final isSecond = options.uri.queryParameters['cursor'] == 'abc';
    final body = isSecond
        ? _cursorHtml('c2-', null)
        : _cursorHtml('c1-', '/search?cursor=abc');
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

GenericScraperAdapter _buildWith(HttpClientAdapter httpAdapter) {
  final dio = Dio(BaseOptions(baseUrl: _baseUrl))
    ..httpClientAdapter = httpAdapter;
  return GenericScraperAdapter(
    dio: dio,
    urlBuilder: const GenericUrlBuilder(baseUrl: _baseUrl),
    parser: GenericHtmlParser(logger: Logger(level: Level.off)),
    logger: Logger(level: Level.off),
    sourceId: 'zero',
  );
}

void main() {
  group('0-indexed pagination (startPage: 0)', () {
    test('cold-cache page 2 template fallback emits shifted p=1', () async {
      final (:adapter, :recorder) = _build();
      final config = _config(zeroIndexed: true);

      final r2 = await adapter.search(
        const SearchFilter(query: 'alpha', page: 2),
        config,
      );

      expect(recorder.requests, hasLength(1));
      expect(recorder.requests.single.queryParameters['p'], '1');
      expect(_ids(r2).first, startsWith('s1-'));
    });

    test('warm sequential paging uses the cached next cursor', () async {
      final (:adapter, :recorder) = _build();
      final config = _config(zeroIndexed: true);

      final r1 = await adapter.search(
        const SearchFilter(query: 'alpha', page: 1),
        config,
      );
      expect(_ids(r1).first, startsWith('s0-'));
      expect(r1.hasNextPage, isTrue);

      final r2 = await adapter.search(
        const SearchFilter(query: 'alpha', page: 2),
        config,
      );
      expect(_ids(r2).first, startsWith('s1-'));

      expect(recorder.requests.map((u) => u.queryParameters['p']), [null, '1']);
    });

    test('page 3 cold-cache also shifts (p=2, third site page)', () async {
      final (:adapter, :recorder) = _build();
      final config = _config(zeroIndexed: true);

      final r3 = await adapter.search(
        const SearchFilter(query: 'alpha', page: 3),
        config,
      );

      expect(recorder.requests.single.queryParameters['p'], '2');
      expect(_ids(r3).first, startsWith('s2-'));
    });
  });

  group('raw + POST pagination shifting (item 10)', () {
    Map<String, dynamic> rawConfig() => {
      'source': 'zero',
      'baseUrl': _baseUrl,
      'searchForm': {
        'urlPattern': 'search',
        'params': {
          'query': {'queryParam': 'q', 'type': 'text'},
          'page': {'type': 'page', 'queryParam': 'p'},
        },
      },
      'scraper': {
        'urlPatterns': {
          'search': {
            'url': '/search',
            // No `next` cursor here on purpose: with a cursor selector,
            // cold-cache priming (cursor-only raw templates) would
            // legitimately follow it; this test isolates the shifted
            // appended-param emission.
            'list': {
              'container': '.card',
              'fields': {
                'id': {
                  'selector': 'a.series',
                  'attribute': 'href',
                  'transform': 'slug',
                },
                'title': {'selector': '.ttl'},
              },
              'pagination': {'startPage': 0},
            },
          },
        },
      },
    };

    test('raw: search page 2 appends shifted p=1', () async {
      final (:adapter, :recorder) = _build();

      final result = await adapter.search(
        const SearchFilter(query: 'raw:q=alpha', page: 2),
        rawConfig(),
      );

      expect(recorder.requests, isNotEmpty);
      expect(
        recorder.requests.every((u) => u.queryParameters['p'] == '1'),
        isTrue,
        reason:
            'every raw request must use site page 1 for UI page 2: ${recorder.requests}',
      );
      expect(_ids(result).first, startsWith('s1-'));
    });

    test('POST form {page} emits shifted site page 1 for UI page 2', () async {
      final (:adapter, :recorder) = _build();
      final config = <String, dynamic>{
        'source': 'zero',
        'baseUrl': _baseUrl,
        'scraper': {
          'urlPatterns': {
            'search': {
              'url': '/search/',
              'method': 'post',
              'form': {'q': '{query}', 'p': '{page}'},
              'list': _listBlock(zeroIndexed: true),
            },
            'searchPage': {
              'url': '/search/page/{page}/',
              'method': 'post',
              'form': {'q': '{query}', 'p': '{page}'},
              'inherits': 'search',
            },
          },
        },
      };

      await adapter.search(const SearchFilter(query: 'alpha', page: 2), config);

      expect(recorder.bodies, isNotEmpty);
      final body = recorder.bodies.last;
      final pageValue = body is Map
          ? body['p']?.toString()
          : Uri.splitQueryString(body.toString())['p'];
      expect(pageValue, '1');
    });
  });

  group('standard priming guard (template embeds {page})', () {
    test('non-Page pattern embedding {page}: cold page 2 fetched once, no double-advance', () async {
      final recorder = _PathPageAdapter();
      final adapter = _buildWith(recorder);
      final config = <String, dynamic>{
        'source': 'zero',
        'baseUrl': _baseUrl,
        'scraper': {
          'urlPatterns': {
            'home': {
              'url': '/items/{page}/',
              'list': _listBlock(zeroIndexed: false),
            },
          },
        },
      };

      final result = await adapter.search(const SearchFilter(page: 2), config);

      expect(recorder.requests.map((u) => u.path), ['/items/2/']);
      expect(_ids(result).first, startsWith('s2-'));
    });
  });

  group('raw priming guard (wave 3)', () {
    Map<String, dynamic> rawSearchForm() => {
      'urlPattern': 'search',
      'params': {
        'query': {'queryParam': 'q', 'type': 'text'},
        'page': {'type': 'page', 'queryParam': 'p'},
      },
    };

    test(
      'raw template embedding {page}: priming skipped, single page-2 request',
      () async {
        final recorder = _PathPageAdapter();
        final adapter = _buildWith(recorder);
        final config = <String, dynamic>{
          'source': 'zero',
          'baseUrl': _baseUrl,
          'searchForm': rawSearchForm(),
          'scraper': {
            'urlPatterns': {
              'search': {
                'url': '/search/page/{page}/',
                'list': _listBlock(zeroIndexed: false),
              },
            },
          },
        };

        final result = await adapter.search(
          const SearchFilter(query: 'raw:q=alpha', page: 2),
          config,
        );

        expect(recorder.requests.map((u) => u.path), ['/search/page/2/']);
        expect(_ids(result).first, startsWith('s2-'));
      },
    );

    test(
      'raw cursor-only template: cold page 2 primes via next cursor',
      () async {
        final recorder = _CursorRawAdapter();
        final adapter = _buildWith(recorder);
        final config = <String, dynamic>{
          'source': 'zero',
          'baseUrl': _baseUrl,
          'searchForm': rawSearchForm(),
          'scraper': {
            'urlPatterns': {
              'search': {
                'url': '/search',
                'list': _listBlock(zeroIndexed: false),
              },
            },
          },
        };

        final result = await adapter.search(
          const SearchFilter(query: 'raw:q=alpha', page: 2),
          config,
        );

        expect(recorder.requests, hasLength(2));
        // Priming seeds from the page-1 URL: no fallback page param on
        // the first request, the cursor only on the follow-up.
        expect(recorder.requests.first.queryParameters['p'], isNull);
        expect(recorder.requests.first.queryParameters['q'], 'alpha');
        expect(recorder.requests.last.queryParameters['cursor'], 'abc');
        expect(_ids(result).first, startsWith('c2-'));
      },
    );
  });

  group('per-page override priming guard (actual resolved template)', () {
    test(
      'override targeting requested page: no priming double-advance',
      () async {
        final recorder = _PathPageAdapter();
        final adapter = _buildWith(recorder);
        final config = <String, dynamic>{
          'source': 'zero',
          'baseUrl': _baseUrl,
          'scraper': {
            'urlPatterns': {
              // Cursor-only base template (no {page}) — the wave-3 guard
              // would prime from it; the page-2 override already targets
              // page 2, so priming must be skipped for page 2 only.
              'home': {
                'url': '/items/',
                'pageOverrides': {'2': '/items/page-two/'},
                'list': _listBlock(zeroIndexed: false),
              },
            },
          },
        };

        final result = await adapter.search(
          const SearchFilter(page: 2),
          config,
        );

        expect(recorder.requests.map((u) => u.path), ['/items/page-two/']);
        expect(result.items, isNotEmpty);
      },
    );
  });

  group('unified pageBase precedence (parent pageBase + child startPage)', () {
    test('GET uses nearest-in-chain base: child startPage 1 wins over parent pageBase 0', () async {
      final (:adapter, :recorder) = _build();
      final searchList = _listBlock(zeroIndexed: false);
      (searchList['pagination'] as Map<String, dynamic>)['pageBase'] = 0;
      final config = <String, dynamic>{
        'source': 'zero',
        'baseUrl': _baseUrl,
        'scraper': {
          'urlPatterns': {
            'search': {'url': '/?k={query}', 'list': searchList},
            'searchPage': {
              'url': '/?k={query}&p={page}',
              'inherits': 'search',
              'list': {
                'pagination': {'startPage': 1},
              },
            },
          },
        },
      };

      final result = await adapter.search(
        const SearchFilter(query: 'alpha', page: 2),
        config,
      );

      // Unified rule: nearest chain map wins (child startPage=1), so
      // UI page 2 emits p=2. The old merged-map GET resolution picked
      // the parent pageBase=0 and emitted p=1, disagreeing with
      // form/raw/fallback paths.
      expect(recorder.requests.single.queryParameters['p'], '2');
      expect(_ids(result).first, startsWith('s2-'));
    });
  });

  group('1-indexed pagination regression (no startPage)', () {
    test('cold-cache page 2 keeps raw p=2', () async {
      final (:adapter, :recorder) = _build();
      final config = _config(zeroIndexed: false);

      final r2 = await adapter.search(
        const SearchFilter(query: 'alpha', page: 2),
        config,
      );

      expect(recorder.requests.single.queryParameters['p'], '2');
      expect(_ids(r2).first, startsWith('s2-'));
    });
  });
}
