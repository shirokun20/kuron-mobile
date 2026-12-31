// Generic scraper adapter — handles HTML scraping sources.
///
// All extraction behaviour is driven purely by the source config JSON; the
// adapter has no knowledge of any specific source's CSS selectors or field
// naming conventions.
///
// ### Config schema expected by this adapter
///
// Each **list URL pattern** (home, search, genreSearch, …) is either a plain
// String (URL only) or a Map with at minimum a `"url"` key and a `"list"`
// sub-block:
///
// ```json
// "home": {
//   "url": "/",
//   "list": {
//     "container": ".utao",
//     "fields": {
//       "id":       { "selector": "a.series", "attribute": "href", "transform": "slug" },
//       "title":    { "selector": ".luf > a > h4" },
//       "coverUrl": { "selector": "img.ts-post-image", "attribute": "src" }
//     },
//     "pagination": { "next": ".hpage a.r", "alt": ".pagination .next.page-numbers" }
//   }
// }
// ```
///
// Patterns may declare `"inherits": "home"` to copy the parent pattern's
// `"list"` block (then optionally override individual keys locally).
///
// The **detail** selectors live in `scraper.selectors.detail`:
///
// ```json
// "detail": {
//   "fields": {
//     "title":    { "selector": ".entry-title" },
//     "coverUrl": { "selector": ".thumb img", "attribute": "src" },
//     "tags":     { "selector": ".seriestugenre a", "multi": true }
//   },
//   "chapters": {
//     "container": "#chapterlist li",
//     "fields": {
//       "id":    { "selector": ".chbox a", "attribute": "href", "transform": "slug" },
//       "title": { "selector": ".chapternum" },
//       "date":  { "selector": ".chapterdate" }
//     }
//   }
// }
// ```
///
// The **reader** config (for chapter image extraction) lives in
// `scraper.selectors.reader`:
///
// ```json
// "reader": {
//   "tsReaderRegex": "ts_reader\\.run\\((.*?)\\);",
//   "container": "#readerarea",
//   "images":    { "selector": "img", "attribute": "src" },
//   "nav": { "next": "a.next-chapter", "prev": "a.prev-chapter" }
// }
// ```
///
// ### URL template placeholders
// `{page}`, `{query}` (URI-encoded), `{tag}` (first included tag, kebab-case).
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:html/dom.dart' as dom;
import 'package:kuron_core/kuron_core.dart';
import 'package:logger/logger.dart';

import '../config/typed_config/dynamic_search_form.dart';
import '../mappers/generic_content_mapper.dart';
import '../models/source_config_runtime.dart';
import '../parsers/generic_html_parser.dart';
import '../parsers/html_field_extract.dart' as shared;
import '../parsers/html_isolate_parse.dart';
import '../parsers/secondary_fetch.dart';
import '../readers/base64_html_shell_decoder.dart';
import '../readers/chapter_protector.dart';
import '../readers/embed_host_extractor.dart';
import '../readers/reader_image_resolver.dart';
import '../readers/reader_text_chapter_rule.dart';
import '../readers/server_tab_extractor.dart';
import '../readers/subtitle_url_filter.dart';
import '../network/rate_limit_retry.dart';
import '../routing/search_query_routing.dart';
import '../url_builder/generic_url_builder.dart';
import 'generic_adapter.dart';
import 'fetch_error_hook.dart';

part 'generic_scraper_adapter_browse.dart';
part 'generic_scraper_adapter_raw_search.dart';
part 'generic_scraper_adapter_detail.dart';
part 'generic_scraper_adapter_reader.dart';

// ### Module map
// - `adapters/generic_scraper_adapter.dart` — adapter entrypoints
//   (implements [GenericAdapter]), shared HTTP / secondary-fetch plumbing,
//   constructor + caches. Method bodies live in the part files below;
//   behavior is unchanged from the pre-split single file.
// - `generic_scraper_adapter_browse.dart` — search + list-page fetching,
//   pagination cursors, POST/nonce search, redirect fallback.
// - `generic_scraper_adapter_detail.dart` — detail / related / comments +
//   chaotic-payload + field-extraction helpers.
// - `generic_scraper_adapter_reader.dart` — chapter images + reader helpers.
// - `readers/reader_image_resolver.dart` — chapter-image mode handlers
//   (chapterData / base64 / slides / preview-CDN / hentaiFox / ajax field
//   extraction / sanitize + normalize).
// - `routing/search_query_routing.dart` — URL pattern lookup, page params,
//   query encoding, category routes, percent decoding.

