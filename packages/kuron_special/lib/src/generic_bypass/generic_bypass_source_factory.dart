import 'package:dio/dio.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:logger/logger.dart';
import 'package:native_dio_adapter/native_dio_adapter.dart';

import '../webview_session/webview_session_adapter.dart';
import '../webview_dom/webview_chapter_extractor.dart';
import '../webview_dom/webview_dom_reader_source.dart';

// Reusable factory for any source that needs Cloudflare bypass via
// [WebViewSessionAdapter]. Wraps Dio with an interceptor that delegates
// GET requests through `requestWithBypass`.
///
// Register one instance per source ID, passing a pre-configured
// [WebViewSessionAdapter] with isolated cookie storage.
class GenericBypassSourceFactory implements SourceFactory {
  final String _sourceId;
  final Dio _dio;
  final WebViewSessionAdapter _sessionAdapter;
  final Logger _logger;
  final VideoStreamSniffer? videoStreamSniffer;
  final WebViewDomPageExtractor? webViewDomPageExtractor;

  GenericBypassSourceFactory({
    required this._sourceId,
    required this._dio,
    required this._sessionAdapter,
    required this._logger,
    this.videoStreamSniffer,
    this.webViewDomPageExtractor,
  });

  /// String-keyed copy of the config `network` block, or null when the
  /// block is absent or not a map. Never throws on malformed shapes.
  static Map<String, dynamic>? _networkBlockOf(Map<String, dynamic> config) {
    final raw = config['network'];
    if (raw is! Map) return null;
    return <String, dynamic>{
      for (final entry in raw.entries)
        if (entry.key is String) entry.key as String: entry.value,
    };
  }

  @override
  String get sourceId => _sourceId;

  @override
  ContentSource create(Map<String, dynamic> config) {
    // NativeAdapter improves TLS fingerprint to avoid CF detection
    try {
      _dio.httpClientAdapter = NativeAdapter(
        createCupertinoConfiguration: () =>
            URLSessionConfiguration.ephemeralSessionConfiguration(),
      );
    } catch (e) {
      _logger.w('$_sourceId: Failed to attach NativeAdapter: $e');
    }

    final interceptingDio = BypassDioInterceptor(
      baseDio: _dio,
      sessionAdapter: _sessionAdapter,
      logger: _logger,
    );

    // Mirror GenericSourceFactory: honor a declared `network.rateLimit`
    // block here too, otherwise bypass sources silently ignore it.
    // Malformed `network` shapes degrade to no limiter, never a throw.
    final rateLimiter = RateLimiter.fromNetwork(_networkBlockOf(config));
    if (rateLimiter != null) {
      _logger.d('$_sourceId: rate limiter enabled (${rateLimiter.delay})');
    }

    final inner = GenericHttpSource(
      rawConfig: config,
      dio: interceptingDio,
      logger: _logger,
      rateLimiter: rateLimiter,
      bypassCookieProvider: WebViewSessionAdapter.getCachedCookieHeaderForUrl,
      bypassUaProvider: WebViewSessionAdapter.getCachedUserAgentForUrl,
      videoStreamSniffer: videoStreamSniffer,
      webViewDomPageExtractor: webViewDomPageExtractor,
    );
    return _maybeWrapWebViewDom(inner, config);
  }

