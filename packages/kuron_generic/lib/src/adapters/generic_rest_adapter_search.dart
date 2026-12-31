part of 'generic_rest_adapter.dart';

// Search / list helpers: new-schema search, item + pagination parsers,
// query/tag token construction and URL query-parameter utilities.
extension _GenericRestSearch on GenericRestAdapter {
  // ── New schema: api.list / api.detail ─────────────────────────────────────
  //
  // When `rawConfig['api']['list']` is present the adapter uses the declarative
  // field-map approach powered by [GenericContentMapper] instead of the
  // legacy flat-selectors path used by nhentai.
  //
  // New config shape:
  //   api.list.items      — JSONPath to items array   (e.g. "$.result[*]")
  //   api.list.fields     — map of fieldName → fieldDef  (see below)
  //   api.list.pagination — { totalPages: {path:…}, currentPage: {path:…} }
  //   api.detail.fields   — same field-map approach
  //   api.detail.images   — image URL builder config
  //
  // Field definitions (values in the `fields` map):
  //   { "selector": "$.id" }                    — scalar JSONPath extraction
  //   { "selector": "$.tags[*].name", "multi": true }  — list extraction
  //   { "type": "tagObjects", "selector": "$.tags[*]" } — nhentai tag split
  //   { "type": "coverBuilder", … }              — template cover URL

