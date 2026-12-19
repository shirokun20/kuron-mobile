// schaleData reader regression: `POST /books/detail/{id}/{key}` carries the
// quality block as a LIST (`{"data": [...]}`), selected via `$.data.0` in the
// shipped hdoujin/schale configs. The selector walk below was Map-only, so
// every List payload resolved to null and the reader returned no pages.
//
// Dio is mocked ([DioAdapter]); no network. All fixtures are synthetic
// (fake host, fake id/key, fake CDN) — no real content identifiers.
library;

import 'package:dio/dio.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

const _apiBase = 'https://api.hdoujin.test';
const _chapterId = '123/abc123def456';
const _detailUrl = 'https://api.hdoujin.test/books/detail/123/abc123def456';
const _pageUrl =
    'https://api.hdoujin.test/books/data/123/abc123def456/7/q0key/0';

Map<String, dynamic> _config({
  String dataSelector = r'$.data.0',
  String quality = '0',
}) => <String, dynamic>{
  'source': 'hdoujin',
  'baseUrl': _apiBase,
  'api': {
    'url': _apiBase,
    'endpoints': {'detail': '/books/detail/{id}'},
    'images': {
      'mode': 'schaleData',
      'quality': quality,
      'dataSelector': dataSelector,
    },
  },
};

GenericRestAdapter _adapter(Dio dio) => GenericRestAdapter(
  dio: dio,
  urlBuilder: const GenericUrlBuilder(baseUrl: _apiBase),
  parser: GenericJsonParser(logger: Logger(level: Level.off)),
  logger: Logger(level: Level.off),
  sourceId: 'hdoujin',
);

void _mockPageData(
  DioAdapter dioAdapter, {
  Map<String, dynamic>? body,
  String pageUrl = _pageUrl,
}) {
  dioAdapter.onGet(
    pageUrl,
    (s) => s.reply(
      200,
      body ??
          {
            'base': 'https://cdn.test/f/',
            'entries': [
              {'path': 'p1.jpg'},
              {'path': '/p2.jpg'},
            ],
          },
    ),
  );
}

void main() {
  late Dio dio;
  late DioAdapter dioAdapter;
  late GenericRestAdapter adapter;

  setUp(() {
    dio = Dio(BaseOptions(baseUrl: _apiBase));
    dioAdapter = DioAdapter(dio: dio, matcher: const UrlRequestMatcher());
    adapter = _adapter(dio);
  });

  group(r'schaleData quality walk ($.data.N)', () {
    test('resolves List data via numeric index (reader path)', () async {
      dioAdapter.onPost(
        _detailUrl,
        (s) => s.reply(200, {
          'data': [
            {'id': '7', 'key': 'q0key'},
          ],
        }),
      );
      _mockPageData(dioAdapter);

      final chapter = await adapter.fetchChapterImages(_chapterId, _config());

      expect(chapter, isNotNull, reason: r'List $.data.0 must resolve');
      expect(chapter!.images, [
        'https://cdn.test/f/p1.jpg',
        'https://cdn.test/f/p2.jpg',
      ]);
    });

    test('control: Map data via named quality still works', () async {
      dioAdapter.onPost(
        _detailUrl,
        (s) => s.reply(200, {
          'data': {
            '1280': {'id': '7', 'key': 'q0key'},
          },
        }),
      );
      // quality "1280" lands in the step-2 URL.
      dioAdapter.onGet(
        'https://api.hdoujin.test/books/data/123/abc123def456/7/q0key/1280',
        (s) => s.reply(200, {
          'base': 'https://cdn.test/f/',
          'entries': [
            {'path': 'p1.jpg'},
          ],
        }),
      );

      final chapter = await adapter.fetchChapterImages(
        _chapterId,
        _config(dataSelector: r'$.data.1280', quality: '1280'),
      );

      expect(chapter, isNotNull);
      expect(chapter!.images, ['https://cdn.test/f/p1.jpg']);
    });

    test('Map with numeric-string key "0" still resolves', () async {
      dioAdapter.onPost(
        _detailUrl,
        (s) => s.reply(200, {
          'data': {
            '0': {'id': '7', 'key': 'q0key'},
          },
        }),
      );
      _mockPageData(dioAdapter);

      final chapter = await adapter.fetchChapterImages(_chapterId, _config());

      expect(chapter, isNotNull, reason: 'Map branch must win for Maps');
      expect(chapter!.images, hasLength(2));
    });

    test('empty List resolves to null (no crash)', () async {
      dioAdapter.onPost(_detailUrl, (s) => s.reply(200, {'data': <dynamic>[]}));

      expect(await adapter.fetchChapterImages(_chapterId, _config()), isNull);
    });

    test('index out of bounds resolves to null', () async {
      dioAdapter.onPost(
        _detailUrl,
        (s) => s.reply(200, {
          'data': [
            {'id': '7', 'key': 'q0key'},
          ],
        }),
      );

      expect(
        await adapter.fetchChapterImages(
          _chapterId,
          _config(dataSelector: r'$.data.5'),
        ),
        isNull,
      );
    });

    test('missing data resolves to null', () async {
      dioAdapter.onPost(_detailUrl, (s) => s.reply(200, {'id': '123'}));

      expect(await adapter.fetchChapterImages(_chapterId, _config()), isNull);
    });

    test('non-numeric segment on List resolves to null', () async {
      dioAdapter.onPost(
        _detailUrl,
        (s) => s.reply(200, {
          'data': [
            {'id': '7', 'key': 'q0key'},
          ],
        }),
      );

      expect(
        await adapter.fetchChapterImages(
          _chapterId,
          _config(dataSelector: r'$.data.foo'),
        ),
        isNull,
      );
    });

    test('fallback base is appended with pipe separator', () async {
      dioAdapter.onPost(
        _detailUrl,
        (s) => s.reply(200, {
          'data': [
            {'id': '7', 'key': 'q0key'},
          ],
        }),
      );
      _mockPageData(
        dioAdapter,
        body: {
          'base': 'https://cdn.test/f/',
          'fallback': 'https://fb.test/g/',
          'entries': [
            {'path': 'p1.jpg'},
          ],
        },
      );

      final chapter = await adapter.fetchChapterImages(_chapterId, _config());

      expect(chapter, isNotNull);
      expect(chapter!.images, [
        'https://cdn.test/f/p1.jpg|https://fb.test/g/p1.jpg',
      ]);
    });
  });
}