/// Offline WebView stream sniffer injected by the host app.
///
/// The adapter is pure Dart and never touches a WebView. When episode HTML
/// carries no direct stream (JS-computed embed player), the host app may
/// supply this callback to load the page off-adapter, sniff its network
/// traffic for stream URLs, and return them. Each returned map carries the
/// stream in `'url'` with an optional per-stream `'referer'` override.
typedef VideoStreamSniffer = Future<List<Map<String, dynamic>>> Function({
  required String url,
  Map<String, String>? headers,
  int? timeoutMs,
  List<String>? allowedHosts,
  List<String>? extraAdHosts,
  List<String>? enforceAllowedHosts,
  Map<String, dynamic>? sniffQueryStrip,
  List<String>? sniffTriggerSelectors,
  // Item #242 Fix A: explicit source bypass policy from the owning
  // config (null = non-bypass). The app-layer sniffer applies UA
  // precedence ONLY when true — a stored bypass UA for the target host
  // wins, otherwise the config UA in [headers] is stripped downstream.
  bool? requiresBypass,
});

/// Result of extracting a single page's DOM via [WebViewDomPageExtractor].
class WebViewDomPageResult {
  const WebViewDomPageResult({
    required this.images,
    this.nextHref,
    this.lastHref,
    this.resolvedUrl,
    this.cancelled = false,
  });

  const WebViewDomPageResult.cancelled()
    : images = const [],
      nextHref = null,
      lastHref = null,
      resolvedUrl = null,
      cancelled = true;

  final List<String> images;
  final String? nextHref;
  final String? lastHref;
  final String? resolvedUrl;
  final bool cancelled;
}

/// Narrow DOM extractor for `reader.mode: "webviewDom"` pages.
///
/// Loads [url] in an ordinary user-visible authorized WebView, validates
/// same-origin, queries [imageSelector] for [imageAttribute] (plus optional
/// [nextSelector] / [lastSelector] hrefs), and returns extracted values
/// without exposing a general-purpose JS bridge or credentials.
typedef WebViewDomPageExtractor = Future<WebViewDomPageResult?> Function({
  required String url,
  required String imageSelector,
  required String imageAttribute,
  String? nextSelector,
  String? lastSelector,
  Map<String, String>? headers,
  Duration timeout,
  CancelToken? cancelToken,
});

class GenericScraperAdapter implements GenericAdapter {
  @override
  Duration get detailTimeout => const Duration(seconds: 30);

  final Dio _dio;
  final GenericUrlBuilder _urlBuilder;
  final GenericHtmlParser _parser;
  final Logger _logger;
  final String _sourceId;
  final VideoStreamSniffer? videoStreamSniffer;
  final WebViewDomPageExtractor? webViewDomPageExtractor;
  late final ReaderImageResolver _readerImages;
  late final ChapterProtectorDecoder _chapterProtector;

  late final SearchQueryRouting _searchRouting;
  final Future<void> Function()? _delayApplier;
  final RateLimiter? _rateLimiter;

  /// Hard caps for the per-adapter query-history maps. Every filter query
  /// widens the pagination/overlap/nonce key space, so without caps a long
  /// session retains one entry per distinct query forever. Eviction only
  /// costs a safe re-fetch (cursor re-prime, skipped overlap guard, nonce
  /// bootstrap GET) — never wrong results.
  static const int _maxPaginationCursorEntries = 256;
  static const int _maxPrevPageIdEntries = 256;
  static const int _maxSearchNonceEntries = 64;

  final _BoundedLruMap<String, String> _paginationCursorCache =
      _BoundedLruMap<String, String>(_maxPaginationCursorEntries);

  /// Previous-page item IDs per pagination scope, used by the overlap guard
  /// to stop fake pagination (server repeats page 1 with HTTP 200).
  final _BoundedLruMap<String, Set<String>> _prevPageIds =
      _BoundedLruMap<String, Set<String>>(_maxPrevPageIdEntries);

