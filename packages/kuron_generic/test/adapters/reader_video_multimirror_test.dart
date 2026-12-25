import 'package:dio/dio.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

const _baseUrl = 'https://lk21.test';
const _chapterUrl = '$_baseUrl/movie-1/';
const _nativeEmbed = 'https://www.mp4upload.com/embed-movie.html';
const _mirrorEmbed = 'https://voe.sx/e/movie-1';
const _nativeMedia = 'https://a4.mp4upload.com:183/m/movie.mp4';

Map<String, dynamic> _config() => {
  'baseUrl': _baseUrl,
  'scraper': {
    'urlPatterns': {'detail': '/{id}/', 'chapter': '/movie-1/'},
    'selectors': {
      'reader': {
        'container': 'body',
        'images': {'selector': '.entry-content img', 'attribute': 'src'},
        'video': {
          'selector': 'video[src]',
          'attribute': 'src',
          'serverTabs': {'mode': 'formGet'},
          'includeUnresolvedServerPages': true,
          // The voe.sx mirror is a confirmed embed host: a single native
          // source must not silently drop this selectable WebView fallback.
          'embedHosts': ['www.mp4upload.com', 'voe.sx'],
        },
      },
    },
  },
};

void main() {
  group('multi-mirror WebView fallback', () {
    test('confirmed mirror tab survives a single Dart-native source', () async {
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            final url = options.uri.toString();
            if (url == _chapterUrl) {
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data:
                      '<div class="entry-content">'
                      '<ul class="muvipro-player-tabs">'
                      '<li><a href="?player=1">Server 1</a></li>'
                      '<li><a href="?player=2">Mirror VOE</a></li>'
                      '</ul></div>',
                ),
              );
            }
            if (url == '$_chapterUrl?player=1') {
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: '<iframe src="$_nativeEmbed"></iframe>',
                ),
              );
            }
            if (url == '$_chapterUrl?player=2') {
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: '<iframe src="$_mirrorEmbed"></iframe>',
                ),
              );
            }
            if (url == _nativeEmbed) {
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: '<video src="$_nativeMedia"></video>',
                ),
              );
            }
            return handler.resolve(
              Response(requestOptions: options, statusCode: 404),
            );
          },
        ),
      );

      var sniffed = false;
      final chapter = await GenericScraperAdapter(
        dio: dio,
        urlBuilder: const GenericUrlBuilder(baseUrl: _baseUrl),
        parser: GenericHtmlParser(logger: Logger(level: Level.off)),
        logger: Logger(level: Level.off),
        sourceId: 'lk21',
        videoStreamSniffer:
            ({
              required url,
              headers,
              timeoutMs,
              allowedHosts,
              extraAdHosts,
              enforceAllowedHosts,
              sniffQueryStrip,
              sniffTriggerSelectors,
              requiresBypass,
            }) async {
              sniffed = true;
              return const [];
            },
      ).fetchChapterImages('', _config());

      expect(chapter, isNotNull);
      expect(sniffed, isFalse);
      expect(chapter!.videoSources, hasLength(2));
      expect(chapter.videoSources.first.url, _nativeMedia);
      expect(chapter.videoSources.first.kind, VideoStreamKind.progressive);
      final mirror = chapter.videoSources[1];
      expect(mirror.kind, VideoStreamKind.page);
      expect(mirror.url, _mirrorEmbed);
      expect(mirror.serverLabel, 'Mirror VOE');
      expect(mirror.referer, _chapterUrl);
    });
  });
}