  Future<AdapterSearchResult> _searchNewSchema(
    SearchFilter filter,
    Map<String, dynamic> rawConfig,
    Map<String, dynamic> api,
    Map<String, dynamic> apiList, {
    CancelToken? cancelToken,
  }) async {
    final rawEndpoints = (api['endpoints'] as Map<String, dynamic>?) ?? {};
    final endpoints = <String, String>{
      for (final e in rawEndpoints.entries) e.key: _getEndpointPath(e.value),
    };
    final isEmptyQuery = filter.query.trim().isEmpty && !filter.hasFilters;
    String template;
    final tagExtraParams = <String, String>{};
    if (isEmptyQuery) {
      template = endpoints['allGalleries'] ?? endpoints['search'] ?? '';
    } else if (filter.query.trim().isEmpty && filter.includeTags.isNotEmpty) {
      final firstTag = filter.includeTags.first;
      final isGenre = firstTag.type.toLowerCase().trim() == 'genre';
      final tagEndpoint = isGenre
          ? (endpoints['genreSearch'] ?? endpoints['tagSearch'] ?? '')
          : (endpoints['tagSearch'] ?? endpoints['genreSearch'] ?? '');
      if (tagEndpoint.isNotEmpty) {
        template = tagEndpoint;
        final tagVal = Uri.encodeQueryComponent(firstTag.name.trim());
        tagExtraParams['tag'] = tagVal;
        tagExtraParams['genre'] = tagVal;
        tagExtraParams['tagId'] = tagVal;
      } else {
        template = endpoints['search'] ?? '';
      }
    } else {
      template = endpoints['search'] ?? '';
    }
    if (template.isEmpty) {
      _logger.w('$_sourceId (new schema): no search endpoint configured');
      return const AdapterSearchResult(items: [], hasNextPage: false);
    }

    final rawParams = _extractRawSearchParams(filter.query);
    final sortValue = _resolveSearchSortValue(filter, rawConfig);
    // 0-indexed APIs (iwara `/videos?page=0&limit=24`): `pagination.startPage`
    // of 0 shifts every outgoing `{page}` down by one (page 1 → 0).
    final zeroIndexed =
        ((apiList['pagination'] as Map?)?['startPage'] as num?) == 0;
    final pageParam = filter.page > 0
        ? (zeroIndexed ? filter.page - 1 : filter.page)
        : (zeroIndexed ? 0 : 1);
    String url;

    if (rawParams != null && rawParams.isNotEmpty) {
      final rawMap = _parseRawQueryParams(rawParams);
      // Search endpoints often require a non-empty text query. When raw params
      // have no text query and only carry browse/catalog params (e.g. sort or
      // allGalleries placeholders like {type}/{video_type}), route to
      // allGalleries; keep `search` for structured search filters (e.g.
      // MangaDex includedTags[] / authorOrArtist).
      final allGalleriesTmpl = endpoints['allGalleries'];
      final hasTextQuery = rawMap.keys.any(
        (k) => const {'query', 'q', 'search', 'keyword'}.contains(k),
      );
      final isBrowseOnlyRaw =
          allGalleriesTmpl != null &&
          !hasTextQuery &&
          (_extractPlaceholders(allGalleriesTmpl).any(rawMap.containsKey) ||
              rawMap.keys.every(
                (k) =>
                    const {'sort', 'order', 'type', 'video_type'}.contains(k),
              ));
      final String rawBrowseTmpl = isBrowseOnlyRaw
          ? allGalleriesTmpl
          : template;
      final tagSearchTemplate = endpoints['tagSearch'] ?? '';

      // Check if we have a tagSearch endpoint and any raw params
      if (tagSearchTemplate.isNotEmpty && rawMap.isNotEmpty) {
        final tagValue = _extractTagValueFromRawParams(rawMap);

        if (tagValue != null && tagValue.isNotEmpty) {
          final placeholders = <String, String>{
            'tagId': tagValue,
            'page': pageParam.toString(),
            'sort': sortValue,
            'query': '',
            for (final entry in rawMap.entries)
              if (entry.value.isNotEmpty && entry.value.first.trim().isNotEmpty)
                entry.key: entry.value.first.trim(),
          };
          final consumed = _extractPlaceholders(tagSearchTemplate);
          final baseTaggedUrl = _urlBuilder.resolve(
            tagSearchTemplate,
            placeholders,
          );

          final mergedParams = _parseUrlQueryParams(baseTaggedUrl);
          for (final entry in rawMap.entries) {
            if (consumed.contains(entry.key)) continue;
            mergedParams[entry.key] = entry.value;
          }

          if (sortValue.isNotEmpty &&
              !(mergedParams['sort']?.any((v) => v.trim().isNotEmpty) ??
                  false)) {
            mergedParams['sort'] = [sortValue];
          }

          url = _rebuildUrlWithQueryParams(baseTaggedUrl, mergedParams);
        } else {
          url = _buildRawSearchUrl(
            rawBrowseTmpl,
            rawParams,
            filter,
            pageOverride: pageParam,
          );
        }
      } else {
        url = _buildRawSearchUrl(
          rawBrowseTmpl,
          rawParams,
          filter,
          pageOverride: pageParam,
        );
      }
    } else {
      // `{page}` is 1-indexed in templates; shift for 0-indexed APIs.
      final pageFilter = zeroIndexed
          ? filter.copyWith(page: pageParam)
          : filter;
      url = _urlBuilder.buildSearchUrl(
        template,
        pageFilter,
        sortValue: sortValue,
        extraParams: tagExtraParams,
      );
    }

    // 🔧 SORT FIX: Always override the `sort` query param with the resolved value.
    // Some endpoints (e.g. `allGalleries`) have a hardcoded `sort=X` param in their
    // config and no `{sort}` placeholder, so `buildSearchUrl` cannot inject sort.
    // We force-apply it here so the user's sort selection always takes effect.
    if (sortValue.isNotEmpty) {
      final sortParamName =
          (rawConfig['searchConfig']?['sortParamName'] as String?) ?? 'sort';
      // Only override if the URL already contains this param (i.e., the endpoint
      // supports sorting) or if the resolved sort differs from the template default.
      final templateHasSortParam =
          Uri.tryParse(url)?.queryParameters.containsKey(sortParamName) ??
          false;
      final templateHasSortPlaceholder = template.contains('{$sortParamName}');
      if (templateHasSortParam || templateHasSortPlaceholder) {
        final currentSortInUrl =
            Uri.tryParse(url)?.queryParameters[sortParamName] ?? '';
        if (currentSortInUrl != sortValue) {
          url = _upsertQueryParam(url, sortParamName, sortValue);
          _logger.d(
            '$_sourceId sort override: "$currentSortInUrl" → "$sortValue" (user selected)',
          );
        }
      }
    }
    final paginationCfg =
        (apiList['pagination'] as Map<String, dynamic>?) ?? {};
    // Offset actually requested below. Responses that echo no limit/offset
    // (e.g. Kemono/Coomer list envelopes) fall back to these values when
    // deriving `hasNext`/`totalPages`.
    var requestedOffset = 0;
    var requestedPageSize = paginationCfg['pageSize'] as int? ?? 20;
    if (paginationCfg['offsetMode'] == true) {
      final pageSize = paginationCfg['pageSize'] as int? ?? 20;
      requestedPageSize = pageSize;
      final maxOffset = paginationCfg['maxOffset'] as int?;
      var offset = ((filter.page > 0 ? filter.page : 1) - 1) * pageSize;
      // Guard offset-based sources that enforce strict query window caps.
      if (maxOffset != null && offset > maxOffset) {
        offset = maxOffset;
      }
      requestedOffset = offset;
      url = url.replaceAll('{offset}', offset.toString());
    }
    url = _applyLanguagePlaceholder(
      url,
      rawConfig,
      requestedLanguage: filter.language,
    );
    final defaultParams =
        (api['defaultParams'] as Map?)?.cast<String, dynamic>() ?? const {};
    for (final entry in defaultParams.entries) {
      url = url.replaceAll(
        '{${entry.key}}',
        Uri.encodeComponent(entry.value.toString()),
      );
    }
    final queryRules =
        (api['queryRules'] as Map<String, dynamic>?)?['search']
            as Map<String, dynamic>?;
    url = _applyQueryRules(url, queryRules);

    if (filter.radioGroupSelections.isNotEmpty) {
      final uri = Uri.tryParse(url);
      if (uri != null) {
        final newParams = Map<String, List<String>>.from(
          uri.queryParametersAll,
        );
        for (final entry in filter.radioGroupSelections.entries) {
          if (entry.value.trim().isNotEmpty) {
            newParams[entry.key] = [entry.value.trim()];
          }
        }
        url = _rebuildUrlWithQueryParams(url, newParams);
      }
    }

    _logger.d('$_sourceId REST [new schema] search: $url');

    try {
      await _prepareRequest(rawConfig, referer: _getBaseUrl(rawConfig));
      final response = await _executeRequest<dynamic>(
        () => _dio.get<dynamic>(url, cancelToken: cancelToken),
      );
      final data = response.data is String
          ? jsonDecode(response.data as String)
          : response.data;

      final itemsPath = apiList['items'] as String?;
      if (itemsPath == null) {
        return const AdapterSearchResult(items: [], hasNextPage: false);
      }

      final rawItems = _parser.extractItems(
        data,
        FieldSelector(selector: itemsPath),
      );
      final fieldsConfig = (apiList['fields'] as Map<String, dynamic>?) ?? {};
      final idPrefixFromType = apiList['idPrefixFromType'] == true;
      // AniPorn-scoped rejection: newly mapped items whose id fails the
      // declared contentIdPattern (bare `{video_id}` without slug) are
      // dropped. Generic pattern-validation would empty sources whose
      // patterns require a URL prefix absent from mapped ids (RawDevArt);
      // envelope pagination below stays untouched for every source.
      final declaredPattern = rawConfig['contentIdPattern'] as String?;
      final anipornPattern =
          (_sourceId == 'aniporn' &&
              declaredPattern != null &&
              declaredPattern.isNotEmpty)
          ? RegExp(declaredPattern)
          : null;
      final items = rawItems
          .map((item) {
            final fields = _extractRestFields(
              item,
              fieldsConfig,
              rawConfig: rawConfig,
            );
            if (idPrefixFromType) {
              final rawId = fields['id']?.toString().trim() ?? '';
              if (rawId.isNotEmpty && !rawId.contains('/')) {
                final isImage =
                    item['thumbnail'] is Map && item['file'] == null;
                fields['id'] = '${isImage ? 'image' : 'video'}/$rawId';
              }
            }
            _resolveLanguageTagMap(fields, rawConfig);
            final mapped = GenericContentMapper.toListItem(
              fields,
              sourceId: _sourceId,
            );
            return _applyDefaultLanguageIfMissing(mapped, rawConfig);
          })
          .where((c) => c.id.isNotEmpty)
          .where((c) => anipornPattern == null || anipornPattern.hasMatch(c.id))
          .toList();

      // Pagination
      final paginationCfg =
          (apiList['pagination'] as Map<String, dynamic>?) ?? {};
      bool hasNext = true;
      int? totalPages;
      int? totalItems;

      if (paginationCfg['offsetMode'] == true) {
        final totalStr = _extractRestScalar(data, paginationCfg['total']);
        final limitStr = _extractRestScalar(data, paginationCfg['limit']);
        final offsetStr = _extractRestScalar(data, paginationCfg['offset']);
        final maxOffset = paginationCfg['maxOffset'] as int?;

        final total = int.tryParse(totalStr ?? '');
        // Envelopes without limit/offset echoes (Kemono/Coomer) fall back
        // to the requested values so `hasNext` still resolves.
        final limit = int.tryParse(limitStr ?? '') ?? requestedPageSize;
        final offset = int.tryParse(offsetStr ?? '') ?? requestedOffset;
        totalItems = total;

        if (total != null && limit > 0) {
          hasNext = (offset + limit) < total;
          totalPages = (total / limit).ceil();

          if (maxOffset != null && limit > 0) {
            final maxReachablePages = (maxOffset ~/ limit) + 1;
            if (totalPages > maxReachablePages) {
              totalPages = maxReachablePages;
            }

            // Prevent next-page navigation beyond allowed offset window.
            final nextOffset = offset + limit;
            if (nextOffset > maxOffset) {
              hasNext = false;
            }
          }
        }
      } else {
        final totalPagesStr = _extractRestScalar(
          data,
          paginationCfg['totalPages'],
        );
        final currentPageStr =
            _extractRestScalar(data, paginationCfg['currentPage']) ??
            _extractRestScalar(data, paginationCfg['page']);
        final totalItemsStr =
            _extractRestScalar(data, paginationCfg['total']) ??
            _extractRestScalar(data, paginationCfg['totalItems']) ??
            _extractRestScalar(data, paginationCfg['totalCount']);
        final limitStr =
            _extractRestScalar(data, paginationCfg['limit']) ??
            _extractRestScalar(data, paginationCfg['pageSize']);

        totalItems = int.tryParse(totalItemsStr ?? '');

        // `$.pages` is honored even when the envelope carries no current
        // page (animeidhentai, hentai.tv): fall back to the requested page.
        // 0-indexed echoes are normalized to 1-indexed before comparing.
        int? envelopeCurrent = int.tryParse(currentPageStr ?? '');
        if (envelopeCurrent != null && zeroIndexed) envelopeCurrent += 1;
        final requestedPage = filter.page > 0 ? filter.page : 1;

        totalPages = int.tryParse(totalPagesStr ?? '');
        if (totalPages != null) {
          hasNext = (envelopeCurrent ?? requestedPage) < totalPages;
        } else {
          totalPages = _deriveTotalPagesFromTotal(
            totalStr: totalItemsStr,
            limitStr: limitStr,
          );
          if (totalPages != null && envelopeCurrent != null) {
            hasNext = envelopeCurrent < totalPages;
          } else if (totalPages == null) {
            // Envelopes without a usable total (`/videos.count` on iwara is
            // not a true total): a full page implies another page exists.
            final pageSize = int.tryParse(limitStr ?? '') ?? requestedPageSize;
            hasNext = items.isNotEmpty && items.length >= pageSize;
          }
        }
      }

      return AdapterSearchResult(
        items: items,
        hasNextPage: hasNext,
        totalPages: totalPages,
        totalItems: totalItems,
      );
    } catch (e) {
      if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
      _logger.e('$_sourceId REST new schema search failed', error: e);
      return const AdapterSearchResult(items: [], hasNextPage: false);
    }
  }