  /// JS-rendered readers (Next.js Server Action chapters): the HTML
  /// carries zero image URLs, so route chapter fetches through a
  /// headless WebView render. Opt-in per source via
  /// `scraper.selectors.reader.mode == 'webviewDom'`.
  ContentSource _maybeWrapWebViewDom(
    GenericHttpSource inner,
    Map<String, dynamic> config,
  ) {
    final scraper = config['scraper'] as Map?;
    final selectors = scraper?['selectors'] as Map?;
    final reader = selectors?['reader'] as Map?;
    if (webViewDomPageExtractor != null) return inner;
    if (reader?['mode'] != 'webviewDom') return inner;
    // Explicit opt-in for the direct visible-WebView route. Strict boolean:
    // only literal `true` opts in; missing, null, or non-boolean values
    // stay on the original fetch path. `reader.mode` semantics unchanged.
    final visibleOnly = reader?['visibleOnly'] == true;
    // Declarative ad-slot filter, enforced on the visible route only.
    // Absent or invalid config parses to null (no filtering).
    final contentFilter = ReaderContentFilter.parse(reader?['contentFilter']);
    final images = reader?['images'] as Map?;
    final selectorValue = images?['selector'];
    final selectors_ = selectorValue is List
        ? selectorValue.whereType<String>().toList()
        : <String>[selectorValue?.toString() ?? 'img'];
    final attribute = images?['attribute']?.toString();
    final paging = reader?['pagination'] as Map?;
    final next = paging?['next'];
    final pagePathSuffix = paging?['pagePathSuffix'];
    _logger.i(
      '$_sourceId: webview-dom reader enabled (selectors: $selectors_)',
    );
    final urlPatterns = (scraper?['urlPatterns'] as Map?)
        ?.cast<String, dynamic>();
    final chapterPatternCfg = urlPatterns?['chapter'];
    final chapterUrlPattern = chapterPatternCfg is String
        ? chapterPatternCfg
        : (chapterPatternCfg is Map
              ? chapterPatternCfg['url']?.toString()
              : null);
    return WebViewDomReaderSource(
      inner: inner,
      extractor: WebViewChapterExtractor(),
      baseUrl: (config['baseUrl'] ?? inner.baseUrl).toString(),
      visibleOnly: visibleOnly,
      chapterUrlPattern: chapterUrlPattern,
      contentFilter: contentFilter,
      imageSelectors: selectors_,
      pagination: next is String && pagePathSuffix is String
          ? (
              next: next,
              last: paging?['last'] as String?,
              pagePathSuffix: pagePathSuffix,
              maxPages: paging?['maxPages'] as int? ?? 200,
            )
          : null,
      imageAttributes: [
        if (attribute != null && attribute.isNotEmpty) attribute,
        'src',
      ],
      interactiveCollect: (pageUrl, script) => _sessionAdapter
          .runInteractivePageScript(url: pageUrl, pageFinishedScript: script),
    );
  }
}

// Dio wrapper that routes GET through [WebViewSessionAdapter.requestWithBypass]
// so Cloudflare 403 triggers native WebView bypass.
//
// Set [forwardSessionCookie] to forward a session cookie already present in
// `options.headers` (e.g. vihentai `laravel_session`) alongside cf_clearance.
class BypassDioInterceptor with DioMixin implements Dio {
  final Dio _baseDio;
  final WebViewSessionAdapter _sessionAdapter;
  final Logger _logger;
  final bool forwardSessionCookie;

  BypassDioInterceptor({
    required Dio baseDio,
    required this._sessionAdapter,
    required this._logger,
    this.forwardSessionCookie = false,
  }) : _baseDio = baseDio {
    options = baseDio.options;
    interceptors.addAll(baseDio.interceptors);
    httpClientAdapter = baseDio.httpClientAdapter;
  }

  @override
  Future<Response<T>> get<T>(
    String path, {
    Object? data,
    Map<String, dynamic>? queryParameters,
    Options? options,
    CancelToken? cancelToken,
    void Function(int, int)? onReceiveProgress,
  }) async {
    if (queryParameters != null && queryParameters.isNotEmpty) {
      final uri = Uri.parse(path).replace(queryParameters: queryParameters);
      path = uri.toString();
    }

    // Force 4xx to throw so WebViewSessionAdapter can detect CF 403
    // Redirects (3xx) remain non-throwing.
    var passthroughOptions = (options ?? Options()).copyWith(
      validateStatus: (status) => status != null && status < 400,
    );

    // Forward a session cookie already present in options.headers (e.g.
    // vihentai laravel_session) so the bypass sends it alongside cf_clearance.
    if (forwardSessionCookie && this.options.headers.containsKey('Cookie')) {
      final withCookie = Map<String, dynamic>.from(
        passthroughOptions.headers ?? <String, dynamic>{},
      );
      withCookie['Cookie'] = this.options.headers['Cookie'];
      passthroughOptions = passthroughOptions.copyWith(headers: withCookie);
    }

    return _sessionAdapter.requestWithBypass<T>(
      path,
      options: passthroughOptions,
      cancelToken: cancelToken,
    );
  }

  @override
  Future<Response<T>> request<T>(
    String path, {
    Object? data,
    Map<String, dynamic>? queryParameters,
    CancelToken? cancelToken,
    Options? options,
    void Function(int, int)? onSendProgress,
    void Function(int, int)? onReceiveProgress,
  }) {
    return _baseDio.request<T>(
      path,
      data: data,
      queryParameters: queryParameters,
      cancelToken: cancelToken,
      options: options,
      onSendProgress: onSendProgress,
      onReceiveProgress: onReceiveProgress,
    );
  }

