import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio_cookie_manager/dio_cookie_manager.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:logger/logger.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:kuron_native/kuron_native.dart';

import 'webview_theme_colors.dart';

/// F1 guard (mirrors `WebViewActivity.isTrustedSessionUrl`): a WebView result
/// URL is trusted only when it is http(s) and shares the session target's
/// registrable domain. Subdomains (Cloudflare challenge pages) stay allowed;
/// lookalike suffixes (`komiktap.info.evil.com`) and foreign origins fail.
bool isTrustedWebViewSessionUrl(String? currentUrl, String targetUrl) {
  if (currentUrl == null || currentUrl.trim().isEmpty) return false;
  final current = Uri.tryParse(currentUrl.trim());
  final target = Uri.tryParse(targetUrl);
  if (current == null ||
      target == null ||
      current.host.isEmpty ||
      target.host.isEmpty) {
    return false;
  }
  if (current.scheme != 'http' && current.scheme != 'https') return false;
  final currentDomain = registrableDomain(current);
  final targetDomain = registrableDomain(target);
  if (currentDomain == null || targetDomain == null) return false;
  return currentDomain.toLowerCase() == targetDomain.toLowerCase();
}

// Configuration for the WebView session (parsed from JSON)
class WebViewSessionConfig {
  final bool bypassEnabled;
  final bool authEnabled;
  final String loginUrl;
  final String registerUrl;
  final String bookmarkVerifyUrl;
  final String cookieVerifyKey;
  final String nonceRegex;
  final String loginSuccessFilter;
  final String autoCloseOnCookie;

  const WebViewSessionConfig({
    this.bypassEnabled = false,
    this.authEnabled = false,
    this.loginUrl = '',
    this.registerUrl = '',
    this.bookmarkVerifyUrl = '',
    this.cookieVerifyKey = '',
    this.nonceRegex = '',
    this.loginSuccessFilter = '',
    this.autoCloseOnCookie = '',
  });

  factory WebViewSessionConfig.fromJson(Map<String, dynamic> json) {
    final network = json['network'] as Map<String, dynamic>? ?? {};
    final cf = network['cloudflare'] as Map<String, dynamic>? ?? {};
    final siteProtection =
        network['siteProtection'] as Map<String, dynamic>? ?? {};
    final auth = json['auth'] as Map<String, dynamic>? ?? {};
    final requiresBypass = network['requiresBypass'] == true;
    final cloudflareBypass = cf['bypassEnabled'] == true;
    final bypassEnabled = requiresBypass || cloudflareBypass;

    return WebViewSessionConfig(
      bypassEnabled: bypassEnabled,
      authEnabled: auth['enabled'] == true,
      loginUrl: (auth['loginUrl'] as String?) ?? '',
      registerUrl: (auth['registerUrl'] as String?) ?? '',
      bookmarkVerifyUrl: (auth['bookmarkUrl'] as String?) ?? '',
      cookieVerifyKey: (auth['cookieVerifyKey'] as String?) ?? '',
      nonceRegex: (auth['nonceRegex'] as String?) ?? '',
      loginSuccessFilter: (auth['loginSuccessFilter'] as String?) ?? '',
      autoCloseOnCookie:
          (siteProtection['autoCloseOnCookie'] as String?)?.trim() ??
          (cf['autoCloseOnCookie'] as String?)?.trim() ??
          (bypassEnabled ? 'cf_clearance' : ''),
    );
  }
}

typedef WebViewBypassOptionsBuilder = WebViewBypassOptions Function(
  String targetUrl,
  WebViewSessionConfig config,
);

class WebViewBypassOptions {
  const WebViewBypassOptions({
    this.autoCloseOnCookie,
    this.captureRequestPatterns,
    this.allowRequestPatterns,
    this.pageFinishedScript,
    this.blockNetworkImages = false,
    this.clearCookies = true,
    this.preferCapturedHtml = false,
    this.preferCapturedImageUrls = false,
    this.skipInitialRequest = false,
  });

  final String? autoCloseOnCookie;
  final List<String>? captureRequestPatterns;
  final List<String>? allowRequestPatterns;
  final String? pageFinishedScript;
  final bool blockNetworkImages;
  final bool clearCookies;
  final bool preferCapturedHtml;
  final bool preferCapturedImageUrls;
  final bool skipInitialRequest;
}

WebViewBypassOptions _defaultBypassOptionsBuilder(
  String targetUrl,
  WebViewSessionConfig config,
) {
  return WebViewBypassOptions(
    autoCloseOnCookie: config.autoCloseOnCookie.isEmpty
        ? null
        : config.autoCloseOnCookie,
  );
}

// Result of an authentication attempt
class WebViewAuthResult {
  final bool success;
  final String? errorMessage;
  final String? username;

  const WebViewAuthResult._({
    required this.success,
    this.errorMessage,
    this.username,
  });

  factory WebViewAuthResult.success(String username) =>
      WebViewAuthResult._(success: true, username: username);

  factory WebViewAuthResult.failure(String message) =>
      WebViewAuthResult._(success: false, errorMessage: message);
}

// State of authentication
enum WebViewAuthState { notLoggedIn, loggingIn, loggedIn, error }

// An adapter that orchestrates Cloudflare bypass and authentication
// through a shared Dio instance and CookieJar.
class WebViewSessionAdapter {
  final Dio _dio;
  final PersistCookieJar _cookieJar;
  final FlutterSecureStorage _secureStorage;
  final Logger _logger;
  final WebViewSessionConfig _config;
  final String _baseUrl;
  final KuronNative _native;
  final WebViewBypassOptionsBuilder _bypassOptionsBuilder;

  WebViewAuthState _authState = WebViewAuthState.notLoggedIn;
  String? _username;
  String? _email;
  // Per-URL bypass latch: concurrent requests to the same URL wait, other
  // URLs bypass independently (no cross-source blocking).
  final Set<String> _bypassingUrls = {};

  // Sync cache for bypass cookies per baseUrl host — used by GenericHttpSource
  // to add Cookie header to image requests without async.
  static final Map<String, String> _cachedCookieHeaders =
      _CappedMap<String, String>(50);
  static final Map<String, String> _cachedUserAgents =
      _CappedMap<String, String>(50);

  /// Broadcast fired after the static image-header caches gain a
  /// cookie/UA entry (bypass harvest, jar re-seed, UA sync). Long-lived
  /// cover widgets subscribe to re-resolve headers instead of staying
  /// frozen headerless when seeding completes after they mounted.
  static final StreamController<void> _imageHeadersSeededController =
      StreamController<void>.broadcast();