  // ── Private parsers ────────────────────────────────────────────────────────

  List<Content> _parseItemList(
    dynamic data,
    Map<String, dynamic> selectors,
    Map<String, dynamic> rawConfig,
  ) {
    final itemsSelector =
        _selectorOrNull(selectors, 'items') ??
        _selectorOrNull(selectors, 'results');
    if (itemsSelector == null) return const [];

    final items = _parser.extractItems(data, itemsSelector);
    return items
        .map((item) => _parseItem(item, selectors, rawConfig))
        .map((item) => _applyDefaultLanguageIfMissing(item, rawConfig))
        .toList();
  }

  Content _parseItem(
    Map<String, dynamic> item,
    Map<String, dynamic> selectors,
    Map<String, dynamic> rawConfig,
  ) {
    final id = _extract(item, selectors, 'id') ?? '';
    final title =
        _extract(item, selectors, 'listTitle') ??
        _extract(item, selectors, 'title') ??
        extractNhentaiV2ListTitle(item, sourceId: _sourceId);
    final mediaId = _extract(item, selectors, 'mediaId');

    // Build cover URL: prefer config-driven relative asset path, then legacy fields.
    final coverUrl =
        _extractResolvedAsset(
          item,
          selectors,
          key: 'listThumbnailPath',
          rawConfig: rawConfig,
          hostKey: 'thumbnail',
        ) ??
        _extractResolvedAsset(
          item,
          selectors,
          key: 'listCoverPath',
          rawConfig: rawConfig,
          hostKey: 'thumbnail',
        ) ??
        resolveNhentaiV2CoverUrl(item, sourceId: _sourceId) ??
        _extract(item, selectors, 'thumbnail') ??
        _extract(item, selectors, 'coverUrl') ??
        _buildCoverUrl(item, selectors, mediaId) ??
        '';

    final tagsRaw = _parser.extractList(
      item,
      _selectorOrDefault(
        selectors,
        'tags',
        const FieldSelector(selector: r'$.tags[*].name'),
      ),
    );
    final tags = _stringsToTags(tagsRaw, 'tag');

    final artistsRaw = _parser.extractList(
      item,
      _selectorOrDefault(
        selectors,
        'artists',
        const FieldSelector(selector: r'$.artists[*].name'),
      ),
    );

    final charactersRaw = _parser.extractList(
      item,
      _selectorOrDefault(
        selectors,
        'characters',
        const FieldSelector(selector: r'$.characters[*].name'),
      ),
    );

    final tagIdsRaw = _selectorOrNull(selectors, 'tagIds') != null
        ? _parser.extractList(item, _selectorOrNull(selectors, 'tagIds')!)
        : const <String>[];
    final tagIdTokens = tagIdsRaw
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toList(growable: false);
    final blacklistCharacterTokens = tagIdTokens.isEmpty
        ? charactersRaw
        : <String>{...charactersRaw, ...tagIdTokens}.toList(growable: false);

    return Content(
      id: id,
      sourceId: _sourceId,
      title: title,
      coverUrl: coverUrl,
      tags: tags,
      artists: artistsRaw,
      characters: blacklistCharacterTokens,
      parodies: const [],
      groups: const [],
      language: _extractLanguage(item, selectors, rawConfig: rawConfig),
      pageCount:
          int.tryParse(_extract(item, selectors, 'pageCount') ?? '') ?? 0,
      imageUrls: const [],
      uploadDate: _parseDate(_extract(item, selectors, 'uploadDate')),
      mediaId: mediaId,
    );
  }

