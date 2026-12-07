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

    test('extracts direct MP4 and SRT subtitle from nhplayer.com', () async {
      final dio = Dio();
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

      expect(sources, hasLength(1));
      expect(sources.single.url, 'https://r2.1hanime.com/ep1.mp4');
      expect(sources.single.kind, VideoStreamKind.progressive);
      expect(sources.single.subtitles, hasLength(1));
      expect(
        sources.single.subtitles.single.url,
        'https://cdn.htstreaming.com/english/ep1.srt',
      );
      expect(sources.single.subtitles.single.mimeType, 'application/x-subrip');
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
}
