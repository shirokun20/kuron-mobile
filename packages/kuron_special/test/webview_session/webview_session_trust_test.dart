import 'dart:io';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_native/kuron_native.dart';
import 'package:kuron_special/kuron_special.dart';

class _FakeKuronNative extends KuronNative {
  Map<String, dynamic>? result;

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
    return result;
  }
}

void main() {
  group('isTrustedWebViewSessionUrl (F1)', () {
    const target = 'https://komiktap.info/manga';

    test('allows the session domain itself', () {
      expect(
        isTrustedWebViewSessionUrl('https://komiktap.info/login', target),
        isTrue,
      );
    });

    test('allows subdomains (Cloudflare challenge pages)', () {
      expect(
        isTrustedWebViewSessionUrl(
          'https://challenge.komiktap.info/cdn-cgi/challenge-platform',
          target,
        ),
        isTrue,
      );
    });

    test('allows http scheme on the session domain', () {
      expect(
        isTrustedWebViewSessionUrl('http://komiktap.info/', target),
        isTrue,
      );
    });

    test('rejects foreign hosts', () {
      expect(
        isTrustedWebViewSessionUrl('https://evil.com/login', target),
        isFalse,
      );
    });

    test('rejects lookalike suffix hosts', () {
      expect(
        isTrustedWebViewSessionUrl('https://komiktap.info.evil.com/', target),
        isFalse,
      );
    });

    test('rejects non-http schemes', () {
      expect(
        isTrustedWebViewSessionUrl('javascript:alert(1)', target),
        isFalse,
      );
      expect(
        isTrustedWebViewSessionUrl('intent://evil.com#Intent;end', target),
        isFalse,
      );
      expect(
        isTrustedWebViewSessionUrl('data:text/html,<h1>x</h1>', target),
        isFalse,
      );
    });

    test('rejects blank or unparsable urls', () {
      expect(isTrustedWebViewSessionUrl(null, target), isFalse);
      expect(isTrustedWebViewSessionUrl('', target), isFalse);
      expect(isTrustedWebViewSessionUrl('not a url', target), isFalse);
    });
  });

  group('runInteractivePageScript cookie rebind guard (F1)', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('webview_trust_test_');
    });

    tearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    WebViewSessionAdapter buildAdapter(
      _FakeKuronNative native,
      PersistCookieJar jar,
    ) {
      return WebViewSessionAdapter(
        dio: Dio(),
        cookieJar: jar,
        native: native,
        config: const WebViewSessionConfig(bypassEnabled: true),
        baseUrl: 'https://komiktap.info',
      );
    }

    PersistCookieJar isolatedJar(String name) =>
        PersistCookieJar(storage: FileStorage('${tempDir.path}/$name'));

    test(
      'persists cookies when the finish URL matches the session domain',
      () async {
        final native = _FakeKuronNative();
        native.result = {
          'success': true,
          'cookies': <String>['cf_clearance=trusted-value'],
          'userAgent': 'ua',
          'currentUrl': 'https://komiktap.info/cdn-cgi/challenge-platform',
          'pageFinishedScriptResult': 'token',
        };
        final jar = isolatedJar('trusted');
        final adapter = buildAdapter(native, jar);

        final token = await adapter.runInteractivePageScript(
          url: 'https://komiktap.info/',
          pageFinishedScript: 'script',
        );

        expect(token, 'token');
        final saved = await jar.loadForRequest(
          Uri.parse('https://komiktap.info/'),
        );
        expect(
          saved.map((c) => '${c.name}=${c.value}'),
          contains('cf_clearance=trusted-value'),
        );
      },
    );

    test('drops cookies AND script result harvested from an untrusted '
        'redirect', () async {
      final native = _FakeKuronNative();
      native.result = {
        'success': true,
        'cookies': <String>['cf_clearance=evil-value'],
        'userAgent': 'ua',
        'currentUrl': 'https://evil.com/login',
        'pageFinishedScriptResult': 'token',
      };
      final jar = isolatedJar('untrusted');
      final adapter = buildAdapter(native, jar);

      final token = await adapter.runInteractivePageScript(
        url: 'https://komiktap.info/',
        pageFinishedScript: 'script',
      );

      // F1 completion gate: output minted on a foreign origin is never
      // returned as the target's content (previously only cookies were
      // dropped while the script result still returned).
      expect(token, isNull);
      final saved = await jar.loadForRequest(
        Uri.parse('https://komiktap.info/'),
      );
      expect(saved, isEmpty);
    });
  });

  group('SSL fallback fail-closed', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('webview_ssl_test_');
    });

    tearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    WebViewSessionAdapter buildAdapter(
      _FakeKuronNative native,
      PersistCookieJar jar,
    ) {
      return WebViewSessionAdapter(
        dio: Dio(),
        cookieJar: jar,
        native: native,
        config: const WebViewSessionConfig(bypassEnabled: true),
        baseUrl: 'https://komiktap.info',
      );
    }

    PersistCookieJar isolatedJar(String name) =>
        PersistCookieJar(storage: FileStorage('${tempDir.path}/$name'));

    test('runInteractivePageScript rejects SSL fallback: returns null and '
        'persists no cookies', () async {
      final native = _FakeKuronNative();
      native.result = {
        'success': true,
        'usedSslFallback': true,
        'cookies': <String>['cf_clearance=untrusted-value'],
        'userAgent': 'ua',
        'currentUrl': 'https://komiktap.info/',
        'pageFinishedScriptResult': 'token',
      };
      final jar = isolatedJar('ssl-interactive');
      final adapter = buildAdapter(native, jar);

      final token = await adapter.runInteractivePageScript(
        url: 'https://komiktap.info/',
        pageFinishedScript: 'script',
      );

      // The captured script result is untrusted — never returned.
      expect(token, isNull);
      final saved = await jar.loadForRequest(
        Uri.parse('https://komiktap.info/'),
      );
      expect(saved, isEmpty);
    });

    test('runInteractivePageScript drops cancelled SSL sessions without '
        'persisting cookies', () async {
      final native = _FakeKuronNative();
      // Fail-closed Kotlin result: RESULT_CANCELED forwarded as success=false
      // with the SSL error code.
      native.result = {
        'success': false,
        'errorCode': 'SSL_UNTRUSTED',
        'errorMessage': 'Untrusted certificate. Connection closed.',
      };
      final jar = isolatedJar('ssl-cancelled');
      final adapter = buildAdapter(native, jar);

      final token = await adapter.runInteractivePageScript(
        url: 'https://komiktap.info/',
        pageFinishedScript: 'script',
      );

      expect(token, isNull);
      final saved = await jar.loadForRequest(
        Uri.parse('https://komiktap.info/'),
      );
      expect(saved, isEmpty);
    });

    test('requestWithBypass surfaces a recoverable error on SSL fallback and '
        'persists no cookies', () async {
      final native = _FakeKuronNative();
      native.result = {
        'success': true,
        'usedSslFallback': true,
        'cookies': <String>['cf_clearance=untrusted-value'],
        'userAgent': 'ua',
        'currentUrl': 'https://komiktap.info/page',
      };

      var dioCalls = 0;
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            dioCalls++;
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
          },
        ),
      );

      final jar = isolatedJar('ssl-bypass');
      final adapter = WebViewSessionAdapter(
        dio: dio,
        cookieJar: jar,
        native: native,
        config: const WebViewSessionConfig(bypassEnabled: true),
        baseUrl: 'https://komiktap.info',
      );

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
      // Only the initial challenge probe ran — no verify with untrusted creds.
      expect(dioCalls, 1);
      final saved = await jar.loadForRequest(
        Uri.parse('https://komiktap.info/page'),
      );
      expect(saved, isEmpty);
    });
  });
}
