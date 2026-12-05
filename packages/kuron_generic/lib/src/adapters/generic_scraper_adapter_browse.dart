part of 'generic_scraper_adapter.dart';

/// Browse/search surface: list pages, search, pagination, POST/nonce forms, redirect fallback.
extension _GenericScraperBrowse on GenericScraperAdapter {
  // ── search ─────────────────────────────────────────────────────────────────

  Future<AdapterSearchResult> _searchImpl(
    SearchFilter filter,
    Map<String, dynamic> rawConfig, {
    CancelToken? cancelToken,
  }) async {
    final scraper = rawConfig['scraper'] as Map<String, dynamic>?;
    if (scraper == null) {
      return const AdapterSearchResult(items: [], hasNextPage: false);
    }
    final urlPatternsCfg =
        (scraper['urlPatterns'] as Map?)?.cast<String, dynamic>() ?? {};

    // ── Raw-param mode (from DynamicFormSearchUI) ──────────────────────────
    // Must run BEFORE prefix routing: a raw query value can itself look like
    // a prefix (e.g. "raw:f_search=parody:azur lane"), and the prefix branch
    // would strip it and route to a pattern like "parodySearch" that the
    // source may not have configured. raw: always means the form supplied the
    // query params directly.
    if (filter.query.startsWith('raw:')) {
      return _searchRaw(
        rawParams: filter.query.substring(4),
        page: filter.page,
        rawConfig: rawConfig,
        scraper: scraper,
        urlPatternsCfg: urlPatternsCfg,
        cancelToken: cancelToken,
      );
    }

    // ── Prefix-based routing (genre:/tag:/author:/artist:/publisher:) ────
    // Map each prefix → {searchPattern, searchPagePattern}
    const prefixMapping = {
      'genre:': ('genreSearch', 'genreSearchPage'),
      'tag:': ('tagSearch', 'tagSearchPage'),
      'author:': ('authorSearch', 'authorSearchPage'),
      'artist:': ('artistSearch', 'artistSearchPage'),
      'publisher:': ('publisherSearch', 'publisherSearchPage'),
      'parody:': ('parodySearch', 'parodySearchPage'),
      'language:': ('languageSearch', 'languageSearchPage'),
      'scanlator:': ('scanlatorSearch', 'scanlatorSearchPage'),
      'release:': ('releaseSearch', 'releaseSearchPage'),
    };

    // Sources with a searchForm send their query as a raw form value, so a
    // value that looks like a prefix (e.g. "parody:azur lane" inside
    // "f_search=...") is search TEXT, not a routing prefix. Only apply
    // prefix routing when the source has no searchForm.
    final usesSearchForm = resolveSearchFormConfig(rawConfig) != null;

    var prefixPatternKey = <String>{};
    if (!usesSearchForm) {
      for (final entry in prefixMapping.entries) {
        if (filter.query.startsWith(entry.key)) {
          final tagValue = filter.query.substring(entry.key.length);
          if (tagValue.isNotEmpty) {
            filter = filter.copyWith(query: tagValue);
            prefixPatternKey = <String>{entry.value.$1, entry.value.$2};
          }
          break;
        }
      }
    }

    // 1) Prefix pattern (genreSearch / tagSearch / authorSearch / …)
    // 2) Type-aware tag filter: type='tag' → tagSearch when the source has a
    //    separate tag taxonomy (e.g. WP /tag/ vs /category/); else genreSearch.
    // 3) Non-empty text   → search / searchPage
    // 4) Empty query      → category-routed browse (if configured)
    // 5) Empty query      → home/homePage fallback
    final String patternKey;
    if (prefixPatternKey.isNotEmpty) {
      patternKey =
          filter.page > 1 && urlPatternsCfg.containsKey(prefixPatternKey.last)
          ? prefixPatternKey.last
          : prefixPatternKey.first;
    } else if (filter.includeTags.isNotEmpty &&
        urlPatternsCfg.containsKey('genreSearch')) {
      const wantsPlainTag = 'tag';
      final firstType = filter.includeTags.first.type.toLowerCase().trim();
      final useTagPattern =
          firstType == wantsPlainTag && urlPatternsCfg.containsKey('tagSearch');
      final useAuthorPattern =
          firstType == 'author' && urlPatternsCfg.containsKey('authorSearch');
      final useArtistPattern =
          firstType == 'artist' && urlPatternsCfg.containsKey('artistSearch');
      final baseKey = useTagPattern
          ? 'tagSearch'
          : useAuthorPattern
          ? 'authorSearch'
          : useArtistPattern
          ? 'artistSearch'
          : 'genreSearch';
      final pageKey = '${baseKey}Page';
      patternKey = filter.page > 1 && urlPatternsCfg.containsKey(pageKey)
          ? pageKey
          : baseKey;
    } else if (filter.query.trim().isNotEmpty) {
      patternKey = filter.page > 1 && urlPatternsCfg.containsKey('searchPage')
          ? 'searchPage'
          : 'search';
    } else {
      patternKey = _searchRouting.resolveBrowsePatternKey(
        filter: filter,
        scraper: scraper,
        urlPatternsCfg: urlPatternsCfg,
      );
    }

    if (!urlPatternsCfg.containsKey(patternKey)) {
      _logger.w('$_sourceId: URL pattern "$patternKey" not configured');
      return const AdapterSearchResult(items: [], hasNextPage: false);
    }

    final paginationCacheKey = _buildPaginationCacheKey(
      scope: _paginationScopeForPatternKey(patternKey),
      filter: filter,
    );

    final (url, listConfig) = _resolvePattern(
      scraper,
      patternKey,
      filter: filter,
    );
    if (url.isEmpty) {
      _logger.w('$_sourceId: empty URL for pattern "$patternKey"');
      return const AdapterSearchResult(items: [], hasNextPage: false);
    }
    if (listConfig == null) {
      _logger.w(
        '$_sourceId: no "list" block configured in pattern "$patternKey"',
      );
      return const AdapterSearchResult(items: [], hasNextPage: false);
    }

    // POST-only search endpoints (FoOlSlide `/search/`, Rawkuma
    // `?action=advanced_search`, …): a GET renders an empty form, so the
    // pattern has to be fetched as a form POST.
    final postForm = _resolvePatternPostForm(
      scraper,
      patternKey,
      filter: filter,
    );
    if (postForm != null) {
      return _executePostFormSearch(
        scraper: scraper,
        patternKey: patternKey,
        rawConfig: rawConfig,
        url: url,
        listConfig: listConfig,
        page: filter.page,
        paginationCacheKey: paginationCacheKey,
        postForm: postForm,
        cancelToken: cancelToken,
      );
    }

    // Nonce-bootstrapped POST search (Rawkuma `?action=advanced_search`):
    var pagedUrl = _resolveListRequestUrlFromCursorCache(
      page: filter.page,
      cacheKey: paginationCacheKey,
    );

    pagedUrl =
        await _tryPrimeCursorPagination(
          requestUrl: pagedUrl,
          page: filter.page,
          patternKey: patternKey,
          listConfig: listConfig,
          rawConfig: rawConfig,
          paginationCacheKey: paginationCacheKey,
          initialUrl: url,
          cancelToken: cancelToken,
        ) ??
        pagedUrl;

    pagedUrl ??= _searchRouting.ensurePageQueryForStandardSearch(
      resolvedUrl: url,
      patternKey: patternKey,
      filter: filter,
      rawConfig: rawConfig,
      urlPatternsCfg: urlPatternsCfg,
    );

    _logger.d('$_sourceId scraper [$patternKey]: $pagedUrl');
    return _fetchListPage(
      pagedUrl,
      rawConfig,
      listConfig,
      currentPage: filter.page,
      paginationCacheKey: paginationCacheKey,
      defaultLanguage: rawConfig['defaultLanguage'] as String?,
      cancelToken: cancelToken,
    );
  }

