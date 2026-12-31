import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/src/readers/embed_host_extractor.dart';
import 'package:test/test.dart';

void main() {
  group('EmbedHostExtractor', () {
    test('canHandle recognizes nhplayer, blogger video.g, and dailymotion', () {
      expect(
        EmbedHostExtractor.canHandle('https://nhplayer.com/v/abc/'),
        isTrue,
      );
      expect(
        EmbedHostExtractor.canHandle(
          'https://www.blogger.com/video.g?token=AD6v5d',
        ),
        isTrue,
      );
      expect(
        EmbedHostExtractor.canHandle(
          'https://geo.dailymotion.com/player/xhojl.html?video=x877o0w',
        ),
        isTrue,
      );
      expect(
        EmbedHostExtractor.canHandle('https://streamtape.net/e/vr79woL6Rlc2xK'),
        isTrue,
      );
      expect(
        EmbedHostExtractor.canHandle('https://example.com/watch'),
        isFalse,
      );
    });

    test('directMediaKind tolerates trailing slash after extension', () {
      // Tokenized HentaiMoon link: slash between extension and query.
      expect(
        EmbedHostExtractor.directMediaKind(
          Uri.parse(
            'https://hentai-moon.com/get_file/1/abc/4294.mp4/?v-acctoken=xyz',
          ),
        ),
        VideoStreamKind.progressive,
      );
      expect(
        EmbedHostExtractor.directMediaKind(
          Uri.parse('https://cdn.example.com/master.m3u8/?token=xyz'),
        ),
        VideoStreamKind.hls,
      );
      expect(
        EmbedHostExtractor.directMediaKind(
          Uri.parse('https://cdn.example.com/manifest.mpd/?token=xyz'),
        ),
        VideoStreamKind.dash,
      );
      expect(
        EmbedHostExtractor.directMediaKind(
          Uri.parse('https://cdn.example.com/clip.webm/?token=xyz'),
        ),
        VideoStreamKind.progressive,
      );
      // Bare extensions still classify.
      expect(
        EmbedHostExtractor.directMediaKind(
          Uri.parse('https://cdn.example.com/clip.mp4?token=xyz'),
        ),
        VideoStreamKind.progressive,
      );
      // Embed pages and look-alike suffixes are not direct media.
      expect(
        EmbedHostExtractor.directMediaKind(
          Uri.parse('https://cdn.example.com/4294.mp4.html'),
        ),
        isNull,
      );
      expect(
        EmbedHostExtractor.directMediaKind(
          Uri.parse('https://example.com/watch/4294'),
        ),
        isNull,
      );
    });

    // Regression (Item 315): the decoded `vid` is a bare unsigned
    // r2.1hanime.com/*.mp4 (HTTP 403 without the player signature), so
    // it must never be emitted as a progressive source. Empty keeps
    // the embed unresolved for the caller's WebView sniff/fallback.
    test('nhplayer.com emits no bare unsigned MP4', () async {
      final dio = Dio();
      // Fixture kept so the old extractor (which emitted the bare MP4)
      // fails this test; a plain Dio could pass via a network error.
      // base64("https://r2.1hanime.com/ep1.mp4|1796658933|hash")
      const vidB64 =
          'aHR0cHM6Ly9yMi4xaGFuaW1lLmNvbS9lcDEubXA0fDE3OTY2NTg5MzN8aGFzaA==';
      // base64("https://cdn.htstreaming.com/english/ep1.srt")
      const subB64 =
          'aHR0cHM6Ly9jZG4uaHRzdHJlYW1pbmcuY29tL2VuZ2xpc2gvZXAxLnNydA==';

      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            return handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data:
                    '<iframe src="player.php?vid=$vidB64&s=$subB64&type="></iframe>',
              ),
            );
          },
        ),
      );

      final sources = await EmbedHostExtractor.extract(
        dio: dio,
        embedUrl: 'https://nhplayer.com/v/abc/',
        referer: 'https://anihentai.com/episodes/ep-1/',
      );

      expect(sources, isEmpty);
      expect(
        sources.map((source) => source.url),
        isNot(contains('https://r2.1hanime.com/ep1.mp4')),
      );
      // Still recognizable so adapter sniff/fallback gating applies.
      expect(
        EmbedHostExtractor.canHandle('https://nhplayer.com/v/abc/'),
        isTrue,
      );
    });

    test(
      'extracts MP4 streams from blogger.com/video.g VIDEO_CONFIG',
      () async {
        final dio = Dio();
        dio.interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: '''
                  <script>
                    var VIDEO_CONFIG = {"streams":[
                      {"play_url":"https://redirector.googlevideo.com/videoplayback?itag=22","format_id":22},
                      {"play_url":"https://redirector.googlevideo.com/videoplayback?itag=18","format_id":18}
                    ]};
                  </script>
                ''',
                ),
              );
            },
          ),
        );

        final sources = await EmbedHostExtractor.extract(
          dio: dio,
          embedUrl: 'https://www.blogger.com/video.g?token=AD6v5d',
          referer: 'https://anoboy.gg/',
        );

        expect(sources, hasLength(2));
        expect(sources[0].label, 'Blogger 720p');
        expect(sources[0].kind, VideoStreamKind.progressive);
        expect(sources[1].label, 'Blogger 360p');
      },
    );

    test('extracts HLS manifest from dailymotion metadata API', () async {
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            expect(
              options.uri.toString(),
              'https://www.dailymotion.com/player/metadata/video/x877o0w',
            );
            return handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'qualities': {
                    'auto': [
                      {
                        'type': 'application/x-mpegURL',
                        'url': 'https://www.dailymotion.com/cdn/manifest/video/x877o0w.m3u8',
                      },
                    ],
                  },
                },
              ),
            );
          },
        ),
      );

      final sources = await EmbedHostExtractor.extract(
        dio: dio,
        embedUrl: 'https://geo.dailymotion.com/player/xhojl.html?video=x877o0w',
        referer: 'https://animexin.dev/',
      );

      expect(sources, hasLength(1));
      expect(
        sources.single.url,
        'https://www.dailymotion.com/cdn/manifest/video/x877o0w.m3u8',
      );
      expect(sources.single.kind, VideoStreamKind.hls);
      expect(sources.single.label, 'Dailymotion Auto');
    });

    test(
      'extracts direct progressive MP4 from streamtape robotlink JS',
      () async {
        final dio = Dio();
        dio.interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: '''
                  <div id="robotlink" style="display:none;">/streamtape.net/get_video?id=vr79woL6Rlc2xK&token=fake</div>
                  <script>
                    document.getElementById('robotlink').innerHTML = '//streamtape.n'+ ('xcdet/get_video?id=vr79woL6Rlc2xK&expires=1796718898&ip=1.2.3.4&token=REAL').substring(2).substring(1);
                  </script>
                ''',
                ),
              );
            },
          ),
        );

        final sources = await EmbedHostExtractor.extract(
          dio: dio,
          embedUrl: 'https://streamtape.net/e/vr79woL6Rlc2xK',
          referer: 'https://kotakajaib.me/embed/5x2jcyqBnXgsWpw',
          serverIdPrefix: 'embed-0-streamtape-1080',
          serverLabelPrefix: 'Streamtape 1080p',
        );

        expect(sources, hasLength(1));
        expect(
          sources.single.url,
          'https://streamtape.net/get_video?id=vr79woL6Rlc2xK&expires=1796718898&ip=1.2.3.4&token=REAL&stream=1',
        );
        expect(sources.single.kind, VideoStreamKind.progressive);
        expect(sources.single.mimeType, 'video/mp4');
        expect(sources.single.qualityHeight, 1080);
        expect(sources.single.label, 'Streamtape 1080p');
      },
    );
  });

  group('EmbedHostExtractor Batch A (0-WebView)', () {
    Dio mockHtml(String html) {
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            return handler.resolve(
              Response(requestOptions: options, statusCode: 200, data: html),
            );
          },
        ),
      );
      return dio;
    }

    String packScript(String payload, List<String> words, int radix) {
      String escape(String s) =>
          s.replaceAll(r'\', r'\\').replaceAll("'", r"\'");
      return r"eval(function(p,a,c,k,e,d){e=function(c){return c.toString(a)};while(c--){if(k[c]){p=p.replace(new RegExp('\\b'+c.toString(a)+'\\b','g'),k[c])}}return p}("
          "'${escape(payload)}',$radix,${words.length},'${escape(words.join('|'))}'.split('|'),0,{}))";
    }

    test('canHandle recognizes every Batch A host', () {
      for (final url in [
        'https://play.xtwap.top/cepat2.php?url=abc',
        'https://www.mp4upload.com/embed-abc.html',
        'https://desustream.net/dstream/odcdn/?id=abc',
        'https://filedon.co/embed/abc',
        'https://morencius.com/embed/abc',
        'https://streamhihi.com/e/abc',
      ]) {
        expect(EmbedHostExtractor.canHandle(url), isTrue, reason: url);
      }
      expect(
        EmbedHostExtractor.canHandle('https://example.com/watch'),
        isFalse,
      );
    });

    test(
      'XTwap /cepat2.php extracts escaped hls.xtwap.top index.m3u8',
      () async {
        const html = r'''
        <script>
        var cfg = {"sources":[{"file":"https:\/\/hls.xtwap.top\/ep9\/720\/index.m3u8","label":"720p"}]};
        </script>
      ''';
        final sources = await EmbedHostExtractor.extract(
          dio: mockHtml(html),
          embedUrl: 'https://play.xtwap.top/cepat2.php?url=abc',
          referer: 'https://anime-indo.lol/ep-9/',
          serverIdPrefix: 'xtwap-cepat',
          serverLabelPrefix: 'CEPAT 720p',
        );

        expect(sources, hasLength(1));
        expect(sources.single.url, 'https://hls.xtwap.top/ep9/720/index.m3u8');
        expect(sources.single.kind, VideoStreamKind.hls);
        expect(sources.single.mimeType, 'application/x-mpegURL');
        expect(
          sources.single.referer,
          'https://play.xtwap.top/cepat2.php?url=abc',
        );
        expect(sources.single.label, 'CEPAT 720p');
        expect(sources.single.id, 'xtwap-cepat-0');
      },
    );

    test(
      'XTwap /btube3.php extracts video#mediaplayer source[src] MP4',
      () async {
        const html = '''
        <video id="mediaplayer" controls>
          <source src="https://redirector.googlevideo.com/videoplayback?itag=22&amp;id=abc" type="video/mp4">
        </video>
      ''';
        final sources = await EmbedHostExtractor.extract(
          dio: mockHtml(html),
          embedUrl: 'https://play.xtwap.top/btube3.php?url=abc',
          referer: 'https://anime-indo.lol/ep-9/',
        );

        expect(sources, hasLength(1));
        expect(
          sources.single.url,
          'https://redirector.googlevideo.com/videoplayback?itag=22&id=abc',
        );
        expect(sources.single.kind, VideoStreamKind.progressive);
        expect(sources.single.mimeType, 'video/mp4');
        expect(sources.single.label, 'XTwap B-TUBE');
      },
    );

    test('MP4Upload extracts video[src] inside media-container', () async {
      const html = '''
        <div class="media-container">
          <video src="https://a4.mp4upload.com:183/xyz/file.mp4" controls></video>
        </div>
      ''';
      final sources = await EmbedHostExtractor.extract(
        dio: mockHtml(html),
        embedUrl: 'https://www.mp4upload.com/embed-abc.html',
        referer: 'https://anisail.com/ep-239/',
      );

      expect(sources, hasLength(1));
      expect(sources.single.url, 'https://a4.mp4upload.com:183/xyz/file.mp4');
      expect(sources.single.kind, VideoStreamKind.progressive);
      expect(sources.single.mimeType, 'video/mp4');
      expect(
        sources.single.referer,
        'https://www.mp4upload.com/embed-abc.html',
      );
    });

    test('ODCDN extracts const videoURL literal as explicit MP4', () async {
      const html = r'''
        <script>
          const videoURL = 'https://cdn.odcloud.net/abc/video.mp4';
        </script>
      ''';
      final sources = await EmbedHostExtractor.extract(
        dio: mockHtml(html),
        embedUrl: 'https://desustream.net/dstream/odcdn/?id=abc',
        referer: 'https://otakudesu.blog/episode/abc/',
      );

      expect(sources, hasLength(1));
      expect(sources.single.url, 'https://cdn.odcloud.net/abc/video.mp4');
      expect(sources.single.kind, VideoStreamKind.progressive);
      expect(sources.single.mimeType, 'video/mp4');
    });

    test(
      'Filedon reads props.url + files.mime_type from Inertia data-page',
      () async {
        final inertia = jsonEncode({
          'component': 'Embed/Show',
          'props': {
            'url': 'https://r2.filedon.co/files/abc.mp4?sig=xyz',
            'files': {'mime_type': 'video/mp4'},
          },
        });
        final escaped = inertia
            .replaceAll('&', '&amp;')
            .replaceAll('"', '&quot;')
            .replaceAll('<', '&lt;')
            .replaceAll('>', '&gt;');
        final html = '<div id="app" data-page="$escaped"></div>';

        final sources = await EmbedHostExtractor.extract(
          dio: mockHtml(html),
          embedUrl: 'https://filedon.co/embed/abc',
          referer: 'https://otakudesu.blog/episode/abc/',
        );

        expect(sources, hasLength(1));
        expect(
          sources.single.url,
          'https://r2.filedon.co/files/abc.mp4?sig=xyz',
        );
        expect(sources.single.kind, VideoStreamKind.progressive);
        expect(sources.single.mimeType, 'video/mp4');
        expect(sources.single.referer, 'https://filedon.co/embed/abc');
      },
    );

    test('Filedon prefers props.media.hls_url as explicit HLS', () async {
      final inertia = jsonEncode({
        'component': 'Embed/Show',
        'props': {
          'media': {'hls_url': 'https://hls.filedon.co/embed/abc/master.m3u8'},
        },
      });
      final escaped = inertia.replaceAll('"', '&quot;');
      final html = '<div id="app" data-page="$escaped"></div>';

      final sources = await EmbedHostExtractor.extract(
        dio: mockHtml(html),
        embedUrl: 'https://filedon.co/embed/abc',
        referer: 'https://otakudesu.blog/episode/abc/',
      );

      expect(sources, hasLength(1));
      expect(
        sources.single.url,
        'https://hls.filedon.co/embed/abc/master.m3u8',
      );
      expect(sources.single.kind, VideoStreamKind.hls);
      expect(sources.single.mimeType, 'application/x-mpegURL');
    });

    test('Morencius and Streamhihi statically unpack master.m3u8', () async {
      final morencius = packScript(r'0:[1://2/3/4]', [
        'sources',
        'https',
        'cdn.morencius.com',
        'ep9',
        'master.m3u8',
      ], 36);
      final morenciusSources = await EmbedHostExtractor.extract(
        dio: mockHtml('<script>$morencius</script>'),
        embedUrl: 'https://morencius.com/embed/abc',
        referer: 'https://lk21layarkaca21.cam/once-more-2026/',
      );
      expect(morenciusSources, hasLength(1));
      expect(
        morenciusSources.single.url,
        'https://cdn.morencius.com/ep9/master.m3u8',
      );
      expect(morenciusSources.single.kind, VideoStreamKind.hls);
      expect(morenciusSources.single.mimeType, 'application/x-mpegURL');
      expect(
        morenciusSources.single.referer,
        'https://morencius.com/embed/abc',
      );

      final streamhihi = packScript(r'0:[1://2/3/4]', [
        'sources',
        'https',
        'streamhihi.com',
        'e',
        'master.m3u8',
      ], 36);
      final streamhihiSources = await EmbedHostExtractor.extract(
        dio: mockHtml('<script>$streamhihi</script>'),
        embedUrl: 'https://streamhihi.com/e/abc',
        referer: 'https://jav.guru/123/sample/',
      );
      expect(streamhihiSources, hasLength(1));
      expect(
        streamhihiSources.single.url,
        'https://streamhihi.com/e/master.m3u8',
      );
      expect(streamhihiSources.single.kind, VideoStreamKind.hls);
    });

    test(
      'Morencius relative /stream master.m3u8 resolves with Origin header',
      () async {
        const html = r'''
<script>
var player = {"sources":[{"file":"/stream/abc123/master.m3u8?token=xyz","label":"HD"}]};
</script>
''';
        final sources = await EmbedHostExtractor.extract(
          dio: mockHtml(html),
          embedUrl: 'https://morencius.com/embed/abc',
          referer: 'https://lk21layarkaca21.cam/once-more-2026/',
        );
        expect(sources, hasLength(1));
        expect(
          sources.single.url,
          'https://morencius.com/stream/abc123/master.m3u8?token=xyz',
        );
        expect(sources.single.kind, VideoStreamKind.hls);
        expect(sources.single.referer, 'https://morencius.com/embed/abc');
        expect(sources.single.headers['Origin'], 'https://morencius.com');
      },
    );

    test('LK21 streamrevlino absolute master.txt and index-v1-a1.txt classify as HLS', () async {
      const html = r'''
<script>
var player = {file: "https://cdn.rev.example/links.hls3/master.txt?token=xyz"};
var alt = "https://cdn.rev.example/vid/index-v1-a1.txt";
var sub = "https://cdn.rev.example/subs/id.srt";
</script>
''';
      final sources = await EmbedHostExtractor.extract(
        dio: mockHtml(html),
        embedUrl: 'https://morencius.com/embed/lk21',
        referer: 'https://lk21layarkaca21.cam/once-more-2026/',
      );
      final urls = [for (final s in sources) s.url];
      expect(
        urls,
        contains('https://cdn.rev.example/links.hls3/master.txt?token=xyz'),
      );
      expect(urls, contains('https://cdn.rev.example/vid/index-v1-a1.txt'));
      // A bare `.txt` subtitle must never classify as HLS.
      expect(urls, isNot(contains('https://cdn.rev.example/subs/id.srt')));
      for (final s in sources) {
        expect(s.kind, VideoStreamKind.hls);
      }
    });

    test(
      'LK21 relative /stream master.txt resolves with Origin header',
      () async {
        const html = r'''
<script>
var player = {"sources":[{"file":"/stream/abc123/master.txt?token=xyz","label":"HD"}]};
</script>
''';
        final sources = await EmbedHostExtractor.extract(
          dio: mockHtml(html),
          embedUrl: 'https://morencius.com/embed/abc',
          referer: 'https://lk21layarkaca21.cam/once-more-2026/',
        );
        expect(sources, hasLength(1));
        expect(
          sources.single.url,
          'https://morencius.com/stream/abc123/master.txt?token=xyz',
        );
        expect(sources.single.kind, VideoStreamKind.hls);
        expect(sources.single.headers['Origin'], 'https://morencius.com');
      },
    );

    test(
      'Hentaimo and Aidorama embeds extract HLS sources from var config',
      () async {
        const html = '''
<script>
var config = {"id":7577,"sources":[{"label":"Auto","src":"//s5.hentaimo.com/video_server/video.php?oid=abc&token=xyz","type":"application/x-mpegURL"}],"subtitles":[]};
</script>
''';
        final eroSources = await EmbedHostExtractor.extract(
          dio: mockHtml(html),
          embedUrl: 'https://s2.hentaimo.com/embed.php?id=7577',
          referer: 'https://erodrama.com/',
        );
        expect(eroSources, hasLength(1));
        expect(
          eroSources.single.url,
          'https://s5.hentaimo.com/video_server/video.php?oid=abc&token=xyz',
        );
        expect(eroSources.single.kind, VideoStreamKind.hls);
        expect(eroSources.single.mimeType, 'application/x-mpegURL');
        expect(
          eroSources.single.referer,
          'https://s2.hentaimo.com/embed.php?id=7577',
        );

        expect(
          EmbedHostExtractor.canHandle(
            'https://v.aidorama.org/embed.php?id=8500',
          ),
          isTrue,
        );
      },
    );
  });

  group('EmbedHostExtractor audit wrappers (2026-12-20)', () {
    Dio mockAny(String html) {
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            return handler.resolve(
              Response(requestOptions: options, statusCode: 200, data: html),
            );
          },
        ),
      );
      return dio;
    }

    test(
      'canHandle recognizes hls.php, HentaiTube and HentaiMama wrappers',
      () {
        expect(
          EmbedHostExtractor.canHandle(
            'https://play.xtwap.top/hls.php?link=abc%3D',
          ),
          isTrue,
        );
        expect(
          EmbedHostExtractor.canHandle(
            'https://www.hentaitube.online/new_player/?id=abc',
          ),
          isTrue,
        );
        expect(
          EmbedHostExtractor.canHandle(
            'https://hentaimama.io/?dt_embed=r2-mp4&p=abc&ep=385',
          ),
          isTrue,
        );
        expect(
          EmbedHostExtractor.canHandle('https://putarin.biz/e/abc123'),
          isTrue,
        );
        // Narrow matching: other dt_embed flavours / paths stay unhandled.
        expect(
          EmbedHostExtractor.canHandle(
            'https://hentaimama.io/?dt_embed=hls&p=abc&ep=385',
          ),
          isFalse,
        );
        expect(
          EmbedHostExtractor.canHandle('https://hentaimama.io/episodes/ep-1/'),
          isFalse,
        );
        expect(
          EmbedHostExtractor.canHandle(
            'https://www.hentaitube.online/hentai-list/',
          ),
          isFalse,
        );
      },
    );

    test(
      'XTwap /hls.php extracts JW index.m3u8 as typed HLS with Origin header',
      () async {
        // Live AnimeIndo shape (2026-12-20): JW setup sources[0] is the
        // hls.xtwap.top index.m3u8 with label AUTO; captions track is empty.
        const html = '''
        <script>
          var player = jwplayer("apicodes-player");
          player.setup({sources:[{"file":"https://hls.xtwap.top/video/data/abc123/def456/index.m3u8","type":"application/vnd.apple.mpegurl","label":"AUTO"}],tracks:[{file:"",label:"English",kind:"captions"}]});
        </script>
      ''';
        final sources = await EmbedHostExtractor.extract(
          dio: mockAny(html),
          embedUrl: 'https://play.xtwap.top/hls.php?link=abc%3D',
          referer: 'https://anime-indo.lol/boku-no-hero-episode-01/',
        );

        expect(sources, hasLength(1));
        expect(
          sources.single.url,
          'https://hls.xtwap.top/video/data/abc123/def456/index.m3u8',
        );
        expect(sources.single.kind, VideoStreamKind.hls);
        expect(sources.single.mimeType, 'application/x-mpegURL');
        expect(sources.single.label, 'XTwap HLS');
        expect(sources.single.id, 'xtwap-0');
        expect(
          sources.single.referer,
          'https://play.xtwap.top/hls.php?link=abc%3D',
        );
        expect(sources.single.headers['Origin'], 'https://play.xtwap.top');
      },
    );

    test('HentaiTube /new_player/ resolves nested Blogger video.g in one hop', () async {
      const wrapperUrl = 'https://www.hentaitube.online/new_player/?id=abc123';
      const bloggerUrl = 'https://www.blogger.com/video.g?token=AD6v5dywiQJeA';
      final requests = <RequestOptions>[];
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requests.add(options);
            final url = options.uri.toString();
            if (url.startsWith('https://www.hentaitube.online/new_player/')) {
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data:
                      '<div class="main"><iframe src="$bloggerUrl" width="100%" height="100%"></iframe></div>',
                ),
              );
            }
            if (url.startsWith('https://www.blogger.com/video.g')) {
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: '''
                    <script>
                      var VIDEO_CONFIG = {"streams":[
                        {"play_url":"https://redirector.googlevideo.com/videoplayback?itag=22","format_id":22},
                        {"play_url":"https://redirector.googlevideo.com/videoplayback?itag=18","format_id":18}
                      ]};
                    </script>
                  ''',
                ),
              );
            }
            return handler.resolve(
              Response(requestOptions: options, statusCode: 404, data: ''),
            );
          },
        ),
      );

      final sources = await EmbedHostExtractor.extract(
        dio: dio,
        embedUrl: wrapperUrl,
        referer: 'https://www.hentaitube.online/episodes/ochiru-episode-1/',
      );

      expect(sources, hasLength(2));
      expect(sources[0].label, 'Blogger 720p');
      expect(sources[0].kind, VideoStreamKind.progressive);
      expect(sources[1].label, 'Blogger 360p');
      // Exactly one wrapper hop, then the Blogger page; the Blogger
      // request carries the wrapper as its frame Referer and the wrapper
      // request is the bounded one.
      expect(requests, hasLength(2));
      expect(
        requests[0].headers['Referer'],
        'https://www.hentaitube.online/episodes/ochiru-episode-1/',
      );
      expect(requests[0].sendTimeout, const Duration(seconds: 15));
      expect(requests[0].receiveTimeout, const Duration(seconds: 15));
      expect(requests[1].uri.toString(), bloggerUrl);
      expect(requests[1].headers['Referer'], wrapperUrl);
    });

    test(
      'HentaiTube wrapper pointing at itself is not recursed (bounded loop)',
      () async {
        final requests = <RequestOptions>[];
        final dio = Dio();
        dio.interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              requests.add(options);
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: '<iframe src="https://www.hentaitube.online/new_player/?id=again"></iframe>',
                ),
              );
            },
          ),
        );

        final sources = await EmbedHostExtractor.extract(
          dio: dio,
          embedUrl: 'https://www.hentaitube.online/new_player/?id=abc123',
          referer: 'https://www.hentaitube.online/episodes/ep-1/',
        );

        expect(sources, isEmpty);
        expect(requests, hasLength(1));
      },
    );

    test(
      'HentaiTube oversized wrapper payload is rejected by size guard',
      () async {
        final html = 'x' * (2 * 1024 * 1024 + 1);
        final sources = await EmbedHostExtractor.extract(
          dio: mockAny(html),
          embedUrl: 'https://www.hentaitube.online/new_player/?id=abc123',
          referer: 'https://www.hentaitube.online/episodes/ep-1/',
        );
        expect(sources, isEmpty);
      },
    );

    test(
      'HentaiMama dt_embed=r2-mp4 extracts gdvid.info JW MP4 sources',
      () async {
        const embedUrl =
            'https://hentaimama.io/?dt_embed=r2-mp4&p=b3V0cHV0&ep=385';
        final seen = <RequestOptions>[];
        // Live wrapper shape (2026-12-20): JW sources with escaped slashes,
        // a .vtt thumbnail track and a poster image that must not leak in.
        const html = r'''
        <script>
          var jwp = jwplayer('playercizEiGhEYxCW').setup({sources: [{"file":"https:\/\/gdvid.info\/hls\/output\/No\/15-bishoujo-hyouryuuki\/1\/mp4\/1080p\/15-bishoujo-hyouryuuki-1-1080p.mp4","label":"1080p","type":"mp4","default":true},{"file":"https:\/\/gdvid.info\/hls\/output\/No\/15-bishoujo-hyouryuuki\/1\/mp4\/720p\/15-bishoujo-hyouryuuki-1-720p.mp4","label":"720p","type":"mp4","default":false},{"file":"https:\/\/gdvid.info\/hls\/output\/No\/15-bishoujo-hyouryuuki\/1\/mp4\/480p\/15-bishoujo-hyouryuuki-1-480p.mp4","label":"480p","type":"mp4","default":false}],tracks: [{file: "https:\/\/gdvid.info\/hls\/output\/No\/15-bishoujo-hyouryuuki\/1\/images\/thumbnail\/thumbnail.vtt",kind: "thumbnails"}],image: "https:\/\/hentaimama.io\/poster.webp"});
        </script>
      ''';
        final dio = Dio();
        dio.interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              seen.add(options);
              return handler.resolve(
                Response(requestOptions: options, statusCode: 200, data: html),
              );
            },
          ),
        );

        final sources = await EmbedHostExtractor.extract(
          dio: dio,
          embedUrl: embedUrl,
          referer: 'https://hentaimama.io/episodes/15-bishoujo-episode-1/',
        );

        expect(
          seen.single.headers['Referer'],
          'https://hentaimama.io/episodes/15-bishoujo-episode-1/',
        );
        expect(seen.single.sendTimeout, const Duration(seconds: 15));
        expect(seen.single.receiveTimeout, const Duration(seconds: 15));
        expect(sources, hasLength(3));
        expect(
          sources[0].url,
          'https://gdvid.info/hls/output/No/15-bishoujo-hyouryuuki/1/mp4/1080p/15-bishoujo-hyouryuuki-1-1080p.mp4',
        );
        expect(sources[0].kind, VideoStreamKind.progressive);
        expect(sources[0].mimeType, 'video/mp4');
        expect(sources[0].label, 'HentaiMama 1080p');
        expect(sources[0].qualityHeight, 1080);
        expect(sources[0].referer, embedUrl);
        expect(sources[1].label, 'HentaiMama 720p');
        expect(sources[1].qualityHeight, 720);
        expect(sources[2].label, 'HentaiMama 480p');
        expect(sources[2].qualityHeight, 480);
        expect(sources.map((s) => s.id), [
          'hentaimama-0',
          'hentaimama-1',
          'hentaimama-2',
        ]);
      },
    );

    test('HentaiMama dt_embed falls back to rendered video[src] MP4', () async {
      const html =
          '<video src="https://gdvid.info/hls/output/No/ep/1/mp4/720p/ep-1-720p.mp4" controls></video>';
      final sources = await EmbedHostExtractor.extract(
        dio: mockAny(html),
        embedUrl: 'https://hentaimama.io/?dt_embed=r2-mp4&p=abc&ep=385',
        referer: 'https://hentaimama.io/episodes/ep-1/',
      );

      expect(sources, hasLength(1));
      expect(
        sources.single.url,
        'https://gdvid.info/hls/output/No/ep/1/mp4/720p/ep-1-720p.mp4',
      );
      expect(sources.single.kind, VideoStreamKind.progressive);
      expect(sources.single.mimeType, 'video/mp4');
      expect(
        sources.single.referer,
        'https://hentaimama.io/?dt_embed=r2-mp4&p=abc&ep=385',
      );
    });
  });

  group('EmbedHostExtractor subtitle tracks (JW + track tags)', () {
    Dio mockAny(String html) {
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            return handler.resolve(
              Response(requestOptions: options, statusCode: 200, data: html),
            );
          },
        ),
      );
      return dio;
    }

    test(
      'F-MOV: xtwap JW tracks[] attach filtered to the HLS source',
      () async {
        const html = '''
<script>
player.setup({sources:[{"file":"https://hls.xtwap.top/ep9/index.m3u8"}],tracks:[{"file":"https://cdn.example/subs/en.vtt","label":"English","kind":"captions","language":"en"},{"file":"https://cdn.example/subs/sprite.vtt","label":"Sprite","kind":"captions"},{"file":"","label":"Empty","kind":"captions"}]});
</script>
''';
        final sources = await EmbedHostExtractor.extract(
          dio: mockAny(html),
          embedUrl: 'https://play.xtwap.top/cepat2.php?url=abc',
          referer: 'https://anime-indo.lol/ep-9/',
        );
        expect(sources, hasLength(1));
        expect(sources.single.url, 'https://hls.xtwap.top/ep9/index.m3u8');
        expect(sources.single.subtitles, hasLength(1));
        expect(
          sources.single.subtitles.single.url,
          'https://cdn.example/subs/en.vtt',
        );
        expect(sources.single.subtitles.single.label, 'English');
        expect(sources.single.subtitles.single.language, 'en');
        expect(sources.single.subtitles.single.mimeType, 'text/vtt');
      },
    );

    test('track tags: subtitles+captions accepted, metadata rejected', () {
      final tracks = EmbedHostExtractor.subtitleTracksFromHtml(
        '<video><track kind="subtitles" src="subs/en.vtt" srclang="en" label="English">'
        '<track kind="captions" src="/caps/id.srt" srclang="id">'
        '<track kind="metadata" src="meta.vtt">'
        '<track kind="subtitles" src="https://cdn.example/sprite.vtt"></video>',
        Uri.parse('https://play.example/watch/ep1.html'),
      );
      expect(tracks.map((t) => t.url), [
        'https://play.example/watch/subs/en.vtt',
        'https://play.example/caps/id.srt',
      ]);
      expect(tracks.first.language, 'en');
      expect(tracks.first.label, 'English');
      expect(tracks.last.mimeType, 'application/x-subrip');
    });

    test('malformed JW tracks JSON falls back without throwing', () {
      final tracks = EmbedHostExtractor.subtitleTracksFromHtml(
        'tracks:[{file:"https://cdn.example/a.vtt",label:"A"},broken]',
        Uri.parse('https://play.example/'),
      );
      expect(tracks.map((t) => t.url), ['https://cdn.example/a.vtt']);
      expect(
        EmbedHostExtractor.subtitleTracksFromHtml(
          'not html at all {{{',
          Uri.parse('https://play.example/'),
        ),
        isEmpty,
      );
    });

    test('candidates capped at 16 and html scan capped at 512 KiB', () {
      final many = StringBuffer('tracks:[');
      for (var i = 0; i < 40; i++) {
        if (i > 0) many.write(',');
        many.write('{"file":"https://cdn.example/s$i.vtt"}');
      }
      many.write(']');
      final tracks = EmbedHostExtractor.subtitleTracksFromHtml(
        many.toString(),
        Uri.parse('https://play.example/'),
      );
      expect(tracks, hasLength(16));

      final tail =
          '${'x' * (512 * 1024)}<track kind="subtitles" src="https://cdn.example/late.vtt">';
      expect(
        EmbedHostExtractor.subtitleTracksFromHtml(
          tail,
          Uri.parse('https://play.example/'),
        ),
        isEmpty,
      );
    });

    test('byte cap: multibyte prefix pushes the track past 512 KiB', () {
      // 200k chars * 3 UTF-8 bytes = 600_000 bytes > 512 KiB cap, even
      // though the char count is well under 512 KiB.
      final html =
          '${'€' * 200000}'
          '<track kind="subtitles" src="https://cdn.example/late.vtt">';
      expect(
        EmbedHostExtractor.subtitleTracksFromHtml(
          html,
          Uri.parse('https://play.example/'),
        ),
        isEmpty,
      );
    });

    test('malformed candidate never aborts later valid tracks', () {
      final tracks = EmbedHostExtractor.subtitleTracksFromHtml(
        '<track kind="subtitles" src="https://cdn.example/%zz.vtt">'
        '<track kind="subtitles" src="https://cdn.example/ok.vtt">',
        Uri.parse('https://play.example/'),
      );
      expect(tracks.map((t) => t.url), ['https://cdn.example/ok.vtt']);
    });

    test('JW kinds: chapters/metadata dropped, captions kept', () {
      final tracks = EmbedHostExtractor.subtitleTracksFromHtml(
        'tracks:[{"file":"https://cdn.example/ch.vtt","kind":"chapters"},'
        '{"file":"https://cdn.example/md.vtt","kind":"metadata"},'
        '{"file":"https://cdn.example/en.vtt","kind":"captions"}]',
        Uri.parse('https://play.example/'),
      );
      expect(tracks.map((t) => t.url), ['https://cdn.example/en.vtt']);
    });

    test('filtered JW candidates do not consume retention slots', () {
      final buffer = StringBuffer('tracks:[');
      for (var i = 0; i < 20; i++) {
        if (i > 0) buffer.write(',');
        buffer.write(
          '{"file":"https://cdn.example/sprite_$i.vtt","kind":"captions"}',
        );
      }
      buffer.write(
        ',{"file":"https://cdn.example/en.vtt","kind":"captions"}'
        ',{"file":"https://cdn.example/bad.vtt","kind":"metadata"}'
        ',{"file":"https://cdn.example/id.srt","kind":"subtitles"}]',
      );
      final tracks = EmbedHostExtractor.subtitleTracksFromHtml(
        buffer.toString(),
        Uri.parse('https://play.example/'),
      );
      expect(tracks.map((t) => t.url), [
        'https://cdn.example/en.vtt',
        'https://cdn.example/id.srt',
      ]);
    });

    test('empty first tracks array does not consume a later valid one', () {
      final tracks = EmbedHostExtractor.subtitleTracksFromHtml(
        'a:{tracks:[]} b:{tracks:[{"file":"https://cdn.example/en.vtt","label":"English"}]}',
        Uri.parse('https://play.example/'),
      );
      expect(tracks.map((t) => t.url), ['https://cdn.example/en.vtt']);
    });
  });
}
