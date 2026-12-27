import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_special/src/comix/comix_adapter.dart';
import 'package:kuron_special/src/comix/comix_network.dart';
import 'package:kuron_special/src/comix/comix_site_key.dart';
import 'package:kuron_special/src/webview_proxy/webview_proxy_engine.dart';
import 'package:logger/logger.dart';

class _StubHttpAdapter implements HttpClientAdapter {
  _StubHttpAdapter(this._responder);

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

class _FakeBrowseEngine extends WebViewProxyEngine {
  _FakeBrowseEngine()
    : super(
        sourceHost: 'comix.li',
        allowedHosts: comixAllowedHosts,
        logger: Logger(level: Level.off),
      );

  int runInWebViewCalls = 0;
  String? lastInitScript;

  @override
  Future<String> readCookies(String url) async => '';

  @override
  Future<String> runInWebView({
    required String pageUrl,
    required String html,
    required String userAgent,
    String? initializationScript,
    List<String>? extraAllowedHosts,
    required String Function(String passPayloadName, String rejectName)
    buildScript,
    CancelToken? cancelToken,
    bool extendDeadlineOnApiTraffic = false,
  }) async {
    runInWebViewCalls++;
    lastInitScript = initializationScript;
    throw StateError('runInWebView must not be called in fast-fail/warm paths');
  }
}

ResponseBody _plainBody(String data, [int status = 200]) =>
    ResponseBody.fromString(
      data,
      status,
      headers: {
        Headers.contentTypeHeader: ['text/html; charset=utf-8'],
      },
    );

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

void main() {
  const baseUrl = 'https://comix.li';
  const rawConfig = {'source': 'comix', 'baseUrl': baseUrl};
  const filter = SearchFilter(query: 'the honor student');

  group('ComixAdapter._mangaListFromBrowse fast-fail & warm refresh', () {
    test('403 Cloudflare HTML throws WebViewChallengeException without Tier-3 WebView', () async {
      final dio = Dio(BaseOptions(baseUrl: baseUrl));
      dio.httpClientAdapter = _StubHttpAdapter((options) async {
        if (options.uri.path == '/api/v1/manga') {
          return _jsonBody({'error': 'missing_token'}, 403);
        }
        return _plainBody(
          '<html><title>Just a moment...</title><div id="cf-chl-widget"></div></html>',
          403,
        );
      });
      final engine = _FakeBrowseEngine();
      final adapter = ComixAdapter(
        dio: dio,
        engine: engine,
        logger: Logger(level: Level.off),
        defaultBaseUrl: baseUrl,
      );

      await expectLater(
        adapter.search(filter, rawConfig),
        throwsA(isA<WebViewChallengeException>()),
      );
      expect(engine.runInWebViewCalls, 0);
    });

    test('redirect to /@waf/challenge throws WebViewChallengeException without Tier-3 WebView', () async {
      final dio = Dio(BaseOptions(baseUrl: baseUrl));
      dio.httpClientAdapter = _StubHttpAdapter((options) async {
        if (options.uri.path == '/api/v1/manga') {
          return _jsonBody({'error': 'missing_token'}, 403);
        }
        return ResponseBody.fromString(
          '',
          302,
          headers: {
            'location': ['/@waf/challenge?next=/browse'],
          },
        );
      });
      final engine = _FakeBrowseEngine();
      final adapter = ComixAdapter(
        dio: dio,
        engine: engine,
        logger: Logger(level: Level.off),
        defaultBaseUrl: baseUrl,
      );

      await expectLater(
        adapter.search(filter, rawConfig),
        throwsA(
          isA<WebViewChallengeException>().having(
            (e) => e.challengePath,
            'challengePath',
            contains('/@waf/challenge'),
          ),
        ),
      );
      expect(engine.runInWebViewCalls, 0);
    });

    test('cold keyword search calls refreshSiteKey once before Tier-1 and avoids Tier-3', () async {
      var refreshCalls = 0;
      final dio = Dio(BaseOptions(baseUrl: baseUrl));
      dio.httpClientAdapter = _StubHttpAdapter((options) async {
        if (options.uri.path == '/api/v1/manga') {
          return _jsonBody({
            'result': {
              'items': [
                {
                  'manga_id': 123,
                  'hash_id': 'abc',
                  'title': 'The Honor Student',
                  'slug': 'abc-the-honor-student',
                  'poster': {'large': 'https://comix.li/c.jpg'},
                },
              ],
              'pagination': {'page': 1, 'last_page': 1, 'total': 1},
            },
          });
        }
        return _plainBody('<html></html>', 200);
      });
      final engine = _FakeBrowseEngine();
      final adapter = ComixAdapter(
        dio: dio,
        engine: engine,
        logger: Logger(level: Level.off),
        defaultBaseUrl: baseUrl,
        refreshSiteKey: () async {
          refreshCalls++;
          return _validSiteKeyMaterial();
        },
      );

      final result = await adapter.search(filter, rawConfig);
      expect(refreshCalls, 1);
      expect(engine.hasSiteKey, isTrue);
      expect(engine.runInWebViewCalls, 0);
      expect(result.items, hasLength(1));
    });

    test('multi-hop redirect ending in /@waf/challenge throws without following WAF hop', () async {
      final requestedPaths = <String>[];
      final dio = Dio(BaseOptions(baseUrl: baseUrl));
      dio.httpClientAdapter = _StubHttpAdapter((options) async {
        requestedPaths.add(options.uri.path);
        if (options.uri.path == '/api/v1/manga') {
          return _jsonBody({'error': 'missing_token'}, 403);
        }
        if (options.uri.path == '/browse') {
          return ResponseBody.fromString(
            '',
            302,
            headers: {
              'location': ['/browse-v2'],
            },
          );
        }
        if (options.uri.path == '/browse-v2') {
          return ResponseBody.fromString(
            '',
            302,
            headers: {
              'location': ['/@waf/challenge?next=/browse-v2'],
            },
          );
        }
        return _plainBody('<html>should never fetch</html>', 200);
      });
      final engine = _FakeBrowseEngine();
      final adapter = ComixAdapter(
        dio: dio,
        engine: engine,
        logger: Logger(level: Level.off),
        defaultBaseUrl: baseUrl,
      );

      await expectLater(
        adapter.search(filter, rawConfig),
        throwsA(
          isA<WebViewChallengeException>().having(
            (e) => e.challengePath,
            'challengePath',
            contains('/@waf/challenge'),
          ),
        ),
      );
      expect(requestedPaths, isNot(contains('/@waf/challenge')));
      expect(engine.runInWebViewCalls, 0);
    });

    test('concurrent cold keyword searches share one refreshSiteKey and cancelled waiter exits early', () async {
      var refreshCalls = 0;
      final gate = Completer<ComixSiteKeyMaterial?>();
      final dio = Dio(BaseOptions(baseUrl: baseUrl));
      dio.httpClientAdapter = _StubHttpAdapter((options) async {
        if (options.uri.path == '/api/v1/manga') {
          return _jsonBody({
            'result': {
              'items': [
                {
                  'manga_id': 123,
                  'hash_id': 'abc',
                  'title': 'The Honor Student',
                  'slug': 'abc-the-honor-student',
                  'poster': {'large': 'https://comix.li/c.jpg'},
                },
              ],
              'pagination': {'page': 1, 'last_page': 1, 'total': 1},
            },
          });
        }
        return _plainBody('<html></html>', 200);
      });
      final engine = _FakeBrowseEngine();
      final adapter = ComixAdapter(
        dio: dio,
        engine: engine,
        logger: Logger(level: Level.off),
        defaultBaseUrl: baseUrl,
        refreshSiteKey: () {
          refreshCalls++;
          return gate.future;
        },
      );

      final cancelToken = CancelToken();
      final first = adapter.search(filter, rawConfig, cancelToken: cancelToken);
      final second = adapter.search(filter, rawConfig);
      await Future<void>.delayed(Duration.zero);

      cancelToken.cancel('superseded');
      await expectLater(
        first,
        throwsA(
          isA<DioException>().having(
            (e) => e.type,
            'type',
            DioExceptionType.cancel,
          ),
        ),
      );

      gate.complete(_validSiteKeyMaterial());
      final result = await second;
      expect(refreshCalls, 1);
      expect(result.items, hasLength(1));
      expect(engine.runInWebViewCalls, 0);
    });

    test('stalled refreshSiteKey clears shared slot on timeout so next search retries', () async {
      var refreshCalls = 0;
      final dio = Dio(BaseOptions(baseUrl: baseUrl));
      dio.httpClientAdapter = _StubHttpAdapter((options) async {
        if (options.uri.path == '/api/v1/manga') {
          return _jsonBody({
            'result': {
              'items': [
                {
                  'manga_id': 123,
                  'hash_id': 'abc',
                  'title': 'The Honor Student',
                  'slug': 'abc-the-honor-student',
                  'poster': {'large': 'https://comix.li/c.jpg'},
                },
              ],
              'pagination': {'page': 1, 'last_page': 1, 'total': 1},
            },
          });
        }
        return _plainBody('<html></html>', 200);
      });
      final engine = _FakeBrowseEngine();
      final adapter = ComixAdapter(
        dio: dio,
        engine: engine,
        logger: Logger(level: Level.off),
        defaultBaseUrl: baseUrl,
        siteKeyRefreshTimeout: const Duration(milliseconds: 50),
        refreshSiteKey: () {
          refreshCalls++;
          if (refreshCalls == 1) {
            return Completer<ComixSiteKeyMaterial?>().future;
          }
          return Future.value(_validSiteKeyMaterial());
        },
      );

      await expectLater(adapter.search(filter, rawConfig), throwsStateError);
      expect(refreshCalls, 1);
      expect(engine.runInWebViewCalls, 1);

      final second = await adapter.search(filter, rawConfig);
      expect(refreshCalls, 2);
      expect(second.items, hasLength(1));
      expect(engine.runInWebViewCalls, 1);
    });

    test('503 Cloudflare challenge throws immediately, retry challenge propagates, plain 503 retries', () async {
      var mode = 'challenge';
      var browseAttempts = 0;
      final dio = Dio(BaseOptions(baseUrl: baseUrl));
      dio.interceptors.add(ComixRetryInterceptor(dio));
      dio.httpClientAdapter = _StubHttpAdapter((options) async {
        if (options.uri.path == '/api/v1/manga') {
          return _jsonBody({'error': 'missing_token'}, 403);
        }
        browseAttempts++;
        if (mode == 'challenge' ||
            (mode == 'plain_then_challenge' && browseAttempts >= 2)) {
          return _plainBody(
            '<html><title>Just a moment...</title><div id="cf-chl-widget"></div></html>',
            503,
          );
        }
        return _plainBody('<html>Service Unavailable</html>', 503);
      });
      final engine = _FakeBrowseEngine();
      final adapter = ComixAdapter(
        dio: dio,
        engine: engine,
        logger: Logger(level: Level.off),
        defaultBaseUrl: baseUrl,
      );

      // Immediate 503 challenge: single attempt, no retry delay.
      await expectLater(
        adapter.search(filter, rawConfig),
        throwsA(isA<WebViewChallengeException>()),
      );
      expect(browseAttempts, 1);
      expect(engine.runInWebViewCalls, 0);

      // Plain 503 followed by 503 challenge on retry: propagates challenge.
      mode = 'plain_then_challenge';
      browseAttempts = 0;
      await expectLater(
        adapter.search(filter, rawConfig),
        throwsA(isA<WebViewChallengeException>()),
      );
      expect(browseAttempts, 2);
      expect(engine.runInWebViewCalls, 0);

      // Ordinary 503 on every attempt: preserves bounded retries.
      mode = 'plain';
      browseAttempts = 0;
      await expectLater(
        adapter.search(filter, rawConfig),
        throwsA(
          isA<DioException>().having(
            (e) => e.response?.statusCode,
            'statusCode',
            503,
          ),
        ),
      );
      expect(browseAttempts, greaterThan(1));
      expect(engine.runInWebViewCalls, 0);
    });

    test('raw filter content_rating escapes HTML script delimiters in initializationScript', () async {
      final dio = Dio(BaseOptions(baseUrl: baseUrl));
      dio.httpClientAdapter = _StubHttpAdapter((options) async {
        if (options.uri.path == '/api/v1/manga') {
          return _jsonBody({'error': 'missing_token'}, 403);
        }
        return _plainBody('<html></html>', 200);
      });
      final engine = _FakeBrowseEngine();
      final adapter = ComixAdapter(
        dio: dio,
        engine: engine,
        logger: Logger(level: Level.off),
        defaultBaseUrl: baseUrl,
      );
      const injectedFilter = SearchFilter(
        query: 'raw:keyword=test&content_rating=%3C%2Fscript%3E%3Cscript%3Ealert(1)%3C%2Fscript%3E',
      );

      await expectLater(
        adapter.search(injectedFilter, rawConfig),
        throwsStateError,
      );
      expect(engine.lastInitScript, isNotNull);
      expect(engine.lastInitScript, isNot(contains('</script>')));
      expect(engine.lastInitScript, contains(r'\u003c/script\u003e'));
    });

    test('redirect changing content_rating cannot override original URL rating or inject JS', () async {
      final dio = Dio(BaseOptions(baseUrl: baseUrl));
      dio.httpClientAdapter = _StubHttpAdapter((options) async {
        if (options.uri.path == '/api/v1/manga') {
          return _jsonBody({'error': 'missing_token'}, 403);
        }
        if (options.uri.path == '/browse') {
          return ResponseBody.fromString(
            '',
            302,
            headers: {
              'location': [
                "/browse-next?keyword=the+honor+student&content_rating=erotica';alert(1)//",
              ],
            },
          );
        }
        return _plainBody('<html></html>', 200);
      });
      final engine = _FakeBrowseEngine();
      final adapter = ComixAdapter(
        dio: dio,
        engine: engine,
        logger: Logger(level: Level.off),
        defaultBaseUrl: baseUrl,
      );

      await expectLater(adapter.search(filter, rawConfig), throwsStateError);
      expect(engine.lastInitScript, isNotNull);
      expect(engine.lastInitScript, isNot(contains('alert(1)')));
      expect(engine.lastInitScript, isNot(contains('erotica')));
    });
  });

  group('buildBrowseScript rejectName early exit', () {
    test('without rejectName, two target errors followed by success still capture payload', () async {
      final script = buildBrowseScript(
        passPayloadName: 'passB',
        expectedKeywordJson: '""',
        apiPathMarker: '/api/v2/titles',
      );
      final result = await Process.run('node', [
        '-e',
        '''
global.window = global;
global.location = new URL('https://mangafire.to/browse');
global.document = { querySelector: () => null, querySelectorAll: () => [] };
global.XMLHttpRequest = class { open() {} send() {} };
const payloads = [];
global.passB = p => payloads.push(JSON.parse(p));
let step = 0;
global.fetch = () => {
  step++;
  if (step <= 2) {
    return Promise.resolve({
      status: 502,
      url: 'https://mangafire.to/api/v2/titles',
      clone() { return { text: () => Promise.resolve('Bad Gateway') }; },
    });
  }
  return Promise.resolve({
    status: 200,
    url: 'https://mangafire.to/api/v2/titles',
    clone() {
      return {
        text: () => Promise.resolve(JSON.stringify({ data: [{ id: '1', title: 'OK' }] })),
      };
    },
  });
};
$script
(async () => {
  await global.fetch();
  await global.fetch();
  await global.fetch();
  await new Promise(r => setTimeout(r, 20));
  if (payloads.length !== 1) throw Error('expected 1 payload, got ' + payloads.length);
})().catch(err => { console.error(err); process.exit(1); });
''',
      ]);
      expect(result.exitCode, 0, reason: result.stderr.toString());
    });

    test('reused XMLHttpRequest binds one load listener so one error does not count twice', () async {
      final script = buildBrowseScript(
        passPayloadName: 'passB',
        rejectName: 'rejectB',
        expectedKeywordJson: '"the honor student"',
        apiPathMarker: '/api/v1/manga',
      );
      final result = await Process.run('node', [
        '-e',
        '''
global.window = global;
global.location = new URL('https://comix.li/browse?keyword=the+honor+student');
global.document = { querySelector: () => null, querySelectorAll: () => [] };
global.fetch = undefined;
class FakeXHR {
  constructor() { this._listeners = []; this.status = 0; this.responseText = ''; }
  addEventListener(type, fn) { if (type === 'load') this._listeners.push(fn); }
  open(method, url) { this._url = url; }
  send() {
    for (const fn of this._listeners) fn.call(this);
  }
}
global.XMLHttpRequest = FakeXHR;
const rejections = [];
global.passB = () => { throw Error('unexpected pass'); };
global.rejectB = e => rejections.push(String(e && e.message || e));
$script
const xhr = new FakeXHR();
xhr.status = 502;
xhr.responseText = 'Bad Gateway';
xhr.open('GET', 'https://comix.li/api/v1/manga?keyword=the+honor+student');
xhr.send();
xhr.open('GET', 'https://comix.li/api/v1/manga?keyword=the+honor+student');
xhr.status = 200;
xhr.responseText = '{}';
xhr.send();
if (rejections.length !== 0) {
  throw Error('reused XHR double-counted first error: ' + JSON.stringify(rejections));
}
''',
      ]);
      expect(result.exitCode, 0, reason: result.stderr.toString());
    });
    test(
      'rejects single-shot via rejectName on captcha_required fetch payload',
      () async {
        final script = buildBrowseScript(
          passPayloadName: 'passB',
          rejectName: 'rejectB',
          expectedKeywordJson: '"the honor student"',
          apiPathMarker: '/api/v1/manga',
        );
        final result = await Process.run('node', [
          '-e',
          '''
global.window = global;
global.location = new URL('https://comix.li/browse?keyword=the+honor+student');
global.document = { querySelector: () => null, querySelectorAll: () => [] };
global.XMLHttpRequest = class { open() {} send() {} };
const rejections = [];
const payloads = [];
global.passB = p => payloads.push(p);
global.rejectB = e => rejections.push(String(e && e.message || e));
global.fetch = () => Promise.resolve({
  status: 403,
  url: 'https://comix.li/api/v1/manga?keyword=the+honor+student',
  clone() {
    return {
      text: () => Promise.resolve(JSON.stringify({
        error: 'captcha_required',
        challenge: '/@waf/challenge',
      })),
    };
  },
});
$script
Promise.all([global.fetch(), global.fetch()]).then(() => new Promise(r => setTimeout(r, 20))).then(() => {
  if (payloads.length !== 0) throw Error('unexpected payload');
  if (rejections.length !== 1) throw Error('expected 1 rejection, got ' + rejections.length);
  if (!rejections[0].startsWith('CAPTCHA_REQUIRED:/@waf/challenge')) {
    throw Error('bad rejection message: ' + rejections[0]);
  }
}).catch(err => { console.error(err); process.exit(1); });
''',
        ]);
        expect(result.exitCode, 0, reason: result.stderr.toString());
      },
    );

    test('rejects single-shot via rejectName after persistent 403/500 on target API', () async {
      final script = buildBrowseScript(
        passPayloadName: 'passB',
        rejectName: 'rejectB',
        expectedKeywordJson: '"the honor student"',
        apiPathMarker: '/api/v1/manga',
      );
      final result = await Process.run('node', [
        '-e',
        '''
global.window = global;
global.location = new URL('https://comix.li/browse?keyword=the+honor+student');
global.document = { querySelector: () => null, querySelectorAll: () => [] };
global.XMLHttpRequest = class { open() {} send() {} };
const rejections = [];
global.passB = () => { throw Error('unexpected pass'); };
global.rejectB = e => rejections.push(String(e && e.message || e));
let status = 502;
global.fetch = () => Promise.resolve({
  status,
  url: 'https://comix.li/api/v1/manga?keyword=the+honor+student',
  clone() { return { text: () => Promise.resolve('Bad Gateway') }; },
});
$script
(async () => {
  await global.fetch();
  await new Promise(r => setTimeout(r, 10));
  if (rejections.length !== 0) throw Error('should not reject on first error');
  status = 403;
  await global.fetch();
  await new Promise(r => setTimeout(r, 10));
  if (rejections.length !== 1) throw Error('expected 1 rejection on second error, got ' + rejections.length);
  if (!rejections[0].startsWith('HTTP_403:/api/v1/manga')) {
    throw Error('unexpected message: ' + rejections[0]);
  }
  await global.fetch();
  await new Promise(r => setTimeout(r, 10));
  if (rejections.length !== 1) throw Error('must stay single-shot');
})().catch(err => { console.error(err); process.exit(1); });
''',
      ]);
      expect(result.exitCode, 0, reason: result.stderr.toString());
    });
  });
}