  @override
  Future<Response<T>> post<T>(
    String path, {
    Object? data,
    Map<String, dynamic>? queryParameters,
    Options? options,
    CancelToken? cancelToken,
    void Function(int, int)? onSendProgress,
    void Function(int, int)? onReceiveProgress,
  }) async {
    // cf_clearance is UA-bound and the site challenges every endpoint —
    // inject the cached clearance + matching UA BEFORE the first attempt so a
    // valid session never trips the challenge (and never voids the clearance
    // by sending it under a mismatched UA).
    var effectiveOptions = options;
    final bypassCookie = WebViewSessionAdapter.getCachedCookieHeaderForUrl(
      path,
    );
    final bypassUa = WebViewSessionAdapter.getCachedUserAgentForUrl(path);
    if ((bypassCookie?.isNotEmpty ?? false) ||
        (bypassUa?.isNotEmpty ?? false)) {
      final preHeaders = Map<String, dynamic>.from(options?.headers ?? {});
      if ((bypassCookie?.isNotEmpty ?? false) &&
          !(preHeaders['Cookie']?.toString().contains('cf_clearance') ??
              false)) {
        preHeaders['Cookie'] = bypassCookie;
      }
      if (bypassUa?.isNotEmpty ?? false) {
        preHeaders['User-Agent'] = bypassUa;
      }
      effectiveOptions = (options ?? Options()).copyWith(headers: preHeaders);
    }

    try {
      return await _baseDio.post<T>(
        path,
        data: data,
        queryParameters: queryParameters,
        options: effectiveOptions,
        cancelToken: cancelToken,
        onSendProgress: onSendProgress,
        onReceiveProgress: onReceiveProgress,
      );
    } on DioException catch (e) {
      if (e.response?.statusCode != 403) rethrow;
      _logger.w('POST 403, triggering WebView bypass for $path');
      // Refresh cf_clearance for the base domain via GET, then retry POST
      await _sessionAdapter.requestWithBypass<dynamic>(
        _sessionAdapter.baseUrl,
        options: Options(headers: options?.headers),
        cancelToken: cancelToken,
      );
      final freshCookie = WebViewSessionAdapter.getCachedCookieHeaderForUrl(
        path,
      );
      final freshUa = WebViewSessionAdapter.getCachedUserAgentForUrl(path);
      final retryHeaders = Map<String, dynamic>.from(options?.headers ?? {});
      if (freshCookie != null && freshCookie.isNotEmpty) {
        retryHeaders['Cookie'] = freshCookie;
      }
      if (freshUa != null && freshUa.isNotEmpty) {
        retryHeaders['User-Agent'] = freshUa;
      }
      final retryOptions = (options ?? Options()).copyWith(
        headers: retryHeaders,
      );
      // Retry POST with fresh cookies/UA after bypass
      return await _baseDio.post<T>(
        path,
        data: data,
        queryParameters: queryParameters,
        options: retryOptions,
        cancelToken: cancelToken,
        onSendProgress: onSendProgress,
        onReceiveProgress: onReceiveProgress,
      );
    }
  }

  @override
  Future<Response<T>> put<T>(
    String path, {
    Object? data,
    Map<String, dynamic>? queryParameters,
    Options? options,
    CancelToken? cancelToken,
    void Function(int, int)? onSendProgress,
    void Function(int, int)? onReceiveProgress,
  }) {
    return _baseDio.put<T>(
      path,
      data: data,
      queryParameters: queryParameters,
      options: options,
      cancelToken: cancelToken,
      onSendProgress: onSendProgress,
      onReceiveProgress: onReceiveProgress,
    );
  }

  @override
  Future<Response<T>> head<T>(
    String path, {
    Object? data,
    Map<String, dynamic>? queryParameters,
    Options? options,
    CancelToken? cancelToken,
  }) {
    return _baseDio.head<T>(
      path,
      data: data,
      queryParameters: queryParameters,
      options: options,
      cancelToken: cancelToken,
    );
  }

  @override
  Future<Response<T>> delete<T>(
    String path, {
    Object? data,
    Map<String, dynamic>? queryParameters,
    Options? options,
    CancelToken? cancelToken,
  }) {
    return _baseDio.delete<T>(
      path,
      data: data,
      queryParameters: queryParameters,
      options: options,
      cancelToken: cancelToken,
    );
  }

  @override
  Future<Response<T>> patch<T>(
    String path, {
    Object? data,
    Map<String, dynamic>? queryParameters,
    Options? options,
    CancelToken? cancelToken,
    void Function(int, int)? onSendProgress,
    void Function(int, int)? onReceiveProgress,
  }) {
    return _baseDio.patch<T>(
      path,
      data: data,
      queryParameters: queryParameters,
      options: options,
      cancelToken: cancelToken,
      onSendProgress: onSendProgress,
      onReceiveProgress: onReceiveProgress,
    );
  }
}
