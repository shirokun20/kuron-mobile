import 'package:dio/dio.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:kuron_generic/src/readers/server_tab_extractor.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

void main() {
  group('deriveReversedDataLinkEmbedUrl (Item #246)', () {
    test('reverses token and encodes it into the template (?c= form)', () {
      // data-link stores the token string-reversed; JumpChain un-reverses
      // it and builds the lk1 wrapper. Token 'abc123' is stored '321cba'.
      final url = ServerTabExtractor.deriveReversedDataLinkEmbedUrl(
        token: '321cba',
        template: 'https://lk1.supremejav.com/supjav.php?c={token}',
      );
      expect(url, 'https://lk1.supremejav.com/supjav.php?c=abc123');
    });

    test('template param is config-chosen (?l= form also works)', () {
      final url = ServerTabExtractor.deriveReversedDataLinkEmbedUrl(
        token: '321cba',
        template: 'https://lk1.supremejav.com/supjav.php?l={token}',
      );
      expect(url, 'https://lk1.supremejav.com/supjav.php?l=abc123');
    });

    test('reserved chars in the un-reversed token are query-encoded', () {
      // Stored reversed form of 'a b&c=' is '=c&b a'.
      final url = ServerTabExtractor.deriveReversedDataLinkEmbedUrl(
        token: '=c&b a',
        template: 'https://lk1.supremejav.com/supjav.php?c={token}',
      );
      expect(url, 'https://lk1.supremejav.com/supjav.php?c=a%20b%26c%3D');
    });

    test('rejects blank and oversized tokens', () {
      const tpl = 'https://lk1.supremejav.com/supjav.php?c={token}';
      expect(
        ServerTabExtractor.deriveReversedDataLinkEmbedUrl(
          token: '   ',
          template: tpl,
        ),
        isNull,
      );
      expect(
        ServerTabExtractor.deriveReversedDataLinkEmbedUrl(
          token: 'a' * 4097,
          template: tpl,
        ),
        isNull,
      );
    });

    test('placeholder must be a single whole query value', () {
      String? derive(String tpl) =>
          ServerTabExtractor.deriveReversedDataLinkEmbedUrl(
            token: '321cba',
            template: tpl,
          );
      // In path, in host, repeated, and in fragment: all rejected.
      expect(derive('https://h.example/{token}/x?c=1'), isNull);
      expect(derive('https://{token}.example/x?c=1'), isNull);
      expect(derive('https://h.example/x?c={token}&d={token}'), isNull);
      expect(derive('https://h.example/x?c=1#{token}'), isNull);
      expect(derive('https://h.example/x?c=a{token}'), isNull);
      // Value prefix ending in '=' also rejected (first-equals rule).
      expect(derive('https://h.example/x?c=prefix={token}'), isNull);
      // Extra '?' inside the query also rejected (single query delimiter).
      expect(derive('https://h.example/x?a=prefix?c={token}'), isNull);
      expect(derive('https://h.example/x?c={token}&d=2'), isNotNull);
      // Later parameter as the whole value is fine.
      expect(
        derive('https://h.example/x?a=1&c={token}'),
        'https://h.example/x?a=1&c=abc123',
      );
      // Whole value followed by another param is fine.
      expect(
        derive('https://h.example/x?c={token}&d=2'),
        'https://h.example/x?c=abc123&d=2',
      );
    });

    test('relative template resolves against base AFTER substitution', () {
      expect(
        ServerTabExtractor.deriveReversedDataLinkEmbedUrl(
          token: '321cba',
          template: 'player.php?c={token}',
          baseUrl: 'https://supjav.com/watch/123.html',
        ),
        'https://supjav.com/watch/player.php?c=abc123',
      );
      // No base: a relative template can never become an embed URL.
      expect(
        ServerTabExtractor.deriveReversedDataLinkEmbedUrl(
          token: '321cba',
          template: 'player.php?c={token}',
        ),
        isNull,
      );
      // Relative resolution that exceeds the 4096-char output bound is rejected.
      final longBase = 'https://supjav.com/${'d' * 4060}/123.html';
      expect(
        ServerTabExtractor.deriveReversedDataLinkEmbedUrl(
          token: '321cba',
          template: 'player.php?c={token}',
          baseUrl: longBase,
        ),
        isNull,
      );
    });

    test('rejects placeholder-less, non-http, and hostless templates', () {
      expect(
        ServerTabExtractor.deriveReversedDataLinkEmbedUrl(
          token: '321cba',
          template: 'https://lk1.supremejav.com/supjav.php?c=static',
        ),
        isNull,
      );
      expect(
        ServerTabExtractor.deriveReversedDataLinkEmbedUrl(
          token: '321cba',
          template: 'ftp://lk1.supremejav.com/supjav.php?c={token}',
        ),
        isNull,
      );
      expect(
        ServerTabExtractor.deriveReversedDataLinkEmbedUrl(
          token: '321cba',
          template: 'https:///supjav.php?c={token}',
        ),
        isNull,
      );
    });
  });

  group('extractReversedDataLinkEmbeds (Item #246)', () {
    final html = '''
      <div id="vserver">
        <button class="btn-server" data-link="321cba">Server 1</button>
        <button class="btn-server" data-link="321cba">Server 1 dup</button>
        <button class="btn-server" data-link="fedcba">Server 2</button>
        <button class="btn-server">No token</button>
      </div>
    ''';
    const config = {
      'selector': '.btn-server[data-link]',
      'template': 'https://lk1.supremejav.com/supjav.php?c={token}',
    };

    test('derives deduped candidates in document order', () {
      final out = ServerTabExtractor.extractReversedDataLinkEmbeds(
        html: html,
        chapterUrl: 'https://supjav.com/123.html',
        config: config,
      );
      expect(out.map((c) => c.embedUrl).toList(), [
        'https://lk1.supremejav.com/supjav.php?c=abc123',
        'https://lk1.supremejav.com/supjav.php?c=abcdef',
      ]);
      expect(out.map((c) => c.ordinal).toList(), [0, 1]);
    });

    test('empty without selector or template placeholder', () {
      expect(
        ServerTabExtractor.extractReversedDataLinkEmbeds(
          html: html,
          chapterUrl: 'https://supjav.com/123.html',
          config: const {'template': 'https://h/x?c={token}'},
        ),
        isEmpty,
      );
      expect(
        ServerTabExtractor.extractReversedDataLinkEmbeds(
          html: html,
          chapterUrl: 'https://supjav.com/123.html',
          config: const {'selector': '.btn-server[data-link]'},
        ),
        isEmpty,
      );
    });

    test('maxOptions bounds the candidate count', () {
      final out = ServerTabExtractor.extractReversedDataLinkEmbeds(
        html: html,
        chapterUrl: 'https://supjav.com/123.html',
        config: {...config, 'maxOptions': 1},
      );
      expect(out, hasLength(1));
    });

    test('excludeEmbedPatterns drops derived candidates', () {
      final out = ServerTabExtractor.extractReversedDataLinkEmbeds(
        html: html,
        chapterUrl: 'https://supjav.com/123.html',
        config: {
          ...config,
          'excludeEmbedPatterns': ['c=abc123'],
        },
      );
      expect(out.map((c) => c.embedUrl).toList(), [
        'https://lk1.supremejav.com/supjav.php?c=abcdef',
      ]);
    });
  });

  group('fallbackPageUrl with reversedDataLinkOptions (Item #247)', () {
    const baseUrl = 'https://supjav.test';
    const chapterId = '12345.html';
    const chapterUrl = '$baseUrl/$chapterId';
    const reversedCfg = {
      'selector': '.btn-server[data-link]',
      'template': 'https://lk1.supremejav.com/supjav.php?l={token}',
    };

    Future<({ChapterData chapter, List<String> sniffedUrls})> fetch(
      String html,
      Map<String, dynamic> video,
    ) async {
      final sniffedUrls = <String>[];
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              expect(options.uri.toString(), chapterUrl);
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
        sourceId: 'supjav-test',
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
              sniffedUrls.add(url);
              return [];
            },
      );
      final chapter = await adapter.fetchChapterImages(chapterId, {
        'source': 'supjav-test',
        'schemaVersion': '2.0',
        'baseUrl': baseUrl,
        'features': {'reader': true},
        'scraper': {
          'urlPatterns': {'chapter': '/{id}'},
          'selectors': {
            'reader': {'video': video},
          },
        },
      });
      expect(chapter, isNotNull);
      return (chapter: chapter!, sniffedUrls: sniffedUrls);
    }

    test('reversedDataLinkOptions-only candidate is sniffed while fallbackPage stays workingUrl', () async {
      const html = '''
          <div id="vserver">
            <button class="btn-server" data-link="321cba">EVS</button>
          </div>
        ''';
      final result = await fetch(html, {
        'mode': 'webviewSniff',
        'fallbackToPage': true,
        'reversedDataLinkOptions': reversedCfg,
      });
      expect(
        result.sniffedUrls,
        contains('https://lk1.supremejav.com/supjav.php?l=abc123'),
      );
      expect(result.chapter.fallbackPageUrl, chapterUrl);
    });

    test(
      'regular inline embed candidate preserves _preferFallbackPage behavior',
      () async {
        const html = '''
          <script>var embed = "https://player.example/embed/abc";</script>
        ''';
        final result = await fetch(html, {
          'mode': 'webviewSniff',
          'fallbackToPage': true,
          'inlineEmbedPattern': r'(https://player\.example/embed/[a-z0-9]+)',
        });
        expect(
          result.chapter.fallbackPageUrl,
          'https://player.example/embed/abc',
        );
      },
    );

    test('mixed reversed + regular candidates use regular candidate for fallbackPage', () async {
      const html = '''
          <div id="vserver">
            <button class="btn-server" data-link="321cba">EVS</button>
          </div>
          <script>var embed = "https://player.example/embed/regular";</script>
        ''';
      final result = await fetch(html, {
        'mode': 'webviewSniff',
        'fallbackToPage': true,
        'inlineEmbedPattern': r'(https://player\.example/embed/[a-z0-9]+)',
        'reversedDataLinkOptions': reversedCfg,
      });
      expect(
        result.sniffedUrls,
        containsAll([
          'https://player.example/embed/regular',
          'https://lk1.supremejav.com/supjav.php?l=abc123',
        ]),
      );
      expect(
        result.chapter.fallbackPageUrl,
        'https://player.example/embed/regular',
      );
    });

    test('mixed reversed + multiple abyss-only regular candidates keep workingUrl as fallbackPage', () async {
      const html = '''
          <div id="vserver">
            <button class="btn-server" data-link="321cba">EVS</button>
          </div>
          <script>
            var e1 = "https://short.abyss.example/embed/one";
            var e2 = "https://short.abyss.example/embed/two";
          </script>
        ''';
      final result = await fetch(html, {
        'mode': 'webviewSniff',
        'fallbackToPage': true,
        'inlineEmbedPattern':
            r'(https://short\.abyss\.example/embed/[a-z0-9]+)',
        'reversedDataLinkOptions': reversedCfg,
      });
      expect(
        result.sniffedUrls,
        containsAll([
          'https://short.abyss.example/embed/one',
          'https://short.abyss.example/embed/two',
          'https://lk1.supremejav.com/supjav.php?l=abc123',
        ]),
      );
      expect(result.chapter.fallbackPageUrl, chapterUrl);
    });
  });
}
