typedef DetailTagQueryResult = ({String query, bool explicitMappingFailed});

typedef LoadedTagIdResolver = String? Function(
  String tagName,
  List<String> candidateTypes,
);

class DetailTagQueryResolver {
  const DetailTagQueryResolver();

  DetailTagQueryResult resolve({
    required String sourceId,
    required String tagName,
    String? tagId,
    String? tagType,
    String? tagSlug,
    String? contentId,
    Map<String, dynamic>? rawConfig,
    LoadedTagIdResolver? resolveTagIdFromLoadedContent,
  }) {
    final actualSourceId = sourceId.trim().toLowerCase();
    final normalizedTagName = tagName.trim();
    var query = normalizedTagName;

    final navigation = _asMap(rawConfig?['navigation']);
    final tagQueryMapping = _asMap(navigation['tagQueryMapping']);

    var hasExplicitTagMapping = false;

    final mappedQuery = _resolveByTagMapping(
      sourceId: actualSourceId,
      tagName: normalizedTagName,
      tagId: tagId,
      tagType: tagType,
      contentId: contentId,
      tagQueryMapping: tagQueryMapping,
      resolveTagIdFromLoadedContent: resolveTagIdFromLoadedContent,
      onExplicitMappingDetected: () {
        hasExplicitTagMapping = true;
      },
    );

    if (hasExplicitTagMapping && (mappedQuery == null || mappedQuery.isEmpty)) {
      return (query: '', explicitMappingFailed: true);
    }

    if (mappedQuery != null && mappedQuery.isNotEmpty) {
      query = mappedQuery;
    } else if (actualSourceId == 'ehentai') {
      final ehentaiQuery = _buildEhentaiTagQuery(
        tagName: normalizedTagName,
        tagId: tagId,
        tagType: tagType,
      );
      if (ehentaiQuery case final String ehentaiQueryValue
          when ehentaiQueryValue.isNotEmpty) {
        query = ehentaiQueryValue;
      }
    } else if (actualSourceId == 'nhentai') {
      final nhentaiQuery = _buildNhentaiTagQuery(
        tagName: normalizedTagName,
        tagId: tagId,
        tagType: tagType,
      );
      if (nhentaiQuery case final String nhentaiQueryValue
          when nhentaiQueryValue.isNotEmpty) {
        query = nhentaiQueryValue;
      }
    } else if (actualSourceId == 'hanime' &&
        (tagType ?? '').toLowerCase().trim() == 'studio' &&
        normalizedTagName.isNotEmpty) {
      // The hanime catalog adapter filters brands inherently via the
      // `studio:` prefix (exact brand name, spaces preserved — the
      // catalog compares lowercased names, so slugifying would miss).
      query = 'studio:$normalizedTagName';
    } else {
      final genreQuery = _buildGenreQuery(
        navigation: navigation,
        rawConfig: rawConfig,
        tagName: normalizedTagName,
        tagId: tagId,
        tagType: tagType,
        tagSlug: tagSlug,
      );
      if (genreQuery != null && genreQuery.isNotEmpty) {
        query = genreQuery;
      } else if (const {
        'author',
        'artist',
        'uploader',
        'studio',
      }.contains((tagType ?? '').toLowerCase().trim())) {
        // Unsupported creator tap: never degrade to a plain-name search,
        // which would silently query the wrong archive.
        return (query: '', explicitMappingFailed: true);
      }
    }

    // Comix genre listing via the adapter's genres_in[] path is
    // unreachable (direct API 403s, Tier-3 WebView times out on genre
    // URLs). Fall back to a plain keyword search — exactly like typing
    // the tag into the search box, which is proven to work.
    if (actualSourceId == 'comix' && query.startsWith('tag:')) {
      final keyword = query
          .substring('tag:'.length)
          .trim()
          .replaceAll(RegExp(r'[-_]+'), ' ')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      if (keyword.isNotEmpty) {
        query = keyword;
      }
    }

    return (query: query, explicitMappingFailed: false);
  }

