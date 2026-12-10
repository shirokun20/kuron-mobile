import 'package:dio/dio.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

const _baseUrl = 'https://hentaibros.net';
const _chapterUrl = '$_baseUrl/video/123/';
const _mediaUrl = 'https://povblowjob.net/v/abc.mp4';

Map<String, dynamic> _config() => {
  'baseUrl': _baseUrl,
  'scraper': {
    'urlPatterns': {'chapter': '/video/123/'},
    'selectors': {
      'reader': {
        'video': {
          'container': '.responsive-player',
          'selector': 'div.flowplayer[data-item]',
          'attribute': 'data-item',
          'regex': r'"src":"(https?:\\?/\\?/[^"]+?\.mp4)"',
        },
      },
    },
  },
};

void main() {
  group('regex video extraction unescapes JSON slashes', () {
    test('data-item JSON \\/ URLs become playable https URLs', () async {
      // Attribute carries a JSON string with escaped forward slashes, exactly
      // as shipped in the hentaibros flowplayer[data-item] config.
      final html =
          r'''<div class="responsive-player"><div class="flowplayer" data-item='{"src":"https:\/\/povblowjob.net\/v\/abc.mp4"}'></div></div>''';
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            if (options.uri.toString() == _chapterUrl) {
              return handler.resolve(
                Response(requestOptions: options, statusCode: 200, data: html),
              );
            }
            return handler.resolve(
              Response(requestOptions: options, statusCode: 404),
            );
          },
        ),
      );

      final chapter = await GenericScraperAdapter(
        dio: dio,
        urlBuilder: const GenericUrlBuilder(baseUrl: _baseUrl),
        parser: GenericHtmlParser(logger: Logger(level: Level.off)),
        logger: Logger(level: Level.off),
        sourceId: 'hentaibros',
      ).fetchChapterImages('', _config());

      expect(chapter, isNotNull);
      expect(chapter!.videoUrls, [_mediaUrl]);
      expect(chapter.videoSources, hasLength(1));
      expect(chapter.videoSources.single.url, _mediaUrl);
      expect(chapter.videoSources.single.kind, VideoStreamKind.progressive);
    });
  });
}
