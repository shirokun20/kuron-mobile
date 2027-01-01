// Split REST-list + HTML-detail routing (Item 193).
//
// Config shape under test: `api.enabled == true`, `api.endpoints.detail`
// OMITTED, `scraper.urlPatterns.detail = "/g/{id}"`, and crucially NO
// `scraper.urlPatterns.home` (home would flip the primary adapter to
// GenericScraperAdapter and break fast REST listing/search).
// Expected: search/list via GenericRestAdapter, detail via
// GenericScraperAdapter, incl. `<dl><dt>`-namespaced tags.
library;

import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/src/generic_http_source.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

const _base = 'https://koakuma.test';

const _listJson = '''
{"data":[{"id":"77809","type":"galleries","attributes":{
  "title":"REST Title","pages":12,
  "cover":{"url":"https://img.test/c.jpg"}}}],
 "meta":{"page":{"number":1,"size":48,"total":1}}}
''';

const _detailHtml = '''
<html><head><title>HTML Title</title></head><body>
<h1>HTML Title</h1>
<dl>
  <dt>language</dt>
  <dd><ul class="flex flex-wrap gap-1">
    <li class="max-w-full"><a href="/tags/english">english</a></li>
    <li class="max-w-full"><a href="/tags/japanese">japanese</a></li>
  </ul></dd>
  <dt>artist</dt>
  <dd><ul class="flex flex-wrap gap-1">
    <li class="max-w-full"><a href="/tags/sasamori-tomoe">sasamori tomoe</a></li>
  </ul></dd>
  <dt>female</dt>
  <dd><ul class="flex flex-wrap gap-1">
    <li class="max-w-full"><a href="/tags/big-breasts">big breasts</a></li>
  </ul></dd>
  <dt>group</dt>
  <dd><ul class="flex flex-wrap gap-1">
    <li class="max-w-full"><a href="/tags/riku-no-kotoutei">riku no kotoutei</a></li>
  </ul></dd>
  <dt>uploader</dt>
  <dd><ul class="flex flex-wrap gap-1">
    <li class="max-w-full"><a href="/tags/someuser">someuser</a></li>
  </ul></dd>
</dl>
<section class="rail">
  <div class="rail-cell"><a class="card" href="/hentai/rel-one/"><span class="card-thumb"><img class="poster-img" src="https://img.test/r1.jpg"/></span><span class="card-title">Related One</span></a></div>
  <div class="rail-cell"><a class="card" href="/hentai/rel-two/"><span class="card-thumb"><img class="poster-img" src="https://img.test/r2.jpg"/></span><span class="card-title">Related Two</span></a></div>
</section>
</body></html>
''';

Map<String, dynamic> _config() => <String, dynamic>{
  'source': 'schale-network',
  'baseUrl': _base,
  'network': {'requiresBypass': true},
  'api': {
    'enabled': true,
    'url': '$_base/api/v1',
    'endpoints': {
      'allGalleries': '/galleries?page[number]={page}&page[size]=48',
      'latest': '/galleries?page[number]={page}&page[size]=48',
      'search':
          '/galleries?filter[q]={query}&page[number]={page}&page[size]=48',
      // NOTE: no `detail` endpoint — detail comes from the HTML page.
    },
    'list': {
      'items': r'$.data[*]',
      'fields': {
        'id': {'selector': r'$.id'},
        'title': {'transform': 'cleanText', 'selector': r'$.attributes.title'},
        'coverUrl': {'selector': r'$.attributes.cover.url'},
        'pageCount': {'selector': r'$.attributes.pages'},
      },
    },
  },
  'scraper': {
    'enabled': true,
    'urlPatterns': {
      'detail': '/g/{id}',
      'chapter': '/g/{id}/read/1',
      // NOTE: no `home` — listing/search stay on REST.
    },
    'selectors': {
      'detail': {
        'fields': {
          'title': {'selector': 'h1'},
          'tags': {
            'selector': 'dl a[href^="/tags/"]',
            'multi': true,
            'extractTagObjects': true,
            'groupSelector': 'dt',
          },
        },
      },
    },
  },
};

class _FakeAdapter implements HttpClientAdapter {
  final List<Uri> paths = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    paths.add(options.uri);
    if (options.uri.path.startsWith('/api/v1/galleries')) {
      return ResponseBody.fromString(
        _listJson,
        200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );
    }
    if (options.uri.path == '/g/77809') {
      return ResponseBody.fromString(
        _detailHtml,
        200,
        headers: {
          Headers.contentTypeHeader: [Headers.textPlainContentType],
        },
      );
    }
    return ResponseBody.fromString('{}', 404);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late _FakeAdapter fake;
  late GenericHttpSource source;

  setUp(() {
    fake = _FakeAdapter();
    final dio = Dio(BaseOptions(baseUrl: _base))..httpClientAdapter = fake;
    source = GenericHttpSource(
      rawConfig: _config(),
      dio: dio,
      logger: Logger(level: Level.off),
    );
  });

  test('search uses REST, detail uses HTML with namespaced tags', () async {
    final result = await source.search(
      const SearchFilter(query: 'test', page: 1),
    );
    expect(result.contents, hasLength(1));
    expect(result.contents.single.id, '77809');
    expect(result.contents.single.title, 'REST Title');
    expect(
      fake.paths.map((u) => u.path),
      contains(startsWith('/api/v1/galleries')),
    );

    final detail = await source.getDetail('77809');
    expect(detail.title, 'HTML Title');
    expect(fake.paths.map((u) => u.path), contains('/g/77809'));
    expect(
      fake.paths.map((u) => u.path),
      isNot(contains('/api/v1/galleries/77809')),
      reason: 'detail must not fall back to the tagless REST endpoint',
    );

    final byType = <String, List<String>>{};
    for (final tag in detail.tags) {
      byType.putIfAbsent(tag.type, () => []).add(tag.name);
    }
    expect(byType['language'], ['english', 'japanese']);
    expect(byType['artist'], ['sasamori tomoe']);
    expect(byType['female'], ['big breasts']);
    expect(byType['group'], ['riku no kotoutei']);
    expect(byType['uploader'], ['someuser']);
    expect(detail.tags, hasLength(6));
  });

  // Hybrid related: no REST related route configured, so the scraped
  // `selectors.related` rail on the detail page is the related source.
  // Routing through the REST (search) adapter returned [] immediately.
  test('getRelated scrapes the detail rail on hybrid configs', () async {
    final cfg = _config();
    final scraper = cfg['scraper'] as Map<String, dynamic>;
    final selectors = Map<String, dynamic>.from(scraper['selectors'] as Map);
    scraper['selectors'] = selectors;
    selectors['related'] = <String, dynamic>{
      'container': '.rail-cell',
      'fields': {
        'id': {
          'selector': 'a.card[href]',
          'attribute': 'href',
          'regex': r'/hentai/([^/?#]+)',
        },
        'title': {'selector': '.card-title', 'transform': 'cleanText'},
        'coverUrl': {
          'selector': '.card-thumb img.poster-img',
          'attribute': 'src',
        },
      },
    };
    final dio = Dio(BaseOptions(baseUrl: _base))..httpClientAdapter = fake;
    final hybrid = GenericHttpSource(
      rawConfig: cfg,
      dio: dio,
      logger: Logger(level: Level.off),
    );

    final related = await hybrid.getRelated('77809');
    expect(related.map((c) => c.id), ['rel-one', 'rel-two']);
    expect(related.map((c) => c.title), ['Related One', 'Related Two']);
    expect(fake.paths.map((u) => u.path), contains('/g/77809'));
  });
}
