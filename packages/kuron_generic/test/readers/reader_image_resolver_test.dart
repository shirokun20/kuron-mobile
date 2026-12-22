import 'package:html/parser.dart' show parse;
import 'package:kuron_generic/src/parsers/generic_html_parser.dart';
import 'package:kuron_generic/src/readers/reader_image_resolver.dart';
import 'package:kuron_generic/src/url_builder/generic_url_builder.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

ReaderImageResolver _resolver() => ReaderImageResolver(
  urlBuilder: const GenericUrlBuilder(baseUrl: 'https://example.com'),
  parser: GenericHtmlParser(logger: Logger(level: Level.off)),
  logger: Logger(level: Level.off),
  sourceId: 'test',
);

void main() {
  group('ReaderImageResolver pure modes', () {
    test('decodeBase64 round-trips padded input, null on garbage', () {
      final r = _resolver();
      expect(r.decodeBase64('aGVsbG8='), 'hello');
      expect(r.decodeBase64('!!!not-base64!!!'), isNull);
    });

    test('extractChapterVideoUrls keeps tokenized trailing-slash media URL', () {
      final r = _resolver();
      const html =
          '<script>var u="https://hentai-moon.com/get_file/1/abc/4294.mp4/?v-acctoken=xyz";</script>';
      expect(r.extractChapterVideoUrls(html), [
        'https://hentai-moon.com/get_file/1/abc/4294.mp4/?v-acctoken=xyz',
      ]);
      expect(
        r.extractChapterVideoUrls(
          '<a href="https://cdn.example.com/clip.mp4?token=xyz">x</a>',
        ),
        ['https://cdn.example.com/clip.mp4?token=xyz'],
      );
    });

    test(
      'extractChapterVideoUrls rejects .mp4.html / .mp4foo (no truncation)',
      () {
        final r = _resolver();
        expect(
          r.extractChapterVideoUrls(
            '<a href="https://a/v/clip.mp4.html">x</a>',
          ),
          isEmpty,
        );
        expect(
          r.extractChapterVideoUrls(
            '<script>var u="https://a/v/clip.mp4foo";</script>',
          ),
          isEmpty,
        );
        expect(
          r.extractChapterVideoUrls(
            '<a href="https://a/v/clip.mp4foo?x=1">x</a>',
          ),
          isEmpty,
        );
        expect(
          r.extractChapterVideoUrls(
            '<a href="https://a/v/clip.m3u8.html">x</a>',
          ),
          isEmpty,
        );
      },
    );

    test(
      'extractChapterVideoUrls accepts bare ext / trailing slash / query forms',
      () {
        final r = _resolver();
        expect(
          r.extractChapterVideoUrls('<a href="https://a/v/clip.mp4">x</a>'),
          ['https://a/v/clip.mp4'],
        );
        expect(
          r.extractChapterVideoUrls('<a href="https://a/v/clip.mp4/">x</a>'),
          ['https://a/v/clip.mp4/'],
        );
        expect(
          r.extractChapterVideoUrls(
            '<a href="https://a/v/master.m3u8?token=1">x</a>',
          ),
          ['https://a/v/master.m3u8?token=1'],
        );
        expect(
          r.extractChapterVideoUrls('<a href="https://a/v/manifest.mpd">x</a>'),
          ['https://a/v/manifest.mpd'],
        );
        expect(
          r.extractChapterVideoUrls(
            '<a href="https://a/v/clip.webm/?v-acctoken=xyz">x</a>',
          ),
          ['https://a/v/clip.webm/?v-acctoken=xyz'],
        );
      },
    );

    test(
      'extractChapterVideoUrls parenthesized delimiters stay out of the match',
      () {
        final r = _resolver();
        expect(r.extractChapterVideoUrls('("https://a/v/clip.mp4?t=1")'), [
          'https://a/v/clip.mp4?t=1',
        ]);
        expect(r.extractChapterVideoUrls('(https://a/v/clip.mp4)'), [
          'https://a/v/clip.mp4',
        ]);
        expect(
          r.extractChapterVideoUrls('["https://a/v/clip.mp4/?v-acctoken=xyz"]'),
          ['https://a/v/clip.mp4/?v-acctoken=xyz'],
        );
      },
    );

    test(
      'extractChapterVideoUrls preserves balanced parens in path and query',
      () {
        final r = _resolver();
        expect(
          r.extractChapterVideoUrls('<a href="https://a/v/clip(1).mp4">x</a>'),
          ['https://a/v/clip(1).mp4'],
        );
        expect(
          r.extractChapterVideoUrls(
            '<a href="https://a/v/clip.mp4?t=a(b)c">x</a>',
          ),
          ['https://a/v/clip.mp4?t=a(b)c'],
        );
        expect(r.extractChapterVideoUrls('("https://a/v/clip.mp4?t=a(b)c")'), [
          'https://a/v/clip.mp4?t=a(b)c',
        ]);
        expect(
          r.extractChapterVideoUrls(
            '<a href="https://a/v/clip.mp4?t=1&u=(x)">x</a>',
          ),
          ['https://a/v/clip.mp4?t=1&u=(x)'],
        );
      },
    );

    test('extractChapterVideoUrls dotted non-media token yields nothing', () {
      final r = _resolver();
      final dotted = List.filled(400, 'seg').join('.');
      expect(
        r.extractChapterVideoUrls('<a href="https://a/$dotted.html">x</a>'),
        isEmpty,
      );
      expect(
        r.extractChapterVideoUrls('<a href="https://a/$dotted.mp4foo">x</a>'),
        isEmpty,
      );
    });

    test('decodeMaybeBase64Url passes https through, decodes, drops junk', () {
      final r = _resolver();
      expect(r.decodeMaybeBase64Url('https://a/1.jpg'), 'https://a/1.jpg');
      expect(r.decodeMaybeBase64Url('aGVsbG8='), isNull);
      expect(r.decodeMaybeBase64Url('!!!'), isNull);
    });

    test('inferImageExtension defaults and detects', () {
      final r = _resolver();
      expect(r.inferImageExtension(null), 'jpg');
      expect(r.inferImageExtension(''), 'jpg');
      expect(r.inferImageExtension('https://h/p/x.PNG?q=1'), 'png');
      expect(r.inferImageExtension('https://h/p/12t.webp'), 'webp');
    });

    test('hentaifox builder maps per-page extensions', () {
      final r = _resolver();
      expect(
        r.buildHentaiFoxImageUrlsFromSample(
          'https://h1.hentaifox.com/img/1.jpg',
          3,
          {2: 'webp'},
        ),
        [
          'https://h1.hentaifox.com/img/1.jpg',
          'https://h1.hentaifox.com/img/2.webp',
          'https://h1.hentaifox.com/img/3.jpg',
        ],
      );
      expect(r.buildHentaiFoxImageUrlsFromSample('', 3, {}), isEmpty);
      expect(
        r.buildHentaiFoxImageUrlsFromSample('https://h/i.jpg', 0, {}),
        isEmpty,
      );
    });

    test('hentaifox extensions parse g_th map', () {
      final r = _resolver();
      expect(
        r.extractHentaiFoxExtensionsByPage(
          '<script>var g_th = '
          '\$.parseJSON(\'{"1":"j,x","2":"w,y"}\');</script>',
        ),
        {1: 'jpg', 2: 'webp'},
      );
      expect(r.extractHentaiFoxExtensionsByPage(''), isEmpty);
      expect(r.extractHentaiFoxExtensionsByPage('<html></html>'), isEmpty);
    });

    test('script slides extract https items, [] without marker', () {
      final r = _resolver();
      expect(
        r.extractScriptSlidesImageUrls(
          '<script>slides_p_path = [\'https://a/1.jpg\'];</script>',
        ),
        ['https://a/1.jpg'],
      );
      expect(r.extractScriptSlidesImageUrls('<html></html>'), isEmpty);
    });

    test('preview CDN scan dedups hencover urls', () {
      final r = _resolver();
      const html =
          'a https://hencover.xyz/preview/x.jpg b '
          'https://hencover.xyz/preview/x.jpg';
      expect(r.extractPreviewCdnImageUrls(html), [
        'https://hencover.xyz/preview/x.jpg',
      ]);
      expect(r.extractPreviewCdnImageUrls('nothing'), isEmpty);
    });

    test('sanitize strips quotes, fixes hosts, resolves, upgrades', () {
      final r = _resolver();
      expect(r.sanitizeImageUrl('"https://a/1.jpg"'), 'https://a/1.jpg');
      expect(r.sanitizeImageUrl(r'https:\/\/a\/1.jpg'), 'https://a/1.jpg');
      expect(
        r.sanitizeImageUrl('//cdn.example.com/1.jpg'),
        'https://cdn.example.com/1.jpg',
      );
      expect(
        r.sanitizeImageUrl('/images/node/1.avif'),
        'https://example.com/images/node/1.avif',
      );
      expect(
        r.sanitizeImageUrl('http://example.com/1.jpg'),
        'https://example.com/1.jpg',
      );
      // Different host over http stays untouched.
      expect(
        r.sanitizeImageUrl('http://other.com/1.jpg'),
        'http://other.com/1.jpg',
      );
    });

    test('sanitize encodes literal spaces so cache keys align', () {
      final r = _resolver();
      expect(
        r.sanitizeImageUrl('https://s1.hendata.com/a b/c d.jpg'),
        'https://s1.hendata.com/a%20b/c%20d.jpg',
      );
      expect(
        r.sanitizeImageUrl('https://s1.hendata.com/a%20b/c%20d.jpg'),
        'https://s1.hendata.com/a%20b/c%20d.jpg',
      );
    });

    test('normalize expands json arrays and dedups', () {
      final r = _resolver();
      expect(
        r.normalizeChapterImageUrls([
          '["https://a/1.jpg"]',
          'https://a/1.jpg',
          '',
        ]),
        ['https://a/1.jpg'],
      );
      expect(r.normalizeChapterImageUrls([]), isEmpty);
    });

    test('magnet links extract as stream targets, never page images', () {
      final r = _resolver();
      const magnet = 'magnet:?xt=urn:btih:ABCDEF1234567890&dn=episode+12';
      expect(
        r.extractChapterVideoUrls(
          '<a href="$magnet">torrent</a> '
          '<video><source src="https://a/v/clip.mp4"></video>',
        ),
        ['https://a/v/clip.mp4', magnet],
      );
      expect(r.extractChapterVideoUrls('no streams here'), isEmpty);
      // A magnet harvested by a broad image selector is not a page image.
      expect(r.normalizeChapterImageUrls([magnet]), isEmpty);
      // Sanitizing never rewrites the magnet scheme or host.
      expect(r.sanitizeImageUrl(magnet), magnet);
    });

    test('isMagnetUri matches scheme only, tolerates case and space', () {
      expect(
        ReaderImageResolver.isMagnetUri('magnet:?xt=urn:btih:ABCDEF1234567890'),
        isTrue,
      );
      expect(
        ReaderImageResolver.isMagnetUri('  MAGNET:?xt=urn:btih:abc'),
        isTrue,
      );
      expect(ReaderImageResolver.isMagnetUri('https://a/v/clip.mp4'), isFalse);
      expect(ReaderImageResolver.isMagnetUri(''), isFalse);
    });

    test('decodeChaoticPayload null without key or push', () {
      final r = _resolver();
      expect(r.decodeChaoticPayload('<html></html>', key: null), isNull);
      expect(r.decodeChaoticPayload('<html></html>', key: ''), isNull);
      expect(
        r.decodeChaoticPayload('<html><body>no push</body></html>', key: 'k'),
        isNull,
      );
    });

    test('ajax fields honor required vs optional', () {
      final r = _resolver();
      final doc = parse(
        '<html><body><img id="cap" src="tok123"></body></html>',
      );
      expect(
        r.extractAjaxRequestFields(
          readerDocument: doc,
          requestConfig: {
            'must': {
              'cap': {
                'selector': '#missing',
                'attribute': 'src',
                'required': true,
              },
            },
          },
          fieldGroup: 'must',
        ),
        isNull,
      );
      expect(
        r.extractAjaxRequestFields(
          readerDocument: doc,
          requestConfig: {
            'cap': {
              'cap': {'selector': '#cap', 'attribute': 'src', 'required': true},
              'fixed': 'const-value',
            },
          },
          fieldGroup: 'cap',
        ),
        {'cap': 'tok123', 'fixed': 'const-value'},
      );
    });
  });
}
