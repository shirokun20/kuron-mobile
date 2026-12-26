import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_special/src/comix/comix_adapter.dart';
import 'package:kuron_special/src/comix/comix_alt_host_fallback.dart';
import 'package:kuron_special/src/comix/comix_cipher.dart';
import 'package:kuron_special/src/comix/comix_site_key.dart';
import 'package:kuron_special/src/comix/comix_source_factory.dart';
import 'package:kuron_special/src/webview_proxy/webview_proxy_engine.dart';
import 'package:logger/logger.dart';

class _RecordingAdapter implements HttpClientAdapter {
  _RecordingAdapter(this._responder);

  final Future<ResponseBody> Function(RequestOptions options) _responder;
  final List<RequestOptions> requests = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    return _responder(options);
  }

  @override
  void close({bool force = false}) {}
}

class _FakeCookieEngine extends WebViewProxyEngine {
  _FakeCookieEngine({
    required this.cookies,
    this.fakeCipher,
    super.sourceHost = 'comix.li',
  }) : super(
         allowedHosts: comixAllowedHosts,
         logger: Logger(level: Level.off),
       );

  String cookies;
  ComixCipher? fakeCipher;
  final List<String> readCookieUrls = [];
  String? lastSiteKeyUserAgent;

  @override
  ComixCipher? get cipher => fakeCipher;

  @override
  bool get hasCipher => fakeCipher != null;

  @override
  void resetCipher() => fakeCipher = null;

  @override
  Future<String> readCookies(String url) async {
    readCookieUrls.add(url);
    return cookies;
  }

  @override
  Future<ComixSiteKeyMaterial?> readSiteKey({
    required String baseUrl,
    required String scriptSource,
    String? buildId,
    required String userAgent,
    Duration timeout = const Duration(seconds: 15),
    CancelToken? cancelToken,
  }) async {
    lastSiteKeyUserAgent = userAgent;
    return null;
  }
}

ResponseBody _jsonBody(Object data, [int status = 200]) =>
    ResponseBody.fromString(
      jsonEncode(data),
      status,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );

ComixSiteKeyMaterial _validSiteKeyMaterial() => ComixSiteKeyMaterial(
  kid: 'k1',
  material: Uint8List(ComixSiteKeyMaterial.expectedMaterialLength),
  buildId: 'deadbeef',
);

