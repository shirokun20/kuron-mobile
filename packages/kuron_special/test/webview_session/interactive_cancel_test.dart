// Interactive reader Back-cancel: user Back out of the visible WebView must
// surface a typed Dio cancel (quiet reader return), never an empty payload
// that the reader reports as a generic load error.
import 'dart:io';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_native/kuron_native.dart';
import 'package:kuron_special/kuron_special.dart';

class _FakeKuronNative extends KuronNative {
  Map<String, dynamic>? result;
  Map<String, dynamic>? lastArgs;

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
    lastArgs = {
      'url': url,
      'pageFinishedScript': pageFinishedScript,
      'readerSession': readerSession,
    };
    return result;
  }
}

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('interactive_cancel_');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  WebViewSessionAdapter buildAdapter(_FakeKuronNative native, String name) {
    return WebViewSessionAdapter(
      dio: Dio(),
      cookieJar: PersistCookieJar(
        storage: FileStorage('${tempDir.path}/$name'),
      ),
      native: native,
      config: const WebViewSessionConfig(bypassEnabled: true),
      baseUrl: 'https://mangago.me',
    );
  }

  test('Back out (cancelled:true) raises typed Dio cancel, not null', () async {
    final native = _FakeKuronNative()
      ..result = {'success': false, 'cancelled': true};
    final adapter = buildAdapter(native, 'cancel');

    expect(native.lastArgs, isNull, reason: 'no call before the fetch');
    await expectLater(
      () => adapter.runInteractivePageScript(
        url: 'https://mangago.me/read-manga/test/chapter-1/',
        pageFinishedScript: 'collect()',
      ),
      throwsA(
        isA<DioException>()
            .having((e) => e.type, 'type', DioExceptionType.cancel)
            .having(
              (e) => e.error?.toString(),
              'error',
              contains('webview_dom_user_cancelled'),
            ),
      ),
    );
    expect(
      native.lastArgs?['readerSession'],
      isTrue,
      reason: 'interactive fallback marks its visible session explicitly',
    );
  });

  test('success token passthrough unchanged', () async {
    final native = _FakeKuronNative()
      ..result = {
        'success': true,
        'cookies': <String>['cf_clearance=v'],
        'userAgent': 'ua',
        'currentUrl': 'https://mangago.me/read-manga/test/chapter-1/',
        'pageFinishedScriptResult': '{"images":[]}',
      };
    final adapter = buildAdapter(native, 'token');

    final token = await adapter.runInteractivePageScript(
      url: 'https://mangago.me/',
      pageFinishedScript: 'collect()',
    );
    expect(token, '{"images":[]}');
  });

  test('platform failure (null result) returns null, never a cancel', () async {
    final native = _FakeKuronNative()..result = null;
    final adapter = buildAdapter(native, 'nullresult');

    final token = await adapter.runInteractivePageScript(
      url: 'https://mangago.me/',
      pageFinishedScript: 'collect()',
    );
    expect(token, isNull);
  });

  test('SSL-untrusted cancel stays fail-closed null', () async {
    final native = _FakeKuronNative()
      ..result = {
        'success': false,
        'cancelled': false,
        'errorCode': 'SSL_UNTRUSTED',
        'errorMessage': 'untrusted',
      };
    final adapter = buildAdapter(native, 'ssl');

    final token = await adapter.runInteractivePageScript(
      url: 'https://mangago.me/',
      pageFinishedScript: 'collect()',
    );
    expect(token, isNull);
  });
}