  /// Shared POST search execution: nonce bootstrap + form POST + one rotation
  /// retry. Used by [search] and [_searchRaw] so form-driven (`raw:`) queries
  /// reach POST-only endpoints (Rawkuma `?action=advanced_search`, FoOlSlide
  /// `/search/`, …) instead of falling back to a GET that renders an empty
  /// form.
  Future<AdapterSearchResult> _executePostFormSearch({
    required Map<String, dynamic> scraper,
    required String patternKey,
    required Map<String, dynamic> rawConfig,
    required String url,
    required Map<String, dynamic> listConfig,
    required int page,
    required String paginationCacheKey,
    required Map<String, String> postForm,
    CancelToken? cancelToken,
  }) async {
    // Nonce-bootstrapped POST search (Rawkuma `?action=advanced_search`):
    // the form carries a `{nonce}` placeholder that is filled from a
    // config-declared bootstrap GET (`nonce.url` + `nonce.pattern`).
    // [nonceTemplate] keeps the unresolved form so the rotation retry below
    // can substitute a refreshed value (the substituted form no longer
    // contains the placeholder after the first substitution).
    Map<String, String>? nonceTemplate;
    var usedCachedNonce = false;
    if (postForm.values.any((v) => v.contains('{nonce}'))) {
      final nonce = await _fetchSearchNonce(
        scraper,
        patternKey,
        rawConfig,
        cancelToken: cancelToken,
      );
      if (nonce == null) {
        _logger.w(
          '$_sourceId: search nonce bootstrap failed for "$patternKey"; '
          'aborting POST search instead of sending a nonce-less form',
        );
        return const AdapterSearchResult(items: [], hasNextPage: false);
      }
      nonceTemplate = postForm;
      usedCachedNonce = !nonce.fresh;
      final nonceValue = nonce.value;
      postForm = <String, String>{
        for (final entry in postForm.entries)
          entry.key: entry.value.replaceAll('{nonce}', nonceValue),
      };
    }

    // Cursor priming + page-query injection are GET-only concerns; a POST
    // pattern pages through its form body instead.
    final pagedUrl = url;

    _logger.d('$_sourceId scraper [$patternKey]: $pagedUrl [POST $postForm]');
    var result = await _fetchListPage(
      pagedUrl,
      rawConfig,
      listConfig,
      currentPage: page,
      paginationCacheKey: paginationCacheKey,
      defaultLanguage: rawConfig['defaultLanguage'] as String?,
      postForm: postForm,
      cancelToken: cancelToken,
    );

    // A server-side nonce rotation after our cache TTL (or a cold cache that
    // coincided with rotation) yields an empty page. Refresh once and retry
    // before reporting zero results — but only when the first attempt ran on
    // a cached nonce, so a genuinely empty query still returns fast.
    if (result.items.isEmpty && nonceTemplate != null && usedCachedNonce) {
      final nonce = await _fetchSearchNonce(
        scraper,
        patternKey,
        rawConfig,
        forceRefresh: true,
        cancelToken: cancelToken,
      );
      if (nonce != null) {
        final nonceValue = nonce.value;
        final retryForm = <String, String>{
          for (final entry in nonceTemplate.entries)
            entry.key: entry.value.replaceAll('{nonce}', nonceValue),
        };
        _logger.i(
          '$_sourceId scraper [$patternKey]: retrying POST search '
          'with a refreshed nonce',
        );
        result = await _fetchListPage(
          pagedUrl,
          rawConfig,
          listConfig,
          currentPage: page,
          paginationCacheKey: paginationCacheKey,
          defaultLanguage: rawConfig['defaultLanguage'] as String?,
          postForm: retryForm,
          cancelToken: cancelToken,
        );
      }
    }
    return result;
  }

  /// Bootstrap value for a `{nonce}` placeholder in a POST search form.
  ///
  /// A urlPattern may declare:
  /// ```json
  /// "nonce": {
  ///   "url": "/wp-admin/admin-ajax.php?type=search_form&action=get_nonce",
  ///   "pattern": "name='search_nonce' value='([^']+)'"
  /// }
  /// ```
  /// The bootstrap URL is GET-fetched (relative URLs resolve against the
  /// source base URL), the first regex group is the nonce, and the value is
  /// cached in memory for [_searchNonceTtl]. Returns the value plus whether
  /// it was freshly fetched (`false` = served from cache). Returns null when
  /// the pattern declares no `nonce` block or the bootstrap fetch/extract
  /// fails.
  Future<({String value, bool fresh})?> _fetchSearchNonce(
    Map<String, dynamic> scraper,
    String patternKey,
    Map<String, dynamic> rawConfig, {
    bool forceRefresh = false,
    CancelToken? cancelToken,
  }) async {
    final urlPatternsCfg =
        (scraper['urlPatterns'] as Map?)?.cast<String, dynamic>() ?? {};
    final patternValue = urlPatternsCfg[patternKey];
    if (patternValue is! Map<String, dynamic>) return null;
    final nonceCfg = (patternValue['nonce'] as Map?)?.cast<String, dynamic>();
    if (nonceCfg == null) return null;
    final template = (nonceCfg['url'] as String?)?.trim() ?? '';
    if (template.isEmpty) {
      _logger.w('$_sourceId: nonce block in "$patternKey" has no url');
      return null;
    }

    final bootstrapUrl = _urlBuilder.resolve(template, const {});
    if (!forceRefresh) {
      final cached = _nonceCache[bootstrapUrl];
      if (cached != null &&
          DateTime.now().difference(cached.fetchedAt) <
              GenericScraperAdapter._searchNonceTtl) {
        return (value: cached.value, fresh: false);
      }
    }

    String? extracted;
    try {
      final response = await _getWithRedirectFallback(
        bootstrapUrl,
        rawConfig: rawConfig,
        cancelToken: cancelToken,
      );
      final body = response.data ?? '';
      final patternSrc = (nonceCfg['pattern'] as String?)?.trim();
      final regex = RegExp(
        patternSrc == null || patternSrc.isEmpty
            ? GenericScraperAdapter._defaultSearchNoncePattern
            : patternSrc,
      );
      extracted = regex.firstMatch(body)?.group(1)?.trim();
    } catch (e) {
      if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
      _logger.w(
        '$_sourceId: search nonce bootstrap GET failed: $bootstrapUrl',
        error: e,
      );
      return null;
    }
    if (extracted == null || extracted.isEmpty) {
      _logger.w('$_sourceId: search nonce not found in $bootstrapUrl');
      return null;
    }
    _nonceCache[bootstrapUrl] = _SearchNonceEntry(
      value: extracted,
      fetchedAt: DateTime.now(),
    );
    return (value: extracted, fresh: true);
  }

