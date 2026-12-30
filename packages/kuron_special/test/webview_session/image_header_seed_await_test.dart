// Item 318 (Mitaku): _seedImageHeaderCache must be AWAITED on
// requestWithBypass success paths. Image widgets read the static header
// caches synchronously on first build, so a fire-and-forget seed raced
// main_grid_card / reader_image_widgets and produced header-less image
// requests (403) despite a valid persisted cf_clearance.
import 'dart:async';
import 'dart:convert';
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
  }) async => result;
}

/// Jar that can park the SEED's [loadForRequest] behind a [Completer],
/// making a fire-and-forget seed observable: the request future must
/// NOT complete while the seed load is parked.
///
/// The gated call is identified by its stack trace (the frame below
/// `WebViewSessionAdapter._seedImageHeaderCache`), not by call ordinal
/// or count — probe-path CookieManager loads (whose presence/order
/// depends on interceptor wiring) pass through ungated, so the fixture
/// cannot silently start gating the wrong call.
class _GatedJar extends PersistCookieJar {
  _GatedJar(this.gate) : super(storage: FileStorage(Directory.systemTemp.path));

  final Completer<List<Cookie>> gate;
  bool gateEntered = false;

  @override
  Future<List<Cookie>> loadForRequest(Uri requestUri) {
    if (!gateEntered &&
        StackTrace.current.toString().contains('_seedImageHeaderCache')) {
      gateEntered = true;
      return gate.future;
    }
    return super.loadForRequest(requestUri);
  }

  /// Ungated read for test setup/completion.
  Future<List<Cookie>> ungatedLoad(Uri requestUri) =>
      super.loadForRequest(requestUri);
}

Future<void> _seedJar(PersistCookieJar jar, String host, String value) async {
  await jar.saveFromResponse(Uri.parse('https://$host/'), [
    Cookie('cf_clearance', value)
      ..domain = host
      ..path = '/',
  ]);
}

Dio _okDio() {
  final dio = Dio();
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        handler.resolve(
          Response<String>(
            requestOptions: options,
            statusCode: 200,
            data: '<html>ok</html>',
          ),
        );
      },
    ),
  );
  return dio;
}

