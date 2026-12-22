import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_native/kuron_native.dart';
import 'package:kuron_special/src/webview_dom/webview_chapter_extractor.dart';
import 'package:kuron_special/src/webview_session/webview_session_adapter.dart';

class _FakeKuronNative extends KuronNative {
  Map<String, dynamic>? result;
  String? lastUrl;

  @override
  Future<Map<String, dynamic>?> showLoginWebView({
    required String url,
    List<String>? successUrlFilters,
    String? initialCookie,
    String? userAgent,
    String? autoCloseOnCookie,
    String? ssoRedirectUrl,
    List<String>? domImageSelectors,
    List<String>? domImageAttributes,
    List<String>? domLinkSelectors,
    List<String>? captureRequestPatterns,
    List<String>? allowRequestPatterns,
    String? pageFinishedScript,
    bool blockNetworkImages = false,
    bool readerSession = false,
    List<String>? contentHideSelectors,
    bool enableAdBlock = false,
    bool clearCookies = false,
    String? backgroundColor,
    String? textColor,
  }) async {
    lastUrl = url;
    return result;
  }
}

WebViewSessionAdapter _adapter({Dio? dio, _FakeKuronNative? native}) {
  return WebViewSessionAdapter(
    dio: dio ?? Dio(),
    cookieJar: PersistCookieJar(),
    native: native ?? _FakeKuronNative(),
    config: const WebViewSessionConfig(bypassEnabled: true),
    baseUrl: 'https://koakuma.moe',
  );
}

Response<dynamic> _response(int status, dynamic data) {
  return Response<dynamic>(
    requestOptions: RequestOptions(path: 'https://koakuma.moe/api/v1/x'),
    statusCode: status,
    data: data,
    headers: Headers(),
  );
}