  String? _resolveByTagMapping({
    required String sourceId,
    required String tagName,
    required String? tagId,
    required String? tagType,
    String? contentId,
    required Map<String, dynamic> tagQueryMapping,
    required LoadedTagIdResolver? resolveTagIdFromLoadedContent,
    required void Function() onExplicitMappingDetected,
  }) {
    if (tagQueryMapping.isEmpty) {
      return null;
    }

    final normalizedType = (tagType ?? '').toLowerCase().trim();

    var mapping = _asMap(tagQueryMapping[normalizedType]);
    if (mapping.isEmpty) {
      mapping = _asMap(tagQueryMapping['default']);
    }
    if (mapping.isEmpty) {
      return null;
    }

    onExplicitMappingDetected();

    final mode = (mapping['mode'] as String? ?? 'rawParam').trim();
    if (mode == 'name') {
      // Return type-prefixed query for adapter routing
      return '$normalizedType:$tagName';
    }

    final valueSource = (mapping['valueSource'] as String? ?? 'tagIdOrName')
        .trim();
    final sameAsTypes =
        (mapping['sameAsTypes'] as List<dynamic>? ?? const <dynamic>[])
            .map((e) => e.toString().toLowerCase().trim())
            .where((e) => e.isNotEmpty)
            .toList();

    final candidateTypes = <String>[
      normalizedType,
      ...sameAsTypes,
    ].where((e) => e.isNotEmpty).toList();

    var resolvedTagId = tagId?.trim();
    if ((resolvedTagId == null ||
            resolvedTagId.isEmpty ||
            resolvedTagId == '0') &&
        resolveTagIdFromLoadedContent != null) {
      resolvedTagId = resolveTagIdFromLoadedContent(tagName, candidateTypes);
    }

    String value;
    if (valueSource == 'tagName') {
      value = tagName.trim();
    } else if (valueSource == 'tagId') {
      value = (resolvedTagId ?? '').trim();
      // FALLBACK for old corrupted tags (like "Beauty Mark\n4K") that have no ID saved
      if (value.isEmpty && tagName.isNotEmpty) {
        final cleanName = tagName.split('\n').first.trim().toLowerCase();
        value = cleanName
            .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
            .replaceAll(RegExp(r'^-+|-+$'), '');
      }
    } else {
      value = (resolvedTagId != null && resolvedTagId.isNotEmpty)
          ? resolvedTagId
          : tagName.trim();
    }

    if (value.isEmpty) {
      return '';
    }

    final param = (mapping['param'] as String? ?? '').trim();
    final requiredPattern = (mapping['requiredPattern'] as String? ?? '')
        .trim();

    if (requiredPattern.isNotEmpty) {
      final regex = RegExp(requiredPattern);
      if (!regex.hasMatch(value)) {
        return '';
      }
    }

    final transform = (mapping['transform'] as String? ?? '').trim();
    if (transform == 'lowercase') {
      value = value.toLowerCase();
    } else if (transform == 'spaceToPlus') {
      value = value.replaceAll(' ', '+');
    }

    final valuePrefix = (mapping['valuePrefix'] as String? ?? '').trim();
    if (valuePrefix.isNotEmpty) {
      value = '$valuePrefix$value';
    }

    final valueSuffix = (mapping['valueSuffix'] as String? ?? '').trim();
    if (valueSuffix.isNotEmpty) {
      value = '$value$valueSuffix';
    }

    if (sourceId == 'hentainexus' && param == 'q') {
      try {
        value = Uri.decodeComponent(value).replaceAll('+', ' ');
      } catch (_) {
        value = value.replaceAll('+', ' ');
      }
    }

    if (param.isEmpty) {
      return null;
    }

    final prefixParam = (mapping['prefixParamFromContentId'] as String? ?? '')
        .trim();
    if (prefixParam.isNotEmpty &&
        contentId != null &&
        contentId.contains('/')) {
      final prefix = contentId.split('/').first.trim();
      if (prefix.isNotEmpty) {
        return 'raw:$param=$value&$prefixParam=$prefix';
      }
    }

    return 'raw:$param=$value';
  }