  bool _parseHasNextPage(dynamic data, Map<String, dynamic> selectors) {
    final totalPagesStr = _extract(data, selectors, 'totalPages');
    final currentPageStr =
        _extract(data, selectors, 'currentPage') ??
        _extract(data, selectors, 'page');
    if (totalPagesStr != null && currentPageStr != null) {
      final total = int.tryParse(totalPagesStr);
      final current = int.tryParse(currentPageStr);
      if (total != null && current != null) return current < total;
    }

    final derivedTotalPages = _deriveTotalPagesFromTotal(
      totalStr:
          _extract(data, selectors, 'totalItems') ??
          _extract(data, selectors, 'totalCount') ??
          _extract(data, selectors, 'total'),
      limitStr:
          _extract(data, selectors, 'pageSize') ??
          _extract(data, selectors, 'limit'),
    );
    if (derivedTotalPages != null && currentPageStr != null) {
      final current = int.tryParse(currentPageStr);
      if (current != null) {
        return current < derivedTotalPages;
      }
    }

    // If no pagination info, assume more pages unless empty result.
    return true;
  }

  int? _parseTotalPages(dynamic data, Map<String, dynamic> selectors) {
    final totalPagesStr = _extract(data, selectors, 'totalPages');
    if (totalPagesStr != null) {
      return int.tryParse(totalPagesStr);
    }
    return _deriveTotalPagesFromTotal(
      totalStr:
          _extract(data, selectors, 'totalItems') ??
          _extract(data, selectors, 'totalCount') ??
          _extract(data, selectors, 'total'),
      limitStr:
          _extract(data, selectors, 'pageSize') ??
          _extract(data, selectors, 'limit'),
    );
  }