  /// Form body for a `"method": "post"` search/searchPage urlPattern, or null
  /// when the pattern uses the default GET. Placeholders `{query}`, `{tag}`
  /// and `{page}` are substituted the same way as in URL templates, but the
  /// values stay unencoded — Dio encodes the form body. A `{nonce}`
  /// placeholder is left intact for [_fetchSearchNonce] to fill in.
  Map<String, String>? _resolvePatternPostForm(
    Map<String, dynamic> scraper,
    String patternKey, {
    required SearchFilter filter,
  }) {
    final urlPatternsCfg =
        (scraper['urlPatterns'] as Map?)?.cast<String, dynamic>() ?? {};
    final patternValue = urlPatternsCfg[patternKey];
    if (patternValue is! Map<String, dynamic>) return null;
    if ((patternValue['method'] as String?)?.toLowerCase() != 'post') {
      return null;
    }
    final form = (patternValue['form'] as Map?)?.cast<String, dynamic>();
    if (form == null || form.isEmpty) return null;

    final rawQuery = filter.query == '{query}' ? '' : filter.query;
    final rawTagValue = filter.includeTags.isNotEmpty
        ? filter.includeTags.first.name
        : rawQuery;
    final tagValue = _transformTagValue(patternValue, rawTagValue);
    return {
      for (final entry in form.entries)
        entry.key: entry.value
            .toString()
            .replaceAll('{query}', rawQuery)
            .replaceAll('{tag}', tagValue)
            .replaceAll('{page}', filter.page.toString()),
    };
  }

  /// True when [patternValue] declares a POST form body (`"method": "post"`
  /// plus a non-empty `form` map) instead of a GET URL template.
  bool _isPostListPattern(dynamic patternValue) {
    if (patternValue is! Map<String, dynamic>) return false;
    if ((patternValue['method'] as String?)?.toLowerCase() != 'post') {
      return false;
    }
    final form = patternValue['form'] as Map?;
    return form != null && form.isNotEmpty;
  }

  /// `raw:` search against a POST-only urlPattern: builds a synthetic filter
  /// from the raw form params (text value → `query`, tag-typed routing field
  /// → `includeTags`) and delegates to [_executePostFormSearch], reusing the
  /// same nonce bootstrap + rotation retry as [search].
  Future<AdapterSearchResult> _searchRawPost({
    required Map<String, List<String>> rawMap,
    required int page,
    required Map<String, dynamic> rawConfig,
    required Map<String, dynamic> scraper,
    required String patternKey,
    required Map<String, dynamic> formParamsCfg,
    required String queryParamName,
    required String? rawQueryValue,
    required String? rawTagValue,
    CancelToken? cancelToken,
  }) async {
    final routingBaseKey = _paginationScopeForPatternKey(patternKey);
    final pathTagValue =
        _pathTagValueForPatternKey(
          rawMap: rawMap,
          formParamsCfg: formParamsCfg,
          patternKey: routingBaseKey,
        ) ??
        rawTagValue;
    final syntheticFilter = SearchFilter(
      query: rawQueryValue ?? '',
      page: page,
      includeTags: pathTagValue == null
          ? const []
          : [FilterItem(id: 0, name: pathTagValue, type: 'tag')],
    );
    final (postUrl, postListConfig) = _resolvePattern(
      scraper,
      patternKey,
      filter: syntheticFilter,
    );
    if (postUrl.isEmpty || postListConfig == null) {
      _logger.w(
        '$_sourceId: raw search — no URL/list config in POST pattern '
        '"$patternKey"',
      );
      return const AdapterSearchResult(items: [], hasNextPage: false);
    }
    final postForm = _resolvePatternPostForm(
      scraper,
      patternKey,
      filter: syntheticFilter,
    );
    if (postForm == null) {
      _logger.w(
        '$_sourceId: raw search — no form body in POST pattern '
        '"$patternKey"',
      );
      return const AdapterSearchResult(items: [], hasNextPage: false);
    }
    return _executePostFormSearch(
      scraper: scraper,
      patternKey: patternKey,
      rawConfig: rawConfig,
      url: postUrl,
      listConfig: postListConfig,
      page: page,
      cancelToken: cancelToken,
      paginationCacheKey: _buildRawPaginationCacheKey(
        scope: routingBaseKey,
        rawMap: rawMap,
      ),
      postForm: postForm,
    );
  }

