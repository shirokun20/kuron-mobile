// Config-driven [ContentSource] implementation.
///
// [GenericHttpSource] delegates all HTTP operations to either a
// [GenericRestAdapter] (JSON API) or a [GenericScraperAdapter] (HTML scraping)
// based on which block is present in the raw config JSON.
library;

import 'package:dio/dio.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:logger/logger.dart';

import 'adapters/generic_adapter.dart';
import 'cancel_token_bridge.dart';
import 'adapters/generic_rest_adapter.dart';
import 'adapters/generic_scraper_adapter.dart';
import 'filters/generic_filter_transformer.dart';
import 'network/rate_limit_retry.dart';
import 'parsers/generic_html_parser.dart';
import 'parsers/generic_json_parser.dart';
import 'plugins/source_plugin.dart';
import 'url_builder/generic_url_builder.dart';

// A [ContentSource] that is entirely driven by a JSON config map.
///
// No Dart code changes are required to add a new provider — only a new JSON
// config file is needed. The config must contain either an `api` block
// (REST/JSON) or a `scraper` block (HTML scraping).
typedef BypassCookieProvider = String? Function(String url);
typedef BypassUaProvider = String? Function(String url);

class GenericHttpSource implements ContentSource {
  final Map<String, dynamic> _rawConfig;
  final Dio _dio;
  final HeadersGenerator? _headersGenerator;
  final DelayApplier? _delayApplier;
  final RateLimiter? _rateLimiter;

  /// Test-only view of the wired limiter (factory wiring coverage).
  RateLimiter? get debugRateLimiter => _rateLimiter;
  final GenericAdapter _adapter;
  final GenericFilterTransformer filterTransformer;
  final Logger _logger;
  final BypassCookieProvider? _bypassCookieProvider;
  final BypassUaProvider? _bypassUaProvider;
  // Hosts already warned about for a bypass-cookie miss in
  // getImageDownloadHeaders (bounded: cleared when full). Sanitized
  // diagnostics only — host + presence booleans, never URLs/values.
  final Set<String> _bypassMissLoggedHosts = <String>{};
  late final GenericAdapter _detailAdapter;

  // Cached values from config
  final String _id;
  final String _displayName;
  final String _baseUrl;
  final String _iconPath;
  final bool _requiresBypass;
  final Map<String, String> _defaultHeaders;
  final int? _brandColorValue;

  GenericHttpSource({
    required Map<String, dynamic> rawConfig,
    required Dio dio,
    required Logger logger,
    HeadersGenerator? headersGenerator,
    DelayApplier? delayApplier,
    RateLimiter? rateLimiter,
    GenericAdapter? adapterOverride,
    VideoStreamSniffer? videoStreamSniffer,
    WebViewDomPageExtractor? webViewDomPageExtractor,
    this._bypassCookieProvider,
    this._bypassUaProvider,
  }) : _rawConfig = rawConfig,
       _dio = dio,
       _headersGenerator = headersGenerator,
       _delayApplier = delayApplier,
       _rateLimiter = rateLimiter,
       _logger = logger,
       filterTransformer = const GenericFilterTransformer(),
       _id = rawConfig['source'] as String? ?? 'unknown',
       _displayName = _resolveDisplayName(rawConfig),
       _baseUrl = rawConfig['baseUrl'] as String? ?? '',
       _iconPath =
           rawConfig['iconPath'] as String? ??
           (rawConfig['ui'] as Map<String, dynamic>?)?['iconPath'] as String? ??
           'assets/images/sources/generic.png',
       _requiresBypass = _networkValue(rawConfig, 'requiresBypass') == true,
       _defaultHeaders = _resolveHeaders(rawConfig),
       _brandColorValue = _resolveBrandColor(rawConfig),
       _adapter =
           adapterOverride ??
           _buildAdapter(
             rawConfig,
             dio,
             logger,
             headersGenerator,
             delayApplier,
             rateLimiter,
             videoStreamSniffer,
             webViewDomPageExtractor,
           ) {
    _detailAdapter =
        adapterOverride ??
        _buildDetailAdapter(
          rawConfig,
          dio,
          logger,
          _adapter,
          delayApplier,
          rateLimiter,
          videoStreamSniffer,
          webViewDomPageExtractor,
        );
  }

  // ── ContentSource identity ─────────────────────────────────────────────────

  @override
  String get id => _id;

  @override
  String get displayName => _displayName;

  @override
  String get baseUrl => _baseUrl;

  @override
  String get iconPath => _iconPath;

  @override
  bool get requiresBypass => _requiresBypass;

  @override
  int? get brandColor => _brandColorValue;