  /// In-memory cache of bootstrapped search nonces, keyed by bootstrap URL.
  /// Rawkuma-style `admin-ajax.php` search endpoints rotate the nonce roughly
  /// every 12h; entries older than [_searchNonceTtl] are re-fetched.
  final _BoundedLruMap<String, _SearchNonceEntry> _nonceCache =
      _BoundedLruMap<String, _SearchNonceEntry>(_maxSearchNonceEntries);

  static const Duration _searchNonceTtl = Duration(hours: 1);

  /// Current query-history sizes, for tests and diagnostics.
  int get paginationCursorCacheSizeForTesting => _paginationCursorCache.length;
  int get prevPageIdsCacheSizeForTesting => _prevPageIds.length;
  int get searchNonceCacheSizeForTesting => _nonceCache.length;

  static int get maxPaginationCursorEntriesForTesting =>
      _maxPaginationCursorEntries;
  static int get maxPrevPageIdEntriesForTesting => _maxPrevPageIdEntries;
  static int get maxSearchNonceEntriesForTesting => _maxSearchNonceEntries;

  /// Default extractor for WordPress `get_nonce` responses shaped like
  /// `<input ... name='search_nonce' value='…'>`. A pattern may override it
  /// with its own `nonce.pattern` (first capture group wins).
  static const String _defaultSearchNoncePattern =
      r'''search_nonce[^>]*?value=['"]([^'"]+)''';

  GenericScraperAdapter({
    required this._dio,
    required GenericUrlBuilder urlBuilder,
    required GenericHtmlParser parser,
    required Logger logger,
    required String sourceId,
    this._delayApplier,
    this._rateLimiter,
    this.videoStreamSniffer,
    this.webViewDomPageExtractor,
  }) : _urlBuilder = urlBuilder,
       _parser = parser,
       _logger = logger,
       _sourceId = sourceId {
    _readerImages = ReaderImageResolver(
      urlBuilder: urlBuilder,
      parser: parser,
      logger: logger,
      sourceId: sourceId,
    );
    _chapterProtector = ChapterProtectorDecoder(
      logger: logger,
      sourceId: sourceId,
    );
    _searchRouting = SearchQueryRouting(logger: logger, sourceId: sourceId);
  }

  @override
  Future<List<Chapter>> fetchChapters(
    String contentId,
    Map<String, dynamic> rawConfig, {
    String? language,
    List<String>? languages,
    String? scanGroup,
    int? page,
    int? offset,
    int? limit,
    CancelToken? cancelToken,
  }) async => const <Chapter>[];

  Future<void> _prepareRequestDelay() async {
    if (_delayApplier != null) {
      await _delayApplier();
    }
  }

  /// One attempt: request delay + rate limiter, no retry. Kept separate
  /// so status-aware callers (permissive `validateStatus < 500` paths
  /// that receive 429 as a Response) can drive
  /// [executeWithRateLimitRetry] themselves without nesting loops.
  Future<T> _executeRequestOnce<T>(Future<T> Function() request) async {
    await _prepareRequestDelay();
    if (_rateLimiter == null) {
      return request();
    }
    return _rateLimiter.execute(request);
  }

  Future<T> _executeRequest<T>(Future<T> Function() request) {
    return executeWithRateLimitRetry<T>(
      () => _executeRequestOnce<T>(request),
      logger: _logger,
    );
  }

  /// Applies the config-driven bare-slug fallback (see
  /// [SearchQueryRouting.normalizeBareContentId]) to a content/chapter
  /// id before it is substituted into a `/{id}` detail/chapter template.
  String _normalizedContentId(
    String contentId,
    Map<String, dynamic> rawConfig,
  ) {
    final scraper = (rawConfig['scraper'] as Map?)?.cast<String, dynamic>();
    return _searchRouting.normalizeBareContentId(contentId, scraper);
  }
  // ── Adapter entrypoints (bodies live in part files) ────────────────────────

  @override
  Future<AdapterSearchResult> search(
    SearchFilter filter,
    Map<String, dynamic> rawConfig, {
    CancelToken? cancelToken,
  }) => _searchImpl(filter, rawConfig, cancelToken: cancelToken);