  // Handle `raw:` query format produced by [DynamicFormSearchUI].
  ///
  // Parses the raw query-param string and builds the final URL by taking the
  // base path of the appropriate URL pattern (strip any `?…` template vars)
  // and appending all raw params + the page param.
  Future<AdapterSearchResult> _searchRaw({
    required String rawParams,
    required int page,
    required Map<String, dynamic> rawConfig,
    required Map<String, dynamic> scraper,
    required Map<String, dynamic> urlPatternsCfg,
    CancelToken? cancelToken,
  }) async {
    // Parse raw params (e.g. "s=manga&status=ongoing")
    final rawMap = <String, List<String>>{};
    for (final pair in rawParams.split('&')) {
      if (pair.isEmpty) continue;
      final idx = pair.indexOf('=');
      if (idx < 0) continue;
      final key = _searchRouting.safeDecodeComponent(pair.substring(0, idx));
      final value = _searchRouting.safeDecodeComponent(pair.substring(idx + 1));
      rawMap.putIfAbsent(key, () => <String>[]).add(value);
    }

    String? firstRawValue(String key) {
      final values = rawMap[key];
      if (values == null || values.isEmpty) return null;
      final value = values.first.trim();
      return value.isEmpty ? null : value;
    }

    // Determine which URL pattern to use from searchForm config.
    final searchFormCfg = resolveSearchFormConfig(rawConfig);

    // Check if raw params override the pattern key explicitly
    final overridePatternKey = firstRawValue('patternKey');
    if (overridePatternKey != null) {
      rawMap.remove('patternKey');
    }

    final formParamsCfg =
        (searchFormCfg?['params'] as Map?)?.cast<String, dynamic>() ?? {};

    final basePatternKey =
        overridePatternKey ??
        _resolveFieldDrivenPatternKey(
          rawMap: rawMap,
          formParamsCfg: formParamsCfg,
        ) ??
        (searchFormCfg?['urlPattern'] as String?) ??
        'search';

    final queryParamName =
        ((formParamsCfg['query'] as Map<String, dynamic>?)?['queryParam']
            as String?) ??
        'query';
    final tagParamName =
        ((formParamsCfg['tag'] as Map<String, dynamic>?)?['queryParam']
            as String?) ??
        'tag';
    final categoryParamName =
        ((formParamsCfg['category'] as Map<String, dynamic>?)?['queryParam']
            as String?) ??
        'category';

    final rawQueryValue =
        firstRawValue(queryParamName) ?? firstRawValue('query');
    final rawTagValue = firstRawValue(tagParamName) ?? firstRawValue('tag');
    final rawCategoryValue =
        firstRawValue(categoryParamName) ?? firstRawValue('category');

    // Prefer category browse routing when form sends only category in raw mode,
    // e.g. "raw:type=Doujinshi" with empty text query.
    String patternKey;
    if (rawQueryValue == null &&
        rawTagValue == null &&
        rawCategoryValue != null) {
      patternKey = _searchRouting.resolveBrowsePatternKey(
        filter: SearchFilter(query: '', page: page, category: rawCategoryValue),
        scraper: scraper,
        urlPatternsCfg: urlPatternsCfg,
      );
      rawMap.remove(categoryParamName);
      rawMap.remove('category');
    } else {
      // Prefer `{pattern}Page` variant for page > 1 when provided by config.
      final pagedPatternKey = '${basePatternKey}Page';
      patternKey = page > 1 && urlPatternsCfg.containsKey(pagedPatternKey)
          ? pagedPatternKey
          : basePatternKey;
    }

    if (!urlPatternsCfg.containsKey(patternKey)) {
      _logger.w('$_sourceId: raw search — URL pattern "$patternKey" not found');
      return const AdapterSearchResult(items: [], hasNextPage: false);
    }

    // POST-only patterns (Rawkuma `?action=advanced_search`, …): a GET
    // renders an empty form, so route the raw params straight into the
    // shared POST flow instead of building a GET URL below.
    if (_isPostListPattern(urlPatternsCfg[patternKey])) {
      return _searchRawPost(
        rawMap: rawMap,
        page: page,
        rawConfig: rawConfig,
        scraper: scraper,
        patternKey: patternKey,
        formParamsCfg: formParamsCfg,
        queryParamName: queryParamName,
        rawQueryValue: rawQueryValue,
        rawTagValue: rawTagValue,
        cancelToken: cancelToken,
      );
    }

    final pagedPatternKey = '${basePatternKey}Page';

    // Resolve list config from the URL pattern (for pagination/selector info).
    // We use a dummy SearchFilter to call _resolvePattern just for the listConfig.
    final (_, listConfig) = _resolvePattern(
      scraper,
      patternKey,
      filter: SearchFilter(query: '', page: page),
    );
    if (listConfig == null) {
      _logger.w(
        '$_sourceId: raw search — no list config in pattern "$patternKey"',
      );
      return const AdapterSearchResult(items: [], hasNextPage: false);
    }

    // Derive page query key from config/template (generic, no source hardcode).
    final pageParam = _searchRouting.resolvePageParamName(
      rawConfig: rawConfig,
      urlPatternsCfg: urlPatternsCfg,
      patternKeys: [patternKey, pagedPatternKey, basePatternKey],
    );
    final paginationCacheKey = _buildRawPaginationCacheKey(
      scope: _paginationScopeForPatternKey(patternKey),
      rawMap: rawMap,
    );

    // Build the base URL path and keep template query defaults.
    final patternValue = urlPatternsCfg[patternKey];
    String basePath = '';
    String templateQuery = '';
    if (patternValue is String) {
      basePath = patternValue;
    } else if (patternValue is Map<String, dynamic>) {
      basePath = (patternValue['url'] as String?) ?? '';
    }

    // Extract template query (if any) so we can preserve required keys
    // like `title=` when caller raw params omit them.
    final qIdx = basePath.indexOf('?');
    if (qIdx >= 0) {
      templateQuery = basePath.substring(qIdx + 1);
      basePath = basePath.substring(0, qIdx);
    }

    // Resolve path placeholders from raw params for templates like
    // /search/keyword/{query}/ and /search/tag/{tag}/.

    final queryInPathTemplate = basePath.contains('{query}');
    final tagInPathTemplate = basePath.contains('{tag}');

    if (rawQueryValue != null) {
      basePath = basePath.replaceAll(
        '{query}',
        Uri.encodeQueryComponent(rawQueryValue),
      );
    }
    // Tag value for the path: the field whose urlPattern routed us here (e.g.
    // `genre=action` → genreSearch), else the generic `tag` param. Compare
    // against the base key so `{pattern}Page` variants still match.
    final pathTagValue =
        _pathTagValueForPatternKey(
          rawMap: rawMap,
          formParamsCfg: formParamsCfg,
          patternKey: patternKey.endsWith('Page')
              ? patternKey.substring(0, patternKey.length - 4)
              : patternKey,
        ) ??
        rawTagValue;
    if (pathTagValue != null) {
      final normalizedTag = pathTagValue.toLowerCase().replaceAll(' ', '-');
      basePath = basePath.replaceAll(
        '{tag}',
        Uri.encodeQueryComponent(normalizedTag),
      );
    }

    if (queryInPathTemplate) {
      rawMap.remove(queryParamName);
      rawMap.remove('query');
    }
    if (tagInPathTemplate) {
      rawMap.remove(tagParamName);
      rawMap.remove('tag');
    }
    // The routing field's value now lives in the path — drop it from the
    // query string so `/genres/{tag}/` is not fetched with a stray
    // `?genre={tag}` appended. Match on the base key for `{pattern}Page`.
    final routingBaseKey = patternKey.endsWith('Page')
        ? patternKey.substring(0, patternKey.length - 4)
        : patternKey;
    for (final entry in rawMap.keys.toList()) {
      final fieldCfg = formParamsCfg[entry];
      if (fieldCfg is! Map<String, dynamic>) continue;
      if (fieldCfg['urlPattern']?.toString() == routingBaseKey &&
          (fieldCfg['type']?.toString() == 'tag')) {
        rawMap.remove(entry);
      }
    }

    final hasPageInPathTemplate = basePath.contains('{page}');
    final hasPageInQueryTemplate = _searchRouting.queryContainsPagePlaceholder(
      templateQuery,
    );
    // Substitute {page} if present in path (some sources embed page in path).
    basePath = basePath.replaceAll('{page}', page.toString());

    // Clean unreplaced placeholders in path to avoid `%7Bquery%7D` leak.
    basePath = basePath.replaceAll('{query}', '');
    basePath = basePath.replaceAll('{tag}', '');

    final isAbsolutePath = Uri.tryParse(basePath)?.hasScheme ?? false;
    if (!isAbsolutePath) {
      basePath = basePath.replaceAll('//', '/');
      if (!basePath.startsWith('/')) {
        basePath = '/$basePath';
      } else {
        while (basePath.contains('//')) {
          basePath = basePath.replaceAll('//', '/');
        }
      }
    }

    // Merge template query defaults with raw params (raw params take priority).
    // This keeps mandatory params from template, e.g. `title=value`.
    // Only merge raw params that have non-empty values to avoid overwriting
    // template defaults like `post_type=manga` with `post_type=`.
    final mergedParams = <String, List<String>>{};
    if (templateQuery.isNotEmpty) {
      for (final pair in templateQuery.split('&')) {
        if (pair.isEmpty) continue;
        final idx = pair.indexOf('=');
        final key = idx < 0 ? pair : pair.substring(0, idx);
        if (key.isEmpty) continue;
        var value = idx < 0 ? '' : pair.substring(idx + 1);
        final decodedValue = _searchRouting.safeDecodeComponent(value);
        if (decodedValue == '{query}' || decodedValue == '{tag}') {
          // Template key (e.g. `q={query}`) may differ from the raw form key
          // (`query=...`). Re-key the matching raw param onto the template
          // slot so it flows through the normal merge + encoding path below
          // (leaving `?q=&query=maid` makes sites ignore the search text).
          final isQuery = decodedValue == '{query}';
          final sourceKeys = isQuery
              ? <String>{queryParamName, 'query'}
              : <String>{tagParamName, 'tag'};
          final rawValues = <String>[];
          for (final k in sourceKeys) {
            final v = rawMap[k];
            if (v != null && v.isNotEmpty && v.first.isNotEmpty) {
              rawValues.add(v.first);
            }
          }
          var resolved = rawValues.isEmpty
              ? (isQuery ? rawQueryValue : rawTagValue)
              : rawValues.first;
          if (!isQuery && resolved != null) {
            resolved = resolved.toLowerCase().replaceAll(' ', '-');
          }
          value = resolved ?? '';
          for (final k in sourceKeys) {
            rawMap.remove(k);
          }
          mergedParams[key] = <String>[value];
          continue;
        } else if (decodedValue == '{page}') {
          value = page.toString();
        }
        mergedParams[key] = <String>[value];
      }
    }
    // Pagination is controlled by adapter/page argument. Remove stale page
    // values supplied from raw query params before merging; template/default
    // page (e.g. p={page}) should remain intact.
    final pageKeys = <String>{pageParam, 'page', 'paged', 'p'};
    for (final key in pageKeys) {
      rawMap.remove(key);
    }

    // Only add raw params with non-empty values
    rawMap.forEach((key, values) {
      if (values.isNotEmpty && values.first.isNotEmpty) {
        mergedParams[key] = values;
      }
    });

    // Assemble final query string.
    final queryParts = <String>[];
    mergedParams.forEach((k, values) {
      for (var i = 0; i < values.length; i++) {
        var key = k;
        // WordPress-style paged routes sometimes expect indexed array keys
        // (e.g. genre[0]=anal) instead of repeated genre[]=anal pairs.
        if (page > 1 && key.endsWith('[]')) {
          key = '${key.substring(0, key.length - 2)}[$i]';
        }
        queryParts.add(
          '$key=${_searchRouting.encodeRawQueryValue(key, values[i])}',
        );
      }
    });

    // Only append page query param when actually paginating and path does not
    // already encode page (many WordPress routes reject `page=1`).
    if (page > 1 && !hasPageInPathTemplate && !hasPageInQueryTemplate) {
      queryParts.add('$pageParam=${Uri.encodeComponent(page.toString())}');
    }

    final baseUrl = _urlBuilder.resolve(basePath, {});
    final finalUrl = queryParts.isEmpty
        ? baseUrl
        : '$baseUrl?${queryParts.join('&')}';

    var requestUrl = _resolveListRequestUrlFromCursorCache(
      page: page,
      cacheKey: paginationCacheKey,
    );

    requestUrl =
        await _tryPrimeCursorPagination(
          requestUrl: requestUrl,
          page: page,
          patternKey: patternKey,
          listConfig: listConfig,
          rawConfig: rawConfig,
          paginationCacheKey: paginationCacheKey,
          initialUrl: finalUrl,
          cancelToken: cancelToken,
        ) ??
        requestUrl;

    requestUrl ??= finalUrl;

    _logger.d('$_sourceId scraper [raw/$patternKey]: $requestUrl');
    return _fetchListPage(
      requestUrl,
      rawConfig,
      listConfig,
      currentPage: page,
      paginationCacheKey: paginationCacheKey,
      defaultLanguage: rawConfig['defaultLanguage'] as String?,
      cancelToken: cancelToken,
    );
  }

