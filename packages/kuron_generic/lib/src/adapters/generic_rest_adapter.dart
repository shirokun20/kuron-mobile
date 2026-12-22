// Generic REST adapter — handles JSON API sources.
///
// Uses [GenericJsonParser] with JSONPath selectors from the config to map
// API responses to [Content] entities.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:logger/logger.dart';

import '../config/typed_config/dynamic_search_form.dart';
import '../mappers/generic_content_mapper.dart';
import '../nhentai/nhentai_shapes.dart';
import '../models/source_config_runtime.dart';
import '../network/rate_limit_retry.dart';
import '../parsers/generic_html_parser.dart';
import '../parsers/generic_json_parser.dart';
import '../readers/iwara_relay.dart';
import '../readers/rest_attachment_media.dart';
import '../url_builder/generic_url_builder.dart';
import 'generic_adapter.dart';
import 'fetch_error_hook.dart';

part 'generic_rest_adapter_search.dart';
part 'generic_rest_adapter_detail.dart';
part 'generic_rest_adapter_detail_parsers.dart';
part 'generic_rest_adapter_reader.dart';

// Function type for generating anti-detection headers dynamically.
// Returns a map of HTTP headers. Optional [referer] parameter can be passed.
typedef HeadersGenerator = Map<String, String> Function({String? referer});

// Function type for applying rate limiting delays before HTTP requests.
// Used to prevent IP banning by spreading out requests over time.
typedef DelayApplier = Future<void> Function();

class GenericRestAdapter implements GenericAdapter {
  @override
  Duration get detailTimeout => const Duration(seconds: 30);

  final Dio _dio;
  final GenericUrlBuilder _urlBuilder;
  final GenericJsonParser _parser;
  final Logger _logger;
  final String _sourceId;
  final HeadersGenerator? _headersGenerator;
  final DelayApplier? _delayApplier;
  final RateLimiter? _rateLimiter;

