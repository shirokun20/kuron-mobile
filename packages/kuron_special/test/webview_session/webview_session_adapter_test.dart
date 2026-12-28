import 'dart:convert';
import 'dart:io';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_native/kuron_native.dart';
import 'package:kuron_special/kuron_special.dart';

class _FakeKuronNative extends KuronNative {
  Map<String, dynamic>? result;
  String? lastAutoCloseOnCookie;
  List<String>? lastCaptureRequestPatterns;
  List<String>? lastAllowRequestPatterns;
  bool? lastClearCookies;
  String? lastPageFinishedScript;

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
    lastAutoCloseOnCookie = autoCloseOnCookie;
    lastCaptureRequestPatterns = captureRequestPatterns;
    lastAllowRequestPatterns = allowRequestPatterns;
    lastClearCookies = clearCookies;
    lastPageFinishedScript = pageFinishedScript;
    return result;
  }
}

void main() {
  group('WebViewSessionConfig.fromJson', () {
    test('uses siteProtection autoCloseOnCookie when provided', () {
      final config = WebViewSessionConfig.fromJson({
        'network': {
          'requiresBypass': true,
          'siteProtection': {'autoCloseOnCookie': 'sucuri_cloudproxy_'},
        },
      });

      expect(config.bypassEnabled, isTrue);
      expect(config.autoCloseOnCookie, 'sucuri_cloudproxy_');
    });
  });

  group('WebViewSessionAdapter.shouldTriggerBypass', () {
    late WebViewSessionAdapter adapter;

    setUp(() {
      adapter = WebViewSessionAdapter(
        dio: Dio(),
        cookieJar: PersistCookieJar(),
        config: const WebViewSessionConfig(bypassEnabled: true),
        baseUrl: 'https://komiktap.info',
      );
    });

    test('returns true for sucuri redirect without location', () {
      final response = Response<String>(
        requestOptions: RequestOptions(path: 'https://komiktap.info'),
        statusCode: 307,
        data: '',
        headers: Headers.fromMap({
          'server': ['Sucuri/Cloudproxy'],
          'x-sucuri-id': ['18002'],
        }),
      );

      expect(adapter.shouldTriggerBypass(response), isTrue);
    });

    test('returns false for normal redirect with location', () {
      final response = Response<String>(
        requestOptions: RequestOptions(path: 'https://example.com'),
        statusCode: 307,
        data: '',
        headers: Headers.fromMap({
          'location': ['https://example.com/home'],
          'server': ['nginx'],
        }),
      );

      expect(adapter.shouldTriggerBypass(response), isFalse);
    });
  });

  group('WebViewSessionAdapter bypass options', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('kuron_special_test_');
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    Future<File> writeCapturedHtml(String html) async {
      final file = File('${tempDir.path}/captured.html');
      await file.writeAsString(jsonEncode(html));
      return file;
    }

    Dio buildChallengeDio({
      required int Function() callCount,
      String verifyBody = 'verified',
    }) {
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            if (callCount() == 1) {
              handler.resolve(
                Response<String>(
                  requestOptions: options,
                  statusCode: 403,
                  data: 'challenge',
                  headers: Headers.fromMap({
                    'cf-mitigated': ['challenge'],
                  }),
                ),
              );
              return;
            }

            handler.resolve(
              Response<String>(
                requestOptions: options,
                statusCode: 200,
                data: verifyBody,
              ),
            );
          },
        ),
      );
      return dio;
    }

    test('usedSslFallback rejects the session: recoverable error, nothing '
        'persisted, untrusted cookies never sent', () async {
      var calls = 0;
      String? seenCookie;
      final native = _FakeKuronNative();
      native.result = {
        'success': true,
        'usedSslFallback': true,
        'cookies': <String>['cf_clearance=untrusted-value'],
        'userAgent': 'ua',
      };

      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            if (calls == 0) {
              calls++;
              handler.resolve(
                Response<String>(
                  requestOptions: options,
                  statusCode: 403,
                  data: 'challenge',
                  headers: Headers.fromMap({
                    'cf-mitigated': ['challenge'],
                  }),
                ),
              );
              return;
            }
            calls++;
            seenCookie = options.headers['Cookie']?.toString();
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

      final jar = PersistCookieJar();
      final adapter = WebViewSessionAdapter(
        dio: dio,
        cookieJar: jar,
        native: native,
        config: const WebViewSessionConfig(bypassEnabled: true),
        baseUrl: 'https://komiktap.info',
      );

      // Fail closed: a recoverable bad-certificate error surfaces instead of
      // a response minted from the untrusted session.
      await expectLater(
        adapter.requestWithBypass<String>('https://komiktap.info/page'),
        throwsA(
          isA<DioException>().having(
            (e) => e.type,
            'type',
            DioExceptionType.badCertificate,
          ),
        ),
      );
      // No re-verify attempt ran, so the untrusted cookie was never sent.
      expect(calls, 1);
      expect(seenCookie, isNull);
      // Untrusted cookies never reach the persistent jar.
      final saved = await jar.loadForRequest(
        Uri.parse('https://komiktap.info/page'),
      );
      expect(saved, isEmpty);
    });

    test('ssl fallback never serves captured html (fail closed)', () async {
      var calls = 0;
      final native = _FakeKuronNative();
      final htmlFile = await writeCapturedHtml('<html>ssl-ok</html>');
      native.result = {
        'success': true,
        'pageHtml': htmlFile.path,
        'cookies': <String>['cf_clearance=untrusted'],
        'usedSslFallback': true,
        'userAgent': 'ua',
      };

      final jar = PersistCookieJar();
      final dio = buildChallengeDio(callCount: () => ++calls);
      final adapter = WebViewSessionAdapter(
        dio: dio,
        cookieJar: jar,
        config: const WebViewSessionConfig(bypassEnabled: true),
        baseUrl: 'https://komiktap.info',
        native: native,
      );

      // The WebView may have rendered past a bad cert, but its captured HTML
      // is untrusted: reject it and surface a recoverable error instead of
      // serving it. No Dio re-verify runs either (it would die on the same
      // bad cert), and nothing is persisted.
      await expectLater(
        adapter.requestWithBypass<String>(
          'https://komiktap.info/you-wont-break-me-chapter-37/',
        ),
        throwsA(isA<DioException>()),
      );
      expect(calls, 1); // HTTP probe only, no re-verify attempt
      final saved = await jar.loadForRequest(
        Uri.parse('https://komiktap.info/you-wont-break-me-chapter-37/'),
      );
      expect(saved, isEmpty);
    });

    test(
      'generic adapter ignores captured html and re-verifies with Dio',
      () async {
        var calls = 0;
        final native = _FakeKuronNative();
        final htmlFile = await writeCapturedHtml('<html>captured</html>');
        native.result = {
          'success': true,
          'pageHtml': htmlFile.path,
          'cookies': <String>[],
          'userAgent': 'ua',
        };

        final dio = buildChallengeDio(callCount: () => ++calls);
        final adapter = WebViewSessionAdapter(
          dio: dio,
          cookieJar: PersistCookieJar(),
          config: const WebViewSessionConfig(
            bypassEnabled: true,
            autoCloseOnCookie: 'cf_clearance',
          ),
          baseUrl: 'https://example.com',
          native: native,
        );

        final response = await adapter.requestWithBypass<String>(
          'https://example.com/list',
        );

        expect(response.data, 'verified');
        expect(calls, 2);
        expect(native.lastAutoCloseOnCookie, 'cf_clearance');
        expect(native.lastCaptureRequestPatterns, isNull);
        expect(native.lastAllowRequestPatterns, isNull);
        expect(native.lastClearCookies, isTrue);
      },
    );

    test(
      'hentairead adapter uses captured html for non-reader pages',
      () async {
        var calls = 0;
        final native = _FakeKuronNative();
        final htmlFile = await writeCapturedHtml('<html>captured</html>');
        native.result = {
          'success': true,
          'pageHtml': htmlFile.path,
          // Strict provenance: captured HTML is served only with a
          // present, same-domain currentUrl (real Kotlin results always
          // carry it).
          'currentUrl': 'https://hentairead.com/hentai/',
          'cookies': <String>[],
          'userAgent': 'ua',
        };

        final dio = buildChallengeDio(callCount: () => ++calls);
        final adapter = WebViewSessionAdapter(
          dio: dio,
          cookieJar: PersistCookieJar(),
          config: const WebViewSessionConfig(bypassEnabled: true),
          baseUrl: 'https://hentairead.com',
          native: native,
          bypassOptionsBuilder: (url, config) =>
              WebViewReaderSourceFactory.buildBypassOptions(
                url,
                config,
                readerPagePattern: '/english/p/',
                captureHost: 'henread.xyz',
                previewHost: 'hencover.xyz',
              ),
        );

        final response = await adapter.requestWithBypass<String>(
          'https://hentairead.com/hentai/',
        );

        expect(response.data, '<html>captured</html>');
        expect(calls, 1);
        expect(native.lastCaptureRequestPatterns, isNull);
        expect(native.lastAllowRequestPatterns, isNull);
      },
    );

    test(
      'hentairead reader bypass uses captured html and keeps auto-close',
      () async {
        var calls = 0;
        final native = _FakeKuronNative();
        final htmlFile = await writeCapturedHtml('<html>reader</html>');
        native.result = {
          'success': true,
          'pageHtml': htmlFile.path,
          'currentUrl': 'https://hentairead.com/hentai/sample/english/p/1/',
          'cookies': <String>[],
          'userAgent': 'ua',
        };

        final dio = buildChallengeDio(callCount: () => ++calls);
        final adapter = WebViewSessionAdapter(
          dio: dio,
          cookieJar: PersistCookieJar(),
          config: const WebViewSessionConfig(
            bypassEnabled: true,
            autoCloseOnCookie: 'cf_clearance',
          ),
          baseUrl: 'https://hentairead.com',
          native: native,
          bypassOptionsBuilder: (url, config) =>
              WebViewReaderSourceFactory.buildBypassOptions(
                url,
                config,
                readerPagePattern: '/english/p/',
                captureHost: 'henread.xyz',
                previewHost: 'hencover.xyz',
              ),
        );

        final response = await adapter.requestWithBypass<String>(
          'https://hentairead.com/hentai/sample/english/p/1/',
        );

        expect(response.data, '<html>reader</html>');
        expect(calls, 1); // HTTP probe first, WebView only on 403 challenge
        expect(native.lastAutoCloseOnCookie, 'cf_clearance');
        // captureRequestPatterns deliberately unset — captured image URLs only
        // hold the ~3 viewport lazy-load images; the chapterData script in the
        // captured HTML has all of them.
        expect(native.lastCaptureRequestPatterns, isNull);
        expect(native.lastAllowRequestPatterns, contains('hentairead.com'));
        // CF jsd oneshot challenge has no cf_clearance — pageFinishedScript
        // polls title and auto-closes once the challenge resolves. Reader pages
        // must ALSO wait for the chapterData payload before closing (title
        // flips before <body> finishes parsing — closing early lost images).
        expect(native.lastPageFinishedScript, isNotNull);
        expect(native.lastPageFinishedScript, contains('just a moment'));
        expect(native.lastPageFinishedScript, contains('chapterData'));
      },
    );

    test('non-reader page script does not wait for chapterData', () {
      final options = WebViewReaderSourceFactory.buildBypassOptions(
        'https://hentairead.com/hentai/sample/',
        const WebViewSessionConfig(bypassEnabled: true),
        readerPagePattern: '/english/p/',
        captureHost: 'henread.xyz',
        previewHost: 'hencover.xyz',
      );
      expect(options.pageFinishedScript, isNotNull);
      expect(options.pageFinishedScript, isNot(contains('chapterData')));
    });

    test(
      'hentairead reader bypass prefers captured html over image urls',
      () async {
        // Captured image URLs are only the ~3 viewport images (blob lazy-load
        // scrolls to fetch the rest) — the captured HTML's chapterData script
        // has ALL of them, so preferCapturedImageUrls is deliberately off and
        // capturedImageUrls must be ignored.
        var calls = 0;
        final native = _FakeKuronNative();
        final htmlFile = await writeCapturedHtml('<html>reader</html>');
        native.result = {
          'success': true,
          'pageHtml': htmlFile.path,
          'currentUrl': 'https://hentairead.com/hentai/sample/english/p/1/',
          'capturedImageUrls': <String>[
            'https://henread.xyz/294075/87911/hr_0001.jpg',
            'https://henread.xyz/294075/87911/hr_0002.jpg',
          ],
          'cookies': <String>[],
          'userAgent': 'ua',
        };

        final dio = buildChallengeDio(callCount: () => ++calls);
        final adapter = WebViewSessionAdapter(
          dio: dio,
          cookieJar: PersistCookieJar(),
          config: const WebViewSessionConfig(
            bypassEnabled: true,
            autoCloseOnCookie: 'cf_clearance',
          ),
          baseUrl: 'https://hentairead.com',
          native: native,
          bypassOptionsBuilder: (url, config) =>
              WebViewReaderSourceFactory.buildBypassOptions(
                url,
                config,
                readerPagePattern: '/english/p/',
                captureHost: 'henread.xyz',
                previewHost: 'hencover.xyz',
              ),
        );

        final response = await adapter.requestWithBypass<String>(
          'https://hentairead.com/hentai/sample/english/p/1/',
        );

        expect(response.data, '<html>reader</html>');
        expect(calls, 1); // HTTP probe first, WebView only on 403 challenge
      },
    );
  });
}
