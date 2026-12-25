import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:logger/logger.dart';
import 'package:pointycastle/export.dart';
import 'package:test/test.dart';

String _encryptPutarinPayload({
  required String hexKey,
  required Uint8List iv,
  required String jsonPlaintext,
}) {
  final keyBytes = Uint8List.fromList([
    for (var i = 0; i < hexKey.length; i += 2)
      int.parse(hexKey.substring(i, i + 2), radix: 16),
  ]);
  final cipher = GCMBlockCipher(AESEngine())
    ..init(true, AEADParameters(KeyParameter(keyBytes), 128, iv, Uint8List(0)));
  final encrypted = cipher.process(
    Uint8List.fromList(utf8.encode(jsonPlaintext)),
  );
  final combined = Uint8List(iv.length + encrypted.length)
    ..setRange(0, iv.length, iv)
    ..setRange(iv.length, iv.length + encrypted.length, encrypted);
  return base64Encode(combined);
}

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

    test(
      'plaintext option with base64Options false resolves Putarin natively',
      () async {
        const embedUrl = 'https://putarin.xyz/e/de9h3nzNRu';
        const hexKey =
            '00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff';
        final iv = Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]);
        final encryptedB64 = _encryptPutarinPayload(
          hexKey: hexKey,
          iv: iv,
          jsonPlaintext: '{"file":"/api/hls?t=signed_tok","type":"hls"}',
        );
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
                        '<div class="acn-pemutar">'
                        '<iframe src="$embedUrl"></iframe></div>'
                        '<select id="acn-srv">'
                        '<option value="$embedUrl">'
                        'Putarin &mdash; 720p Sub Indo</option>'
                        '</select></div>',
                  ),
                );
              }
              if (url == embedUrl) {
                return handler.resolve(
                  Response(
                    requestOptions: options,
                    statusCode: 200,
                    data:
                        '<script>window.__PX={"n":"nonce123",'
                        '"d":"$encryptedB64","v":"34"};</script>',
                  ),
                );
              }
              if (url == 'https://putarin.xyz/api/pk?n=nonce123') {
                return handler.resolve(
                  Response(
                    requestOptions: options,
                    statusCode: 200,
                    data: hexKey,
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
                  'base64Options': false,
                  'optionSelector': 'select#acn-srv option[value]',
                  'attributes': ['value'],
                  'embedSelector': 'iframe[src], iframe[data-src]',
                  'maxOptions': 24,
                },
              }),
            );

        expect(chapter, isNotNull);
        expect(sniffed, isFalse);
        expect(chapter!.videoSources, hasLength(1));
        expect(
          chapter.videoSources.single.url,
          'https://putarin.xyz/api/hls?t=signed_tok',
        );
        expect(chapter.videoSources.single.kind, VideoStreamKind.hls);
        expect(
          chapter.videoSources.single.label,
          'Putarin \u2014 720p Sub Indo',
        );
        expect(chapter.videoSources.single.referer, embedUrl);
      },
    );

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

  group('includeUnresolvedServerPages opt-in (A2)', () {
    const ngefilmBase = 'https://new39.ngefilm.site';
    const chapterUrl = '$ngefilmBase/omega-2026/';
    const filedonEmbed = 'https://filedon.co/embed/omega';
    const abyssEmbed = 'https://player.abyssplayer.com/embed/omega';
    const hgcloudEmbed = 'https://hgcloud.to/e/omega';
    const hlsUrl = 'https://hls.filedon.co/o/master.m3u8';
    const mp4Url = 'https://a4.mp4upload.com:183/o/file.mp4';

    String filedonHtml(String hls) {
      final page =
          '{"component":"Embed/Show","props":{"media":{"hls_url":"$hls"}}}'
              .replaceAll('"', '&quot;');
      return '<div id="app" data-page="$page"></div>';
    }

    GenericScraperAdapter ngefilmAdapter(
      Dio dio, {
      required VideoStreamSniffer? sniffer,
    }) => GenericScraperAdapter(
      dio: dio,
      urlBuilder: const GenericUrlBuilder(baseUrl: ngefilmBase),
      parser: GenericHtmlParser(logger: Logger(level: Level.off)),
      logger: Logger(level: Level.off),
      sourceId: 'ngefilm',
      videoStreamSniffer: sniffer,
    );

    Map<String, dynamic> ngefilmConfig({
      required bool includeUnresolved,
      List<String> embedHosts = const ['player.abyssplayer.com'],
    }) =>
        _config({
            'selector': 'video[src]',
            'attribute': 'src',
            'serverTabs': {'mode': 'formGet'},
            if (includeUnresolved) 'includeUnresolvedServerPages': true,
            'embedHosts': embedHosts,
          })
          ..['baseUrl'] = ngefilmBase
          ..['scraper']['urlPatterns']['chapter'] = '/omega-2026/';

    Dio mockNgefilm({
      required String chapterHtml,
      required Map<String, String> tabPages,
      Map<String, String> embedPages = const {},
    }) {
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
                  data: chapterHtml,
                ),
              );
            }
            final tabBody = tabPages[url];
            if (tabBody != null) {
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: tabBody,
                ),
              );
            }
            final embedBody = embedPages[url];
            if (embedBody != null) {
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: embedBody,
                ),
              );
            }
            return handler.resolve(
              Response(requestOptions: options, statusCode: 404),
            );
          },
        ),
      );
      return dio;
    }

    const chapterHtml =
        '<div class="entry-content">'
        '<ul class="muvipro-player-tabs">'
        '<li><a href="?player=1">Server Filedon</a></li>'
        '<li><a href="?player=2">Server Abyss</a></li>'
        '</ul></div>';

    test(
      'one Dart HLS plus unresolved page alternative, sniff skipped',
      () async {
        final dio = mockNgefilm(
          chapterHtml: chapterHtml,
          tabPages: {
            '$chapterUrl?player=1': '<iframe src="$filedonEmbed"></iframe>',
            '$chapterUrl?player=2': '<iframe src="$abyssEmbed"></iframe>',
          },
          embedPages: {filedonEmbed: filedonHtml(hlsUrl)},
        );

        var sniffed = false;
        final chapter = await ngefilmAdapter(
          dio,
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
                sniffed = true;
                return [
                  {'url': 'https://sniffed.example.com/alt.m3u8'},
                ];
              },
        ).fetchChapterImages('', ngefilmConfig(includeUnresolved: true));

        expect(chapter, isNotNull);
        // A Dart success must not trigger slow per-tab sniffing.
        expect(sniffed, isFalse);
        expect(chapter!.videoSources, hasLength(2));
        // Native stream stays default and listed first.
        final native = chapter.videoSources[0];
        expect(native.url, hlsUrl);
        expect(native.kind, VideoStreamKind.hls);
        expect(native.isNativePlayable, isTrue);
        expect(chapter.effectiveVideoSources.first.url, hlsUrl);
        // Unresolved tab is kept as a labelled page after native choices.
        final page = chapter.videoSources[1];
        expect(page.kind, VideoStreamKind.page);
        expect(page.id, 'p2-page');
        expect(page.serverId, 'p2');
        expect(page.serverLabel, 'Server Abyss');
        expect(page.label, 'Server Abyss');
        expect(page.url, abyssEmbed);
        expect(page.referer, chapterUrl);
      },
    );

    test('two Dart candidates yield variants without page entries', () async {
      const mp4Embed = 'https://www.mp4upload.com/embed-omega.html';
      final dio = mockNgefilm(
        chapterHtml: chapterHtml,
        tabPages: {
          '$chapterUrl?player=1': '<iframe src="$filedonEmbed"></iframe>',
          '$chapterUrl?player=2': '<iframe src="$mp4Embed"></iframe>',
        },
        embedPages: {
          filedonEmbed: filedonHtml(hlsUrl),
          mp4Embed: '<video src="$mp4Url"></video>',
        },
      );

      var sniffed = false;
      final chapter = await ngefilmAdapter(
        dio,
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
              sniffed = true;
              return const [];
            },
      ).fetchChapterImages('', ngefilmConfig(includeUnresolved: true));

      expect(chapter, isNotNull);
      expect(sniffed, isFalse);
      expect(chapter!.videoSources, hasLength(2));
      expect(
        chapter.videoSources.map((s) => s.url),
        containsAll([hlsUrl, mp4Url]),
      );
      expect(
        chapter.videoSources.every((s) => s.kind != VideoStreamKind.page),
        isTrue,
      );
    });

    test('duplicate embed URLs collapse to one page entry', () async {
      final dio = mockNgefilm(
        chapterHtml: chapterHtml,
        tabPages: {
          '$chapterUrl?player=1': '<iframe src="$abyssEmbed"></iframe>',
          '$chapterUrl?player=2': '<iframe src="$abyssEmbed"></iframe>',
        },
      );

      final chapter = await ngefilmAdapter(
        dio,
        sniffer: ({
          required url,
          headers,
          timeoutMs,
          allowedHosts,
          extraAdHosts,
          enforceAllowedHosts,
          sniffQueryStrip,
          sniffTriggerSelectors,
          requiresBypass,
        }) async => const [],
      ).fetchChapterImages('', ngefilmConfig(includeUnresolved: true));

      expect(chapter, isNotNull);
      final pages = chapter!.videoSources
          .where((s) => s.kind == VideoStreamKind.page)
          .toList();
      expect(pages, hasLength(1));
      // The first tab owns the stable ID; no other tab may take it.
      expect(pages.single.id, 'p1-page');
      expect(pages.single.serverId, 'p1');
      expect(chapter.videoSources.any((s) => s.id == 'p2-page'), isFalse);
    });

    test(
      'Dart duplicate stream marks the tab handled: no page shadow',
      () async {
        const dupChapterHtml =
            '<div class="entry-content">'
            '<ul class="muvipro-player-tabs">'
            '<li><a href="?player=1">Server Filedon A</a></li>'
            '<li><a href="?player=2">Server Filedon B</a></li>'
            '</ul></div>';
        final dio = mockNgefilm(
          chapterHtml: dupChapterHtml,
          tabPages: {
            '$chapterUrl?player=1': '<iframe src="$filedonEmbed"></iframe>',
            '$chapterUrl?player=2': '<iframe src="$filedonEmbed"></iframe>',
          },
          embedPages: {filedonEmbed: filedonHtml(hlsUrl)},
        );

        final chapter = await ngefilmAdapter(
          dio,
          sniffer: ({
            required url,
            headers,
            timeoutMs,
            allowedHosts,
            extraAdHosts,
            enforceAllowedHosts,
            sniffQueryStrip,
            sniffTriggerSelectors,
            requiresBypass,
          }) async => const [],
        ).fetchChapterImages('', ngefilmConfig(includeUnresolved: true));

        expect(chapter, isNotNull);
        // Both tabs resolve to the same Dart stream: one native entry, no page.
        expect(chapter!.videoSources, hasLength(1));
        expect(chapter.videoSources.single.url, hlsUrl);
        expect(
          chapter.videoSources.any((s) => s.kind == VideoStreamKind.page),
          isFalse,
        );
      },
    );

    test('failed tabs and ad hosts are excluded, valid host kept', () async {
      const mixedChapterHtml =
          '<div class="entry-content">'
          '<ul class="muvipro-player-tabs">'
          '<li><a href="?player=1">Server Dead</a></li>'
          '<li><a href="?player=2">Server Ads</a></li>'
          '<li><a href="?player=3">Server HGCloud</a></li>'
          '</ul></div>';
      final dio = mockNgefilm(
        chapterHtml: mixedChapterHtml,
        tabPages: {
          // ?player=1 intentionally missing: 404, dead tab.
          '$chapterUrl?player=2':
              '<iframe src="https://ads.example.com/e/x"></iframe>',
          '$chapterUrl?player=3': '<iframe src="$hgcloudEmbed"></iframe>',
        },
      );

      final chapter =
          await ngefilmAdapter(
            dio,
            sniffer: ({
              required url,
              headers,
              timeoutMs,
              allowedHosts,
              extraAdHosts,
              enforceAllowedHosts,
              sniffQueryStrip,
              sniffTriggerSelectors,
              requiresBypass,
            }) async => const [],
          ).fetchChapterImages(
            '',
            ngefilmConfig(
              includeUnresolved: true,
              embedHosts: const ['hgcloud.to'],
            ),
          );

      expect(chapter, isNotNull);
      expect(chapter!.videoSources, hasLength(1));
      final page = chapter.videoSources.single;
      expect(page.kind, VideoStreamKind.page);
      expect(page.id, 'p3-page');
      expect(page.serverId, 'p3');
      expect(page.url, hgcloudEmbed);
    });

    test('sniff-resolved tab is not shadowed, unresolved tab kept', () async {
      const sniffHls = 'https://sniffed.example.com/p1/master.m3u8';
      final dio = mockNgefilm(
        chapterHtml: chapterHtml,
        tabPages: {
          '$chapterUrl?player=1':
              '<iframe src="https://unknownhost.example/e/1"></iframe>',
          '$chapterUrl?player=2': '<iframe src="$abyssEmbed"></iframe>',
        },
      );

      final sniffedUrls = <String>[];
      final chapter =
          await ngefilmAdapter(
            dio,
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
                  sniffedUrls.add(url);
                  if (url == 'https://unknownhost.example/e/1') {
                    return [
                      {'url': sniffHls, 'referer': url},
                    ];
                  }
                  return const [];
                },
          ).fetchChapterImages(
            '',
            ngefilmConfig(
              includeUnresolved: true,
              embedHosts: const [
                'player.abyssplayer.com',
                'unknownhost.example',
              ],
            ),
          );

      expect(chapter, isNotNull);
      // Both tabs were sniffed (no Dart success to short-circuit).
      expect(
        sniffedUrls,
        containsAll(['https://unknownhost.example/e/1', abyssEmbed]),
      );
      expect(chapter!.videoSources, hasLength(2));
      final sniffedSource = chapter.videoSources[0];
      expect(sniffedSource.url, sniffHls);
      expect(sniffedSource.serverId, 'p1');
      // Sniff success shadows the page entry for p1; p2 stays a page.
      expect(
        chapter.videoSources.any(
          (s) => s.kind == VideoStreamKind.page && s.serverId == 'p1',
        ),
        isFalse,
      );
      final page = chapter.videoSources[1];
      expect(page.kind, VideoStreamKind.page);
      expect(page.id, 'p2-page');
      expect(page.url, abyssEmbed);
    });

    test('no-Dart no-sniff result keeps valid unresolved pages', () async {
      final dio = mockNgefilm(
        chapterHtml: chapterHtml,
        tabPages: {
          '$chapterUrl?player=1':
              '<iframe src="https://unknownhost.example/e/1"></iframe>',
          '$chapterUrl?player=2': '<iframe src="$abyssEmbed"></iframe>',
        },
      );

      final chapter =
          await ngefilmAdapter(
            dio,
            sniffer: ({
              required url,
              headers,
              timeoutMs,
              allowedHosts,
              extraAdHosts,
              enforceAllowedHosts,
              sniffQueryStrip,
              sniffTriggerSelectors,
              requiresBypass,
            }) async => const [],
          ).fetchChapterImages(
            '',
            ngefilmConfig(
              includeUnresolved: true,
              embedHosts: const [
                'player.abyssplayer.com',
                'unknownhost.example',
              ],
            ),
          );

      expect(chapter, isNotNull);
      expect(chapter!.videoSources, hasLength(2));
      expect(chapter.videoSources.map((s) => s.id).toList(), [
        'p1-page',
        'p2-page',
      ]);
      expect(
        chapter.videoSources.every((s) => s.kind == VideoStreamKind.page),
        isTrue,
      );
    });

    test('default without the flag keeps legacy behavior', () async {
      final dio = mockNgefilm(
        chapterHtml: chapterHtml,
        tabPages: {
          '$chapterUrl?player=1': '<iframe src="$filedonEmbed"></iframe>',
          '$chapterUrl?player=2': '<iframe src="$abyssEmbed"></iframe>',
        },
        embedPages: {filedonEmbed: filedonHtml(hlsUrl)},
      );

      final chapter = await ngefilmAdapter(
        dio,
        sniffer: ({
          required url,
          headers,
          timeoutMs,
          allowedHosts,
          extraAdHosts,
          enforceAllowedHosts,
          sniffQueryStrip,
          sniffTriggerSelectors,
          requiresBypass,
        }) async => const [],
      ).fetchChapterImages('', ngefilmConfig(includeUnresolved: false));

      expect(chapter, isNotNull);
      expect(chapter!.videoSources, hasLength(1));
      expect(chapter.videoSources.single.url, hlsUrl);
      expect(
        chapter.videoSources.any((s) => s.kind == VideoStreamKind.page),
        isFalse,
      );
    });

    test('cancellation aborts before page entries are built', () async {
      final dio = mockNgefilm(
        chapterHtml: chapterHtml,
        tabPages: {
          '$chapterUrl?player=1': '<iframe src="$filedonEmbed"></iframe>',
          '$chapterUrl?player=2': '<iframe src="$abyssEmbed"></iframe>',
        },
        embedPages: {filedonEmbed: filedonHtml(hlsUrl)},
      );
      final token = CancelToken()..cancel();

      await expectLater(
        ngefilmAdapter(
          dio,
          sniffer: ({
            required url,
            headers,
            timeoutMs,
            allowedHosts,
            extraAdHosts,
            enforceAllowedHosts,
            sniffQueryStrip,
            sniffTriggerSelectors,
            requiresBypass,
          }) async => const [],
        ).fetchChapterImages(
          '',
          ngefilmConfig(includeUnresolved: true),
          cancelToken: token,
        ),
        throwsA(
          predicate<DioException>(
            (e) => e.type == DioExceptionType.cancel,
            'a DioException with type == cancel',
          ),
        ),
      );
    });
  });
}