  Future<Response<String>> _getWithRedirectFallback(
    String url, {
    required Map<String, dynamic> rawConfig,
    CancelToken? cancelToken,
  }) async {
    final headers = _resolveRequestHeaders(rawConfig, fallbackReferer: url);

    final initialResponse = await _executeRequest<Response<String>>(
      () => _dio.get<String>(
        url,
        cancelToken: cancelToken,
        options: Options(
          responseType: ResponseType.plain,
          headers: headers,
          followRedirects: false,
          validateStatus: (status) => status != null && status < 500,
        ),
      ),
    );

    final initialStatus = initialResponse.statusCode ?? 0;
    if (_isSuccessStatus(initialStatus)) {
      return initialResponse;
    }

    // 🚀 CRITICAL: Detect Cloudflare 403 and throw so WebViewSessionAdapter can handle it
    // GenericScraperAdapter uses validateStatus < 500 to be permissive, but this prevents
    // Cloudflare 403 from being caught by WebViewSessionAdapter.
    // Solution: manually check for CF 403 and throw DioException so WebView can trigger.
    if (initialStatus == 403) {
      final cfMitigated = initialResponse.headers.value('cf-mitigated');
      if (cfMitigated != null) {
        _logger.w(
          '$_sourceId detected Cloudflare 403 (cf-mitigated: $cfMitigated), throwing for WebViewSessionAdapter',
        );
        throw DioException.badResponse(
          statusCode: 403,
          requestOptions: initialResponse.requestOptions,
          response: initialResponse,
        );
      }
    }

    if (_isRedirectStatus(initialStatus)) {
      final location = initialResponse.headers.value('location')?.trim();
      if (location != null && location.isNotEmpty) {
        final resolvedUrl = Uri.parse(url).resolve(location).toString();
        if (!_isAllowedRedirect(Uri.parse(url), Uri.parse(resolvedUrl))) {
          _logger.w(
            '$_sourceId redirect rejected: $url -> $resolvedUrl (host not allowed or protocol downgrade)',
          );
          throw DioException.badResponse(
            statusCode: initialStatus,
            requestOptions: initialResponse.requestOptions,
            response: initialResponse,
          );
        }
        final resolvedResponse = await _executeRequest<Response<String>>(
          () => _dio.get<String>(
            resolvedUrl,
            cancelToken: cancelToken,
            options: Options(
              responseType: ResponseType.plain,
              headers: headers,
              validateStatus: (status) => status != null && status < 500,
            ),
          ),
        );

        if (_isSuccessStatus(resolvedResponse.statusCode)) {
          return resolvedResponse;
        }

        // 🚀 Also detect CF 403 in resolved redirect response
        final resolvedStatus = resolvedResponse.statusCode ?? 0;
        if (resolvedStatus == 403) {
          final cfMitigated = resolvedResponse.headers.value('cf-mitigated');
          if (cfMitigated != null) {
            _logger.w(
              '$_sourceId detected Cloudflare 403 in redirect target (cf-mitigated: $cfMitigated), throwing for WebViewSessionAdapter',
            );
            throw DioException.badResponse(
              statusCode: 403,
              requestOptions: resolvedResponse.requestOptions,
              response: resolvedResponse,
            );
          }
        }
      }

      // Some WAFs (for example Sucuri) may respond with redirect status but no
      // Location header when client fingerLogger().i looks suspicious. In that case,
      // retry once with an isolated clean Dio instance so inherited global
      // headers from other sources do not leak into this request.
      if (location == null || location.isEmpty) {
        _logger.w(
          '$_sourceId redirect loop without Location, retrying with isolated client: $url',
        );

        final isolatedHeaders = _resolveIsolatedHeaders(headers);
        final fallbackUrls = _buildRedirectLoopFallbackUrls(
          url,
          rawConfig: rawConfig,
        );

        for (final candidateUrl in fallbackUrls) {
          try {
            final isolatedResponse = await _fetchWithIsolatedClient(
              candidateUrl,
              headers: isolatedHeaders,
              cancelToken: cancelToken,
            );

            if (_isSuccessStatus(isolatedResponse.statusCode)) {
              _logger.i(
                '$_sourceId isolated fallback succeeded: $candidateUrl (${isolatedResponse.statusCode})',
              );
              return isolatedResponse;
            }

            // 🚀 Also check for CF 403 in isolated response
            final isolatedStatus = isolatedResponse.statusCode ?? 0;
            if (isolatedStatus == 403) {
              final cfMitigated = isolatedResponse.headers.value(
                'cf-mitigated',
              );
              if (cfMitigated != null) {
                _logger.w(
                  '$_sourceId detected Cloudflare 403 in isolated fallback (cf-mitigated: $cfMitigated), throwing for WebViewSessionAdapter',
                );
                throw DioException.badResponse(
                  statusCode: 403,
                  requestOptions: isolatedResponse.requestOptions,
                  response: isolatedResponse,
                );
              }
            }
          } on DioException catch (isolatedError) {
            if (isolatedError.type == DioExceptionType.cancel) rethrow;
            _logger.w(
              '$_sourceId isolated fallback failed for $candidateUrl',
              error: isolatedError,
            );
          }
        }
      }
    }

    throw DioException.badResponse(
      statusCode: initialStatus,
      requestOptions: initialResponse.requestOptions,
      response: initialResponse,
    );
  }

  Future<Response<String>> _fetchWithIsolatedClient(
    String url, {
    required Map<String, dynamic> headers,
    CancelToken? cancelToken,
  }) async {
    final isolatedDio = Dio(
      BaseOptions(
        connectTimeout: _dio.options.connectTimeout,
        receiveTimeout: _dio.options.receiveTimeout,
        sendTimeout: _dio.options.sendTimeout,
        responseType: ResponseType.plain,
        followRedirects: false,
        maxRedirects: 5,
        headers: headers,
      ),
    );

    try {
      return await isolatedDio.get<String>(
        url,
        cancelToken: cancelToken,
        options: Options(
          responseType: ResponseType.plain,
          validateStatus: (status) => status != null && status < 500,
        ),
      );
    } finally {
      isolatedDio.close(force: true);
    }
  }

