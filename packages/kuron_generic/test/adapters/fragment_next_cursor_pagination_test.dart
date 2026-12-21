// Fragment-only Next anchors (AsianGirl `#search` / `#videos`) must not
// become a cached next-page cursor: resolving them against the current
// page repeats page 1 forever. `hasNext` stays true (the enabled Next
// element exists) so pagination falls through to the explicit
// `searchPage` / `genreSearchPage` `{page}` templates.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/src/adapters/generic_adapter.dart';
import 'package:kuron_generic/src/adapters/generic_scraper_adapter.dart';
import 'package:kuron_generic/src/parsers/generic_html_parser.dart';
import 'package:kuron_generic/src/parsers/html_field_extract.dart';
import 'package:kuron_generic/src/url_builder/generic_url_builder.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

const _baseUrl = 'https://frag.test';

Map<String, dynamic> _listBlock() => {
  'container': '.card',
  'fields': {
    'id': {'selector': 'a.series', 'attribute': 'href', 'transform': 'slug'},
    'title': {'selector': '.ttl'},
  },
  'pagination': {'next': '.pager a.next'},
};

Map<String, dynamic> _config() => {
  'source': 'frag',
  'baseUrl': _baseUrl,
  'scraper': {
    'urlPatterns': {
      'search': {
        'url': '/search?q={query}&from_videos={page}',
        'list': _listBlock(),
      },
      'searchPage': {
        'url': '/search?q={query}&from_videos={page}',
        'inherits': 'search',
      },
      'genreSearch': {'url': '/genre/{tag}/?from={page}', 'list': _listBlock()},
      'genreSearchPage': {
        'url': '/genre/{tag}/?from={page}',
        'inherits': 'genreSearch',
      },
    },
  },
};

String _pageHtml(String page, String fragment) {
  final buf = StringBuffer('<html><body>');
  for (var i = 1; i <= 6; i++) {
    buf.write(
      '<div class="card">'
      '<a class="series" href="$_baseUrl/v/p$page-item$i/"></a>'
      '<h4 class="ttl">p$page-item$i</h4></div>',
    );
  }
  buf.write(
    '<div class="pager"><a class="next" href="$fragment">Next</a></div>'
    '</body></html>',
  );
  return buf.toString();
}

/// Serves page-specific items keyed by any of the page query params the
/// templates use, recording every requested URI.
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
    final page =
        uri.queryParameters['from_videos'] ??
        uri.queryParameters['from'] ??
        uri.queryParameters['p'] ??
        uri.queryParameters['page'] ??
        '1';
    final fragment = uri.path.contains('genre') ? '#videos' : '#search';
    return ResponseBody.fromString(
      _pageHtml(page, fragment),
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
    sourceId: 'frag',
  );
  return (adapter: adapter, recorder: recorder);
}

List<String> _ids(AdapterSearchResult r) => r.items.map((e) => e.id).toList();

