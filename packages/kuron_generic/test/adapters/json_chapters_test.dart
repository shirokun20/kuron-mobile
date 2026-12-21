// Regression tests for the `json` chapters mode (scraper detail).
//
// ZinManga-shaped sites render detail chapters only via a JSON endpoint
// (`GET /api/comics/{id}/chapters?per_page=-1&order=desc` ->
// `data.chapters[]` with `chapter_slug` / `chapter_name` / `updated_at`);
// the static DOM carries `href="#"` placeholders, so HTML extraction
// yields no usable chapter identity. The mode fetches the JSON list,
// maps fields (templates resolve `{id}` = content id and sibling keys),
// preserves server order (decimal chapters included), dedupes by
// id/url, and falls back to DOM extraction on any failure.
//
// Dio is mocked ([DioAdapter]); no real HTTP calls are made.
// Run with:
//   dart test packages/kuron_generic/test/adapters/json_chapters_test.dart
library;

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:kuron_generic/src/adapters/generic_scraper_adapter.dart';
import 'package:kuron_generic/src/parsers/generic_html_parser.dart';
import 'package:kuron_generic/src/url_builder/generic_url_builder.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

const _baseUrl = 'https://zinmanga.test';
const _comicId = 'solo-leveling';
const _chaptersPath = '/api/comics/$_comicId/chapters';

Map<String, dynamic> _config() => {
  'source': 'zinmanga',
  'baseUrl': _baseUrl,
  'scraper': {
    'urlPatterns': {'detail': '/manga/{id}/', 'chapter': '/manga/{id}'},
    'selectors': {
      'detail': {
        'fields': {
          'title': {'selector': 'h1.entry-title'},
        },
        'chapters': {
          'mode': 'json',
          'url': '/api/comics/{id}/chapters?per_page=-1&order=desc',
          'itemsPath': 'data.chapters',
          'fields': {
            'id': {'path': 'chapter_slug', 'template': '{id}/{chapter_slug}'},
            'title': {'path': 'chapter_name'},
            'url': {
              'path': 'chapter_slug',
              'template': '/manga/{id}/{chapter_slug}',
            },
            'date': {'path': 'updated_at'},
          },
          // No DOM `container`: on JSON failure the detail falls back to
          // no chapters (empty), never to the `href="#"` placeholders.
        },
      },
    },
  },
};

// Static DOM: only `href="#"` placeholder rows (the detail shell renders
// the real list from the JSON endpoint client-side).
const _detailHtml = '''
<html><body>
<h1 class="entry-title">Solo Leveling</h1>
<ul class="chapter-list">
<li><a href="#">Chapter 55.2</a></li>
<li><a href="#">Chapter 55.1</a></li>
</ul>
</body></html>
''';

Map<String, dynamic> _chaptersPayload(List<Map<String, dynamic>> rows) => {
  'data': {'chapters': rows},
};

const _rows = [
  {
    'chapter_slug': '55-2',
    'chapter_name': 'Chapter 55.2',
    'updated_at': '2026-09-03T10:00:00Z',
  },
  {
    'chapter_slug': '55-1',
    'chapter_name': 'Chapter 55.1',
    'updated_at': '2026-09-02T10:00:00Z',
  },
  {
    'chapter_slug': '55',
    'chapter_name': 'Chapter 55',
    'updated_at': '2026-09-01T10:00:00Z',
  },
  // Duplicate of the first row: must be dropped, first occurrence wins.
  {
    'chapter_slug': '55-2',
    'chapter_name': 'Chapter 55.2 (dup)',
    'updated_at': '2026-09-03T11:00:00Z',
  },
  {
    'chapter_slug': '0',
    'chapter_name': 'Chapter 0',
    'updated_at': '2026-01-01T00:00:00Z',
  },
  // Missing slug: skipped, never a chapter with an empty id.
  {'chapter_name': 'Chapter ?', 'updated_at': '2026-01-02T00:00:00Z'},
];