  static Stream<void> get onImageHeadersSeeded =>
      _imageHeadersSeededController.stream;

  static void _notifyImageHeadersSeeded() {
    if (!_imageHeadersSeededController.isClosed) {
      _imageHeadersSeededController.add(null);
    }
  }

  /// Matches [url] against a sync header cache keyed by base URL or host.
  ///
  /// Exact host wins; a subdomain request (e.g. `cdn5.ravenscans.org`)
  /// inherits the entry seeded for its parent (`ravenscans.org`) since the
  /// clearance cookie's domain covers subdomains. Suffix-anchored, so
  /// lookalikes (`notravenscans.org`, `ravenscans.org.evil.com`) never match.
  @visibleForTesting
  static String? matchCachedHost(Map<String, String> cache, String url) {
    final host = Uri.tryParse(url)?.host ?? '';
    if (host.isEmpty) return null;
    String? parentFallback;
    for (final entry in cache.entries) {
      final rawKey = entry.key;
      if (rawKey.isEmpty) continue;
      final keyHost = Uri.tryParse(rawKey)?.host ?? rawKey;
      if (keyHost.isEmpty) continue;
      if (keyHost == host) return entry.value;
      if (host.endsWith('.$keyHost')) return entry.value;
      parentFallback ??= keyHost.endsWith('.$host') ? entry.value : null;
    }
    return parentFallback;
  }

  static String? getCachedCookieHeaderForUrl(String url) {
    try {
      return matchCachedHost(_cachedCookieHeaders, url);
    } catch (_) {
      return null;
    }
  }

  static String? getCachedUserAgentForUrl(String url) {
    try {
      return matchCachedHost(_cachedUserAgents, url);
    } catch (_) {
      return null;
    }
  }

  // Secure storage keys
  static const _keyPrefix = 'kuron_special_auth_';
  String get _keyEmail => '$_keyPrefix${_baseUrl.hashCode}_email';

  /// cf_clearance is bound to the User-Agent that solved the challenge.
  /// Persisting the WebView UA lets post-restart probes reuse the clearance
  /// instead of re-triggering the challenge every cold session.
  String get _uaKey => '$_keyPrefix${_baseUrl.hashCode}_ua';

  WebViewSessionAdapter({
    required this._dio,
    required this._cookieJar,
    required this._config,
    required this._baseUrl,
    FlutterSecureStorage? secureStorage,
    KuronNative? native,
    Logger? logger,
    WebViewBypassOptionsBuilder? bypassOptionsBuilder,
  }) : _secureStorage = secureStorage ?? const FlutterSecureStorage(),
       _native = native ?? KuronNative.instance,
       _logger = logger ?? Logger(),
       _bypassOptionsBuilder =
           bypassOptionsBuilder ?? _defaultBypassOptionsBuilder {
    // Avoid stacking duplicate cookie interceptors when adapter is recreated.
    final hasCookieManager = _dio.interceptors
        .whereType<CookieManager>()
        .isNotEmpty;
    if (!hasCookieManager) {
      _dio.interceptors.add(CookieManager(_cookieJar));
    }
  }

  // ============ Getters ============

  WebViewAuthState get authState => _authState;
  bool get isLoggedIn => _authState == WebViewAuthState.loggedIn;
  String? get username => _username;
  String? get email => _email;
  String get registerUrl => _config.registerUrl;
  String get baseUrl => _baseUrl;

  Future<Map<String, String>> getCookiesForDomain(String url) async {
    try {
      final uri = Uri.parse(url.isEmpty ? _baseUrl : url);
      final cookies = await _cookieJar.loadForRequest(uri);

      if (cookies.isEmpty) return {};

      return Map.fromEntries(
        cookies.map((cookie) => MapEntry(cookie.name, cookie.value)),
      );
    } catch (e) {
      _logger.e('Failed to get cookies: $e');
      return {};
    }
  }

  // ============ Cloudflare Bypass ============

  // Returns true if the HTML response looks like a Cloudflare challenge.
  bool isCloudflareChallenge(String html) {
    final indicators = [
      'Checking your browser',
      'cf-challenge-form',
      'challenge-platform',
      '__cf_chl_',
      'cf-mitigated',
      'Ray ID:',
      '<title>Just a moment...</title>',
      '<title>Attention Required! | Cloudflare</title>',
      '<div id="cf-please-wait">',
      // Anubis PoW wall (koakuma.moe HTML) + Cloudflare Turnstile script.
      // Live body spells the apostrophe `&#39;` and carries NO
      // `techaro.lol-anubis` string (cookie-header name only); its stable
      // whole-page marker is the `anubis_challenge` script id.
      'techaro.lol-anubis',
      'making sure you are not a bot',
      "making sure you're not a bot",
      'making sure you&#39;re not a bot',
      'id="anubis_challenge"',
      'challenges.cloudflare.com',
    ];

    final lowerHtml = html.toLowerCase();
    return indicators.any(
      (indicator) => lowerHtml.contains(indicator.toLowerCase()),
    );
  }

  /// JSON:API age-gate rejection (koakuma.moe `/api/v1/*` without the
  /// browser-obtained age cookie): HTTP 403 + `errors[0].code == "age-gate"`.
  /// Bounded, shape-safe: any unexpected body shape is simply not a match.
  ///
  /// The app's shared Dio runs `ResponseType.plain`
  /// (`HttpClientManager`), so `application/vnd.api+json` error bodies
  /// arrive as a raw JSON [String], never an auto-decoded [Map] — decode
  /// bounded String bodies here or the age-gate 403 silently rethrows
  /// without ever launching the bypass WebView.
  @visibleForTesting
  static bool isAgeGateResponse(Response<dynamic>? response) {
    if (response == null || response.statusCode != 403) return false;
    Object? data = response.data;
    if (data is String) {
      if (data.length > 65536) return false;
      try {
        data = jsonDecode(data);
      } catch (_) {
        return false;
      }
    }
    if (data is! Map) return false;
    final errors = data['errors'];
    if (errors is! List || errors.isEmpty) return false;
    final first = errors.first;
    return first is Map && first['code'] == 'age-gate';
  }

