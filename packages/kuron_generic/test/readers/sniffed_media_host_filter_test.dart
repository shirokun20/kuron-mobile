import 'package:kuron_generic/src/readers/embed_host_extractor.dart';
import 'package:test/test.dart';

void main() {
  group('EmbedHostExtractor.isSniffedMediaHostAllowed', () {
    const allowed = ['eporner.com', 'cdn.example.com'];

    test('exact and subdomain hosts pass', () {
      expect(
        EmbedHostExtractor.isSniffedMediaHostAllowed(
          'https://eporner.com/video/1.mp4',
          allowed,
        ),
        isTrue,
      );
      expect(
        EmbedHostExtractor.isSniffedMediaHostAllowed(
          'https://edge1.cdn.example.com/v.m3u8',
          allowed,
        ),
        isTrue,
      );
    });

    test('lookalike and foreign hosts are rejected', () {
      expect(
        EmbedHostExtractor.isSniffedMediaHostAllowed(
          'https://evileporner.com/v.mp4',
          allowed,
        ),
        isFalse,
      );
      expect(
        EmbedHostExtractor.isSniffedMediaHostAllowed(
          'https://eporner.com.evil.example/v.mp4',
          allowed,
        ),
        isFalse,
      );
      expect(
        EmbedHostExtractor.isSniffedMediaHostAllowed(
          'https://ads.foreign.example/v.mp4',
          allowed,
        ),
        isFalse,
      );
    });

    test('userinfo is rejected outright', () {
      expect(
        EmbedHostExtractor.isSniffedMediaHostAllowed(
          'https://eporner.com@evil.example/v.mp4',
          allowed,
        ),
        isFalse,
      );
      expect(
        EmbedHostExtractor.isSniffedMediaHostAllowed(
          'https://user@eporner.com/v.mp4',
          allowed,
        ),
        isFalse,
      );
    });

    test('non-http(s) schemes and malformed ports are rejected', () {
      for (final url in [
        'ftp://eporner.com/v.mp4',
        'file:///eporner.com/v.mp4',
        'eporner.com/v.mp4',
        '//eporner.com/v.mp4',
        'https://eporner.com:99999/v.mp4',
        'https://eporner.com:-1/v.mp4',
        'https://eporner.com:abc/v.mp4',
        'https://eporner.com:/v.mp4',
        'javascript://eporner.com/%0aalert(1)',
      ]) {
        expect(
          EmbedHostExtractor.isSniffedMediaHostAllowed(url, allowed),
          isFalse,
          reason: url,
        );
      }
      // Explicit valid ports still pass.
      expect(
        EmbedHostExtractor.isSniffedMediaHostAllowed(
          'https://eporner.com:443/v.mp4',
          allowed,
        ),
        isTrue,
      );
      expect(
        EmbedHostExtractor.isSniffedMediaHostAllowed(
          'http://eporner.com:8080/v.mp4',
          allowed,
        ),
        isTrue,
      );
    });

    test('empty allow-list is permissive (backward compat)', () {
      expect(
        EmbedHostExtractor.isSniffedMediaHostAllowed(
          'https://anything.example/v.mp4',
          const [],
        ),
        isTrue,
      );
    });

    test('malformed/hostless URLs are rejected when allow-list non-empty', () {
      expect(
        EmbedHostExtractor.isSniffedMediaHostAllowed('not a url', allowed),
        isFalse,
      );
      expect(
        EmbedHostExtractor.isSniffedMediaHostAllowed(
          '/relative/v.mp4',
          allowed,
        ),
        isFalse,
      );
      expect(
        EmbedHostExtractor.isSniffedMediaHostAllowed('', allowed),
        isFalse,
      );
    });

    test('blank/malformed allow-list entries are ignored (all invalid = permissive)', () {
      expect(
        EmbedHostExtractor.isSniffedMediaHostAllowed(
          'https://anything.example/v.mp4',
          const [
            '',
            '  ',
            'http://eporner.com/x',
            '*',
            'bad_host!',
            'eporner.com:8080',
            'eporner.com/path',
          ],
        ),
        isTrue,
      );
    });

    test('valid entries still enforce when mixed with invalid ones', () {
      expect(
        EmbedHostExtractor.isSniffedMediaHostAllowed(
          'https://foreign.example/v.mp4',
          const ['junk!!', 'eporner.com'],
        ),
        isFalse,
      );
      expect(
        EmbedHostExtractor.isSniffedMediaHostAllowed(
          'https://eporner.com/v.mp4',
          const ['junk!!', 'eporner.com'],
        ),
        isTrue,
      );
    });

    test('uppercase schemes are accepted case-insensitively', () {
      expect(
        EmbedHostExtractor.isSniffedMediaHostAllowed(
          'HTTPS://EPORNER.COM/v.mp4',
          allowed,
        ),
        isTrue,
      );
      expect(
        EmbedHostExtractor.isSniffedMediaHostAllowed(
          'HtTp://eporner.com/v.mp4',
          allowed,
        ),
        isTrue,
      );
    });

    test(
      'raw authority must match parsed host (no encoded-authority smuggling)',
      () {
        expect(
          EmbedHostExtractor.isSniffedMediaHostAllowed(
            'https://eporner%2ecom/v.mp4',
            allowed,
          ),
          isFalse,
        );
        expect(
          EmbedHostExtractor.isSniffedMediaHostAllowed(
            'https://eporner.com%3a443/v.mp4',
            allowed,
          ),
          isFalse,
        );
      },
    );

    test('entries are normalized (case, dot prefix, trailing dot)', () {
      expect(
        EmbedHostExtractor.isSniffedMediaHostAllowed(
          'https://EPORNER.COM/v.mp4',
          const ['.Eporner.com.'],
        ),
        isTrue,
      );
    });
  });
}