void main() {
  group('extractListPage fragment-only Next anchor', () {
    final parser = GenericHtmlParser(logger: Logger(level: Level.off));

    Map<String, dynamic> run(String html) => extractListPage(
      parser,
      html_parser.parse(html),
      const ListPageJob(
        container: '.card',
        fields: {
          'id': {
            'selector': 'a.series',
            'attribute': 'href',
            'transform': 'slug',
          },
          'title': {'selector': '.ttl'},
        },
        nextSelector: '.pager a.next',
      ),
      'https://frag.test/search?q=x&from_videos=1',
      _baseUrl,
    );

    const card =
        '<div class="card"><a class="series" href="https://frag.test/v/one/"></a>'
        '<h4 class="ttl">One</h4></div>';

    test('href="#search" keeps hasNext but yields no cursor URL', () {
      final html =
          '<html><body>$card'
          '<div class="pager"><a class="next" href="#search">Next</a></div>'
          '</body></html>';
      final result = run(html);
      expect(result['hasNextByLink'], isTrue);
      expect(result['nextPageUrl'], isNull);
    });

    test('href="#videos" keeps hasNext but yields no cursor URL', () {
      final html =
          '<html><body>$card'
          '<div class="pager"><a class="next" href="#videos">Next</a></div>'
          '</body></html>';
      final result = run(html);
      expect(result['hasNextByLink'], isTrue);
      expect(result['nextPageUrl'], isNull);
    });

    test('extractEnabledLinkUrl rejects fragment-only, keeps real links', () {
      final doc = html_parser.parse(
        '<div class="pager"><a class="next" href="#search">Next</a></div>',
      );
      expect(hasEnabledLink(doc, '.pager a.next'), isTrue);
      expect(
        extractEnabledLinkUrl(
          doc,
          '.pager a.next',
          baseUrl: 'https://frag.test/search?q=x',
        ),
        isNull,
      );

      final realDoc = html_parser.parse(
        '<div class="pager"><a class="next" href="/search?page=2">Next</a></div>',
      );
      expect(
        extractEnabledLinkUrl(
          realDoc,
          '.pager a.next',
          baseUrl: 'https://frag.test/search?q=x&from_videos=1',
        ),
        'https://frag.test/search?page=2',
      );
    });

    test('hx-get wins over a fragment-only href', () {
      final doc = html_parser.parse(
        '<div class="pager"><a class="next" href="#search" '
        'hx-get="/search?page=2">Next</a></div>',
      );
      expect(
        extractEnabledLinkUrl(
          doc,
          '.pager a.next',
          baseUrl: 'https://frag.test/search?q=x&from_videos=1',
        ),
        'https://frag.test/search?page=2',
      );
    });
  });

  group('adapter pagination with fragment-only Next', () {
    test('text search pages 2 and 3 use the searchPage template', () async {
      final (:adapter, :recorder) = _build();
      final config = _config();

      final r1 = await adapter.search(
        const SearchFilter(query: 'alpha', page: 1),
        config,
      );
      expect(_ids(r1).first, startsWith('p1-'));
      expect(r1.hasNextPage, isTrue);
      expect(r1.nextPageUrl, isNull);

      final r2 = await adapter.search(
        const SearchFilter(query: 'alpha', page: 2),
        config,
      );
      expect(_ids(r2).first, startsWith('p2-'));
      expect(r2.hasNextPage, isTrue);

      final r3 = await adapter.search(
        const SearchFilter(query: 'alpha', page: 3),
        config,
      );
      expect(_ids(r3).first, startsWith('p3-'));
      expect(r3.hasNextPage, isTrue);

      expect(recorder.requests.map((u) => u.queryParameters['from_videos']), [
        '1',
        '2',
        '3',
      ]);
    });

    test('genre browse pages 2 and 3 use genreSearchPage', () async {
      final (:adapter, :recorder) = _build();
      final config = _config();

      final r1 = await adapter.search(
        const SearchFilter(query: 'genre:Action', page: 1),
        config,
      );
      expect(_ids(r1).first, startsWith('p1-'));
      expect(r1.hasNextPage, isTrue);
      expect(r1.nextPageUrl, isNull);

      final r2 = await adapter.search(
        const SearchFilter(query: 'genre:Action', page: 2),
        config,
      );
      expect(_ids(r2).first, startsWith('p2-'));
      expect(r2.hasNextPage, isTrue);

      final r3 = await adapter.search(
        const SearchFilter(query: 'genre:Action', page: 3),
        config,
      );
      expect(_ids(r3).first, startsWith('p3-'));
      expect(r3.hasNextPage, isTrue);

      expect(recorder.requests.map((u) => u.queryParameters['from']), [
        '1',
        '2',
        '3',
      ]);
    });

    test('raw search pages 2 and 3 use the searchPage template', () async {
      final (:adapter, :recorder) = _build();
      final config = _config();

      final r1 = await adapter.search(
        const SearchFilter(query: 'raw:query=alpha', page: 1),
        config,
      );
      expect(_ids(r1).first, startsWith('p1-'));
      expect(r1.hasNextPage, isTrue);
      expect(r1.nextPageUrl, isNull);

      final r2 = await adapter.search(
        const SearchFilter(query: 'raw:query=alpha', page: 2),
        config,
      );
      expect(_ids(r2).first, startsWith('p2-'));
      expect(r2.hasNextPage, isTrue);

      final r3 = await adapter.search(
        const SearchFilter(query: 'raw:query=alpha', page: 3),
        config,
      );
      expect(_ids(r3).first, startsWith('p3-'));
      expect(r3.hasNextPage, isTrue);

      final pages = recorder.requests
          .map(
            (u) =>
                u.queryParameters['from_videos'] ??
                u.queryParameters['from'] ??
                u.queryParameters['p'] ??
                u.queryParameters['page'],
          )
          .toList();
      expect(pages, containsAll(['2', '3']));
    });
  });
}