void main() {
  group('isCloudflareChallenge Anubis/Turnstile', () {
    final adapter = _adapter();

    test('matches Anubis PoW page by script host and title', () {
      expect(
        adapter.isCloudflareChallenge(
          '<html><head><title>Making sure you are not a bot!</title>'
          '<script src="https://techaro.lol-anubis-cookie-verification-v1.28.2/'
          'main.mjs"></script></head><body>Calculating...</body></html>',
        ),
        isTrue,
      );
      expect(
        adapter.isCloudflareChallenge(
          "<title>Making sure you're not a bot!</title>",
        ),
        isTrue,
      );
    });

    test('matches Cloudflare Turnstile challenge page', () {
      expect(
        adapter.isCloudflareChallenge(
          '<iframe src="https://challenges.cloudflare.com/cdn-cgi/'
          'challenge-platform/h/b/turnstile"></iframe>',
        ),
        isTrue,
      );
    });

    test('does not match a normal page', () {
      expect(
        adapter.isCloudflareChallenge(
          '<html><title>Gallery</title><body>pages</body></html>',
        ),
        isFalse,
      );
    });
  });

  group('shouldTriggerBypass age-gate JSON', () {
    final adapter = _adapter();

    test('403 JSON errors[0].code == age-gate triggers', () {
      expect(
        adapter.shouldTriggerBypass(
          _response(403, {
            'errors': [
              {'code': 'age-gate', 'title': 'Age confirmation needed'},
            ],
          }),
        ),
        isTrue,
      );
    });

    // Prod shape (Item 189): the shared Dio uses ResponseType.plain, so
    // the `application/vnd.api+json` age-gate body arrives as a raw JSON
    // String — never an auto-decoded Map. This is the exact live 403 body
    // from koakuma.moe and must trigger identically to the Map form.
    test('403 raw JSON String age-gate body triggers (ResponseType.plain)', () {
      const rawBody =
          '{"errors":[{"status":"403","code":"age-gate",'
          '"title":"Age confirmation needed",'
          '"detail":"Confirm on the site that you\'re 18 or older, then try again.",'
          '"links":{"type":"/api/v1/problems/age-gate"}}],'
          '"jsonapi":{"version":"1.1"}}';
      expect(
        WebViewSessionAdapter.isAgeGateResponse(_response(403, rawBody)),
        isTrue,
      );
      expect(adapter.shouldTriggerBypass(_response(403, rawBody)), isTrue);
      // Age-gate only counts at 403, whatever the body shape.
      expect(adapter.shouldTriggerBypass(_response(200, rawBody)), isFalse);
    });

    test('403 String bodies without age-gate do not trigger or crash', () {
      for (final data in <String>[
        '{"errors":[{"code":"not-found"}]}',
        '{"errors":"age-gate"}',
        'not json',
        '<html><title>Gallery</title></html>',
      ]) {
        expect(
          WebViewSessionAdapter.isAgeGateResponse(_response(403, data)),
          isFalse,
          reason: data,
        );
        expect(adapter.shouldTriggerBypass(_response(403, data)), isFalse);
      }
    });

    test('403 JSON with other codes does not trigger', () {
      expect(
        adapter.shouldTriggerBypass(
          _response(403, {
            'errors': [
              {'code': 'not-found'},
            ],
          }),
        ),
        isFalse,
      );
    });

    test('403 with unexpected Map shapes does not trigger or crash', () {
      for (final data in <dynamic>[
        <String, dynamic>{},
        {'errors': 'age-gate'},
        {'errors': <dynamic>[]},
        {
          'errors': ['age-gate'],
        },
        {
          'errors': [42],
        },
        {'errors': null},
      ]) {
        expect(adapter.shouldTriggerBypass(_response(403, data)), isFalse);
      }
      // Age-gate only counts at 403.
      expect(
        adapter.shouldTriggerBypass(
          _response(200, {
            'errors': [
              {'code': 'age-gate'},
            ],
          }),
        ),
        isFalse,
      );
    });

    test('403 Anubis/Turnstile HTML triggers via challenge strings', () {
      expect(
        adapter.shouldTriggerBypass(
          _response(403, '<title>Making sure you are not a bot!</title>'),
        ),
        isTrue,
      );
      expect(
        adapter.shouldTriggerBypass(
          _response(403, 'https://challenges.cloudflare.com/x'),
        ),
        isTrue,
      );
    });
  });

  group('shouldTriggerBypass 200 interstitial', () {
    final adapter = _adapter();

    // Verbatim live koakuma.moe Anubis body (curl 2026-12-22, HTTP 200,
    // 7123 bytes): apostrophe is the `&#39;` entity and the body carries
    // NO `techaro.lol-anubis` string (that name exists only in the
    // Set-Cookie header). Item 194 screenshot scraped this as the detail.
    const liveAnubis =
        '<!doctype html><html lang="en"><head>'
        '<title>Making sure you&#39;re not a bot!</title>'
        '<script id="anubis_version" type="application/json">"v1.28.2"</script>'
        '<script id="anubis_challenge" type="application/json">'
        '{"rules":{"algorithm":"fast","difficulty":4},"challenge":{"id":"x"}}'
        '</script></head><body><main>'
        '<h1 id="title" class="centered-div">Making sure you&#39;re not a bot!</h1>'
        '</main></body></html>';

    test('200 live Anubis HTML (&#39; entity, anubis_challenge) triggers', () {
      expect(adapter.shouldTriggerBypass(_response(200, liveAnubis)), isTrue);
      expect(adapter.isCloudflareChallenge(liveAnubis), isTrue);
    });

    // Cold cookie jar on koakuma.moe HTML `/g/{id}`: Anubis PoW wall is
    // served HTTP 200, not 403 — detail parse must not silently eat it.
    test('200 Anubis PoW HTML triggers', () {
      const anubis =
          '<html><head><title>Making sure you\'re not a bot!</title>'
          '<script src="https://techaro.lol-anubis-cookie-verification-'
          'v1.28.2/main.mjs"></script></head><body>Calculating...</body>'
          '</html>';
      expect(adapter.shouldTriggerBypass(_response(200, anubis)), isTrue);
    });

    test('200 Cloudflare interstitial title triggers', () {
      expect(
        adapter.shouldTriggerBypass(
          _response(200, '<html><title>Just a moment...</title></html>'),
        ),
        isTrue,
      );
    });

    test('200 normal page and embeddable Turnstile iframe do not trigger', () {
      expect(
        adapter.shouldTriggerBypass(
          _response(200, '<html><title>Gallery</title></html>'),
        ),
        isFalse,
      );
      // Weak indicator: legit pages embed Turnstile widgets; a 200 page
      // carrying only this must stay parseable without a WebView trip.
      expect(
        adapter.shouldTriggerBypass(
          _response(
            200,
            '<iframe src="https://challenges.cloudflare.com/cdn-cgi/'
            'challenge-platform/h/b/turnstile"></iframe>',
          ),
        ),
        isFalse,
      );
    });
  });

  group('bypassLaunchUrlFor', () {
    final adapter = _adapter();

    test('API URLs launch at the session origin root', () {
      expect(
        adapter.bypassLaunchUrlFor(
          'https://koakuma.moe/api/v1/galleries?page[number]=1',
        ),
        'https://koakuma.moe/',
      );
    });

    test('non-API URLs launch unchanged', () {
      expect(
        adapter.bypassLaunchUrlFor('https://koakuma.moe/g/123/read/1'),
        'https://koakuma.moe/g/123/read/1',
      );
      expect(adapter.bypassLaunchUrlFor('not a uri'), 'not a uri');
    });
  });

  test('headless collector script flags Anubis/Turnstile walls', () {
    final script = WebViewChapterExtractor.buildCollectorScript(
      selectors: ['img'],
      attributes: ['src'],
    );
    expect(script, contains('making sure you are not a bot'));
    expect(script, contains('techaro.lol-anubis'));
    expect(script, contains('challenges.cloudflare.com'));
  });

  test(
    'age-gate 403 launches bypass WebView at origin root, then verifies',
    () async {
      var calls = 0;
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            calls++;
            if (calls == 1) {
              handler.resolve(
                Response<dynamic>(
                  requestOptions: options,
                  statusCode: 403,
                  data: {
                    'errors': [
                      {'code': 'age-gate'},
                    ],
                  },
                  headers: Headers(),
                ),
              );
              return;
            }
            handler.resolve(
              Response<String>(
                requestOptions: options,
                statusCode: 200,
                data: 'verified',
              ),
            );
          },
        ),
      );
      final native = _FakeKuronNative()
        ..result = {
          'success': true,
          'cookies': <String>['age_confirmed=1'],
          'userAgent': 'ua',
        };
      final adapter = _adapter(dio: dio, native: native);

      final response = await adapter.requestWithBypass<dynamic>(
        'https://koakuma.moe/api/v1/galleries',
      );

      expect(response.data, 'verified');
      expect(native.lastUrl, 'https://koakuma.moe/');
    },
  );

  // Exact Item 189 live-logcat reproduction: probe returns the raw JSON
  // String age-gate 403 (ResponseType.plain) instead of resolving. Pre-fix
  // this rethrew the DioException and never launched the WebView; the fake
  // native must be reached and the verified response returned.
  test(
    'age-gate 403 raw String body launches bypass WebView at origin root',
    () async {
      var calls = 0;
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            calls++;
            if (calls == 1) {
              handler.resolve(
                Response<dynamic>(
                  requestOptions: options,
                  statusCode: 403,
                  data:
                      '{"errors":[{"status":"403","code":"age-gate",'
                      '"title":"Age confirmation needed"}],"jsonapi":{"version":"1.1"}}',
                  headers: Headers(),
                ),
              );
              return;
            }
            handler.resolve(
              Response<String>(
                requestOptions: options,
                statusCode: 200,
                data: 'verified',
              ),
            );
          },
        ),
      );
      final native = _FakeKuronNative()
        ..result = {
          'success': true,
          'cookies': <String>['age_confirmed=1'],
          'userAgent': 'ua',
        };
      final adapter = _adapter(dio: dio, native: native);

      final response = await adapter.requestWithBypass<dynamic>(
        'https://koakuma.moe/api/v1/galleries?page%5Bnumber%5D=1&page%5Bsize%5D=48',
      );

      expect(response.data, 'verified');
      expect(native.lastUrl, 'https://koakuma.moe/');
    },
  );

  // Item 194 verify hole: probe draws the live 200 Anubis wall, bypass
  // launches the WebView, but the first verify response is STILL the
  // 200 Anubis wall (cookie not yet accepted). Pre-fix `_verifyBypass`
  // returned any <400 as success, so the wall was served as the detail.
  test(
    '200 Anubis verify response is not accepted as bypass success',
    () async {
      const anubis =
          '<html><head><title>Making sure you&#39;re not a bot!</title>'
          '<script id="anubis_challenge" type="application/json">{}</script>'
          '</head></html>';
      var calls = 0;
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            calls++;
            handler.resolve(
              Response<dynamic>(
                requestOptions: options,
                statusCode: 200,
                data: calls == 3 ? 'verified-gallery' : anubis,
                headers: Headers(),
              ),
            );
          },
        ),
      );
      final native = _FakeKuronNative()
        ..result = {
          'success': true,
          'cookies': <String>['techaro.lol-anubis-auth=1'],
          'userAgent': 'ua',
        };
      final adapter = _adapter(dio: dio, native: native);

      final response = await adapter.requestWithBypass<dynamic>(
        'https://koakuma.moe/g/78804',
      );

      expect(response.data, 'verified-gallery');
      expect(native.lastUrl, 'https://koakuma.moe/g/78804');
    },
  );
}
