// Config-driven [ContentSource] implementation.
///
// [GenericHttpSource] delegates all HTTP operations to either a
// [GenericRestAdapter] (JSON API) or a [GenericScraperAdapter] (HTML scraping)
// based on which block is present in the raw config JSON.
library;

import 'package:dio/dio.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:logger/logger.dart';

import 'cancel_token_bridge.dart';
import 'adapters/generic_adapter.dart';
import 'routing/native_home_route.dart';
import 'routing/native_detail_route.dart';
import 'routing/native_reader_route.dart';
import 'adapters/generic_rest_adapter.dart';
import 'adapters/generic_scraper_adapter.dart';
import 'clearance/clearance_service.dart';
import 'filters/generic_filter_transformer.dart';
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
  final GenericAdapter _adapter;
  final GenericFilterTransformer filterTransformer;
  final Logger _logger;
  final BypassCookieProvider? _bypassCookieProvider;
  final BypassUaProvider? _bypassUaProvider;

  /// Verification-only native Home route (OpenSpec `native-source-engine`
  /// task 1.4). Null by default: existing Dart behavior is unchanged.
  /// [nativeConfigRevision] overrides the `version` key of [rawConfig].
  final NativeHomeExecutor? _nativeHomeExecutor;
  final NativeSearchExecutor? _nativeSearchExecutor;
  final NativeHomeRoutePolicy? _nativeHomePolicy;
  final String? _nativeConfigRevision;

  /// Verification-only native Detail/Chapters route (OpenSpec
  /// `native-source-engine` task 2.2). Null by default: existing Dart
  /// behavior is unchanged. Revision key is shared with [nativeConfigRevision].
  final NativeDetailExecutor? _nativeDetailExecutor;
  final NativeDetailRoutePolicy? _nativeDetailPolicy;
  final NativeReaderExecutor? _nativeReaderExecutor;
  final NativeReaderRoutePolicy? _nativeReaderPolicy;
  final ClearanceService? _clearanceService;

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
    this._bypassCookieProvider,
    this._bypassUaProvider,
    this._nativeHomeExecutor,
    this._nativeSearchExecutor,
    this._nativeHomePolicy,
    this._nativeConfigRevision,
    this._nativeDetailExecutor,
    this._nativeDetailPolicy,
    this._nativeReaderExecutor,
    this._nativeReaderPolicy,
    this._clearanceService,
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
       _requiresBypass =
           (rawConfig['network'] as Map<String, dynamic>?)?['requiresBypass']
               as bool? ??
           false,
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
           );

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
    // Verification-only native Home route (task 1.4). A dispatched native
    // call never falls back: engine errors propagate to the caller.
    final nativeResult =
        await _nativeHomeResult(filter, onCancel) ??
        await _nativeSearchOrTagResult(filter, onCancel);
    final result =
        nativeResult ??
        await _adapter.search(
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

  /// Native Home fetch for enrolled plain-Home requests, or null when the
  /// verification route does not apply (route off, unenrolled, or a
  /// filtered/search request). Pre-dispatch only: after dispatch the
  /// executor owns the outcome and Dart never retries it.
  Future<AdapterSearchResult?> _nativeHomeResult(
    SearchFilter filter,
    OnCancelRegister? onCancel,
  ) {
    final executor = _nativeHomeExecutor;
    final policy = _nativeHomePolicy;
    if (executor == null || policy == null || !_isHomeRequest(filter)) {
      return Future.value();
    }
    final revision =
        _nativeConfigRevision ?? _rawConfig['version']?.toString() ?? '';
    if (!policy.isHomeEnrolled(_id, revision)) {
      return Future.value();
    }
    return executor.fetchHome(
      sourceId: _id,
      configRevision: revision,
      config: _rawConfig,
      page: filter.page,
      onCancel: onCancel,
    );
  }

  /// Plain Home request: numeric page with default sort and no query or
  /// filters. Anything else (search text, tags, sort, form selections)
  /// stays on the Dart adapter.
  static bool _isHomeRequest(SearchFilter filter) =>
      filter.query.isEmpty &&
      filter.sort == SortOption.newest &&
      filter.includeTags.isEmpty &&
      filter.excludeTags.isEmpty &&
      filter.language == null &&
      filter.category == null &&
      filter.radioGroupSelections.isEmpty;

  Future<AdapterSearchResult?> _nativeSearchOrTagResult(
    SearchFilter filter,
    OnCancelRegister? onCancel,
  ) {
    final executor = _nativeSearchExecutor;
    final policy = _nativeHomePolicy;
    if (executor == null || policy == null || !policy.verificationEnabled) {
      return Future.value();
    }
    final revision =
        _nativeConfigRevision ?? _rawConfig['version']?.toString() ?? '';

    if (filter.includeTags.length == 1 &&
        filter.excludeTags.isEmpty &&
        filter.language == null &&
        filter.category == null &&
        filter.radioGroupSelections.isEmpty &&
        policy.isTagFeedEnrolled(_id, revision)) {
      final item = filter.includeTags.first;
      final colonIdx = item.name.indexOf(':');
      final hasPrefix = colonIdx > 0;
      final tagType = hasPrefix ? item.name.substring(0, colonIdx) : item.type;
      final tagVal = hasPrefix ? item.name.substring(colonIdx + 1) : item.name;
      if (_isUnambiguousTagQuery(
        filter.query,
        tagType: tagType,
        tagVal: tagVal,
      )) {
        return executor.fetchTagFeed(
          sourceId: _id,
          configRevision: revision,
          config: _rawConfig,
          tag: Tag(
            id: item.id,
            name: tagVal,
            type: tagType,
            count: 0,
            sourceKey: tagVal,
            targetFilterKind: tagType,
            targetValue: tagVal,
          ),
          page: filter.page,
          onCancel: onCancel,
        );
      }
    }

    if ((filter.query.isNotEmpty || filter.sort != SortOption.newest) &&
        filter.includeTags.isEmpty &&
        filter.excludeTags.isEmpty &&
        filter.language == null &&
        filter.category == null &&
        filter.radioGroupSelections.isEmpty &&
        policy.isSearchEnrolled(_id, revision)) {
      return executor.fetchSearch(
        sourceId: _id,
        configRevision: revision,
        config: _rawConfig,
        filter: filter,
        onCancel: onCancel,
      );
    }

    return Future.value();
  }

  static bool _isUnambiguousTagQuery(
    String query, {
    required String tagType,
    required String tagVal,
  }) {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return true;
    if (trimmed.startsWith('raw:')) return false;

    final normalizedTarget = tagVal.trim().toLowerCase();
    if (normalizedTarget.isEmpty) return false;

    final colon = trimmed.indexOf(':');
    if (colon > 0) {
      final qPrefix = trimmed.substring(0, colon).trim().toLowerCase();
      final qSlug = _normalizeTagSlug(trimmed.substring(colon + 1));
      return qPrefix == tagType.trim().toLowerCase() &&
          qSlug == normalizedTarget;
    }
    return _normalizeTagSlug(trimmed) == normalizedTarget;
  }

  static String _normalizeTagSlug(String value) => value
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'\s+'), '-')
      .replaceAll(RegExp(r'^-|-$'), '');

  @override
  Future<Content> getDetail(
    String contentId, {
    OnCancelRegister? onCancel,
  }) async {
    // Verification-only native Detail route (task 2.2). Pre-dispatch only:
    // a dispatched native call never falls back to the Dart adapter.
    final native = await _nativeDetailResult(contentId, onCancel);
    final result =
        native ??
        await _adapter.fetchDetail(
          contentId,
          _rawConfig,
          cancelToken: bridgeOnCancel(onCancel),
        );
    return result.content.copyWith(imageUrls: result.imageUrls);
  }

  /// Native Detail fetch for enrolled sources, or null when the
  /// verification route does not apply (route off or unenrolled).
  Future<AdapterDetailResult?> _nativeDetailResult(
    String contentId,
    OnCancelRegister? onCancel,
  ) {
    final executor = _nativeDetailExecutor;
    final policy = _nativeDetailPolicy;
    if (executor == null || policy == null) {
      return Future.value();
    }
    final revision =
        _nativeConfigRevision ?? _rawConfig['version']?.toString() ?? '';
    if (!policy.isDetailEnrolled(_id, revision)) {
      return Future.value();
    }
    return executor.fetchDetail(
      sourceId: _id,
      configRevision: revision,
      config: _rawConfig,
      contentId: contentId,
      onCancel: onCancel,
    );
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
    final native = await _nativeReaderResult(chapterId, onCancel);
    if (native != null && native.isUnavailableOrExternal) {
      return null;
    }
    final data =
        native?.chapterData ??
        await _adapter.fetchChapterImages(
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

  /// Native Reader resolution for enrolled sources, or null when the
  /// verification route does not apply (route off or unenrolled).
  Future<NativeReaderResult?> _nativeReaderResult(
    String chapterId,
    OnCancelRegister? onCancel,
  ) async {
    final executor = _nativeReaderExecutor;
    final policy = _nativeReaderPolicy;
    if (executor == null || policy == null) {
      return null;
    }
    // Sources with a registered ImageUrlTransformPlugin (e.g. hentainexus
    // XOR/RC4 decryption) require Dart-side post-processing that Kotlin
    // SourceEngine does not execute and that would desynchronize
    // ResolvedChapterPages. Keep legacy fallback with zero native dispatch.
    if (SourcePluginRegistry.instance.getAs<ImageUrlTransformPlugin>(
          'plugin.$_id.imageTransform',
        ) !=
        null) {
      return null;
    }
    final revision =
        _nativeConfigRevision ?? _rawConfig['version']?.toString() ?? '';
    if (!policy.isReaderEnrolled(_id, revision, chapterId: chapterId)) {
      return null;
    }

    Map<String, Object?>? sessionContext;
    final clearance = _clearanceService;
    if (clearance != null) {
      var cancelledBeforeDispatch = false;
      onCancel?.call(() {
        cancelledBeforeDispatch = true;
      });
      final crt = await clearance.acquire();
      if (cancelledBeforeDispatch) {
        throw DioException.requestCancelled(
          requestOptions: RequestOptions(path: chapterId),
          reason: 'Cancelled before native reader dispatch',
        );
      }
      final ua = clearance.cachedUserAgent;
      if ((crt != null && crt.isNotEmpty) || (ua != null && ua.isNotEmpty)) {
        // Ephemeral per-request context only (never persisted in config or
        // forwarded as cookies; Android cookies flow via CookieManager).
        sessionContext = <String, Object?>{
          if (crt != null && crt.isNotEmpty) 'clearanceToken': crt,
          if (ua != null && ua.isNotEmpty) 'userAgent': ua,
        };
      }
    }

    return executor.fetchReader(
      sourceId: _id,
      configRevision: revision,
      config: _rawConfig,
      chapterId: chapterId,
      sessionContext: sessionContext,
      onAuthRequired: clearance?.clearToken,
      onCancel: onCancel,
    );
  }

  @override
  Future<List<Chapter>> getChapters(
    String contentId, {
    String? language,
    String? scanGroup,
    String? volume,
    int? page,
    int? offset,
    int? limit,
  }) async {
    final native = await _nativeChaptersResult(
      contentId,
      language: language,
      scanGroup: scanGroup,
      volume: volume,
      page: page,
      offset: offset,
      limit: limit,
    );
    if (native != null) {
      return native.chapters;
    }
    return _adapter.fetchChapters(
      contentId,
      _rawConfig,
      language: language,
      scanGroup: scanGroup,
      page: page,
      offset: offset,
      limit: limit,
    );
  }

  /// Native Chapters lane for enrolled sources, or null when the
  /// verification route does not apply (route off or unenrolled).
  Future<NativeChaptersResult?> _nativeChaptersResult(
    String contentId, {
    String? language,
    String? scanGroup,
    String? volume,
    int? page,
    int? offset,
    int? limit,
  }) {
    final executor = _nativeDetailExecutor;
    final policy = _nativeDetailPolicy;
    if (executor == null || policy == null) {
      return Future.value();
    }
    final revision =
        _nativeConfigRevision ?? _rawConfig['version']?.toString() ?? '';
    if (!policy.isChaptersEnrolled(_id, revision)) {
      return Future.value();
    }
    return executor.fetchChapters(
      sourceId: _id,
      configRevision: revision,
      config: _rawConfig,
      contentId: contentId,
      language: language,
      scanGroup: scanGroup,
      volume: volume,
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
  bool get participatesInGlobalSearch => true;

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
    if (fromTemplate != null && fromTemplate.isNotEmpty) {
      return fromTemplate;
    }

    final parsed = Uri.tryParse(url);
    if (parsed == null) return null;

    final segments = parsed.pathSegments
        .where((segment) => segment.isNotEmpty)
        .toList();
    if (segments.isEmpty) return null;
    return segments.last;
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

    final escapedTemplate = RegExp.escape(detailTemplate)
        .replaceFirst(r'\{id\}', r'([^/?#]+)');
    final candidates = <String>[url, Uri.tryParse(url)?.path ?? ''];

    for (final candidate in candidates) {
      if (candidate.isEmpty) continue;
      final match = RegExp(escapedTemplate).firstMatch(candidate);
      final captured = match?.group(1);
      if (captured != null && captured.isNotEmpty) {
        return captured;
      }
    }

    return null;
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
    final imageHeaders =
        (_rawConfig['network'] as Map<String, dynamic>?)?['imageHeaders']
            as Map<String, dynamic>?;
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
      final clearanceUa = _clearanceService?.cachedUserAgent;
      if (clearanceUa != null && clearanceUa.isNotEmpty) {
        headers['User-Agent'] = clearanceUa;
      }
      //  fallback omitted intentionally — if config lacks these headers
      // the CDN request would fail, which is safer than silently sending wrong domain.
    }

    if (cookies != null && cookies.isNotEmpty) {
      headers['Cookie'] = cookies.entries
          .map((e) => '${e.key}=${e.value}')
          .join('; ');
    }

    // Cloudflare bypass cookie for generic bypass sources (mangaforfree, beauty, etc.)
    if (_bypassCookieProvider != null) {
      final bypassCookie = _bypassCookieProvider.call(imageUrl);
      if (bypassCookie != null && bypassCookie.isNotEmpty) {
        final existing = headers['Cookie'];
        if (existing == null || existing.isEmpty) {
          headers['Cookie'] = bypassCookie;
        } else if (!existing.contains(bypassCookie.split('=').first)) {
          headers['Cookie'] = '$existing; $bypassCookie';
        }
        _logger.d('$_id: added bypass Cookie header for $imageUrl');
      }
    }
    // Bypass UA must WIN over any config/default UA — cf_clearance is
    // UA-bound (clearance + mismatched UA = 403, live-proven on
    // mangaforfree). Only a caller-supplied exact WebView UA could override,
    // and none exists on the image path.
    if (_bypassUaProvider != null) {
      final bypassUa = _bypassUaProvider.call(imageUrl);
      if (bypassUa != null && bypassUa.isNotEmpty) {
        headers['User-Agent'] = bypassUa;
        _logger.d('$_id: using bypass User-Agent for $imageUrl');
      }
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
    final network = config['network'] as Map<String, dynamic>?;
    final headers =
        (network?['headers'] as Map<String, dynamic>?)
            ?.cast<String, String>() ??
        {};
    return headers;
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
  ) {
    final sourceId = rawConfig['source'] as String? ?? 'unknown';
    final api = rawConfig['api'] as Map<String, dynamic>?;
    final baseUrl =
        (api?['url'] ?? api?['apiBase'] ?? rawConfig['baseUrl'] ?? '')
            as String;
    logger.d('[$sourceId] Adapter baseUrl: "$baseUrl"');

    final urlBuilder = GenericUrlBuilder(baseUrl: baseUrl);

    if (rawConfig.containsKey('scraper')) {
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

  Future<T> _executeRequest<T>(Future<T> Function() request) {
    if (_rateLimiter == null) {
      return request();
    }
    return _rateLimiter.execute(request);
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
