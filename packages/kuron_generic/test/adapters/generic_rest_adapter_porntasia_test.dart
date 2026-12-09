import 'package:dio/dio.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

void main() {
  group('GenericRestAdapter Porntasia support', () {
    const apiBase = 'https://api.pt1269.com';
    const imgBase = 'https://img.pt1269.com';

    final rawConfig = <String, dynamic>{
      'source': 'porntasia',
      'baseUrl': 'https://porntasia.app',
      'assetHosts': {'media': imgBase},
      'network': {
        'headers': {
          'Origin': 'https://porntasia.app',
          'Referer': 'https://porntasia.app/',
        },
      },
      'api': {
        'url': apiBase,
        'endpoints': {
          'allGalleries': '/pwa/videos/anime/list?order=time&page={page}&limit=25&lang=en&platform=web',
          'search': '/pwa/videos/anime/keyword?keyword={query}&page={page}&limit=25&lang=en&platform=web',
          'detail': '/pwa/video/info/{id}?lang=en&platform=web&limit=25&token=&video_type=anime',
          'images': '/pwa/video/info/{id}?lang=en&platform=web&limit=25&token=&video_type=anime',
        },
        'list': {
          'items': r'$.response.videos[*]',
          'pagination': {'total': r'$.response.total_results', 'pageSize': 25},
          'fields': {
            'id': {'selector': r'$.video_id'},
            'title': {'selector': r'$.video_title'},
            'coverUrl': {'selector': r'$.video_thumb', 'resolveBase': true},
          },
        },
        'detail': {
          'fields': {
            'id': {'selector': r'$.response.video_id'},
            'title': {'selector': r'$.response.video_title'},
            'coverUrl': {'selector': r'$.response.cover', 'resolveBase': true},
            'tags': {
              'selector': r'$.response.video_tags[*].name',
              'multi': true,
            },
          },
        },
        'images': {
          'mode': 'videoMap',
          'videoMapPath': r'$.response.video_urls',
          'excludeKeys': ['intro'],
          'mediaBase': apiBase,
          'referer': 'https://porntasia.app/',
        },
      },
    };

    GenericRestAdapter buildAdapter(Dio dio) => GenericRestAdapter(
      dio: dio,
      urlBuilder: const GenericUrlBuilder(baseUrl: apiBase),
      parser: GenericJsonParser(logger: Logger(level: Level.off)),
      logger: Logger(level: Level.off),
      sourceId: 'porntasia',
    );

    test('resolves list and detail coverUrl against assetHosts.thumbnail', () async {
      final dio = Dio(BaseOptions(baseUrl: apiBase));
      final adapter = DioAdapter(dio: dio, matcher: const UrlRequestMatcher());
      adapter.onGet(
        '$apiBase/pwa/videos/anime/list?order=time&page=1&limit=25&lang=en&platform=web',
        (server) => server.reply(200, {
          'status': {'code': 200, 'message': 'OK'},
          'response': {
            'total_results': 50,
            'page': 1,
            'videos': [
              {
                'video_id': 14306,
                'video_title': 'Natsu to Hako Episode 1',
                'video_thumb': '/data-optim/anime-videos/abc/thumb/abc.jpg',
              },
            ],
          },
        }),
      );
      adapter.onGet(
        '$apiBase/pwa/video/info/14306?lang=en&platform=web&limit=25&token=&video_type=anime',
        (server) => server.reply(200, {
          'status': {'code': 200, 'message': 'OK'},
          'response': {
            'video_id': 14306,
            'video_title': 'Natsu to Hako Episode 1',
            'cover': '/data-optim/anime-videos/abc/cover/abc.jpg',
            'video_tags': [
              {'id': 15, 'name': 'creampie'},
            ],
            'video_urls': {
              'intro': '/mediaWeb/anime/intro/14306.m3u8',
              '240': '/mediaWeb/anime/240/14306.m3u8',
              '480': '/mediaWeb/anime/480/14306.m3u8',
            },
          },
        }),
      );

      final rest = buildAdapter(dio);
      final list = await rest.search(
        const SearchFilter(query: '', page: 1),
        rawConfig,
      );
      expect(list.items, hasLength(1));
      expect(list.items.single.id, '14306');
      expect(
        list.items.single.coverUrl,
        '$imgBase/data-optim/anime-videos/abc/thumb/abc.jpg',
      );

      final detail = await rest.fetchDetail('14306', rawConfig);
      expect(
        detail.content.coverUrl,
        '$imgBase/data-optim/anime-videos/abc/cover/abc.jpg',
      );

      final chapterData = await rest.fetchChapterImages('14306', rawConfig);
      expect(chapterData, isNotNull);
      expect(chapterData!.videoSources.map((v) => v.label), ['480p', '240p']);
      expect(chapterData.videoSources.map((v) => v.url), [
        '$apiBase/mediaWeb/anime/480/14306.m3u8',
        '$apiBase/mediaWeb/anime/240/14306.m3u8',
      ]);
      expect(chapterData.videoSources.first.kind, VideoStreamKind.hls);
      expect(chapterData.videoSources.first.referer, 'https://porntasia.app/');
    });
  });
}
