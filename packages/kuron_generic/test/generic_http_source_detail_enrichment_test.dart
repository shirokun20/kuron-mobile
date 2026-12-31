// Config-driven REST detail enrichment over a scraper detail (Item #354).
//
// Config shape under test: `api.enabled == true` (REST list), NO
// `api.endpoints.detail` (detail + reader stay on the scraper adapter),
// plus an opt-in `api.detailEnrichment` block whose JSON metadata fills
// title/cover/description/tags/uploader when the scraper HTML shell has
// none. Enrichment must never flip detail/reader to the REST adapter:
// the synthesized scraper chapter and the webviewSniff fallback page
// stay intact, and any enrichment failure degrades to the scraper
// result instead of failing the detail load.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:kuron_generic/src/generic_http_source.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

const _base = 'https://tube.example';
const _contentId = '260957/some-dir';

// Modeled on the real live detail payload shape:
// $.video.title / $.video.thumb / $.video.dir / $.video.user.username,
// with plain-string tags.
const _detailJson = '''
{"video":{
  "id":260957,
  "title":"Real Title From Api",
  "thumb":"https://img.example/thumb.jpg",
  "scr":"https://img.example/screen.jpg",
  "dir":"some-dir",
  "description":"A real description.",
  "tags":["HD","Anime"],
  "user":{"username":"someuser"}}}
''';

// Empty CSR shell: no SSR title/cover/metadata at all.
const _detailHtml = '''
<html><head><title></title></head><body><div id="app"></div></body></html>
''';

const _typedTagsJson = '''
{"video":{
  "id":260957,
  "title":"Real Title From Api",
  "thumb":"https://img.example/thumb.jpg",
  "dir":"some-dir",
  "description":"A real description.",
  "tags":[{"id":7,"name":"HD","type":"tag","slug":"hd-slug","url":"https://tube.example/t/hd"}],
  "user":{"username":"someuser"}}}
''';

const _populatedHtml = '''
<html><head><title>Scraper Page Title</title></head><body>
<h1>Scraper Title</h1>
<img class="cover" src="https://img.example/scraper.jpg">
<img class="page" src="https://img.example/p1.jpg">
<a class="tag" href="/t/alpha">Alpha</a>
<a class="tag" href="/t/hd">HD</a>
</body></html>
''';

enum _EnrichmentMode {
  ok,
  http500,
  malformed,
  slow,
  huge,
  typedTags,
  redirectOk,
  redirectForeign,
  redirectPendingBody,
  redirectEncodedTraversal,
}

Stream<Uint8List> _slowBody() async* {
  await Future<void>.delayed(const Duration(seconds: 3));
  yield Uint8List.fromList('pending'.codeUnits);
}

