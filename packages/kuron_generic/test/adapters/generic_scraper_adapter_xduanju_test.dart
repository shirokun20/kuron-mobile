import 'package:dio/dio.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

const _baseUrl = 'https://xduanju.net';
const _chapterUrl =
    'https://stream.megafile.media/m/Swi3_ykh7gv6w_a5vusmZP/playlist.m3u8';

Map<String, dynamic> _config(List<String> allowedHosts) => {
  'baseUrl': _baseUrl,
  'network': {'allowedHosts': allowedHosts},
  'scraper': {
    'urlPatterns': {'detail': '/drama/{id}', 'chapter': '/{id}'},
    'selectors': {
      'reader': {
        'video': {
          'mode': 'directChapterUrl',
          'referer': 'https://xduanju.net/',
        },
      },
    },
  },
};

GenericScraperAdapter _adapter(Dio dio) => GenericScraperAdapter(
  dio: dio,
  urlBuilder: const GenericUrlBuilder(baseUrl: _baseUrl),
  parser: GenericHtmlParser(logger: Logger(level: Level.off)),
  logger: Logger(level: Level.off),
  sourceId: 'xduanju',
);

void main() {
  group('reader.video.mode=directChapterUrl (XDuanju)', () {
    test('allowed host returns HLS source without any HTTP request', () async {
      final requests = <String>[];
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requests.add(options.uri.toString());
            return handler.resolve(
              Response(requestOptions: options, statusCode: 500),
            );
          },
        ),
      );

      final chapter = await _adapter(dio).fetchChapterImages(
        _chapterUrl,
        _config(['xduanju.net', 'stream.megafile.media']),
      );

      expect(requests, isEmpty);
      expect(chapter, isNotNull);
      expect(chapter!.images, isEmpty);
      expect(chapter.videoSources, hasLength(1));
      final source = chapter.videoSources.single;
      expect(source.url, _chapterUrl);
      expect(source.kind, VideoStreamKind.hls);
      expect(source.mimeType, 'application/x-mpegURL');
      expect(source.referer, 'https://xduanju.net/');
      expect(chapter.videoReferer, 'https://xduanju.net/');
    });

    test(
      'host outside network.allowedHosts is rejected with zero streams',
      () async {
        final requests = <String>[];
        final dio = Dio();
        dio.interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              requests.add(options.uri.toString());
              return handler.resolve(
                Response(requestOptions: options, statusCode: 500),
              );
            },
          ),
        );

        final chapter = await _adapter(dio)
            .fetchChapterImages(_chapterUrl, _config(['xduanju.net']));

        expect(requests, isEmpty);
        expect(chapter, isNotNull);
        expect(chapter!.images, isEmpty);
        expect(chapter.videoSources, isEmpty);
        expect(chapter.videoUrls, isEmpty);
      },
    );
  });
}