  @override
  String get refererHeader => '$_baseUrl/';

  // ── Search capabilities ────────────────────────────────────────────────────

  @override
  SearchCapabilities get searchCapabilities {
    final search = _rawConfig['searchConfig'] as Map<String, dynamic>?;
    final supportsExclude = search?['supportsTagExclusion'] as bool? ?? false;
    return SearchCapabilities(
      supportsTagExclusion: supportsExclude,
      supportsAdvancedSyntax: false,
      availableFilters: const [FilterType.tag],
      availableSorts: SortOption.values,
      contentIdPattern: r'.*',
      searchHelpText: 'Enter keywords to search...',
    );
  }

  // ── Filter list ────────────────────────────────────────────────────────────

  @override
  FilterList get filterList {
    // Filters can be declared in config; for now return empty.
    // Future: parse config `filters` array into SourceFilter instances.
    return const [];
  }

  // ── Core operations ────────────────────────────────────────────────────────

  @override
  Future<ContentListResult> search(
    SearchFilter filter, {
    OnCancelRegister? onCancel,
  }) async {
    final result = await _adapter.search(
      filter,
      _rawConfig,
      cancelToken: bridgeOnCancel(onCancel),
    );
    return ContentListResult(
      contents: result.items,
      currentPage: filter.page,
      totalPages:
          result.totalPages ??
          (result.hasNextPage ? filter.page + 1 : filter.page),
      totalCount: result.totalItems ?? result.items.length,
      hasNext: result.hasNextPage,
      hasPrevious: filter.page > 1,
    );
  }

  @override
  Future<Content> getDetail(
    String contentId, {
    OnCancelRegister? onCancel,
  }) async {
    final result = await _detailAdapter.fetchDetail(
      contentId,
      _rawConfig,
      cancelToken: bridgeOnCancel(onCancel),
    );
    return result.content.copyWith(imageUrls: result.imageUrls);
  }

  /// Detail wall-clock budget requested by the underlying adapter
  /// (default 30s). Repositories should pass this to deduplication so
  /// slow-but-healthy sources (headless WebView) are not killed early.
  Duration get detailTimeout => _adapter.detailTimeout;

  @override
  Future<ContentListResult> getList({
    int page = 1,
    SortOption sort = SortOption.newest,
    OnCancelRegister? onCancel,
  }) async {
    final filter = SearchFilter(query: '', page: page, sort: sort);
    return search(filter, onCancel: onCancel);
  }

  @override
  Future<ContentListResult> getPopular({
    PopularTimeframe timeframe = PopularTimeframe.allTime,
    int page = 1,
    OnCancelRegister? onCancel,
  }) async {
    final sort = _timeframeToSort(timeframe);
    return getList(page: page, sort: sort, onCancel: onCancel);
  }

  @override
  Future<List<Content>> getRandom({int count = 1}) async {
    try {
      final api = _rawConfig['api'] as Map<String, dynamic>?;
      final scraper = _rawConfig['scraper'] as Map<String, dynamic>?;
      final endpoints =
          (api?['endpoints'] as Map<String, dynamic>?) ?? const {};
      final configuredRandomEndpoint =
          endpoints['random']?.toString().trim() ?? '';
      final scraperRandomEndpoint =
          ((scraper?['endpoints'] as Map<String, dynamic>?)?['random']
              ?.toString()
              .trim() ??
          scraper?['randomUrl']?.toString().trim() ??
          '');

      final useApiRandomEndpoint = configuredRandomEndpoint.isNotEmpty;
      final randomEndpoint = useApiRandomEndpoint
          ? configuredRandomEndpoint
          : scraperRandomEndpoint;
      final apiBase = api?['apiBase']?.toString() ?? _baseUrl;
      final requestBaseUrl = useApiRandomEndpoint ? apiBase : _baseUrl;

      if (randomEndpoint.isEmpty) {
        if (api != null) {
          _logger.d(
            '$_id: getRandom not supported — missing api.endpoints.random in config',
          );
        } else if (scraper != null) {
          _logger.d(
            '$_id: getRandom not supported for scraper source — random scraping endpoint not implemented (config value: "$scraperRandomEndpoint")',
          );
        } else {
          _logger.d('$_id: getRandom not supported — no api/scraper block');
        }
        return const [];
      }

      _logger.i('$_id: Fetching random galleries (count: $count)');
      final results = <Content>[];

      for (var index = 0; index < count; index++) {
        try {
          final url = Uri.parse(requestBaseUrl)
              .resolve(randomEndpoint)
              .toString();
          _logger.d('$_id: Random request #${index + 1}: GET $url');

          await _prepareRandomRequest(referer: _baseUrl);
          final response = await _executeRequest<dynamic>(
            () => _dio.get<dynamic>(
              url,
              options: Options(
                headers: _mergeHeaders(_dio.options.headers, {
                  if (useApiRandomEndpoint &&
                      !_defaultHeaders.containsKey('Accept'))
                    'Accept': 'application/json',
                  if (!_defaultHeaders.containsKey('Referer'))
                    'Referer': refererHeader,
                }),
              ),
            ),
          );

          final contentId = _extractRandomContentId(response.data, response);
          if (contentId == null || contentId.isEmpty) {
            _logger.w(
              '$_id: Failed to extract content ID from random response',
            );
            continue;
          }

          _logger.d('$_id: Extracted content ID: $contentId from random');
          final detail = await getDetail(contentId);
          results.add(detail);
        } catch (e) {
          _logger.w('$_id: Failed to fetch random gallery ${index + 1}: $e');
        }
      }

      _logger.i(
        '$_id: Successfully fetched ${results.length}/$count random galleries',
      );
      return results;
    } catch (e, stackTrace) {
      _logger.e(
        '$_id: Failed to get random galleries',
        error: e,
        stackTrace: stackTrace,
      );
      return const [];
    }
  }

