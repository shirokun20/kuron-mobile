import 'package:dio/dio.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

const _baseUrl = 'https://maccms.test';
const _chapterId = 'play/123/1/1.html';
const _chapterUrl = '$_baseUrl/$_chapterId';
const _assignmentConfig = {'variable': 'player_aaaa', 'urlField': 'url'};

Map<String, dynamic> _config(Map<String, dynamic> video) => {
  'source': 'maccms-test',
  'schemaVersion': '2.0',
  'baseUrl': _baseUrl,
  'features': {'reader': true},
  'scraper': {
    'urlPatterns': {'chapter': '/{id}'},
    'selectors': {
      'reader': {'video': video},
    },
  },
};

Future<ChapterData> _fetch(
  String html,
  Map<String, dynamic> video, {
  VideoStreamSniffer? sniffer,
}) async {
  final dio = Dio()
    ..interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          expect(options.uri.toString(), _chapterUrl);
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
  final chapter = await adapter.fetchChapterImages(_chapterId, _config(video));
  expect(chapter, isNotNull);
  return chapter!;
}

void main() {
  const fixture = r'''
    <script>
      var player_aaaa = {
        "flag": "play",
        "encrypt": 0,
        "url_next": "https:\/\/media.test\/episode-2\/play.m3u8",
        "vod_pic": "https:\/\/media.test\/poster.jpg",
        "meta": {"title": "an escaped quote \" and brace }"},
        "url": "https:\/\/media.test\/episode-1\/play.m3u8?token=abc\u0026expires=123"
      };
      startPlayer(player_aaaa);
    </script>
  ''';

  test(
    'JSON assignment emits only the configured HLS stream without sniffing',
    () async {
      var sniffCalls = 0;
      final chapter = await _fetch(
        fixture,
        {
          'mode': 'directExtract',
          'jsonAssignment': _assignmentConfig,
          'fallbackToPage': true,
        },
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
            }) async {
              sniffCalls++;
              return [];
            },
      );
      const streamUrl =
          'https://media.test/episode-1/play.m3u8?token=abc&expires=123';
      expect(sniffCalls, 0);
      expect(chapter.videoUrls, [streamUrl]);
      final stream = chapter.videoSources.single;
      expect(stream.url, streamUrl);
      expect(stream.kind, VideoStreamKind.hls);
      expect(stream.isNativePlayable, isTrue);
      expect(stream.referer, _chapterUrl);
      expect(chapter.videoReferer, _chapterUrl);
      expect(chapter.fallbackPageUrl, _chapterUrl);
    },
  );

  test(
    'JSON assignment uses the configured variable, field and referer',
    () async {
      final chapter = await _fetch(
        r'<script>var player_config = {"encrypt":0,"url":"https://media.test/next.mp4",'
        r'"stream":"https://media.test/current.mp4"};</script>',
        {
          'jsonAssignment': {'variable': 'player_config', 'urlField': 'stream'},
          'referer': 'https://player.test/',
        },
      );
      final stream = chapter.videoSources.single;
      expect(stream.url, 'https://media.test/current.mp4');
      expect(stream.kind, VideoStreamKind.progressive);
      expect(stream.referer, 'https://player.test/');
      expect(chapter.videoReferer, 'https://player.test/');
    },
  );

  test('JSON assignment is opt-in', () async {
    final chapter = await _fetch(fixture, {'mode': 'directExtract'});
    expect(chapter.videoUrls, isEmpty);
    expect(chapter.videoSources, isEmpty);
  });

  const invalidAssignments = {
    'malformed JSON': '{"encrypt":0,"url":"https://media.test/current.m3u8",}',
    'JavaScript object': '{encrypt:0,url:"https://media.test/current.m3u8"}',
    'JavaScript expression':
        '{"encrypt":0,"url":"https://media.test/current.m3u8"} || {}',
    'truncated JSON': '{"encrypt":0,"url":"https://media.test/current.m3u8"',
    'encrypted value': '{"encrypt":1,"url":"https://media.test/current.m3u8"}',
    'empty URL':
        '{"encrypt":0,"url":"","url_next":"https://media.test/next.m3u8"}',
    'non-string URL': '{"encrypt":0,"url":["https://media.test/current.m3u8"]}',
    'HTTP URL': '{"encrypt":0,"url":"http://media.test/current.m3u8"}',
    'protocol-relative URL': '{"encrypt":0,"url":"//media.test/current.m3u8"}',
    'hostless URL': '{"encrypt":0,"url":"https:///current.m3u8"}',
    'non-media URL':
        '{"encrypt":0,"url":"https://media.test/watch?next=other.m3u8"}',
  };
  for (final entry in invalidAssignments.entries) {
    test(
      'JSON assignment with ${entry.key} falls back to the chapter',
      () async {
        final chapter = await _fetch(
          '<script>var player_aaaa = ${entry.value};</script>',
          {
            'mode': 'directExtract',
            'jsonAssignment': _assignmentConfig,
            'fallbackToPage': true,
          },
        );
        expect(chapter.videoUrls, isEmpty);
        expect(chapter.videoSources, isEmpty);
        expect(chapter.effectiveVideoSources.single.kind, VideoStreamKind.page);
        expect(chapter.fallbackPageUrl, _chapterUrl);
      },
    );
  }

  for (final (extension, kind) in [
    ('m3u8', VideoStreamKind.hls),
    ('mp4', VideoStreamKind.progressive),
    ('webm', VideoStreamKind.progressive),
  ]) {
    test('inlineEmbedPattern emits HTTPS .$extension without sniffing', () async {
      var sniffCalls = 0;
      final chapter = await _fetch(
        '<script>var clip = "https://media.test/clip.$extension?key=abc";</script>',
        {
          'inlineEmbedPattern': r'var clip = "([^"]+)"',
          'referer': 'https://player.test/',
          'fallbackToPage': true,
        },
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
            }) async {
              sniffCalls++;
              return [];
            },
      );
      expect(sniffCalls, 0);
      final stream = chapter.videoSources.single;
      expect(stream.kind, kind);
      expect(stream.url, 'https://media.test/clip.$extension?key=abc');
      expect(stream.referer, 'https://player.test/');
      expect(chapter.fallbackPageUrl, _chapterUrl);
    });
  }

  test('inlineEmbedPattern discards HTTP media instead of using it as a fallback page', () async {
    var sniffedUrl = '';
    final chapter = await _fetch(
      '<script>var clip = "http://media.test/clip.m3u8";</script>',
      {'inlineEmbedPattern': r'var clip = "([^"]+)"', 'fallbackToPage': true},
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
          }) async {
            sniffedUrl = url;
            return [];
          },
    );
    expect(sniffedUrl, _chapterUrl);
    expect(chapter.videoSources, isEmpty);
    expect(chapter.effectiveVideoSources.single.url, _chapterUrl);
    expect(chapter.fallbackPageUrl, _chapterUrl);
  });

  // Item 328 RCA: without `fallbackToPage`, a single-source stream
  // dead-ended in the native player (decision=terminal, 2004). A
  // recovery-only rescue page is now carried whenever playable
  // video exists, while the user-visible fallbackPageUrl stays
  // null (no Web Page entry / Copy Link change).
  test('video sources without fallbackToPage carry rescue page only', () async {
    final chapter = await _fetch(fixture, {
      'mode': 'directExtract',
      'jsonAssignment': _assignmentConfig,
    });

    expect(chapter.videoSources, isNotEmpty);
    expect(chapter.fallbackPageUrl, isNull);
    expect(chapter.rescueFallbackPageUrl, _chapterUrl);
  });

  test('no video sources keeps rescue and fallback null', () async {
    final chapter = await _fetch('<html><body>text only</body></html>', {
      'mode': 'directExtract',
      'jsonAssignment': _assignmentConfig,
    });

    expect(chapter.videoSources, isEmpty);
    expect(chapter.videoUrls, isEmpty);
    expect(chapter.fallbackPageUrl, isNull);
    expect(chapter.rescueFallbackPageUrl, isNull);
  });

  // Reviewer F4: single-wrapper chapters derived the chapter
  // videoReferer from the embed source itself (= fallback page), a
  // self-Referer the player drops. Chapter referer must be the
  // episode page; the per-source media referer stays the wrapper.
  test('single dt_embed wrapper carries episode chapter referer', () async {
    const embedUrl = 'https://hentaimama.io/?dt_embed=r2-mp4&p=x&ep=1';
    const wrapperHtml = r'''
      <script>
        var jwp = jwplayer('p').setup({sources: [{"file":"https:\/\/gdvid.info\/v.mp4","label":"720p","type":"mp4"}]});
      </script>
    ''';
    const chapterHtml =
        '<script>var embed = "https://hentaimama.io/?dt_embed=r2-mp4&p=x&ep=1";</script>';
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            final data = options.uri.toString() == embedUrl
                ? wrapperHtml
                : chapterHtml;
            handler.resolve(
              Response(requestOptions: options, statusCode: 200, data: data),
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
    );
    final chapter = await adapter.fetchChapterImages(
      _chapterId,
      _config({
        'inlineEmbedPattern': r'(https://hentaimama\.io/\?dt_embed=[^"]+)',
        'fallbackToPage': true,
      }),
    );

    expect(chapter, isNotNull);
    expect(chapter!.fallbackPageUrl, embedUrl);
    expect(chapter.videoSources.single.referer, embedUrl);
    expect(chapter.videoReferer, _chapterUrl);
    expect(chapter.rescueFallbackPageUrl, _chapterUrl);
  });

  test(
    'F-DON: MacCMS page track tags resolve against the chapter page',
    () async {
      const html = r'''
    <script>
      var player_aaaa = {
        "url": "https:\/\/media.test\/episode-1\/play.m3u8"
      };
    </script>
    <video>
      <track kind="subtitles" src="subs/en.vtt" srclang="en" label="English">
      <track kind="subtitles" src="https://cdn.example/sprite.vtt">
    </video>
  ''';
      final chapter = await _fetch(html, {
        'mode': 'directExtract',
        'jsonAssignment': _assignmentConfig,
      });
      final stream = chapter.videoSources.single;
      expect(stream.url, 'https://media.test/episode-1/play.m3u8');
      expect(stream.subtitles, hasLength(1));
      expect(
        stream.subtitles.single.url,
        'https://maccms.test/play/123/1/subs/en.vtt',
      );
      expect(stream.subtitles.single.language, 'en');
      expect(chapter.videoSubtitles, isEmpty);
    },
  );

  test('SourceConfigParser accepts a config using JSON assignment', () {
    final result = const SourceConfigParser().parse(
      _config({'mode': 'directExtract', 'jsonAssignment': _assignmentConfig}),
    );
    expect(result.report.overallStatus, CompatibilityStatus.compatible);
  });
}
