// Redirect-aware search pagination: when `/search/<q>/` redirects to a
// canonical tag path (`/tag/<slug>/`), the relative `a.nmnext` href
// ("2/") must resolve against the FINAL url, and page 2 must fetch the
// tag path — not repeat `/search/<q>/2/` or `?page=2` on the search URL.
// Pagination cache keys stay keyed by the original query filter, so two
// queries redirecting to different canonical paths never cross cursors.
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

const _baseUrl = 'https://redir.test';

/// Card page for [prefix]; the relative next href stays `"2/"` / `"3/"`
/// so resolution depends entirely on the effective page URL.
String _pageHtml(String prefix, String nextHref) {
  final buf = StringBuffer('<html><body>');
  for (var i = 1; i <= 4; i++) {
    buf.write(
      '<div class="card">'
      '<a class="series" href="$_baseUrl/v/$prefix-item$i/"></a>'
      '<h4 class="ttl">$prefix-item$i</h4></div>',
    );
  }
  buf.write('<a class="nmnext" href="$nextHref">Next</a></body></html>');
  return buf.toString();
}

class _RedirectAdapter implements HttpClientAdapter {
  final List<Uri> requests = [];

  static const _canonical = {
    'cosplay': '/tag/cosplay-IFZL87xN/',
    'other': '/tag/other-XYZ9/',
  };

  String _slug(String pagePrefix) => pagePrefix.split('-').first;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final uri = options.uri;
    requests.add(uri);
    final path = uri.path;

    // Search URL -> canonical tag URL (302).
    final searchMatch = RegExp(r'^/search/([^/]+)/$').firstMatch(path);
    if (searchMatch != null) {
      final target = _canonical[searchMatch.group(1)!];
      if (target != null) {
        return ResponseBody.fromString(
          '',
          302,
          headers: {
            'location': [target],
            Headers.contentTypeHeader: ['text/html; charset=utf-8'],
          },
        );
      }
    }

    // Canonical tag pages: page 1 at slug root, page N at slug/N/.
    final tagMatch = RegExp(r'^/tag/([^/]+)/(\d+)/$').firstMatch(path);
    final tagRootMatch = RegExp(r'^/tag/([^/]+)/$').firstMatch(path);
    final slug = tagMatch?.group(1) ?? tagRootMatch?.group(1);
    if (slug != null) {
      final page = tagMatch == null ? '1' : tagMatch.group(2)!;
      final prefix = '${_slug(slug)}-p$page';
      final next = page == '1' ? '2/' : '/tag/$slug/3/';
      return ResponseBody.fromString(
        _pageHtml(prefix, next),
        200,
        headers: {
          Headers.contentTypeHeader: ['text/html; charset=utf-8'],
        },
      );
    }

    return ResponseBody.fromString(
      'not found',
      404,
      headers: {
        Headers.contentTypeHeader: ['text/html; charset=utf-8'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

({GenericScraperAdapter adapter, _RedirectAdapter recorder}) _build() {
  final recorder = _RedirectAdapter();
  final dio = Dio(BaseOptions(baseUrl: _baseUrl))..httpClientAdapter = recorder;
  final adapter = GenericScraperAdapter(
    dio: dio,
    urlBuilder: const GenericUrlBuilder(baseUrl: _baseUrl),
    parser: GenericHtmlParser(logger: Logger(level: Level.off)),
    logger: Logger(level: Level.off),
    sourceId: 'redir',
  );
  return (adapter: adapter, recorder: recorder);
}

Map<String, dynamic> _config() => {
  'source': 'redir',
  'baseUrl': _baseUrl,
  'scraper': {
    'urlPatterns': {
      'search': {
        'url': '/search/{query}/?page={page}',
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
          'pagination': {'next': 'a.nmnext'},
        },
      },
      'searchPage': {
        'url': '/search/{query}/?page={page}',
        'inherits': 'search',
      },
    },
  },
};

List<String> _ids(AdapterSearchResult r) => r.items.map((e) => e.id).toList();

void main() {
  group('redirect-resolved search pagination', () {
    test(
      'next cursor resolves against canonical tag URL; page 2 fetches it',
      () async {
        final (:adapter, :recorder) = _build();
        final config = _config();

        final r1 = await adapter.search(
          const SearchFilter(query: 'cosplay', page: 1),
          config,
        );
        expect(_ids(r1).first, startsWith('cosplay-p1-'));
        expect(r1.hasNextPage, isTrue);
        expect(
          r1.nextPageUrl,
          '$_baseUrl/tag/cosplay-IFZL87xN/2/',
          reason:
              'href="2/" must resolve against the redirect target, '
              'not /search/cosplay/?page=1',
        );

        recorder.requests.clear();
        final r2 = await adapter.search(
          const SearchFilter(query: 'cosplay', page: 2),
          config,
        );
        expect(_ids(r2).first, startsWith('cosplay-p2-'));
        expect(recorder.requests.map((u) => u.path), [
          '/tag/cosplay-IFZL87xN/2/',
        ]);
        expect(r2.nextPageUrl, '$_baseUrl/tag/cosplay-IFZL87xN/3/');
      },
    );

    test('pagination cursors stay isolated per query', () async {
      final (:adapter, :recorder) = _build();
      final config = _config();

      final c1 = await adapter.search(
        const SearchFilter(query: 'cosplay', page: 1),
        config,
      );
      final o1 = await adapter.search(
        const SearchFilter(query: 'other', page: 1),
        config,
      );
      expect(c1.nextPageUrl, '$_baseUrl/tag/cosplay-IFZL87xN/2/');
      expect(o1.nextPageUrl, '$_baseUrl/tag/other-XYZ9/2/');

      recorder.requests.clear();
      final c2 = await adapter.search(
        const SearchFilter(query: 'cosplay', page: 2),
        config,
      );
      final o2 = await adapter.search(
        const SearchFilter(query: 'other', page: 2),
        config,
      );
      expect(_ids(c2).first, startsWith('cosplay-p2-'));
      expect(_ids(o2).first, startsWith('other-p2-'));
      expect(recorder.requests.map((u) => u.path), [
        '/tag/cosplay-IFZL87xN/2/',
        '/tag/other-XYZ9/2/',
      ]);
    });
  });
}