  Future<void> _prepareRandomRequest({String? referer}) async {
    if (_delayApplier != null) {
      await _delayApplier();
    }

    if (_headersGenerator != null) {
      final generatedHeaders = _headersGenerator(referer: referer);
      _dio.options.headers = _mergeHeaders(
        _dio.options.headers,
        generatedHeaders,
      );
      return;
    }

    if (_defaultHeaders.isNotEmpty) {
      _dio.options.headers = _mergeHeaders(
        _dio.options.headers,
        _defaultHeaders,
      );
    }
  }

  Map<String, dynamic> _mergeHeaders(
    Map<String, dynamic>? base,
    Map<String, dynamic> extra,
  ) {
    final merged = <String, dynamic>{...?base, ...extra};
    return merged;
  }

  // Extract content ID from a random API response.
  String? _extractRandomContentId(dynamic data, Response<dynamic> response) {
    try {
      final candidateUrls = <String>{
        response.realUri.toString(),
        response.requestOptions.uri.toString(),
        ...response.redirects.map((redirect) => redirect.location.toString()),
      };
      for (final candidateUrl in candidateUrls) {
        final contentIdFromUrl = parseContentIdFromUrl(candidateUrl);
        if (contentIdFromUrl != null && contentIdFromUrl.isNotEmpty) {
          return contentIdFromUrl;
        }
      }

      if (data is Map<String, dynamic>) {
        final id = data['id'];
        if (id != null) {
          return id.toString();
        }

        final result = data['result'];
        if (result is Map<String, dynamic> && result['id'] != null) {
          return result['id'].toString();
        }

        if (result is List && result.isNotEmpty) {
          final first = result.first;
          if (first is Map<String, dynamic> && first['id'] != null) {
            return first['id'].toString();
          }
        }
      }

      if (data is List && data.isNotEmpty) {
        final first = data.first;
        if (first is Map<String, dynamic> && first['id'] != null) {
          return first['id'].toString();
        }
      }

      if (data is String) {
        final contentIdFromHtml = _extractContentIdFromHtml(data);
        if (contentIdFromHtml != null && contentIdFromHtml.isNotEmpty) {
          return contentIdFromHtml;
        }

        final idMatch = RegExp(r'"id"\s*:\s*(\d+)').firstMatch(data);
        if (idMatch != null) {
          return idMatch.group(1);
        }
      }

      final pathMatch = RegExp(r'/g/(\d+)/').firstMatch(response.realUri.path);
      if (pathMatch != null) {
        return pathMatch.group(1);
      }

      return null;
    } catch (e) {
      _logger.w('$_id: Failed to extract content ID from random response: $e');
      return null;
    }
  }

  @override
  Future<List<Content>> getRelated(
    String contentId, {
    OnCancelRegister? onCancel,
  }) async {
    return _adapter.fetchRelated(
      contentId,
      _rawConfig,
      cancelToken: bridgeOnCancel(onCancel),
    );
  }

  @override
  Future<List<Comment>> getComments(String contentId) async {
    return _adapter.fetchComments(contentId, _rawConfig);
  }

