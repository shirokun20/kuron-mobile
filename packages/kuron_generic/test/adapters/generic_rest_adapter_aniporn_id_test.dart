// AniPorn composite-id ({video_id}/{dir}) regression tests.
//
// Pins the Dart seams around the kuron-extensions config fix (compose
// template `{id}/{dir}` + tightened contentIdPattern requiring the slug):
// valid items compose to `123/some-dir`; items that would mint a bare
// `{video_id}` are dropped at list mapping (AniPorn-scoped only), with
// envelope pagination untouched.
library;

import 'package:dio/dio.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

const _apiBase = 'https://aniporn.com/api';
const _tightenedPattern =
    r'^(?:(?:https://aniporn\.com)?/video/)?(\d+/[A-Za-z0-9][A-Za-z0-9_-]*)/?(?:[?#][^\s\\]*)?$';

Map<String, dynamic> _anipornConfig({required String composeTemplate}) => {
  'source': 'aniporn',
  'baseUrl': 'https://aniporn.com',
  'contentIdPattern': _tightenedPattern,
  'api': {
    'url': _apiBase,
    'endpoints': {
      'allGalleries': '/json/videos2/latest/..{page}.all...json',
      'search': '/videos2.php?s={query}&page={page}',
    },
    'list': {
      'items': r'$.videos[*]',
      'pagination': {
        'total': {'path': r'$.total_count'},
        'limit': {'path': r'$.params.count'},
      },
      'fields': {
        'dir': {'selector': r'$.dir'},
        'id': {'selector': r'$.video_id', 'composeTemplate': composeTemplate},
        'title': {'selector': r'$.title'},
        'coverUrl': {'selector': r'$.scr'},
      },
    },
  },
};

Map<String, dynamic> _rawdevartLikeConfig() => {
  'source': 'rawdevart',
  'baseUrl': 'https://rawdevart.example.com',
  'contentIdPattern': r'^/manga/([a-z0-9-]+)/?$',
  'api': {
    'url': _apiBase,
    'endpoints': {
      'allGalleries': '/json/videos2/latest/..{page}.all...json',
      'search': '/videos2.php?s={query}&page={page}',
    },
    'list': {
      'items': r'$.videos[*]',
      'pagination': {
        'total': {'path': r'$.total_count'},
        'limit': {'path': r'$.params.count'},
      },
      'fields': {
        'id': {'selector': r'$.video_id'},
        'title': {'selector': r'$.title'},
        'coverUrl': {'selector': r'$.scr'},
      },
    },
  },
};

GenericRestAdapter _buildAdapter(Dio dio, String sourceId) =>
    GenericRestAdapter(
      dio: dio,
      urlBuilder: const GenericUrlBuilder(baseUrl: _apiBase),
      parser: GenericJsonParser(logger: Logger(level: Level.off)),
      logger: Logger(level: Level.off),
      sourceId: sourceId,
    );

DioAdapter _stubPage(Dio dio, int page, Map<String, dynamic> payload) {
  final adapter = DioAdapter(dio: dio, matcher: const UrlRequestMatcher());
  adapter.onGet(
    '$_apiBase/json/videos2/latest/..$page.all...json',
    (server) => server.reply(200, payload),
  );
  return adapter;
}

Map<String, dynamic> _video(int id, String dir) => {
  'video_id': id,
  'dir': dir,
  'title': 'Video $id',
  'scr': 'https://cdn.example.com/$id.jpg',
};

void main() {
  group('AniPorn composite id list mapping', () {
    test('new template {id}/{dir} composes 123/some-dir', () async {
      final dio = Dio(BaseOptions(baseUrl: _apiBase));
      _stubPage(dio, 1, {
        'total_count': 60,
        'params': {'count': 60},
        'videos': [_video(123, 'some-dir')],
      });
      final adapter = _buildAdapter(dio, 'aniporn');

      final result = await adapter.search(
        const SearchFilter(page: 1),
        _anipornConfig(composeTemplate: '{id}/{dir}'),
      );

      expect(result.items, hasLength(1));
      expect(result.items.single.id, '123/some-dir');
      expect(result.totalItems, 60);
    });

    test(
      'old template {video_id}/{dir} drops item instead of minting bare id',
      () async {
        final dio = Dio(BaseOptions(baseUrl: _apiBase));
        _stubPage(dio, 1, {
          'total_count': 60,
          'params': {'count': 60},
          'videos': [_video(123, 'some-dir')],
        });
        final adapter = _buildAdapter(dio, 'aniporn');

        final result = await adapter.search(
          const SearchFilter(page: 1),
          _anipornConfig(composeTemplate: '{video_id}/{dir}'),
        );

        expect(result.items, isEmpty);
        expect(result.totalItems, 60);
      },
    );

    test('missing dir drops item; mixed page keeps only valid', () async {
      final dio = Dio(BaseOptions(baseUrl: _apiBase));
      _stubPage(dio, 1, {
        'total_count': 60,
        'params': {'count': 60},
        'videos': [_video(123, ''), _video(124, 'good-dir')],
      });
      final adapter = _buildAdapter(dio, 'aniporn');

      final result = await adapter.search(
        const SearchFilter(page: 1),
        _anipornConfig(composeTemplate: '{id}/{dir}'),
      );

      expect(result.items.map((c) => c.id), ['124/good-dir']);
    });

    test('all-invalid page keeps envelope totals and hasNext', () async {
      final dio = Dio(BaseOptions(baseUrl: _apiBase));
      _stubPage(dio, 1, {
        'total_count': 120,
        'params': {'count': 60},
        'videos': [_video(123, '')],
      });
      final adapter = _buildAdapter(dio, 'aniporn');

      final result = await adapter.search(
        const SearchFilter(page: 1),
        _anipornConfig(composeTemplate: '{id}/{dir}'),
      );

      expect(result.items, isEmpty);
      expect(result.totalItems, 120);
      // Current behavior pinned: total-only envelope without currentPage
      // leaves hasNext true. Do not fix here.
      expect(result.hasNextPage, isTrue);
    });

    test('page 2 applies same rejection, page math unchanged', () async {
      final dio = Dio(BaseOptions(baseUrl: _apiBase));
      _stubPage(dio, 2, {
        'total_count': 120,
        'params': {'count': 60},
        'videos': [_video(123, ''), _video(125, 'dir-two')],
      });
      final adapter = _buildAdapter(dio, 'aniporn');

      final result = await adapter.search(
        const SearchFilter(page: 2),
        _anipornConfig(composeTemplate: '{id}/{dir}'),
      );

      expect(result.items.map((c) => c.id), ['125/dir-two']);
      expect(result.totalItems, 120);
    });

    test(
      'negative control: pattern-prefix source keeps bare mapped id',
      () async {
        final dio = Dio(BaseOptions(baseUrl: _apiBase));
        _stubPage(dio, 1, {
          'total_count': 60,
          'params': {'count': 60},
          'videos': [_video(123, 'some-dir')],
        });
        final adapter = _buildAdapter(dio, 'rawdevart');

        final result = await adapter.search(
          const SearchFilter(page: 1),
          _rawdevartLikeConfig(),
        );

        expect(result.items, hasLength(1));
        expect(result.items.single.id, '123');
      },
    );
  });
}
