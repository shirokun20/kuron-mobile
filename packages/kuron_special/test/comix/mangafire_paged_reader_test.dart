import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_special/src/comix/comix_adapter.dart';
import 'package:kuron_special/src/webview_proxy/webview_proxy_engine.dart';
import 'package:logger/logger.dart';

// Node fixture test for the MangaFire v2 paged reader
// (`reader--paged` + `.reader-swiper`, chapter 607kn43 of w1q37).
//
// The generated WebView script is executed against a stub DOM that models
// the live mf24 bundle: one slide holding two numbered images, later slides
// lazy (empty until the script's normal navigation activates them), and a
// trailing `.reader-swiper__end` slide that must yield no image.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Same capture contract as _mangafireChapterImages for /api/v2/chapters/.
  String buildReaderScript() => buildApiCaptureScript(
    payloadKey: '__mfPagesPayload',
    passPayloadName: 'passP',
    captureTestJs: 'parsed && ((parsed.data && parsed.data.pages) || (parsed.result && parsed.result.pages) || (Array.isArray(parsed.items) && parsed.items.length > 0 && typeof parsed.items[0].url === "string"))',
    apiPathMarker: '/api/v2/chapters/',
    renderedPayloadJs: mangaFireRenderedReaderJs,
  );

  Future<Map<String, dynamic>> runScenario(String scenario) async {
    // `flutter test` runs from the repo root; the harness lives in this
    // package next to this test.
    final harness = File(
      'packages/kuron_special/test/comix/fixtures/mangafire_paged_reader_harness.js',
    );
    expect(harness.existsSync(), isTrue, reason: 'harness missing');
    final dir = await Directory.systemTemp.createTemp('mf_paged_reader');
    final scriptFile = File('${dir.path}/script.js');
    await scriptFile.writeAsString(buildReaderScript());
    final result = await Process.run('node', [
      harness.path,
      scriptFile.path,
      scenario,
    ]);
    expect(result.exitCode, 0, reason: 'node harness failed: ${result.stderr}');
    return jsonDecode(result.stdout as String) as Map<String, dynamic>;
  }

  List<String> pageUrls(Map<String, dynamic> payload) {
    final data = payload['data'] as Map<String, dynamic>;
    final pages = data['pages'] as Map<String, dynamic>;
    return (pages['items'] as List)
        .map((e) => (e as Map<String, dynamic>)['url'] as String)
        .toList();
  }

  test('paged reader collects every image once in page order', () async {
    final out = await runScenario('full');
    expect(out['captured'], isTrue, reason: 'script settled nothing');
    final payload = out['payload'] as Map<String, dynamic>;
    expect(payload['_mfPagedPartial'], isNull);
    expect(pageUrls(payload), [
      'https://cdn.example/p1.jpg',
      'https://cdn.example/p2.jpg',
      'https://cdn.example/p3.jpg',
      'https://cdn.example/p4.jpg',
      'https://cdn.example/p5.jpg',
    ]);
  });

  test('ending slide yields no image', () async {
    final out = await runScenario('full');
    final payload = out['payload'] as Map<String, dynamic>;
    // The harness end slide only carries a non-page decoy; the strictest
    // assertion is the exact 5 page URLs, plus no extras.
    expect(pageUrls(payload), hasLength(5));
    expect(
      pageUrls(payload).every((u) => u.startsWith('https://cdn.example/p')),
      isTrue,
    );
  });

  test('partial collection does not settle successfully', () async {
    final out = await runScenario('partial');
    expect(out['captured'], isFalse, reason: 'partial run must not settle');
    expect(out['payload'], isNull);
  });

  test('distinct numbered pages may share one URL', () async {
    final out = await runScenario('dupurl');
    expect(out['captured'], isTrue, reason: 'shared URL dropped a page');
    expect(pageUrls(out['payload'] as Map<String, dynamic>), [
      'https://cdn.example/shared.jpg',
      'https://cdn.example/shared.jpg',
      'https://cdn.example/p3.jpg',
      'https://cdn.example/p4.jpg',
      'https://cdn.example/p5.jpg',
    ]);
  });

  test('steps forward instead of re-clicking the active segment', () async {
    final out = await runScenario('reclick');
    expect(out['captured'], isTrue, reason: 'delayed page never collected');
    expect(pageUrls(out['payload'] as Map<String, dynamic>), hasLength(5));
    // Page 4 renders only on revisit: one step-forward plus at most two
    // jumps (no spin on the already-active segment).
    expect(out['arrowClicks'] as int, greaterThanOrEqualTo(1));
    final segClicks = (out['segClicks'] as Map).cast<String, int>();
    expect(segClicks['3–4'] ?? 0, lessThanOrEqualTo(2));
  });

  test('zero collected images still surface a partial error', () async {
    final out = await runScenario('empty');
    expect(out['captured'], isTrue, reason: 'empty run must surface an error');
    final payload = out['payload'] as Map<String, dynamic>;
    final partial = payload['_mfPagedPartial'] as Map<String, dynamic>?;
    expect(partial, isNotNull);
    expect(partial!['expected'], 5);
    expect(partial['have'], 0);
    expect(partial['missing'], [1, 2, 3, 4, 5]);
    expect(pageUrls(payload), isEmpty);
  });

  test('keyboard fallback collects all pages without segments', () async {
    final out = await runScenario('nokeys');
    expect(
      out['captured'],
      isTrue,
      reason: 'keyboard fallback settled nothing',
    );
    expect(pageUrls(out['payload'] as Map<String, dynamic>), [
      'https://cdn.example/p1.jpg',
      'https://cdn.example/p2.jpg',
      'https://cdn.example/p3.jpg',
      'https://cdn.example/p4.jpg',
      'https://cdn.example/p5.jpg',
    ]);
  });

  test('stalled pages surface missing-page diagnostics', () async {
    final out = await runScenario('stall');
    expect(out['captured'], isTrue, reason: 'stall must surface an error');
    final payload = out['payload'] as Map<String, dynamic>;
    final partial = payload['_mfPagedPartial'] as Map<String, dynamic>?;
    expect(partial, isNotNull);
    expect(partial!['expected'], 5);
    expect(partial['have'], 4);
    expect(partial['missing'], [5]);
    expect(pageUrls(payload), hasLength(4));
  });

  test('strip reader path still captures (regression)', () async {
    final out = await runScenario('strip');
    expect(out['captured'], isTrue, reason: 'strip fallback broke');
    final payload = out['payload'] as Map<String, dynamic>;
    expect(pageUrls(payload), [
      'https://cdn.example/s0.jpg',
      'https://cdn.example/s1.jpg',
    ]);
  });

  group('adapter surfaces the paged-reader partial as an error', () {
    const config = {
      'source': 'mangafire',
      'baseUrl': 'https://mangafire.to',
      'api': {
        'enabled': true,
        'endpoints': {'images': '/api/v2/chapters/{chapterId}'},
      },
    };
    const channel = MethodChannel('kuron_native');
    late ComixAdapter adapter;

    setUp(() {
      adapter = ComixAdapter(
        dio: Dio()..httpClientAdapter = _ReaderShellClient(),
        engine: WebViewProxyEngine(
          sourceHost: 'mangafire.to',
          allowedHosts: mangafireAllowedHosts,
          logger: Logger(level: Level.off),
        ),
        logger: Logger(level: Level.off),
        defaultBaseUrl: 'https://mangafire.to',
        defaultSourceId: 'mangafire',
        originKind: 'mangafire',
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            expect(call.method, 'runProxyWebView');
            final partial = {
              'data': {
                'pages': {
                  'items': [
                    {'url': 'https://cdn.example/p1.jpg'},
                    {'url': 'https://cdn.example/p2.jpg'},
                    {'url': 'https://cdn.example/p3.jpg'},
                    {'url': 'https://cdn.example/p4.jpg'},
                  ],
                },
              },
              '_mfPagedPartial': {
                'expected': 5,
                'have': 4,
                'missing': [5],
                'slides': 3,
                'clicks': 6,
              },
            };
            return jsonEncode({
              'payload': jsonEncode(partial),
              'material': null,
            });
          });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('partial payload throws with the missing page', () {
      expect(
        adapter.fetchChapterImages('607kn43:w1q37', config),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            allOf(contains('4 of 5'), contains('5')),
          ),
        ),
      );
    });
  });
}

class _ReaderShellClient implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async =>
      ResponseBody.fromString('<html><head></head><body></body></html>', 200);

  @override
  void close({bool force = false}) {}
}
