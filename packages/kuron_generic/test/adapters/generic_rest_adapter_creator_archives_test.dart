// Phase 4: REST creator archives (Kemono/Coomer shapes) in GenericRestAdapter.
library;

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/src/adapters/generic_rest_adapter.dart';
import 'package:kuron_generic/src/parsers/generic_json_parser.dart';
import 'package:kuron_generic/src/readers/rest_attachment_media.dart';
import 'package:kuron_generic/src/url_builder/generic_url_builder.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

const _baseUrl = 'https://kemono.test';
const _mediaBase = 'https://c1.kemono.test/data';

Map<String, dynamic> _config() => {
  'source': 'kemono-test',
  'baseUrl': _baseUrl,
  'defaultLanguage': 'en',
  'api': {
    'url': _baseUrl,
    'endpoints': {
      'search': '/api/v1/posts?q={query}&o={offset}',
      'detail': '/api/v1/{service}/user/{user}/post/{id}',
      'images': '/api/v1/{service}/user/{user}/post/{id}',
    },
    'list': {
      'items': r'$.posts[*]',
      'fields': {
        'id': {'selector': r'$.id', 'composeTemplate': '{service}/{user}/{id}'},
        'service': {'selector': r'$.service'},
        'user': {'selector': r'$.user'},
        'title': {
          'selector': r'$.title',
          'fallbackSelectors': [r'$.substring'],
        },
        'coverUrl': {
          'selector': r'$.file.path',
          'resolveBase': true,
          'fallbackSelectors': [r'$.attachments[0].path'],
        },
      },
      'pagination': {'offsetMode': true, 'pageSize': 50, 'total': r'$.count'},
    },
    'detail': {
      'fields': {
        'id': {'selector': r'$.id', 'composeTemplate': '{service}/{user}/{id}'},
        'service': {'selector': r'$.service'},
        'user': {'selector': r'$.user'},
        'title': {
          'selector': r'$.title',
          'fallbackSelectors': [r'$.substring'],
        },
        'coverUrl': {'selector': r'$.file.path', 'resolveBase': true},
      },
    },
    'images': {'mode': 'attachments', 'mediaBase': _mediaBase},
  },
  'assetHosts': {'media': _mediaBase},
};

GenericRestAdapter _buildAdapter(Dio dio) => GenericRestAdapter(
  dio: dio,
  urlBuilder: const GenericUrlBuilder(baseUrl: _baseUrl),
  parser: GenericJsonParser(logger: Logger(level: Level.off)),
  logger: Logger(level: Level.off),
  sourceId: 'kemono-test',
);

Map<String, dynamic> _post({
  required String id,
  required String user,
  required String service,
  required String title,
  String substring = '',
  dynamic file = const {},
  List<Map<String, String>> attachments = const [],
}) => {
  'id': id,
  'user': user,
  'service': service,
  'title': title,
  'substring': substring,
  'published': '2026-01-07T17:20:52',
  'file': file,
  'attachments': attachments,
};

const _listEnvelope = {'count': 50000, 'true_count': 21780789};