  /// Whether a creator tap for [tagType] can actually be honored by the
  /// active source config. Creator rows use this to choose between a
  /// tappable pill and a non-tappable info pill — an unrouted creator
  /// must never dispatch (and never surface an error snackbar).
  ///
  /// Routed means: [resolve] succeeds AND either the query is adapter-
  /// inherent (`raw:` — explicit `tagQueryMapping` param, ehentai
  /// `f_search`) or the typed `<type>:` prefix has a usable scraper
  /// `<type>Search` pattern on a non-REST-primary source (mirrors the
  /// ContentByTag unsupported gate).
  bool canRouteCreatorTag({
    required String sourceId,
    required String tagName,
    String? tagId,
    String? tagType,
    String? tagSlug,
    String? contentId,
    Map<String, dynamic>? rawConfig,
    LoadedTagIdResolver? resolveTagIdFromLoadedContent,
  }) {
    final result = resolve(
      sourceId: sourceId,
      tagName: tagName,
      tagId: tagId,
      tagType: tagType,
      tagSlug: tagSlug,
      contentId: contentId,
      rawConfig: rawConfig,
      resolveTagIdFromLoadedContent: resolveTagIdFromLoadedContent,
    );
    if (result.explicitMappingFailed || result.query.trim().isEmpty) {
      return false;
    }
    final query = result.query.trim();
    if (query.toLowerCase().startsWith('raw:')) {
      // Adapter-inherent only with a real param assignment
      // (`raw:param=value`); a bare `raw:` fragment dispatches nothing.
      final rawBody = query.substring(4);
      final eq = rawBody.indexOf('=');
      if (!(eq > 0 && eq < rawBody.length - 1)) return false;
      final sid = sourceId.trim().toLowerCase();
      if (sid == 'ehentai' || sid == 'nhentai') return true;
      final patterns = _asMap(_asMap(rawConfig?['scraper'])['urlPatterns']);
      // REST-primary sources dispatch raw params to the REST adapter:
      // a non-empty raw creator query selects the `search` template
      // (browse-only params then reroute to allGalleries), and the
      // adapter returns before raw processing when `search` is absent
      // — allGalleries alone never routes. Endpoint values normalize
      // like the adapter: string template, or object with `path`.
      final apiCfg = _asMap(rawConfig?['api']);
      final endpoints = _asMap(apiCfg['endpoints']);
      bool nonEmptyEndpoint(String key) {
        final v = endpoints[key];
        if (v is String) return v.trim().isNotEmpty;
        if (v is Map) {
          final path = v['path']?.toString().trim() ?? '';
          return path.isNotEmpty;
        }
        return false;
      }

      final restPrimary =
          apiCfg['enabled'] == true && !patterns.containsKey('home');
      if (restPrimary) {
        return nonEmptyEndpoint('search');
      }
      // Generic scraper raw dispatch still needs a usable selected
      // search pattern (patternKey override, else searchForm
      // urlPattern, else `search`) with a resolvable list block —
      // POST patterns reject a missing list config too.
      String? selectedKey;
      for (final pair in rawBody.split('&')) {
        final e = pair.indexOf('=');
        if (e > 0 && pair.substring(0, e).trim() == 'patternKey') {
          final v = pair.substring(e + 1).trim();
          if (v.isNotEmpty) selectedKey = v;
        }
      }
      selectedKey ??=
          _asMap(rawConfig?['searchForm'])['urlPattern'] as String? ??
          _asMap(_asMap(rawConfig?['scraper'])['searchForm'])['urlPattern']
              as String?;
      return _isUsableBrowsePattern(patterns, selectedKey ?? 'search');
    }
    final type = (tagType ?? '').toLowerCase().trim();
    if (sourceId.trim().toLowerCase() == 'hanime' &&
        type == 'studio' &&
        query.toLowerCase().startsWith('studio:')) {
      // Adapter-inherent like `raw:`: HanimeAdapter honors `studio:`
      // against the cached catalog, no scraper pattern required.
      return true;
    }
    if (type.isEmpty || !query.toLowerCase().startsWith('$type:')) {
      return true;
    }
    final scraper = _asMap(rawConfig?['scraper']);
    final urlPatterns = _asMap(scraper['urlPatterns']);
    final apiCfg = _asMap(rawConfig?['api']);
    final restPrimary =
        apiCfg['enabled'] == true && !urlPatterns.containsKey('home');
    if (restPrimary) return false;
    return _isUsableBrowsePattern(urlPatterns, '${type}Search');
  }

