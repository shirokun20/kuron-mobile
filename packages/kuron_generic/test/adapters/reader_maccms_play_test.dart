import 'package:dio/dio.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

// Item 333 (live Orca audit): MacCMS `/play/{id}.html` routes 404 for a
// bare vod-only id (`/play/618300.html` = 404, `/play/618300/1/1.html` =
// 200) across yeshex + aicuncao/ailieyan/aimiqin/airugutv/aiyemu, and one
// yeshex `/play/{vod}/{sid}/{ep}.html` route serves video (m3u8), comic
// (.webp) and photo (.jpg) discriminated only by `player_aaaa` + url
// extension. These tests pin the app-side canonicalization (request URL
// only — saved favorite/watch-progress keys are never rewritten) and the
// image-vs-video branch.

const _baseUrl = 'https://maccms.test';
const _assignmentConfig = {'variable': 'player_aaaa', 'urlField': 'url'};

Map<String, dynamic> _config({
  String chapter = '/play/{id}.html',
  String? chapters,
  required Map<String, dynamic> video,
}) => {
  'source': 'maccms-test',
  'schemaVersion': '2.0',
  'baseUrl': _baseUrl,
  'features': {'reader': true},
  'scraper': {
    'urlPatterns': {'chapter': chapter, 'chapters': ?chapters},
    'selectors': {
      'reader': {'video': video},
    },
  },
};

Future<List<Map<String, dynamic>>> _emptySniffer({
  required String url,
  Map<String, String>? headers,
  int? timeoutMs,
  List<String>? allowedHosts,
  List<String>? extraAdHosts,
  List<String>? enforceAllowedHosts,
  Map<String, dynamic>? sniffQueryStrip,
  List<String>? sniffTriggerSelectors,
  bool? requiresBypass,
}) async => const [];

Future<(ChapterData, List<String>)> _fetch(
  String chapterId,
  String html,
  Map<String, dynamic> config, {
  VideoStreamSniffer? sniffer,
}) async {
  final requested = <String>[];
  final dio = Dio()
    ..interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          requested.add(options.uri.toString());
          handler.resolve(
            Response(requestOptions: options, statusCode: 200, data: html),
          );
        },
      ),
    );
  addTearDown(() => dio.close());
  final adapter = GenericScraperAdapter(
    dio: dio,
    urlBuilder: const GenericUrlBuilder(baseUrl: _baseUrl),
    parser: GenericHtmlParser(logger: Logger(level: Level.off)),
    logger: Logger(level: Level.off),
    sourceId: 'maccms-test',
    videoStreamSniffer: sniffer,
  );
  final chapter = await adapter.fetchChapterImages(chapterId, config);
  expect(chapter, isNotNull);
  return (chapter!, requested);
}

const _videoMap = {
  'mode': 'directExtract',
  'jsonAssignment': _assignmentConfig,
  'fallbackToPage': true,
};

String _assignment(String payload) =>
    '<script>var player_aaaa = $payload;</script>';

