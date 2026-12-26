// Phase 3: inert Yeshex-style base64 HTML shell decoding.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/src/adapters/generic_scraper_adapter.dart';
import 'package:kuron_generic/src/parsers/generic_html_parser.dart';
import 'package:kuron_generic/src/adapters/generic_adapter.dart';
import 'package:kuron_generic/src/readers/base64_html_shell_decoder.dart';
import 'package:kuron_generic/src/url_builder/generic_url_builder.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

const _decodedHtml =
    '<html><body><div class="post"><a href="/manga/one">One</a></div></body></html>';

String _shell(String html) {
  final encoded = base64Encode(utf8.encode(html));
  return '<script>var a="$encoded";document.write(atob(a));</script>';
}

String _atobGzipShell(String html, {String quote = '"'}) {
  final compressed = gzip.encode(utf8.encode(html));
  final encoded = base64Encode(compressed);
  return '<script src="https://registry.npmmirror.com/pako/3.0.3/files/dist/browser/pako_inflate.umd.min.js" referrerpolicy="no-referrer"></script>'
      '<script>(function(){var s=atob($quote$encoded$quote),b=new Uint8Array(s.length);'
      'for(var i=0;i<s.length;i++)b[i]=s.charCodeAt(i);'
      'document.write(pako.inflate(b,{toText:true}))})();</script>';
}

class _CapturingLogOutput extends LogOutput {
  final List<String> lines = [];

  @override
  void output(OutputEvent event) {
    lines.addAll(event.lines);
  }
}