  /// Mirrors the scraper browse adapter: a pattern is only routable
  /// when it resolves to a non-empty URL template AND a list block
  /// (directly or via the bounded `inherits` walk). URL-only, empty,
  /// or list-less patterns dispatch nothing in the adapter, so they
  /// must not mark a creator pill tappable.
  bool _isUsableBrowsePattern(Map<String, dynamic> urlPatterns, String key) {
    final entry = urlPatterns[key];
    if (entry is! Map) return false;
    final url = entry['url'];
    if (url is! String || url.trim().isEmpty) return false;
    final transform = entry['tagTransform'];
    if (transform != null && transform is! String) return false;
    if (_listBlockUsable(entry['list'])) return true;
    final seen = <String>{key};
    Object? parent = entry['inherits'];
    var depth = 0;
    while (parent is String && depth < 16 && seen.add(parent)) {
      final ancestor = urlPatterns[parent];
      if (ancestor is Map && _listBlockUsable(ancestor['list'])) return true;
      parent = ancestor is Map ? ancestor['inherits'] : null;
      depth++;
    }
    return false;
  }

  /// A list block only yields items with a DOM container selector or a
  /// script-JSON extraction config (the adapter's two list paths);
  /// an empty/marker list map parses nothing.
  bool _listBlockUsable(Object? list) {
    if (list is! Map) return false;
    final container = list['container'];
    if (container is String && container.trim().isNotEmpty) return true;
    final scriptJson = list['scriptJson'];
    return scriptJson is Map && scriptJson.isNotEmpty;
  }

  String? _buildNhentaiTagQuery({
    required String tagName,
    String? tagId,
    String? tagType,
  }) {
    final numericTagId = (tagId ?? '').trim();
    if (numericTagId.isNotEmpty && int.tryParse(numericTagId) != null) {
      return 'raw:tag_id=$numericTagId';
    }

    var value = tagName.toLowerCase().replaceAll(' ', '-');
    if (tagId != null && int.tryParse(tagId) == null) {
      value = tagId;
    }

    final normalizedType = tagType?.toLowerCase();
    if (normalizedType != null &&
        !const {'tag', 'category'}.contains(normalizedType)) {
      return '$normalizedType:$value';
    }

    return value;
  }