void main() {
  group('bare vod id canonicalization (/play/{id}.html)', () {
    test('numeric bare id canonicalizes to /1/1 even with chapters pattern present (yeshex)', () async {
      final (_, requested) = await _fetch(
        '618300',
        _assignment(
          '{"encrypt":0,"from":"yeshevideo","url":"https://vods3.test/a/play.m3u8"}',
        ),
        _config(chapters: '/play/{id}/1/1.html', video: _videoMap),
      );
      expect(requested, ['$_baseUrl/play/618300/1/1.html']);
    });

    test(
      'obfuscated bare id gets /1/1 suffix without chapters pattern (siblings)',
      () async {
        final (_, requested) = await _fetch(
          'AbC123xYz',
          _assignment(
            '{"encrypt":0,"from":"yeshevideo","url":"https://vods3.test/a/play.m3u8"}',
          ),
          _config(video: _videoMap),
        );
        expect(requested, ['$_baseUrl/play/AbC123xYz/1/1.html']);
      },
    );

    test('bare id carrying .html suffix does not double-suffix', () async {
      final (_, requested) = await _fetch(
        '618300.html',
        _assignment('{"encrypt":0,"url":"https://vods3.test/a/play.m3u8"}'),
        _config(video: _videoMap),
      );
      expect(requested, ['$_baseUrl/play/618300/1/1.html']);
    });

    test(
      'composite chapter id passes through unchanged (saved key intact)',
      () async {
        final (_, requested) = await _fetch(
          '618300/1/2',
          _assignment('{"encrypt":0,"url":"https://vods3.test/a/play.m3u8"}'),
          _config(chapters: '/play/{id}/1/1.html', video: _videoMap),
        );
        expect(requested, ['$_baseUrl/play/618300/1/2.html']);
      },
    );

    test(
      'play template without jsonAssignment evidence is NOT rewritten',
      () async {
        final (_, requested) = await _fetch(
          '618300',
          '<html></html>',
          _config(video: {'mode': 'directExtract', 'fallbackToPage': true}),
        );
        expect(requested, ['$_baseUrl/play/618300.html']);
      },
    );

    test('non-play chapter template is untouched for bare ids', () async {
      final (_, requested) = await _fetch(
        'some-slug',
        '<html></html>',
        _config(chapter: '/{id}', video: const {}),
      );
      expect(requested, ['$_baseUrl/some-slug']);
    });
  });

  group('player_aaaa image-vs-video branch', () {
    test(
      'comic .webp payload (coms3) branches to image reader, no video',
      () async {
        const page1 = 'https://coms3.test/manga/13204/1/1.webp';
        const page2 = 'https://coms3.test/manga/13204/1/2.webp';
        final (chapter, _) = await _fetch(
          '13204/1/1',
          _assignment(
            '{"encrypt":0,"from":"yeshevideo",'
            '"url":"$page1","url_next":"$page2"}',
          ),
          _config(chapters: '/play/{id}/1/1.html', video: _videoMap),
          sniffer: _emptySniffer,
        );
        expect(chapter.images, [page1, page2]);
        expect(chapter.videoUrls, isEmpty);
        expect(chapter.videoSources, isEmpty);
        expect(chapter.fallbackPageUrl, isNull);
        expect(chapter.rescueFallbackPageUrl, isNull);
        expect(chapter.videoReferer, isNull);
      },
    );

    test(
      'photo .jpg payload (albs3) branches; identical url_next dedupes',
      () async {
        const photo = 'https://albs3.test/photos/100448/1.jpg';
        final (chapter, _) = await _fetch(
          '100448/1/1',
          _assignment(
            '{"encrypt":0,"from":"yesheimage","url":"$photo",'
            '"url_next":"$photo"}',
          ),
          _config(video: _videoMap),
          sniffer: _emptySniffer,
        );
        expect(chapter.images, [photo]);
        expect(chapter.videoSources, isEmpty);
        expect(chapter.fallbackPageUrl, isNull);
      },
    );

    test('m3u8 payload keeps the video path unchanged', () async {
      const stream = 'https://vods3.test/avtaix/1/play.m3u8';
      final (chapter, _) = await _fetch(
        '618300/1/1',
        _assignment(
          '{"encrypt":0,"from":"yeshevideo","url":"$stream",'
          '"url_next":"https://vods3.test/avtaix/2/play.m3u8"}',
        ),
        _config(video: _videoMap),
        sniffer: _emptySniffer,
      );
      expect(chapter.images, isEmpty);
      expect(chapter.videoUrls, [stream]);
      expect(chapter.videoSources.single.kind, VideoStreamKind.hls);
      expect(chapter.fallbackPageUrl, '$_baseUrl/play/618300/1/1.html');
    });

    test('extracted m3u8 stream wins over an image assignment payload', () async {
      final (chapter, _) = await _fetch(
        '618300/1/1',
        '<script>var clip = "https://media.test/clip.m3u8";</script>'
            '${_assignment('{"encrypt":0,"url":"https://coms3.test/x/1.webp"}')}',
        _config(
          video: {..._videoMap, 'inlineEmbedPattern': r'var clip = "([^"]+)"'},
        ),
        sniffer: _emptySniffer,
      );
      expect(chapter.videoSources.single.url, 'https://media.test/clip.m3u8');
      expect(chapter.images, isEmpty);
    });

    test('live gallery DOM pages (same dir) win in document order', () async {
      const dir = 'https://coms3.test/pic/abc123/1/';
      final html =
          '<div class="list"><img src="${dir}2.webp"></div>'
          '<div class="list"><img src="${dir}1.webp"></div>'
          '<div class="list"><img data-src="${dir}3.webp"></div>'
          '<img src="https://coms3.test/pic/other/cover.webp">'
          '<img src="https://ads.test/banner.jpg">'
          '${_assignment('{"encrypt":0,"url":"${dir}1.webp","url_next":"${dir}9.webp"}')}';
      final (chapter, _) = await _fetch(
        '13204/1/1',
        html,
        _config(video: _videoMap),
        sniffer: _emptySniffer,
      );
      // DOM order preserved (2,1,3), covers/ads excluded, payload-only
      // page 9 appended after the gallery.
      expect(chapter.images, [
        '${dir}2.webp',
        '${dir}1.webp',
        '${dir}3.webp',
        '${dir}9.webp',
      ]);
      expect(chapter.videoSources, isEmpty);
    });

    test('page-only unresolved source does not block image branch', () async {
      const tabs =
          '<script>var tab = "https://embed.test/e/1";</script>'
          '<script>var tab = "https://embed.test/e/2";</script>';
      final video = {
        ..._videoMap,
        'inlineEmbedPattern': r'var tab = "([^"]+)"',
        'includeUnresolvedServerPages': true,
        'embedHosts': ['embed.test'],
      };
      // Control (no assignment image): the non-fallback tab really does
      // become a page-only source, so the predicate is exercised.
      final (control, _) = await _fetch(
        '13204/1/1',
        tabs,
        _config(video: video),
        sniffer: _emptySniffer,
      );
      expect(
        control.videoSources.any((s) => s.kind == VideoStreamKind.page),
        isTrue,
      );

      final (chapter, _) = await _fetch(
        '13204/1/1',
        '$tabs${_assignment('{"encrypt":0,"url":"https://coms3.test/x/1.webp"}')}',
        _config(video: video),
        sniffer: _emptySniffer,
      );
      expect(chapter.images, ['https://coms3.test/x/1.webp']);
      expect(chapter.videoSources, isEmpty);
      expect(chapter.fallbackPageUrl, isNull);
    });

    test(
      'malformed gallery img URL is skipped, chapter still resolves',
      () async {
        const dir = 'https://coms3.test/pic/abc123/1/';
        final (chapter, _) = await _fetch(
          '13204/1/1',
          '<img src="https://[invalid/bad.webp"><img src="${dir}1.webp">'
              '${_assignment('{"encrypt":0,"url":"${dir}1.webp"}')}',
          _config(video: _videoMap),
          sniffer: _emptySniffer,
        );
        expect(chapter.images, ['${dir}1.webp']);
      },
    );

    test('extensionless sniffed stream wins over assignment image', () async {
      final (chapter, _) = await _fetch(
        '13204/1/1',
        _assignment('{"encrypt":0,"url":"https://coms3.test/x/1.webp"}'),
        _config(video: _videoMap),
        sniffer:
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
            }) async => [
              {'url': 'https://media.test/stream/abc123'},
            ],
      );
      expect(chapter.images, isEmpty);
      expect(chapter.videoUrls, ['https://media.test/stream/abc123']);
    });

    test('legacy .mkv DOM stream wins over assignment image', () async {
      final (chapter, _) = await _fetch(
        '13204/1/1',
        '<div class="player"><video>'
            '<source src="https://media.test/clip.mkv"></video></div>'
            '${_assignment('{"encrypt":0,"url":"https://coms3.test/x/1.webp"}')}',
        _config(
          video: {
            ..._videoMap,
            'container': '.player',
            'selector': 'video source, video',
            'attribute': 'src',
          },
        ),
        sniffer: _emptySniffer,
      );
      expect(chapter.images, isEmpty);
      expect(chapter.videoUrls, ['https://media.test/clip.mkv']);
    });

    test(
      'plain-http image payload never branches (https-only, like video)',
      () async {
        final (chapter, _) = await _fetch(
          '100448/1/1',
          _assignment('{"encrypt":0,"url":"http://albs3.test/photos/1.jpg"}'),
          _config(video: _videoMap),
          sniffer: _emptySniffer,
        );
        expect(chapter.images, isEmpty);
        expect(chapter.videoSources, isEmpty);
        // Unchanged legacy outcome: video-page fallback carries the chapter.
        expect(chapter.fallbackPageUrl, '$_baseUrl/play/100448/1/1.html');
      },
    );
  });
}
