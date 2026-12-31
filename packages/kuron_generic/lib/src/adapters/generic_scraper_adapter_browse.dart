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

    // ── Prefix-based routing (genre:/tag:/author:/artist:/uploader:/publisher:) ────
    // Map each prefix → {searchPattern, searchPagePattern}
    const prefixMapping = {
      'genre:': ('genreSearch', 'genreSearchPage'),
      'tag:': ('tagSearch', 'tagSearchPage'),
      'author:': ('authorSearch', 'authorSearchPage'),
      'artist:': ('artistSearch', 'artistSearchPage'),
      'uploader:': ('uploaderSearch', 'uploaderSearchPage'),
      'studio:': ('studioSearch', 'studioSearchPage'),
      'publisher:': ('publisherSearch', 'publisherSearchPage'),
      'parody:': ('parodySearch', 'parodySearchPage'),
      'language:': ('languageSearch', 'languageSearchPage'),
      'scanlator:': ('scanlatorSearch', 'scanlatorSearchPage'),
      'release:': ('releaseSearch', 'releaseSearchPage'),
    };

    // `raw:` queries already returned above via `_searchRaw`. For non-raw
    // queries (e.g. DetailScreen tag taps producing `genre:action` or
    // `tag:3D`), apply prefix routing whenever the source actually configures
    // the target pattern (`genreSearch`, `tagSearch`, `authorSearch`, ...).
    var prefixPatternKey = <String>{};
    for (final entry in prefixMapping.entries) {
      if (filter.query.startsWith(entry.key) &&
          urlPatternsCfg.containsKey(entry.value.$1)) {
        final tagValue = filter.query.substring(entry.key.length);
        if (tagValue.isNotEmpty) {
          filter = filter.copyWith(query: tagValue);
          prefixPatternKey = <String>{entry.value.$1, entry.value.$2};
        }
        break;
      }
    }

    // 1) Prefix pattern (genreSearch / tagSearch / authorSearch / …)
    // 2) Type-aware tag filter: type='tag' → tagSearch when the source has a
    //    separate tag taxonomy (e.g. WP /tag/ vs /category/); else genreSearch.
    // 3) Non-empty text   → search / searchPage
    // 4) Empty query      → category-routed browse (if configured)
    // 5) Empty query      → home/homePage fallback
    const ownPatternByType = {
      'tag': 'tagSearch',
      'author': 'authorSearch',
      'artist': 'artistSearch',
      'uploader': 'uploaderSearch',
      'studio': 'studioSearch',
    };
    final typedFirstType = filter.includeTags.isEmpty
        ? ''
        : filter.includeTags.first.type.toLowerCase().trim();
    final ownPatternPresent =
        ownPatternByType[typedFirstType] != null &&
        urlPatternsCfg.containsKey(ownPatternByType[typedFirstType]);
    final String patternKey;
    if (prefixPatternKey.isNotEmpty) {
      patternKey =
          filter.page > 1 && urlPatternsCfg.containsKey(prefixPatternKey.last)
          ? prefixPatternKey.last
          : prefixPatternKey.first;
    } else if (filter.includeTags.isNotEmpty &&
        (urlPatternsCfg.containsKey('genreSearch') ||
            urlPatternsCfg.containsKey('tagSearch') ||
            ownPatternPresent)) {
      const wantsPlainTag = 'tag';
      final firstType = filter.includeTags.first.type.toLowerCase().trim();
      // A plain `tag` type routes to `tagSearch` without requiring
      // `genreSearch` (hstream, aihuangdou); when only one taxonomy
      // pattern exists it serves every tag type.
      final useTagPattern =
          firstType == wantsPlainTag && urlPatternsCfg.containsKey('tagSearch');
      final useAuthorPattern =
          firstType == 'author' && urlPatternsCfg.containsKey('authorSearch');
      final useArtistPattern =
          firstType == 'artist' && urlPatternsCfg.containsKey('artistSearch');
      final useUploaderPattern =
          firstType == 'uploader' &&
          urlPatternsCfg.containsKey('uploaderSearch');
      final useStudioPattern =
          firstType == 'studio' && urlPatternsCfg.containsKey('studioSearch');
      final baseKey = useTagPattern
          ? 'tagSearch'
          : useAuthorPattern
          ? 'authorSearch'
          : useArtistPattern
          ? 'artistSearch'
          : useUploaderPattern
          ? 'uploaderSearch'
          : useStudioPattern
          ? 'studioSearch'
          : urlPatternsCfg.containsKey('genreSearch')
          ? 'genreSearch'
          : 'tagSearch';
      final pageKey = '${baseKey}Page';
      patternKey = filter.page > 1 && urlPatternsCfg.containsKey(pageKey)
          ? pageKey
          : baseKey;
    } else if (filter.query.trim().isNotEmpty) {
      patternKey = _searchRouting.resolveSearchPatternKey(
        filter: filter,
        scraper: scraper,
        urlPatternsCfg: urlPatternsCfg,
      );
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

    // Priming assumes [url] is the page-1 (cursor-only) URL. Guard
    // against the ACTUAL resolved template (per-page overrides
    // included): when it embeds `{page}` or a page override targets
    // this page, [url] already addresses the requested page — priming
    // would fetch it as page 1 and follow its next cursor one page
    // too far (double-advance).
    final effectiveTemplate = _searchRouting.effectiveTemplateForPage(
      urlPatternsCfg,
      patternKey,
      filter.page,
    );
    final templateEmbedsPage =
        effectiveTemplate.overrideApplied ||
        effectiveTemplate.template.contains('{page}');
    if (!templateEmbedsPage) {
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
    }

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

  // Resolve a named URL pattern into `(resolvedUrl, listConfig)`.
  ///
  // - Plain String → URL only; `listConfig` is `null`.
  // - Object with `"list"` key → URL + list config.
  // - `"inherits"` borrows parent's `"list"` block; local overrides are merged.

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
    // 0-indexed sites (`pagination.startPage`/`pageBase: 0`, xvideos
    // `p={page}`): UI page 1 is site page 0, so `{page}` emits the
    // shifted site page. Cursor-cache entries stay keyed by UI page
    // (`_paginationCacheEntryKey`), so warm paging still hits the real
    // next-href; the shift only fixes the cold-cache template fallback,
    // which otherwise skips one site page.
    // Single precedence rule (see SearchQueryRouting): resolve the
    // base through the inherits chain, NOT the merged list-config
    // pagination map — merging would let a parent `pageBase` outrank
    // a child `startPage`, disagreeing with form/raw/fallback paths.
    final pageBase = _searchRouting.resolvePatternPageBase(
      urlPatternsCfg,
      patternKey,
    );
    final sitePage = math.max(pageBase, pageBase + filter.page - 1);
    final params = <String, String>{
      'page': sitePage.toString(),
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
          value = sitePage.toString();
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
      // Redirect-aware pagination base: a search URL that redirects to a
      // canonical path (e.g. `/search/<q>/` -> `/tag/<slug>/`) must resolve
      // relative next hrefs against the FINAL url, or page 2 repeats the
      // search URL. Guarded to the same registrable domain (the manual
      // redirect path in `_getWithRedirectFallback` already enforces it;
      // Dio-internal follow-redirects get the same check here).
      final resolvedPageUrl = _resolvedPageUrlFor(response, url);
      // Opt-in Yeshex shell decode (scraper.responseTransform): the fetched
      // document may be a base64 shell; the DOM pipeline below parses the
      // decoded HTML. Untouched when unconfigured.
      final listHtml = _applyScraperResponseTransform(
        response.data ?? '',
        rawConfig,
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
          pageUrl: resolvedPageUrl,
          pageBody: listHtml,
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

      // Generic `list.scriptJson`: inline-JSON items replace the DOM
      // cards when the payload yields any; the isolate parse above/below
      // still runs so DOM pagination (`next`/`alt`/`links`) and the
      // overlap/group guards keep working unchanged. Empty/unconfigured
      // scriptJson falls back to the DOM items untouched.
      final scriptJsonItems = _extractScriptJsonListItems(
        listHtml,
        listConfig,
        resolvedPageUrl,
      );

      final parsed = await extractListPageInIsolate(
        listHtml,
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
          coverFallback: listConfig['coverFallback'] as String?,
        ),
        pageUrl: resolvedPageUrl,
        baseUrl: _urlBuilder.baseUrl,
      );
      if (container == null) {
        _logger.w('$_sourceId list parse: container null for $url');
      }

      final domItems =
          (parsed['items'] as List?)?.cast<Map<String, dynamic>>() ?? const [];
      final rawItems = scriptJsonItems ?? domItems;
      _logger.i(
        '$_sourceId list parse: container="$container" matched ${domItems.length} DOM items '
        '(${scriptJsonItems == null ? 'dom' : 'scriptJson ${rawItems.length}'}) for $resolvedPageUrl',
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

      final rawNextPageUrl = parsed['nextPageUrl'] as String?;
      // Defense in depth: never cache/return a cursor that is this page
      // itself (ignoring fragment) — it would repeat this page forever.
      // `hasNext` is untouched, so callers fall through to `{page}`.
      final nextPageUrl =
          rawNextPageUrl != null &&
              !_isSameUrlIgnoringFragment(rawNextPageUrl, resolvedPageUrl)
          ? rawNextPageUrl
          : null;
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
      final currentIds = items.map((item) => item.id).toSet();
      final overlapGuard =
          (paginationConfig['overlapGuard'] as Map?)?.cast<String, dynamic>() ??
          const <String, dynamic>{};
      final guardEnabled = (overlapGuard['enabled'] as bool?) ?? true;
      if (currentPage > 1 &&
          items.length >= 5 &&
          prevIds != null &&
          prevIds.isNotEmpty) {
        final overlapCount = currentIds.intersection(prevIds).length;
        final overlapRatio = overlapCount / currentIds.length;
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

      // Exact-duplicate loop guard for `mode: paged`: sources that repeat
      // the identical page forever (sfmcompile serves the same IDs through
      // `/page/999/`) stop here even below the overlap count threshold.
      final pagedMode = (paginationConfig['mode'] as String?) == 'paged';
      if (pagedMode &&
          guardEnabled &&
          currentPage > 1 &&
          prevIds != null &&
          prevIds.isNotEmpty &&
          currentIds.length == prevIds.length &&
          currentIds.containsAll(prevIds)) {
        _logger.w(
          '$_sourceId paged loop guard: page $currentPage repeats the '
          'identical ${currentIds.length} IDs as the previous page; '
          'stopping pagination for $overlapKey',
        );
        hasNext = false;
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
      // An exhausted 429 must surface as a clear rate-limit error, not
      // be swallowed into a silent empty page (other errors keep the
      // historical empty-result fallback below).
      if (isRateLimitDioException(e)) {
        _logger.w(
          '$_sourceId rate limited (HTTP 429) fetching $url; '
          'propagating rate-limit error instead of an empty page',
        );
        FetchErrorReporter.notify(
          e,
          sourceId: _sourceId,
          url: url,
          feature: 'list',
          statusCode: 429,
        );
        rethrow;
      }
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

  /// Final URL after redirects for list pagination extraction. Returns
  /// [requestedUrl] unless the response's `realUri` differs AND stays on
  /// the same registrable domain (no protocol downgrade) — a cross-domain
  /// final URL is never trusted as a pagination base.
  String _resolvedPageUrlFor(Response<String> response, String requestedUrl) {
    final real = response.realUri.toString();
    if (real.isEmpty || real == requestedUrl) return requestedUrl;
    final target = Uri.tryParse(real);
    final origin = Uri.tryParse(requestedUrl);
    if (target == null ||
        origin == null ||
        (target.scheme != 'http' && target.scheme != 'https') ||
        !_isAllowedRedirect(origin, target)) {
      _logger.w(
        '$_sourceId list parse: ignoring off-domain final URL $real '
        'for requested $requestedUrl',
      );
      return requestedUrl;
    }
    _logger.d(
      '$_sourceId list parse: redirect resolved $requestedUrl -> $real',
    );
    return real;
  }

  /// `list.scriptJson` items for [_fetchListPage], or null when the block
  /// is unconfigured / yields nothing (DOM items then apply). Cover URLs
  /// are resolved against the redirect-final page URL and sanitized the
  /// same way DOM covers are.
  List<Map<String, dynamic>>? _extractScriptJsonListItems(
    String listHtml,
    Map<String, dynamic> listConfig,
    String resolvedPageUrl,
  ) {
    final cfg = (listConfig['scriptJson'] as Map?)?.cast<String, dynamic>();
    if (cfg == null) return null;
    final items = _readerImages.extractScriptJsonItems(
      listHtml,
      scriptId: (cfg['scriptId'] ?? cfg['id'] ?? '').toString(),
      scriptMatch: cfg['scriptMatch']?.toString(),
      itemsKey: (cfg['items'] ?? '').toString(),
      fields:
          (cfg['fields'] as Map?)?.cast<String, dynamic>() ??
          const <String, dynamic>{},
      maxItems: (cfg['maxItems'] as num?)?.toInt() ?? 500,
      maxScriptBytes:
          (cfg['maxScriptBytes'] as num?)?.toInt() ??
          (cfg['maxBytes'] as num?)?.toInt() ??
          2 * 1024 * 1024,
    );
    if (items.isEmpty) return null;
    final pageUri = Uri.tryParse(resolvedPageUrl);
    for (final fields in items) {
      final cover = fields['coverUrl']?.toString() ?? '';
      if (cover.isEmpty) continue;
      final coverScheme = Uri.tryParse(cover)?.scheme.toLowerCase() ?? '';
      final isAbsoluteHttp = coverScheme == 'http' || coverScheme == 'https';
      try {
        final resolved = isAbsoluteHttp || pageUri == null
            ? cover
            : pageUri.resolve(cover).toString();
        fields['coverUrl'] = _readerImages.sanitizeImageUrl(resolved);
      } catch (e) {
        // A malformed cover must never abort the whole list parse; the
        // raw value stays and downstream cover handling tolerates it.
        _logger.w(
          '$_sourceId scriptJson list: bad coverUrl skipped: $cover',
          error: e,
        );
      }
    }
    _logger.i(
      '$_sourceId list parse: scriptJson yielded ${items.length} items',
    );
    return items;
  }

  bool _isSameUrlIgnoringFragment(String a, String b) {
    final aUri = Uri.tryParse(a);
    final bUri = Uri.tryParse(b);
    if (aUri == null || bUri == null) {
      String stripFragment(String v) => v.split('#').first;
      return stripFragment(a) == stripFragment(b);
    }
    return aUri.replace(fragment: '') == bUri.replace(fragment: '');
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