  String? _buildGenreQuery({
    required Map<String, dynamic> navigation,
    required Map<String, dynamic>? rawConfig,
    required String tagName,
    required String? tagId,
    required String? tagType,
    String? tagSlug,
  }) {
    final scraper = _asMap(rawConfig?['scraper']);
    final urlPatterns = _asMap(scraper['urlPatterns']);

    final normalizedTagType = (tagType ?? '').toLowerCase().trim();

    // Typed taxonomy taps go straight to their own archive route —
    // never through genreSearch. Without this, hentai4free `tag`,
    // `author`, `artist` taps all landed on /hentai-genre/ because the
    // config has no `navigation` block and the genre fallback claimed
    // every genre-like type.
    const directRoutes = {
      'tag': 'tagSearch',
      'author': 'authorSearch',
      'artist': 'artistSearch',
      'uploader': 'uploaderSearch',
      'studio': 'studioSearch',
    };
    // REST-primary sources dispatch search to the REST adapter, which
    // cannot honor scraper creator patterns — never emit a typed
    // creator query for them (mirrors generic_http_source dispatch).
    final apiCfg = _asMap(rawConfig?['api']);
    final restPrimary =
        apiCfg['enabled'] == true && !urlPatterns.containsKey('home');
    if (restPrimary &&
        const {
          'author',
          'artist',
          'uploader',
          'studio',
        }.contains(normalizedTagType)) {
      return null;
    }
    bool preservesRawTag(String patternKey) {
      final pattern = _asMap(urlPatterns[patternKey]);
      final rawTransform = pattern['tagTransform'];
      final transform = rawTransform is String ? rawTransform.trim() : '';
      return transform == 'urlEncode' || transform == 'base64';
    }

    // REST taxonomy routes (`api.endpoints.genreSearch`/`tagSearch`) count
    // for hybrid REST-primary sources whose scraper block has no taxonomy
    // pattern (mirrors ContentByTagScreen.hasTagRouteForConfig). Endpoint
    // values normalize like the adapter: string template, or {path} map.
    final apiEndpoints = _asMap(apiCfg['endpoints']);
    bool apiEndpointUsable(String key) {
      final v = apiEndpoints[key];
      if (v is String) return v.trim().isNotEmpty;
      if (v is Map) return (v['path']?.toString().trim() ?? '').isNotEmpty;
      return false;
    }

    bool apiEndpointPreservesCase(String key) {
      final v = apiEndpoints[key];
      return v is Map && v['preserveCase'] == true;
    }

    // Config-declared exact-case taxonomy names (detail field
    // `preserveCase: true`, e.g. genres extracted with exact display-name
    // casing). The REST taxonomy endpoints of such sources require the
    // display name verbatim — a lowercased/hyphenated slug matches nothing.
    bool detailFieldPreservesCase() {
      final selectors = _asMap(scraper['selectors']);
      final detail = _asMap(selectors['detail']);
      final fields = _asMap(detail['fields']);
      for (final field in fields.values) {
        if (field is Map && field['preserveCase'] == true) return true;
      }
      return false;
    }

    final detailPreservesCase = detailFieldPreservesCase();
    final restPreservesCase =
        detailPreservesCase ||
        apiEndpointPreservesCase('genreSearch') ||
        apiEndpointPreservesCase('tagSearch');

    String formatTagSlug(String rawName, {required bool preserveRaw}) {
      // Source slug wins over numeric-id slugification (CJK display names
      // do not round-trip); numeric ids remain for raw mappings above.
      final slugCandidate = tagSlug?.trim() ?? '';
      final candidate = slugCandidate.isNotEmpty
          ? slugCandidate
          : (tagId != null &&
                tagId.trim().isNotEmpty &&
                int.tryParse(tagId.trim()) == null)
          ? tagId.trim()
          : rawName.trim();
      if (preserveRaw) return candidate;
      // A config-declared preserveCase detail field keeps its href slug
      // verbatim (case included) instead of lowercasing it.
      if (detailPreservesCase && slugCandidate.isNotEmpty) {
        return candidate;
      }
      return candidate
          .toLowerCase()
          .replaceAll(RegExp(r'\s+'), '-')
          .replaceAll(RegExp(r'-+'), '-')
          .replaceAll(RegExp(r'^-|-$'), '');
    }

    final directPattern = directRoutes[normalizedTagType];
    if (directPattern != null && urlPatterns.containsKey(directPattern)) {
      final slug = formatTagSlug(
        tagName,
        preserveRaw: preservesRawTag(directPattern),
      );
      return '$normalizedTagType:$slug';
    }

    // REST-only direct route (tag type via `api.endpoints.tagSearch`):
    // preserveCase configs send the exact display name; others slugify.
    // Creator types never route through REST endpoints (see gate above).
    if (directPattern == 'tagSearch' && apiEndpointUsable('tagSearch')) {
      final value = restPreservesCase
          ? tagName.trim()
          : formatTagSlug(tagName, preserveRaw: false);
      if (value.isNotEmpty) return '$normalizedTagType:$value';
    }

    // Creator types without their own archive never become genre
    // queries, even when navigation.genreTagType names the creator type.
    if (const {
      'author',
      'artist',
      'uploader',
      'studio',
    }.contains(normalizedTagType)) {
      return null;
    }

    final hasGenreSearch = urlPatterns.containsKey('genreSearch');

    final genrePrefix = (navigation['genreQueryPrefix'] as String? ?? 'genre:')
        .trim();
    final tagPrefix = (navigation['tagQueryPrefix'] as String? ?? '').trim();
    final genreTagType = (navigation['genreTagType'] as String? ?? 'genre')
        .trim()
        .toLowerCase();

    final isGenreLikeTag =
        normalizedTagType.isEmpty ||
        normalizedTagType == 'tag' ||
        normalizedTagType == genreTagType;

    if (!isGenreLikeTag) {
      return null;
    }

    // REST-only genre route (hybrid sources): no scraper genreSearch
    // pattern, but `api.endpoints.genreSearch`/`tagSearch` exists. The
    // href slug is meaningless to the REST endpoint — preserveCase
    // configs send the exact display name, others the slugified name.
    if (!hasGenreSearch &&
        (apiEndpointUsable('genreSearch') || apiEndpointUsable('tagSearch'))) {
      final value = restPreservesCase
          ? tagName.trim()
          : formatTagSlug(tagName, preserveRaw: false);
      if (value.isEmpty) return null;
      return '$genrePrefix$value';
    }

    if (!hasGenreSearch) {
      return null;
    }

    final targetPattern =
        (tagPrefix.isNotEmpty &&
            normalizedTagType.isNotEmpty &&
            normalizedTagType != genreTagType &&
            urlPatterns.containsKey('tagSearch'))
        ? 'tagSearch'
        : 'genreSearch';
    final slug = formatTagSlug(
      tagName,
      preserveRaw: preservesRawTag(targetPattern),
    );

    final actualPrefix =
        (tagPrefix.isNotEmpty &&
            normalizedTagType.isNotEmpty &&
            normalizedTagType != genreTagType)
        ? tagPrefix
        : genrePrefix;

    return '$actualPrefix$slug';
  }

