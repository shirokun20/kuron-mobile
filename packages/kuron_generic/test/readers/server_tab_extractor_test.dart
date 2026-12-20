import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:kuron_generic/src/readers/server_tab_extractor.dart';
import 'package:test/test.dart';

void main() {
  group('ServerTabExtractor.extractFormAjaxEmbeds (LK21)', () {
    test(
      'replays formAjax tabs in DOM order and skips blank/0/-1 responses',
      () async {
        final dio = Dio(BaseOptions(baseUrl: 'https://lk21layarkaca21.cam'));
        final adapter = DioAdapter(dio: dio);
        const chapterUrl = 'https://lk21layarkaca21.cam/eps/sample-ep-1/';
        const html = '''
        <div id="muvipro_player_content_id" data-id="113596">
          <div id="p1" class="tab-content-ajax"></div>
          <div id="p2" class="tab-content-ajax"></div>
          <div id="p6" class="tab-content-ajax"></div>
        </div>
        <ul class="muvipro-player-tabs">
          <li><a href="#p1" id="player1">Server 1</a></li>
          <li><a href="#p2" id="player2">Server 2</a></li>
          <li><a href="#p6" id="player6">Server 6</a></li>
        </ul>
      ''';

        adapter.onPost(
          '/wp-admin/admin-ajax.php',
          (server) => server.reply(
            200,
            '<iframe src="https://short.icu/abc"></iframe>',
            headers: {
              Headers.contentTypeHeader: ['text/html; charset=utf-8'],
            },
          ),
          data: {
            'action': 'muvipro_player_content',
            'tab': 'p1',
            'post_id': '113596',
          },
        );
        adapter.onPost(
          '/wp-admin/admin-ajax.php',
          (server) => server.reply(
            200,
            '0',
            headers: {
              Headers.contentTypeHeader: ['text/html; charset=utf-8'],
            },
          ),
          data: {
            'action': 'muvipro_player_content',
            'tab': 'p2',
            'post_id': '113596',
          },
        );
        adapter.onPost(
          '/wp-admin/admin-ajax.php',
          (server) => server.reply(
            200,
            '<iframe src="https://hgcloud.to/e/xyz"></iframe>',
            headers: {
              Headers.contentTypeHeader: ['text/html; charset=utf-8'],
            },
          ),
          data: {
            'action': 'muvipro_player_content',
            'tab': 'p6',
            'post_id': '113596',
          },
        );

        final results = await ServerTabExtractor.extractFormAjaxEmbeds(
          dio: dio,
          html: html,
          chapterUrl: chapterUrl,
          config: const {
            'mode': 'formAjax',
            'container': '#muvipro_player_content_id',
            'tabSelector': 'ul.muvipro-player-tabs > li > a[href]',
            'postIdAttribute': 'data-id',
            'tabAttribute': 'href',
            'tabValuePattern': r'^#(p[1-9][0-9]*)$',
            'endpoint': '/wp-admin/admin-ajax.php',
            'action': 'muvipro_player_content',
            'embedSelector': 'iframe[src]',
            'maxTabs': 12,
          },
        );

        expect(results, hasLength(2));
        expect(results[0].tabId, 'p1');
        expect(results[0].label, 'Server 1');
        expect(results[0].embedUrl, 'https://short.icu/abc');
        expect(results[1].tabId, 'p6');
        expect(results[1].label, 'Server 6');
        expect(results[1].embedUrl, 'https://hgcloud.to/e/xyz');
      },
    );

    test('falls back to data-src when src is empty or about:blank', () async {
      final dio = Dio(BaseOptions(baseUrl: 'https://lk21layarkaca21.cam'));
      final adapter = DioAdapter(dio: dio);
      const chapterUrl = 'https://lk21layarkaca21.cam/eps/sample-ep-2/';
      const html = '''
        <div id="muvipro_player_content_id" data-id="777">
          <div id="p2" class="tab-content-ajax"></div>
          <div id="p3" class="tab-content-ajax"></div>
        </div>
        <ul class="muvipro-player-tabs">
          <li><a href="#p2" id="player2">Server 2</a></li>
          <li><a href="#p3" id="player3">Server 3</a></li>
        </ul>
      ''';

      adapter.onPost(
        '/wp-admin/admin-ajax.php',
        (server) => server.reply(
          200,
          '<iframe src="" data-src="https://morencius.com/embed/omega"></iframe>',
          headers: {
            Headers.contentTypeHeader: ['text/html; charset=utf-8'],
          },
        ),
        data: {
          'action': 'muvipro_player_content',
          'tab': 'p2',
          'post_id': '777',
        },
      );
      adapter.onPost(
        '/wp-admin/admin-ajax.php',
        (server) => server.reply(
          200,
          '<iframe src="about:blank" data-src="https://player.abyssplayer.com/embed/omega"></iframe>',
          headers: {
            Headers.contentTypeHeader: ['text/html; charset=utf-8'],
          },
        ),
        data: {
          'action': 'muvipro_player_content',
          'tab': 'p3',
          'post_id': '777',
        },
      );

      final results = await ServerTabExtractor.extractFormAjaxEmbeds(
        dio: dio,
        html: html,
        chapterUrl: chapterUrl,
        config: const {
          'mode': 'formAjax',
          'container': '#muvipro_player_content_id',
          'tabSelector': 'ul.muvipro-player-tabs > li > a[href]',
          'endpoint': '/wp-admin/admin-ajax.php',
          'action': 'muvipro_player_content',
          'embedSelector': 'iframe[src]',
          'maxTabs': 12,
        },
      );

      expect(results, hasLength(2));
      expect(results[0].tabId, 'p2');
      expect(results[0].embedUrl, 'https://morencius.com/embed/omega');
      expect(results[1].tabId, 'p3');
      expect(results[1].embedUrl, 'https://player.abyssplayer.com/embed/omega');
    });

    test('rejects cross-origin formAjax endpoint', () async {
      final dio = Dio(BaseOptions(baseUrl: 'https://lk21layarkaca21.cam'));
      const html = '''
        <div id="muvipro_player_content_id" data-id="1"></div>
        <ul class="muvipro-player-tabs"><li><a href="#p1">Server 1</a></li></ul>
      ''';

      final results = await ServerTabExtractor.extractFormAjaxEmbeds(
        dio: dio,
        html: html,
        chapterUrl: 'https://lk21layarkaca21.cam/movie/',
        config: const {
          'mode': 'formAjax',
          'container': '#muvipro_player_content_id',
          'tabSelector': 'ul.muvipro-player-tabs > li > a[href]',
          'endpoint': 'https://evil.example/ajax',
          'action': 'muvipro_player_content',
        },
      );

      expect(results, isEmpty);
    });
  });

  group('ServerTabExtractor.extractInlineEmbeds (PusatFilm21)', () {
    test('extracts non-trailer embedUrl from Next.js __next_f payload', () {
      const html = r'''
        <script>self.__next_f.push([1,"{\"embedUrl\":\"https://www.youtube.com/embed/U6sbm1OaJb8\"}"])</script>
        <script>self.__next_f.push([1,"{\"embedUrl\":\"https://kotakajaib.me/embed/VLe3bXdVVGKzYmX?autoplay=true\u0026source=pusatfilm21new\"}"])</script>
      ''';

      final results = ServerTabExtractor.extractInlineEmbeds(
        html: html,
        chapterUrl:
            'https://new1.pusatfilm21info.com/movie/street-fighter-2026',
        config: const {
          'inlineEmbedPattern': r'embedUrl\\?"\s*:\s*\\?"(https?:(?:\\u[0-9a-fA-F]{4}|\\/|[^"\\])+)',
          'excludeEmbedPatterns': [r'youtube\.com/embed/', r'youtu\.be/'],
        },
      );

      expect(results, hasLength(1));
      expect(
        results.single.embedUrl,
        'https://kotakajaib.me/embed/VLe3bXdVVGKzYmX?autoplay=true&source=pusatfilm21new',
      );
      expect(results.single.tabId, 'embed-0');
    });

    test('expandKotakajaibMirrors expands mirror qualities from kotakajaib JSON', () async {
      final dio = Dio();
      const embedUrl = 'https://kotakajaib.me/embed/SHARE1?autoplay=true';
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            final u = options.uri.toString();
            if (u == embedUrl) {
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data:
                      '<div id="kp" data-share="SHARE1" data-token="tok123" data-first="vikingfile-1080">'
                      '<button data-p="vikingfile-1080"></button>'
                      '<button data-p="vikingfile-720"></button>'
                      '</div>',
                ),
              );
            }
            if (u ==
                'https://kotakajaib.me/embed/SHARE1/source/vikingfile-1080?t=tok123') {
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: '{"u":"https://vikingfile.com/f/1080id"}',
                ),
              );
            }
            if (u ==
                'https://kotakajaib.me/embed/SHARE1/source/vikingfile-720?t=tok123') {
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: '{"u":"https://vikingfile.com/f/720id"}',
                ),
              );
            }
            return handler.resolve(
              Response(requestOptions: options, statusCode: 404),
            );
          },
        ),
      );

      final expanded = await ServerTabExtractor.expandKotakajaibMirrors(
        dio: dio,
        candidate: const ServerEmbedCandidate(
          tabId: 'embed-0',
          label: 'Server 1 - Kotakajaib',
          embedUrl: embedUrl,
          ordinal: 0,
        ),
        chapterUrl: 'https://new1.pusatfilm21info.com/movie/sample',
      );

      expect(expanded, hasLength(2));
      expect(expanded[0].label, 'Vikingfile 1080p');
      expect(expanded[0].embedUrl, 'https://vikingfile.com/f/1080id');
      expect(expanded[1].label, 'Vikingfile 720p');
      expect(expanded[1].embedUrl, 'https://vikingfile.com/f/720id');
    });
  });

  group('ServerTabExtractor base64 option embeds (Anisail)', () {
    String b64(String s) => base64.encode(utf8.encode(s));

    test('decodes data-default and option[data-em] HTML fragments', () {
      const chapterUrl = 'https://anisail.com/ling-wu-dalu-episode-239/';
      final html =
          '''
        <div id="pembed"
             data-default="${b64('<iframe src="https://www.mp4upload.com/embed-abc.html"></iframe>')}"></div>
        <select class="mirror">
          <option data-em="${b64('<iframe src="https://streamhihi.com/e/xyz"></iframe>')}" selected>STREAM LU</option>
          <option value="${b64('<iframe src=&quot;https://morencius.com/embed/abc&quot;></iframe>')}">Morencius</option>
        </select>
      ''';

      final results = ServerTabExtractor.extractBase64OptionEmbeds(
        html: html,
        chapterUrl: chapterUrl,
        config: const {},
      );

      expect(results, hasLength(3));
      expect(results[0].embedUrl, 'https://www.mp4upload.com/embed-abc.html');
      expect(results[0].label, 'Mp4upload');
      expect(results[1].label, 'STREAM LU');
      expect(results[1].embedUrl, 'https://streamhihi.com/e/xyz');
      expect(results[2].label, 'Morencius');
      expect(results[2].embedUrl, 'https://morencius.com/embed/abc');
      expect(results.map((e) => e.tabId).toSet(), hasLength(3));
    });

    test('resolves relative src and skips excluded fragments', () {
      const chapterUrl = 'https://anisail.com/episode-239/';
      final html =
          '''
        <select class="mirror">
          <option data-em="${b64('<iframe src="/embed/local"></iframe>')}">Local</option>
          <option data-em="${b64('<div>no iframe here</div>')}">Broken</option>
        </select>
      ''';

      final results = ServerTabExtractor.extractBase64OptionEmbeds(
        html: html,
        chapterUrl: chapterUrl,
        config: const {},
      );

      expect(results, hasLength(1));
      expect(results.single.embedUrl, 'https://anisail.com/embed/local');
    });

    test(
      'accepts plaintext http and protocol-relative option values (Anichin)',
      () {
        const chapterUrl =
            'https://anichin.video/nonton/quanzhi-gaoshou-season-3-episode-17/';
        const html =
            '<div class="acn-pemutar">'
            '<iframe src="https://putarin.xyz/e/de9h3nzNRu"></iframe></div>'
            '<select id="acn-srv">'
            '<option value="https://putarin.xyz/e/de9h3nzNRu">'
            'Putarin &mdash; 720p Sub Indo</option>'
            '<option value="//putarin.biz/e/abc123">Putarin mirror</option>'
            '</select>';

        final results = ServerTabExtractor.extractBase64OptionEmbeds(
          html: html,
          chapterUrl: chapterUrl,
          config: const {
            'optionSelector': 'select#acn-srv option[value]',
            'attributes': ['value'],
          },
        );

        expect(results, hasLength(2));
        expect(results[0].embedUrl, 'https://putarin.xyz/e/de9h3nzNRu');
        expect(results[0].label, 'Putarin \u2014 720p Sub Indo');
        expect(results[1].embedUrl, 'https://putarin.biz/e/abc123');
        expect(results[1].label, 'Putarin mirror');
      },
    );
  });

  group('ServerTabExtractor formGet embeds (Ngefilm/DutaMovie)', () {
    test('fetches ?player=N tabs and collects player iframes only', () async {
      final dio = Dio();
      const chapterUrl = 'https://new39.ngefilm.site/omega-2026/';
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            final u = options.uri.toString();
            if (u == chapterUrl) {
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: '''
                    <ul class="muvipro-player-tabs">
                      <li><a href="?player=1">Server Morencius</a></li>
                      <li><a href="?player=2">Server Abyss</a></li>
                    </ul>
                  ''',
                ),
              );
            }
            if (u == '$chapterUrl?player=1') {
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: '''
                    <iframe src="https://www.googletagmanager.com/ns.html?id=GTM-X"></iframe>
                    <iframe src="https://morencius.com/embed/omega"></iframe>
                  ''',
                ),
              );
            }
            if (u == '$chapterUrl?player=2') {
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: '<iframe src="https://player.abyssplayer.com/embed/omega"></iframe>',
                ),
              );
            }
            return handler.resolve(
              Response(requestOptions: options, statusCode: 404),
            );
          },
        ),
      );

      final results = await ServerTabExtractor.extractFormGetEmbeds(
        dio: dio,
        html:
            '<ul class="muvipro-player-tabs">'
            '<li><a href="?player=1">Server Morencius</a></li>'
            '<li><a href="?player=2">Server Abyss</a></li></ul>',
        chapterUrl: chapterUrl,
        config: const {
          'mode': 'formGet',
          'tabSelector': '.muvipro-player-tabs a[href]',
          'embedSelector': 'iframe[src]',
        },
      );

      expect(results, hasLength(2));
      expect(results[0].tabId, 'p1');
      expect(results[0].label, 'Server Morencius');
      expect(results[0].embedUrl, 'https://morencius.com/embed/omega');
      expect(results[1].tabId, 'p2');
      expect(results[1].embedUrl, 'https://player.abyssplayer.com/embed/omega');
    });

    test(
      'query-less Server 1 tab keeps a stable ID no other tab may take',
      () async {
        final dio = Dio();
        const chapterUrl = 'https://arringtonaccuracy.com/dreamquil-2026/';
        dio.interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              final u = options.uri.toString();
              if (u == chapterUrl) {
                return handler.resolve(
                  Response(
                    requestOptions: options,
                    statusCode: 200,
                    data: '<iframe src="https://abyss.example/e/1"></iframe>',
                  ),
                );
              }
              if (u == '$chapterUrl?player=2') {
                return handler.resolve(
                  Response(
                    requestOptions: options,
                    statusCode: 200,
                    data:
                        '<iframe src="https://morencius.example/e/2"></iframe>',
                  ),
                );
              }
              return handler.resolve(
                Response(requestOptions: options, statusCode: 404),
              );
            },
          ),
        );

        const html =
            '<ul class="muvipro-player-tabs">'
            '<li><a href="https://arringtonaccuracy.com/dreamquil-2026/">Server 1</a></li>'
            '<li><a href="https://arringtonaccuracy.com/dreamquil-2026/">Mirror 1</a></li>'
            '<li><a href="?player=2">Server 2</a></li></ul>';
        const config = {
          'mode': 'formGet',
          'tabSelector': '.muvipro-player-tabs a[href]',
          'embedSelector': 'iframe[src]',
        };

        Future<List<ServerEmbedCandidate>> run() =>
            ServerTabExtractor.extractFormGetEmbeds(
              dio: dio,
              html: html,
              chapterUrl: chapterUrl,
              config: config,
            );

        final first = await run();
        // The duplicate "Mirror 1" anchor resolves to the same canonical tab
        // URL, so it must not steal the ID or append a second candidate.
        expect(first, hasLength(2));
        expect(first[0].label, 'Server 1');
        expect(first[0].embedUrl, 'https://abyss.example/e/1');
        final server1TabId = first[0].tabId;
        expect(server1TabId, isNotEmpty);
        expect(server1TabId, isNot('p2'));
        expect(first[1].tabId, 'p2');

        // A second extraction yields the same stable IDs.
        final second = await run();
        expect(
          second.map((c) => c.tabId).toList(),
          first.map((c) => c.tabId).toList(),
        );
      },
    );
  });

  group('ServerTabExtractor default embedSelector (Item 120)', () {
    test(
      'formAjax matches data-src-only iframes without config override',
      () async {
        final dio = Dio(BaseOptions(baseUrl: 'https://lk21layarkaca21.cam'));
        final adapter = DioAdapter(dio: dio);
        const chapterUrl = 'https://lk21layarkaca21.cam/eps/sample-ep-9/';
        const html = '''
        <div id="muvipro_player_content_id" data-id="4242">
          <div id="p1" class="tab-content-ajax"></div>
        </div>
        <ul class="muvipro-player-tabs">
          <li><a href="#p1" id="player1">Server 1</a></li>
        </ul>
      ''';

        adapter.onPost(
          '/wp-admin/admin-ajax.php',
          (server) => server.reply(
            200,
            '<iframe data-src="https://player.abyssplayer.com/embed/nosrc"></iframe>',
            headers: {
              Headers.contentTypeHeader: ['text/html; charset=utf-8'],
            },
          ),
          data: {
            'action': 'muvipro_player_content',
            'tab': 'p1',
            'post_id': '4242',
          },
        );

        // No `embedSelector` key: the default must include `iframe[data-src]`.
        final results = await ServerTabExtractor.extractFormAjaxEmbeds(
          dio: dio,
          html: html,
          chapterUrl: chapterUrl,
          config: const {
            'mode': 'formAjax',
            'container': '#muvipro_player_content_id',
            'tabSelector': 'ul.muvipro-player-tabs > li > a[href]',
            'endpoint': '/wp-admin/admin-ajax.php',
            'action': 'muvipro_player_content',
          },
        );

        expect(results, hasLength(1));
        expect(
          results.single.embedUrl,
          'https://player.abyssplayer.com/embed/nosrc',
        );
      },
    );

    test(
      'formGet matches data-src-only iframes without config override',
      () async {
        final dio = Dio();
        const chapterUrl = 'https://new39.ngefilm.site/omega-2026/';
        dio.interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              if (options.uri.toString() == '$chapterUrl?player=1') {
                return handler.resolve(
                  Response(
                    requestOptions: options,
                    statusCode: 200,
                    data: '<iframe data-src="https://morencius.com/embed/nosrc"></iframe>',
                  ),
                );
              }
              return handler.resolve(
                Response(requestOptions: options, statusCode: 404),
              );
            },
          ),
        );

        // No `embedSelector` key: the default must include `iframe[data-src]`.
        final results = await ServerTabExtractor.extractFormGetEmbeds(
          dio: dio,
          html:
              '<ul class="muvipro-player-tabs">'
              '<li><a href="?player=1">Server Morencius</a></li></ul>',
          chapterUrl: chapterUrl,
          config: const {
            'mode': 'formGet',
            'tabSelector': '.muvipro-player-tabs a[href]',
          },
        );

        expect(results, hasLength(1));
        expect(results.single.embedUrl, 'https://morencius.com/embed/nosrc');
      },
    );
  });

  group('ServerTabExtractor data-src placeholder fallback (Item 120)', () {
    test('formGet falls back for empty and about:blank src', () async {
      final dio = Dio();
      const chapterUrl = 'https://new39.ngefilm.site/omega-2026/';
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            final path = options.uri.toString();
            if (path == '$chapterUrl?player=1') {
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: '<iframe src="" data-src="https://morencius.com/embed/empty"></iframe>',
                ),
              );
            }
            if (path == '$chapterUrl?player=2') {
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: '<iframe src="about:blank" data-src="https://morencius.com/embed/blank"></iframe>',
                ),
              );
            }
            return handler.resolve(
              Response(requestOptions: options, statusCode: 404),
            );
          },
        ),
      );

      final results = await ServerTabExtractor.extractFormGetEmbeds(
        dio: dio,
        html:
            '<ul class="muvipro-player-tabs">'
            '<li><a href="?player=1">Server Morencius</a></li>'
            '<li><a href="?player=2">Server Moren 2</a></li></ul>',
        chapterUrl: chapterUrl,
        config: const {
          'mode': 'formGet',
          'tabSelector': '.muvipro-player-tabs a[href]',
        },
      );

      expect(results, hasLength(2));
      expect(results[0].embedUrl, 'https://morencius.com/embed/empty');
      expect(results[1].embedUrl, 'https://morencius.com/embed/blank');
    });
  });

  group(
    'ServerTabExtractor.isUnresolvedPageCandidate subdomains (Item 120)',
    () {
      const chapterUrl = 'https://new39.ngefilm.site/omega-2026/';

      test('accepts a subdomain of a confirmed embed host', () {
        expect(
          ServerTabExtractor.isUnresolvedPageCandidate(
            embedUrl: 'https://edge1-frankfurt-sprintcdn.owphbf24.com/e/abc',
            chapterUrl: chapterUrl,
            allowedHosts: {'owphbf24.com'},
          ),
          isTrue,
        );
      });

      test('rejects suffix coincidences without a dot boundary', () {
        expect(
          ServerTabExtractor.isUnresolvedPageCandidate(
            embedUrl: 'https://eviltiktokcdn.com/e/x',
            chapterUrl: chapterUrl,
            allowedHosts: {'tiktokcdn.com'},
          ),
          isFalse,
        );
      });

      test('accepts a subdomain of the chapter host', () {
        expect(
          ServerTabExtractor.isUnresolvedPageCandidate(
            embedUrl: 'https://cdn.new39.ngefilm.site/e/x',
            chapterUrl: chapterUrl,
            allowedHosts: const {},
          ),
          isTrue,
        );
      });
    },
  );

  group('ServerTabExtractor clean labels (Item 148)', () {
    String b64(String s) => base64.encode(utf8.encode(s));

    test('captured #pembed with inline script falls back to Server 1', () {
      const chapterUrl = 'https://anisail.example/episode-1/';
      final html =
          '<div id="pembed" data-default="${b64('<iframe src="https://www.mp4upload.com/embed-abc.html"></iframe>')}">'
          '<script>var asdplaytimo = null; var asrtp = "#as-rtp-109856";</script>'
          '</div>';

      final results = ServerTabExtractor.extractBase64OptionEmbeds(
        html: html,
        chapterUrl: chapterUrl,
        config: const {},
      );

      expect(results, hasLength(1));
      expect(results.single.tabId, 'b64-0');
      expect(results.single.label, isNot(contains('asdplaytimo')));
      expect(results.single.label, isNot(contains('var ')));
      // Empty clean label -> existing host fallback (never the script text).
      expect(results.single.label, 'Mp4upload');
    });

    test('normal option labels remain unchanged', () {
      const chapterUrl = 'https://anisail.example/episode-1/';
      final html =
          '<select class="mirror">'
          '<option data-em="${b64('<iframe src="https://abyss.example/e/1"></iframe>')}">abyss 1080p</option>'
          '<option data-em="${b64('<iframe src="https://hd.example/e/2"></iframe>')}">HD-1</option>'
          '<option data-em="${b64('<iframe src="https://dodo.example/e/3"></iframe>')}">dodo 720p (sub indo)</option>'
          '</select>';

      final results = ServerTabExtractor.extractBase64OptionEmbeds(
        html: html,
        chapterUrl: chapterUrl,
        config: const {},
      );

      expect(results, hasLength(3));
      expect(results[0].label, 'abyss 1080p');
      expect(results[1].label, 'HD-1');
      expect(results[2].label, 'dodo 720p (sub indo)');
    });

    test('raw JS-like text node falls back cleanly', () {
      const chapterUrl = 'https://anisail.example/episode-1/';
      final html =
          '<select class="mirror">'
          '<option data-em="${b64('<iframe src="https://abyss.example/e/1"></iframe>')}">'
          'var x = function() { return 1; };'
          '</option>'
          '</select>';

      final results = ServerTabExtractor.extractBase64OptionEmbeds(
        html: html,
        chapterUrl: chapterUrl,
        config: const {},
      );

      expect(results, hasLength(1));
      // Empty clean label -> existing host fallback (never the JS text).
      expect(results.single.label, 'Abyss');
    });
  });

  group('ServerTabExtractor.isUnresolvedPageCandidate (A2)', () {
    const chapterUrl = 'https://new39.ngefilm.site/omega-2026/';

    test('accepts confirmed embed hosts (case-insensitive)', () {
      expect(
        ServerTabExtractor.isUnresolvedPageCandidate(
          embedUrl: 'https://HGCloud.to/e/abc',
          chapterUrl: chapterUrl,
          allowedHosts: {'hgcloud.to'},
        ),
        isTrue,
      );
    });

    test('accepts the first-party chapter host', () {
      expect(
        ServerTabExtractor.isUnresolvedPageCandidate(
          embedUrl: chapterUrl,
          chapterUrl: chapterUrl,
          allowedHosts: const {},
        ),
        isTrue,
      );
    });

    test('rejects unknown third-party hosts', () {
      expect(
        ServerTabExtractor.isUnresolvedPageCandidate(
          embedUrl: 'https://ads.example.com/e/x',
          chapterUrl: chapterUrl,
          allowedHosts: {'hgcloud.to'},
        ),
        isFalse,
      );
    });

    test('rejects non-HTTPS and userinfo URLs', () {
      expect(
        ServerTabExtractor.isUnresolvedPageCandidate(
          embedUrl: 'http://hgcloud.to/e/abc',
          chapterUrl: chapterUrl,
          allowedHosts: {'hgcloud.to'},
        ),
        isFalse,
      );
      expect(
        ServerTabExtractor.isUnresolvedPageCandidate(
          embedUrl: 'https://user:pass@hgcloud.to/e/abc',
          chapterUrl: chapterUrl,
          allowedHosts: {'hgcloud.to'},
        ),
        isFalse,
      );
      expect(
        ServerTabExtractor.isUnresolvedPageCandidate(
          embedUrl: 'not a url',
          chapterUrl: chapterUrl,
          allowedHosts: {'hgcloud.to'},
        ),
        isFalse,
      );
    });
  });

  group('ServerTabExtractor clean label budgets (Phase E P2 #8)', () {
    String b64(String s) => base64.encode(utf8.encode(s));

    test('deeply nested markup terminates via the visit budget', () {
      // 5000-deep chain inside #pembed (divs nest; <option> would not — the
      // HTML parser drops divs there per the option content model). The old
      // recursive visit() blew the call stack here. The visit budget (2048)
      // is exhausted long before the innermost text is reached, so the label
      // falls back to the embed host instead of returning the deep text.
      const depth = 5000;
      final nested = '${'<div>' * depth}Deep Server${'</div>' * depth}';
      final html =
          '<div id="pembed" data-default="${b64('<iframe src="https://abyss.example/e/1"></iframe>')}">'
          '$nested'
          '</div>';

      final results = ServerTabExtractor.extractBase64OptionEmbeds(
        html: html,
        chapterUrl: 'https://anisail.example/episode-1/',
        config: const {},
      );

      expect(results, hasLength(1));
      expect(results.single.label, 'Abyss');
    });

    test('huge sibling fan-out is bounded by the output budget', () {
      // 3000 spans x "ab " ~= 9k chars; the output budget caps at 1024
      // (reached after ~256 spans, well before the 2048 visit budget).
      // The label must be real truncated text from the FIRST spans — not
      // the host fallback (which would mean the walk starved them).
      final fanOut = List.filled(3000, '<span>ab </span>').join();
      final html =
          '<div id="pembed" data-default="${b64('<iframe src="https://abyss.example/e/1"></iframe>')}">'
          '$fanOut'
          '</div>';

      final results = ServerTabExtractor.extractBase64OptionEmbeds(
        html: html,
        chapterUrl: 'https://anisail.example/episode-1/',
        config: const {},
      );

      expect(results, hasLength(1));
      expect(results.single.label.length, lessThanOrEqualTo(1024));
      expect(results.single.label.length, greaterThan(0));
      expect(results.single.label, isNot('Abyss'));
      expect(results.single.label.startsWith('ab'), isTrue);
    });
  });
}