ComixCipher _validCipher() => ComixCipher(
  CipherMaterial(
    sboxes: List.generate(3, (_) => List.generate(256, (i) => i)),
    keys: List.generate(3, (_) => List.filled(24, 1)),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('kuron_native');
  const baseUrl = 'https://comix.li';
  const rawConfig = {'source': 'comix', 'baseUrl': baseUrl};
  const kuronUa = 'Kuron/unknown (+https://github.com/shirokun20/nhasixapp)';
  const kuronVersionUa =
      'Kuron/0.10.0+40 (+https://github.com/shirokun20/nhasixapp)';

  Map<String, dynamic>? lastWebViewCall;

  setUp(() {
    lastWebViewCall = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'runProxyWebView') {
            lastWebViewCall = Map<String, dynamic>.from(call.arguments as Map);
            return jsonEncode({'payload': '[]', 'material': null});
          }
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('resolveBrowserUserAgent never returns empty or Kuron/* UA', () {
    expect(
      ComixAdapter.resolveBrowserUserAgent(null),
      comixDefaultBrowserUserAgent,
    );
    expect(
      ComixAdapter.resolveBrowserUserAgent(''),
      comixDefaultBrowserUserAgent,
    );
    expect(
      ComixAdapter.resolveBrowserUserAgent(kuronUa),
      comixDefaultBrowserUserAgent,
    );
    expect(
      ComixAdapter.resolveBrowserUserAgent(kuronVersionUa),
      comixDefaultBrowserUserAgent,
    );
    const customChrome = 'Mozilla/5.0 Chrome/131.0 Mobile Safari/537.36';
    expect(ComixAdapter.resolveBrowserUserAgent(customChrome), customChrome);
  });

  test(
    'siteKey signed chapter request attaches Cookie and browser UA',
    () async {
      final recorder = _RecordingAdapter(
        (_) async => _jsonBody({
          'result': {
            'items': <Object>[],
            'pagination': {'last_page': 1},
          },
        }),
      );
      final dio = Dio(BaseOptions(headers: {'User-Agent': kuronUa}))
        ..httpClientAdapter = recorder;
      final engine = _FakeCookieEngine(cookies: 'cf_clearance=abc123; sid=xyz');
      engine.setSiteKey(_validSiteKeyMaterial());
      final adapter = ComixAdapter(
        dio: dio,
        engine: engine,
        logger: Logger(level: Level.off),
        defaultBaseUrl: baseUrl,
      );

      await adapter.fetchChapters('dwzjk-test', rawConfig);

      expect(engine.readCookieUrls, [baseUrl]);
      expect(recorder.requests, hasLength(1));
      final headers = recorder.requests.single.headers;
      expect(headers['Cookie'], 'cf_clearance=abc123; sid=xyz');
      expect(headers['User-Agent'], comixDefaultBrowserUserAgent);
      expect(headers['User-Agent'].toString(), isNot(contains('Kuron/')));
    },
  );

  test('legacy cipher signed request attaches Cookie and browser UA', () async {
    final recorder = _RecordingAdapter(
      (_) async => _jsonBody({
        'result': {
          'items': <Object>[],
          'pagination': {'last_page': 1},
        },
      }),
    );
    final dio = Dio(BaseOptions(headers: {'User-Agent': kuronVersionUa}))
      ..httpClientAdapter = recorder;
    final engine = _FakeCookieEngine(
      cookies: 'cf_clearance=legacy99',
      fakeCipher: _validCipher(),
    );
    final adapter = ComixAdapter(
      dio: dio,
      engine: engine,
      logger: Logger(level: Level.off),
      defaultBaseUrl: baseUrl,
    );

    await adapter.fetchChapters('dwzjk-legacy', rawConfig);

    expect(engine.readCookieUrls, [baseUrl]);
    expect(recorder.requests, hasLength(1));
    final headers = recorder.requests.single.headers;
    expect(headers['Cookie'], 'cf_clearance=legacy99');
    expect(headers['User-Agent'], comixDefaultBrowserUserAgent);
    expect(headers['User-Agent'].toString(), isNot(contains('Kuron/')));
  });

  test('_webViewChapterList HTML GET attaches Cookie and browser UA, passes browser UA to WebView', () async {
    final recorder = _RecordingAdapter(
      (_) async => ResponseBody.fromString(
        '<html><head><script type="module" src="/dist/main-a1b2.js"></script></head></html>',
        200,
      ),
    );
    final dio = Dio(BaseOptions(headers: {'User-Agent': kuronUa}))
      ..httpClientAdapter = recorder;
    final engine = _FakeCookieEngine(cookies: 'cf_clearance=tier2token');
    final adapter = ComixAdapter(
      dio: dio,
      engine: engine,
      logger: Logger(level: Level.off),
      defaultBaseUrl: baseUrl,
    );

    await adapter.fetchChapters('dwzjk-tier2', rawConfig);

    expect(engine.readCookieUrls, [baseUrl]);
    expect(recorder.requests, hasLength(1));
    final headers = recorder.requests.single.headers;
    expect(headers['Cookie'], 'cf_clearance=tier2token');
    expect(headers['User-Agent'], comixDefaultBrowserUserAgent);
    expect(lastWebViewCall?['userAgent'], comixDefaultBrowserUserAgent);
    expect(lastWebViewCall?['userAgent'].toString(), isNot(contains('Kuron/')));
  });

  test('omits Cookie header when cookie jar is empty', () async {
    final recorder = _RecordingAdapter(
      (_) async => ResponseBody.fromString('<html></html>', 200),
    );
    final dio = Dio(BaseOptions(headers: {'User-Agent': kuronUa}))
      ..httpClientAdapter = recorder;
    final engine = _FakeCookieEngine(cookies: '');
    final adapter = ComixAdapter(
      dio: dio,
      engine: engine,
      logger: Logger(level: Level.off),
      defaultBaseUrl: baseUrl,
    );

    await adapter.fetchChapters('dwzjk-empty', rawConfig);

    expect(recorder.requests.single.headers.containsKey('Cookie'), isFalse);
    expect(
      recorder.requests.single.headers['User-Agent'],
      comixDefaultBrowserUserAgent,
    );
  });

  test(
    'refreshComixSiteKey attaches Cookie and browser UA on all fetches',
    () async {
      final recorder = _RecordingAdapter((options) async {
        final path = options.uri.path;
        if (path == '' || path == '/') {
          return ResponseBody.fromString(
            '<html><script src="/dist/main-deadbeef-1.js"></script></html>',
            200,
          );
        }
        if (path == '/dist/main-deadbeef-1.js') {
          return ResponseBody.fromString('import "./secure-abc123.js";', 200);
        }
        return ResponseBody.fromString('export const k = 1;', 200);
      });
      final dio = Dio(BaseOptions(headers: {'User-Agent': kuronUa}))
        ..httpClientAdapter = recorder;
      final engine = _FakeCookieEngine(cookies: 'cf_clearance=refresh1');

      await refreshComixSiteKey(
        dio: dio,
        engine: engine,
        baseUrl: baseUrl,
        logger: Logger(level: Level.off),
      );

      expect(engine.readCookieUrls, [baseUrl]);
      expect(recorder.requests, hasLength(3));
      for (final req in recorder.requests) {
        expect(req.headers['Cookie'], 'cf_clearance=refresh1');
        expect(req.headers['User-Agent'], comixDefaultBrowserUserAgent);
        expect(req.headers['User-Agent'].toString(), isNot(contains('Kuron/')));
      }
      expect(engine.lastSiteKeyUserAgent, comixDefaultBrowserUserAgent);
    },
  );

  test(
    'refreshComixSiteKey strips Cookie for cross-origin script URLs',
    () async {
      final recorder = _RecordingAdapter((options) async {
        if (options.uri.host == 'comix.li') {
          return ResponseBody.fromString(
            '<html><script src="https://cdn.other.example/dist/main-deadbeef-1.js"></script></html>',
            200,
          );
        }
        if (options.uri.path.contains('main-deadbeef')) {
          return ResponseBody.fromString('import "./secure-abc123.js";', 200);
        }
        return ResponseBody.fromString('export const k = 1;', 200);
      });
      final dio = Dio(BaseOptions(headers: {'User-Agent': kuronUa}))
        ..httpClientAdapter = recorder;
      final engine = _FakeCookieEngine(cookies: 'cf_clearance=secret');

      await refreshComixSiteKey(
        dio: dio,
        engine: engine,
        baseUrl: baseUrl,
        logger: Logger(level: Level.off),
      );

      expect(recorder.requests, hasLength(3));
      expect(recorder.requests[0].headers['Cookie'], 'cf_clearance=secret');
      expect(recorder.requests[1].headers.containsKey('Cookie'), isFalse);
      expect(recorder.requests[2].headers.containsKey('Cookie'), isFalse);
      for (final req in recorder.requests) {
        expect(req.headers['User-Agent'], comixDefaultBrowserUserAgent);
      }
    },
  );

  test(
    'ComixAltHostFallbackInterceptor strips Cookie on fallback host',
    () async {
      final recorder = _RecordingAdapter((options) async {
        if (options.uri.host == 'origin.example') {
          return ResponseBody.fromString('fail', 503);
        }
        return ResponseBody.fromString('ok', 200);
      });
      final dio = Dio()..httpClientAdapter = recorder;
      dio.interceptors.add(ComixAltHostFallbackInterceptor(dio));

      final res = await dio.get<String>(
        'https://origin.example/img.jpg',
        options: Options(
          headers: {'Cookie': 'cf_clearance=secret', 'Referer': baseUrl},
          extra: {
            ComixAltHostFallbackInterceptor.altHostsExtraKey: [
              'cdn.fallback.example',
            ],
          },
        ),
      );

      expect(res.statusCode, 200);
      expect(recorder.requests, hasLength(2));
      expect(recorder.requests[1].uri.host, 'cdn.fallback.example');
      expect(recorder.requests[1].headers.containsKey('Cookie'), isFalse);
      expect(recorder.requests[1].headers.containsKey('cookie'), isFalse);
      expect(recorder.requests[1].headers.containsKey('Referer'), isFalse);
    },
  );

  test('fetchDetail attaches Cookie and browser UA', () async {
    final recorder = _RecordingAdapter(
      (_) async => ResponseBody.fromString(
        '<html><script id="initial-data" type="application/json">'
        '{"queries":{"[\\"detail\\",\\"dwzjk\\"]":{"hid":"dwzjk","title":"Test"}}}'
        '</script></html>',
        200,
      ),
    );
    final dio = Dio(BaseOptions(headers: {'User-Agent': kuronUa}))
      ..httpClientAdapter = recorder;
    final engine = _FakeCookieEngine(cookies: 'cf_clearance=detail1');
    final adapter = ComixAdapter(
      dio: dio,
      engine: engine,
      logger: Logger(level: Level.off),
      defaultBaseUrl: baseUrl,
    );

    await adapter.fetchDetail('dwzjk-test', rawConfig);

    expect(engine.readCookieUrls, [baseUrl]);
    expect(recorder.requests, hasLength(1));
    expect(recorder.requests.single.headers['Cookie'], 'cf_clearance=detail1');
    expect(
      recorder.requests.single.headers['User-Agent'],
      comixDefaultBrowserUserAgent,
    );
  });

  test('_webViewChapterList preserves exact URI (port + query) on 403 CF HTML and 302 WAF redirect', () async {
    const portBase = 'https://comix.li:8443';
    final cfRecorder = _RecordingAdapter(
      (_) async => ResponseBody.fromString(
        '<html><title>Just a moment...</title><div>cf-browser-verification</div></html>',
        403,
      ),
    );
    final cfAdapter = ComixAdapter(
      dio: Dio(BaseOptions(headers: {'User-Agent': kuronUa}))
        ..httpClientAdapter = cfRecorder,
      engine: _FakeCookieEngine(cookies: ''),
      logger: Logger(level: Level.off),
      defaultBaseUrl: portBase,
    );

    await expectLater(
      () => cfAdapter.fetchChapters('dwzjk-cf?page=2&lang=en', const {
        'source': 'comix',
        'baseUrl': portBase,
      }),
      throwsA(
        isA<WebViewChallengeException>()
            .having(
              (e) => e.challengePath,
              'challengePath',
              '$portBase/title/dwzjk-cf?page=2&lang=en',
            )
            .having(
              (e) => e.pageUrl,
              'pageUrl',
              '$portBase/title/dwzjk-cf?page=2&lang=en',
            )
            .having(
              (e) => e.userAgent,
              'userAgent',
              comixDefaultBrowserUserAgent,
            ),
      ),
    );

    const wafRedirect =
        'https://challenge.example:8443/@waf/challenge?rt=abc&from=title';
    final redirectRecorder = _RecordingAdapter(
      (_) async => ResponseBody.fromString(
        '',
        302,
        headers: {
          'location': [wafRedirect],
        },
      ),
    );
    final redirectAdapter = ComixAdapter(
      dio: Dio(BaseOptions(headers: {'User-Agent': kuronUa}))
        ..httpClientAdapter = redirectRecorder,
      engine: _FakeCookieEngine(cookies: ''),
      logger: Logger(level: Level.off),
      defaultBaseUrl: baseUrl,
    );

    await expectLater(
      () => redirectAdapter.fetchChapters('dwzjk-302', rawConfig),
      throwsA(
        isA<WebViewChallengeException>().having(
          (e) => e.challengePath,
          'challengePath',
          wafRedirect,
        ),
      ),
    );
  });

  test('signed 403 CF HTML preserves exact URI for both siteKey and legacy cipher', () async {
    const portBase = 'https://comix.li:8443';
    const cfHtml =
        '<html><title>Just a moment...</title><div>cf-browser-verification</div></html>';

    Uri? siteKeyReqUri;
    final siteKeyEngine = _FakeCookieEngine(cookies: 'cf_clearance=old')
      ..setSiteKey(_validSiteKeyMaterial());
    final siteKeyAdapter = ComixAdapter(
      dio: Dio(BaseOptions(headers: {'User-Agent': kuronUa}))
        ..httpClientAdapter = _RecordingAdapter((options) async {
          siteKeyReqUri = options.uri;
          return ResponseBody.fromString(cfHtml, 403);
        }),
      engine: siteKeyEngine,
      logger: Logger(level: Level.off),
      defaultBaseUrl: portBase,
    );

    await expectLater(
      () => siteKeyAdapter.fetchChapters('dwzjk-sk403', const {
        'source': 'comix',
        'baseUrl': portBase,
      }),
      throwsA(
        isA<WebViewChallengeException>()
            .having(
              (e) => e.challengePath,
              'challengePath',
              predicate<String>((v) => v == siteKeyReqUri.toString()),
            )
            .having(
              (e) => e.userAgent,
              'userAgent',
              comixDefaultBrowserUserAgent,
            ),
      ),
    );

    Uri? legacyReqUri;
    final legacyEngine = _FakeCookieEngine(
      cookies: 'cf_clearance=old',
      fakeCipher: _validCipher(),
    );
    final legacyAdapter = ComixAdapter(
      dio: Dio(BaseOptions(headers: {'User-Agent': kuronUa}))
        ..httpClientAdapter = _RecordingAdapter((options) async {
          legacyReqUri = options.uri;
          return ResponseBody.fromString(cfHtml, 403);
        }),
      engine: legacyEngine,
      logger: Logger(level: Level.off),
      defaultBaseUrl: portBase,
    );

    await expectLater(
      () => legacyAdapter.fetchChapters('dwzjk-lg403', const {
        'source': 'comix',
        'baseUrl': portBase,
      }),
      throwsA(
        isA<WebViewChallengeException>()
            .having(
              (e) => e.challengePath,
              'challengePath',
              predicate<String>((v) => v == legacyReqUri.toString()),
            )
            .having(
              (e) => e.userAgent,
              'userAgent',
              comixDefaultBrowserUserAgent,
            ),
      ),
    );
  });

  test('_webViewChapterList follows legitimate 3xx redirect and scopes Cookie on cross-origin hop', () async {
    final recorder = _RecordingAdapter((options) async {
      if (options.uri.host == 'comix.li') {
        return ResponseBody.fromString(
          '',
          302,
          headers: {
            'location': ['https://mirror.example/title/dwzjk-canon'],
          },
        );
      }
      return ResponseBody.fromString(
        '<html><head><script type="module" src="/dist/main-a1b2.js"></script></head></html>',
        200,
      );
    });
    final adapter = ComixAdapter(
      dio: Dio(BaseOptions(headers: {'User-Agent': kuronUa}))
        ..httpClientAdapter = recorder,
      engine: _FakeCookieEngine(cookies: 'cf_clearance=secret'),
      logger: Logger(level: Level.off),
      defaultBaseUrl: baseUrl,
    );

    await adapter.fetchChapters('dwzjk-old', rawConfig);

    expect(recorder.requests, hasLength(2));
    expect(recorder.requests[0].headers['Cookie'], 'cf_clearance=secret');
    expect(recorder.requests[1].uri.host, 'mirror.example');
    expect(recorder.requests[1].headers.containsKey('Cookie'), isFalse);
    expect(
      lastWebViewCall?['pageUrl'],
      'https://mirror.example/title/dwzjk-canon',
    );
  });
}