  int? _parseTotalItems(dynamic data, Map<String, dynamic> selectors) {
    final totalItemsStr =
        _extract(data, selectors, 'totalItems') ??
        _extract(data, selectors, 'totalCount') ??
        _extract(data, selectors, 'total');
    if (totalItemsStr != null) {
      return int.tryParse(totalItemsStr);
    }
    return null;
  }

  int? _deriveTotalPagesFromTotal({
    required String? totalStr,
    required String? limitStr,
  }) {
    final total = int.tryParse(totalStr ?? '');
    final limit = int.tryParse(limitStr ?? '');
    if (total == null || limit == null || limit <= 0) {
      return null;
    }
    return (total / limit).ceil();
  }

  String _upsertQueryParam(String url, String key, String value) {
    final stripped = _removeQueryParam(url, key);
    final separator = stripped.contains('?') ? '&' : '?';
    return '$stripped$separator'
        '${Uri.encodeQueryComponent(key)}=${Uri.encodeQueryComponent(value)}';
  }

  String _removeLanguagePlaceholderParam(String url) {
    return url
        .replaceAll(RegExp(r'([?&])[^=&]*=\{language\}(?=&|$)'), '')
        .replaceAll('?&', '?')
        .replaceAll(RegExp(r'[?&]$'), '');
  }