  GenericRestAdapter({
    required this._dio,
    required this._urlBuilder,
    required this._parser,
    required this._logger,
    required this._sourceId,
    this._headersGenerator,
    this._delayApplier,
    this._rateLimiter,
  });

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
  }) async {
    final api = rawConfig['api'] as Map<String, dynamic>?;
    final detailCfg = api?['detail'] as Map<String, dynamic>? ?? {};
    final chaptersCfg =
        detailCfg['chapters'] as Map<String, dynamic>? ??
        api?['chapters'] as Map<String, dynamic>?;

    if (chaptersCfg == null) {
      _logger.d(
        '$_sourceId: fetchChapters called but no api.chapters config found',
      );
      return const <Chapter>[];
    }

    final endpoint = _getEndpointPath(chaptersCfg['endpoint']);
    if (endpoint.isEmpty) return const <Chapter>[];

    final itemsSelector = _str(chaptersCfg, 'items');
    if (itemsSelector == null) return const <Chapter>[];

    final cFields = (chaptersCfg['fields'] as Map<String, dynamic>?) ?? {};
    final defaultLang = language ?? _str(rawConfig, 'defaultLanguage') ?? '';

    var chapterUrl = _urlBuilder.resolve(endpoint, {
      'id': contentId,
      'language': defaultLang,
    });
    if (offset != null) {
      chapterUrl = _upsertQueryParam(chapterUrl, 'offset', offset.toString());
    }
    if (page != null) {
      chapterUrl = _upsertQueryParam(chapterUrl, 'page', page.toString());
    }
    if (limit != null) {
      chapterUrl = _upsertQueryParam(chapterUrl, 'limit', limit.toString());
    }

    // Inject language filter for APIs that use translatedLanguage[] instead
    // of a {language} placeholder (e.g. MangaDex).
    // Only inject when language(s) explicitly passed (not default fallback).
    // Runs before queryRules so config `enforceMultiValueParams` keeps
    // precedence; pagination upserts above are untouched.
    final requestedLangs = <String>[
      if (languages != null)
        for (final lang in languages)
          if (lang.trim().isNotEmpty) lang.trim(),
      if ((languages == null || languages.isEmpty) && language != null)
        language,
    ];
    if (requestedLangs.isNotEmpty && !endpoint.contains('{language}')) {
      chapterUrl = _replaceMultiValueParam(
        chapterUrl,
        paramName: 'translatedLanguage[]',
        values: requestedLangs,
      );
    }

    final chapterQueryRules =
        (api?['queryRules'] as Map<String, dynamic>?)?['chapters']
            as Map<String, dynamic>?;
    chapterUrl = _applyQueryRules(chapterUrl, chapterQueryRules);

    final volumesCfg =
        detailCfg['volumes'] as Map<String, dynamic>? ??
        api?['volumes'] as Map<String, dynamic>?;

    try {
      var chapters = <Chapter>[];
      if (scanGroup != 'Volume') {
        chapters = await _fetchChapters(
          chapterUrl,
          itemsSelector: itemsSelector,
          cFields: cFields,
          rawConfig: rawConfig,
          autoPaginate: chaptersCfg['autoPaginate'] != false,
          cancelToken: cancelToken,
        );
        chapters = _composeChapterIdsWithContentId(
          chapters,
          chaptersCfg: chaptersCfg,
          contentId: contentId,
        );
      }

      if (scanGroup != 'Chapter' && volumesCfg != null) {
        final volEndpoint = _getEndpointPath(volumesCfg['endpoint']);
        final volItemsSelector = _str(volumesCfg, 'items');
        if (volEndpoint.isNotEmpty && volItemsSelector != null) {
          final volUrl = _urlBuilder.resolve(volEndpoint, {
            'id': contentId,
            'language': defaultLang,
          });
          final vFields = (volumesCfg['fields'] as Map<String, dynamic>?) ?? {};
          var volumes = await _fetchChapters(
            volUrl,
            itemsSelector: volItemsSelector,
            cFields: vFields,
            rawConfig: rawConfig,
            autoPaginate: volumesCfg['autoPaginate'] != false,
            cancelToken: cancelToken,
          );
          volumes = _composeChapterIdsWithContentId(
            volumes,
            chaptersCfg: volumesCfg,
            contentId: contentId,
          );
          chapters = [...chapters, ...volumes];
        }
      }

      return chapters;
    } catch (e) {
      if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
      _logger.w('$_sourceId fetchChapters failed: $e');
      return const <Chapter>[];
    }
  }

  @override
  Future<AdapterSearchResult> search(
    SearchFilter filter,
    Map<String, dynamic> rawConfig, {
    CancelToken? cancelToken,
  }) async {
    final api = rawConfig['api'] as Map<String, dynamic>?;
    // ── Schema detection ────────────────────────────────────────────────────
    // New schema: config has `api.list` block with `items` + `fields`.
    // Old schema (nhentai): config uses flat `selectors` map.
    final apiList = api?['list'] as Map<String, dynamic>?;
    if (apiList != null) {
      return _searchNewSchema(
        filter,
        rawConfig,
        api!,
        apiList,
        cancelToken: cancelToken,
      );
    }

    final rawEndpoints = (api?['endpoints'] as Map<String, dynamic>?) ?? {};
    // Normalize: extract path from both old (string) and new (object) schemas
    final endpoints = <String, String>{
      for (final e in rawEndpoints.entries) e.key: _getEndpointPath(e.value),
    };

    // Build effective query from all active filters using `queryTokenTemplates`
    // declared in the source config's `searchConfig`.
    //
    // Template variables:
    //   `{type}` — the filter type (tag, artist, language, category, etc.)
    //   `{name}` — the filter value
    //
    // Example nhentai config:
    //   include: `{type}:"{name}"` → `tag:"big breasts"`, `language:"english"`
    //   exclude: `-{type}:"{name}"` → `-tag:"netorare"`
    //
    // Covers: includeTags, excludeTags (all typed) + language + category fields.
    final searchConfig =
        (rawConfig['searchConfig'] as Map<String, dynamic>?) ?? {};
    final tokenTemplates =
        searchConfig['queryTokenTemplates'] as Map<String, dynamic>?;
    final includeTemplate = tokenTemplates?['include'] as String?;
    final excludeTemplate = tokenTemplates?['exclude'] as String?;

    String effectiveQuery = filter.query.trim();
    final embeddedTokens = <String>[];

    if (includeTemplate != null) {
      // Build tokens for included filter items (tags, artists, characters, etc.)
      for (final item in filter.includeTags) {
        embeddedTokens.add(
          includeTemplate
              .replaceAll('{type}', item.type.toLowerCase())
              .replaceAll('{name}', item.name),
        );
      }

      // Build tokens for excluded filter items
      final excl = excludeTemplate ?? '-$includeTemplate';
      for (final item in filter.excludeTags) {
        embeddedTokens.add(
          excl
              .replaceAll('{type}', item.type.toLowerCase())
              .replaceAll('{name}', item.name),
        );
      }

      // Embed language and category as typed tokens (e.g. language:"english")
      if (filter.language != null && filter.language!.isNotEmpty) {
        embeddedTokens.add(
          includeTemplate
              .replaceAll('{type}', 'language')
              .replaceAll('{name}', filter.language!),
        );
      }
      if (filter.category != null && filter.category!.isNotEmpty) {
        embeddedTokens.add(
          includeTemplate
              .replaceAll('{type}', 'category')
              .replaceAll('{name}', filter.category!),
        );
      }
    }

    if (embeddedTokens.isNotEmpty) {
      effectiveQuery = [
        effectiveQuery,
        ...embeddedTokens,
      ].where((s) => s.isNotEmpty).join(' ');
    }

    // Use 'allGalleries' endpoint ONLY when there are truly no active filters.
    // If language/category/tags are set (even with empty text query), use 'search'.
    final isEmptyQuery = effectiveQuery.isEmpty && !filter.hasFilters;

    final searchTemplate = isEmptyQuery
        ? (endpoints['allGalleries'] ?? endpoints['search'] ?? '')
        : (endpoints['search'] ?? '');

    _logger.d('$_sourceId REST search config: api=$api');
    _logger.d(
      '$_sourceId REST search: effectiveQuery="$effectiveQuery", useAllGalleries=$isEmptyQuery, template="$searchTemplate"',
    );

    if (searchTemplate.isEmpty) {
      _logger.w('$_sourceId: no search endpoint configured');
      return const AdapterSearchResult(items: [], hasNextPage: false);
    }

    // Build URL using the effective query (with embedded filter tokens).
    // For raw tag_id searches (e.g. from detail tag tap), prefer dedicated
    // tagSearch endpoint when configured.
    final adjustedFilter = effectiveQuery != filter.query.trim()
        ? filter.copyWith(query: effectiveQuery)
        : filter;
    final sortValue = _resolveSearchSortValue(adjustedFilter, rawConfig);
    final rawParams = _extractRawSearchParams(adjustedFilter.query);
    String url;

    if (rawParams != null && rawParams.isNotEmpty) {
      final rawMap = _parseRawQueryParams(rawParams);
      // NHentai v2 search endpoint rejects requests without a non-empty query
      // param. When raw params have no text query (sort-only), route to
      // allGalleries endpoint which doesn't require a query string.
      final String rawBrowseTmpl;
      if (_sourceId == 'nhentai') {
        rawBrowseTmpl =
            (!rawMap.keys.any(
                  (k) => ['query', 'q', 'search', 'keyword'].contains(k),
                ) &&
                endpoints['allGalleries'] is String
            ? endpoints['allGalleries'] as String
            : searchTemplate);
      } else {
        rawBrowseTmpl = searchTemplate;
      }
      final tagSearchTemplate = endpoints['tagSearch'] ?? '';

      // Check if we have a tagSearch endpoint and any raw params
      if (tagSearchTemplate.isNotEmpty && rawMap.isNotEmpty) {
        final tagValue = _extractTagValueFromRawParams(rawMap);

        if (tagValue != null && tagValue.isNotEmpty) {
          final page = adjustedFilter.page > 0 ? adjustedFilter.page : 1;
          final baseTaggedUrl = _urlBuilder.resolve(tagSearchTemplate, {
            'tagId': tagValue,
            'page': page.toString(),
            'sort': sortValue,
            'query': '',
          });

          final mergedParams = _parseUrlQueryParams(baseTaggedUrl);
          for (final entry in rawMap.entries) {
            mergedParams[entry.key] = entry.value;
          }

          if (sortValue.isNotEmpty &&
              !(mergedParams['sort']?.any((v) => v.trim().isNotEmpty) ??
                  false)) {
            mergedParams['sort'] = [sortValue];
          }

          url = _rebuildUrlWithQueryParams(baseTaggedUrl, mergedParams);
        } else {
          url = _buildRawSearchUrl(rawBrowseTmpl, rawParams, adjustedFilter);
        }
      } else {
        url = _buildRawSearchUrl(rawBrowseTmpl, rawParams, adjustedFilter);
      }
    } else {
      url = _urlBuilder.buildSearchUrl(
        searchTemplate,
        adjustedFilter,
        sortValue: sortValue,
      );
    }

    if (adjustedFilter.radioGroupSelections.isNotEmpty) {
      final uri = Uri.tryParse(url);
      if (uri != null) {
        final newParams = Map<String, List<String>>.from(
          uri.queryParametersAll,
        );
        for (final entry in adjustedFilter.radioGroupSelections.entries) {
          if (entry.value.trim().isNotEmpty) {
            newParams[entry.key] = [entry.value.trim()];
          }
        }
        url = _rebuildUrlWithQueryParams(url, newParams);
      }
    }

    _logger.d('$_sourceId REST search: Built URL: $url');

    try {
      // Prepare request: apply delays + set anti-detection headers
      await _prepareRequest(rawConfig, referer: _getBaseUrl(rawConfig));

      _logger.d('$_sourceId REST search: Fetching URL: $url');
      final response = await _executeRequest<dynamic>(
        () => _dio.get<dynamic>(url, cancelToken: cancelToken),
      );
      _logger.d(
        '$_sourceId REST search: Got response status=${response.statusCode}',
      );

      final data = decodeRestJsonBody(response.data);

      final selectors = (rawConfig['selectors'] as Map<String, dynamic>?) ?? {};
      final items = _parseItemList(data, selectors, rawConfig);
      _logger.d('$_sourceId REST search: Parsed ${items.length} items');

      final hasNext = _parseHasNextPage(data, selectors);
      final totalPages = _parseTotalPages(data, selectors);
      final totalItems = _parseTotalItems(data, selectors);

      return AdapterSearchResult(
        items: items,
        hasNextPage: hasNext,
        totalPages: totalPages,
        totalItems: totalItems,
      );
    } catch (e, stackTrace) {
      if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
      _logger.e(
        '$_sourceId REST search failed',
        error: e,
        stackTrace: stackTrace,
      );
      FetchErrorReporter.notify(
        e,
        sourceId: _sourceId,
        feature: 'list',
        url: e is DioException ? e.requestOptions.uri.toString() : null,
        statusCode: e is DioException ? e.response?.statusCode : null,
      );
      return const AdapterSearchResult(items: [], hasNextPage: false);
    }
  }

  @override
  Future<AdapterDetailResult> fetchDetail(
    String contentId,
    Map<String, dynamic> rawConfig, {
    CancelToken? cancelToken,
  }) async {
    final api = rawConfig['api'] as Map<String, dynamic>?;
    // ── Schema detection ────────────────────────────────────────────────────
    final apiDetail = api?['detail'] as Map<String, dynamic>?;
    if (apiDetail != null) {
      return _fetchDetailNewSchema(
        contentId,
        rawConfig,
        api!,
        apiDetail,
        cancelToken: cancelToken,
      );
    }

    final rawEndpoints = (api?['endpoints'] as Map<String, dynamic>?) ?? {};
    final endpoints = <String, String>{
      for (final e in rawEndpoints.entries) e.key: _getEndpointPath(e.value),
    };
    final detailTemplate =
        endpoints['detail'] ?? endpoints['galleryDetail'] ?? '';
    if (detailTemplate.isEmpty) {
      _logger.w('$_sourceId: no detail endpoint configured');
      return AdapterDetailResult(
        content: _emptyContent(contentId),
        imageUrls: [],
      );
    }

    final url = _resolveRestUrl(detailTemplate, contentId);
    _logger.d('$_sourceId REST detail: $url');

    try {
      // Prepare request: apply delays + set anti-detection headers
      await _prepareRequest(rawConfig, referer: _getBaseUrl(rawConfig));

      _logger.d('$_sourceId REST detail: Fetching URL: $url');
      final response = await _executeRequest<dynamic>(
        () => _dio.get<dynamic>(url, cancelToken: cancelToken),
      );
      final data = decodeRestJsonBody(response.data);

      final selectors = (rawConfig['selectors'] as Map<String, dynamic>?) ?? {};
      final imageUrls = _parseImageUrls(data, selectors, rawConfig);
      final content = _parseDetail(
        contentId,
        data,
        selectors,
        rawConfig,
        imageUrls,
      );
      final contentWithLanguage = _applyDefaultLanguageIfMissing(
        content,
        rawConfig,
      );

      return AdapterDetailResult(
        content: contentWithLanguage,
        imageUrls: imageUrls,
      );
    } catch (e) {
      if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
      _logger.e('$_sourceId REST detail failed for $contentId', error: e);
      FetchErrorReporter.notify(
        e,
        sourceId: _sourceId,
        feature: 'detail',
        url: url,
        statusCode: e is DioException ? e.response?.statusCode : null,
      );
      return AdapterDetailResult(
        content: _emptyContent(contentId),
        imageUrls: [],
      );
    }
  }

  @override
  Future<List<Content>> fetchRelated(
    String contentId,
    Map<String, dynamic> rawConfig, {
    CancelToken? cancelToken,
  }) async {
    final api = rawConfig['api'] as Map<String, dynamic>?;

    // Batch two-phase mode short-circuits before any `endpoints.related`
    // request: phase 1 fetches target ids (thin /recommendation wrapper),
    // phase 2 resolves full item data (incl. cover) via multi-value ids[].
    final apiRelatedSniff = (api?['related'] as Map<String, dynamic>?);
    final batchCfg = apiRelatedSniff?['batch'] as Map<String, dynamic>?;
    if (batchCfg != null) {
      return _fetchRelatedBatch(
        contentId,
        rawConfig,
        api!,
        batchCfg,
        cancelToken: cancelToken,
      );
    }

    final rawEndpoints = (api?['endpoints'] as Map<String, dynamic>?) ?? {};
    final endpoints = <String, String>{
      for (final e in rawEndpoints.entries) e.key: _getEndpointPath(e.value),
    };
    final relatedTemplate = endpoints['related'] ?? '';
    if (relatedTemplate.isEmpty) return const [];

    final url = _resolveRestUrl(relatedTemplate, contentId);
    try {
      // Prepare request: apply delays + set anti-detection headers
      await _prepareRequest(rawConfig, referer: _getBaseUrl(rawConfig));

      _logger.d('$_sourceId REST related: Fetching URL: $url');
      final response = await _executeRequest<dynamic>(
        () => _dio.get<dynamic>(url, cancelToken: cancelToken),
      );
      final data = decodeRestJsonBody(response.data);

      // New schema: `api.related` block with `items` + `fields` (e.g. MangaDex
      // /recommendation returns wrapper objects whose manga lives in
      // relationships). Falls back to flat top-level `selectors`.
      final apiRelated = (api?['related'] as Map<String, dynamic>?);
      if (apiRelated != null) {
        final itemsPath = apiRelated['items'] as String?;
        if (itemsPath == null) return const [];
        final rawItems = _parser.extractItems(
          data,
          FieldSelector(selector: itemsPath),
        );
        final fieldsConfig =
            (apiRelated['fields'] as Map<String, dynamic>?) ?? {};
        return rawItems
            .map((item) {
              final fields = _extractRestFields(
                item,
                fieldsConfig,
                rawConfig: rawConfig,
              );
              final mapped = GenericContentMapper.toListItem(
                fields,
                sourceId: _sourceId,
              );
              return _applyDefaultLanguageIfMissing(mapped, rawConfig);
            })
            .where((c) => c.id.isNotEmpty && c.id != contentId)
            .toList();
      }

      final selectors = (rawConfig['selectors'] as Map<String, dynamic>?) ?? {};
      return _parseItemList(data, selectors, rawConfig);
    } catch (e) {
      if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
      _logger.w('$_sourceId: fetchRelated failed for $contentId', error: e);
      return const [];
    }
  }

  @override
  Future<List<Comment>> fetchComments(
    String contentId,
    Map<String, dynamic> rawConfig, {
    CancelToken? cancelToken,
  }) async {
    final api = rawConfig['api'] as Map<String, dynamic>?;
    final rawEndpoints = (api?['endpoints'] as Map<String, dynamic>?) ?? {};
    final endpoints = <String, String>{
      for (final e in rawEndpoints.entries) e.key: _getEndpointPath(e.value),
    };
    final commentsTemplate = endpoints['comments'] ?? '';
    if (commentsTemplate.isEmpty) return const [];

    final url = _resolveRestUrl(commentsTemplate, contentId);
    try {
      // Prepare request: apply delays + set anti-detection headers
      await _prepareRequest(rawConfig, referer: _getBaseUrl(rawConfig));

      _logger.d('$_sourceId REST comments: Fetching URL: $url');
      final response = await _executeRequest<dynamic>(
        () => _dio.get<dynamic>(url, cancelToken: cancelToken),
      );
      final data = decodeRestJsonBody(response.data);
      final selectors = (rawConfig['selectors'] as Map<String, dynamic>?) ?? {};
      return _parseCommentList(data, selectors, rawConfig);
    } catch (e) {
      if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
      _logger.w('$_sourceId: fetchComments failed for $contentId', error: e);
      return const [];
    }
  }

  @override
  Future<ChapterData?> fetchChapterImages(
    String chapterId,
    Map<String, dynamic> rawConfig, {
    CancelToken? cancelToken,
  }) async {
    final imagesCfg = rawConfig['api']?['images'] as Map<String, dynamic>?;
    if (imagesCfg == null) return null;

    final mode = imagesCfg['mode'] as String?;

    if (mode == 'atHome') {
      // Existing atHome mode implementation
      final endpoint = imagesCfg['atHomeEndpoint'] as String?;
      if (endpoint == null) return null;

      // Defensive guard: if the caller passed an external URL as the
      // chapterId (e.g. a Comikey link), skip at-home entirely. The
      // primary guard lives in DetailCubit.openChapter; this is a
      // safety net for any other caller.
      if (chapterId.startsWith('http://') || chapterId.startsWith('https://')) {
        _logger.d(
          '$_sourceId fetchChapterImages (atHome) skipped: chapterId is an external URL',
        );
        return null;
      }

      final baseApiUrl = _getBaseUrl(rawConfig);
      final fullPath = endpoint.startsWith('/') ? endpoint : '/$endpoint';
      final url = '$baseApiUrl${fullPath.replaceAll('{chapterId}', chapterId)}';
      _logger.d('$_sourceId REST at-home request: $url');

      try {
        final data = await _getAtHomePayloadWithRetry(
          url,
          rawConfig,
          maxAttempts: 3,
          cancelToken: cancelToken,
        );

        final baseUrl = data['baseUrl'] as String?;
        final chapterNode = data['chapter'] as Map<String, dynamic>?;
        if (baseUrl != null && chapterNode != null) {
          final hash = chapterNode['hash'] as String?;
          final dataFiles =
              (chapterNode['data'] as List<dynamic>?)
                  ?.map((e) => e.toString())
                  .where((e) => e.isNotEmpty)
                  .toList() ??
              const <String>[];
          final dataSaverFiles =
              (chapterNode['dataSaver'] as List<dynamic>?)
                  ?.map((e) => e.toString())
                  .where((e) => e.isNotEmpty)
                  .toList() ??
              const <String>[];
          final useDataSaver = dataFiles.isEmpty && dataSaverFiles.isNotEmpty;
          final fileNames = useDataSaver ? dataSaverFiles : dataFiles;

          // Defensive guard: empty at-home payload indicates an external
          // or unavailable chapter. Return null without retrying so the
          // caller can surface a clear error instead of retrying 3x.
          if (hash == null || hash.isEmpty || fileNames.isEmpty) {
            _logger.w(
              '$_sourceId fetchChapterImages (atHome) returned empty payload for $chapterId — likely external or unavailable chapter',
            );
            return null;
          }

          final imagePathSegment = useDataSaver ? 'data-saver' : 'data';
          final images = fileNames
              .map((fn) => '$baseUrl/$imagePathSegment/$hash/$fn')
              .toList();
          return ChapterData(images: images);
        }
      } catch (e) {
        if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
        _logger.e('$_sourceId fetchChapterImages (atHome) failed', error: e);
      }
    } else if (mode == 'htmlContent') {
      // HTML-in-JSON mode: chapter response JSON contains HTML with data-src images.
      // Config:
      //   "mode": "htmlContent",
      //   "contentPath": "$.chapter_detail.chapter_content",
      //   "serverPath": "$.chapter_detail.server",
      //   "attribute": "data-src"
      _logger.d('$_sourceId REST htmlContent images mode');

      try {
        final itemsSelector = _extractJsonSelector(imagesCfg['items']);
        if (itemsSelector.isEmpty) {
          _logger.w(
            '$_sourceId htmlContent: missing "items" selector (CSS selector for img tags)',
          );
          return null;
        }

        // Fetch chapter content to get images
        final dynamic chapterEndpointRaw =
            rawConfig['api']?['endpoints']?['images'] ??
            rawConfig['api']?['endpoints']?['pages'];
        final chapterEndpoint = _getEndpointPath(chapterEndpointRaw);
        if (chapterEndpoint.isEmpty) {
          _logger.w('$_sourceId images endpoint not configured');
          return null;
        }

        final baseApiUrl = _getBaseUrl(rawConfig);
        final fullPath = chapterEndpoint.startsWith('/')
            ? chapterEndpoint
            : '/$chapterEndpoint';

        var imageUrl = '$baseApiUrl$fullPath';
        final chapterIdFull = chapterId.trim();

        if (chapterIdFull.contains('/')) {
          final parts = chapterIdFull.split('/');
          imageUrl = imageUrl
              .replaceAll('{id}', parts.first)
              .replaceAll('{chapter}', parts.skip(1).join('/'))
              .replaceAll('{chapterId}', parts.skip(1).join('/'))
              .replaceAll('{chapterIdFull}', chapterIdFull);
        } else {
          imageUrl = imageUrl
              .replaceAll('{id}', chapterIdFull)
              .replaceAll('{chapter}', chapterIdFull)
              .replaceAll('{chapterId}', chapterIdFull)
              .replaceAll('{chapterIdFull}', chapterIdFull);
        }

        imageUrl = _applyLanguagePlaceholder(imageUrl, rawConfig);

        _logger.d('$_sourceId htmlContent request: $imageUrl');

        await _prepareRequest(rawConfig, referer: _getBaseUrl(rawConfig));
        final response = await _executeRequest<dynamic>(
          () => _dio.get<dynamic>(imageUrl, cancelToken: cancelToken),
        );
        final data = decodeRestJsonBody(response.data);

        // Extract HTML content from JSON
        final contentPath =
            (imagesCfg['contentPath'] as String?) ??
            r'$.chapter_detail.chapter_content';
        final serverPath = imagesCfg['serverPath'] as String?;
        final imgAttribute = (imagesCfg['attribute'] as String?) ?? 'data-src';

        final contentHtml = _parser.extractString(
          data,
          FieldSelector(selector: contentPath),
        );
        if (contentHtml == null || contentHtml.isEmpty) {
          _logger.w(
            '$_sourceId htmlContent: no HTML content found at $contentPath',
          );
          return null;
        }

        // Extract server prefix
        String? serverPrefix;
        if (serverPath != null) {
          serverPrefix = _parser.extractString(
            data,
            FieldSelector(selector: serverPath),
          );
        }

        // Parse HTML with GenericHtmlParser to extract image URLs
        final htmlParser = GenericHtmlParser(logger: _logger);
        final doc = htmlParser.parse(contentHtml);
        final selector = FieldSelector(
          selector: itemsSelector,
          attribute: imgAttribute,
        );
        var images = htmlParser.extractList(doc, selector);

        // Prefix with server if configured
        if (serverPrefix != null && serverPrefix.isNotEmpty) {
          images = images.map((img) {
            if (img.startsWith('/') || !img.startsWith('http')) {
              final separator = serverPrefix!.endsWith('/') ? '' : '/';
              final cleanImg = img.startsWith('/') ? img.substring(1) : img;
              return '$serverPrefix$separator$cleanImg';
            }
            return img;
          }).toList();
        }

        if (images.isNotEmpty) {
          _logger.d(
            '$_sourceId extracted ${images.length} images via htmlContent',
          );
          return ChapterData(images: images);
        }

        _logger.w('$_sourceId htmlContent: no images extracted');
        return null;
      } catch (e) {
        if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
        _logger.w('$_sourceId fetchChapterImages (htmlContent) failed: $e');
        return null;
      }
    } else if (mode == 'schaleData') {
      // Schale Network: two-step image fetch
      try {
        final parts = chapterId.split('/');
        if (parts.length < 2) {
          _logger.w('$_sourceId schaleData: chapterId not id/key: $chapterId');
          return null;
        }
        final bookId = parts[0];
        final bookKey = parts[1];
        final baseApiUrl = _getBaseUrl(rawConfig);
        final quality = imagesCfg['quality']?.toString() ?? '1280';
        final dataSel = imagesCfg['dataSelector']?.toString() ?? r'$.data.1280';

        // Step 1: POST detail to get quality-level IDs (id/key for the quality)
        final detailUrl = '$baseApiUrl/books/detail/$bookId/$bookKey';
        await _prepareRequest(rawConfig, referer: _getBaseUrl(rawConfig));
        final detailResp = await _executeRequest<dynamic>(
          () => _dio.post<dynamic>(detailUrl, cancelToken: cancelToken),
        );
        final detailData = decodeRestJsonBody(detailResp.data);

        // Navigate to quality data: "data.1280" (Map key) or "data.0"
        // (List index — POST quality blocks are arrays on schale-family APIs).
        final pathParts = dataSel.replaceAll(r'$.', '').split('.');
        Object? qNode = detailData;
        for (final k in pathParts) {
          if (k.isEmpty || qNode == null) {
            qNode = null;
            break;
          }
          if (qNode is Map) {
            qNode = qNode[k];
          } else if (qNode is List) {
            final idx = int.tryParse(k);
            if (idx == null || idx < 0 || idx >= qNode.length) {
              qNode = null;
              break;
            }
            qNode = qNode[idx];
          } else {
            qNode = null;
            break;
          }
        }
        if (qNode is! Map) {
          _logger.w('$_sourceId schaleData: quality data not found');
          return null;
        }
        final qualId = qNode['id']?.toString();
        final qualKey = qNode['key']?.toString();
        if (qualId == null ||
            qualKey == null ||
            qualId.isEmpty ||
            qualKey.isEmpty) {
          _logger.w('$_sourceId schaleData: quality ID/Key missing');
          return null;
        }

        // Step 2: GET page data (CDN base + entries)
        final pageUrl =
            '$baseApiUrl/books/data/$bookId/$bookKey/$qualId/$qualKey/$quality';
        final pageResp = await _executeRequest<dynamic>(
          () => _dio.get<dynamic>(pageUrl, cancelToken: cancelToken),
        );
        final pageData = decodeRestJsonBody(pageResp.data);
        if (pageData is! Map) return null;

        final base = pageData['base']?.toString() ?? '';
        final fallback = pageData['fallback']?.toString();
        final entries = pageData['entries'];
        if (base.isEmpty || entries is! List) return null;

        final images = <String>[];
        for (final e in entries) {
          if (e is! Map) continue;
          final p = e['path']?.toString() ?? '';
          if (p.isNotEmpty) {
            final cleanBase = base.endsWith('/')
                ? base.substring(0, base.length - 1)
                : base;
            final cleanPath = p.startsWith('/') ? p.substring(1) : p;
            var url = '$cleanBase/$cleanPath';

            // Append fallback URL if available
            if (fallback != null && fallback.isNotEmpty) {
              final cleanFallback = fallback.endsWith('/')
                  ? fallback.substring(0, fallback.length - 1)
                  : fallback;
              url = '$url|$cleanFallback/$cleanPath';
            }
            images.add(url);
          }
        }
        if (images.isEmpty) return null;
        _logger.d('$_sourceId schaleData: built ${images.length} CDN URLs');
        return ChapterData(images: images);
      } catch (e) {
        if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
        _logger.e(
          '$_sourceId fetchChapterImages (schaleData) failed',
          error: e,
        );
        return null;
      }
    } else if (mode == 'direct') {
      // Direct image URLs mode (e.g., DoujinDesu v2)
      _logger.d('$_sourceId REST direct images mode');

      try {
        final itemsSelector = _extractJsonSelector(imagesCfg['items']);
        if (itemsSelector.isEmpty) {
          _logger.w('$_sourceId direct images missing valid "items" selector');
          return null;
        }

        // Fetch chapter content to get images
        final dynamic chapterEndpointRaw =
            rawConfig['api']?['endpoints']?['images'] ??
            rawConfig['api']?['endpoints']?['pages'];
        final chapterEndpoint = _getEndpointPath(chapterEndpointRaw);
        if (chapterEndpoint.isEmpty) {
          _logger.w('$_sourceId images endpoint not configured');
          return null;
        }

        final baseApiUrl = _getBaseUrl(rawConfig);
        final fullPath = chapterEndpoint.startsWith('/')
            ? chapterEndpoint
            : '/$chapterEndpoint';

        // Supported chapter ID formats:
        // - Single value: "{chapter}" or "{chapterId}" (legacy/simple sources)
        // - Composite value: "{contentId}/{chapterPart}" (e.g. slug/index)
        //   used by sources that require both series/content ID and chapter ID.
        var imageUrl = '$baseApiUrl$fullPath';
        final chapterIdFull = chapterId.trim();

        if (chapterIdFull.startsWith('http')) {
          imageUrl = chapterIdFull;
          _logger.d('$_sourceId absolute chapter format: $chapterIdFull');
        } else {
          String contentIdToken = chapterIdFull;
          String chapterToken = chapterIdFull;

          if (chapterIdFull.contains('/')) {
            final parts = chapterIdFull.split('/');
            if (parts.length >= 2) {
              contentIdToken = parts.first;
              chapterToken = parts.skip(1).join('/');
            }
          }

          imageUrl = imageUrl
              .replaceAll('{id}', contentIdToken)
              .replaceAll('{chapter}', chapterToken)
              .replaceAll('{chapterId}', chapterToken)
              .replaceAll('{chapterIdFull}', chapterIdFull);

          if (chapterIdFull.contains('/')) {
            _logger.d(
              '$_sourceId composite chapter format: content=$contentIdToken, chapter=$chapterToken',
            );
          } else {
            _logger.d('$_sourceId single chapter format: $chapterIdFull');
          }
        }

        imageUrl = _applyLanguagePlaceholder(imageUrl, rawConfig);

        _logger.d('$_sourceId direct images request: $imageUrl');

        await _prepareRequest(rawConfig, referer: _getBaseUrl(rawConfig));
        final response = await _executeRequest<dynamic>(
          () => _dio.get<dynamic>(imageUrl, cancelToken: cancelToken),
        );
        final data = decodeRestJsonBody(response.data);

        // Debug: Log the data structure
        _logger.d(
          '$_sourceId images response data keys: ${data is Map ? data.keys : 'not a map'}',
        );

        // For direct mode, images are returned as array of strings (not array of objects)
        // Use extractList which returns List<String> directly
        try {
          var images = _parser.extractList(
            data,
            FieldSelector(selector: itemsSelector),
          );

          _logger.d(
            '$_sourceId extracted ${images.length} direct images via extractList',
          );

          // Apply proxy URL transformation if configured
          images = _applyImageProxy(images, imagesCfg);

          if (images.isNotEmpty) {
            return ChapterData(images: images);
          }
        } catch (e) {
          _logger.w('$_sourceId failed to extract images via extractList: $e');
        }

        // Fallback: try extractItems (for array of objects)
        final rawImages = _parser.extractItems(
          data,
          FieldSelector(selector: itemsSelector),
        );
        _logger.d(
          '$_sourceId raw images extracted (selector: $itemsSelector): ${rawImages.length} items',
        );

        var images = rawImages
            .map((e) => e.toString())
            .where((e) => e.isNotEmpty)
            .toList();

        // Apply proxy URL transformation if configured
        images = _applyImageProxy(images, imagesCfg);

        _logger.d(
          '$_sourceId extracted ${images.length} direct images (fallback)',
        );

        return ChapterData(images: images);
      } catch (e) {
        if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
        _logger.w('$_sourceId fetchChapterImages (direct) failed: $e');
      }
    } else if (mode == 'attachments') {
      // Creator-archive posts (Kemono/Coomer style): one chapter per post,
      // media from the `file` object plus the `attachments` array.
      // Config (`api.images`):
      //   "mode": "attachments",
      //   "filePath": "$.file",               // `{name,path}` or `{}` / null
      //   "attachmentsPath": "$.attachments[*]",
      //   "nameKey": "name", "pathKey": "path",
      //   "mediaBase": "https://c1.kemono.cr/data"  // else assetHosts.media,
      //                                            // else the API/base URL
      //   "postPath": "$.post"                 // optional envelope unwrap
      // Endpoint: `api.endpoints.images`, falling back to `api.endpoints.detail`,
      // with composite-ID placeholders (`{service}/{user}/{id}`) resolved
      // from the chapter ID. Video entries become [VideoStreamSource]s,
      // image entries stay plain images; duplicates collapse.
      _logger.d('$_sourceId REST attachments images mode');
      try {
        final dynamic endpointRaw =
            rawConfig['api']?['endpoints']?['images'] ??
            rawConfig['api']?['endpoints']?['detail'];
        final endpoint = _getEndpointPath(endpointRaw);
        if (endpoint.isEmpty) {
          _logger.w('$_sourceId attachments: no images/detail endpoint');
          return null;
        }
        final attachmentUrl = _resolveRestUrl(endpoint, chapterId.trim());
        await _prepareRequest(rawConfig, referer: _getBaseUrl(rawConfig));
        final response = await _executeRequest<dynamic>(
          () => _dio.get<dynamic>(attachmentUrl, cancelToken: cancelToken),
        );
        final data = decodeRestJsonBody(response.data);
        final postPath = imagesCfg['postPath']?.toString().trim() ?? '';
        final dynamic post = (postPath.isNotEmpty)
            ? _parser.extractRaw(data, FieldSelector(selector: postPath))
            : data;
        if (post == null) {
          _logger.w('$_sourceId attachments: no post at $postPath');
          return null;
        }
        final filePath = imagesCfg['filePath']?.toString() ?? r'$.file';
        final attachmentsPath =
            imagesCfg['attachmentsPath']?.toString() ?? r'$.attachments[*]';
        final nameKey = imagesCfg['nameKey']?.toString() ?? 'name';
        final pathKey = imagesCfg['pathKey']?.toString() ?? 'path';
        final mediaBase =
            imagesCfg['mediaBase']?.toString() ?? imagesCfg['base']?.toString();
        final referer = _getBaseUrl(rawConfig);
        final entries = _extractAttachmentEntries(
          post,
          filePath: filePath,
          attachmentsPath: attachmentsPath,
          nameKey: nameKey,
          pathKey: pathKey,
          rawConfig: rawConfig,
          explicitBase: (mediaBase == null || mediaBase.trim().isEmpty)
              ? null
              : mediaBase,
        );
        final media = splitRestAttachmentMedia(entries, referer: referer);
        if (media.images.isEmpty && media.videos.isEmpty) {
          _logger.d('$_sourceId attachments: no playable media for $chapterId');
          return ChapterData(images: const [], videoSources: const []);
        }
        _logger.d(
          '$_sourceId attachments: ${media.images.length} images, '
          '${media.videos.length} videos for $chapterId',
        );
        return ChapterData(
          images: media.images,
          videoSources: media.videos,
          videoReferer: referer,
        );
      } catch (e) {
        if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
        _logger.w('$_sourceId fetchChapterImages (attachments) failed: $e');
      }
    } else if (mode == 'videoMap') {
      // Quality-keyed video map (Porntasia style):
      // `api.images.videoMapPath` points to `{ "240": "/path/240.m3u8", "480": ... }`.
      try {
        final dynamic endpointRaw =
            rawConfig['api']?['endpoints']?['images'] ??
            rawConfig['api']?['endpoints']?['detail'];
        final endpoint = _getEndpointPath(endpointRaw);
        if (endpoint.isEmpty) {
          _logger.w('$_sourceId videoMap: no images/detail endpoint');
          return null;
        }
        final videoUrl = _resolveRestUrl(endpoint, chapterId.trim());
        await _prepareRequest(rawConfig, referer: _getBaseUrl(rawConfig));
        final response = await _executeRequest<dynamic>(
          () => _dio.get<dynamic>(videoUrl, cancelToken: cancelToken),
        );
        final data = decodeRestJsonBody(response.data);
        final mapPath =
            imagesCfg['videoMapPath']?.toString().trim() ?? r'$.video_urls';
        final rawMap = _parser.extractRaw(
          data,
          FieldSelector(selector: mapPath),
        );
        if (rawMap is! Map) {
          return const ChapterData(images: [], videoSources: []);
        }
        final excludeKeys =
            (imagesCfg['excludeKeys'] as List<dynamic>? ?? const <dynamic>[])
                .map((e) => e.toString())
                .toList(growable: false);
        final mediaBase =
            imagesCfg['mediaBase']?.toString().trim() ??
            _getBaseUrl(rawConfig) ??
            '';
        final headers = _extractHeaders(rawConfig);
        final referer =
            imagesCfg['referer']?.toString().trim() ??
            headers['Referer'] ??
            _getBaseUrl(rawConfig) ??
            '';
        final videos = parseRestVideoMap(
          rawMap.map((k, v) => MapEntry(k.toString(), v)),
          mediaBase: mediaBase,
          excludeKeys: excludeKeys,
          referer: referer,
          headers: headers.isEmpty ? null : headers,
        );
        return ChapterData(
          images: const [],
          videoSources: videos,
          videoReferer: referer,
        );
      } catch (e) {
        if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
        _logger.w('$_sourceId fetchChapterImages (videoMap) failed: $e');
      }
    } else if (mode == 'fileUrl') {
      // Iwara-style two-hop video extraction: the detail (or images)
      // endpoint JSON carries a signed `fileUrl`; fetching it yields a bare
      // resolution array mapped to [VideoStreamSource]s.
      // Config (`api.images`):
      //   "mode": "fileUrl",
      //   "fileUrlPath": "$.fileUrl", "embedUrlPath": "$.embedUrl",
      //   "items": "$[*]", "labelPath": "$.name",
      //   "viewPath": "$.src.view", "typePath": "$.type",
      //   "skipLabels": ["preview"], "expiresQuery": "expires",
      //   "videoReferer": "https://www.iwara.ai/"
      _logger.d('$_sourceId REST fileUrl video mode');
      try {
        final dynamic endpointRaw =
            rawConfig['api']?['endpoints']?['images'] ??
            rawConfig['api']?['endpoints']?['detail'];
        final endpoint = _getEndpointPath(endpointRaw);
        if (endpoint.isEmpty) {
          _logger.w('$_sourceId fileUrl: no images/detail endpoint');
          return null;
        }
        var resolvedChapterId = chapterId.trim();
        if (!resolvedChapterId.contains('/') &&
            endpoint.contains('{id0}') &&
            endpoint.contains('{id1}')) {
          resolvedChapterId = 'video/$resolvedChapterId';
        }
        final detailUrl = _resolveRestUrl(endpoint, resolvedChapterId);
        await _prepareRequest(rawConfig, referer: _getBaseUrl(rawConfig));
        final detailResp = await _executeRequest<dynamic>(
          () => _dio.get<dynamic>(detailUrl, cancelToken: cancelToken),
        );
        final detailData = decodeRestJsonBody(detailResp.data);

        final fileUrlPath =
            imagesCfg['fileUrlPath']?.toString() ?? r'$.fileUrl';
        var fileUrl = _parser.extractString(
          detailData,
          FieldSelector(selector: fileUrlPath),
        );
        if (fileUrl == null || fileUrl.trim().isEmpty) {
          final embedUrlPath =
              imagesCfg['embedUrlPath']?.toString() ?? r'$.embedUrl';
          fileUrl = _parser.extractString(
            detailData,
            FieldSelector(selector: embedUrlPath),
          );
        }
        final trimmedFileUrl = fileUrl?.trim() ?? '';
        if (trimmedFileUrl.isEmpty) {
          final imageItemsPath = imagesCfg['imageItemsPath']?.toString().trim();
          final imageTemplate = imagesCfg['imageTemplate']?.toString().trim();
          if (imageItemsPath != null &&
              imageItemsPath.isNotEmpty &&
              imageTemplate != null &&
              imageTemplate.isNotEmpty) {
            final imageEntries = _parser.extractItems(
              detailData,
              FieldSelector(selector: imageItemsPath),
            );
            final imageUrls = <String>[];
            for (final entry in imageEntries) {
              final id = entry['id']?.toString().trim() ?? '';
              final name = entry['name']?.toString().trim() ?? '';
              if (id.isEmpty || name.isEmpty) continue;
              imageUrls.add(
                imageTemplate.replaceAll('{id}', id).replaceAll('{name}', name),
              );
            }
            if (imageUrls.isNotEmpty) {
              _logger.d(
                '$_sourceId fileUrl image fallback: ${imageUrls.length} images for $chapterId',
              );
              return ChapterData(images: imageUrls);
            }
          }
          _logger.w('$_sourceId fileUrl: empty fileUrl for $chapterId');
          return null;
        }

        // `src.view`/`fileUrl` are protocol-relative (`//host/...`).
        final hoppingUrl = trimmedFileUrl.startsWith('//')
            ? 'https:$trimmedFileUrl'
            : trimmedFileUrl;
        final hopResp = await _executeRequest<dynamic>(
          () => _dio.get<dynamic>(hoppingUrl, cancelToken: cancelToken),
        );
        final hopData = decodeRestJsonBody(hopResp.data);

        final itemsPath = imagesCfg['items']?.toString() ?? r'$[*]';
        final labelPath = imagesCfg['labelPath']?.toString() ?? r'$.name';
        final viewPath = imagesCfg['viewPath']?.toString() ?? r'$.src.view';
        final typePath = imagesCfg['typePath']?.toString() ?? r'$.type';
        final skipLabels =
            (imagesCfg['skipLabels'] as List<dynamic>? ?? const ['preview'])
                .map((e) => e.toString().toLowerCase())
                .toSet();
        final expiresQuery =
            imagesCfg['expiresQuery']?.toString().trim().isNotEmpty == true
            ? imagesCfg['expiresQuery'].toString().trim()
            : 'expires';
        // Fallback CDN nodes, defaulting to mikoto/hime when unconfigured.
        final parsedFallbackHosts = _readStringList(
          imagesCfg['cdnFallbackHosts'],
        );
        final cdnFallbackHosts = parsedFallbackHosts.isEmpty
            ? IwaraRelay.defaultCdnFallbackHosts
            : parsedFallbackHosts;
        final relayTemplate = imagesCfg['iwaraRelayEnabled'] == true
            ? IwaraRelay.normalizeTemplate(
                imagesCfg['iwaraRelayUrlTemplate']?.toString(),
              )
            : null;

        final headers = _extractHeaders(rawConfig);
        final referer =
            imagesCfg['videoReferer']?.toString().trim().isNotEmpty == true
            ? imagesCfg['videoReferer'].toString().trim()
            : (headers['Referer']?.trim().isNotEmpty == true
                  ? headers['Referer']!.trim()
                  : (_getBaseUrl(rawConfig) ?? ''));

        final entries = _parser.extractItems(
          hopData,
          FieldSelector(selector: itemsPath),
        );
        final videos = <VideoStreamSource>[];
        for (final entry in entries) {
          final label =
              (_parser.extractString(
                        entry,
                        FieldSelector(selector: labelPath),
                      ) ??
                      entry['name']?.toString() ??
                      '')
                  .trim();
          if (label.isEmpty || skipLabels.contains(label.toLowerCase())) {
            continue;
          }
          var view =
              (_parser.extractString(
                        entry,
                        FieldSelector(selector: viewPath),
                      ) ??
                      '')
                  .trim();
          if (view.isEmpty) continue;
          if (view.startsWith('//')) view = 'https:$view';
          final mime = _parser
              .extractString(entry, FieldSelector(selector: typePath))
              ?.trim();
          final qualityHeight = int.tryParse(
            RegExp(r'^(\d+)').firstMatch(label)?.group(1) ?? '',
          );
          // Infer kind + expiry from the raw `view` URL first: a wrapped
          // `/view?url=...` relay URL must still classify as progressive
          // with a valid `expiresAt`, and headers (notably per-source
          // `X-Site`) pass through untouched — only the URL is rewritten.
          final kind = _inferFileUrlKind(view, mime);
          final expiresAt = _expiresAtFromUrl(view, expiresQuery);
          final wrappedView = relayTemplate == null
              ? view
              : IwaraRelay.wrap(view, relayTemplate);
          videos.add(
            VideoStreamSource(
              id: '${chapterId.trim()}_$label',
              label: label,
              url: wrappedView,
              kind: kind,
              mimeType: (mime == null || mime.isEmpty) ? null : mime,
              qualityHeight: qualityHeight,
              referer: referer.isEmpty ? null : referer,
              headers: headers,
              expiresAt: expiresAt,
              cdnFallbackHosts: cdnFallbackHosts,
            ),
          );
        }
        if (videos.isEmpty) {
          _logger.d('$_sourceId fileUrl: no playable sources for $chapterId');
          return const ChapterData(images: [], videoSources: []);
        }
        videos.sort(_compareFileUrlQuality);
        _logger.d(
          '$_sourceId fileUrl: ${videos.length} sources for $chapterId',
        );
        return ChapterData(
          images: const [],
          videoSources: videos,
          videoReferer: referer.isEmpty ? null : referer,
        );
      } catch (e) {
        if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
        _logger.w('$_sourceId fetchChapterImages (fileUrl) failed: $e');
      }
    }

    return null;
  }

  // ── Helpers ────────────────────────────────────────────────────────────────

  // Extract headers from network.headers configuration block.
  Map<String, String> _extractHeaders(Map<String, dynamic> rawConfig) {
    _logger.d(
      '$_sourceId: _extractHeaders called, rawConfig keys: ${rawConfig.keys.toList()}',
    );

    final network = rawConfig['network'] as Map<String, dynamic>?;
    if (network == null) {
      _logger.w('$_sourceId: network config is null');
      return const {};
    }

    _logger.d('$_sourceId: network keys: ${network.keys.toList()}');

    final headersRaw = network['headers'] as Map<String, dynamic>?;
    if (headersRaw == null) {
      _logger.w('$_sourceId: network.headers is null');
      return const {};
    }

    _logger.d('$_sourceId: Found ${headersRaw.length} headers in config');

    // Convert all values to strings
    final headers = headersRaw.map(
      (key, value) => MapEntry(key, value.toString()),
    );
    _logger.d('$_sourceId: Extracted headers: ${headers.keys.toList()}');
    return headers;
  }

  // Merge Dio's default headers with configured headers.
  // Configured headers take precedence for conflicts (e.g., override User-Agent).
  // Preserves critical headers like cookies from Cloudflare bypass.
  Map<String, dynamic> _mergeHeaders(
    Map<String, dynamic> dioDefaultHeaders,
    Map<String, String> configuredHeaders,
  ) {
    final merged = <String, dynamic>{...dioDefaultHeaders};
    configuredHeaders.forEach((key, value) {
      merged[key] = value;
    });
    _logger.d(
      '$_sourceId: Merged headers - Dio: ${dioDefaultHeaders.length}, Configured: ${configuredHeaders.length}, Total: ${merged.length}',
    );
    return merged;
  }

  // Get request headers with proper priority:
  // 1. If HeadersGenerator provided (AntiDetection), use it (highest priority)
  // 2. Otherwise, merge config headers with Dio defaults
  // 3. If no config headers, use Dio defaults only
  // Prepare HTTP request by applying delays and setting anti-detection headers.
  ///
  // This method mimics NhentaiApiClient's per-request preparation:
  // 1. Apply rate limiting delay (if configured)
  // 2. Generate and apply fresh headers to Dio instance (if configured)
  ///
  // CRITICAL: Headers are set DIRECTLY on `_dio.options.headers`, not via `Options()`,
  // to match the behavior of specialized sources like NhentaiSource.
  Future<void> _prepareRequest(
    Map<String, dynamic> rawConfig, {
    String? referer,
  }) async {
    // Step 1: Apply rate limiting delay (mimics AntiDetection.applyRandomDelay)
    if (_delayApplier != null) {
      await _delayApplier();
    }

    // Step 2: Apply anti-detection headers (mimics NhentaiApiClient behavior)
    if (_headersGenerator != null) {
      final generatedHeaders = _headersGenerator(referer: referer);
      _logger.d(
        '$_sourceId: Using dynamic headers generator (${generatedHeaders.length} headers)',
      );

      // SET headers directly on Dio instance (not via Options)
      _dio.options.headers = _mergeHeaders(
        _dio.options.headers,
        generatedHeaders,
      );
      return;
    }

    // Fallback: Use static config headers if no generator provided
    final configHeaders = _extractHeaders(rawConfig);
    if (configHeaders.isNotEmpty) {
      _logger.d(
        '$_sourceId: Using config headers (${configHeaders.length} headers)',
      );
      _dio.options.headers = _mergeHeaders(_dio.options.headers, configHeaders);
      return;
    }

    // Priority 3: Dio defaults only (no modification needed)
    _logger.d('$_sourceId: Using Dio default headers only');
  }

  Future<T> _executeRequest<T>(Future<T> Function() request) {
    return executeWithRateLimitRetry<T>(() {
      if (_rateLimiter == null) {
        return request();
      }
      return _rateLimiter.execute(request);
    }, logger: _logger);
  }

  // Resolves a REST URL template with composite-ID awareness: positional
  // `{id0}`… placeholders are always filled from slash-separated content
  // IDs, and `{service}`/`{user}`/`{id}` rebind to ID parts only when the
  // template actually names split parts (Kemono/Coomer
  // `service/user/post`). Templates using bare `{id}` (e.g. schale-family
  // `/books/detail/{id}`) resolve it to the full composite ID — rebinding
  // silently dropped every leading segment (live 404 on the key-only URL).
  // Plain IDs behave exactly like [GenericUrlBuilder.buildDetailUrl].
  String _resolveRestUrl(String template, String contentId) => _urlBuilder
      .resolve(template, _compositeIdParams(contentId, template: template));

  // Substitutes composite-ID placeholders in an already-absolute URL (e.g.
  // chapter/statistics endpoints built from a base API URL).
  String _substituteCompositeIds(String url, String contentId) {
    var out = url;
    _compositeIdParams(contentId, template: url).forEach((key, value) {
      out = out.replaceAll('{$key}', value);
    });
    return out;
  }

  // Resolves a media path (attachment `path`, relative cover) against the
  // configured media base: explicit [explicitBase] (config `mediaBase`),
  // then `assetHosts.media`, then the API/base URL. Absolute, magnet and
  // protocol-relative URLs pass through (the latter upgraded to https).
  String _resolveRestMediaUrl(
    String raw,
    Map<String, dynamic> rawConfig, {
    String? explicitBase,
  }) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed.startsWith('http://') ||
        trimmed.startsWith('https://') ||
        trimmed.startsWith('magnet:')) {
      return trimmed;
    }
    if (trimmed.startsWith('//')) return 'https:$trimmed';
    var base = (explicitBase ?? '').trim();
    if (base.isEmpty) {
      final assetHosts = rawConfig['assetHosts'];
      if (assetHosts is Map) {
        base = assetHosts['media']?.toString().trim() ?? '';
      }
    }
    if (base.isEmpty) base = _getBaseUrl(rawConfig)?.trim() ?? '';
    base = base.replaceAll(RegExp(r'/+$'), '');
    if (base.isEmpty) return trimmed;
    final path = trimmed.startsWith('/') ? trimmed.substring(1) : trimmed;
    return '$base/$path';
  }

  // Infers the stream kind for `fileUrl`-mode URLs. Signed iwara URLs
  // (`//acheron.iwara.tv/view?...&filename=<id>_360.mp4`) carry no video
  // extension in the path, so the `filename` query param and the entry
  // MIME type are consulted before falling back to path inference.
  static int _compareFileUrlQuality(VideoStreamSource a, VideoStreamSource b) {
    int rank(VideoStreamSource s) {
      final h = s.qualityHeight;
      if (h == 540) return 0;
      if (h == 720) return 1;
      if (h == 360) return 2;
      if (h != null && h > 0) return 3;
      return 4; // 'Source' / original last so fast streams start first
    }

    final ra = rank(a);
    final rb = rank(b);
    if (ra != rb) return ra.compareTo(rb);
    return (a.qualityHeight ?? 99999).compareTo(b.qualityHeight ?? 99999);
  }

  VideoStreamKind _inferFileUrlKind(String url, String? mime) {
    final lower = url.toLowerCase();
    if (lower.contains('.m3u8')) return VideoStreamKind.hls;
    if (lower.contains('.mpd')) return VideoStreamKind.dash;
    const progressiveExts = ['.mp4', '.webm', '.mov', '.m4v', '.mkv'];
    final path = Uri.tryParse(url)?.path.toLowerCase() ?? '';
    for (final ext in progressiveExts) {
      if (path.endsWith(ext)) return VideoStreamKind.progressive;
    }
    final query = Uri.tryParse(url)?.query.toLowerCase() ?? '';
    for (final ext in progressiveExts) {
      if (query.contains(ext)) return VideoStreamKind.progressive;
    }
    final mimeLower = (mime ?? '').toLowerCase();
    if (mimeLower.contains('mpegurl')) return VideoStreamKind.hls;
    if (mimeLower.contains('dash')) return VideoStreamKind.dash;
    if (mimeLower.startsWith('video/')) return VideoStreamKind.progressive;
    return VideoStreamSource.inferKindFromUrl(url);
  }

  // Reads an `expires` epoch from a signed URL query param. Values with
  // more than 11 digits are milliseconds, otherwise seconds.
  DateTime? _expiresAtFromUrl(String url, String paramName) {
    final raw = Uri.tryParse(url)?.queryParameters[paramName];
    final epoch = int.tryParse(raw ?? '');
    if (epoch == null) return null;
    final ms = (raw!.length > 11) ? epoch : epoch * 1000;
    return DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
  }

  // Collects creator-archive media entries (`file` object first, then
  // `attachments`) as resolved absolute [RestAttachmentEntry]s. Empty maps
  // (`file: {}`), blank paths and unresolvable URLs are skipped; ordering
  // is preserved so the `file` entry wins ties before dedup downstream.
  List<RestAttachmentEntry> _extractAttachmentEntries(
    dynamic post, {
    required String filePath,
    required String attachmentsPath,
    required String nameKey,
    required String pathKey,
    required Map<String, dynamic> rawConfig,
    String? explicitBase,
  }) {
    final raws = <Map<String, dynamic>>[];
    final file = _parser.extractRaw(post, FieldSelector(selector: filePath));
    if (file is Map<String, dynamic>) {
      raws.add(file);
    } else if (file is List) {
      raws.addAll(file.whereType<Map<String, dynamic>>());
    }
    raws.addAll(
      _parser.extractItems(post, FieldSelector(selector: attachmentsPath)),
    );
    final entries = <RestAttachmentEntry>[];
    for (final raw in raws) {
      final path = raw[pathKey]?.toString().trim() ?? '';
      if (path.isEmpty) continue;
      final url = _resolveRestMediaUrl(
        path,
        rawConfig,
        explicitBase: explicitBase,
      );
      if (url.isEmpty) continue;
      entries.add(
        RestAttachmentEntry(name: raw[nameKey]?.toString() ?? '', url: url),
      );
    }
    return entries;
  }

  // Extract base URL from config for referer header.
  String? _getBaseUrl(Map<String, dynamic> rawConfig) {
    final api = rawConfig['api'] as Map<String, dynamic>?;
    final apiUrl = (api?['url'] ?? api?['apiBase'])?.toString().trim();
    if (apiUrl != null && apiUrl.isNotEmpty) {
      return apiUrl;
    }

    final fallback = rawConfig['baseUrl']?.toString().trim();
    if (fallback == null || fallback.isEmpty) {
      return null;
    }
    return fallback;
  }

  // Resolves an avatar URL that may be:
  //  - protocol-relative  (`//i1.nhentai.net/avatars/…`)
  //  - root-relative      (`/avatars/…`)
  //  - bare relative      (`avatars/177627.png?_=…`)  ← nhentai API format
  //  - already absolute   (`https://…`)
  ///
  // [avatarBaseUrl] should be the CDN origin declared in the source config
  // as `avatarBaseUrl` (e.g. `https://i1.nhentai.net`).
  String? _resolveAvatarUrl(String? raw, String? avatarBaseUrl) {
    if (raw == null || raw.isEmpty) return null;
    if (raw.startsWith('https://') || raw.startsWith('http://')) return raw;
    if (raw.startsWith('//')) return 'https:$raw';

    final base = (avatarBaseUrl ?? '').replaceAll(RegExp(r'/+$'), '');
    if (raw.startsWith('/')) {
      return base.isNotEmpty ? '$base$raw' : 'https:/$raw';
    }
    // Bare relative path (nhentai: `avatars/3407292.png?_=…`)
    return base.isNotEmpty ? '$base/$raw' : raw;
  }

  String? _extractResolvedAsset(
    dynamic data,
    Map<String, dynamic> selectors, {
    required String key,
    required Map<String, dynamic> rawConfig,
    required String hostKey,
  }) {
    final value = _extract(data, selectors, key);
    if (value == null || value.trim().isEmpty) return null;
    return _resolveConfiguredAssetUrl(value, rawConfig, hostKey: hostKey);
  }

  List<String> _extractResolvedAssetList(
    dynamic data,
    Map<String, dynamic> selectors, {
    required String key,
    required Map<String, dynamic> rawConfig,
    required String hostKey,
  }) {
    final selector = _selectorOrNull(selectors, key);
    if (selector == null) return const [];

    return _parser
        .extractList(data, selector)
        .where((value) => value.trim().isNotEmpty)
        .map(
          (value) =>
              _resolveConfiguredAssetUrl(value, rawConfig, hostKey: hostKey),
        )
        .toList();
  }

  String _resolveConfiguredAssetUrl(
    String rawPath,
    Map<String, dynamic> rawConfig, {
    required String hostKey,
  }) {
    if (rawPath.startsWith('https://') || rawPath.startsWith('http://')) {
      return rawPath;
    }

    final assetHosts =
        (rawConfig['assetHosts'] as Map<String, dynamic>?) ?? const {};
    final host = assetHosts[hostKey]?.toString().trim() ?? '';
    if (host.isEmpty) return rawPath;

    final normalizedHost = host.replaceAll(RegExp(r'/+$'), '');
    final normalizedPath = rawPath.startsWith('/')
        ? rawPath.substring(1)
        : rawPath;
    return '$normalizedHost/$normalizedPath';
  }

  String _extractJsonSelector(dynamic value) {
    if (value == null) return '';
    if (value is String) return value.trim();
    if (value is Map) {
      final selector = value['selector'] ?? value['path'] ?? value['jsonPath'];
      return selector?.toString().trim() ?? '';
    }
    return value.toString().trim();
  }

  String _applyLanguagePlaceholder(
    String url,
    Map<String, dynamic> rawConfig, {
    String? requestedLanguage,
  }) {
    if (!url.contains('{language}')) return url;
    final language = _resolveLanguageCode(
      requestedLanguage: requestedLanguage,
      defaultLanguage: rawConfig['defaultLanguage'] as String?,
    );
    if (language == 'all') {
      return _removeLanguagePlaceholderParam(url);
    }
    return url.replaceAll('{language}', language);
  }
}