void main() {
  group('decodeRestJsonBody', () {
    test('passes Maps and Lists through', () {
      const map = {'a': 1};
      const list = [1, 2];
      expect(decodeRestJsonBody(map), same(map));
      expect(decodeRestJsonBody(list), same(list));
    });

    test('decodes string bodies regardless of content type', () {
      final decoded = decodeRestJsonBody(
        '{"posts": [], "count": 3}',
      ) as Map<String, dynamic>;
      expect(decoded['count'], 3);
      expect(decodeRestJsonBody('[1,2]'), [1, 2]);
    });

    test('leaves unparsable strings and blanks alone', () {
      expect(decodeRestJsonBody('not json'), 'not json');
      expect(decodeRestJsonBody(''), isNull);
      expect(decodeRestJsonBody('   '), isNull);
      expect(decodeRestJsonBody(42), 42);
    });
  });

  group('splitRestAttachmentMedia', () {
    test('dedupes file/attachment repeats and drops non-media', () {
      final media = splitRestAttachmentMedia(const [
        RestAttachmentEntry(name: 'clip.mp4', url: '$_mediaBase/a.mp4'),
        RestAttachmentEntry(name: 'clip.mp4', url: '$_mediaBase/a.mp4'),
        RestAttachmentEntry(name: 'pic.png', url: '$_mediaBase/b.png'),
        RestAttachmentEntry(name: 'notes.txt', url: '$_mediaBase/n.txt'),
        RestAttachmentEntry(name: '', url: ''),
      ], referer: _baseUrl);
      expect(media.videos, hasLength(1));
      expect(media.videos.single.url, '$_mediaBase/a.mp4');
      expect(media.videos.single.label, 'clip.mp4');
      expect(media.videos.single.referer, _baseUrl);
      expect(media.images, ['$_mediaBase/b.png']);
    });

    test('falls back to Video N labels and keeps hls manifests', () {
      final media = splitRestAttachmentMedia(const [
        RestAttachmentEntry(name: '', url: 'https://cdn.x/s/master.m3u8'),
      ]);
      expect(media.videos, hasLength(1));
      expect(media.videos.single.label, 'Video 1');
      expect(media.videos.single.kind, VideoStreamKind.hls);
      expect(media.images, isEmpty);
    });
  });

  group('GenericRestAdapter creator archives', () {
    late Dio dio;
    late DioAdapter dioAdapter;
    late GenericRestAdapter adapter;

    setUp(() {
      dio = Dio(BaseOptions(baseUrl: _baseUrl));
      dioAdapter = DioAdapter(dio: dio, matcher: const UrlRequestMatcher());
      adapter = _buildAdapter(dio);
    });

    test('parses text/css JSON lists with composite IDs and offsets', () async {
      final body = jsonEncode({
        ..._listEnvelope,
        'posts': [
          _post(
            id: '147648418',
            user: '90822862',
            service: 'patreon',
            title: 'Christmas Livestream',
            file: const {
              'name': '593089088.mp4',
              'path': '/e5/01/593089088.mp4',
            },
            attachments: const [
              {'name': 'Untitled-1.png', 'path': '/5e/ed/Untitled-1.png'},
            ],
          ),
          _post(
            id: '138619219',
            user: '90822862',
            service: 'patreon',
            title: '',
            substring: 'Subpar quick watchparty',
            attachments: const [
              {'name': 'pic.jpg', 'path': 'cover/rel.jpg'},
            ],
          ),
        ],
      });
      dioAdapter.onGet(
        '$_baseUrl/api/v1/posts?q=animation&o=0',
        (server) => server.reply(
          200,
          body,
          headers: {
            Headers.contentTypeHeader: ['text/css; charset=utf-8'],
          },
        ),
      );

      final result = await adapter.search(
        const SearchFilter(query: 'animation', page: 1),
        _config(),
      );

      expect(result.items, hasLength(2));
      expect(result.items[0].id, 'patreon/90822862/147648418');
      expect(result.items[0].title, 'Christmas Livestream');
      expect(result.items[0].coverUrl, '$_mediaBase/e5/01/593089088.mp4');
      expect(result.items[1].id, 'patreon/90822862/138619219');
      expect(result.items[1].title, 'Subpar quick watchparty');
      expect(result.items[1].coverUrl, '$_mediaBase/cover/rel.jpg');
      expect(result.totalItems, 50000);
      expect(result.totalPages, 1000);
      expect(result.hasNextPage, isTrue);
    });

    test('maps page 2 to o=50', () async {
      dioAdapter.onGet(
        '$_baseUrl/api/v1/posts?q=animation&o=50',
        (server) =>
            server.reply(200, jsonEncode({..._listEnvelope, 'posts': []})),
      );

      final result = await adapter.search(
        const SearchFilter(query: 'animation', page: 2),
        _config(),
      );

      expect(result.items, isEmpty);
      expect(result.hasNextPage, isTrue);
      expect(result.totalPages, 1000);
    });

    test('resolves composite detail URLs and fields', () async {
      dioAdapter.onGet(
        '$_baseUrl/api/v1/patreon/user/90822862/post/147648418',
        (server) => server.reply(
          200,
          jsonEncode(
            _post(
              id: '147648418',
              user: '90822862',
              service: 'patreon',
              title: 'Christmas Livestream',
              file: const {'name': 'cover.jpg', 'path': '/e5/01/cover.jpg'},
            ),
          ),
        ),
      );

      final result = await adapter.fetchDetail(
        'patreon/90822862/147648418',
        _config(),
      );

      expect(result.content.id, 'patreon/90822862/147648418');
      expect(result.content.title, 'Christmas Livestream');
      expect(result.content.coverUrl, '$_mediaBase/e5/01/cover.jpg');
    });

    test('maps mixed video/image attachments with dedup', () async {
      dioAdapter.onGet(
        '$_baseUrl/api/v1/fansly/user/u-100/post/p-200',
        (server) => server.reply(
          200,
          jsonEncode(
            _post(
              id: 'p-200',
              user: 'u-100',
              service: 'fansly',
              title: 'Soft morning',
              file: const {
                'name': '810957892877316096.mp4',
                'path': '/d0/92/810957892877316096.mp4',
              },
              attachments: const [
                {
                  'name': '810957892877316096.mp4',
                  'path': '/d0/92/810957892877316096.mp4',
                },
                {'name': 'thumb.png', 'path': '/5e/ed/thumb.png'},
                {'name': 'notes.txt', 'path': '/zz/notes.txt'},
              ],
            ),
          ),
        ),
      );

      final chapter = await adapter.fetchChapterImages(
        'fansly/u-100/p-200',
        _config(),
      );

      expect(chapter, isNotNull);
      expect(chapter!.videoSources, hasLength(1));
      expect(
        chapter.videoSources.single.url,
        '$_mediaBase/d0/92/810957892877316096.mp4',
      );
      expect(chapter.videoSources.single.label, '810957892877316096.mp4');
      expect(chapter.images, ['$_mediaBase/5e/ed/thumb.png']);
      expect(chapter.videoReferer, _baseUrl);
    });

    test('handles empty file, relative and absolute attachments', () async {
      dioAdapter.onGet(
        '$_baseUrl/api/v1/fansly/user/u-100/post/p-300',
        (server) => server.reply(
          200,
          jsonEncode(
            _post(
              id: 'p-300',
              user: 'u-100',
              service: 'fansly',
              title: 'Stills',
              file: const {},
              attachments: const [
                {'name': 'a.png', 'path': 'a/b.png'},
                {'name': 'cdn', 'path': 'https://cdn.x/y.jpg'},
              ],
            ),
          ),
        ),
      );

      final chapter = await adapter.fetchChapterImages(
        'fansly/u-100/p-300',
        _config(),
      );

      expect(chapter, isNotNull);
      expect(chapter!.videoSources, isEmpty);
      expect(chapter.images, ['$_mediaBase/a/b.png', 'https://cdn.x/y.jpg']);
    });

    test(
      'routes empty-query includeTags to genreSearch/tagSearch endpoint',
      () async {
        final dio = Dio(BaseOptions(baseUrl: _baseUrl));
        final mock = DioAdapter(dio: dio);
        final config = {
          'source': 'genre-rest-test',
          'baseUrl': _baseUrl,
          'api': {
            'enabled': true,
            'endpoints': {
              'allGalleries': '/api/browse?page={page}',
              'search': '/api/search?q={query}',
              'genreSearch': '/api/browse?page={page}&genre={tag}',
            },
            'list': {
              'items': r'$.videos[*]',
              'fields': {
                'id': {'selector': r'$.slug'},
                'title': {'selector': r'$.title'},
                'coverUrl': {'selector': r'$.cover', 'resolveBase': true},
              },
            },
          },
        };
        mock.onGet(
          '$_baseUrl/api/browse?page=1&genre=Big+Breasts',
          (server) => server.reply(200, {
            'videos': [
              {'slug': 'ep-1', 'title': 'Episode 1', 'cover': '/c1.jpg'},
            ],
          }),
        );
        final logger = Logger(level: Level.off);
        final adapter = GenericRestAdapter(
          dio: dio,
          urlBuilder: GenericUrlBuilder(baseUrl: _baseUrl),
          parser: GenericJsonParser(logger: logger),
          logger: logger,
          sourceId: 'genre-rest-test',
        );
        final result = await adapter.search(
          const SearchFilter(
            query: '',
            includeTags: [
              FilterItem(id: 1, name: 'Big Breasts', type: 'genre'),
            ],
            page: 1,
          ),
          config,
        );
        expect(result.items.length, 1);
        expect(result.items.first.id, 'ep-1');
      },
    );
  });
}