void main() {
  group('image header cache seeding is awaited', () {
    test('plain-success path: request does not return while the seed jar '
        'load is pending, and caches are populated on return', () async {
      const host = 'plain-seed-test.example';
      const baseUrl = 'https://$host';
      final gate = Completer<List<Cookie>>();
      final jar = _GatedJar(gate);
      await _seedJar(jar, host, 'seeded-plain');
      final adapter = WebViewSessionAdapter(
        dio: _okDio(),
        cookieJar: jar,
        config: const WebViewSessionConfig(bypassEnabled: true),
        baseUrl: baseUrl,
      );

      var completed = false;
      final future = adapter
          .requestWithBypass<String>(
            '$baseUrl/list',
            options: Options(headers: {'User-Agent': 'SeedUA/1.0'}),
          )
          .then((r) {
            completed = true;
            return r;
          });

      // Bounded wait until the seed's jar load is parked at the gate.
      // Real 5ms polls (not zero-delay yields): the jar/IO path needs
      // actual timer turns to progress.
      final sw = Stopwatch()..start();
      while (!jar.gateEntered &&
          !completed &&
          sw.elapsed < const Duration(seconds: 10)) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      sw.stop();
      expect(jar.gateEntered, isTrue, reason: 'seed jar load never started');
      // Give a fire-and-forget implementation every chance to wrongly
      // complete, then assert the await kept the request pending.
      for (var i = 0; i < 10; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(
        completed,
        isFalse,
        reason:
            'requestWithBypass returned before _seedImageHeaderCache '
            'finished — image widgets would read empty header caches',
      );

      gate.complete(await jar.ungatedLoad(Uri.parse(baseUrl)));
      final response = await future;
      expect(response.data, '<html>ok</html>');
      expect(completed, isTrue);
      expect(
        WebViewSessionAdapter.getCachedCookieHeaderForUrl(baseUrl),
        contains('cf_clearance=seeded-plain'),
      );
      expect(
        WebViewSessionAdapter.getCachedUserAgentForUrl(baseUrl),
        'SeedUA/1.0',
      );
    });

    test('captured HTML from a foreign origin is never served as target '
        'content (strict provenance)', () async {
      const host = 'strict-prov-test.example';
      const baseUrl = 'https://$host';
      final htmlFile = File(
        '${Directory.systemTemp.path}/strict_prov_${DateTime.now().microsecondsSinceEpoch}.html',
      );
      await htmlFile.writeAsString(jsonEncode('<html>foreign</html>'));
      addTearDown(() {
        if (htmlFile.existsSync()) htmlFile.deleteSync();
      });
      var calls = 0;
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            calls++;
            if (calls == 1) {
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
                data: 'verified',
              ),
            );
          },
        ),
      );
      final native = _FakeKuronNative()
        ..result = {
          'success': true,
          'pageHtml': htmlFile.path,
          'currentUrl': 'https://evil.com/phish',
          'cookies': <String>[],
          'userAgent': 'ua',
        };
      final adapter = WebViewSessionAdapter(
        dio: dio,
        cookieJar: PersistCookieJar(),
        config: const WebViewSessionConfig(bypassEnabled: true),
        baseUrl: baseUrl,
        native: native,
        bypassOptionsBuilder: (_, _) => const WebViewBypassOptions(
          autoCloseOnCookie: 'cf_clearance',
          preferCapturedHtml: true,
        ),
      );

      final response = await adapter.requestWithBypass<String>('$baseUrl/list');

      // Foreign captured HTML dropped; Dio re-verify result served.
      expect(response.data, 'verified');
      expect(calls, 2);
    });

    test(
      'bypass-success path: caches hold clearance + WebView UA on return',
      () async {
        const host = 'bypass-seed-test.example';
        const baseUrl = 'https://$host';
        var calls = 0;
        final dio = Dio();
        dio.interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              calls++;
              if (calls == 1) {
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
                  data: 'verified',
                ),
              );
            },
          ),
        );
        final native = _FakeKuronNative()
          ..result = {
            'success': true,
            'cookies': <String>['cf_clearance=bypass-seeded'],
            'userAgent': 'BypassUA/2.0',
          };
        final adapter = WebViewSessionAdapter(
          dio: dio,
          cookieJar: PersistCookieJar(),
          config: const WebViewSessionConfig(
            bypassEnabled: true,
            autoCloseOnCookie: 'cf_clearance',
          ),
          baseUrl: baseUrl,
          native: native,
        );

        final response = await adapter.requestWithBypass<String>(
          '$baseUrl/list',
        );

        expect(response.data, 'verified');
        expect(
          WebViewSessionAdapter.getCachedCookieHeaderForUrl(baseUrl),
          contains('cf_clearance=bypass-seeded'),
        );
        expect(
          WebViewSessionAdapter.getCachedUserAgentForUrl(baseUrl),
          'BypassUA/2.0',
        );
      },
    );

    // Item 328 RCA F1: seeding must publish so already-mounted cover
    // widgets re-resolve headers without a parent rebuild.
    test('jar re-seed publishes onImageHeadersSeeded', () async {
      const host = 'seed-event-test.example';
      const baseUrl = 'https://$host';
      final jar = PersistCookieJar(
        storage: FileStorage(Directory.systemTemp.path),
      );
      await _seedJar(jar, host, 'seeded-event');
      final adapter = WebViewSessionAdapter(
        dio: _okDio(),
        cookieJar: jar,
        config: const WebViewSessionConfig(bypassEnabled: true),
        baseUrl: baseUrl,
      );

      final events = <void>[];
      final sub = WebViewSessionAdapter.onImageHeadersSeeded.listen(events.add);
      addTearDown(sub.cancel);

      await adapter.seedBypassHeaderCacheFromJar();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(
        WebViewSessionAdapter.getCachedCookieHeaderForUrl(baseUrl),
        contains('cf_clearance=seeded-event'),
      );
      expect(events, isNotEmpty);
    });
  });
}