// Internal DTO used by [GenericRestAdapter._parseTagObjects] to return the
// result of splitting a unified tags array by type.
class _TagSplit {
  const _TagSplit({
    required this.tags,
    required this.artists,
    required this.characters,
    required this.parodies,
    required this.groups,
    required this.language,
  });

  final List<Tag> tags;
  final List<String> artists;
  final List<String> characters;
  final List<String> parodies;
  final List<String> groups;
  final String language;
}

// Extract endpoint path from config value.
///
// Supports both old schema (string) and new schema (object with `path` +
// optional `params` map).
String _getEndpointPath(dynamic endpoint) {
  if (endpoint == null) return '';
  if (endpoint is String) return endpoint;
  if (endpoint is Map<String, dynamic>) {
    final path = endpoint['path']?.toString() ?? '';
    if (path.isEmpty) return '';

    final rawParams = endpoint['params'];
    if (rawParams is! Map) return path;

    final params = <String, String>{};
    rawParams.forEach((key, value) {
      if (key == null || value == null) return;
      final keyStr = key.toString().trim();
      final valueStr = value.toString().trim();
      if (keyStr.isEmpty || valueStr.isEmpty) return;
      params[keyStr] = valueStr;
    });

    if (params.isEmpty) return path;

    final separator = path.contains('?') ? '&' : '?';
    final query = params.entries.map((e) => '${e.key}=${e.value}').join('&');
    return '$path$separator$query';
  }
  return endpoint.toString();
}