void main() {
  group('fetchDetail() — json chapters mode', () {
    late Dio dio;
    late DioAdapter dioAdapter;
    late List<RequestOptions> captured;
    late GenericScraperAdapter adapter;

    setUp(() {
      dio = Dio(BaseOptions(baseUrl: _baseUrl));
      dioAdapter = DioAdapter(dio: dio, matcher: const UrlRequestMatcher());
      captured = <RequestOptions>[];
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            captured.add(options);
            handler.next(options);
          },
        ),
      );
      adapter = GenericScraperAdapter(
        dio: dio,
        urlBuilder: const GenericUrlBuilder(baseUrl: _baseUrl),
        parser: GenericHtmlParser(logger: Logger(level: Level.off)),
        logger: Logger(level: Level.off),
        sourceId: 'zinmanga',
      );

      dioAdapter.onGet(
        '$_baseUrl/manga/$_comicId/',
        (s) => s.reply(
          200,
          _detailHtml,
          headers: {
            Headers.contentTypeHeader: ['text/html; charset=utf-8'],
          },
        ),
      );
    });

    void stubChapters(String body, {int status = 200}) {
      dioAdapter.onGet(
        '$_baseUrl$_chaptersPath?per_page=-1&order=desc',
        (s) => s.reply(
          status,
          body,
          headers: {
            Headers.contentTypeHeader: ['application/json; charset=utf-8'],
          },
        ),
      );
    }

    test(
      'maps JSON chapters in server order, deduped, decimals kept',
      () async {
        stubChapters(jsonEncode(_chaptersPayload(_rows)));

        final detail = await adapter.fetchDetail(_comicId, _config());
        final chapters = detail.content.chapters ?? [];

        expect(chapters.map((c) => c.title).toList(), [
          'Chapter 55.2',
          'Chapter 55.1',
          'Chapter 55',
          'Chapter 0',
        ]);
        expect(chapters.map((c) => c.id).toList(), [
          '$_comicId/55-2',
          '$_comicId/55-1',
          '$_comicId/55',
          '$_comicId/0',
        ]);
        expect(chapters.first.url, '$_baseUrl/manga/$_comicId/55-2');
        expect(chapters.first.uploadDate, DateTime.utc(2026, 9, 3, 10));
        expect(chapters.last.uploadDate, DateTime.utc(2026, 1, 1));
      },
    );

    test('substitutes {id} and sends per_page=-1&order=desc', () async {
      stubChapters(jsonEncode(_chaptersPayload(_rows)));
      await adapter.fetchDetail(_comicId, _config());

      final request = captured.lastWhere((r) => r.path.contains(_chaptersPath));
      expect(request.method, 'GET');
      expect(request.uri.queryParameters['per_page'], '-1');
      expect(request.uri.queryParameters['order'], 'desc');
    });

    test(
      'empty JSON list yields empty chapters, no DOM placeholders',
      () async {
        stubChapters(jsonEncode(_chaptersPayload(const [])));
        final detail = await adapter.fetchDetail(_comicId, _config());
        expect(detail.content.chapters ?? const [], isEmpty);
      },
    );

    test('non-JSON response falls back cleanly to empty chapters', () async {
      stubChapters('<html><body>error</body></html>');
      final detail = await adapter.fetchDetail(_comicId, _config());
      expect(detail.content.chapters ?? const [], isEmpty);
    });

    test('error payload shape falls back cleanly to empty chapters', () async {
      stubChapters(jsonEncode({'error': 'not found'}), status: 404);
      final detail = await adapter.fetchDetail(_comicId, _config());
      expect(detail.content.chapters ?? const [], isEmpty);
    });

    test('non-2xx status rejects an otherwise valid JSON payload', () async {
      stubChapters(jsonEncode(_chaptersPayload(_rows)), status: 404);
      final detail = await adapter.fetchDetail(_comicId, _config());
      expect(detail.content.chapters ?? const [], isEmpty);
    });

    test('body over the 8 MiB byte ceiling falls back cleanly', () async {
      final huge = 'x' * (8 * 1024 * 1024);
      stubChapters(
        jsonEncode(
          _chaptersPayload([
            {
              'chapter_slug': '1',
              'chapter_name': huge,
              'updated_at': '2026-09-03T10:00:00Z',
            },
          ]),
        ),
      );
      final detail = await adapter.fetchDetail(_comicId, _config());
      expect(detail.content.chapters ?? const [], isEmpty);
    });

    test(
      'no usable rows mapped leaves chapters unset for DOM fallback',
      () async {
        // Every JSON row lacks the slug the id/url templates need, so
        // nothing maps; the DOM branch (own container + selectors) must run
        // instead of an assigned empty list suppressing it.
        stubChapters(
          jsonEncode(
            _chaptersPayload([
              {
                'chapter_name': 'Chapter ?',
                'updated_at': '2026-01-02T00:00:00Z',
              },
            ]),
          ),
        );
        final config = _config();
        final chaptersCfg =
            (((config['scraper'] as Map)['selectors'] as Map)['detail']
                    as Map)['chapters']
                as Map<String, dynamic>;
        chaptersCfg['container'] = '.chapter-list li';
        chaptersCfg['fields'] = {
          'id': {'selector': 'a', 'attribute': 'href'},
          'title': {'selector': 'a'},
        };

        final detail = await adapter.fetchDetail(_comicId, config);
        final chapters = detail.content.chapters ?? [];
        // DOM placeholder rows share href="#" identity and dedupe to one;
        // the decisive point is the DOM branch produced it at all.
        expect(chapters, isNotEmpty);
        expect(chapters.first.title, 'Chapter 55.2');
      },
    );

    test('distinct ids sharing one url dedupe to the first row', () async {
      stubChapters(
        jsonEncode(
          _chaptersPayload([
            {
              'chapter_slug': '1',
              'chapter_name': 'Chapter 1',
              'updated_at': '2026-09-03T10:00:00Z',
            },
            {
              'chapter_slug': '2',
              'chapter_name': 'Chapter 2',
              'updated_at': '2026-09-02T10:00:00Z',
            },
          ]),
        ),
      );
      final config = _config();
      final chaptersCfg =
          (((config['scraper'] as Map)['selectors'] as Map)['detail']
                  as Map)['chapters']
              as Map<String, dynamic>;
      // Constant url template: both rows share one url, ids stay distinct.
      (chaptersCfg['fields'] as Map<String, dynamic>)['url'] = {
        'path': 'chapter_slug',
        'template': '/manga/{id}/chapter',
      };

      final detail = await adapter.fetchDetail(_comicId, config);
      final chapters = detail.content.chapters ?? [];
      expect(chapters.map((c) => c.title).toList(), ['Chapter 1']);
    });

    test(
      'placeholder slug components are encoded, slashes preserved',
      () async {
        stubChapters(
          jsonEncode(
            _chaptersPayload([
              {
                'chapter_slug': '55?x=1#frag',
                'chapter_name': 'Injected',
                'updated_at': '2026-09-03T10:00:00Z',
              },
              {
                'chapter_slug': '../evil',
                'chapter_name': 'Traversal',
                'updated_at': '2026-09-02T10:00:00Z',
              },
              {
                'chapter_slug': 'a b/55.5',
                'chapter_name': 'Spaced',
                'updated_at': '2026-09-01T10:00:00Z',
              },
            ]),
          ),
        );
        final detail = await adapter.fetchDetail(_comicId, _config());
        final chapters = detail.content.chapters ?? [];

        expect(chapters.map((c) => c.url).toList(), [
          '$_baseUrl/manga/$_comicId/55%3Fx%3D1%23frag',
          '$_baseUrl/manga/$_comicId/%252E%252E/evil',
          '$_baseUrl/manga/$_comicId/a%20b/55.5',
        ]);
        // No query/fragment injection leaked into the parsed URL.
        final uri = Uri.parse(chapters.first.url);
        expect(uri.query, isEmpty);
        expect(uri.fragment, isEmpty);
      },
    );

    test('relative url template resolves against slash-less base', () async {
      stubChapters(jsonEncode(_chaptersPayload(_rows.take(1).toList())));
      final config = _config();
      final chaptersCfg =
          (((config['scraper'] as Map)['selectors'] as Map)['detail']
                  as Map)['chapters']
              as Map<String, dynamic>;
      (chaptersCfg['fields'] as Map<String, dynamic>)['url'] = {
        'path': 'chapter_slug',
        'template': 'manga/{id}/{chapter_slug}',
      };

      final detail = await adapter.fetchDetail(_comicId, config);
      final chapters = detail.content.chapters ?? [];
      expect(chapters.first.url, '$_baseUrl/manga/$_comicId/55-2');
    });

    test('caps items at maxItems when configured', () async {
      stubChapters(jsonEncode(_chaptersPayload(_rows)));
      final config = _config();
      final chaptersCfg =
          (((config['scraper'] as Map)['selectors'] as Map)['detail']
                  as Map)['chapters']
              as Map<String, dynamic>;
      chaptersCfg['maxItems'] = 2;

      final detail = await adapter.fetchDetail(_comicId, config);
      final chapters = detail.content.chapters ?? [];
      expect(chapters.map((c) => c.title).toList(), [
        'Chapter 55.2',
        'Chapter 55.1',
      ]);
    });

    test(
      'protocol-relative url values are rejected, never replace host',
      () async {
        stubChapters(
          jsonEncode(
            _chaptersPayload([
              {
                'chapter_slug': '//evil.example/ch1',
                'chapter_name': 'Evil',
                'updated_at': '2026-09-03T10:00:00Z',
              },
            ]),
          ),
        );
        final config = _config();
        final chaptersCfg =
            (((config['scraper'] as Map)['selectors'] as Map)['detail']
                    as Map)['chapters']
                as Map<String, dynamic>;
        (chaptersCfg['fields'] as Map<String, dynamic>)['url'] = {
          'path': 'chapter_slug',
          'template': '{chapter_slug}',
        };

        final detail = await adapter.fetchDetail(_comicId, config);
        final chapters = detail.content.chapters ?? [];
        expect(chapters, hasLength(1));
        expect(chapters.first.url, isEmpty);
        expect(chapters.first.url, isNot(contains('evil.example')));
      },
    );

    test('non-http(s) base rejects relative url resolution', () async {
      const ftpBase = 'ftp://zinmanga.test';
      dioAdapter.onGet(
        '$ftpBase/manga/$_comicId/',
        (s) => s.reply(
          200,
          _detailHtml,
          headers: {
            Headers.contentTypeHeader: ['text/html; charset=utf-8'],
          },
        ),
      );
      dioAdapter.onGet(
        '$ftpBase$_chaptersPath?per_page=-1&order=desc',
        (s) => s.reply(
          200,
          jsonEncode(_chaptersPayload(_rows.take(1).toList())),
          headers: {
            Headers.contentTypeHeader: ['application/json; charset=utf-8'],
          },
        ),
      );
      final ftpAdapter = GenericScraperAdapter(
        dio: dio,
        urlBuilder: const GenericUrlBuilder(baseUrl: ftpBase),
        parser: GenericHtmlParser(logger: Logger(level: Level.off)),
        logger: Logger(level: Level.off),
        sourceId: 'zinmanga',
      );

      final detail = await ftpAdapter.fetchDetail(_comicId, _config());
      final chapters = detail.content.chapters ?? [];
      expect(chapters, hasLength(1));
      expect(chapters.first.title, 'Chapter 55.2');
      expect(chapters.first.url, isEmpty);
    });
  });
}