  @override
  Future<ChapterData?> getChapterImages(
    String chapterId, {
    OnCancelRegister? onCancel,
  }) async {
    final data = await _detailAdapter.fetchChapterImages(
      chapterId,
      _rawConfig,
      cancelToken: bridgeOnCancel(onCancel),
    );
    if (data == null) return null;
    // Plugin seam (conformance-loop 4.2): a registered
    // ImageUrlTransformPlugin for this source post-processes raw image
    // URLs (e.g. HentaiNexus decryption). Absent = pass-through.
    final plugin = SourcePluginRegistry.instance.getAs<ImageUrlTransformPlugin>(
      'plugin.$_id.imageTransform',
    );
    if (plugin == null || data.images.isEmpty) return data;
    final transformed = await plugin.transformImageUrls(
      rawUrls: data.images,
      rawConfig: _rawConfig.cast<String, Object?>(),
      sessionHeaders: _defaultHeaders,
    );
    return ChapterData(
      images: transformed,
      videoUrls: data.videoUrls,
      videoIndex: data.videoIndex,
      videoReferer: data.videoReferer,
      prevChapterId: data.prevChapterId,
      nextChapterId: data.nextChapterId,
      prevChapterTitle: data.prevChapterTitle,
      nextChapterTitle: data.nextChapterTitle,
    );
  }

  @override
  Future<List<Chapter>> getChapters(
    String contentId, {
    String? language,
    List<String>? languages,
    String? scanGroup,
    int? page,
    int? offset,
    int? limit,
  }) async {
    return _adapter.fetchChapters(
      contentId,
      _rawConfig,
      language: language,
      languages: languages,
      scanGroup: scanGroup,
      page: page,
      offset: offset,
      limit: limit,
    );
  }

  // Build the web-facing content URL from the `contentUrl` endpoint
  // template in config (e.g. `"/g/{id}/"`). Returns empty string if
  // the template is not defined in the config.
  String buildContentUrl(String contentId) {
    final api = _rawConfig['api'] as Map<String, dynamic>?;
    final endpoints = (api?['endpoints'] as Map<String, dynamic>?) ?? {};
    final template = endpoints['contentUrl'] as String? ?? '';
    if (template.isEmpty) return '';
    return GenericUrlBuilder(baseUrl: _baseUrl)
        .buildDetailUrl(template, contentId);
  }

  @override
  bool get participatesInGlobalSearch {
    final features = _rawConfig['features'];
    if (features is Map && features['search'] == false) {
      return false;
    }
    return true;
  }

  @override
  int get globalSearchPriority => 100;

  @override
  int get globalSearchMaxResults => 5;

  @override
  bool canHandleGlobalQuery(String query) => true;

  @override
  Future<List<AutocompleteSuggestion>> getAutocompleteSuggestions(
    String query,
  ) async => const [];

  @override
  bool get supportsAuthentication {
    final auth = _rawConfig['auth'] as Map<String, dynamic>?;
    final features = _rawConfig['features'] as Map<String, dynamic>?;
    return (auth?['enabled'] == true) || (features?['auth'] == true);
  }

  @override
  bool get supportsBookmarks {
    final features = _rawConfig['features'] as Map<String, dynamic>?;
    return features?['bookmark'] == true || features?['favorite'] == true;
  }

  @override
  bool get supportsRelated {
    final related = _rawConfig['related'] as Map<String, dynamic>?;
    if (related != null && related['enabled'] == true) return true;
    // Legacy: features.related flag (nhentai config)
    final features = _rawConfig['features'] as Map<String, dynamic>?;
    return features?['related'] == true;
  }

  @override
  bool get showsPageCountInList => true;

  // ── URL building ───────────────────────────────────────────────────────────

  @override
  String buildImageUrl({
    required String contentId,
    required String mediaId,
    required int page,
    required String extension,
    bool thumbnail = false,
  }) {
    final tmpl = _rawConfig['imageUrlTemplate'] as String?;
    if (tmpl == null) return '';
    return tmpl
        .replaceAll('{contentId}', contentId)
        .replaceAll('{mediaId}', mediaId)
        .replaceAll('{page}', page.toString())
        .replaceAll('{ext}', extension)
        .replaceAll('{type}', thumbnail ? 'thumb' : 'image');
  }

  @override
  String buildThumbnailUrl({
    required String contentId,
    required String mediaId,
  }) => buildImageUrl(
    contentId: contentId,
    mediaId: mediaId,
    page: 1,
    extension: 'jpg',
    thumbnail: true,
  );

