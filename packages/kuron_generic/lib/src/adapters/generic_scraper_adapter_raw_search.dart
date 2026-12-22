part of 'generic_scraper_adapter.dart';

/// Raw `raw:` search surface: POST-form search, nonce bootstrap, redirect fallback.
extension _GenericScraperRawSearch on GenericScraperAdapter {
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
    // 0-indexed sites: form `{page}` emits the site page, mirroring
    // `_resolvePattern` (base resolved through the inherits chain).
    final pageBase = _searchRouting.resolvePatternPageBase(
      urlPatternsCfg,
      patternKey,
    );
    final sitePage = math.max(pageBase, pageBase + filter.page - 1);
    return {
      for (final entry in form.entries)
        entry.key: entry.value
            .toString()
            .replaceAll('{query}', rawQuery)
            .replaceAll('{tag}', tagValue)
            .replaceAll('{page}', sitePage.toString()),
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
        firstRawValue(queryParamName) ??
        firstRawValue('query') ??
        (formParamsCfg.isEmpty ? firstRawValue('q') : null);
    final rawTagValue = firstRawValue(tagParamName) ?? firstRawValue('tag');
    final rawCategoryValue =
        firstRawValue(categoryParamName) ?? firstRawValue('category');

    // Directory `letterSearch` (e.g. `raw:patternKey=letterSearch&letter=S`).
    final rawLetterValue = firstRawValue('letter');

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

    // Optional per-pattern `letterTransform` (`upper` | `lower`) for
    // directory `letterSearch` patterns.
    final patternEntry = urlPatternsCfg[patternKey];
    final Object? letterTransform = patternEntry is Map<String, dynamic>
        ? patternEntry['letterTransform']
        : null;
    final resolvedLetterValue = rawLetterValue == null
        ? null
        : _searchRouting.applyLetterTransform(rawLetterValue, letterTransform);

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

    final letterInPathTemplate = basePath.contains('{letter}');
    if (resolvedLetterValue != null) {
      basePath = basePath.replaceAll(
        '{letter}',
        Uri.encodeQueryComponent(resolvedLetterValue),
      );
    }

    if (queryInPathTemplate) {
      rawMap.remove(queryParamName);
      rawMap.remove('query');
      if (formParamsCfg.isEmpty) rawMap.remove('q');
    }
    if (tagInPathTemplate) {
      rawMap.remove(tagParamName);
      rawMap.remove('tag');
    }
    if (letterInPathTemplate) {
      rawMap.remove('letter');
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
    // 0-indexed sites (`startPage/pageBase: 0`): raw `{page}` slots and
    // the appended page param emit the site page, mirroring
    // `_resolvePattern`. Cache keys stay keyed by UI page.
    final rawPageBase = _searchRouting.resolvePatternPageBase(
      urlPatternsCfg,
      patternKey,
    );
    final sitePage = math.max(rawPageBase, rawPageBase + page - 1);
    // Substitute {page} if present in path (some sources embed page in path).
    basePath = basePath.replaceAll('{page}', sitePage.toString());

    // Clean unreplaced placeholders in path to avoid `%7Bquery%7D` leak.
    basePath = basePath.replaceAll('{query}', '');
    basePath = basePath.replaceAll('{tag}', '');
    basePath = basePath.replaceAll('{letter}', '');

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
        if (decodedValue == '{query}' ||
            decodedValue == '{tag}' ||
            decodedValue == '{letter}') {
          // Template key (e.g. `q={query}`) may differ from the raw form key
          // (`query=...`). Re-key the matching raw param onto the template
          // slot so it flows through the normal merge + encoding path below
          // (leaving `?q=&query=maid` makes sites ignore the search text).
          final isQuery = decodedValue == '{query}';
          final isLetter = decodedValue == '{letter}';
          final sourceKeys = isQuery
              ? <String>{
                  queryParamName,
                  'query',
                  if (formParamsCfg.isEmpty) 'q',
                }
              : isLetter
              ? <String>{'letter'}
              : <String>{tagParamName, 'tag'};
          final rawValues = <String>[];
          for (final k in sourceKeys) {
            final v = rawMap[k];
            if (v != null && v.isNotEmpty && v.first.isNotEmpty) {
              rawValues.add(v.first);
            }
          }
          var resolved = rawValues.isEmpty
              ? (isQuery
                    ? rawQueryValue
                    : isLetter
                    ? rawLetterValue
                    : rawTagValue)
              : rawValues.first;
          if (isLetter && resolved != null) {
            resolved = _searchRouting.applyLetterTransform(
              resolved,
              letterTransform,
            );
          } else if (!isQuery && resolved != null) {
            resolved = resolved.toLowerCase().replaceAll(' ', '-');
          }
          value = resolved ?? '';
          for (final k in sourceKeys) {
            rawMap.remove(k);
          }
          mergedParams[key] = <String>[value];
          continue;
        } else if (decodedValue == '{page}') {
          value = sitePage.toString();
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

    // A stray `letter=` must never leak when neither the path nor the
    // template query declares `{letter}`.
    if (!letterInPathTemplate && !templateQuery.contains('{letter}')) {
      rawMap.remove('letter');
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

    final baseUrl = _urlBuilder.resolve(basePath, {});

    // Page-1/start URL (no fallback page param) — the correct seed
    // for cursor-only priming below.
    final startUrl = queryParts.isEmpty
        ? baseUrl
        : '$baseUrl?${queryParts.join('&')}';

    // Only append page query param when actually paginating and path does not
    // already encode page (many WordPress routes reject `page=1`).
    if (page > 1 && !hasPageInPathTemplate && !hasPageInQueryTemplate) {
      queryParts.add('$pageParam=${Uri.encodeComponent(sitePage.toString())}');
    }

    final finalUrl = queryParts.isEmpty
        ? baseUrl
        : '$baseUrl?${queryParts.join('&')}';

    var requestUrl = _resolveListRequestUrlFromCursorCache(
      page: page,
      cacheKey: paginationCacheKey,
    );

    // Cursor priming is only valid for cursor-only templates. When the
    // raw template itself embeds `{page}` (path or query), [finalUrl]
    // already addresses the requested page — priming would re-fetch it
    // as page 1 and follow its next cursor one page too far. When the
    // page rides the appended fallback param instead, the site may be
    // cursor-driven: prime from the page-1 [startUrl] (never the
    // page-carrying [finalUrl], which the site could honor as the
    // requested page and then double-advance via its next cursor).
    final pageEmbeddedInTemplate =
        hasPageInPathTemplate || hasPageInQueryTemplate;
    if (!pageEmbeddedInTemplate) {
      requestUrl =
          await _tryPrimeCursorPagination(
            requestUrl: requestUrl,
            page: page,
            patternKey: patternKey,
            listConfig: listConfig,
            rawConfig: rawConfig,
            paginationCacheKey: paginationCacheKey,
            initialUrl: startUrl,
            cancelToken: cancelToken,
          ) ??
          requestUrl;
    }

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

  /// GET whose permissive `validateStatus < 500` would otherwise swallow
  /// a 429 as a plain Response (parsed as an empty list). A 429 response
  /// is rethrown as a bad-response [DioException] inside the bounded
  /// retry helper, so `Retry-After` is honored and a persistent 429
  /// surfaces as a clear rate-limit error instead of silent emptiness.
  Future<Response<String>> _getWith429Retry(
    String url, {
    required Map<String, dynamic> headers,
    required bool followRedirects,
    CancelToken? cancelToken,
  }) {
    return executeWithRateLimitRetry<Response<String>>(
      () async {
        final res = await _executeRequestOnce<Response<String>>(
          () => _dio.get<String>(
            url,
            cancelToken: cancelToken,
            options: Options(
              responseType: ResponseType.plain,
              headers: headers,
              followRedirects: followRedirects,
              validateStatus: (status) => status != null && status < 500,
            ),
          ),
        );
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
  }

  Future<Response<String>> _getWithRedirectFallback(
    String url, {
    required Map<String, dynamic> rawConfig,
    CancelToken? cancelToken,
  }) async {
    final headers = _resolveRequestHeaders(rawConfig, fallbackReferer: url);

    final initialResponse = await _getWith429Retry(
      url,
      headers: headers,
      followRedirects: false,
      cancelToken: cancelToken,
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
        final resolvedResponse = await _getWith429Retry(
          resolvedUrl,
          headers: headers,
          followRedirects: true,
          cancelToken: cancelToken,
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
}