  Map<String, dynamic> _resolveIsolatedHeaders(Map<String, dynamic> headers) {
    final isolated = <String, dynamic>{};

    final userAgent = headers['User-Agent']?.toString();
    final referer = headers['Referer']?.toString();

    isolated['User-Agent'] = (userAgent == null || userAgent.isEmpty)
        ? 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
              '(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36'
        : userAgent;
    isolated['Accept'] =
        'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8';
    isolated['Accept-Language'] = 'en-US,en;q=0.9';
    if (referer != null && referer.isNotEmpty) {
      isolated['Referer'] = referer;
    }

    return isolated;
  }

  bool _isRedirectStatus(int statusCode) {
    return statusCode == 301 ||
        statusCode == 302 ||
        statusCode == 303 ||
        statusCode == 307 ||
        statusCode == 308;
  }

  bool _isAllowedRedirect(Uri origin, Uri target) {
    if (target.scheme != 'https' && origin.scheme == 'https') {
      return false; // protocol downgrade
    }
    final originDomain = registrableDomain(origin);
    final targetDomain = registrableDomain(target);
    if (originDomain == null || targetDomain == null) return false;
    return originDomain == targetDomain;
  }

  bool _isSuccessStatus(int? statusCode) {
    if (statusCode == null) return false;
    return statusCode >= 200 && statusCode < 300;
  }

  List<String> _buildRedirectLoopFallbackUrls(
    String originalUrl, {
    required Map<String, dynamic> rawConfig,
  }) {
    final urls = <String>[originalUrl];

    final baseUrl = rawConfig['baseUrl'] as String?;
    if (baseUrl != null && baseUrl.isNotEmpty) {
      final normalizedBase = baseUrl.endsWith('/') ? baseUrl : '$baseUrl/';
      urls.add(normalizedBase);
      urls.add('${normalizedBase}page/1/');
    }

    final originalUri = Uri.tryParse(originalUrl);
    if (originalUri != null && originalUri.path == '/') {
      urls.add(originalUri.replace(path: '/page/1/').toString());
    }

    return urls.toSet().toList();
  }

  // Resolve a named URL pattern into `(resolvedUrl, listConfig)`.
  ///
  // - Plain String → URL only; `listConfig` is `null`.
  // - Object with `"list"` key → URL + list config.
  // - `"inherits"` borrows parent's `"list"` block; local overrides are merged.
  /// Apply a pattern's `tagTransform` to a raw tag/query value.
  String _transformTagValue(Map<String, dynamic>? patternMap, String raw) {
    return switch ((patternMap?['tagTransform'] as String? ?? '').trim()) {
      'urlEncode' => Uri.encodeComponent(raw),
      'base64' => base64Encode(utf8.encode(raw)),
      _ =>
        raw
            .toLowerCase()
            .replaceAll(RegExp(r'\s+'), '-')
            .replaceAll(RegExp(r'^-|-$'), ''),
    };
  }

  (String, Map<String, dynamic>?) _resolvePattern(
    Map<String, dynamic> scraper,
    String patternKey, {
    required SearchFilter filter,
  }) {
    final urlPatternsCfg =
        (scraper['urlPatterns'] as Map?)?.cast<String, dynamic>() ?? {};
    final patternValue = urlPatternsCfg[patternKey];

    String urlTemplate;
    Map<String, dynamic>? listConfig;

    Map<String, dynamic>? patternMap;

    if (patternValue is String) {
      urlTemplate = patternValue;
      listConfig = null;
    } else if (patternValue is Map<String, dynamic>) {
      patternMap = patternValue;
      urlTemplate = patternValue['url'] as String? ?? '';

      // Merge helper: shallow merge, then deep-merge `fields` + `pagination`
      // sub-blocks key-by-key so sibling keys survive a partial override.
      Map<String, dynamic>? mergeLists(
        Map<String, dynamic>? parent,
        Map<String, dynamic>? local,
      ) {
        if (parent != null && local != null) {
          final merged = <String, dynamic>{...parent, ...local};
          final parentFields = parent['fields'] as Map<String, dynamic>?;
          final localFields = local['fields'] as Map<String, dynamic>?;
          if (parentFields != null && localFields != null) {
            merged['fields'] = <String, dynamic>{
              ...parentFields,
              ...localFields,
            };
          }
          final parentPagination =
              parent['pagination'] as Map<String, dynamic>?;
          final localPagination = local['pagination'] as Map<String, dynamic>?;
          if (parentPagination != null && localPagination != null) {
            merged['pagination'] = <String, dynamic>{
              ...parentPagination,
              ...localPagination,
            };
          }
          return merged;
        }
        return local ?? parent;
      }

      // Walk the `inherits` chain from the root ancestor down to [key]'s
      // parent, folding each `list` block from root to leaf so the nearest
      // override wins. Plain-String patterns carry URL only and are skipped.
      // A repeated or missing link stops the walk with a warning, keeping
      // the best-effort merge collected so far.
      Map<String, dynamic>? resolveAncestorList(String key, Set<String> seen) {
        if (!seen.add(key)) {
          _logger.w(
            '$_sourceId: inherits cycle detected at "$key"; '
            'using best-effort list config',
          );
          return null;
        }
        final ancestorValue = urlPatternsCfg[key];
        if (ancestorValue == null) {
          _logger.w(
            '$_sourceId: inherits target "$key" not configured; '
            'using best-effort list config',
          );
          return null;
        }
        if (ancestorValue is String) {
          return null;
        }
        if (ancestorValue is! Map<String, dynamic>) {
          return null;
        }
        final ancestorLocalList =
            ancestorValue['list'] as Map<String, dynamic>?;
        final nextKey = ancestorValue['inherits'] as String?;
        if (nextKey == null) {
          return ancestorLocalList;
        }
        return mergeLists(
          resolveAncestorList(nextKey, seen),
          ancestorLocalList,
        );
      }

      Map<String, dynamic>? parentList;
      final parentKey = patternValue['inherits'] as String?;
      if (parentKey != null) {
        parentList = resolveAncestorList(parentKey, <String>{patternKey});
      }

      final localList = patternValue['list'] as Map<String, dynamic>?;

      listConfig = mergeLists(parentList, localList);
    } else {
      return ('', null);
    }

    final rawQuery = filter.query == '{query}' ? '' : filter.query;
    var rawTagValue = filter.includeTags.isNotEmpty
        ? filter.includeTags.first.name
        : rawQuery;
    // getContentByTag passes `type:value` (e.g. `artist:Hanse`); the slug
    // carries the prefix, so strip it before slugify.
    final prefixIdx = rawTagValue.indexOf(':');
    if (filter.includeTags.isNotEmpty &&
        prefixIdx > 0 &&
        prefixIdx < rawTagValue.length - 1 &&
        !rawTagValue.substring(prefixIdx + 1).startsWith('//')) {
      rawTagValue = rawTagValue.substring(prefixIdx + 1);
    }
    final tagValue = _transformTagValue(patternMap, rawTagValue);
    final params = <String, String>{
      'page': filter.page.toString(),
      'query': Uri.encodeQueryComponent(rawQuery),
      'tag': tagValue,
    };

    // Merge custom params from pattern config (e.g., "params": { "n": "{query}" })
    if (patternMap != null) {
      final customParams =
          (patternMap['params'] as Map?)?.cast<String, String>() ?? {};
      for (final entry in customParams.entries) {
        var value = entry.value;
        if (value == '{query}') {
          value = Uri.encodeQueryComponent(rawQuery);
        } else if (value == '{page}') {
          value = filter.page.toString();
        } else if (value == '{tag}' && filter.includeTags.isNotEmpty) {
          value = tagValue;
        }
        params[entry.key] = value;
      }
    }

    // Some sources use non-uniform URL path for specific pages, e.g. page 2.
    if (patternMap != null) {
      final pageOverrides = (patternMap['pageOverrides'] as Map?)
          ?.cast<String, dynamic>();
      final overrideTemplate =
          pageOverrides?[filter.page.toString()] as String?;
      if (overrideTemplate != null && overrideTemplate.isNotEmpty) {
        urlTemplate = overrideTemplate;
      }
    }

    return (_urlBuilder.resolve(urlTemplate, params), listConfig);
  }