  @override
  String? parseContentIdFromUrl(String url) {
    if (url.isEmpty) return null;

    final pattern = _rawConfig['contentIdPattern'] as String?;
    if (pattern != null && pattern.isNotEmpty) {
      final match = RegExp(pattern).firstMatch(url);
      final captured = match?.group(1);
      if (captured != null && captured.isNotEmpty) {
        return captured;
      }
    }

    final detailTemplate = _resolveDetailTemplate();
    final fromTemplate = _extractContentIdFromDetailTemplate(
      url,
      detailTemplate,
    );
    if (fromTemplate != null &&
        fromTemplate.isNotEmpty &&
        _matchesDeclaredPattern(fromTemplate)) {
      return fromTemplate;
    }

    final parsed = Uri.tryParse(url);
    if (parsed == null) return null;

    final segments = parsed.pathSegments
        .where((segment) => segment.isNotEmpty)
        .toList();
    if (segments.isEmpty) return null;
    final last = segments.last;
    return _matchesDeclaredPattern(last) ? last : null;
  }

  /// Whether [candidate] satisfies the declared `contentIdPattern`
  /// (same match as [isValidContentId]). Pattern-less configs stay
  /// lenient; patterned configs never fall back to a bare/slug-only id.
  bool _matchesDeclaredPattern(String candidate) {
    final pattern = _rawConfig['contentIdPattern'] as String?;
    if (pattern == null || pattern.isEmpty) return true;
    return RegExp(pattern).hasMatch(candidate);
  }

  @override
  bool isValidContentId(String contentId) {
    final pattern = _rawConfig['contentIdPattern'] as String?;
    if (pattern == null) return true;
    return RegExp(pattern).hasMatch(contentId);
  }

  String? _resolveDetailTemplate() {
    final scraper = _rawConfig['scraper'] as Map<String, dynamic>?;
    final scraperPatterns = scraper?['urlPatterns'];
    if (scraperPatterns is Map) {
      final detail = scraperPatterns['detail'];
      if (detail is String && detail.isNotEmpty) {
        return detail;
      }
      if (detail is Map) {
        final url = detail['url']?.toString();
        if (url != null && url.isNotEmpty) {
          return url;
        }
      }
    }

    final api = _rawConfig['api'] as Map<String, dynamic>?;
    final endpoints = api?['endpoints'];
    if (endpoints is Map) {
      final detail = endpoints['detail'];
      if (detail is String && detail.isNotEmpty) {
        return detail;
      }
      if (detail is Map) {
        final url = detail['url']?.toString();
        if (url != null && url.isNotEmpty) {
          return url;
        }
      }
    }

    return null;
  }

  String? _extractContentIdFromDetailTemplate(
    String url,
    String? detailTemplate,
  ) {
    if (detailTemplate == null ||
        detailTemplate.isEmpty ||
        !detailTemplate.contains('{id}')) {
      return null;
    }

    // Component-wise matching: split the template at the first '?'
    // and match path and query against the parsed URI components
    // separately, so query text never leaks into path captures and
    // fixed query literals (`/manga/{id}?includes[]=...`) still match.
    // Path `{id}` captures across `/` (composite AniPorn ids):
    // non-greedy `(.+?)` when a literal follows `{id}`, greedy `(.+)`
    // otherwise; a trailing path `/` becomes optional. Query `{id}`
    // captures `[^&#]+`, with a terminal-id allowance for extra
    // params the template does not model.
    final queryIndex = detailTemplate.indexOf('?');
    final pathTemplate = queryIndex >= 0
        ? detailTemplate.substring(0, queryIndex)
        : detailTemplate;
    final queryTemplate = queryIndex >= 0
        ? detailTemplate.substring(queryIndex + 1)
        : null;
    final parsed = Uri.tryParse(url);
    if (parsed == null) return null;

    RegExpMatch? matchComponent(
      String template,
      String candidate, {
      required bool isQuery,
    }) {
      final parts = template.split('{id}');
      final hasFollowingLiteral = parts.last.isNotEmpty || parts.length > 2;
      final capture = isQuery
          ? '([^&#]+)'
          : hasFollowingLiteral
          ? '(.+?)'
          : '(.+)';
      var body = parts.map(RegExp.escape).join(capture);
      if (!isQuery && template.endsWith('/') && body.endsWith('/')) {
        body = '${body.substring(0, body.length - 1)}/?';
      }
      final tail = (isQuery && parts.last.isEmpty) ? '(?:&.*)?' : '';
      return RegExp('^$body$tail\$').firstMatch(candidate);
    }

    final isAbsoluteTemplate =
        pathTemplate.startsWith('http://') ||
        pathTemplate.startsWith('https://');
    final pathCandidate = isAbsoluteTemplate
        ? '${parsed.scheme}://${parsed.authority}${parsed.path}'
        : parsed.path;
    final pathMatch = matchComponent(
      pathTemplate,
      pathCandidate,
      isQuery: false,
    );
    if (pathMatch == null) return null;

    RegExpMatch? queryMatch;
    if (queryTemplate != null) {
      queryMatch = matchComponent(queryTemplate, parsed.query, isQuery: true);
      if (queryMatch == null) return null;
    }

    final captured = pathTemplate.contains('{id}')
        ? pathMatch.group(1)
        : queryMatch?.group(1);
    return (captured != null && captured.isNotEmpty) ? captured : null;
  }