  String _resolveSearchSortValue(
    SearchFilter filter,
    Map<String, dynamic> rawConfig,
  ) {
    final searchConfig =
        (rawConfig['searchConfig'] as Map<String, dynamic>?) ?? const {};
    final searchForm =
        resolveSearchFormConfig(rawConfig) ?? const <String, dynamic>{};

    final sortingConfig =
        (searchConfig['sortingConfig'] as Map<String, dynamic>?) ?? const {};

    var options =
        (sortingConfig['options'] as List<dynamic>?) ?? const <dynamic>[];

    if (options.isEmpty) {
      final params = searchForm['params'] as Map<String, dynamic>? ?? const {};
      final sortParam = params['sort'] as Map<String, dynamic>? ?? const {};
      options = (sortParam['options'] as List<dynamic>?) ?? const <dynamic>[];
    }

    final candidates = <String>{
      filter.sort.name,
      filter.sort.apiValue,
      _toKebabCase(filter.sort.name),
    }..removeWhere((value) => value.trim().isEmpty);

    for (final option in options) {
      if (option is! Map<String, dynamic>) continue;

      final value = option['value']?.toString().trim() ?? '';
      final apiValue = option['apiValue']?.toString().trim() ?? '';
      final name = option['name']?.toString().trim() ?? '';
      // Newer published configs (e.g. mangafire v1.1.5) declare an explicit
      // `sortOption` key mapping the option to the app's SortOption enum
      // instead of relying on a name/value string match.
      final sortOptionKey = option['sortOption']?.toString().trim() ?? '';

      if (candidates.contains(value) ||
          candidates.contains(apiValue) ||
          candidates.contains(name) ||
          candidates.contains(name.toLowerCase()) ||
          (sortOptionKey.isNotEmpty && candidates.contains(sortOptionKey))) {
        return value;
      }
    }

    if (_isNhentaiV2Search(rawConfig)) {
      switch (filter.sort) {
        case SortOption.newest:
          return 'date';
        case SortOption.popular:
        case SortOption.popularToday:
        case SortOption.popularWeek:
        case SortOption.popularMonth:
        case SortOption.rating:
          return filter.sort.apiValue;
      }
    }

    return '';
  }