  String _quoteEhentaiSearchValue(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      return '';
    }

    if (!trimmed.contains(' ') && !trimmed.contains('"')) {
      return trimmed;
    }

    final escaped = trimmed.replaceAll('"', r'\"');
    return '"$escaped"';
  }

  String? _buildEhentaiTagQuery({
    required String tagName,
    String? tagId,
    String? tagType,
  }) {
    final normalizedType = (tagType ?? '').toLowerCase().trim();
    final slug = (tagId ?? '').trim();
    final name = tagName.trim();

    if (normalizedType == 'uploader' && name.isNotEmpty) {
      return 'raw:f_search=uploader:${_quoteEhentaiSearchValue(name)}';
    }

    if (slug.contains(':')) {
      final separatorIndex = slug.indexOf(':');
      final namespace = slug.substring(0, separatorIndex).trim();
      final value = slug.substring(separatorIndex + 1).trim();
      if (namespace.isNotEmpty && value.isNotEmpty) {
        return 'raw:f_search=$namespace:${_quoteEhentaiSearchValue(value)}';
      }
    }

    if (normalizedType.isNotEmpty &&
        !const {'tag', 'category'}.contains(normalizedType) &&
        name.isNotEmpty) {
      return 'raw:f_search=$normalizedType:${_quoteEhentaiSearchValue(name)}';
    }

    return null;
  }

  Map<String, dynamic> _asMap(dynamic value) {
    if (value is Map<String, dynamic>) {
      return value;
    }
    if (value is Map) {
      return value.map((key, entry) => MapEntry(key.toString(), entry));
    }
    return <String, dynamic>{};
  }
}
