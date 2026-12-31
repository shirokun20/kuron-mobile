import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

VideoStreamSniffer _snifferReturning(
  Map<String, List<Map<String, dynamic>>> byPageUrl,
) {
  return ({
    required url,
    headers,
    timeoutMs,
    allowedHosts,
    extraAdHosts,
    enforceAllowedHosts,
    sniffQueryStrip,
    sniffTriggerSelectors,
    requiresBypass,
  }) async => byPageUrl[url] ?? const [];
}

void main() {
  group('generic reader subtitle attribution', () {
    const baseUrl = 'https://maccms.test';
    const chapterId = 'play/123/1/1.html';
    const chapterUrl = '$baseUrl/$chapterId';

    Map<String, dynamic> maccmsConfig(Map<String, dynamic> video) => {
      'source': 'maccms-test',
      'schemaVersion': '2.0',
      'baseUrl': baseUrl,
      'features': {'reader': true},
      'scraper': {
        'urlPatterns': {'chapter': '/{id}'},
        'selectors': {
          'reader': {'video': video},
        },
      },
    };

    Future<dynamic> fetchMaccms(
      String html,
      Map<String, dynamic> video, {
      required VideoStreamSniffer sniffer,
    }) async {
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              handler.resolve(
                Response(requestOptions: options, statusCode: 200, data: html),
              );
            },
          ),
        );
      addTearDown(() => dio.close());
      final adapter = GenericScraperAdapter(
        dio: dio,
        urlBuilder: const GenericUrlBuilder(baseUrl: baseUrl),
        parser: GenericHtmlParser(logger: Logger(level: Level.off)),
        logger: Logger(level: Level.off),
        sourceId: 'maccms-test',
        videoStreamSniffer: sniffer,
      );
      final chapter = await adapter.fetchChapterImages(
        chapterId,
        maccmsConfig(video),
      );
      expect(chapter, isNotNull);
      return chapter!;
    }

    test(
      'F-SDR: chapter-level sniff lands filtered tracks on its source',
      () async {
        final chapter = await fetchMaccms(
          '<html><body>watch</body></html>',
          {'mode': 'webviewSniff'},
          sniffer: _snifferReturning({
            chapterUrl: [
              {
                'url': 'https://media.test/ep.m3u8',
                'referer': chapterUrl,
                'mimeHint': 'application/vnd.apple.mpegurl',
                'subtitles': [
                  'https://cdn.example/en.vtt',
                  'https://cdn.example/media/sprite.vtt',
                ],
              },
            ],
          }),
        );
        expect(chapter.videoSubtitles, isEmpty);
        expect(chapter.videoUrls, contains('https://media.test/ep.m3u8'));
        final source = chapter.videoSources.singleWhere(
          (s) => s.url == 'https://media.test/ep.m3u8',
        );
        expect(source.subtitles.map((s) => s.url), [
          'https://cdn.example/en.vtt',
        ]);
      },
    );

    test(
      'chapter-level sniff duplicate URL merges tracks, not dropped',
      () async {
        final chapter = await fetchMaccms(
          '<html><body>watch</body></html>',
          {'mode': 'webviewSniff'},
          sniffer: _snifferReturning({
            chapterUrl: [
              {
                'url': 'https://media.test/ep.m3u8',
                'mimeHint': 'application/vnd.apple.mpegurl',
              },
              {
                'url': 'https://media.test/ep.m3u8',
                'mimeHint': 'application/vnd.apple.mpegurl',
                'subtitles': ['https://cdn.example/en.vtt'],
              },
            ],
          }),
        );
        final matches = chapter.videoSources
            .where((s) => s.url == 'https://media.test/ep.m3u8')
            .toList();
        expect(matches, hasLength(1));
        expect(matches.single.subtitles.map((s) => s.url), [
          'https://cdn.example/en.vtt',
        ]);
        expect(chapter.videoSubtitles, isEmpty);
      },
    );

    test('chapter-level sniff merge caps retained tracks at 16', () async {
      final firstSubs = [
        for (var i = 0; i < 15; i++) 'https://cdn.example/s$i.vtt',
      ];
      final secondSubs = [
        for (var i = 15; i < 20; i++) 'https://cdn.example/s$i.vtt',
      ];
      final chapter = await fetchMaccms(
        '<html><body>watch</body></html>',
        {'mode': 'webviewSniff'},
        sniffer: _snifferReturning({
          chapterUrl: [
            {
              'url': 'https://media.test/ep.m3u8',
              'mimeHint': 'application/vnd.apple.mpegurl',
              'subtitles': firstSubs,
            },
            {
              'url': 'https://media.test/ep.m3u8',
              'mimeHint': 'application/vnd.apple.mpegurl',
              'subtitles': secondSubs,
            },
          ],
        }),
      );
      final source = chapter.videoSources.singleWhere(
        (s) => s.url == 'https://media.test/ep.m3u8',
      );
      expect(source.subtitles, hasLength(16));
    });

    test('two-server Dart extractor tracks stay per-source', () async {
      const anisailBase = 'https://anisail.test';
      const anisailChapter = '$anisailBase/ep-1/';
      const embedA = 'https://play.xtwap.top/cepat2.php?url=a';
      const embedB = 'https://play.xtwap.top/cepat2.php?url=b';
      String xtwapHtml(String streamUrl, String trackUrl) =>
          '<script>player.setup({sources:[{"file":"https://hls.xtwap.top/$streamUrl/index.m3u8"}],'
          'tracks:[{"file":"$trackUrl","kind":"captions"}]});</script>';
      final fragA = base64.encode(
        utf8.encode('<iframe src="$embedA"></iframe>'),
      );
      final fragB = base64.encode(
        utf8.encode('<iframe src="$embedB"></iframe>'),
      );
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              final url = options.uri.toString();
              final String data;
              if (url == anisailChapter) {
                data =
                    '<div class="entry-content">'
                    '<select class="mirror">'
                    '<option data-em="$fragA" selected>Server A</option>'
                    '<option data-em="$fragB">Server B</option>'
                    '</select></div>';
              } else if (url == embedA) {
                data = xtwapHtml('a', 'https://cdn.example/en.vtt');
              } else {
                data = xtwapHtml('b', 'https://cdn.example/id.srt');
              }
              return handler.resolve(
                Response(requestOptions: options, statusCode: 200, data: data),
              );
            },
          ),
        );
      addTearDown(() => dio.close());
      final adapter = GenericScraperAdapter(
        dio: dio,
        urlBuilder: const GenericUrlBuilder(baseUrl: anisailBase),
        parser: GenericHtmlParser(logger: Logger(level: Level.off)),
        logger: Logger(level: Level.off),
        sourceId: 'anisail',
      );
      final chapter = await adapter.fetchChapterImages('ep-1/', {
        'baseUrl': anisailBase,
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
              'video': {
                'selector': 'video[src]',
                'attribute': 'src',
                'serverTabs': {
                  'base64Options': true,
                  'optionSelector': 'select.mirror option[data-em]',
                  'attributes': ['data-em'],
                },
              },
            },
          },
        },
      });
      expect(chapter, isNotNull);
      expect(chapter!.videoSubtitles, isEmpty);
      final urls = chapter.videoSources.map((s) => s.url).toSet();
      expect(urls, contains('https://hls.xtwap.top/a/index.m3u8'));
      expect(urls, contains('https://hls.xtwap.top/b/index.m3u8'));
      final a = chapter.videoSources.singleWhere(
        (s) => s.url == 'https://hls.xtwap.top/a/index.m3u8',
      );
      final b = chapter.videoSources.singleWhere(
        (s) => s.url == 'https://hls.xtwap.top/b/index.m3u8',
      );
      expect(a.subtitles.map((t) => t.url), ['https://cdn.example/en.vtt']);
      expect(b.subtitles.map((t) => t.url), ['https://cdn.example/id.srt']);
    });

    test('F-HEN: per-embed sniff tracks stay on their own source', () async {
      const anisailBase = 'https://anisail.test';
      const anisailChapter = '$anisailBase/ep-1/';
      const embedA = 'https://www.mp4upload.com/embed-aaa.html';
      const embedB = 'https://www.mp4upload.com/embed-bbb.html';
      final fragA = base64.encode(
        utf8.encode('<iframe src="$embedA"></iframe>'),
      );
      final fragB = base64.encode(
        utf8.encode('<iframe src="$embedB"></iframe>'),
      );
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              final url = options.uri.toString();
              if (url == anisailChapter) {
                return handler.resolve(
                  Response(
                    requestOptions: options,
                    statusCode: 200,
                    data:
                        '<div class="entry-content">'
                        '<select class="mirror">'
                        '<option data-em="$fragA" selected>Server A</option>'
                        '<option data-em="$fragB">Server B</option>'
                        '</select></div>',
                  ),
                );
              }
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: '<div class="media-container"></div>',
                ),
              );
            },
          ),
        );
      addTearDown(() => dio.close());
      final adapter = GenericScraperAdapter(
        dio: dio,
        urlBuilder: const GenericUrlBuilder(baseUrl: anisailBase),
        parser: GenericHtmlParser(logger: Logger(level: Level.off)),
        logger: Logger(level: Level.off),
        sourceId: 'anisail',
        videoStreamSniffer: _snifferReturning({
          embedA: [
            {
              'url': 'https://cdn.example/a.m3u8',
              'subtitles': [
                'https://cdn.example/en.vtt',
                'https://cdn.example/thumb.vtt',
              ],
            },
          ],
          embedB: [
            {
              'url': 'https://cdn.example/b.m3u8',
              'subtitles': ['https://cdn.example/id.srt'],
            },
          ],
        }),
      );
      final chapter = await adapter.fetchChapterImages('ep-1/', {
        'baseUrl': anisailBase,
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
              'video': {
                'selector': 'video[src]',
                'attribute': 'src',
                'serverTabs': {
                  'base64Options': true,
                  'optionSelector': 'select.mirror option[data-em]',
                  'attributes': ['data-em'],
                },
              },
            },
          },
        },
      });
      expect(chapter, isNotNull);
      expect(chapter!.videoSubtitles, isEmpty);
      final a = chapter.videoSources.singleWhere(
        (s) => s.url == 'https://cdn.example/a.m3u8',
      );
      final b = chapter.videoSources.singleWhere(
        (s) => s.url == 'https://cdn.example/b.m3u8',
      );
      expect(a.subtitles.map((s) => s.url), ['https://cdn.example/en.vtt']);
      expect(b.subtitles.map((s) => s.url), ['https://cdn.example/id.srt']);
    });
  });
}
