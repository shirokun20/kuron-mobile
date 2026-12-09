// Phase 3: inert Yeshex-style base64 HTML shell decoding.
library;

import 'dart:convert';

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