  @override
  Future<AdapterDetailResult> fetchDetail(
    String contentId,
    Map<String, dynamic> rawConfig, {
    CancelToken? cancelToken,
  }) => _fetchDetailImpl(contentId, rawConfig, cancelToken: cancelToken);

  @override
  Future<List<Content>> fetchRelated(
    String contentId,
    Map<String, dynamic> rawConfig, {
    CancelToken? cancelToken,
  }) => _fetchRelatedImpl(contentId, rawConfig, cancelToken: cancelToken);

  @override
  Future<List<Comment>> fetchComments(
    String contentId,
    Map<String, dynamic> rawConfig, {
    CancelToken? cancelToken,
  }) => _fetchCommentsImpl(contentId, rawConfig, cancelToken: cancelToken);

  @override
  Future<ChapterData?> fetchChapterImages(
    String chapterId,
    Map<String, dynamic> rawConfig, {
    CancelToken? cancelToken,
  }) => _fetchChapterImagesImpl(chapterId, rawConfig, cancelToken: cancelToken);

  /// Build a `Cookie` header value from a `reader.cookies` declaration.
  /// Names and values support `{id}` / `{contentId}` substitution with the
  /// normalized chapter id, plus `{slug}` for the last path segment — live
  /// hentaikun config declares `{"{slug}/read": "2"}` while chapter ids may
  /// carry a category prefix (`original-doujins-series/<slug>`). Returns
  /// null when the declaration is absent or yields no pairs.
  String? _readerCookiesHeader(dynamic cookiesDef, String idValue) {
    if (cookiesDef is! Map || cookiesDef.isEmpty) return null;
    final slug = idValue.split('/').where((s) => s.isNotEmpty).last;
    String substitute(String raw) => raw
        .replaceAll('{id}', idValue)
        .replaceAll('{contentId}', idValue)
        .replaceAll('{slug}', slug);
    final pairs = <String>[];
    for (final entry in cookiesDef.entries) {
      final name = substitute(entry.key.toString());
      final value = substitute(entry.value.toString());
      if (name.isEmpty) continue;
      pairs.add('$name=$value');
    }
    if (pairs.isEmpty) return null;
    return pairs.join('; ');
  }

  Map<String, dynamic> _resolveRequestHeaders(
    Map<String, dynamic> rawConfig, {
    required String fallbackReferer,
    Map? readerConfig,
    String? cookieId,
  }) {
    final headers = <String, dynamic>{};
    final network = rawConfig['network'];
    if (network is Map<String, dynamic>) {
      final rawHeaders = network['headers'];
      if (rawHeaders is Map<String, dynamic>) {
        headers.addAll(rawHeaders);
      }
    }

    // ponytail: reader.cookies — per-request cookies for cookie-gated readers
    // (hentaikun `{slug}/read=2` all-pages mode). Scoped to reader fetches
    // only; never clobbers an explicit config `Cookie`.
    if (cookieId != null) {
      final cookieValue = _readerCookiesHeader(
        readerConfig?['cookies'],
        cookieId,
      );
      if (cookieValue != null && cookieValue.isNotEmpty) {
        final existing = headers['Cookie']?.toString();
        headers['Cookie'] = (existing == null || existing.isEmpty)
            ? cookieValue
            : '$existing; $cookieValue';
      }
    }

    headers.putIfAbsent('Referer', () => fallbackReferer);
    return headers;
  }

  /// Default ceiling for [decodeBase64HtmlShell] when the config declares no
  /// `responseMaxDecodedBytes`. Shells decode to ordinary catalogue HTML
  /// (observed ~1 MB), so 4 MB leaves ample headroom.
  static const int _defaultShellMaxDecodedBytes = 4 * 1024 * 1024;

