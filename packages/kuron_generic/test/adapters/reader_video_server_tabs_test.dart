import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

const _baseUrl = 'https://anisail.test';
const _chapterUrl = '$_baseUrl/ep-1/';

Map<String, dynamic> _config(Map<String, dynamic> video) => {
  'baseUrl': _baseUrl,
  'scraper': {
    'urlPatterns': {'detail': '/{id}/', 'chapter': '/{id}'},
    'selectors': {
      'detail': {
        'fields': {
          'title': {'selector': 'h1'},
        },
      },
      'reader': {
        'container': '.entry-content',
        'images': {'selector': '.entry-content img', 'attribute': 'src'},
        'video': video,
      },
    },
  },
};

GenericScraperAdapter _adapter(
  Dio dio, {
  required VideoStreamSniffer sniffer,
}) => GenericScraperAdapter(
  dio: dio,
  urlBuilder: const GenericUrlBuilder(baseUrl: _baseUrl),
  parser: GenericHtmlParser(logger: Logger(level: Level.off)),
  logger: Logger(level: Level.off),
  sourceId: 'anisail',
  videoStreamSniffer: sniffer,
);

void main() {
  group('readers/serverTabs Dart-first wiring', () {
    test('base64Options embed is extracted natively and skips webviewSniff', () async {
      final embedUrl = 'https://www.mp4upload.com/embed-abc.html';
      final fragment = base64.encode(
        utf8.encode('<iframe src="$embedUrl"></iframe>'),
      );
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            if (options.uri.toString() == _chapterUrl) {
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data:
                      '<div class="entry-content">'
                      '<select class="mirror"><option data-em="$fragment" selected>MP4Upload</option></select>'
                      '</div>',
                ),
              );
            }
            if (options.uri.toString() == embedUrl) {
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data:
                      '<div class="media-container">'
                      '<video src="https://a4.mp4upload.com:183/x/file.mp4"></video>'
                      '</div>',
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
      final chapter =
          await _adapter(
            dio,
            sniffer: ({required url, headers, timeoutMs, allowedHosts}) async {
              sniffed = true;
              return [
                {'url': 'https://sniffed.example.com/alt.m3u8'},
              ];
            },
          ).fetchChapterImages(
            'ep-1/',
            _config({
              'selector': 'video[src]',
              'attribute': 'src',
              'serverTabs': {
                'base64Options': true,
                'optionSelector': 'select.mirror option[data-em]',
                'attributes': ['data-em'],
              },
            }),
          );

      expect(chapter, isNotNull);
      expect(sniffed, isFalse);
      expect(chapter!.videoSources, hasLength(1));
      expect(chapter.videoSources.single.kind, VideoStreamKind.progressive);
      expect(chapter.videoSources.single.mimeType, 'video/mp4');
      expect(
        chapter.videoSources.single.url,
        'https://a4.mp4upload.com:183/x/file.mp4',
      );
      expect(chapter.videoReferer, embedUrl);
    });

    test('formGet tabs feed Dart extraction without webviewSniff', () async {
      const chapterUrl = 'https://new39.ngefilm.site/omega-2026/';
      const embedUrl = 'https://www.mp4upload.com/embed-omega.html';
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            final url = options.uri.toString();
            if (url == chapterUrl) {
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data:
                      '<div class="entry-content">'
                      '<ul class="muvipro-player-tabs">'
                      '<li><a href="?player=1">Server 1</a></li>'
                      '</ul></div>',
                ),
              );
            }
            if (url == '$chapterUrl?player=1') {
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: '<iframe src="$embedUrl"></iframe>',
                ),
              );
            }
            if (url == embedUrl) {
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data:
                      '<div class="media-container">'
                      '<video src="https://a4.mp4upload.com:183/o/file.mp4"></video>'
                      '</div>',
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
      final adapter = GenericScraperAdapter(
        dio: dio,
        urlBuilder: const GenericUrlBuilder(
          baseUrl: 'https://new39.ngefilm.site',
        ),
        parser: GenericHtmlParser(logger: Logger(level: Level.off)),
        logger: Logger(level: Level.off),
        sourceId: 'ngefilm',
        videoStreamSniffer:
            ({required url, headers, timeoutMs, allowedHosts}) async {
              sniffed = true;
              return [
                {'url': 'https://sniffed.example.com/alt.m3u8'},
              ];
            },
      );
      final config = _config({
        'selector': 'video[src]',
        'attribute': 'src',
        'serverTabs': {'mode': 'formGet'},
      });
      config['baseUrl'] = 'https://new39.ngefilm.site';
      config['scraper']['urlPatterns']['chapter'] = '/omega-2026/';

      final chapter = await adapter.fetchChapterImages('', config);

      expect(chapter, isNotNull);
      expect(sniffed, isFalse);
      expect(chapter!.videoSources, hasLength(1));
      expect(
        chapter.videoSources.single.url,
        'https://a4.mp4upload.com:183/o/file.mp4',
      );
    });
  });
}