void main() {
  group('decodeBase64HtmlShell', () {
    test('passes plain HTML through untouched', () {
      const plain =
          '<html><body><div class="post"><a href="/m/1">T</a></div></body></html>';
      expect(decodeBase64HtmlShell(plain, maxDecodedBytes: 1024), same(plain));
    });

    test('decodes UTF-8 shell HTML including Mandarin text', () {
      const html = '<html><body><h1>测试漫画</h1><p>你好世界</p></body></html>';
      expect(
        decodeBase64HtmlShell(_shell(html), maxDecodedBytes: 1024 * 1024),
        equals(html),
      );
    });

    test('passes malformed base64 through untouched', () {
      const raw = '<script>var a="a";document.write(atob(a));</script>';
      expect(decodeBase64HtmlShell(raw, maxDecodedBytes: 1024), same(raw));
    });

    test('passes undecodable UTF-8 through untouched', () {
      final encoded = base64Encode([0xff, 0xfe, 0x00]);
      final raw = '<script>var a="$encoded";</script>';
      expect(decodeBase64HtmlShell(raw, maxDecodedBytes: 1024), same(raw));
    });

    test('passes non-HTML decodes through untouched', () {
      final encoded = base64Encode(utf8.encode('hello'));
      final raw = '<script>var a="$encoded";</script>';
      expect(decodeBase64HtmlShell(raw, maxDecodedBytes: 1024), same(raw));
    });

    test('passes oversized payloads through untouched', () {
      final shell = _shell(_decodedHtml);
      expect(decodeBase64HtmlShell(shell, maxDecodedBytes: 10), same(shell));
    });

    test('passes challenge pages through even with a shell block', () {
      final shell = _shell(_decodedHtml);
      final raw =
          '<html><head><title>Just a moment...</title></head>'
          '<body><div class="cf-challenge">$shell</div></body></html>';
      expect(
        decodeBase64HtmlShell(raw, maxDecodedBytes: 1024 * 1024),
        same(raw),
      );
    });

    test('decodes comma-delimited var a="...",b=atob(a) shell', () {
      final encoded = base64Encode(utf8.encode(_decodedHtml));
      final raw = '<script>var a="$encoded",b=atob(a);</script>';
      expect(
        decodeBase64HtmlShell(raw, maxDecodedBytes: 1024 * 1024),
        equals(_decodedHtml),
      );
    });

    test('passes empty input through', () {
      expect(decodeBase64HtmlShell('', maxDecodedBytes: 1024), isEmpty);
    });

    test('decodes Yeshex-style atob gzip+base64 pako shell', () {
      const html =
          '<!DOCTYPE html><html><head><title>Yeshex</title></head><body>'
          '<a class="module-poster-item" href="/play/1/2/3.html">测试</a>'
          '<span class="page-current">1</span>'
          '</body></html>';
      String? reason;
      final result = decodeBase64HtmlShell(
        _atobGzipShell(html),
        maxDecodedBytes: 1024 * 1024,
        onFailure: (r, {compressedBytes, decodedBytes}) => reason = r,
      );
      expect(result, equals(html));
      expect(reason, isNull);
    });

    test('decodes single-quoted atob gzip+base64 shell', () {
      const html = '<html><body><div class="post">Single</div></body></html>';
      expect(
        decodeBase64HtmlShell(
          _atobGzipShell(html, quote: "'"),
          maxDecodedBytes: 1024 * 1024,
        ),
        equals(html),
      );
    });

    test('decodes plain non-gzip atob base64 shell', () {
      final encoded = base64Encode(utf8.encode(_decodedHtml));
      final raw = '<script>(function(){var s=atob("$encoded");})();</script>';
      expect(
        decodeBase64HtmlShell(raw, maxDecodedBytes: 1024 * 1024),
        equals(_decodedHtml),
      );
    });

    test('rejects gzip zip-bomb exceeding maxDecodedBytes', () {
      // Highly compressible payload (~200 KB) compresses to < 1 KB.
      final bombHtml = '<html><body>${'A' * 200000}</body></html>';
      final raw = _atobGzipShell(bombHtml);
      String? failureReason;
      int? reportedCompressed;
      int? reportedDecoded;
      final result = decodeBase64HtmlShell(
        raw,
        maxDecodedBytes: 4096,
        onFailure: (reason, {compressedBytes, decodedBytes}) {
          failureReason = reason;
          reportedCompressed = compressedBytes;
          reportedDecoded = decodedBytes;
        },
      );
      expect(result, same(raw));
      expect(failureReason, equals('decompressed_size_limit'));
      expect(reportedCompressed, isNotNull);
      expect(reportedCompressed!, lessThan(4096));
      expect(reportedDecoded, greaterThan(4096));
    });

    test('rejects gzip payload exceeding maxCompressedBytes', () {
      final raw = _atobGzipShell(_decodedHtml);
      String? failureReason;
      final result = decodeBase64HtmlShell(
        raw,
        maxDecodedBytes: 1024 * 1024,
        maxCompressedBytes: 10,
        onFailure: (reason, {compressedBytes, decodedBytes}) {
          failureReason = reason;
        },
      );
      expect(result, same(raw));
      expect(failureReason, equals('compressed_size_limit'));
    });

    test('handles corrupted gzip payload with sanitized failure reason', () {
      // Truncated gzip header (magic bytes + garbage).
      final encoded = base64Encode([0x1f, 0x8b, 0x08, 0x00, 0xde, 0xad, 0xbe]);
      final raw = '<script>var s=atob("$encoded");</script>';
      String? failureReason;
      int? reportedCompressed;
      final result = decodeBase64HtmlShell(
        raw,
        maxDecodedBytes: 1024,
        onFailure: (reason, {compressedBytes, decodedBytes}) {
          failureReason = reason;
          reportedCompressed = compressedBytes;
        },
      );
      expect(result, same(raw));
      expect(failureReason, equals('bad_gzip'));
      expect(reportedCompressed, equals(7));
    });

    test('handles corrupted gzip body bytes with sanitized failure reason', () {
      final corrupted = List<int>.from(gzip.encode(utf8.encode(_decodedHtml)));
      corrupted[corrupted.length - 5] ^= 0xff;
      final raw = '<script>var s=atob("${base64Encode(corrupted)}");</script>';
      String? failureReason;
      final result = decodeBase64HtmlShell(
        raw,
        maxDecodedBytes: 1024,
        onFailure: (reason, {compressedBytes, decodedBytes}) {
          failureReason = reason;
        },
      );
      expect(result, same(raw));
      expect(failureReason, equals('bad_gzip'));
    });

    test(
      'handles invalid base64 inside atob with sanitized failure reason',
      () {
        const raw = '<script>var s=atob("abc");</script>';
        String? failureReason;
        final result = decodeBase64HtmlShell(
          raw,
          maxDecodedBytes: 1024,
          onFailure: (reason, {compressedBytes, decodedBytes}) {
            failureReason = reason;
          },
        );
        expect(result, same(raw));
        expect(failureReason, equals('bad_base64'));
      },
    );

    test('rejects truncated gzip trailers as bad_gzip', () {
      final full = gzip.encode(utf8.encode(_decodedHtml));
      for (final trim in [1, 4, 8]) {
        final truncated = full.sublist(0, full.length - trim);
        final raw =
            '<script>var s=atob("${base64Encode(truncated)}");</script>';
        String? failureReason;
        final result = decodeBase64HtmlShell(
          raw,
          maxDecodedBytes: 1024 * 1024,
          onFailure: (reason, {compressedBytes, decodedBytes}) {
            failureReason = reason;
          },
        );
        expect(result, same(raw), reason: 'trim=$trim');
        expect(failureReason, equals('bad_gzip'), reason: 'trim=$trim');
      }
    });

    test('accepts padded gzip base64 payload at exact maxCompressedBytes', () {
      var html = _decodedHtml;
      var compressed = gzip.encode(utf8.encode(html));
      // Ensure base64 representation carries `=` or `==` padding.
      while (compressed.length % 3 == 0) {
        html = '$html<!--x-->';
        compressed = gzip.encode(utf8.encode(html));
      }
      final encoded = base64Encode(compressed);
      expect(encoded.endsWith('='), isTrue);
      final raw = '<script>var s=atob("$encoded");</script>';
      expect(
        decodeBase64HtmlShell(
          raw,
          maxDecodedBytes: 1024 * 1024,
          maxCompressedBytes: compressed.length,
        ),
        equals(html),
      );
    });

    test('leaves full HTML page with inline atob script untouched', () {
      final encoded = base64Encode(gzip.encode(utf8.encode(_decodedHtml)));
      final fullPage =
          '<!DOCTYPE html><html><head><title>Normal</title></head>'
          '<body><main>Keep me</main>'
          '<script>var x=atob("$encoded");</script>'
          '</body></html>';
      expect(
        decodeBase64HtmlShell(fullPage, maxDecodedBytes: 1024 * 1024),
        same(fullPage),
      );
    });

    test('leaves HTML without wrapper tags untouched when trailing markup follows script', () {
      final encoded = base64Encode(gzip.encode(utf8.encode(_decodedHtml)));
      final page =
          '<script>var x=atob("$encoded");</script><main>Real content</main>';
      expect(
        decodeBase64HtmlShell(page, maxDecodedBytes: 1024 * 1024),
        same(page),
      );
    });

    test(
      'decodes legacy var a shell with JS comment longer than 2048 chars',
      () {
        final encoded = base64Encode(utf8.encode(_decodedHtml));
        final longComment = '/*${'x' * 2500}*/';
        final raw = '<script>var a="$encoded";$longComment</script>';
        expect(
          decodeBase64HtmlShell(raw, maxDecodedBytes: 1024 * 1024),
          equals(_decodedHtml),
        );
      },
    );

    test('decodes legacy var a shell with opening-tag attribute longer than 256 chars', () {
      final encoded = base64Encode(utf8.encode(_decodedHtml));
      final longAttr = 'a' * 300;
      final raw = '<script data-context="$longAttr">var a="$encoded";</script>';
      expect(
        decodeBase64HtmlShell(raw, maxDecodedBytes: 1024 * 1024),
        equals(_decodedHtml),
      );
    });
  });

  group('GenericScraperAdapter scraper.responseTransform', () {
    const baseUrl = 'https://shell.example';
    const listHtml =
        '<html><body>'
        '<div class="post"><a href="/manga/one">One</a></div>'
        '<div class="post"><a href="/manga/two">Two</a></div>'
        '</body></html>';

    Map<String, dynamic> config({required bool transform}) => {
      'source': 'shell-test',
      'baseUrl': baseUrl,
      'scraper': {
        if (transform) 'responseTransform': 'base64HtmlShell',
        'urlPatterns': {
          'home': {
            'url': '/',
            'list': {
              'container': '.post',
              'fields': {
                'id': {'selector': 'a', 'attribute': 'href'},
                'title': {'selector': 'a'},
              },
            },
          },
        },
      },
    };

    GenericScraperAdapter build(Dio dio) => GenericScraperAdapter(
      dio: dio,
      urlBuilder: const GenericUrlBuilder(baseUrl: baseUrl),
      parser: GenericHtmlParser(logger: Logger(level: Level.off)),
      logger: Logger(level: Level.off),
      sourceId: 'shell-test',
    );

    Future<AdapterSearchResult> searchHome(Dio dio, bool transform) {
      final dioAdapter = DioAdapter(
        dio: dio,
        matcher: const UrlRequestMatcher(),
      );
      dioAdapter.onGet(
        '$baseUrl/',
        (server) => server.reply(
          200,
          _shell(listHtml),
          headers: {
            Headers.contentTypeHeader: ['text/html; charset=utf-8'],
          },
        ),
      );
      return build(dio).search(
        const SearchFilter(query: '', page: 1),
        config(transform: transform),
      );
    }

    test('decodes the shell for list fetches when opted in', () async {
      final result = await searchHome(Dio(BaseOptions(baseUrl: baseUrl)), true);
      expect(result.items, hasLength(2));
      expect(result.items.map((c) => c.title), ['One', 'Two']);
    });

    test('leaves the shell unparsed without the opt-in', () async {
      final result = await searchHome(
        Dio(BaseOptions(baseUrl: baseUrl)),
        false,
      );
      expect(result.items, isEmpty);
    });

    test('logs sanitized warning when shell decoding fails without leaking payload', () async {
      final output = _CapturingLogOutput();
      final logger = Logger(
        level: Level.warning,
        printer: SimplePrinter(colors: false),
        output: output,
      );
      final dio = Dio(BaseOptions(baseUrl: baseUrl));
      final dioAdapter = DioAdapter(
        dio: dio,
        matcher: const UrlRequestMatcher(),
      );
      final badPayload = base64Encode([0x1f, 0x8b, 0x08, 0x00, 0xff, 0xee]);
      final rawBody = '<script>var s=atob("$badPayload");</script>';
      dioAdapter.onGet(
        '$baseUrl/',
        (server) => server.reply(
          200,
          rawBody,
          headers: {
            Headers.contentTypeHeader: ['text/html; charset=utf-8'],
          },
        ),
      );
      final adapter = GenericScraperAdapter(
        dio: dio,
        urlBuilder: const GenericUrlBuilder(baseUrl: baseUrl),
        parser: GenericHtmlParser(logger: Logger(level: Level.off)),
        logger: logger,
        sourceId: 'shell-test',
      );

      final cfg = config(transform: true)
        ..['baseUrl'] = '$baseUrl/secret?token=supersecret';
      final result = await adapter.search(
        const SearchFilter(query: '', page: 1),
        cfg,
      );
      expect(result.items, isEmpty);
      expect(output.lines, isNotEmpty);
      final joined = output.lines.join('\n');
      expect(joined, contains('stage=decode'));
      expect(joined, contains('reason=bad_gzip'));
      expect(joined, contains('host=shell.example'));
      expect(joined, isNot(contains('shell-test')));
      expect(joined, isNot(contains('supersecret')));
      expect(joined, isNot(contains('token=')));
      expect(joined, isNot(contains('<script')));
      expect(joined, isNot(contains(badPayload)));
    });

    test(
      'fetches chapters from urlPatterns.chapters when configured',
      () async {
        final dio = Dio(BaseOptions(baseUrl: baseUrl));
        final dioAdapter = DioAdapter(
          dio: dio,
          matcher: const UrlRequestMatcher(),
        );
        dioAdapter.onGet(
          '$baseUrl/detail/42.html',
          (server) => server.reply(
            200,
            _shell('<html><body><h1>Show</h1></body></html>'),
            headers: {
              Headers.contentTypeHeader: ['text/html; charset=utf-8'],
            },
          ),
        );
        dioAdapter.onGet(
          '$baseUrl/play/42/1/1.html',
          (server) => server.reply(
            200,
            _shell('''
<html><body>
  <div class="chpterlist">
    <div class="list"><a href="/play/42/1/1.html" class="link">Ep 1</a></div>
    <div class="list"><a href="/play/42/1/2.html" class="link">Ep 2</a></div>
  </div>
</body></html>
'''),
            headers: {
              Headers.contentTypeHeader: ['text/html; charset=utf-8'],
            },
          ),
        );

        final detailResult = await build(dio).fetchDetail('42', {
          'baseUrl': baseUrl,
          'scraper': {
            'responseTransform': 'base64HtmlShell',
            'urlPatterns': {
              'detail': '/detail/{id}.html',
              'chapters': '/play/{id}/1/1.html',
            },
            'selectors': {
              'detail': {
                'fields': {
                  'title': {'selector': 'h1', 'transform': 'cleanText'},
                },
                'chapters': {
                  'container': 'div.chpterlist div.list a.link',
                  'fields': {
                    'id': {
                      'selector': 'self',
                      'attribute': 'href',
                      'regex': r'/play/([^"?#]+)\.html',
                    },
                    'title': {'selector': 'self', 'transform': 'cleanText'},
                  },
                },
              },
            },
          },
        });

        expect(detailResult.content.title, 'Show');
        expect(detailResult.content.chapters, hasLength(2));
        expect(detailResult.content.chapters!.map((c) => c.id), [
          '42/1/1',
          '42/1/2',
        ]);
      },
    );
  });
}