Map<String, dynamic> _config({
  String endpoint = '/json/video/86400/0/0/{numericId}.json',
  int timeoutSeconds = 5,
  bool withEnrichment = true,
  bool populatedSelectors = false,
}) {
  final config = <String, dynamic>{
    'source': 'tube-example',
    'baseUrl': _base,
    'api': {
      'enabled': true,
      'url': '$_base/api',
      'endpoints': {
        'latest': '/json/videos2/60/..{page}.json',
        'contentUrl': '/video/{contentId}/',
        // NOTE: no `detail` endpoint — detail/reader stay scraper.
      },
      'list': {
        'items': r'$.videos[*]',
        'fields': {
          'dir': {'selector': r'$.dir'},
          'id': {'selector': r'$.video_id', 'composeTemplate': '{id}/{dir}'},
          'title': {'selector': r'$.title', 'transform': 'cleanText'},
          'coverUrl': {'selector': r'$.scr'},
        },
      },
      'detailEnrichment': {
        'endpoint': endpoint,
        'timeoutSeconds': timeoutSeconds,
        'fields': {
          'title': {'selector': r'$.video.title'},
          'coverUrl': {'selector': r'$.video.thumb'},
          'description': {'selector': r'$.video.description'},
          'tags': {'selector': r'$.video.tags[*]'},
          'uploader': {'selector': r'$.video.user.username'},
        },
      },
    },
    'scraper': {
      'enabled': true,
      'urlPatterns': {'detail': '/video/{id}/', 'chapter': '/video/{id}/'},
      'selectors': {
        'detail': {
          'chapters': {
            'container': 'a[rel="chapter"]',
            'addCurrentPageAsChapter': true,
            'defaultTitle': 'Watch',
            'fields': {
              'id': {
                'selector': 'self',
                'attribute': 'href',
                'regex': r'^(?:https://tube\.example)?/video/(\d+/[A-Za-z0-9][A-Za-z0-9_-]*)/?$',
              },
            },
          },
        },
        'reader': {
          'video': {
            'container': 'body',
            'selector': 'video source, video',
            'attribute': 'src',
            'regex': r'^(https://tube\.example/get_file/\S+\.mp4/?(\?\S*)?)$',
            'mode': 'webviewSniff',
            'fallbackToPage': true,
            'referer': 'https://tube.example/',
            'allowedHosts': ['tube.example'],
          },
        },
      },
    },
  };
  if (!withEnrichment) {
    (config['api'] as Map).remove('detailEnrichment');
  }
  if (populatedSelectors) {
    final selectors = ((config['scraper'] as Map)['selectors'] as Map);
    ((selectors['detail'] as Map)['chapters']
            as Map)['addCurrentPageAsChapter'] =
        false;
    (selectors['detail'] as Map)['fields'] = {
      'title': {'selector': 'h1'},
      'coverUrl': {'selector': 'img.cover', 'attribute': 'src'},
      'tags': {'selector': 'a.tag', 'multi': true},
    };
    (selectors['reader'] as Map)['images'] = {
      'selector': 'img.page',
      'attribute': 'src',
    };
  }
  return config;
}

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.mode, {this.populatedHtml = false});

  final _EnrichmentMode mode;
  final bool populatedHtml;
  final List<Uri> paths = [];
  int cancelledEnrichmentRequests = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    paths.add(options.uri);
    final path = options.uri.path;
    if (cancelFuture != null && path.startsWith('/api/json/video/')) {
      unawaited(cancelFuture.then((_) => cancelledEnrichmentRequests++));
    }
    if (path.startsWith('/api/json/video/')) {
      if (mode == _EnrichmentMode.redirectOk &&
          path == '/api/json/video/86400/0/0/260957.json') {
        return ResponseBody.fromString(
          '',
          301,
          headers: {
            'location': ['/api/json/video/canonical/260957.json'],
          },
        );
      }
      if (mode == _EnrichmentMode.redirectOk &&
          path == '/api/json/video/canonical/260957.json') {
        return ResponseBody.fromString(
          _detailJson,
          200,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
      }
      if (mode == _EnrichmentMode.redirectForeign &&
          path == '/api/json/video/86400/0/0/260957.json') {
        return ResponseBody.fromString(
          '',
          301,
          headers: {
            'location': ['https://evil.example/x.json'],
          },
        );
      }
      if (mode == _EnrichmentMode.redirectPendingBody &&
          path == '/api/json/video/86400/0/0/260957.json') {
        return ResponseBody(
          _slowBody(),
          301,
          headers: {
            'location': ['/api/json/video/canonical/260957.json'],
          },
        );
      }
      if (mode == _EnrichmentMode.redirectEncodedTraversal &&
          path == '/api/json/video/86400/0/0/260957.json') {
        return ResponseBody.fromString(
          '',
          301,
          headers: {
            'location': ['/api/json/%2e%2e/secret.json'],
          },
        );
      }
      if (mode == _EnrichmentMode.redirectPendingBody &&
          path == '/api/json/video/canonical/260957.json') {
        return ResponseBody.fromString(
          _detailJson,
          200,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
      }
      switch (mode) {
        case _EnrichmentMode.ok:
          return ResponseBody.fromString(
            _detailJson,
            200,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
            },
          );
        case _EnrichmentMode.http500:
          return ResponseBody.fromString(
            '{"error":1}',
            500,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
            },
          );
        case _EnrichmentMode.malformed:
          return ResponseBody.fromString(
            '<html>not json</html>',
            200,
            headers: {
              Headers.contentTypeHeader: [Headers.textPlainContentType],
            },
          );
        case _EnrichmentMode.slow:
          // Honor cancellation like a real transport: abort wins
          // the race and surfaces as a cancel DioException.
          await Future.any<void>([
            Future<void>.delayed(const Duration(seconds: 3)),
            if (cancelFuture != null)
              cancelFuture.then(
                (_) => throw DioException(
                  requestOptions: options,
                  type: DioExceptionType.cancel,
                ),
              ),
          ]);
          return ResponseBody.fromString(
            _detailJson,
            200,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
            },
          );
        case _EnrichmentMode.redirectOk:
        case _EnrichmentMode.redirectForeign:
        case _EnrichmentMode.redirectPendingBody:
        case _EnrichmentMode.redirectEncodedTraversal:
          // Handled by the pre-switch redirect routes above; any
          // other enrichment path answers 404 (degrades).
          return ResponseBody.fromString('{}', 404);
        case _EnrichmentMode.huge:
          return ResponseBody.fromString(
            '{"video":{"title":"Huge","pad":"${'a' * 1100000}"}}',
            200,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
            },
          );
        case _EnrichmentMode.typedTags:
          return ResponseBody.fromString(
            _typedTagsJson,
            200,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
            },
          );
      }
    }
    if (path == '/video/$_contentId/') {
      return ResponseBody.fromString(
        populatedHtml ? _populatedHtml : _detailHtml,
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

GenericHttpSource _source(_FakeAdapter fake, Map<String, dynamic> config) {
  final dio = Dio(BaseOptions(baseUrl: _base))..httpClientAdapter = fake;
  return GenericHttpSource(
    rawConfig: config,
    dio: dio,
    logger: Logger(level: Level.off),
  );
}

void main() {
  test(
    'enrichment fills title/cover/description/tags/uploader from empty '
    'scraper shell and keeps scraper chapter + webviewSniff reader',
    () async {
      final fake = _FakeAdapter(_EnrichmentMode.ok);
      final source = _source(fake, _config());

      final detail = await source.getDetail(_contentId);

      expect(detail.title, 'Real Title From Api');
      expect(detail.coverUrl, 'https://img.example/thumb.jpg');
      expect(detail.subTitle, 'A real description.');
      expect(
        detail.tags.where((t) => t.type == 'tag').map((t) => t.name),
        containsAll(['HD', 'Anime']),
      );
      expect(
        detail.tags.where((t) => t.type == 'uploader').map((t) => t.name),
        contains('someuser'),
      );

      // {numericId} = first segment of the composite id.
      expect(
        fake.paths.map((u) => u.path),
        contains('/api/json/video/86400/0/0/260957.json'),
      );
      // Detail itself still comes over the scraper detail URL.
      expect(fake.paths.map((u) => u.path), contains('/video/$_contentId/'));

      // Scraper-synthesized chapter preserved verbatim.
      expect(detail.chapters, isNotNull);
      expect(detail.chapters, hasLength(1));
      expect(detail.chapters!.single.id, _contentId);

      // Reader path untouched: webviewSniff fallback replays the
      // canonical watch page instead of any REST images endpoint.
      final chapterData = await source.getChapterImages(_contentId);
      expect(chapterData, isNotNull);
      expect(
        chapterData!.fallbackPageUrl,
        'https://tube.example/video/$_contentId/',
      );
      expect(chapterData.images, isEmpty);
      expect(chapterData.videoUrls, isEmpty);
    },
  );

  test('{id0} placeholder also resolves to the first id segment', () async {
    final fake = _FakeAdapter(_EnrichmentMode.ok);
    final source = _source(fake, _config(endpoint: '/json/video/{id0}.json'));

    final detail = await source.getDetail(_contentId);

    expect(detail.title, 'Real Title From Api');
    expect(
      fake.paths.map((u) => u.path),
      contains('/api/json/video/260957.json'),
    );
  });

  for (final mode in [_EnrichmentMode.http500, _EnrichmentMode.malformed]) {
    test('enrichment failure ($mode) degrades to the scraper result', () async {
      final fake = _FakeAdapter(mode);
      final source = _source(fake, _config());

      final detail = await source.getDetail(_contentId);

      // Scraper-only outcome: placeholder title, no cover, but the
      // synthesized chapter survives and the load does not throw.
      // The enrichment GET must actually have been attempted (a
      // skipped request would pass these degradation asserts
      // vacuously).
      expect(
        fake.paths.map((u) => u.path),
        contains('/api/json/video/86400/0/0/260957.json'),
      );
      expect(fake.paths.map((u) => u.path), contains('/video/$_contentId/'));
      expect(detail.title.trim().toLowerCase(), anyOf('', 'unknown'));
      expect(detail.coverUrl, isEmpty);
      expect(detail.chapters, hasLength(1));
      expect(detail.chapters!.single.id, _contentId);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(
        fake.cancelledEnrichmentRequests,
        mode == _EnrichmentMode.http500 ? 1 : 0,
        reason:
            'error bodies abort at transport; malformed 200 '
            'bodies are read to completion',
      );
    });
  }

  test('enrichment timeout degrades to the scraper result', () async {
    final fake = _FakeAdapter(_EnrichmentMode.slow);
    final source = _source(fake, _config(timeoutSeconds: 1));

    final detail = await source.getDetail(_contentId);

    expect(
      fake.paths.map((u) => u.path),
      contains('/api/json/video/86400/0/0/260957.json'),
    );
    expect(detail.title.trim().toLowerCase(), anyOf('', 'unknown'));
    expect(detail.coverUrl, isEmpty);
    expect(detail.chapters, hasLength(1));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(
      fake.cancelledEnrichmentRequests,
      1,
      reason:
          'the enrichment timer must abort the transport, not '
          'merely abandon the wait',
    );
  });

  test('oversized enrichment body degrades to the scraper result', () async {
    final fake = _FakeAdapter(_EnrichmentMode.huge);
    final source = _source(fake, _config());

    final detail = await source.getDetail(_contentId);

    expect(
      fake.paths.map((u) => u.path),
      contains('/api/json/video/86400/0/0/260957.json'),
    );
    expect(detail.title.trim().toLowerCase(), anyOf('', 'unknown'));
    expect(detail.coverUrl, isEmpty);
    expect(detail.chapters, hasLength(1));
  });

  test('caller cancellation during enrichment propagates as cancel', () async {
    final fake = _FakeAdapter(_EnrichmentMode.slow);
    final source = _source(fake, _config(timeoutSeconds: 15));
    void Function()? abort;
    final future = source.getDetail(
      _contentId,
      onCancel: (callback) => abort = callback,
    );

    // Wait until the enrichment GET is actually in flight.
    for (
      var i = 0;
      i < 100 && !fake.paths.any((u) => u.path.startsWith('/api/json/video/'));
      i++
    ) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(
      fake.paths.map((u) => u.path),
      contains('/api/json/video/86400/0/0/260957.json'),
    );
    expect(abort, isNotNull);
    abort!();

    await expectLater(
      future,
      throwsA(
        isA<DioException>().having(
          (e) => e.type,
          'type',
          DioExceptionType.cancel,
        ),
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(fake.cancelledEnrichmentRequests, 1);
  });

  test('same-origin redirect is followed to canonical metadata', () async {
    final fake = _FakeAdapter(_EnrichmentMode.redirectOk);
    final source = _source(fake, _config());

    final detail = await source.getDetail(_contentId);

    expect(detail.title, 'Real Title From Api');
    expect(
      fake.paths.map((u) => u.path),
      containsAll([
        '/api/json/video/86400/0/0/260957.json',
        '/api/json/video/canonical/260957.json',
      ]),
    );
  });

  test('pending redirect body is discarded without draining', () async {
    final fake = _FakeAdapter(_EnrichmentMode.redirectPendingBody);
    final source = _source(fake, _config());
    final stopwatch = Stopwatch()..start();

    final detail = await source.getDetail(_contentId);

    expect(stopwatch.elapsed, lessThan(const Duration(seconds: 2)));
    expect(detail.title, 'Real Title From Api');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(
      fake.cancelledEnrichmentRequests,
      1,
      reason:
          'the discarded redirect hop must abort at transport, '
          'not merely stop local delivery',
    );
  });

  test('encoded-traversal redirect is rejected', () async {
    final fake = _FakeAdapter(_EnrichmentMode.redirectEncodedTraversal);
    final source = _source(fake, _config());

    final detail = await source.getDetail(_contentId);

    expect(detail.title.trim().toLowerCase(), anyOf('', 'unknown'));
    expect(detail.chapters, hasLength(1));
    expect(fake.paths.map((u) => u.path), isNot(contains('/secret.json')));
    expect(fake.paths.map((u) => u.path), [
      '/video/$_contentId/',
      '/api/json/video/86400/0/0/260957.json',
    ]);
  });

  test('foreign redirect is rejected without contacting the host', () async {
    final fake = _FakeAdapter(_EnrichmentMode.redirectForeign);
    final source = _source(fake, _config());

    final detail = await source.getDetail(_contentId);

    expect(detail.title.trim().toLowerCase(), anyOf('', 'unknown'));
    expect(detail.chapters, hasLength(1));
    expect(fake.paths.map((u) => u.host), isNot(contains('evil.example')));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(
      fake.cancelledEnrichmentRequests,
      1,
      reason: 'the rejected redirect hop must abort at transport',
    );
  });

  test('object tags keep id/slug navigation identity', () async {
    final fake = _FakeAdapter(_EnrichmentMode.typedTags);
    final source = _source(fake, _config());

    final detail = await source.getDetail(_contentId);

    final hd = detail.tags.where((t) => t.name == 'HD').toList();
    expect(hd, hasLength(1));
    expect(hd.single.id, 7);
    expect(hd.single.slug, 'hd-slug');
  });

  test('populated scraper detail merges: enrichment wins title/cover, '
      'tags union, chapters/images identical to unenriched control', () async {
    final fake = _FakeAdapter(_EnrichmentMode.typedTags, populatedHtml: true);
    final enrichedSource = _source(fake, _config(populatedSelectors: true));

    final controlFake = _FakeAdapter(
      _EnrichmentMode.typedTags,
      populatedHtml: true,
    );
    final controlSource = _source(
      controlFake,
      _config(populatedSelectors: true, withEnrichment: false),
    );

    final enriched = await enrichedSource.getDetail(_contentId);
    final control = await controlSource.getDetail(_contentId);

    // Enrichment wins where it extracted a value.
    expect(enriched.title, 'Real Title From Api');
    expect(enriched.coverUrl, 'https://img.example/thumb.jpg');
    // Scraper tags survive the union; the enriched HD row (with
    // slug identity) replaces the bare scraper HD duplicate.
    expect(enriched.tags.map((t) => t.name), containsAll(['Alpha', 'HD']));
    final hd = enriched.tags.where((t) => t.name == 'HD').toList();
    expect(hd, hasLength(1));
    expect(hd.single.slug, 'hd-slug');
    // Chapters and image URLs match the unenriched control, with
    // a non-empty image list so the comparison cannot pass vacuously.
    expect(control.imageUrls, ['https://img.example/p1.jpg']);
    expect(
      (enriched.chapters ?? const []).map((c) => c.id),
      (control.chapters ?? const []).map((c) => c.id),
    );
    expect(enriched.imageUrls, control.imageUrls);
  });

  group('invalid enrichment opt-ins never fire a request', () {
    final cases = <String, Map<String, dynamic> Function()>{
      'absolute foreign endpoint': () =>
          _config(endpoint: 'https://evil.example/x.json'),
      'unresolved placeholder': () =>
          _config(endpoint: '/json/video/{bogus}.json'),
      'dot-dot segment': () =>
          _config(endpoint: '/json/../video/{numericId}.json'),
      'percent-encoded dot segment': () =>
          _config(endpoint: '/json/%2e%2e/video/{numericId}.json'),
      'non-map enrichment block': () {
        final config = _config();
        (config['api'] as Map)['detailEnrichment'] = 'broken';
        return config;
      },
      'non-map fields': () {
        final config = _config();
        ((config['api'] as Map)['detailEnrichment'] as Map)['fields'] =
            <dynamic>[];
        return config;
      },
    };
    for (final entry in cases.entries) {
      test(entry.key, () async {
        final fake = _FakeAdapter(_EnrichmentMode.ok);
        final source = _source(fake, entry.value());

        final detail = await source.getDetail(_contentId);

        expect(fake.paths.map((u) => u.path), ['/video/$_contentId/']);
        expect(detail.title.trim().toLowerCase(), anyOf('', 'unknown'));
        expect(detail.chapters, hasLength(1));
      });
    }
  });

  test('detailTimeout extends by the enrichment budget', () {
    final fake = _FakeAdapter(_EnrichmentMode.ok);
    final enriched = _source(fake, _config(timeoutSeconds: 7));
    final control = _source(fake, _config(withEnrichment: false));

    expect(
      enriched.detailTimeout,
      control.detailTimeout + const Duration(seconds: 7),
    );
  });
}