  /// Opt-in document transform for scraper HTML fetches. Declared as
  /// `scraper.responseTransform: "base64HtmlShell"` (or equivalently
  /// `scraper.response.transform`); any other value — or none — returns
  /// [body] untouched. The Yeshex shell decodes to plain HTML which the
  /// normal DOM pipeline then parses; challenge/malformed/oversized shells
  /// pass through unchanged per the decoder contract.
  String _applyScraperResponseTransform(
    String body,
    Map<String, dynamic> rawConfig,
  ) {
    final scraper = rawConfig['scraper'];
    if (scraper is! Map) return body;
    final nested = scraper['response'];
    final transform =
        scraper['responseTransform'] ??
        (nested is Map ? nested['transform'] : null);
    if (transform != 'base64HtmlShell') return body;
    final nestedMax = nested is Map ? nested['maxDecodedBytes'] : null;
    final maxDecodedBytes =
        (scraper['responseMaxDecodedBytes'] as num?)?.toInt() ??
        (nestedMax as num?)?.toInt() ??
        _defaultShellMaxDecodedBytes;
    String? failureReason;
    int? failureCompressedBytes;
    int? failureDecodedBytes;
    final decoded = decodeBase64HtmlShell(
      body,
      maxDecodedBytes: maxDecodedBytes,
      onFailure: (reason, {compressedBytes, decodedBytes}) {
        failureReason = reason;
        failureCompressedBytes = compressedBytes;
        failureDecodedBytes = decodedBytes;
      },
    );
    if (failureReason != null &&
        (failureReason != 'no_match' ||
            body.trimLeft().startsWith('<script') ||
            body.contains('atob('))) {
      final baseUrl = rawConfig['baseUrl'];
      final host = baseUrl is String ? Uri.tryParse(baseUrl)?.host : null;
      final safeHost = (host == null || host.isEmpty) ? 'unknown' : host;
      _logger.w(
        'responseTransform=base64HtmlShell '
        'stage=decode reason=$failureReason host=$safeHost '
        'rawLen=${body.length} '
        'compressedBytes=${failureCompressedBytes ?? -1} '
        'decodedBytes=${failureDecodedBytes ?? -1}',
      );
    }
    return decoded;
  }

  /// Absolute `/wp-admin/admin-ajax.php` endpoint for a page URL, keeping only
  /// scheme + host. `Uri.replace(query: '')` still emits a trailing `?`, so
  /// build from the parsed parts instead of string-concatenating the path.
  static String adminAjaxUrl(String pageUrl) {
    final uri = Uri.parse(pageUrl);
    return Uri(
      scheme: uri.scheme,
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
      path: '/wp-admin/admin-ajax.php',
    ).toString();
  }

  // ── Private: two-step (secondary) fetch ────────────────────────────────────

  // Executes the generic `secondaryFetch` contract:
  //   1. extract the one-time token from the first response with
  //      `spec.tokenPattern`;
  //   2. GET `spec.url` (template with `{origin}` / `{key}` / extras) using
  //      the source headers plus the page `Referer`;
  //   3. decode the payload (`payloadPath` + optional CJK-XOR `decodeKey`).
  //
  // Returns `null` — never throws — on every failure mode (no token, expired
  // key → 404, network error, undecodable body) so callers keep their static
  // HTML/SEO fallback. Cancellation is the only rethrown exception.
  Future<dynamic> _fetchSecondaryPayload({
    required SecondaryFetchSpec spec,
    required String pageUrl,
    required String pageBody,
    required Map<String, dynamic> rawConfig,
    CancelToken? cancelToken,
    Map<String, String> extra = const <String, String>{},
  }) async {
    // Token scan + payload decode run on worker isolates: both touch large
    // strings (full page HTML, XOR loop, JSON parses) that used to block
    // the UI isolate on every list/detail/reader call.
    final key = await SecondaryFetchSpec.resolveTokenInIsolate(
      pageBody,
      spec.tokenPattern,
    );
    _throwIfCancelled(cancelToken, pageUrl);
    if (key == null) {
      _logger.d('$_sourceId secondaryFetch: no token found in $pageUrl');
      return null;
    }

    final target = spec.resolveUrl(pageUrl: pageUrl, key: key, extra: extra);
    final headers = _resolveRequestHeaders(rawConfig, fallbackReferer: pageUrl);
    // The secondary endpoint validates the page `Referer`; config decides
    // whether that is the full page URL, the bare origin, or a fixed value.
    headers['Referer'] = spec.resolveReferer(pageUrl);

    try {
      final response = await _executeRequest<Response<String>>(
        () => _dio.get<String>(
          target,
          cancelToken: cancelToken,
          options: Options(
            responseType: ResponseType.plain,
            headers: headers,
            receiveTimeout: spec.timeout,
            // Expired keys answer 404 with a JSON error body; treat every
            // non-5xx as "decode or fall back" instead of throwing.
            validateStatus: (status) => status != null && status < 500,
          ),
        ),
      );

      final status = response.statusCode ?? 0;
      if (status < 200 || status >= 300) {
        _logger.d('$_sourceId secondaryFetch: HTTP $status for $target');
        return null;
      }

      // Cancellation during the network wait must not pay for a decode.
      _throwIfCancelled(cancelToken, target);
      final payload = await SecondaryFetchSpec.decodeBodyInIsolate(
        response.data ?? '',
        payloadPath: spec.payloadPath,
        decodeKey: spec.decodeKey,
      );
      if (payload == null) {
        _logger.d(
          '$_sourceId secondaryFetch: undecodable payload from $target',
        );
      }
      return payload;
    } catch (e) {
      if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
      _logger.w('$_sourceId secondaryFetch failed for $target: $e');
      return null;
    }
  }

