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
        'defaultParams': {'video_type': 'long'},
        'endpoints': {
          'allGalleries': '/pwa/videos/{video_type}/list?order=time&page={page}&limit=25&lang=en&platform=web',
          'search': '/pwa/videos/{video_type}/keyword?keyword={query}&page={page}&limit=25&lang=en&platform=web',
          'detail': '/pwa/video/info/{id1}?lang=en&platform=web&limit=25&token=&video_type={id0}',
          'images': '/pwa/video/info/{id1}?lang=en&platform=web&limit=25&token=&video_type={id0}',
        },
        'list': {
          'items': r'$.response.videos[*]',
          'pagination': {'total': r'$.response.total_results', 'pageSize': 25},
          'fields': {
            'video_type': {'selector': r'$.video_type'},
            'video_id': {'selector': r'$.video_id'},
            'id': {
              'selector': r'$.video_id',
              'composeTemplate': '{video_type}/{video_id}',
            },
            'title': {'selector': r'$.video_title'},
            'coverUrl': {'selector': r'$.video_thumb', 'resolveBase': true},
          },
        },
        'detail': {
          'fields': {
            'video_type': {'selector': r'$.response.video_type'},
            'video_id': {'selector': r'$.response.video_id'},
            'id': {
              'selector': r'$.response.video_id',
              'composeTemplate': '{video_type}/{video_id}',
            },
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

    test('resolves multi-type list/search/detail composite IDs and videoMap HLS', () async {
      final dio = Dio(BaseOptions(baseUrl: apiBase));
      final adapter = DioAdapter(dio: dio, matcher: const UrlRequestMatcher());
      adapter.onGet(
        '$apiBase/pwa/videos/long/list?order=time&page=1&limit=25&lang=en&platform=web',
        (server) => server.reply(200, {
          'status': {'code': 200, 'message': 'OK'},
          'response': {
            'total_results': 50,
            'page': 1,
            'videos': [
              {
                'video_id': 221783,
                'video_type': 'long',
                'video_title': 'JAV Title',
                'video_thumb': '/data-optim/adult-videos/abc/thumb/abc.jpg',
              },
            ],
          },
        }),
      );
      adapter.onGet(
        '$apiBase/pwa/videos/short/list?order=time&page=1&limit=25&lang=en&platform=web',
        (server) => server.reply(200, {
          'status': {'code': 200, 'message': 'OK'},
          'response': {
            'total_results': 10,
            'page': 1,
            'videos': [
              {
                'video_id': 9901,
                'video_type': 'short',
                'video_title': 'Short Clip',
                'video_thumb': '/data-optim/short/abc/thumb.jpg',
              },
            ],
          },
        }),
      );
      adapter.onGet(
        '$apiBase/pwa/video/info/221783?lang=en&platform=web&limit=25&token=&video_type=long',
        (server) => server.reply(200, {
          'status': {'code': 200, 'message': 'OK'},
          'response': {
            'video_id': 221783,
            'video_type': 'long',
            'video_title': 'JAV Title',
            'cover': '/data-optim/adult-videos/abc/cover/abc.jpg',
            'video_tags': [
              {'id': 15, 'name': 'creampie'},
            ],
            'video_urls': {
              'intro': '/mediaWeb/long/intro/221783.m3u8',
              '240': '/mediaWeb/long/240/221783.m3u8',
              '480': '/mediaWeb/long/480/221783.m3u8',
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
      expect(list.items.single.id, 'long/221783');
      expect(
        list.items.single.coverUrl,
        '$imgBase/data-optim/adult-videos/abc/thumb/abc.jpg',
      );

      final shortBrowse = await rest.search(
        const SearchFilter(query: 'raw:video_type=short', page: 1),
        rawConfig,
      );
      expect(shortBrowse.items.single.id, 'short/9901');

      final detail = await rest.fetchDetail('long/221783', rawConfig);
      expect(detail.content.id, 'long/221783');
      expect(
        detail.content.coverUrl,
        '$imgBase/data-optim/adult-videos/abc/cover/abc.jpg',
      );

      final chapterData = await rest.fetchChapterImages(
        'long/221783',
        rawConfig,
      );
      expect(chapterData, isNotNull);
      expect(chapterData!.videoSources.map((v) => v.label), ['480p', '240p']);
      expect(chapterData.videoSources.map((v) => v.url), [
        '$apiBase/mediaWeb/long/480/221783.m3u8',
        '$apiBase/mediaWeb/long/240/221783.m3u8',
      ]);
      expect(chapterData.videoSources.first.kind, VideoStreamKind.hls);
      expect(chapterData.videoSources.first.referer, 'https://porntasia.app/');
    });

    test('F-ANI boundary: REST native entries carry no extractor tracks', () async {
      // Boundary pin (dynamic-subtitles plan): the generic-REST lane is
      // outside native-subtitle scope — its native entries exist WITHOUT
      // subtitle tracks and no chapter-wide legacy list is produced, so
      // coverage cannot silently regress or be over-claimed.
      final dio = Dio(BaseOptions(baseUrl: apiBase));
      final adapter = DioAdapter(dio: dio, matcher: const UrlRequestMatcher());
      adapter.onGet(
        '$apiBase/pwa/video/info/221783?lang=en&platform=web&limit=25&token=&video_type=long',
        (server) => server.reply(200, {
          'status': {'code': 200, 'message': 'OK'},
          'response': {
            'video_id': 221783,
            'video_type': 'long',
            'video_title': 'Boundary Title',
            'cover': '/data-optim/cover.jpg',
            'video_tags': <dynamic>[],
            'video_urls': {'480': '/mediaWeb/long/480/221783.m3u8'},
          },
        }),
      );

      final chapterData = await buildAdapter(dio)
          .fetchChapterImages('long/221783', rawConfig);
      expect(chapterData, isNotNull);
      expect(chapterData!.videoSources, hasLength(1));
      expect(chapterData.videoSources.single.subtitles, isEmpty);
      expect(chapterData.videoSubtitles, isEmpty);
      expect(chapterData.effectiveVideoSources.single.subtitles, isEmpty);
    });
  });
}