  String? _extractContentIdFromHtml(String html) {
    final patterns = <RegExp>[
      RegExp(
        r'''<link[^>]+rel=["']canonical["'][^>]+href=["']([^"']+)["']''',
        caseSensitive: false,
      ),
      RegExp(
        r'''<meta[^>]+property=["']og:url["'][^>]+content=["']([^"']+)["']''',
        caseSensitive: false,
      ),
      RegExp(
        r'''<meta[^>]+content=["']([^"']+)["'][^>]+property=["']og:url["']''',
        caseSensitive: false,
      ),
      RegExp(r'''href=["']([^"']*/manhwa/[^"']+)["']''', caseSensitive: false),
      RegExp(r'''href=["']([^"']*/hentai/[^"']+)["']''', caseSensitive: false),
    ];

    for (final pattern in patterns) {
      for (final match in pattern.allMatches(html)) {
        final candidate = match.group(1);
        if (candidate == null || candidate.isEmpty) continue;
        final contentId = parseContentIdFromUrl(candidate);
        if (contentId != null && contentId.isNotEmpty) {
          return contentId;
        }
      }
    }

    return null;
  }

  // ── Download headers ───────────────────────────────────────────────────────

  @override
  bool get omitImageReferer => _id == 'comix';

  @override
  Map<String, String> getImageDownloadHeaders({
    required String imageUrl,
    Map<String, String>? cookies,
  }) {
    final headers = Map<String, String>.from(_defaultHeaders);
    headers['Referer'] = refererHeader;

    // 🔥 HOTFIX: mangaforfree images are CF-protected and need full browser headers + bypass cookie/UA
    if (_id == 'mangaforfree') {
      headers['Accept'] =
          'image/avif,image/webp,image/apng,image/svg+xml,image/*,*/*;q=0.8';
      headers['Accept-Language'] = 'en-US,en;q=0.9';
      headers['Sec-Fetch-Dest'] = 'image';
      headers['Sec-Fetch-Mode'] = 'no-cors';
      headers['Sec-Fetch-Site'] = 'same-origin';
      // Referer already set above
    }

    // 🔥 HOTFIX: HentaiNexus throttles requests with minimal headers
    // Add full browser headers to bypass server-side rate limiting
    if (_id == 'hentainexus') {
      headers['Accept'] =
          'image/avif,image/webp,image/apng,image/svg+xml,image/*,*/*;q=0.8';
      headers['Accept-Encoding'] = 'gzip, deflate, br';
      headers['Accept-Language'] = 'en-US,en;q=0.9';
      headers['DNT'] = '1';
      headers['Sec-Fetch-Dest'] = 'image';
      headers['Sec-Fetch-Mode'] = 'no-cors';
      headers['Sec-Fetch-Site'] = 'cross-site';
      // Already have Referer, don't override

      // Enhance User-Agent to look more like Chrome
      if (!headers.containsKey('User-Agent') ||
          headers['User-Agent']?.isEmpty == true) {
        headers['User-Agent'] = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/125.0.0.0 Safari/537.36';
      }
    }

    // Image CDN needs cross-site Sec-Fetch hints — config-driven via
    // `network.imageHeaders` (HentaiRead/ManhwaRead).
    final imageHeaders = _networkStringMap(_rawConfig, 'imageHeaders');
    if (imageHeaders != null && imageHeaders.isNotEmpty) {
      for (final entry in imageHeaders.entries) {
        headers[entry.key] = entry.value.toString();
      }
    }

    if (_id == 'comix') {
      // Comix image CDNs (`rxn.*`) reject requests containing a Referer
      // header with HTTP 403 (live-proven). Remove Referer and cross-host
      // Origin to match ComixImageHeaderInterceptor behavior used by
      // reader/download clients. NOTE: mangafire is deliberately NOT listed
      // here — its CDN (`mfcdn1.xyz`) REQUIRES a mangafire.to Referer.
      headers.remove('Referer');
      headers.remove('Origin');
      headers.remove('referer');
      headers.remove('origin');
    }

    if (_id == 'schale-network' || _id == 'hdoujin') {
      // CDN (erocdn.net) needs the source's main domain, not the API URL.
      // refererHeader above used _baseUrl (API), so restore from config.
      final origin = _defaultHeaders['Origin'];
      final referer = _defaultHeaders['Referer'];
      if (origin != null) headers['Origin'] = origin;
      if (referer != null) headers['Referer'] = referer;
      //  fallback omitted intentionally — if config lacks these headers
      // the CDN request would fail, which is safer than silently sending wrong domain.
    }

    if (cookies != null && cookies.isNotEmpty) {
      headers['Cookie'] = cookies.entries
          .map((e) => '${e.key}=${e.value}')
          .join('; ');
    }

    // Cloudflare bypass cookie for generic bypass sources (mangaforfree, beauty, etc.)
    final imageHost = Uri.tryParse(imageUrl)?.host ?? '';
    String? resolvedBypassCookie;
    if (_bypassCookieProvider != null) {
      final bypassCookie = _bypassCookieProvider.call(imageUrl);
      resolvedBypassCookie = bypassCookie;
      if (bypassCookie != null && bypassCookie.isNotEmpty) {
        final existing = headers['Cookie'];
        if (existing == null || existing.isEmpty) {
          headers['Cookie'] = bypassCookie;
        } else if (!existing.contains(bypassCookie.split('=').first)) {
          headers['Cookie'] = '$existing; $bypassCookie';
        }
        _logger.d('$_id: added bypass Cookie header for host=$imageHost');
      }
    }
    // Bypass UA must WIN over any config/default UA — cf_clearance is
    // UA-bound (clearance + mismatched UA = 403, live-proven on
    // mangaforfree). Only a caller-supplied exact WebView UA could override,
    // and none exists on the image path.
    String? resolvedBypassUa;
    if (_bypassUaProvider != null) {
      final bypassUa = _bypassUaProvider.call(imageUrl);
      resolvedBypassUa = bypassUa;
      if (bypassUa != null && bypassUa.isNotEmpty) {
        headers['User-Agent'] = bypassUa;
        _logger.d('$_id: using bypass User-Agent for host=$imageHost');
      }
    }
    // Sanitized miss diagnostic: a bypass-wired source resolving image
    // headers WITHOUT the clearance cookie is the Mitaku broken-cover
    // signature (seed never populated / HTML never challenged). Warn
    // once per host per source instance; host + booleans only.
    // Bounded without cycling: at capacity, stop warning (never
    // clear-and-rewarn in a loop).
    if (_bypassCookieProvider != null &&
        (resolvedBypassCookie == null || resolvedBypassCookie.isEmpty) &&
        !headers.containsKey('Cookie') &&
        imageHost.isNotEmpty &&
        !_bypassMissLoggedHosts.contains(imageHost) &&
        _bypassMissLoggedHosts.length < 32) {
      _bypassMissLoggedHosts.add(imageHost);
      _logger.w(
        '$_id: image bypass cookie miss host=$imageHost '
        'hasBypassUa=${resolvedBypassUa != null && resolvedBypassUa.isNotEmpty} '
        'headerKeys=${headers.keys.join(',')}',
      );
    }

    if (_id == 'hitomi') {
      _logger.i(
        'hitomi download headers: imageUrl=$imageUrl, referer=${headers['Referer']}, headerKeys=${headers.keys.join(", ")}',
      );
    }
    return headers;
  }