  /// URL the bypass WebView should open for [targetUrl]. API JSON URLs
  /// (`/api/...`) cannot render the age/Anubis interstitials a user must
  /// solve, so they launch at the session origin root instead; every
  /// other URL launches as-is.
  @visibleForTesting
  String bypassLaunchUrlFor(String targetUrl) {
    final uri = Uri.tryParse(targetUrl);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) return targetUrl;
    final isApiPath = uri.path == '/api' || uri.path.startsWith('/api/');
    if (!isApiPath) return targetUrl;
    final base = Uri.tryParse(_baseUrl);
    final root = base != null && base.hasScheme && base.host.isNotEmpty
        ? base
        : uri;
    return root.replace(path: '/', query: null, fragment: null).toString();
  }

  @visibleForTesting
  bool shouldTriggerBypass(Response<dynamic>? response) {
    if (response == null) return false;

    final statusCode = response.statusCode ?? 0;
    if (statusCode == 403) {
      return response.headers.value('cf-mitigated') != null ||
          isAgeGateResponse(response) ||
          (response.data is String &&
              isCloudflareChallenge(response.data as String));
    }

    // 2xx challenge interstitials: a cold cookie jar can draw HTTP 200
    // PoW HTML (Anubis on koakuma.moe `/g/{id}`, Cloudflare
    // "Just a moment..."), not 403 — without this, callers parse the
    // wall as an empty page (detail page silently shows 0 tags).
    // Strong whole-page markers only: weak indicators that legit pages
    // embed (`challenges.cloudflare.com` Turnstile iframe, `Ray ID:`)
    // must not force a WebView round-trip on a parseable 200.
    if (statusCode >= 200 && statusCode < 300) {
      final data = response.data;
      return data is String && _isInterstitialChallenge(data);
    }

    if (statusCode < 300 || statusCode >= 400) {
      return false;
    }

    final location = response.headers.value('location')?.trim();
    if (location != null && location.isNotEmpty) {
      return false;
    }

    final server = response.headers.value('server')?.toLowerCase() ?? '';
    return server.contains('sucuri') ||
        server.contains('cloudproxy') ||
        (response.headers.value('x-sucuri-id')?.isNotEmpty ?? false);
  }

  /// Whole-page challenge interstitials served with HTTP 200 (see
  /// [shouldTriggerBypass]). Deliberately narrower than
  /// [isCloudflareChallenge], which also matches embeddable indicators.
  static bool _isInterstitialChallenge(String html) {
    // Bound the scan: interstitial markers live in the document head,
    // and huge 2xx bodies must never be fully lowercased.
    final bounded = html.length > 65536 ? html.substring(0, 65536) : html;
    final lower = bounded.toLowerCase();
    return const [
      'techaro.lol-anubis',
      'making sure you are not a bot',
      "making sure you're not a bot",
      // Live Anubis entity spelling (see isCloudflareChallenge).
      'making sure you&#39;re not a bot',
      'id="anubis_challenge"',
      '<title>just a moment...</title>',
      '<title>attention required! | cloudflare</title>',
      '<div id="cf-please-wait">',
      'cf-challenge-form',
      '__cf_chl_',
    ].any(lower.contains);
  }

  // Execute a GET request, automatically handling Cloudflare bypass if encountered.
  Future<Response<T>> requestWithBypass<T>(
    String url, {
    Options? options,
    CancelToken? cancelToken,
  }) async {
    final bypassOptions = _bypassOptionsBuilder(url, _config);
    try {
      options ??= Options();
      options.headers ??= {};

      // Resolve the UA for this request. Priority: cached bypass UA >
      // persisted bypass UA > caller/config UA. cf_clearance is UA-bound
      // (live-proven: clearance + mismatched UA = 403), so once a WebView UA
      // exists it MUST win over any config UA for this host — otherwise every
      // request voids the clearance and re-triggers the challenge. Never fall
      // back to the shared Dio default (app identity UA).
      var requestUa = _cachedUserAgents[_baseUrl];
      try {
        requestUa ??= _cachedUserAgents[Uri.tryParse(url)?.host ?? ''];
      } catch (_) {}
      if (requestUa == null || requestUa.isEmpty) {
        final persistedUa = await _secureStorage
            .read(key: _uaKey)
            .catchError((_) => null);
        if (persistedUa != null && persistedUa.isNotEmpty) {
          requestUa = persistedUa;
        }
      }
      if (requestUa == null || requestUa.isEmpty) {
        requestUa =
            (options.headers?['User-Agent'] as String?)?.trim().isNotEmpty ==
                true
            ? options.headers!['User-Agent'] as String
            : null;
      }
      if (requestUa != null && requestUa.isNotEmpty) {
        options.headers?['User-Agent'] = requestUa;
        final previousUa = _cachedUserAgents[_baseUrl];
        _cachedUserAgents[_baseUrl] = requestUa;
        try {
          _cachedUserAgents[Uri.parse(_baseUrl).host] = requestUa;
        } catch (_) {}
        // UA-only header change (UA-bound clearance): publish only on
        // actual change so per-request writes do not spam listeners.
        if (previousUa != requestUa) _notifyImageHeadersSeeded();
      }

      if (_config.bypassEnabled && bypassOptions.skipInitialRequest) {
        final bypassResponse = await _attemptNativeBypassAndVerify<T>(
          targetUrl: url,
          options: options,
          bypassOptions: bypassOptions,
          cancelToken: cancelToken,
        );
        if (bypassResponse != null) {
          _logger.i('✅ Site protection bypassed without initial probe.');
          await _awaitSeedImageHeaderCache(url, cancelToken);
          return bypassResponse;
        }
      }

      // 1. First attempt — through this adapter's own jar, so a previously
      // minted clearance is attached (shared Dio would send another source's
      // jar and re-trigger the challenge on every call).
      // Bounded 429 policy (shared with kuron_generic): at most 2
      // retries honoring `Retry-After` capped at 3s, cancel-guarded; a
      // persistent 429 surfaces as a clear rate-limit DioException.
      final response = await executeWithRateLimitRetry<Response<T>>(
        () async {
          final res = await _jarClient().get<T>(
            url,
            options: options,
            cancelToken: cancelToken,
          );
          // Response-valued 429 (permissive caller `validateStatus`)
          // must enter the same bounded retry as a thrown 429 instead
          // of flowing into bypass detection as a normal response.
          if (res.statusCode == 429) {
            throw DioException.badResponse(
              statusCode: 429,
              requestOptions: res.requestOptions,
              response: res,
            );
          }
          return res;
        },
        cancelToken: cancelToken,
        logger: _logger,
      );
      if (!shouldTriggerBypass(response) || !_config.bypassEnabled) {
        // Awaited (not fire-and-forget): image-bearing callers render
        // widgets immediately on return, and they read the static
        // header caches synchronously — a pending seed left
        // main_grid_card / reader images without cf_clearance + UA.
        // _seedImageHeaderCache swallows its own errors and is a
        // single bounded jar load, so this cannot fail the request
        // or block the UI thread.
        await _awaitSeedImageHeaderCache(url, cancelToken);
        return response;
      }

      _logger.w(
        '🔒 Site protection challenge detected for: $url (${response.statusCode})',
      );

      final bypassResponse = await _attemptNativeBypassAndVerify<T>(
        targetUrl: url,
        options: options,
        bypassOptions: bypassOptions,
        cancelToken: cancelToken,
      );
      if (bypassResponse == null) {
        _logger.e('❌ Site protection bypass failed completely.');
        throw DioException.badResponse(
          statusCode: response.statusCode ?? 0,
          requestOptions: response.requestOptions,
          response: response,
        );
      }

      _logger.i('✅ Site protection bypassed. Using verified response.');
      await _awaitSeedImageHeaderCache(url, cancelToken);
      return bypassResponse;
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) rethrow;
      if (!shouldTriggerBypass(e.response) || !_config.bypassEnabled) {
        rethrow;
      }

      _logger.w(
        '🔒 Site protection challenge detected for: $url (${e.response?.statusCode})',
      );
      // An in-flight bypass for the same URL is already solving: wait for it
      // (Turnstile takes ~10-20s; a fixed 5s retry would 403 and spam a new
      // WebView per concurrent caller) then do a single jar-scoped attempt.
      if (_bypassingUrls.contains(url)) {
        _logger.w(
          'Already bypassing $url, waiting for the in-flight bypass...',
        );
        for (var i = 0; i < 15 && _bypassingUrls.contains(url); i++) {
          await Future.delayed(const Duration(seconds: 2));
        }
        return await _jarClient().get<T>(
          url,
          options: options,
          cancelToken: cancelToken,
        );
      }

      // 3. Launch UI Bypass and use verified response directly.
      final bypassResponse = await _attemptNativeBypassAndVerify<T>(
        targetUrl: url,
        options: options,
        bypassOptions: bypassOptions,
        cancelToken: cancelToken,
      );
      if (bypassResponse == null) {
        _logger.e('❌ Cloudflare bypass failed completely.');
        rethrow;
      }

      _logger.i('✅ Cloudflare bypassed. Using verified response.');
      await _awaitSeedImageHeaderCache(url, cancelToken);
      return bypassResponse;
    }
  }

  Future<Response<T>?> _attemptNativeBypassAndVerify<T>({
    required String targetUrl,
    Options? options,
    WebViewBypassOptions? bypassOptions,
    CancelToken? cancelToken,
  }) async {
    _bypassingUrls.add(targetUrl);
    try {
      _logger.i('🚀 Launching Native WebView for CF Bypass...');

      // 1. Clear old cookies to ensure fresh start
      final uri = Uri.parse(targetUrl);
      await _cookieJar.delete(uri);

      bypassOptions ??= _bypassOptionsBuilder(targetUrl, _config);

      // 2. Launch Native WebView. API targets open at the origin root so
      // the age-gate form / Anubis PoW page is actually visible + submittable.
      final launchUrl = bypassLaunchUrlFor(targetUrl);
      final result = await _native.showLoginWebView(
        url: launchUrl,
        backgroundColor: WebViewThemeColors.background,
        textColor: WebViewThemeColors.text,
        successUrlFilters: [],
        initialCookie: null,
        userAgent: null,
        autoCloseOnCookie: bypassOptions.autoCloseOnCookie,
        captureRequestPatterns: bypassOptions.captureRequestPatterns,
        allowRequestPatterns: bypassOptions.allowRequestPatterns,
        pageFinishedScript: bypassOptions.pageFinishedScript,
        blockNetworkImages: bypassOptions.blockNetworkImages,
        clearCookies: bypassOptions.clearCookies,
      );

      if (result != null && result['success'] == true) {
        final pageHtml = result['pageHtml'] as String?;
        final usedSslFallback = result['usedSslFallback'] as bool? ?? false;

        if (usedSslFallback) {
          // Fail closed: the WebView proceeded past an untrusted
          // certificate, so nothing it captured (cookies, UA, HTML, image
          // URLs) may be trusted. Surface a recoverable source error
          // instead of persisting or serving any of it.
          _logger.w(
            '🛡️ SSL fallback — rejecting untrusted WebView session for '
            '$targetUrl (no cookies persisted, no captured content served)',
          );
          throw DioException(
            requestOptions: RequestOptions(path: targetUrl),
            type: DioExceptionType.badCertificate,
            error:
                'Untrusted certificate for $targetUrl — '
                'WebView session rejected, nothing persisted.',
          );
        }

        final untrustedHeader = await _persistBypassSession(
          result,
          targetUrl,
          usedSslFallback: usedSslFallback,
        );

        // F1 completion gate: captured content (image URLs / HTML / poll
        // script) minted on a foreign origin must never be served as the
        // session target's content. Untrusted harvests fall through to
        // the Dio verify below, which fails closed. (Cookies are
        // separately gated inside _persistBypassSession.)
        final trustedHarvest = _hasStrictTrustedProvenance(result, targetUrl);
        if (!trustedHarvest) {
          _logger.w(
            '🛡️ Dropping captured content from untrusted URL '
            '${result['currentUrl']} (session target: $targetUrl)',
          );
        }

        if (trustedHarvest && bypassOptions.preferCapturedImageUrls) {
          final capturedUrls = (result['capturedImageUrls'] as List<dynamic>?)
              ?.cast<String>()
              .where((u) => u.isNotEmpty)
              .toList();
          if (capturedUrls != null && capturedUrls.isNotEmpty) {
            _logger.i(
              '📸 Using WebView-captured image URLs (${capturedUrls.length}) — skipping Dio verify',
            );
            final chapterData = <String, dynamic>{'images': capturedUrls};
            return Response<String>(
              statusCode: 200,
              data: jsonEncode(chapterData),
              requestOptions: RequestOptions(path: targetUrl),
            ) as Response<T>;
          }
        }

        // 4. If WebView saved HTML to file and this source asked for it,
        // use it directly instead of re-verifying with Dio.
        if (trustedHarvest &&
            bypassOptions.preferCapturedHtml &&
            _hasCapturedHtml(pageHtml)) {
          final htmlContent = await _readCapturedHtml(pageHtml!);
          // A captured Anubis/CF wall is not content: fall through to the
          // Dio verify instead of serving the interstitial as the page.
          if (htmlContent != null && !_isInterstitialChallenge(htmlContent)) {
            _logger.i(
              '📄 Using WebView-captured HTML (${htmlContent.length} chars) — skipping Dio verify',
            );
            return _htmlResponse<T>(htmlContent, targetUrl);
          }
        }

        // 5. Fallback: verify with a fresh Dio request using WebView cookies.
        return await _verifyBypass<T>(
          targetUrl,
          options: options,
          untrustedCookieHeader: untrustedHeader,
          cancelToken: cancelToken,
        );
      }
      _logWebViewResultError(result, targetUrl);
      return null;
    } catch (e) {
      if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
      // The explicit SSL fail-closed rejection above must surface, not be
      // downgraded to a generic bypass-miss (which would discard the cause).
      if (e is DioException && e.type == DioExceptionType.badCertificate) {
        rethrow;
      }
      // An exhausted 429 from verify must likewise surface as the clear
      // rate-limit error, not degrade into a generic bypass-miss.
      if (isRateLimitDioException(e)) {
        rethrow;
      }
      _logger.e('Native Bypass Error: $e');
      return null;
    } finally {
      _bypassingUrls.remove(targetUrl);
    }
  }

  bool _hasCapturedHtml(String? pageHtml) =>
      pageHtml != null && pageHtml.isNotEmpty && pageHtml.startsWith('/');

  /// F1 rebind guard for a native WebView result map. A missing `currentUrl`
  /// (legacy result shape) is accepted for the COOKIE harvest only — the
  /// Kotlin side gates cookie harvest on a trusted URL and always emits
  /// `currentUrl` on real flows. A present but foreign `currentUrl`
  /// rejects the harvest.
  bool _isTrustedHarvest(Map<String, dynamic> result, String targetUrl) {
    final currentUrl = result['currentUrl'] as String?;
    if (currentUrl == null || currentUrl.isEmpty) return true;
    return isTrustedWebViewSessionUrl(currentUrl, targetUrl);
  }

  /// Strict provenance for CAPTURED CONTENT (image URLs, HTML, poll /
  /// interactive script output): the harvest must carry a present,
  /// trusted `currentUrl`. Missing provenance never serves content —
  /// callers fall through to the Dio verify, which fails closed.
  bool _hasStrictTrustedProvenance(
    Map<String, dynamic> result,
    String targetUrl,
  ) {
    final currentUrl = result['currentUrl'] as String?;
    if (currentUrl == null || currentUrl.isEmpty) return false;
    return isTrustedWebViewSessionUrl(currentUrl, targetUrl);
  }

  Future<String?> _persistBypassSession(
    Map<String, dynamic> result,
    String targetUrl, {
    bool usedSslFallback = false,
  }) async {
    if (usedSslFallback) {
      // Fail closed: nothing from a session that proceeded past an
      // untrusted certificate may be trusted — drop cookies AND the UA
      // without persisting either.
      final cookiesRaw =
          (result['cookies'] as List<dynamic>?)?.cast<String>() ?? [];
      _logger.w(
        '🛡️ SSL fallback — dropping ${cookiesRaw.length} WebView cookie(s) '
        'for $targetUrl (untrusted session, nothing persisted)',
      );
      return null;
    }
    final cookiesRaw =
        (result['cookies'] as List<dynamic>?)?.cast<String>() ?? [];
    final userAgent = result['userAgent'] as String?;

    if (userAgent != null && userAgent.isNotEmpty) {
      _dio.options.headers['User-Agent'] = userAgent;
      // Persist so cold-start probes reuse the UA that minted the
      // current cf_clearance (challenge is UA-bound).
      await _secureStorage
          .write(key: _uaKey, value: userAgent)
          .catchError((_) {});
      _cachedUserAgents[_baseUrl] = userAgent;
      try {
        _cachedUserAgents[Uri.parse(_baseUrl).host] = userAgent;
        _cachedUserAgents[Uri.parse(targetUrl).host] = userAgent;
      } catch (_) {}
      _notifyImageHeadersSeeded();
      _logger.i('🔄 Synced User-Agent: $userAgent');
    }

    // Cookies ride only this verify chain via the returned header, then
    // drop (no jar write, no secure storage). Local var, never instance
    // state — no cross-chain races on concurrent bypasses.
    String? untrustedHeader;
    if (cookiesRaw.isNotEmpty) {
      if (!_isTrustedHarvest(result, targetUrl)) {
        // F1: the WebView may have navigated/redirected to a foreign origin
        // before finishing — never rebind another origin's cookies under the
        // session target's domain. Drop them so the flow fails closed.
        _logger.w(
          '🛡️ Dropping ${cookiesRaw.length} WebView cookie(s) from untrusted URL '
          '${result['currentUrl']} (session target: $targetUrl)',
        );
      } else {
        await _saveRawCookies(cookiesRaw, targetUrl);
      }
    }
    return untrustedHeader;
  }

  /// Opens the visible in-app WebView for [url] and polls [pageFinishedScript]
  /// until it yields a non-empty result, then persists the minted cookies +
  /// User-Agent and returns `pageFinishedScriptResult`.
  ///
  /// Used when a JS-rendered reader (e.g. Cloudflare Turnstile gating a
  /// Next.js Server Action) fails inside the detached headless WebView.
  Future<String?> runInteractivePageScript({
    required String url,
    required String pageFinishedScript,
  }) async {
    if (!_config.bypassEnabled) return null;
    final bypassOptions = _bypassOptionsBuilder(url, _config);
    final result = await _native.showLoginWebView(
      url: url,
      backgroundColor: WebViewThemeColors.background,
      textColor: WebViewThemeColors.text,
      successUrlFilters: const [],
      initialCookie: getCachedCookieHeaderForUrl(url),
      userAgent: null,
      autoCloseOnCookie: null,
      captureRequestPatterns: bypassOptions.captureRequestPatterns,
      allowRequestPatterns: bypassOptions.allowRequestPatterns,
      pageFinishedScript: pageFinishedScript,
      blockNetworkImages: false,
      // Visible-reader session: Back/Up with no history reports `cancelled`
      // out-of-band (never a magic value in the page payload).
      readerSession: true,
      clearCookies: false,
    );
    if (result == null || result['success'] != true) {
      if (result?['cancelled'] == true) {
        throw DioException.requestCancelled(
          requestOptions: RequestOptions(path: url),
          reason: 'webview_dom_user_cancelled',
        );
      }
      _logWebViewResultError(result, url);
      // NAVIGATION_DENIED propagates as a typed exception so the
      // repository records the failure instead of misreporting an
      // empty chapter. SSL_UNTRUSTED deliberately keeps the legacy
      // null contract (fail-closed drop; existing tests pin it) —
      // only the deny-before-commit code changes behavior.
      if (result?['errorCode'] == 'NAVIGATION_DENIED') {
        throw DioException(
          requestOptions: RequestOptions(path: url),
          error: 'NAVIGATION_DENIED',
        );
      }
      return null;
    }
    final usedSslFallback = result['usedSslFallback'] as bool? ?? false;
    if (usedSslFallback) {
      // Fail closed: reject the captured result without persisting cookies
      // or UA, and without returning the script output.
      _logger.w(
        '🛡️ SSL fallback — rejecting interactive page script result for '
        '$url (untrusted session, nothing persisted)',
      );
      return null;
    }
    await _persistBypassSession(result, url, usedSslFallback: usedSslFallback);
    // F1 completion gate: script/DOM output minted on a foreign (or
    // provenance-less) origin is never returned as this URL's content.
    if (!_hasStrictTrustedProvenance(result, url)) {
      _logger.w(
        '🛡️ Dropping interactive script result from untrusted URL '
        '${result['currentUrl']} (session target: $url)',
      );
      return null;
    }
    return result['pageFinishedScriptResult'] as String?;
  }

  /// Surfaces a fail-closed WebView result error (e.g.
  /// `NAVIGATION_DENIED` from WebViewActivity) that would otherwise be
  /// discarded as a bare null. Code + host only — the forwarded
  /// errorMessage is never logged (defense in depth).
  void _logWebViewResultError(Map<String, dynamic>? result, String url) {
    final code = result?['errorCode'];
    if (code is String && code.isNotEmpty) {
      _logger.w(
        'WebView session ended errorCode=$code '
        'host=${Uri.tryParse(url)?.host ?? ''}',
      );
    }
  }

  /// Reads the HTML file captured by the WebView. evaluateJavascript returns
  /// a JSON-encoded string (quoted + escaped) — decode when present.
  /// Returns null on read failure so callers fall through to Dio re-verify.
  Future<String?> _readCapturedHtml(String pageHtml) async {
    try {
      final rawContent = await File(pageHtml).readAsString();
      return rawContent.startsWith('"')
          ? (jsonDecode(rawContent) as String)
          : rawContent;
    } catch (e) {
      _logger.w('Failed to read HTML file: $e');
      return null;
    }
  }

  Response<T> _htmlResponse<T>(String htmlContent, String targetUrl) =>
      Response<String>(
        statusCode: 200,
        data: htmlContent,
        requestOptions: RequestOptions(path: targetUrl),
      ) as Response<T>;

  /// Scoped HTTP client bound to this adapter's own jar.
  ///
  /// The shared [_dio] carries exactly one [CookieManager] (first adapter
  /// wins — see constructor), so requests that need this source's cookies
  /// (probe, waiter retry, bypass verify) must not go through it: another
  /// source's jar would be attached and a freshly-minted clearance would
  /// never be sent (ravenscans: clearance minted + saved, verify still 403).
  /// This client shares the transport stack and non-cookie interceptors,
  /// but resolves cookies exclusively from [_cookieJar].
  Dio _jarClient() {
    final options = _dio.options.copyWith(
      headers: Map<String, dynamic>.from(_dio.options.headers),
      extra: Map<String, Object?>.from(_dio.options.extra),
    );
    final dio = Dio(options)..httpClientAdapter = _dio.httpClientAdapter;
    for (final interceptor in _dio.interceptors) {
      if (interceptor is! CookieManager) dio.interceptors.add(interceptor);
    }
    dio.interceptors.add(CookieManager(_cookieJar));
    return dio;
  }

  Future<Response<T>?> _verifyBypass<T>(
    String url, {
    Options? options,
    String? untrustedCookieHeader,
    CancelToken? cancelToken,
  }) async {
    // Untrusted-session cookies ride only this verify chain, then drop.
    final untrustedHeader = untrustedCookieHeader;
    final verifyDio = _jarClient();
    try {
      for (int i = 0; i < 3; i++) {
        try {
          final response = await verifyDio.get<T>(
            url,
            cancelToken: cancelToken,
            options: Options(
              followRedirects: true,
              validateStatus: (status) => status != null && status < 500,
              headers: {'Cookie': ?untrustedHeader},
            ),
          );

          if (response.statusCode != null && response.statusCode! >= 400) {
            _logger.w(
              'Bypass verify attempt ${i + 1} got status ${response.statusCode}',
            );
            // A 429 verify response honors `Retry-After` (capped)
            // before the next attempt instead of hammering inline.
            // On the FINAL attempt there is no next attempt: surface
            // the exhausted 429 immediately (no trailing wait).
            if (response.statusCode == 429) {
              if (i >= 2) {
                throw DioException(
                  requestOptions: response.requestOptions,
                  response: response,
                  type: DioExceptionType.badResponse,
                  message: rateLimitExceededMessage,
                );
              }
              await _waitBeforeVerifyRetry(
                rateLimitRetryDelay(response.headers),
                cancelToken,
                url,
              );
            }
            continue;
          }

          // A 2xx interstitial is NOT success: the WebView cookie may not
          // be accepted yet, so the verify draw can be the same Anubis/CF
          // wall the bypass was launched for. Only the narrow whole-page
          // markers are re-checked (not isCloudflareChallenge — normal
          // pages embed Turnstile iframes / Ray IDs and must still pass).
          final data = response.data;
          if (data is String && _isInterstitialChallenge(data)) {
            _logger.w(
              'Bypass verify attempt ${i + 1} still on challenge interstitial',
            );
            continue;
          }

          return response;
        } catch (e) {
          if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
          // Exhausted/injected 429s surface instead of being logged
          // and discarded as a generic verify miss.
          if (isRateLimitDioException(e)) rethrow;
          _logger.w('Verify attempt ${i + 1} failed: $e');
        }
        // No trailing wait after the final attempt.
        if (i < 2) {
          await _waitBeforeVerifyRetry(
            const Duration(seconds: 1),
            cancelToken,
            url,
          );
        }
      }
      return null;
    } finally {
      if (untrustedHeader != null) {
        // CookieManager interceptor may have captured Set-Cookie from the
        // verify response — purge so untrusted cookies never persist.
        try {
          await _cookieJar.delete(Uri.parse(url));
        } catch (_) {
          // Best-effort purge; jar may not have written anything.
        }
      }
    }
  }

  /// Bounded pause between bypass-verify attempts. Cancellation during
  /// the wait surfaces as a cancel [DioException] (rethrown by the
  /// verify loop's cancel guard) instead of firing another attempt.
  Future<void> _waitBeforeVerifyRetry(
    Duration wait,
    CancelToken? cancelToken,
    String url,
  ) async {
    if (wait <= Duration.zero) return;
    await Future.delayed(wait);
    if (cancelToken?.isCancelled ?? false) {
      throw cancelToken!.cancelError ??
          DioException(
            requestOptions: RequestOptions(path: url),
            type: DioExceptionType.cancel,
            error: 'Cancelled during bypass verification retry wait',
          );
    }
  }

  // Bounded seed work: a hung jar/storage read must never hang the
  // (already successful) HTTP request it piggybacks on. Cancellation
  // is re-checked between steps, so post-cancel work is at most one
  // in-flight step (<= _seedIoTimeout).
  static const Duration _seedIoTimeout = Duration(seconds: 2);
  // Negative window PER HOST: when a host's jar holds no cf_clearance,
  // re-checking it on every successful request is unbounded disk work.
  // At most one jar probe per window per host; a later bypass
  // repopulates the caches directly (_saveRawCookies), so the window
  // cannot hide a freshly minted clearance for long.
  static const Duration _seedNegativeWindow = Duration(seconds: 30);
  final Map<String, DateTime> _seedNegativeUntilByHost = {};
  // Single-flight PER HOST: concurrent successful requests to the same
  // host share one seed; different hosts never suppress each other.
  final Map<String, Future<void>> _seedFlightsByHost = {};
  // Single-flight for the jar bridge itself, shared by both entry
  // points (_seedImageHeaderCache and direct seedBypassHeaderCacheFromJar
  // callers such as ReaderCubit) so they cannot race duplicate loads.
  Future<void>? _seedFromJarFlight;

  bool _seedNegativeActive(String host) {
    final until = _seedNegativeUntilByHost[host];
    if (until == null) return false;
    if (DateTime.now().isBefore(until)) return true;
    _seedNegativeUntilByHost.remove(host);
    return false;
  }

  void _seedNegativeMark(String host) {
    final now = DateTime.now();
    _seedNegativeUntilByHost.removeWhere((_, until) => !now.isBefore(until));
    if (_seedNegativeUntilByHost.length > 16) {
      _seedNegativeUntilByHost.clear();
    }
    _seedNegativeUntilByHost[host] = now.add(_seedNegativeWindow);
  }

  // Cold-start bridge: after app restart the static image-header caches are
  // empty even though the cookie jar still holds a valid cf_clearance.
  // Seed them from the jar so reader image requests (raw HttpClient, no
  // CookieManager interceptor) carry the clearance without re-running bypass.

  /// Awaits the shared per-host seed, but a caller cancellation wins the
  /// race immediately (the shared seed itself is tokenless and bounded,
  /// and keeps running for other callers joined to the same flight).
  Future<void> _awaitSeedImageHeaderCache(
    String url,
    CancelToken? cancelToken,
  ) async {
    // Start (or join) the shared flight even when already cancelled —
    // other callers may depend on it — but never make an
    // already-cancelled caller wait for it.
    final seed = _seedImageHeaderCache(url);
    if (cancelToken == null) {
      await seed;
      return;
    }
    if (cancelToken.isCancelled) return;
    await Future.any<void>([seed, cancelToken.whenCancel.then((_) {})]);
  }

  Future<void> _seedImageHeaderCache(String url) {
    final host = Uri.tryParse(url)?.host ?? '';
    if (host.isEmpty) return Future<void>.value();
    final existing = _seedFlightsByHost[host];
    if (existing != null) return existing;
    late final Future<void> flight;
    flight = _seedImageHeaderCacheInner(url).whenComplete(() {
      if (identical(_seedFlightsByHost[host], flight)) {
        _seedFlightsByHost.remove(host);
      }
    });
    _seedFlightsByHost[host] = flight;
    return flight;
  }

  Future<void> _seedImageHeaderCacheInner(String url) async {
    try {
      final host = Uri.parse(url).host;
      if (host.isEmpty) return;
      if (_cachedCookieHeaders[host] != null &&
          _cachedUserAgents[_baseUrl] != null) {
        return;
      }
      if (_seedNegativeActive(host)) {
        return;
      }
      // Single chokepoint: always seed through the jar-bridge flight
      // (shared with direct seedBypassHeaderCacheFromJar callers), so
      // both entry points can never read the same cold jar
      // concurrently or race cache writes. The bridge keys caches by
      // baseUrl; request-host misses additionally mark this host.
      await seedBypassHeaderCacheFromJar();
      if (_cachedCookieHeaders[host] == null) {
        _seedNegativeMark(host);
      }
    } catch (_) {
      // Best-effort (incl. seed timeouts); next successful bypass
      // repopulates caches anyway.
    }
  }

  /// Public cold-start bridge: re-seeds the static image-header caches from
  /// this adapter's persisted cookie jar + UA. Callers (e.g. download/reader
  /// entry points) invoke it before building image headers so a valid
  /// cf_clearance survives an app restart without opening a WebView first.
  /// Tokenless by design: the shared flight must never inherit one
  /// caller's cancellation and suppress seeding for joiners. Bounded
  /// by per-step IO timeouts; callers needing cancellation race their
  /// own await (see _awaitSeedImageHeaderCache).
  Future<void> seedBypassHeaderCacheFromJar() {
    final existing = _seedFromJarFlight;
    if (existing != null) return existing;
    late final Future<void> flight;
    flight = _seedBypassHeaderCacheFromJarInner().whenComplete(() {
      if (identical(_seedFromJarFlight, flight)) {
        _seedFromJarFlight = null;
      }
    });
    _seedFromJarFlight = flight;
    return flight;
  }

  Future<void> _seedBypassHeaderCacheFromJarInner() async {
    try {
      final uri = Uri.parse(_baseUrl);
      // Negative window (shared with _seedImageHeaderCache): repeated
      // cold misses (e.g. ReaderCubit's fast-path await on every
      // preloaded open) must not re-probe jar+storage each time.
      if (_seedNegativeActive(uri.host)) return;
      if (_cachedUserAgents[_baseUrl] == null ||
          _cachedUserAgents[_baseUrl]!.isEmpty) {
        final persistedUa = await _secureStorage
            .read(key: _uaKey)
            .timeout(_seedIoTimeout, onTimeout: () => null)
            .catchError((_) => null);
        if (persistedUa != null && persistedUa.isNotEmpty) {
          _cachedUserAgents[_baseUrl] = persistedUa;
          try {
            _cachedUserAgents[Uri.parse(_baseUrl).host] = persistedUa;
          } catch (_) {}
          // UA-only seed: the cookie check below may return early, so
          // publish the UA change here or cards keep the stale UA.
          _notifyImageHeadersSeeded();
        }
      }
      if (_cachedCookieHeaders[_baseUrl] != null &&
          _cachedCookieHeaders[_baseUrl]!.isNotEmpty) {
        return;
      }
      final cookies = await _cookieJar
          .loadForRequest(uri)
          .timeout(_seedIoTimeout);
      if (!cookies.any((c) => c.name == 'cf_clearance')) {
        _seedNegativeMark(uri.host);
        return;
      }
      _seedNegativeUntilByHost.remove(uri.host);
      final header = cookies.map((c) => '${c.name}=${c.value}').join('; ');
      _cachedCookieHeaders[_baseUrl] = header;
      _cachedCookieHeaders[uri.host] = header;
      _notifyImageHeadersSeeded();
    } catch (_) {
      // Best-effort; next successful bypass repopulates caches anyway.
    }
  }

  Future<void> _saveRawCookies(List<String> rawCookies, String urlStr) async {
    final uri = Uri.parse(urlStr);

    // Create new cookies ensuring path=/ and domain matches
    final cookiesToSave = rawCookies.map((s) {
      final parts = s.split('=');
      final key = parts[0].trim();
      final value = parts.length > 1 ? parts.sublist(1).join('=') : '';
      return Cookie(key, value)
        ..domain = uri.host
        ..path = '/';
    }).toList();

    await _cookieJar.saveFromResponse(uri, cookiesToSave);
    final cookieHeader = cookiesToSave
        .map((c) => '${c.name}=${c.value}')
        .join('; ');
    _cachedCookieHeaders[_baseUrl] = cookieHeader;
    _cachedCookieHeaders[uri.host] = cookieHeader;
    _notifyImageHeadersSeeded();
    _logger.d('Saved ${cookiesToSave.length} cookies to jar for ${uri.host}');
  }

  // ============ Authentication Focus ============

  // Login programmatically by fetching nonce and POSTing credentials
  Future<WebViewAuthResult> login({
    required String email,
    required String password,
    bool rememberMe = true,
  }) async {
    if (!_config.authEnabled || _config.loginUrl.isEmpty) {
      return WebViewAuthResult.failure('Authentication is not configured.');
    }

    _authState = WebViewAuthState.loggingIn;

    try {
      // 1. Getting Nonce
      final loginPageRes = await requestWithBypass<String>(_config.loginUrl);
      final nonceMatch = RegExp(_config.nonceRegex)
          .firstMatch(loginPageRes.data ?? '');
      final nonce = nonceMatch?.group(1) ?? '';

      if (nonce.isEmpty) {
        _authState = WebViewAuthState.error;
        return WebViewAuthResult.failure('Failed to extract login nonce.');
      }

      // 2. Submit Logic
      final postRes = await _dio.post(
        _config.loginUrl,
        data: {
          'koi_user_login': email,
          'koi_user_pass': password,
          'koi_login_nonce': nonce,
        },
        options: Options(
          contentType: Headers.formUrlEncodedContentType,
          followRedirects: false,
          validateStatus: (s) => s != null && s < 500,
        ),
      );

      // Check failure signs from form HTML response
      final postHtml = postRes.data.toString();
      if (postHtml.contains('Incorrect password') ||
          postHtml.contains('password you entered is incorrect')) {
        _authState = WebViewAuthState.error;
        return WebViewAuthResult.failure('Invalid email or password.');
      }

      // 3. Verify
      final verified = await _verifyLoginSession();
      if (verified) {
        _authState = WebViewAuthState.loggedIn;
        _email = email;
        _username = email.split('@').first;

        if (rememberMe) {
          // Password intentionally NOT persisted (security: no replay of
          // koi_user_pass at rest). Session verified via cookies instead.
          await _secureStorage.write(key: _keyEmail, value: email);
        }
        return WebViewAuthResult.success(_username!);
      }

      _authState = WebViewAuthState.error;
      return WebViewAuthResult.failure('Login verification failed.');
    } catch (e) {
      _authState = WebViewAuthState.error;
      return WebViewAuthResult.failure('Login failed: $e');
    }
  }

  // Used to check if we have a valid login session (usually by accessing bookmark endpoint)
  Future<bool> _verifyLoginSession() async {
    if (_config.bookmarkVerifyUrl.isNotEmpty) {
      try {
        final res = await _dio.get(
          _config.bookmarkVerifyUrl,
          options: Options(followRedirects: false),
        );
        // Accessing bookmark should return 200. If we get 302, it redirects to login=unauthenticated
        if (res.statusCode == 200) {
          return true;
        }
      } catch (_) {
        // Fallback to cookie verification below.
      }
    }

    if (_config.cookieVerifyKey.isNotEmpty) {
      final cookies = await getCookiesForDomain(_baseUrl);
      final cookieValue = cookies[_config.cookieVerifyKey];
      if (cookieValue != null && cookieValue.isNotEmpty) {
        return true;
      }
    }

    return false;
  }

  Future<bool> tryAutoLogin() async {
    if (!_config.authEnabled) return false;

    try {
      if (await _verifyLoginSession()) {
        _email = await _secureStorage.read(key: _keyEmail);
        _username = _email?.split('@').first;
        _authState = WebViewAuthState.loggedIn;
        return true;
      }
      // No password replay: expired session requires explicit re-login.
      return false;
    } catch (_) {
      return false;
    }
  }

  // Set session from external WebView login (e.g. native browser login flow).
  // [username] is the detected username from cookies.
  // [rawCookies] is a list of "key=value" strings from the WebView.
  Future<void> setExternalLogin({
    required String username,
    required List<String> rawCookies,
  }) async {
    if (rawCookies.isNotEmpty) {
      await _saveRawCookies(rawCookies, _baseUrl);
    }

    _authState = WebViewAuthState.loggedIn;
    _username = username;
    _email = '$username@external';

    // Save identity so tryAutoLogin can restore state
    await _secureStorage.write(key: _keyEmail, value: _email!);
    // No password for external sessions
  }

  Future<void> logout() async {
    await _cookieJar.deleteAll();
    await _secureStorage.delete(key: _keyEmail);

    _authState = WebViewAuthState.notLoggedIn;
    _email = null;
    _username = null;
  }
}

class _CappedMap<K, V> extends MapBase<K, V> {
  final int maxCapacity;
  final LinkedHashMap<K, V> _inner = LinkedHashMap<K, V>();

  _CappedMap(this.maxCapacity);

  @override
  V? operator [](Object? key) => _inner[key];

  @override
  void operator []=(K key, V value) {
    if (_inner.length >= maxCapacity && !_inner.containsKey(key)) {
      _inner.remove(_inner.keys.first);
    }
    _inner[key] = value;
  }

  @override
  void clear() => _inner.clear();

  @override
  Iterable<K> get keys => _inner.keys;

  @override
  V? remove(Object? key) => _inner.remove(key);
}
