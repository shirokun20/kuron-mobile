import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/src/readers/embed_host_extractor.dart';
import 'package:test/test.dart';

String b64(String value) => base64.encode(utf8.encode(value));

String packScript(String payload, List<String> words, int radix) {
  String escape(String s) => s.replaceAll(r'\', r'\\').replaceAll("'", r"\'");
  return r"eval(function(p,a,c,k,e,d){e=function(c){return c.toString(a)};while(c--){if(k[c]){p=p.replace(new RegExp('\\b'+c.toString(a)+'\\b','g'),k[c])}}return p}("
      "'${escape(payload)}',$radix,${words.length},'${escape(words.join('|'))}'.split('|'),0,{}))";
}

void main() {
  group('JavPhase4Extractor / EmbedHostExtractor direct chapter pages', () {
    test('canHandle recognizes the three Phase 4 hosts', () {
      expect(
        EmbedHostExtractor.canHandle('https://javtiful.com/id/video/1/slug'),
        isTrue,
      );
      expect(
        EmbedHostExtractor.canHandle('https://jav.guru/123/slug/'),
        isTrue,
      );
      expect(
        EmbedHostExtractor.canHandle(
          'https://nontonanime.id/one-piece-episode-1',
        ),
        isTrue,
      );
    });

    test('javtiful POSTs watch-config endpoint and reads sources[]', () async {
      const pageUrl = 'https://javtiful.com/id/video/77817/jur-221';
      const endpoint = 'https://javtiful.com/id/watch/playback/77817';
      final html = '''
        <script id="watch-config" type="application/json">
          {"playback":{"endpoint":"/id/watch/playback/77817"}}
        </script>
      ''';
      final dio = Dio();
      Map<String, dynamic>? capturedHeaders;
      String? capturedMethod;
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            capturedMethod = options.method;
            capturedHeaders = Map<String, dynamic>.from(options.headers);
            if (options.uri.toString() == endpoint) {
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: {
                    'success': true,
                    'sources': [
                      {
                        'src': 'https://cdn.jav.si/video/720.mp4',
                        'type': 'video/mp4',
                        'label': '720p',
                        'crossOrigin': 'anonymous',
                      },
                      {
                        'src': 'https://cdn.jav.si/hls/master.m3u8',
                        'type': 'application/x-mpegURL',
                        'label': 'AUTO',
                      },
                      {
                        'src':
                            'https://javtiful.com/id/video/77817_preview.mp4',
                        'type': 'video/mp4',
                        'label': 'preview',
                      },
                    ],
                  },
                ),
              );
            }
            return handler.resolve(
              Response(requestOptions: options, statusCode: 404),
            );
          },
        ),
      );

      final sources = await EmbedHostExtractor.extractFromPage(
        dio: dio,
        pageUrl: pageUrl,
        html: html,
        referer: 'https://javtiful.com/id/main',
      );

      final headers = {
        for (final entry in capturedHeaders!.entries)
          entry.key.toLowerCase(): entry.value,
      };
      expect(capturedMethod, 'POST');
      expect(headers['x-requested-with'], 'XMLHttpRequest');
      expect(headers['accept'], 'application/json');
      expect(headers['referer'], pageUrl);
      expect(sources, hasLength(2));
      expect(sources[0].url, 'https://cdn.jav.si/video/720.mp4');
      expect(sources[0].kind, VideoStreamKind.progressive);
      expect(sources[0].mimeType, 'video/mp4');
      expect(sources[0].qualityHeight, 720);
      expect(sources[1].kind, VideoStreamKind.hls);
      expect(sources[1].mimeType, 'application/x-mpegURL');
      expect(sources.every((s) => s.referer == pageUrl), isTrue);
      expect(
        sources.every((s) => s.headers['Origin'] == 'https://javtiful.com'),
        isTrue,
      );
    });

    test('javtiful POSTs the watch-config ticket to the derived endpoint', () async {
      const pageUrl = 'https://javtiful.com/id/video/116975/abf-408';
      const endpoint = 'https://javtiful.com/video/116975/playback';
      const ticket = '01d2b8b8-abc';
      final html =
          '<script id="watch-config" type="application/json">'
          '{"videoId":116975,"playback":{"ticket":"$ticket"},"videoTitle":"ABF-408"}'
          '</script>';
      final dio = Dio();
      String? capturedMethod;
      String? capturedBody;
      Map<String, dynamic>? capturedHeaders;
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            capturedMethod = options.method;
            capturedBody = options.data?.toString();
            capturedHeaders = Map<String, dynamic>.from(options.headers);
            if (options.uri.toString() == endpoint) {
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: {
                    'success': true,
                    'sources': [
                      {
                        'src': '/playback/token=01c1c8c2',
                        'type': 'video/mp4',
                        'size': 720,
                        'label': '720p',
                        'crossOrigin': 'anonymous',
                      },
                    ],
                    'defaultQuality': 720,
                  },
                ),
              );
            }
            return handler.resolve(
              Response(requestOptions: options, statusCode: 404),
            );
          },
        ),
      );

      final sources = await EmbedHostExtractor.extractFromPage(
        dio: dio,
        pageUrl: pageUrl,
        html: html,
        referer: 'https://javtiful.com/id/main',
      );

      final headers = {
        for (final entry in capturedHeaders!.entries)
          entry.key.toLowerCase(): entry.value,
      };
      expect(capturedMethod, 'POST');
      expect(capturedBody, 'ticket=01d2b8b8-abc');
      expect(headers['x-requested-with'], 'XMLHttpRequest');
      expect(headers['accept'], 'application/json');
      expect(sources, hasLength(1));
      expect(
        sources.single.url,
        'https://javtiful.com/playback/token=01c1c8c2',
      );
      expect(sources.single.kind, VideoStreamKind.progressive);
      expect(sources.single.mimeType, 'video/mp4');
      expect(sources.single.qualityHeight, 720);
      expect(sources.single.headers['Origin'], 'https://javtiful.com');
    });

    test(
      'hstream bootstraps guest cookie + CSRF and resolves /player/api',
      () async {
        const pageUrl = 'https://hstream.moe/hentai/inaka-2/';
        const apiUrl = 'https://hstream.moe/player/api';
        final pageHtml =
            '<input id="e_id" type="hidden" value="2035" />'
            '<input type="hidden" name="_token" value="fd5MPmDmxfd" />';
        final dio = Dio();
        String? capturedBody;
        Map<String, dynamic>? capturedHeaders;
        dio.interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              if (options.uri.toString() == pageUrl) {
                return handler.resolve(
                  Response(
                    requestOptions: options,
                    statusCode: 200,
                    data: pageHtml,
                    headers: Headers.fromMap({
                      'set-cookie': [
                        'XSRF-TOKEN=abc%3D',
                        'hstream_session=guest-session',
                      ],
                    }),
                  ),
                );
              }
              if (options.uri.toString() == apiUrl) {
                capturedBody = options.data?.toString();
                capturedHeaders = Map<String, dynamic>.from(options.headers);
                return handler.resolve(
                  Response(
                    requestOptions: options,
                    statusCode: 200,
                    data: {
                      'stream_url': '2026/Inaka/E02',
                      'stream_domains': [
                        'https://imoto-str.ane-h.xyz',
                        'https://koneko-str.musume-h.xyz',
                      ],
                    },
                  ),
                );
              }
              return handler.resolve(
                Response(requestOptions: options, statusCode: 404),
              );
            },
          ),
        );

        final sources = await EmbedHostExtractor.extractFromPage(
          dio: dio,
          pageUrl: pageUrl,
          html: pageHtml,
          referer: pageUrl,
        );

        final headers = {
          for (final entry in capturedHeaders!.entries)
            entry.key.toLowerCase(): entry.value,
        };
        expect(capturedBody, '{"episode_id":"2035"}');
        expect(headers['x-requested-with'], 'XMLHttpRequest');
        expect(headers['x-xsrf-token'], 'abc=');
        expect(headers['cookie'], contains('hstream_session=guest-session'));
        expect(sources, hasLength(2));
        expect(
          sources.first.url,
          'https://imoto-str.ane-h.xyz/2026/Inaka/E02/x264.720p.mp4',
        );
        expect(sources.first.kind, VideoStreamKind.progressive);
        expect(sources.first.mimeType, 'video/mp4');
        expect(sources.every((s) => s.referer == pageUrl), isTrue);
      },
    );

    test('jav.guru preserves gateway query, parses JS cfg literal, reverses full token, and unpacks master.m3u8', () async {
      const pageUrl = 'https://jav.guru/123/sample/';
      const gatewayUrl = 'https://jav.guru/searcho/?xd=abc123&bg=thumb.jpg';
      final iframeB64 = b64(gatewayUrl);
      final detailHtml =
          '''
        <a class="wp-btn-iframe__shortcode" data-localize="playerCfg">STREAM LU</a>
        <script>var playerCfg = {"iframe_url":"$iframeB64"};</script>
      ''';
      final gatewayHtml = '''
        <script>window.cfg = {
          base: 'https://streamhihi.com/e',
          cid: 'gateway',
          rtype: 's',
          keys: ['a', 'b', 'c']
        };</script>
        <div id="gateway" data-a="abc" data-b="def" data-c="ghi"></div>
      ''';
      const mirrorUrl = 'https://streamhihi.com/e?sr=ihgfedcba';
      final packed = packScript(r'0:[1://2/3]', [
        'sources',
        'https',
        'cdn.streamhihi.com',
        'master.m3u8',
      ], 36);
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            final url = options.uri.toString();
            if (url == gatewayUrl) {
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: gatewayHtml,
                ),
              );
            }
            if (url == mirrorUrl) {
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: '<script>$packed</script>',
                ),
              );
            }
            return handler.resolve(
              Response(requestOptions: options, statusCode: 404),
            );
          },
        ),
      );

      final sources = await EmbedHostExtractor.extractFromPage(
        dio: dio,
        pageUrl: pageUrl,
        html: detailHtml,
        referer: 'https://jav.guru/',
        serverLabelPrefix: 'STREAM LU',
      );

      expect(sources, hasLength(1));
      expect(sources.single.url, 'https://cdn.streamhihi.com/master.m3u8');
      expect(sources.single.kind, VideoStreamKind.hls);
      expect(sources.single.mimeType, 'application/x-mpegURL');
      expect(sources.single.label, 'STREAM LU');
      expect(sources.single.referer, mirrorUrl);
    });

    test('nontonanime.id unwraps double base64 iframe into MP4', () async {
      const episodeUrl = 'https://nontonanime.id/one-piece-episode-1';
      const mediaUrl = 'https://storage.animekita.org/anime/one-piece/1.mp4';
      final inner = b64(mediaUrl);
      final outer = b64('https://yoredesu.blogspot.com/stream?link=$inner');
      final detailHtml =
          '<div id="video-player-container"><iframe src="/stream/v2/$outer"></iframe></div>';
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            if (options.uri.path.contains('/stream/v2/')) {
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: '<html><body>wrapper</body></html>',
                ),
              );
            }
            return handler.resolve(
              Response(requestOptions: options, statusCode: 404),
            );
          },
        ),
      );

      final sources = await EmbedHostExtractor.extractFromPage(
        dio: dio,
        pageUrl: episodeUrl,
        html: detailHtml,
        referer: 'https://nontonanime.id/anime/one-piece',
      );

      expect(sources, hasLength(1));
      expect(sources.single.url, mediaUrl);
      expect(sources.single.kind, VideoStreamKind.progressive);
      expect(sources.single.mimeType, 'video/mp4');
      expect(sources.single.referer, contains('/stream/v2/'));
    });

    test('nontonanime.id unwraps nested /stream/v2/ base64 and ignores /iklan/ ad MP4', () async {
      const episodeUrl = 'https://nontonanime.id/11eyes-episode-1';
      const mediaUrl =
          'https://storage.animekita.org/ngentot/AnimeLovers_11Eyes--01_720p.mp4';
      final inner = b64(mediaUrl);
      final outer = b64('https://nontonanime.id/stream/v2/$inner');
      final detailHtml =
          '<div id="video-player-container"><iframe src="/stream/v2/$outer"></iframe></div>';
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            if (options.uri.path.contains('/stream/v2/')) {
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: '<script>var ad="https://yoredaze.com/storage/iklan/promo.mp4";</script>',
                ),
              );
            }
            return handler.resolve(
              Response(requestOptions: options, statusCode: 404),
            );
          },
        ),
      );

      final sources = await EmbedHostExtractor.extractFromPage(
        dio: dio,
        pageUrl: episodeUrl,
        html: detailHtml,
        referer: 'https://nontonanime.id/anime/11eyes',
      );

      expect(sources, hasLength(1));
      expect(sources.single.url, mediaUrl);
      expect(sources.single.kind, VideoStreamKind.progressive);
      expect(sources.single.mimeType, 'video/mp4');
    });

    test('aihuangdou.com posts episode playback endpoint and forwards CDN auth headers', () async {
      const episodeUrl = 'https://aihuangdou.com/video/34190/2/';
      const pageHtml = '''
        <script id="ninePlayData" type="application/json">
          {"playbackEndpoint":"/api/videos/34190/episodes/__EP__/playback","current":{"n":2}}
        </script>
      ''';
      Map<String, dynamic>? capturedHeaders;
      String? capturedMethod;
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            if (options.uri.toString() ==
                'https://aihuangdou.com/api/videos/34190/episodes/2/playback') {
              capturedMethod = options.method;
              capturedHeaders = Map<String, dynamic>.from(options.headers);
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: {
                    'data': {
                      'cdn': {
                        'authKey': 'x-cdn-auth',
                        'authValue': 'token123',
                        'app': '162',
                      },
                      'streams': {
                        'main': 'https://yd-ymwq-hls.tjyyjk.cn/videos5/abc/abc.m3u8?v=3',
                        'hevc': '',
                      },
                      'src': 'https://yd-ymwq-hls.tjyyjk.cn/videos5/abc/abc.m3u8?v=3',
                    },
                  },
                ),
              );
            }
            return handler.resolve(
              Response(requestOptions: options, statusCode: 404),
            );
          },
        ),
      );

      final sources = await EmbedHostExtractor.extractFromPage(
        dio: dio,
        pageUrl: episodeUrl,
        html: pageHtml,
        referer: episodeUrl,
      );

      expect(capturedMethod, 'POST');
      expect(capturedHeaders?['Referer'], episodeUrl);
      expect(capturedHeaders?['Origin'], 'https://aihuangdou.com');
      expect(sources, hasLength(1));
      expect(
        sources.single.url,
        'https://yd-ymwq-hls.tjyyjk.cn/videos5/abc/abc.m3u8?v=3',
      );
      expect(sources.single.kind, VideoStreamKind.hls);
      expect(sources.single.mimeType, 'application/x-mpegURL');
      expect(sources.single.referer, 'https://aihuangdou.com/');
      expect(sources.single.headers['x-cdn-auth'], 'token123');
      expect(sources.single.headers['x-cdn-app'], '162');
    });
  });
}