  // ── Private helpers ────────────────────────────────────────────────────────

  static String _resolveDisplayName(Map<String, dynamic> config) {
    final ui = config['ui'] as Map<String, dynamic>?;
    return (ui?['displayName'] as String?) ??
        (config['source'] as String? ?? 'Unknown Source');
  }

  static Map<String, String> _resolveHeaders(Map<String, dynamic> config) {
    return _networkStringMap(config, 'headers') ?? const {};
  }

  /// Malformed-shape-safe `network[key]` read: non-Map network blocks
  /// degrade to null instead of throwing during source creation.
  static Object? _networkValue(Map<String, dynamic> config, String key) {
    final network = config['network'];
    return network is Map ? network[key] : null;
  }

  /// String-keyed `network[key]` sub-map copy, or null when absent or
  /// malformed. Never throws on non-String keys/values.
  static Map<String, String>? _networkStringMap(
    Map<String, dynamic> config,
    String key,
  ) {
    final raw = _networkValue(config, key);
    if (raw is! Map) return null;
    return <String, String>{
      for (final entry in raw.entries)
        if (entry.key is String) entry.key as String: entry.value.toString(),
    };
  }

  static int? _resolveBrandColor(Map<String, dynamic> config) {
    final ui = config['ui'] as Map<String, dynamic>?;
    final colorStr = ui?['brandColor'] as String?;
    if (colorStr == null) return null;
    final hex = colorStr.replaceFirst('#', '');
    return int.tryParse('FF$hex', radix: 16);
  }