// Lenient JSON body decoder for REST responses.
//
// Some JSON APIs answer with a non-JSON `Content-Type` (observed:
// `text/css; charset=utf-8` on Kemono/Coomer). Dio may then hand the body
// over as a raw [String] instead of a decoded object. This helper parses
// such string bodies back into JSON and passes Maps/Lists through
// untouched, so every adapter call site behaves the same regardless of the
// declared content type. Unparseable bodies are returned as-is; the JSONPath
// parser yields empty results for them and callers fall back to empty lists.
dynamic decodeRestJsonBody(dynamic data) {
  if (data is String) {
    final trimmed = data.trim();
    if (trimmed.isEmpty) return null;
    try {
      return jsonDecode(trimmed);
    } on FormatException {
      return data;
    }
  }
  return data;
}

/// Placeholders that address slash-separated ID parts explicitly
/// (Kemono/Coomer `{service}`/`{user}`, Porntasia/iwara `{id0}`/`{id1}`).
final _splitIdPlaceholder = RegExp(r'\{(service|user|id\d+)\}');

// Builds the placeholder map for a REST URL template from a [contentId]
// that may be composite (`service/user/post`, e.g. Kemono/Coomer post IDs).
//
// Always provides `{id}`/`{contentId}` (the full composite ID) plus
// positional `{id0}`, `{id1}`, … parts. `{service}`, `{user}` and the
// `{id}` rebind to ID parts apply only when [template] actually names
// split parts, so a template like
// `/api/v1/{service}/user/{user}/post/{id}` resolves directly while a
// bare-`{id}` template keeps the full composite ID. A null [template]
// preserves the legacy rebind for non-URL callers.
Map<String, String> _compositeIdParams(String contentId, {String? template}) {
  final parts = contentId
      .split('/')
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toList();
  final params = <String, String>{'id': contentId, 'contentId': contentId};
  for (var i = 0; i < parts.length; i++) {
    params['id$i'] = parts[i];
  }
  final usesSplitParts =
      template == null || _splitIdPlaceholder.hasMatch(template);
  if (parts.length >= 3 && usesSplitParts) {
    params['service'] = parts[0];
    params['user'] = parts[1];
    params['id'] = parts.sublist(2).join('/');
  } else if (parts.length == 2 && usesSplitParts) {
    params['user'] = parts[0];
    params['id'] = parts[1];
  }
  return params;
}
