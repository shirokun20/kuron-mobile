import 'package:dio/dio.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

/// Referer policy regression tests.
///
/// comix image CDNs (`rxn.*`) answer 403 to ANY Referer, so the download
/// path must omit Referer/Origin exactly like the reader's
/// `ComixImageHeaderInterceptor` does. `omitImageReferer` is the contract
/// `DownloadBloc` consults before injecting dynamic referer/origin.
///
/// Counter-case: mangafire's CDN (`mfcdn1.xyz`) REQUIRES a mangafire.to
/// Referer (live-proven via curl: no-Referer → 403, with-Referer → 200),
/// so it must be excluded from the strip.
void main() {
  GenericHttpSource sourceFor(String id) => GenericHttpSource(
    rawConfig: {'source': id, 'baseUrl': 'https://$id.to'},
    dio: Dio(),
    logger: Logger(level: Level.off),
  );

  group('omitImageReferer policy', () {
    test('comix strips referer — headers carry no Referer/Origin', () {
      final source = sourceFor('comix');
      expect(source.omitImageReferer, isTrue);

      final headers = source.getImageDownloadHeaders(
        imageUrl: 'https://rxn.example.site/hi/abc123',
      );
      expect(headers.keys.any((k) => k.toLowerCase() == 'referer'), isFalse);
      expect(headers.keys.any((k) => k.toLowerCase() == 'origin'), isFalse);
    });

    test('mangafire keeps referer — its CDN requires it', () {
      final source = sourceFor('mangafire');
      expect(source.omitImageReferer, isFalse);

      final headers = source.getImageDownloadHeaders(
        imageUrl: 'https://o48.mfcdn1.xyz/mf/abc123/h/p.jpg',
      );
      expect(headers.keys.any((k) => k.toLowerCase() == 'referer'), isTrue);
    });

    test('other sources keep referer behavior', () {
      final source = sourceFor('hitomi');
      expect(source.omitImageReferer, isFalse);
    });
  });

  group('bypass cookie miss diagnostic', () {
    test('warns once per host with host-only fields, headers unchanged', () {
      final lines = <String>[];
      final source = GenericHttpSource(
        rawConfig: {
          'source': 'mitaku',
          'baseUrl': 'https://mitaku.net',
          'network': {
            'headers': {'User-Agent': 'ConfigUA'},
          },
        },
        dio: Dio(),
        logger: Logger(level: Level.all, output: _CaptureOutput(lines)),
        bypassCookieProvider: (_) => null,
        bypassUaProvider: (_) => null,
      );

      const imageUrl =
          'https://mitaku.net/wp-content/uploads/2026/12/TokimekiBunny-Boosette-Cover.jpg';
      final first = source.getImageDownloadHeaders(imageUrl: imageUrl);
      final second = source.getImageDownloadHeaders(imageUrl: imageUrl);

      expect(first.containsKey('Cookie'), isFalse);
      expect(second.containsKey('Cookie'), isFalse);
      final misses = lines
          .where((l) => l.contains('image bypass cookie miss'))
          .toList();
      expect(misses, hasLength(1));
      expect(misses.single, contains('host=mitaku.net'));
      expect(misses.single, contains('hasBypassUa=false'));
      // Sanitized: never the image path or filename.
      expect(misses.single, isNot(contains('TokimekiBunny')));
      expect(misses.single, isNot(contains('wp-content')));
    });

    test('seeded bypass cookie suppresses the miss warning', () {
      final lines = <String>[];
      final source = GenericHttpSource(
        rawConfig: {'source': 'mitaku', 'baseUrl': 'https://mitaku.net'},
        dio: Dio(),
        logger: Logger(level: Level.all, output: _CaptureOutput(lines)),
        bypassCookieProvider: (_) => 'cf_clearance=seeded',
        bypassUaProvider: (_) => 'WebViewUA',
      );

      final headers = source.getImageDownloadHeaders(
        imageUrl: 'https://mitaku.net/wp-content/uploads/x.jpg',
      );
      expect(headers['Cookie'], contains('cf_clearance=seeded'));
      expect(headers['User-Agent'], 'WebViewUA');
      expect(
        lines.where((l) => l.contains('image bypass cookie miss')),
        isEmpty,
      );
    });
  });
}

class _CaptureOutput implements LogOutput {
  _CaptureOutput(this.lines);

  final List<String> lines;

  @override
  Future<void> init() async {}

  @override
  Future<void> destroy() async {}

  @override
  void output(OutputEvent event) {
    lines.add(event.lines.join('\n'));
  }
}