  Future<AdapterSearchResult> _fetchListPage(
    String url,
    Map<String, dynamic> rawConfig,
    Map<String, dynamic> listConfig, {
    required int currentPage,
    String? paginationCacheKey,
    String? defaultLanguage,
    Map<String, String>? postForm,
    CancelToken? cancelToken,
  }) async {
    try {
      final response = postForm == null
          ? await _getWithRedirectFallback(
              url,
              rawConfig: rawConfig,
              cancelToken: cancelToken,
            )
          : await _executeRequest<Response<String>>(
              () => _dio.post<String>(
                url,
                cancelToken: cancelToken,
                data: postForm,
                options: Options(
                  responseType: ResponseType.plain,
                  contentType: Headers.formUrlEncodedContentType,
                  headers: _resolveRequestHeaders(
                    rawConfig,
                    fallbackReferer: url,
                  ),
                ),
              ),
            );
      // Next.js "ad-frame" family: the first response only carries a
      // short-lived token; the real list lives behind a second endpoint.
      // A successful decode is authoritative (items + total/last_page), so
      // it returns before any DOM work. Any failure (missing token, expired
      // key, 404, undecodable payload) falls through to the static
      // HTML/SEO selectors below.
      final secondarySpec = SecondaryFetchSpec.tryParse(
        listConfig['secondaryFetch'],
      );
      if (secondarySpec != null) {
        final secondaryPayload = await _fetchSecondaryPayload(
          spec: secondarySpec,
          pageUrl: url,
          pageBody: response.data ?? '',
          rawConfig: rawConfig,
          cancelToken: cancelToken,
          extra: <String, String>{'page': '$currentPage'},
        );
        if (secondaryPayload != null) {
          final secondaryItems = <Content>[];
          for (final fields in secondarySpec.extractItems(secondaryPayload)) {
            if (fields['coverUrl'] != null) {
              fields['coverUrl'] = _readerImages.sanitizeImageUrl(
                fields['coverUrl'].toString(),
              );
            }
            var item = GenericContentMapper.toListItem(
              fields,
              sourceId: _sourceId,
            );
            if (defaultLanguage != null &&
                (item.language.isEmpty || item.language == 'unknown')) {
              item = item.copyWith(language: defaultLanguage);
            }
            if (item.id.isNotEmpty) secondaryItems.add(item);
          }
          final pagination = secondarySpec.extractPagination(secondaryPayload);
          // A decoded payload with pagination metadata is authoritative even
          // when it holds zero items (a genuinely empty search result).
          if (secondaryItems.isNotEmpty || pagination.containsKey('total')) {
            final page = pagination['page'] ?? currentPage;
            final totalPages =
                pagination['lastPage'] ?? pagination['totalPages'];
            final hasNext = totalPages != null
                ? page < totalPages
                : secondaryItems.isNotEmpty;
            _logger.i(
              '$_sourceId secondaryFetch list: ${secondaryItems.length} items, '
              'page=$page total=${pagination['total']} lastPage=$totalPages '
              'for $url',
            );
            return AdapterSearchResult(
              items: secondaryItems,
              hasNextPage: hasNext,
              totalPages: totalPages,
              totalItems: pagination['total'],
            );
          }
          _logger.w(
            '$_sourceId secondaryFetch list: payload carried no items for $url '
            '— falling back to static selectors',
          );
        }
      }

      // Heavy DOM parse + selector extraction runs on a worker isolate via
      // `Isolate.run()` so the calling (UI) isolate never blocks on large
      // list/search pages. Dio/HTTP stays here: only the raw response string
      // plus JSON-safe config cross the boundary, and plain field maps plus
      // pagination signals come back. Extraction itself is the shared pure
      // implementation in `html_field_extract.dart`, so results are identical
      // to the in-isolate path (with automatic sync fallback inside the job).
      final container = listConfig['container'] as String?;
      final fieldsConfig =
          (listConfig['fields'] as Map?)?.cast<String, dynamic>() ?? {};
      final paginationConfig =
          (listConfig['pagination'] as Map<String, dynamic>?) ?? {};
      final sectionFilterConfig =
          (listConfig['sectionFilter'] as Map<String, dynamic>?) ?? {};
      final sectionFilterEnabled = sectionFilterConfig['enabled'] == true;
      final allowedSectionTitles =
          (sectionFilterConfig['allowedTitleContains'] as List?)
              ?.map((e) => e.toString().toLowerCase().trim())
              .where((e) => e.isNotEmpty)
              .toList() ??
          const <String>[];
      final idFallbackSelectors =
          (listConfig['idFallbackSelectors'] as List?)
              ?.map((e) => e.toString().trim())
              .where((e) => e.isNotEmpty)
              .toList() ??
          const <String>[];

      final nextSel = paginationConfig['next'] as String?;
      final altSel = paginationConfig['alt'] as String?;
      final linksSel = paginationConfig['links'] as String?;
      final lastSel = paginationConfig['last'] as String?;

      final parsed = await extractListPageInIsolate(
        response.data ?? '',
        job: shared.ListPageJob(
          container: container ?? '',
          fields: fieldsConfig,
          sectionFilterEnabled: sectionFilterEnabled,
          allowedSectionTitles: allowedSectionTitles,
          idFallbackSelectors: idFallbackSelectors,
          nextSelector: nextSel,
          altSelector: altSel,
          linksSelector: linksSel,
          lastSelector: lastSel,
          pagedMode: (paginationConfig['mode'] as String?) == 'paged',
        ),
        pageUrl: url,
        baseUrl: _urlBuilder.baseUrl,
      );
      if (container == null) {
        _logger.w('$_sourceId list parse: container null for $url');
      }

      final rawItems =
          (parsed['items'] as List?)?.cast<Map<String, dynamic>>() ?? const [];
      _logger.i(
        '$_sourceId list parse: container="$container" matched ${rawItems.length} items for $url',
      );

      final items = <Content>[];
      for (final fields in rawItems) {
        var item = GenericContentMapper.toListItem(fields, sourceId: _sourceId);
        if (defaultLanguage != null &&
            (item.language.isEmpty || item.language == 'unknown')) {
          item = item.copyWith(language: defaultLanguage);
        }
        if (item.id.isNotEmpty) {
          items.add(item);
        }
      }
      _logger.i(
        '$_sourceId list parse: mapped ${items.length}/${rawItems.length} items for $url',
      );

      final nextPageUrl = parsed['nextPageUrl'] as String?;
      // `pagination.mode=paged` and enabled-link signals arrive precomputed
      // from the isolate; the overlap guard below still runs on the caller.
      var hasNext = (parsed['hasNextByLink'] as bool?) ?? false;

      final totalPages = (parsed['totalPages'] as num?)?.toInt();

      // Overlap guard: fake pagination (server repeats page N-1 with HTTP
      // 200) stops here. Page-N item IDs are compared against page N-1; when
      // they substantially repeat, hasNext is forced false while the
      // (deduplicated) items of this page are still returned.
      final overlapKey = paginationCacheKey ?? url;
      final prevIds = _prevPageIds[overlapKey];
      if (currentPage > 1 &&
          items.length >= 5 &&
          prevIds != null &&
          prevIds.isNotEmpty) {
        final currentIds = items.map((item) => item.id).toSet();
        final overlapCount = currentIds.intersection(prevIds).length;
        final overlapRatio = overlapCount / currentIds.length;
        final overlapGuard =
            (paginationConfig['overlapGuard'] as Map?)
                ?.cast<String, dynamic>() ??
            const <String, dynamic>{};
        final guardEnabled = (overlapGuard['enabled'] as bool?) ?? true;
        final guardThreshold = ((overlapGuard['threshold'] as num?) ?? 0.8)
            .toDouble();
        if (guardEnabled && overlapRatio >= guardThreshold) {
          _logger.w(
            '$_sourceId overlap guard: page $currentPage repeats '
            '$overlapCount/${currentIds.length} IDs '
            '(ratio ${overlapRatio.toStringAsFixed(2)} >= $guardThreshold); '
            'stopping pagination for $overlapKey',
          );
          hasNext = false;
        }
      }

      if (paginationCacheKey != null) {
        final nextPageCacheKey = _paginationCacheEntryKey(
          paginationCacheKey,
          currentPage + 1,
        );
        if (nextPageUrl != null && nextPageUrl.isNotEmpty) {
          _paginationCursorCache[nextPageCacheKey] = nextPageUrl;
        } else {
          _paginationCursorCache.remove(nextPageCacheKey);
        }
      }

      _prevPageIds[overlapKey] = items.map((item) => item.id).toSet();
      return AdapterSearchResult(
        items: items,
        hasNextPage: hasNext,
        nextPageUrl: nextPageUrl,
        totalPages: totalPages,
      );
    } catch (e) {
      if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
      _logger.e('$_sourceId scraper list fetch failed: $url', error: e);
      FetchErrorReporter.notify(
        e,
        sourceId: _sourceId,
        url: url,
        feature: 'list',
        statusCode: e is DioException ? e.response?.statusCode : null,
      );
      return const AdapterSearchResult(items: [], hasNextPage: false);
    }
  }