  /// Throws a cancel [DioException] when [cancelToken] fired while awaiting
  /// an isolate hop or network response, so superseded fetches never pay
  /// for decode work they no longer need.
  void _throwIfCancelled(CancelToken? cancelToken, String path) {
    if (cancelToken?.isCancelled == true) {
      throw DioException(
        requestOptions: RequestOptions(path: path),
        type: DioExceptionType.cancel,
        error: 'Cancelled secondaryFetch for $path',
      );
    }
  }

  // ── Private: field extraction ──────────────────────────────────────────────

  // Extract a fields map from a full [dom.Document] (detail pages).
  // ── chaotic_payload decoding (Next.js obfuscated JSON) ─────────────────────
  //
  // Nicomanga (2026-08 redesign) embeds detail/reader data as
  // `self.__next_f.push([1,"<obfuscated>"])` where each character is
  // `char - 0x4E00` then XOR'd with a rotating key byte:
  //   `(codePointAt(i) - 19968) ^ key.charCodeAt(i % key.length)`
  // The key is fixed per site (nicomanga: "NicoMangaX2"), config-driven
  // via `scraper.selectors.detail.chaoticKey` / `reader.chaoticKey`.

  /// URL-path prefix list for the detail tag fallback, derived from the
  /// configured `urlPatterns` entry ([patternKey], e.g. `genreSearch` →
  /// `/publication-genre/`). Null when unconfigured so the shared
  /// extraction defaults apply.
  static List<String>? _taxonomyPrefix(
    Map<String, dynamic> urlPatternsCfg,
    String patternKey,
  ) {
    final prefix = shared.taxonomyPrefixFromPattern(urlPatternsCfg[patternKey]);
    return prefix == null ? null : <String>[prefix];
  }

  // Normalise a field definition value to `Map<String, dynamic>`.
  // Shared pure twin in `html_field_extract.dart` (isolate-safe).
  Map<String, dynamic>? _toDefMap(dynamic def) => shared.toDefMap(def);
  static const _maxPrimePages = 10;
}

/// Cached search-nonce value with its fetch time for TTL expiry.
/// Plain internal holder — no serialization, so no Freezed/codegen.
class _SearchNonceEntry {
  final String value;
  final DateTime fetchedAt;

  const _SearchNonceEntry({required this.value, required this.fetchedAt});
}

/// Insertion-ordered LRU map with a hard entry cap for adapter
/// query-history caches. Reads refresh recency; writes evict the
/// least-recently-used entries first. Key/value shapes are unchanged —
/// callers keep using `[]`/`[]=`/`remove` — so eviction only causes a safe
/// re-fetch in the cursor, overlap-guard, and nonce paths.
class _BoundedLruMap<K, V> {
  _BoundedLruMap(this.maxEntries);

  final int maxEntries;
  final LinkedHashMap<K, V> _map = LinkedHashMap<K, V>();

  V? operator [](K key) {
    final value = _map.remove(key);
    if (value == null) return null;
    _map[key] = value;
    return value;
  }

  void operator []=(K key, V value) {
    _map.remove(key);
    _map[key] = value;
    while (_map.length > maxEntries) {
      _map.remove(_map.keys.first);
    }
  }

  void remove(K key) {
    _map.remove(key);
  }

  int get length => _map.length;
}
