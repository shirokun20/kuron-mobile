// Generic `list.scriptJson` mode: items parsed from an inline JS JSON
// payload (e.g. `window.initials = {...}`) instead of DOM cards, while
// DOM pagination extraction still runs. Config-driven only — the engine
// knows no source-specific paths, ids, or field names.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/src/adapters/generic_scraper_adapter.dart';
import 'package:kuron_generic/src/parsers/generic_html_parser.dart';
import 'package:kuron_generic/src/readers/reader_image_resolver.dart';
import 'package:kuron_generic/src/url_builder/generic_url_builder.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

const _baseUrl = 'https://example.test';

ReaderImageResolver _resolver() => ReaderImageResolver(
  urlBuilder: const GenericUrlBuilder(baseUrl: _baseUrl),
  parser: GenericHtmlParser(logger: Logger(level: Level.off)),
  logger: Logger(level: Level.off),
  sourceId: 'test',
);

Map<String, dynamic> _fieldSpec() => {
  'id': {'from': 'pageURL', 'regex': r'/videos/[^/]*-(\d+)'},
  'title': 'title',
  'coverUrl': 'thumbURL',
  'duration': 'duration',
};

void main() {
  group('extractScriptJsonItems (resolver unit)', () {
    test('parses searchResult-shaped payload with regex id from pageURL', () {
      final items = _resolver().extractScriptJsonItems(
        _nestedHtml(),
        scriptId: 'window.initials',
        itemsKey: 'searchResult.videoThumbProps',
        fields: _fieldSpec(),
      );
      // The nested-payload fixture goes through the dotted dig; the
      // id-less third entry is dropped (no id field).
      expect(items.map((e) => e['id']), ['111', '222']);
      expect(items.first['title'], 'Alpha');
      expect(items.first['coverUrl'], 'https://cdn.test/a.jpg');
      expect(items.first['duration'], '10:01');
    });

    test('dotted items paths: layoutPage and category shapes', () {
      for (final path in [
        'layoutPage.videoListProps.videoThumbProps',
        'pagesCategoryComponent.trendingVideoListProps.videoThumbProps',
      ]) {
        final segments = path.split('.');
        final payload =
            '{"${segments[0]}":${_nest(segments.sublist(1), _twoItems())}}';
        final html = '<script>window.initials=$payload</script>';
        final items = _resolver().extractScriptJsonItems(
          html,
          scriptId: 'window.initials',
          itemsKey: path,
          fields: _fieldSpec(),
        );
        expect(items.map((e) => e['id']), ['111', '222'], reason: path);
      }
    });

    test('scriptMatch regex group 1 selects the JSON body', () {
      final html =
          '<html><body><script>window.__DATA__ = {"items":['
          '{"pageURL":"https://example.test/videos/solo-42","title":"Solo"}'
          ']};</script></body></html>';
      final items = _resolver().extractScriptJsonItems(
        html,
        scriptMatch: r'window\.__DATA__\s*=\s*(\{.*\});',
        itemsKey: 'items',
        fields: _fieldSpec(),
      );
      expect(items, hasLength(1));
      expect(items.single['id'], '42');
      expect(items.single['title'], 'Solo');
    });

    test('script element id form still resolves', () {
      final html =
          '<script id="data" type="application/json">'
          '{"entries":[{"pageURL":"https://example.test/videos/el-7",'
          '"title":"El"}]}</script>';
      final items = _resolver().extractScriptJsonItems(
        html,
        scriptId: 'data',
        itemsKey: 'entries',
        fields: _fieldSpec(),
      );
      expect(items.single['id'], '7');
    });

    test('guards: malformed JSON, missing script, non-List items', () {
      final r = _resolver();
      expect(
        r.extractScriptJsonItems(
          '<script>window.initials={not json</script>',
          scriptId: 'window.initials',
          itemsKey: 'a.b',
          fields: _fieldSpec(),
        ),
        isEmpty,
      );
      expect(
        r.extractScriptJsonItems(
          '<html><body>no script here</body></html>',
          scriptId: 'window.initials',
          itemsKey: 'a.b',
          fields: _fieldSpec(),
        ),
        isEmpty,
      );
      expect(
        r.extractScriptJsonItems(
          '<script>window.initials={"a":{"b":{"x":1}}}</script>',
          scriptId: 'window.initials',
          itemsKey: 'a.b',
          fields: _fieldSpec(),
        ),
        isEmpty,
        reason: 'items path points at a Map, not a List',
      );
    });

    test('single-quoted script element id resolves', () {
      final html =
          "<script id='data' type=\"application/json\">"
          '{"entries":[{"pageURL":"https://example.test/videos/el-9",'
          '"title":"El"}]}</script>';
      final items = _resolver().extractScriptJsonItems(
        html,
        scriptId: 'data',
        itemsKey: 'entries',
        fields: _fieldSpec(),
      );
      expect(items.single['id'], '9');
    });

    test('maxScriptBytes config above ceiling is clamped to 5MiB', () {
      final pad = 'a' * (6 * 1024 * 1024);
      final html =
          '<script>window.initials={"items":[{"id":"x","pad":"$pad"}]}'
          '</script>';
      expect(
        _resolver().extractScriptJsonItems(
          html,
          scriptId: 'window.initials',
          itemsKey: 'items',
          maxScriptBytes: 64 * 1024 * 1024,
        ),
        isEmpty,
        reason: '6MiB body exceeds the 5MiB ceiling despite the larger cap',
      );
    });

    test('bounded: oversized script and maxItems cap', () {
      final html = _nestedHtml();
      expect(
        _resolver().extractScriptJsonItems(
          html,
          scriptId: 'window.initials',
          itemsKey: 'searchResult.videoThumbProps',
          fields: _fieldSpec(),
          maxScriptBytes: 16,
        ),
        isEmpty,
      );
      expect(
        _resolver().extractScriptJsonItems(
          _nestedHtml(),
          scriptId: 'window.initials',
          itemsKey: 'searchResult.videoThumbProps',
          fields: _fieldSpec(),
          maxItems: 1,
        ),
        hasLength(1),
      );
    });
  });

  group('adapter list.scriptJson integration', () {
    test(
      'scriptJson items win over DOM cards; DOM pagination still extracted',
      () async {
        final recorder = _FixtureAdapter(body: _adapterFixture());
        final adapter = _adapter(recorder);
        final result = await adapter.search(
          const SearchFilter(query: 'alpha', page: 1),
          _config(),
        );
        expect(result.items.map((e) => e.id), ['111', '222']);
        expect(result.items.first.title, 'Alpha');
        expect(result.items.first.coverUrl, 'https://cdn.test/a.jpg');
        expect(result.items.last.coverUrl, 'https://example.test/thumbs/g.jpg');
        expect(result.hasNextPage, isTrue);
        expect(result.nextPageUrl, 'https://example.test/search?p=2');
      },
    );

    test('malformed scriptJson falls back to DOM cards', () async {
      final recorder = _FixtureAdapter(body: _adapterFixture(malformed: true));
      final adapter = _adapter(recorder);
      final result = await adapter.search(
        const SearchFilter(query: 'alpha', page: 1),
        _config(),
      );
      expect(result.items.map((e) => e.id), ['dom-card']);
    });
  });
}