  static GenericAdapter _buildAdapter(
    Map<String, dynamic> rawConfig,
    Dio dio,
    Logger logger,
    HeadersGenerator? headersGenerator,
    DelayApplier? delayApplier,
    RateLimiter? rateLimiter,
    VideoStreamSniffer? videoStreamSniffer,
    WebViewDomPageExtractor? webViewDomPageExtractor,
  ) {
    final sourceId = rawConfig['source'] as String? ?? 'unknown';
    final api = rawConfig['api'] as Map<String, dynamic>?;
    final baseUrl =
        (api?['url'] ?? api?['apiBase'] ?? rawConfig['baseUrl'] ?? '')
            as String;
    logger.d('[$sourceId] Adapter baseUrl: "$baseUrl"');

    final urlBuilder = GenericUrlBuilder(baseUrl: baseUrl);

    final scraper = rawConfig['scraper'] as Map<String, dynamic>?;
    final scraperPatterns =
        (scraper?['urlPatterns'] as Map<String, dynamic>?) ?? const {};
    final useRestPrimary =
        api != null &&
        api['enabled'] == true &&
        !scraperPatterns.containsKey('home');

    if (!useRestPrimary && rawConfig.containsKey('scraper')) {
      // HTML scraping path — uses CSS selectors from config's `scraper` block.
      logger.d(
        '[$sourceId] Using GenericScraperAdapter (scraper block detected)',
      );
      final htmlParser = GenericHtmlParser(logger: logger);
      return GenericScraperAdapter(
        dio: dio,
        urlBuilder: urlBuilder,
        parser: htmlParser,
        logger: logger,
        sourceId: sourceId,
        delayApplier: delayApplier,
        rateLimiter: rateLimiter,
        videoStreamSniffer: videoStreamSniffer,
        webViewDomPageExtractor: webViewDomPageExtractor,
      );
    } else {
      // REST / JSON API path — uses JSONPath selectors from config's `api` block.
      logger.d('[$sourceId] Using GenericRestAdapter (api block detected)');
      final jsonParser = GenericJsonParser(logger: logger);
      return GenericRestAdapter(
        dio: dio,
        urlBuilder: urlBuilder,
        parser: jsonParser,
        logger: logger,
        sourceId: sourceId,
        headersGenerator: headersGenerator,
        delayApplier: delayApplier,
        rateLimiter: rateLimiter,
      );
    }
  }

  static GenericAdapter _buildDetailAdapter(
    Map<String, dynamic> rawConfig,
    Dio dio,
    Logger logger,
    GenericAdapter primaryAdapter,
    DelayApplier? delayApplier,
    RateLimiter? rateLimiter,
    VideoStreamSniffer? videoStreamSniffer,
    WebViewDomPageExtractor? webViewDomPageExtractor,
  ) {
    if (primaryAdapter is! GenericRestAdapter) return primaryAdapter;
    final api = rawConfig['api'] as Map<String, dynamic>?;
    final endpoints = (api?['endpoints'] as Map<String, dynamic>?) ?? const {};
    final apiDetail = (endpoints['detail'] ?? '').toString().trim();
    final scraper = rawConfig['scraper'] as Map<String, dynamic>?;
    final scraperPatterns =
        (scraper?['urlPatterns'] as Map<String, dynamic>?) ?? const {};
    final scraperDetail = (scraperPatterns['detail'] ?? '').toString().trim();
    if (apiDetail.isEmpty && scraperDetail.isNotEmpty) {
      final sourceId = rawConfig['source'] as String? ?? 'unknown';
      final baseUrl = (rawConfig['baseUrl'] as String? ?? '');
      return GenericScraperAdapter(
        dio: dio,
        urlBuilder: GenericUrlBuilder(baseUrl: baseUrl),
        parser: GenericHtmlParser(logger: logger),
        logger: logger,
        sourceId: sourceId,
        delayApplier: delayApplier,
        rateLimiter: rateLimiter,
        videoStreamSniffer: videoStreamSniffer,
        webViewDomPageExtractor: webViewDomPageExtractor,
      );
    }
    return primaryAdapter;
  }

  Future<T> _executeRequest<T>(Future<T> Function() request) {
    return executeWithRateLimitRetry<T>(() {
      if (_rateLimiter == null) {
        return request();
      }
      return _rateLimiter.execute(request);
    }, logger: _logger);
  }

  SortOption _timeframeToSort(PopularTimeframe timeframe) {
    switch (timeframe) {
      case PopularTimeframe.today:
        return SortOption.popularToday;
      case PopularTimeframe.week:
        return SortOption.popularWeek;
      case PopularTimeframe.allTime:
        return SortOption.popular;
    }
  }
}