  // Resolve [fields]`tagIds` → `language` via config `languageTagMap`.
  // Called after [_extractRestFields] for the new schema path.
  void _resolveLanguageTagMap(
    Map<String, dynamic> fields,
    Map<String, dynamic> rawConfig,
  ) {
    final rawIds = fields['tagIds'];
    if (rawIds == null) return;
    final tagMap = (rawConfig['languageTagMap'] as Map<String, dynamic>?) ?? {};
    if (tagMap.isEmpty) return;

    final ids = rawIds is List
        ? rawIds.map((e) => e.toString().trim()).where((s) => s.isNotEmpty)
        : [rawIds.toString().trim()];
    for (final id in ids) {
      final lang = tagMap[id]?.toString().trim();
      if (lang != null && lang.isNotEmpty && lang != 'translated') {
        fields['language'] = lang;
        return;
      }
    }
  }

  bool _isNhentaiV2Search(Map<String, dynamic> rawConfig) {
    final api = rawConfig['api'] as Map<String, dynamic>?;
    final apiBase = api?['apiBase']?.toString() ?? '';
    final endpoints = (api?['endpoints'] as Map<String, dynamic>?) ?? const {};
    final searchEndpoint = endpoints['search']?.toString() ?? '';

    return _sourceId == 'nhentai' &&
        (apiBase.contains('/api/v2') || searchEndpoint.contains('/api/v2/'));
  }

  String _toKebabCase(String value) {
    return value
        .replaceAllMapped(
          RegExp(r'([a-z0-9])([A-Z])'),
          (match) => '${match.group(1)}-${match.group(2)}',
        )
        .toLowerCase();
  }

  String _removeQueryParam(String url, String paramName) {
    final escaped = RegExp.escape(paramName);
    return url
        .replaceAll(RegExp('([?&])$escaped=[^&]*(?=&|\$)'), '')
        .replaceAll('?&', '?')
        .replaceAll(RegExp(r'[?&]$'), '');
  }

  String? _extractRawSearchParams(String query) {
    if (!query.startsWith('raw:')) return null;
    return query.substring(4);
  }

  String? _extractTagValueFromRawParams(Map<String, List<String>> rawMap) {
    const candidates = <String>[
      'tag_id',
      'tagId',
      'genreIds',
      'genre_ids',
      'genreId',
      'genre_id',
      'genre',
      'category',
      'tag',
    ];

    for (final paramName in candidates) {
      final values = rawMap[paramName] ?? const <String>[];
      for (final value in values) {
        final trimmed = value.trim();
        if (trimmed.isNotEmpty) {
          return trimmed;
        }
      }
    }

    return null;
  }

  String _buildRawSearchUrl(
    String template,
    String rawParams,
    SearchFilter filter, {
    int? pageOverride,
  }) {
    final page = pageOverride ?? (filter.page > 0 ? filter.page : 1);
    final rawMap = _parseRawQueryParams(rawParams);
    final placeholderParams = <String, String>{
      'query': '',
      'page': page.toString(),
      'sort': '',
    };

    for (final entry in rawMap.entries) {
      final firstValue = entry.value.isEmpty ? '' : entry.value.first.trim();
      if (firstValue.isEmpty) continue;
      placeholderParams[entry.key] = firstValue;
    }

    final baseUrl = _urlBuilder.resolve(template, placeholderParams);

    if (rawParams.trim().isEmpty) {
      return baseUrl;
    }

    final templateParams = _parseUrlQueryParams(baseUrl);
    final consumedPlaceholderKeys = _extractPlaceholders(template)
        .where(rawMap.containsKey)
        .toSet();

    final merged = <String, List<String>>{};

    for (final entry in templateParams.entries) {
      final hasAnyValue = entry.value.any(
        (v) => v.trim().isNotEmpty || v == '{offset}',
      );
      if (hasAnyValue || rawMap.containsKey(entry.key)) {
        merged[entry.key] = entry.value;
      }
    }

    for (final entry in rawMap.entries) {
      if (consumedPlaceholderKeys.contains(entry.key)) continue;
      merged[entry.key] = entry.value;
    }

    return _rebuildUrlWithQueryParams(baseUrl, merged);
  }

  Set<String> _extractPlaceholders(String template) {
    return RegExp(r'\{([A-Za-z0-9_\[\].-]+)\}')
        .allMatches(template)
        .map((match) => match.group(1))
        .whereType<String>()
        .toSet();
  }