String _twoItems() =>
    '[{"pageURL":"https://example.test/videos/alpha-beta-111",'
    '"title":"Alpha","thumbURL":"https://cdn.test/a.jpg","duration":"10:01"},'
    '{"pageURL":"https://example.test/videos/gamma-222",'
    '"title":"Gamma","thumbURL":"/thumbs/g.jpg","duration":"02:03"}]';

String _nest(List<String> segments, String leafJson) {
  var out = leafJson;
  for (final seg in segments.reversed) {
    out = '{"$seg":$out}';
  }
  return out;
}

String _nestedHtml() =>
    '<script>window.initials={"searchResult":{"videoThumbProps":'
    '${_twoItems()}}}</script>';

String _adapterFixture({bool malformed = false}) {
  final payload = malformed
      ? '{not json'
      : '{"searchResult":{"videoThumbProps":['
            '{"pageURL":"https://example.test/videos/alpha-beta-111",'
            '"title":"Alpha","thumbURL":"https://cdn.test/a.jpg",'
            '"duration":"10:01"},'
            '{"pageURL":"https://example.test/videos/gamma-222",'
            '"title":"Gamma","thumbURL":"/thumbs/g.jpg","duration":"02:03"},'
            '{"title":"no-url"}'
            ']}}';
  return '<html><body>'
      '<div class="card"><a class="series" '
      'href="https://example.test/v/dom-card/"></a>'
      '<h4 class="ttl">Dom Card</h4></div>'
      '<div class="pager"><a class="next" href="/search?p=2">Next</a></div>'
      '<script>window.initials=$payload</script>'
      '</body></html>';
}

class _FixtureAdapter implements HttpClientAdapter {
  _FixtureAdapter({required this.body});
  final String body;
  final List<Uri> requests = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options.uri);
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

GenericScraperAdapter _adapter(_FixtureAdapter recorder) {
  final dio = Dio(BaseOptions(baseUrl: _baseUrl))..httpClientAdapter = recorder;
  return GenericScraperAdapter(
    dio: dio,
    urlBuilder: const GenericUrlBuilder(baseUrl: _baseUrl),
    parser: GenericHtmlParser(logger: Logger(level: Level.off)),
    logger: Logger(level: Level.off),
    sourceId: 'test',
  );
}

Map<String, dynamic> _config() => {
  'source': 'test',
  'baseUrl': _baseUrl,
  'scraper': {
    'urlPatterns': {
      'search': {
        'url': '/search?q={query}&p={page}',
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
          'pagination': {'next': '.pager a.next'},
          'scriptJson': {
            'scriptId': 'window.initials',
            'items': 'searchResult.videoThumbProps',
            'fields': _fieldSpec(),
          },
        },
      },
    },
  },
};