  // Route to the urlPattern declared on whichever form field carries a value
  // (e.g. `genre` → `genreSearch`). Sites ignore query-string filters like
  // `?genre=x`; they expose tag browsing as dedicated paths instead.
  String? _resolveFieldDrivenPatternKey({
    required Map<String, List<String>> rawMap,
    required Map<String, dynamic> formParamsCfg,
  }) {
    for (final entry in rawMap.entries) {
      if (entry.value.isEmpty || entry.value.first.trim().isEmpty) continue;
      final fieldCfg = formParamsCfg[entry.key];
      if (fieldCfg is! Map<String, dynamic>) continue;
      if (fieldCfg['type']?.toString() != 'tag') continue;
      final pattern = fieldCfg['urlPattern']?.toString();
      if (pattern != null && pattern.isNotEmpty) return pattern;
    }
    return null;
  }

  // Value for the `{tag}` path placeholder: prefer the tag-typed field whose
  // urlPattern routed to [patternKey] (e.g. `genre=action`), else null.
  String? _pathTagValueForPatternKey({
    required Map<String, List<String>> rawMap,
    required Map<String, dynamic> formParamsCfg,
    required String patternKey,
  }) {
    for (final entry in rawMap.entries) {
      if (entry.value.isEmpty || entry.value.first.trim().isEmpty) continue;
      final fieldCfg = formParamsCfg[entry.key];
      if (fieldCfg is! Map<String, dynamic>) continue;
      if (fieldCfg['type']?.toString() != 'tag') continue;
      if (fieldCfg['urlPattern']?.toString() == patternKey) {
        return entry.value.first;
      }
    }
    return null;
  }

  // Shared pure twin in `html_field_extract.dart` (isolate-safe).
  String _buildPaginationCacheKey({
    required String scope,
    required SearchFilter filter,
  }) {
    final includeTags =
        filter.includeTags
            .map((tag) => tag.name.trim().toLowerCase())
            .where((value) => value.isNotEmpty)
            .toList()
          ..sort();

    return [
      scope,
      'query=${filter.query.trim().toLowerCase()}',
      'category=${(filter.category ?? '').trim().toLowerCase()}',
      'tags=${includeTags.join(',')}',
      'sort=${filter.sort.name}',
    ].join('|');
  }

  String _buildRawPaginationCacheKey({
    required String scope,
    required Map<String, List<String>> rawMap,
  }) {
    final entries = rawMap.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    final flattened = entries
        .map((entry) {
          final values = [...entry.value]..sort();
          return '${entry.key}=${values.join(',')}';
        })
        .join('&');

    return '$scope|raw=$flattened';
  }

  String _paginationScopeForPatternKey(String patternKey) {
    return patternKey.endsWith('Page')
        ? patternKey.substring(0, patternKey.length - 4)
        : patternKey;
  }

  String _paginationCacheEntryKey(String cacheKey, int page) {
    return '$cacheKey|page=$page';
  }

  // Tries to prime cursor pagination for [page] > 1 and returns the cached
  // URL. Returns null if cursor pagination doesn't apply or the cache wasn't
  // populated.
  //  maxPrimePages — add threshold if sources need deep pagination
  Future<String?> _tryPrimeCursorPagination({
    required String? requestUrl,
    required int page,
    required String patternKey,
    required Map<String, dynamic> listConfig,
    required Map<String, dynamic> rawConfig,
    required String paginationCacheKey,
    required String initialUrl,
    CancelToken? cancelToken,
  }) async {
    if (requestUrl != null || page <= 1 || patternKey.endsWith('Page')) {
      return null;
    }
    // Check if config has cursor pagination selectors
    final pagination =
        (listConfig['pagination'] as Map?)?.cast<String, dynamic>() ?? const {};
    final hasCursor =
        (pagination['next'] as String?)?.trim().isNotEmpty == true ||
        (pagination['alt'] as String?)?.trim().isNotEmpty == true;
    if (!hasCursor) return null;
    //  serial N-1 requests — parallelise if source latency is high
    var currentUrl = initialUrl;
    final limit = math.min(page, GenericScraperAdapter._maxPrimePages);
    for (var currentPage = 1; currentPage < limit; currentPage++) {
      final cached = _resolveListRequestUrlFromCursorCache(
        page: currentPage,
        cacheKey: paginationCacheKey,
      );
      if (cached != null && cached.isNotEmpty) {
        currentUrl = cached;
      }

      final result = await _fetchListPage(
        currentUrl,
        rawConfig,
        listConfig,
        currentPage: currentPage,
        paginationCacheKey: paginationCacheKey,
        defaultLanguage: rawConfig['defaultLanguage'] as String?,
        cancelToken: cancelToken,
      );

      final nextUrl = result.nextPageUrl;
      if (nextUrl == null || nextUrl.isEmpty) return null;
      currentUrl = nextUrl;
    }

    return _resolveListRequestUrlFromCursorCache(
      page: page,
      cacheKey: paginationCacheKey,
    );
  }

  String? _resolveListRequestUrlFromCursorCache({
    required int page,
    required String cacheKey,
  }) {
    if (page <= 1) return null;
    return _paginationCursorCache[_paginationCacheEntryKey(cacheKey, page)];
  }
}