  Map<String, List<String>> _parseUrlQueryParams(String url) {
    final qIdx = url.indexOf('?');
    if (qIdx < 0 || qIdx + 1 >= url.length) {
      return {};
    }
    return _parseRawQueryParams(url.substring(qIdx + 1));
  }

  Map<String, List<String>> _parseRawQueryParams(String raw) {
    final result = <String, List<String>>{};
    for (final pair in raw.split('&')) {
      if (pair.isEmpty) continue;
      final idx = pair.indexOf('=');
      if (idx < 0) continue;
      final key = Uri.decodeQueryComponent(pair.substring(0, idx));
      final value = Uri.decodeQueryComponent(pair.substring(idx + 1));
      result.putIfAbsent(key, () => <String>[]).add(value);
    }
    return result;
  }

  String _rebuildUrlWithQueryParams(
    String baseUrl,
    Map<String, List<String>> p,
  ) {
    final qIdx = baseUrl.indexOf('?');
    final path = qIdx >= 0 ? baseUrl.substring(0, qIdx) : baseUrl;
    if (p.isEmpty) return path;

    final pairs = <String>[];
    for (final entry in p.entries) {
      if (entry.key == 'rawParam') {
        for (final value in entry.value) {
          pairs.add(value);
        }
        continue;
      }
      if (entry.value.isEmpty) {
        pairs.add('${entry.key}=');
        continue;
      }
      for (final value in entry.value) {
        final encodedValue = (value.startsWith('{') && value.endsWith('}'))
            ? value
            : Uri.encodeQueryComponent(value);
        pairs.add('${entry.key}=$encodedValue');
      }
    }

    return '$path?${pairs.join('&')}';
  }

  String _applyQueryRules(String url, Map<String, dynamic>? rules) {
    if (rules == null) return url;

    var normalized = url;

    final enforceMulti =
        rules['enforceMultiValueParams'] as Map<String, dynamic>?;
    if (enforceMulti != null) {
      for (final entry in enforceMulti.entries) {
        final values = _toStringList(entry.value);
        if (values.isEmpty) continue;
        normalized = _replaceMultiValueParam(
          normalized,
          paramName: entry.key,
          values: values,
        );
      }
    }

    final ensureSingle = rules['ensureParams'] as Map<String, dynamic>?;
    if (ensureSingle != null) {
      for (final entry in ensureSingle.entries) {
        final value = entry.value?.toString().trim() ?? '';
        if (value.isEmpty) continue;
        normalized = _ensureQueryParam(normalized, entry.key, value);
      }
    }

    final ensureMultiIfMissing =
        rules['ensureMultiValueParamsIfMissing'] as Map<String, dynamic>?;
    if (ensureMultiIfMissing != null) {
      for (final entry in ensureMultiIfMissing.entries) {
        final values = _toStringList(entry.value);
        if (values.isEmpty) continue;
        normalized = _ensureMultiValueParamIfMissing(
          normalized,
          paramName: entry.key,
          values: values,
        );
      }
    }

    return normalized;
  }

  List<String> _toStringList(dynamic raw) {
    if (raw is! List) return const [];
    return raw
        .map((e) => e.toString().trim())
        .where((e) => e.isNotEmpty)
        .toList();
  }

  String _replaceMultiValueParam(
    String url, {
    required String paramName,
    required List<String> values,
  }) {
    var normalized = _removeQueryParam(url, paramName);
    for (final value in values) {
      normalized = normalized.contains('?')
          ? '$normalized&$paramName=$value'
          : '$normalized?$paramName=$value';
    }
    return normalized;
  }

  String _ensureQueryParam(String url, String paramName, String value) {
    if (url.contains('$paramName=')) return url;
    return url.contains('?')
        ? '$url&$paramName=$value'
        : '$url?$paramName=$value';
  }

  String _ensureMultiValueParamIfMissing(
    String url, {
    required String paramName,
    required List<String> values,
  }) {
    if (url.contains('$paramName=')) return url;
    var normalized = url;
    for (final value in values) {
      normalized = normalized.contains('?')
          ? '$normalized&$paramName=$value'
          : '$normalized?$paramName=$value';
    }
    return normalized;
  }
}
