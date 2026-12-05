part of 'generic_rest_adapter.dart';

// Detail / related / comment helpers: new-schema detail, batched related
// fetch, field extraction, tags, chapters and image URL templates.
extension _GenericRestDetail on GenericRestAdapter {
  // Batch two-phase related (see config `api.related.batch`):
  //   Phase 1  — fetch `/manga/{id}/recommendation` (wrapper with target ids)
  //   Phase 2  — fetch `/manga?ids[]=...&includes[]=cover_art&...` resolving
  //              the recommended manga in a single multi-value request, parsed
  //              with the source's list fields (cover via coverBuilder),
  //              reordered back to the phase-1 (score) id order.
  Future<List<Content>> _fetchRelatedBatch(
    String contentId,
    Map<String, dynamic> rawConfig,
    Map<String, dynamic> api,
    Map<String, dynamic> batch, {
    CancelToken? cancelToken,
  }) async {
    final idEndpoint = _getEndpointPath(batch['idEndpoint']);
    if (idEndpoint.isEmpty) return const [];
    final idItems = batch['idItems'] as String?;
    if (idItems == null || idItems.isEmpty) return const [];
    final idField = batch['idField'] as Map<String, dynamic>?;
    if (idField == null) return const [];

    // ── Phase 1: resolve ordered, de-duplicated target ids ───────────────
    final orderedIds = <String>[];
    try {
      final idUrl = _urlBuilder.buildDetailUrl(idEndpoint, contentId);
      await _prepareRequest(rawConfig, referer: _getBaseUrl(rawConfig));
      _logger.d('$_sourceId REST related (batch phase1): $idUrl');
      final response = await _executeRequest<dynamic>(
        () => _dio.get<dynamic>(idUrl, cancelToken: cancelToken),
      );
      final data = response.data is String
          ? jsonDecode(response.data as String)
          : response.data;
      final rawItems = _parser.extractItems(
        data,
        FieldSelector(selector: idItems),
      );
      final idSelector = FieldSelector.fromMap(idField);
      final seen = <String>{};
      for (final item in rawItems) {
        final ids = _parser.extractList(item, idSelector);
        for (final raw in ids) {
          final id = raw.toString().trim();
          if (id.isNotEmpty && id != contentId && seen.add(id)) {
            orderedIds.add(id);
          }
        }
      }
    } catch (e) {
      if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
      _logger.w(
        '$_sourceId: related batch phase1 failed for $contentId',
        error: e,
      );
      return const [];
    }

    // Graceful degradation: nothing to resolve → no phase-2 request.
    if (orderedIds.isEmpty) return const [];

    // ── Phase 2: batch detail via ids[] ──────────────────────────────────
    final itemsEndpoint = _getEndpointPath(batch['itemsEndpoint']);
    if (itemsEndpoint.isEmpty) return const [];
    final itemsPath = batch['items'] as String?;
    if (itemsPath == null || itemsPath.isEmpty) return const [];

    // `{ids}` → repeated `ids[]=id&ids[]=id…` (relative to `api.list.fields`).
    final fieldsConfig = _resolveBatchFields(batch['fields'], rawConfig);
    if (fieldsConfig.isEmpty) return const [];

    final idsSegment = orderedIds.join('&ids[]=');
    final itemsUrl = _urlBuilder.resolve(
      itemsEndpoint.replaceAll('{ids}', idsSegment),
      const {},
    );

    try {
      await _prepareRequest(rawConfig, referer: _getBaseUrl(rawConfig));
      _logger.d('$_sourceId REST related (batch phase2): $itemsUrl');
      final response = await _executeRequest<dynamic>(
        () => _dio.get<dynamic>(itemsUrl, cancelToken: cancelToken),
      );
      final data = response.data is String
          ? jsonDecode(response.data as String)
          : response.data;
      final rawItems = _parser.extractItems(
        data,
        FieldSelector(selector: itemsPath),
      );
      final byId = <String, Content>{};
      for (final item in rawItems) {
        final fields = _extractRestFields(item, fieldsConfig);
        final mapped = GenericContentMapper.toListItem(
          fields,
          sourceId: _sourceId,
        );
        final content = _applyDefaultLanguageIfMissing(mapped, rawConfig);
        if (content.id.isNotEmpty) {
          byId[content.id] = content;
        }
      }
      // Preserve phase-1 (score) order; drop ids the phase-2 response omitted.
      final result = <Content>[];
      for (final id in orderedIds) {
        final content = byId[id];
        if (content != null) result.add(content);
      }
      return result;
    } catch (e) {
      if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
      _logger.w(
        '$_sourceId: related batch phase2 failed for $contentId',
        error: e,
      );
      return const [];
    }
  }

  // Resolves `api.related.batch.fields`, supporting the `"@list.fields"`
  // reference token that reuses the source's `api.list.fields` block.
  Map<String, dynamic> _resolveBatchFields(
    dynamic fieldsDef,
    Map<String, dynamic> rawConfig,
  ) {
    if (fieldsDef is Map<String, dynamic>) return fieldsDef;
    if (fieldsDef is String) {
      final token = fieldsDef.trim();
      if (token.startsWith('@')) {
        var cursor = rawConfig['api'];
        for (final part in token.substring(1).split('.')) {
          if (cursor is Map && cursor[part] is Map) {
            cursor = cursor[part];
          } else {
            return const {};
          }
        }
        return (cursor as Map<String, dynamic>?) ?? const {};
      }
    }
    return const {};
  }

  Future<AdapterDetailResult> _fetchDetailNewSchema(
    String contentId,
    Map<String, dynamic> rawConfig,
    Map<String, dynamic> api,
    Map<String, dynamic> apiDetail, {
    CancelToken? cancelToken,
  }) async {
    final rawEndpoints = (api['endpoints'] as Map<String, dynamic>?) ?? {};
    final endpoints = <String, String>{
      for (final e in rawEndpoints.entries) e.key: _getEndpointPath(e.value),
    };
    final template = endpoints['detail'] ?? endpoints['galleryDetail'] ?? '';
    if (template.isEmpty) {
      _logger.w('$_sourceId (new schema): no detail endpoint configured');
      return AdapterDetailResult(
        content: _emptyContent(contentId),
        imageUrls: [],
      );
    }

    // When this source composes chapter IDs as "{parentSlug}/{chapterIndex}"
    // (i.e., `detail.chapters.composeIdWithContentId == true`), the detail
    // endpoint must only receive the parent slug — not the full composite ID.
    // Example: contentId = "doctors-rebirth/234" but the detail path is
    // "/series/{id}" → would build "/series/doctors-rebirth/234" (404).
    // Fix: strip the chapter part so the URL becomes "/series/doctors-rebirth".
    final chaptersCfg = apiDetail['chapters'] as Map<String, dynamic>?;
    final usesCompositeChapterIds =
        chaptersCfg?['composeIdWithContentId'] == true;
    final idForDetail = (usesCompositeChapterIds && contentId.contains('/'))
        ? contentId.substring(0, contentId.indexOf('/'))
        : contentId;

    final url = _urlBuilder.buildDetailUrl(template, idForDetail);
    final detailUrl = _applyLanguagePlaceholder(url, rawConfig);
    _logger.d(
      '$_sourceId REST [new schema] detail: $detailUrl'
      '${idForDetail != contentId ? ' (stripped chapter from "$contentId" → "$idForDetail")' : ''}',
    );

    try {
      await _prepareRequest(rawConfig, referer: _getBaseUrl(rawConfig));
      final response = await _executeRequest<dynamic>(
        () => _dio.get<dynamic>(detailUrl, cancelToken: cancelToken),
      );
      final data = response.data is String
          ? jsonDecode(response.data as String)
          : response.data;

      final fieldsConfig = (apiDetail['fields'] as Map<String, dynamic>?) ?? {};
      final fields = _extractRestFields(data, fieldsConfig);

      // Enrich tags/artists from configurable relationship mapping so UI chips
      // can carry stable IDs (e.g., UUID for authorOrArtist navigation).
      _applyConfiguredTagRelationsToFields(
        data: data,
        rawConfig: rawConfig,
        fields: fields,
      );

      // Optional statistics enrichment (e.g., MangaDex follows count).
      final statsCfg = api['statistics'] as Map<String, dynamic>?;
      if (statsCfg != null) {
        final followsEndpoint = statsCfg['followsEndpoint'] as String?;
        if (followsEndpoint != null && followsEndpoint.isNotEmpty) {
          final baseApiUrl = _getBaseUrl(rawConfig);
          final fullPath = followsEndpoint.startsWith('/')
              ? followsEndpoint
              : '/$followsEndpoint';
          final statsUrl =
              '$baseApiUrl${fullPath.replaceAll('{id}', contentId)}';

          try {
            final statsRes = await _executeRequest<dynamic>(
              () => _dio.get<dynamic>(statsUrl, cancelToken: cancelToken),
            );
            final statsData = statsRes.data is String
                ? jsonDecode(statsRes.data as String)
                : statsRes.data;

            final followsPath = statsCfg['followsPath'] as String?;
            final follows = _extractIntByPath(
              statsData,
              followsPath,
              dynamicId: contentId,
            );
            if (follows != null) {
              fields['favorites'] = follows;
            }
          } catch (e) {
            if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
            _logger.w('$_sourceId detail statistics fetch failed: $e');
          }
        }
      }

      // Image URLs
      List<String> imageUrls = const [];
      final imagesCfg = apiDetail['images'] as Map<String, dynamic>?;
      if (imagesCfg != null) {
        imageUrls = _buildImageUrlsFromTemplate(data, imagesCfg);
      }

      // Chapters
      List<Chapter>? chapters;
      // chaptersCfg is already declared above (used to detect composite IDs)
      if (chaptersCfg != null) {
        final chapterEndpoint = chaptersCfg['endpoint'] as String?;
        final itemsSelector = chaptersCfg['items'] as String?;

        if (chapterEndpoint != null) {
          // Fetch chapters from separate endpoint (existing behavior)
          final baseApiUrl = _getBaseUrl(rawConfig);
          final fullPath = chapterEndpoint.startsWith('/')
              ? chapterEndpoint
              : '/$chapterEndpoint';
          // Use idForDetail (parent slug) for chapter URL – the raw contentId
          // may be composite ("slug/234") which would yield an invalid URL.
          var chapterUrl =
              '$baseApiUrl${fullPath.replaceAll('{id}', idForDetail)}';
          chapterUrl = _applyLanguagePlaceholder(chapterUrl, rawConfig);
          final chapterQueryRules =
              (api['queryRules'] as Map<String, dynamic>?)?['chapters']
                  as Map<String, dynamic>?;
          chapterUrl = _applyQueryRules(chapterUrl, chapterQueryRules);

          // Inject translatedLanguage[] from availableTranslatedLanguages so
          // only one language is fetched initially. The chips in the UI read
          // from availableTranslatedLanguages (from manga detail), not chapters.
          if (!chapterUrl.contains('{language}')) {
            final availLangs = fields['availableTranslatedLanguages'];
            String? lang;
            if (availLangs is List) {
              lang = availLangs.cast<String>().firstWhere(
                (l) => l == 'en',
                orElse: () =>
                    availLangs.isNotEmpty ? availLangs.first.toString() : '',
              );
            }
            lang = (lang != null && lang.isNotEmpty && lang != 'unknown')
                ? lang
                : _resolveLanguageCode(
                    defaultLanguage: rawConfig['defaultLanguage'] as String?,
                  );
            chapterUrl = _replaceMultiValueParam(
              chapterUrl,
              paramName: 'translatedLanguage[]',
              values: [lang],
            );
          }

          try {
            if (itemsSelector != null) {
              final cFields =
                  (chaptersCfg['fields'] as Map<String, dynamic>?) ?? {};
              final fallbackFields =
                  (chaptersCfg['fallbackFields'] as Map<String, dynamic>?);
              chapters = await _fetchChapters(
                chapterUrl,
                itemsSelector: itemsSelector,
                cFields: cFields,
                rawConfig: rawConfig,
                fallbackFields: fallbackFields,
                autoPaginate: chaptersCfg['autoPaginate'] != false,
                cancelToken: cancelToken,
              );
              chapters = _composeChapterIdsWithContentId(
                chapters,
                chaptersCfg: chaptersCfg,
                contentId: idForDetail,
              );
            }
          } catch (e) {
            if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
            _logger.w('$_sourceId detail chapters fetch failed: $e');
          }
        } else if (itemsSelector != null) {
          // Parse chapters inline from detail response (NEW: for sources like DoujinDesu v2)
          try {
            final cFields =
                (chaptersCfg['fields'] as Map<String, dynamic>?) ?? {};
            chapters = _parseChaptersInline(
              data,
              contentId: contentId,
              itemsSelector: itemsSelector,
              cFields: cFields,
              rawConfig: rawConfig,
            );
            if (chapters != null) {
              chapters = _composeChapterIdsWithContentId(
                chapters,
                chaptersCfg: chaptersCfg,
                contentId: idForDetail,
              );
            }
            _logger.d(
              '$_sourceId: Parsed ${chapters?.length ?? 0} chapters inline from detail response',
            );
          } catch (e) {
            _logger.w('$_sourceId detail inline chapters parse failed: $e');
          }
        }
      }

      // Volumes
      final volumesCfg = apiDetail['volumes'] as Map<String, dynamic>?;
      if (volumesCfg != null) {
        final volEndpoint = volumesCfg['endpoint'] as String?;
        final volItemsSelector = volumesCfg['items'] as String?;
        if (volEndpoint != null && volItemsSelector != null) {
          final baseApiUrl = _getBaseUrl(rawConfig);
          final fullPath = volEndpoint.startsWith('/')
              ? volEndpoint
              : '/$volEndpoint';
          var volUrl = '$baseApiUrl${fullPath.replaceAll('{id}', idForDetail)}';
          volUrl = _applyLanguagePlaceholder(volUrl, rawConfig);

          try {
            final vFields =
                (volumesCfg['fields'] as Map<String, dynamic>?) ?? {};
            final fallbackFields =
                (volumesCfg['fallbackFields'] as Map<String, dynamic>?);
            var volumes = await _fetchChapters(
              volUrl,
              itemsSelector: volItemsSelector,
              cFields: vFields,
              rawConfig: rawConfig,
              fallbackFields: fallbackFields,
              autoPaginate: volumesCfg['autoPaginate'] != false,
              cancelToken: cancelToken,
            );
            volumes = _composeChapterIdsWithContentId(
              volumes,
              chaptersCfg: volumesCfg,
              contentId: idForDetail,
            );
            chapters = [...(chapters ?? []), ...volumes];
          } catch (e) {
            if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
            _logger.w('$_sourceId detail volumes fetch failed: $e');
          }
        }
      }

      final content = GenericContentMapper.toDetail(
        idForDetail,
        fields,
        sourceId: _sourceId,
        imageUrls: imageUrls,
        chapters: chapters,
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
      _logger.e(
        '$_sourceId REST new schema detail failed for $contentId',
        error: e,
      );
      return AdapterDetailResult(
        content: _emptyContent(contentId),
        imageUrls: [],
      );
    }
  }

  // Extract all `fields` from a JSON [data] object according to `fieldsConfig`.
  ///
  // Field def types:
  // - default (`path`)  — JSONPath scalar (or list if `multi: true`)
  // - `tagObjects`      — extract list of tag Maps and store as `tagObjects`
  //   key so [GenericContentMapper] can split by type.
  // - `coverBuilder`    — build cover URL via template (same as old adapter).
  Map<String, dynamic> _extractRestFields(
    dynamic data,
    Map<String, dynamic> fieldsConfig,
  ) {
    final result = <String, dynamic>{};
    for (final entry in fieldsConfig.entries) {
      final fieldName = entry.key;
      final def = entry.value;
      if (def is! Map<String, dynamic>) continue;

      final type = def['type'] as String? ?? 'path';
      final path = def['selector'] as String? ?? def['path'] as String? ?? '';

      switch (type) {
        case 'tagObjects':
          if (path.isNotEmpty) {
            final rawObjs = _parser.extractItems(
              data,
              FieldSelector(selector: path),
            );
            // Support field remapping via `fields` config (e.g., API returns
            // `tag_name` but mapper expects `name`).
            final fieldMap = (def['fields'] as Map<String, dynamic>?)
                ?.cast<String, Map<String, dynamic>>();
            if (fieldMap != null && fieldMap.isNotEmpty) {
              final objs = rawObjs.map((obj) {
                final mapped = <String, dynamic>{};
                for (final entry in fieldMap.entries) {
                  final srcSel = entry.value['selector'] as String? ?? '';
                  if (srcSel.isNotEmpty) {
                    // Use extractRaw to preserve original types (int for IDs).
                    final raw = _parser.extractRaw(
                      obj,
                      FieldSelector(selector: srcSel),
                    );
                    if (raw != null) {
                      // Flatten single-element lists.
                      if (raw is List && raw.length == 1) {
                        mapped[entry.key] = raw.first;
                      } else {
                        mapped[entry.key] = raw;
                      }
                    }
                  }
                }
                return mapped;
              }).toList();
              result['tagObjects'] = objs;
            } else {
              result['tagObjects'] = rawObjs;
            }
          }
          break;

        case 'coverBuilder':
          result[fieldName] = _buildCoverUrl(data, def, null) ?? '';
          break;

        default:
          if (def.containsKey('value')) {
            result[fieldName] = def['value'];
            break;
          }
          if (path.isEmpty) continue;
          final multi = def['multi'] as bool? ?? false;
          final sel = FieldSelector.fromMap(def);
          if (multi) {
            result[fieldName] = _parser.extractList(data, sel);
          } else {
            result[fieldName] = _parser.extractRaw(data, sel);
          }

          // Support field composition: compose `id` from `$.id` + `$.key`.
          // Config: `"id": { "selector": "$.id", "composeWith": { "field": "key", "joiner": "/" } }`
          final composeWith = def['composeWith'] as Map<String, dynamic>?;
          if (composeWith != null) {
            final sourceField = composeWith['field'] as String? ?? '';
            final joiner = composeWith['joiner'] as String? ?? '/';
            if (sourceField.isNotEmpty) {
              final sourceDef = fieldsConfig[sourceField];
              if (sourceDef is Map<String, dynamic>) {
                final sourceSel = FieldSelector.fromMap(sourceDef);
                final sourceValue = _parser.extractString(data, sourceSel);
                if (sourceValue != null && sourceValue.isNotEmpty) {
                  final baseValue = (result[fieldName]?.toString() ?? '');
                  if (baseValue.isNotEmpty) {
                    result[fieldName] = '$baseValue$joiner$sourceValue';
                  }
                }
              }
            }
          }

          break;
      }
    }
    return result;
  }

  // Extract a scalar string from [data] using a field def `{path: "…"}`.
  String? _extractRestScalar(dynamic data, dynamic fieldDef) {
    if (fieldDef == null) return null;
    if (fieldDef is Map && fieldDef.containsKey('value')) {
      return fieldDef['value']?.toString();
    }
    final path = _extractJsonSelector(fieldDef);
    if (path.isEmpty) return null;
    return _parser.extractString(data, FieldSelector(selector: path));
  }

  List<Comment> _parseCommentList(
    dynamic data,
    Map<String, dynamic> selectors,
    Map<String, dynamic> rawConfig,
  ) {
    final commentsSelector = _selectorOrNull(selectors, 'comments');
    if (commentsSelector == null) return const [];

    final baseUrl = _getBaseUrl(rawConfig);
    final avatarBaseUrl = rawConfig['avatarBaseUrl'] as String? ?? baseUrl;
    final items = _parser.extractItems(data, commentsSelector);
    return items
        .map((item) => _parseComment(item, selectors, avatarBaseUrl))
        .toList();
  }

  Comment _parseComment(
    Map<String, dynamic> item,
    Map<String, dynamic> selectors, [
    String? baseUrl,
  ]) {
    final id = _extract(item, selectors, 'commentId') ?? '';
    final username =
        _extract(item, selectors, 'commentUsername') ?? 'Anonymous';
    final body = _extract(item, selectors, 'commentBody') ?? '';
    final rawAvatarUrl = _extract(item, selectors, 'commentAvatarUrl');
    final avatarUrl = _resolveAvatarUrl(rawAvatarUrl, baseUrl);
    _logger.t(
      '$_sourceId comment avatar: raw=$rawAvatarUrl → resolved=$avatarUrl',
    );
    final postDateStr = _extract(item, selectors, 'commentPostDate');

    DateTime? postDate;
    if (postDateStr != null) {
      // Unix timestamp (seconds)
      final timestamp = int.tryParse(postDateStr);
      if (timestamp != null) {
        postDate = DateTime.fromMillisecondsSinceEpoch(timestamp * 1000);
      }
    }

    return Comment(
      id: id,
      username: username,
      body: body,
      avatarUrl: avatarUrl,
      postDate: postDate,
    );
  }

  Content _parseDetail(
    String contentId,
    dynamic data,
    Map<String, dynamic> selectors,
    Map<String, dynamic> rawConfig,
    List<String> imageUrls,
  ) {
    final id = _extract(data, selectors, 'id') ?? contentId;
    final title =
        _extract(data, selectors, 'detailTitle') ??
        _extract(data, selectors, 'title') ??
        extractNhentaiV2DetailTitle(data, sourceId: _sourceId);
    final mediaId = _extract(data, selectors, 'mediaId');
    final coverUrl =
        _extractResolvedAsset(
          data,
          selectors,
          key: 'detailCoverPath',
          rawConfig: rawConfig,
          hostKey: 'thumbnail',
        ) ??
        _extractResolvedAsset(
          data,
          selectors,
          key: 'detailThumbnailPath',
          rawConfig: rawConfig,
          hostKey: 'thumbnail',
        ) ??
        resolveNhentaiV2CoverUrl(data, sourceId: _sourceId) ??
        _extract(data, selectors, 'thumbnail') ??
        _extract(data, selectors, 'coverUrl') ??
        _buildCoverUrl(data, selectors, mediaId) ??
        (imageUrls.isNotEmpty ? imageUrls.first : '');

    // If the source puts ALL metadata (artists, characters, etc.) into a
    // single `tags[]` array differentiated by a `type` field (e.g. nhentai),
    // the config can declare a `tagObjects` selector pointing to that array.
    // The adapter will parse full objects and split by type, preserving id/count.
    final tagObjectsSel = _selectorOrNull(selectors, 'tagObjects');
    late List<Tag> tags;
    late List<String> artistsRaw;
    late List<String> charactersRaw;
    late List<String> parodiesRaw;
    late List<String> groupsRaw;
    String? splitLanguage;

    if (tagObjectsSel != null) {
      final split = _parseTagObjects(data, tagObjectsSel);
      tags = split.tags;
      artistsRaw = split.artists;
      charactersRaw = split.characters;
      parodiesRaw = split.parodies;
      groupsRaw = split.groups;
      splitLanguage = split.language.isNotEmpty ? split.language : null;
    } else {
      final tagsRaw = _parser.extractList(
        data,
        _selectorOrDefault(
          selectors,
          'tags',
          const FieldSelector(selector: r'$.tags[*].name'),
        ),
      );
      tags = _stringsToTags(tagsRaw, 'tag');
      artistsRaw = _parser.extractList(
        data,
        _selectorOrDefault(
          selectors,
          'artists',
          const FieldSelector(selector: r'$.artists[*].name'),
        ),
      );
      charactersRaw = _parser.extractList(
        data,
        _selectorOrDefault(
          selectors,
          'characters',
          const FieldSelector(selector: r'$.characters[*].name'),
        ),
      );
      parodiesRaw = _parser.extractList(
        data,
        _selectorOrDefault(
          selectors,
          'parodies',
          const FieldSelector(selector: r'$.parodies[*].name'),
        ),
      );
      groupsRaw = _parser.extractList(
        data,
        _selectorOrDefault(
          selectors,
          'groups',
          const FieldSelector(selector: r'$.groups[*].name'),
        ),
      );

      _applyConfiguredTagRelations(
        data: data,
        rawConfig: rawConfig,
        tags: tags,
        artistsRaw: artistsRaw,
      );
    }

    final pageCountStr = _extract(data, selectors, 'pageCount');
    final pageCount = int.tryParse(pageCountStr ?? '') ?? imageUrls.length;
    final favoritesFromSelector = int.tryParse(
      _extract(data, selectors, 'favorites') ?? '',
    );
    final favoritesFromNhentai = (data is Map)
        ? int.tryParse(data['num_favorites']?.toString() ?? '')
        : null;
    final favorites = favoritesFromSelector ?? favoritesFromNhentai ?? 0;

    return Content(
      id: id,
      sourceId: _sourceId,
      title: title,
      coverUrl: coverUrl,
      tags: tags,
      artists: artistsRaw,
      characters: charactersRaw,
      parodies: parodiesRaw,
      groups: groupsRaw,
      language:
          splitLanguage ??
          _extractLanguage(data, selectors, rawConfig: rawConfig),
      pageCount: pageCount,
      imageUrls: imageUrls,
      uploadDate: _parseDate(_extract(data, selectors, 'uploadDate')),
      favorites: favorites,
      englishTitle:
          _extract(data, selectors, 'detailEnglishTitle') ??
          _extract(data, selectors, 'englishTitle') ??
          extractNhentaiV2Field(data, 'english', sourceId: _sourceId),
      japaneseTitle:
          _extract(data, selectors, 'detailJapaneseTitle') ??
          _extract(data, selectors, 'japaneseTitle') ??
          extractNhentaiV2Field(data, 'japanese', sourceId: _sourceId),
      mediaId: mediaId,
    );
  }

  // Convert raw string tag names to [Tag] entities with default values.
  List<Tag> _stringsToTags(List<String> names, String type) {
    return names
        .map((name) => Tag(id: 0, name: name, type: type, count: 0))
        .toList();
  }

  // Parse full tag objects from a selector that points to an array like
  // `[{"id":1,"name":"english","type":"language","count":12345}, …]`.
  ///
  // Splits the list by `type` field so callers can populate separate
  // entity fields (artists, characters, etc.) while keeping proper
  // id/count on the pure-tag entries.
  _TagSplit _parseTagObjects(dynamic data, FieldSelector selector) {
    final objects = _parser.extractItems(data, selector);
    final tags = <Tag>[];
    final artists = <String>[];
    final characters = <String>[];
    final parodies = <String>[];
    final groups = <String>[];
    final languages = <String>[];

    for (final obj in objects) {
      final name = obj['name']?.toString() ?? '';
      if (name.isEmpty) continue;
      final type =
          obj['type']?.toString() ?? obj['namespace']?.toString() ?? 'tag';
      final id = (obj['id'] as num?)?.toInt() ?? 0;
      final count = (obj['count'] as num?)?.toInt() ?? 0;
      final slugRaw = obj['slug'];
      final slug = slugRaw is String && slugRaw.trim().isNotEmpty
          ? slugRaw.trim()
          : null;
      final urlRaw = obj['url'];
      final url = urlRaw is String ? urlRaw.trim() : '';
      Tag makeTag() => Tag(
        id: id,
        name: name,
        type: type,
        count: count,
        slug: slug,
        url: url,
      );

      // Always add to tags list (preserves id/count/slug/url for display).
      // Also populate the typed string lists used by metadata section.
      switch (type) {
        case 'artist':
          artists.add(name);
          tags.add(makeTag());
        case 'character':
          characters.add(name);
          tags.add(makeTag());
        case 'parody':
          parodies.add(name);
          tags.add(makeTag());
        case 'group':
          groups.add(name);
          tags.add(makeTag());
        case 'language':
          if (name != 'translated') {
            languages.add(name);
            tags.add(makeTag());
          }
        default:
          // 'tag', 'category', any unknown type
          tags.add(makeTag());
      }
    }

    return _TagSplit(
      tags: tags,
      artists: artists,
      characters: characters,
      parodies: parodies,
      groups: groups,
      language: languages.isNotEmpty ? languages.first : '',
    );
  }

  // Parse a date string, defaulting to epoch on failure.
  DateTime _parseDate(String? raw) {
    if (raw == null) return DateTime.fromMillisecondsSinceEpoch(0);
    // Try unix timestamp (seconds)
    final seconds = int.tryParse(raw);
    if (seconds != null) {
      return DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
    }
    return DateTime.tryParse(raw) ?? DateTime.fromMillisecondsSinceEpoch(0);
  }

  String? _extract(dynamic data, Map<String, dynamic> selectors, String key) {
    final sel = _selectorOrNull(selectors, key);
    if (sel == null) return null;
    return _parser.extractString(data, sel);
  }

  // Extract language, skipping "translated" — matches native CommentModel.fromApi logic.
  // nhentai tags often include both the real language (e.g. "chinese") AND "translated",
  // so the plain JSONPath selector may return "translated" first depending on tag order.
  // This method uses extractList and picks the first non-"translated" value.
  String _extractLanguage(
    dynamic data,
    Map<String, dynamic> selectors, {
    Map<String, dynamic>? rawConfig,
  }) {
    final sel = _selectorOrNull(selectors, 'language');
    if (sel != null) {
      final values = _parser.extractList(data, sel);
      final language = values.firstWhere(
        (v) => v != 'translated',
        orElse: () => '',
      );
      if (language.isNotEmpty) return language;
    }

    final tagIdLanguage = _extractLanguageFromTagIds(
      data,
      selectors,
      rawConfig: rawConfig,
    );
    if (tagIdLanguage != null && tagIdLanguage.isNotEmpty) {
      return tagIdLanguage;
    }

    return 'unknown';
  }

  Content _applyDefaultLanguageIfMissing(
    Content content,
    Map<String, dynamic> rawConfig,
  ) {
    final language = content.language.trim().toLowerCase();
    if (language.isNotEmpty && language != 'unknown') {
      return content;
    }

    final defaultLanguage =
        (rawConfig['defaultLanguage'] as String?)?.trim().toLowerCase() ?? '';
    if (defaultLanguage.isEmpty || defaultLanguage == 'unknown') {
      return content;
    }

    return content.copyWith(language: defaultLanguage);
  }

  String? _extractLanguageFromTagIds(
    dynamic data,
    Map<String, dynamic> selectors, {
    Map<String, dynamic>? rawConfig,
  }) {
    final tagIdsSelector = _selectorOrNull(selectors, 'tagIds');
    if (tagIdsSelector == null) return null;

    final rawTagIds = _parser.extractList(data, tagIdsSelector);
    if (rawTagIds.isEmpty) return null;

    final rawLanguageTagMap =
        (rawConfig?['languageTagMap'] as Map<String, dynamic>?) ?? const {};
    if (rawLanguageTagMap.isEmpty) return null;

    final languageTagMap = <String, String>{};
    rawLanguageTagMap.forEach((key, value) {
      final normalizedKey = key.toString().trim();
      final normalizedValue = value.toString().trim();
      if (normalizedKey.isNotEmpty && normalizedValue.isNotEmpty) {
        languageTagMap[normalizedKey] = normalizedValue;
      }
    });
    if (languageTagMap.isEmpty) return null;

    for (final tagId in rawTagIds) {
      final normalizedTagId = tagId.toString().trim();
      if (normalizedTagId.isEmpty) continue;

      final language = languageTagMap[normalizedTagId] ?? '';
      if (language.isNotEmpty && language.toLowerCase() != 'translated') {
        return language;
      }
    }

    return null;
  }

  FieldSelector? _selectorOrNull(Map<String, dynamic> selectors, String key) {
    final raw = selectors[key];
    if (raw == null) return null;
    if (raw is String) return FieldSelector(selector: raw);
    if (raw is Map<String, dynamic>) return FieldSelector.fromMap(raw);
    return null;
  }

  FieldSelector _selectorOrDefault(
    Map<String, dynamic> selectors,
    String key,
    FieldSelector fallback,
  ) {
    return _selectorOrNull(selectors, key) ?? fallback;
  }

  // Extract string value from fields map, returning null if not found or empty.
  String? _str(Map<String, dynamic> fields, String key) {
    final value = fields[key];
    if (value == null) return null;
    final str = value.toString().trim();
    return str.isEmpty ? null : str;
  }

  Content _emptyContent(String id) => Content(
    id: id,
    sourceId: _sourceId,
    title: '',
    coverUrl: '',
    tags: const [],
    artists: const [],
    characters: const [],
    parodies: const [],
    groups: const [],
    language: 'unknown',
    pageCount: 0,
    imageUrls: const [],
    uploadDate: DateTime.fromMillisecondsSinceEpoch(0),
  );

  void _applyConfiguredTagRelationsToFields({
    required dynamic data,
    required Map<String, dynamic> rawConfig,
    required Map<String, dynamic> fields,
  }) {
    final currentTags = fields['tags'];
    final tags = <Tag>[];

    if (currentTags is List<Tag>) {
      tags.addAll(currentTags);
    } else if (currentTags is List) {
      tags.addAll(
        currentTags
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .map((name) => Tag(id: 0, name: name, type: 'tag', count: 0)),
      );
    }

    final artists = <String>[];
    final currentArtists = fields['artists'];
    if (currentArtists is List) {
      artists.addAll(
        currentArtists
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty),
      );
    }

    _applyConfiguredTagRelations(
      data: data,
      rawConfig: rawConfig,
      tags: tags,
      artistsRaw: artists,
    );

    fields['tags'] = tags;
    fields['artists'] = artists;
  }

  void _applyConfiguredTagRelations({
    required dynamic data,
    required Map<String, dynamic> rawConfig,
    required List<Tag> tags,
    required List<String> artistsRaw,
  }) {
    final api = rawConfig['api'] as Map<String, dynamic>?;
    final detail = api?['detail'] as Map<String, dynamic>?;
    final relationConfig = detail?['tagRelations'] as Map<String, dynamic>?;
    if (relationConfig == null) return;

    final globalSourcePath = relationConfig['sourcePath'] as String?;
    final mappings = relationConfig['mappings'] as List<dynamic>?;
    if (mappings == null) return;

    for (final rawMapping in mappings.whereType<Map<String, dynamic>>()) {
      final mappingSourcePath =
          rawMapping['sourcePath'] as String? ?? globalSourcePath;
      if (mappingSourcePath == null || mappingSourcePath.isEmpty) continue;

      final relations = _parser.extractItems(
        data,
        FieldSelector(selector: mappingSourcePath),
      );
      if (relations.isEmpty) continue;

      final relationType = (rawMapping['relationshipType'] as String? ?? '')
          .toLowerCase();
      final tagType = (rawMapping['tagType'] as String? ?? relationType)
          .trim()
          .toLowerCase();
      final namePath = (rawMapping['namePath'] as String? ?? 'attributes.name')
          .trim();
      final idPath = (rawMapping['idPath'] as String? ?? 'id').trim();
      final appendToArtists = rawMapping['appendToArtists'] == true;

      if (tagType.isEmpty) continue;

      for (final rel in relations.whereType<Map<String, dynamic>>()) {
        if (relationType.isNotEmpty) {
          final relType = (rel['type'] as String? ?? '').trim().toLowerCase();
          if (relType != relationType) continue;
        }

        final relName =
            _extractSimplePathValue(rel, namePath)?.toString().trim() ?? '';
        if (relName.isEmpty) continue;

        final relId =
            _extractSimplePathValue(rel, idPath)?.toString().trim() ?? '';
        final slug = relId.isEmpty ? null : relId;
        final numericId = int.tryParse(relId) ?? 0;

        if (appendToArtists && !artistsRaw.contains(relName)) {
          artistsRaw.add(relName);
        }

        final exists = tags.any(
          (t) =>
              t.type.toLowerCase() == tagType &&
              t.name.toLowerCase() == relName.toLowerCase(),
        );
        if (!exists) {
          tags.add(
            Tag(
              id: numericId,
              name: relName,
              type: tagType,
              count: 0,
              slug: slug,
            ),
          );
        }
      }
    }
  }

  // ── URL builder helpers ────────────────────────────────────────────────────

  // Build a cover/thumbnail URL for a list item using the `coverUrlBuilder`
  // config block. Returns null if the block is absent or required data is
  // missing.
  ///
  // Config shape:
  // ```json
  // "coverUrlBuilder": {
  //   "mediaIdSelector": "$.media_id",
  //   "coverExtSelector": "$.images.cover.t",
  //   "template": "https://t.nhentai.net/galleries/{mediaId}/cover.{ext}",
  //   "extensionMapping": { "j": "jpg", "p": "png", "g": "gif", "w": "webp" }
  // }
  // ```
  String? _buildCoverUrl(
    dynamic data,
    Map<String, dynamic> selectors,
    String? alreadyExtractedMediaId,
  ) {
    final builder = selectors.containsKey('mangaIdPath')
        ? selectors
        : selectors['coverUrlBuilder'] as Map<String, dynamic>?;
    if (builder == null) return null;

    final template = builder['template'] as String?;
    if (template == null) return null;

    if (builder.containsKey('mangaIdPath')) {
      final mangaIdSel = builder['mangaIdPath'] as String?;
      final filenameSel = builder['filenamePath'] as String?;

      final mangaId = mangaIdSel != null
          ? _parser.extractString(data, FieldSelector(selector: mangaIdSel))
          : alreadyExtractedMediaId;
      final filename = filenameSel != null
          ? _parser.extractString(data, FieldSelector(selector: filenameSel))
          : null;

      if (mangaId != null && filename != null) {
        return template
            .replaceAll('{mangaId}', mangaId)
            .replaceAll('{fileName}', filename);
      }
      return null;
    }

    // Resolve media_id
    final mediaIdSel = builder['mediaIdSelector'] as String?;
    final mediaId =
        alreadyExtractedMediaId ??
        (mediaIdSel != null
            ? _parser.extractString(data, FieldSelector(selector: mediaIdSel))
            : null);
    if (mediaId == null) return null;

    // Resolve extension
    final extSel = builder['coverExtSelector'] as String?;
    String ext = 'jpg'; // safe default
    if (extSel != null) {
      final extCode = _parser.extractString(
        data,
        FieldSelector(selector: extSel),
      );
      if (extCode != null) {
        final mapping = (builder['extensionMapping'] as Map<String, dynamic>?)
            ?.cast<String, String>();
        ext = mapping?[extCode] ?? ext;
      }
    }

    // Smart webp handling: some CDNs (like nhentai) convert originals to webp
    // and serve them with double extension (e.g., thumb.jpg.webp)
    // If preferWebpSuffix is true, append .webp to the resolved extension
    final preferWebp = builder['preferWebpSuffix'] as bool? ?? false;
    String finalUrl = template
        .replaceAll('{mediaId}', mediaId)
        .replaceAll('{ext}', ext);

    if (preferWebp && !finalUrl.endsWith('.webp')) {
      finalUrl = '$finalUrl.webp';
    }

    return finalUrl;
  }

  int? _extractIntByPath(dynamic data, String? path, {String? dynamicId}) {
    final value = _extractDynamicPathValue(data, path, dynamicId: dynamicId);
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }

  dynamic _extractDynamicPathValue(
    dynamic data,
    String? path, {
    String? dynamicId,
  }) {
    if (path == null || path.isEmpty) return null;

    if (path.contains('{id}') && dynamicId != null) {
      final normalized = path.replaceAll('{id}', dynamicId);
      return _extractSimplePathValue(data, normalized);
    }

    return _parser.extractRaw(data, FieldSelector(selector: path));
  }

  dynamic _extractSimplePathValue(dynamic data, String path) {
    var current = data;
    final normalized = path.trim().replaceFirst(r'$.', '');
    if (normalized.isEmpty) return null;

    final keys = normalized
        .split('.')
        .map((k) => k.replaceAll("'", '').replaceAll('"', '').trim())
        .where((k) => k.isNotEmpty)
        .toList();

    for (final key in keys) {
      if (current is Map<String, dynamic>) {
        current = current[key];
      } else if (current is Map) {
        current = current[key];
      } else {
        return null;
      }
    }

    return current;
  }

  String _resolveLanguageCode({
    String? requestedLanguage,
    String? defaultLanguage,
  }) {
    final raw = (requestedLanguage ?? defaultLanguage ?? '').trim();

    final normalized = raw.toLowerCase().replaceAll('_', '-');
    // `global` (mixed/unverified content) means no language filter — same
    // wire semantics as `all`. Never coerced to a specific code.
    if (normalized.isEmpty || normalized == 'global') return 'all';

    if (RegExp(r'^[a-z]{2}(-[a-z0-9]+)?$').hasMatch(normalized)) {
      return normalized;
    }

    const mapping = <String, String>{
      'all': 'all',
      'all languages': 'all',
      'indonesian': 'id',
      'indonesia': 'id',
      'japanese': 'ja',
      'korean': 'ko',
      'chinese': 'zh',
      'simplified chinese': 'zh-hans',
      'traditional chinese': 'zh-hant',
      'vietnamese': 'vi',
      'thai': 'th',
      'spanish': 'es',
      'portuguese': 'pt',
      'french': 'fr',
      'german': 'de',
      'italian': 'it',
      'russian': 'ru',
      'turkish': 'tr',
      'arabic': 'ar',
      'polish': 'pl',
    };

    return mapping[normalized] ?? 'all';
  }

  Future<List<Chapter>> _fetchChapters(
    String url, {
    required String itemsSelector,
    required Map<String, dynamic> cFields,
    required Map<String, dynamic> rawConfig,
    Map<String, dynamic>? fallbackFields,
    bool autoPaginate = true,
    CancelToken? cancelToken,
  }) async {
    final chapters = <Chapter>[];
    var pageUrl = url;
    var guard = 0;

    while (true) {
      await _prepareRequest(rawConfig, referer: _getBaseUrl(rawConfig));
      final chapterRes = await _executeRequest<dynamic>(
        () => _dio.get<dynamic>(pageUrl, cancelToken: cancelToken),
      );
      final cData = chapterRes.data is String
          ? jsonDecode(chapterRes.data as String)
          : chapterRes.data;

      final rawChapters = _parser.extractItems(
        cData,
        FieldSelector(selector: itemsSelector),
      );
      for (final c in rawChapters) {
        final cFieldsExtracted = _extractRestFields(c, cFields);
        _applyFallbackFields(cFieldsExtracted, c, fallbackFields);
        chapters.add(GenericContentMapper.toChapter(cFieldsExtracted));
      }

      final nextUrl = autoPaginate ? _nextOffsetPageUrl(pageUrl, cData) : null;
      if (nextUrl == null) {
        break;
      }

      pageUrl = nextUrl;
      guard += 1;
      if (guard > 200) {
        _logger.w(
          '$_sourceId chapter pagination guard reached, stopping at ${chapters.length} items',
        );
        break;
      }
    }

    return chapters;
  }

  // Parse chapters inline from the detail response (no separate API call needed).
  // Used for sources like DoujinDesu v2 that include chapters in the detail response.
  ///
  // For multi-chapter works, chapter ID is formatted as: {mangaSlug}/{chapterSlug}
  // to support the API endpoint: /api/read/{id}/{chapter}
  List<Chapter>? _parseChaptersInline(
    dynamic data, {
    required String contentId,
    required String itemsSelector,
    required Map<String, dynamic> cFields,
    required Map<String, dynamic> rawConfig,
  }) {
    if (data is! Map<String, dynamic>) return null;

    final rawChapters = _parser.extractItems(
      data,
      FieldSelector(selector: itemsSelector),
    );
    if (rawChapters.isEmpty) return null;

    final chapters = <Chapter>[];
    for (final c in rawChapters) {
      final cFieldsExtracted = _extractRestFields(c, cFields);

      // For multi-chapter works, prepend manga slug to chapter slug
      // Format: {mangaSlug}/{chapterSlug}
      final originalId = _str(cFieldsExtracted, 'id');
      if (originalId != null && originalId.isNotEmpty) {
        final chapterSlug = originalId;
        final mangaSlug = contentId;

        // If chapter slug is DIFFERENT from manga slug, it's a multi-chapter work
        // Format chapter ID as: {mangaSlug}/{chapterSlug}
        if (chapterSlug != mangaSlug) {
          cFieldsExtracted['id'] = '$mangaSlug/$chapterSlug';
          _logger.d(
            '$_sourceId: Multi-chapter detected, chapter ID: ${cFieldsExtracted['id']}',
          );
        }
      }

      chapters.add(GenericContentMapper.toChapter(cFieldsExtracted));
    }

    return chapters;
  }

  List<Chapter> _composeChapterIdsWithContentId(
    List<Chapter> chapters, {
    required Map<String, dynamic> chaptersCfg,
    required String contentId,
  }) {
    final shouldCompose = chaptersCfg['composeIdWithContentId'] == true;
    if (!shouldCompose || contentId.trim().isEmpty || chapters.isEmpty) {
      return chapters;
    }

    final joiner = (chaptersCfg['idJoiner'] as String?) ?? '/';
    final composeUrl = chaptersCfg['composeUrlWithContentId'] == true;
    final normalizedContentId = contentId.trim();

    String composeToken(String raw) {
      final token = raw.trim();
      if (token.isEmpty) return token;
      if (token.startsWith('$normalizedContentId$joiner')) return token;
      return '$normalizedContentId$joiner$token';
    }

    return chapters
        .map((chapter) {
          final nextId = composeToken(chapter.id);
          final nextUrl = composeUrl ? composeToken(chapter.url) : chapter.url;
          return chapter.copyWith(id: nextId, url: nextUrl);
        })
        .toList(growable: false);
  }

  String? _nextOffsetPageUrl(String currentUrl, dynamic data) {
    if (data is! Map<String, dynamic>) return null;

    final total = (data['total'] as num?)?.toInt();
    final limit = (data['limit'] as num?)?.toInt();
    final offset = (data['offset'] as num?)?.toInt();

    if (total == null || limit == null || offset == null || limit <= 0) {
      return null;
    }

    final nextOffset = offset + limit;
    if (nextOffset >= total) return null;

    return _upsertQueryParam(currentUrl, 'offset', nextOffset.toString());
  }

  void _applyFallbackFields(
    Map<String, dynamic> extracted,
    dynamic item,
    Map<String, dynamic>? fallbackFields,
  ) {
    if (fallbackFields == null || fallbackFields.isEmpty) return;

    for (final entry in fallbackFields.entries) {
      final fieldName = entry.key;
      final selector = entry.value?.toString().trim() ?? '';
      if (selector.isEmpty) continue;

      final current = extracted[fieldName]?.toString().trim() ?? '';
      if (current.isNotEmpty) continue;

      final value = _parser.extractString(
        item,
        FieldSelector(selector: selector),
      );
      if (value != null && value.trim().isNotEmpty) {
        extracted[fieldName] = value.trim();
      }
    }
  }

  // Build the full list of image URLs for a detail response using the
  // `imageUrlBuilder` config block.
  ///
  // Config shape:
  // ```json
  // "imageUrlBuilder": {
  //   "mediaIdSelector": "$.media_id",
  //   "pageExtSelector": "$.images.pages[*].t",
  //   "template": "https://i.nhentai.net/galleries/{mediaId}/{page}.{ext}",
  //   "extensionMapping": { "j": "jpg", "p": "png", "g": "gif", "w": "webp" }
  // }
  // ```
  List<String> _buildImageUrlsFromTemplate(
    dynamic data,
    Map<String, dynamic> builder,
  ) {
    final template = builder['template'] as String?;
    if (template == null) {
      // Support per-entry paths with base URL prefix or direct entry extraction.
      // Config: `"entryPaths": "$.thumbnails.entries[*].path", "baseSelector": "$.thumbnails.base"`
      // Config: `"entriesKey": "thumbnails.entries", "pathKey": "path", "baseKey": "thumbnails.base"`
      final entryPaths = builder['entryPaths'] as String?;
      if (entryPaths != null && entryPaths.isNotEmpty) {
        final paths = _parser.extractList(
          data,
          FieldSelector(selector: entryPaths),
        );
        if (paths.isNotEmpty) {
          final baseSel = builder['baseSelector'] as String?;
          final base = baseSel != null
              ? _parser.extractString(data, FieldSelector(selector: baseSel))
              : null;
          if (base != null) {
            return paths.map((p) => '$base${p.toString()}').toList();
          }
          // Fallback: return paths as-is if no base
          return paths.map((p) => p.toString()).toList();
        }
        // Fallback: manual traversal if JSONPath fails
        try {
          if (data is Map && entryPaths.contains('[*]')) {
            final dotIdx = entryPaths.indexOf('[*]');
            final prefix = dotIdx > 0 ? entryPaths.substring(0, dotIdx) : '';
            final suffix = entryPaths.substring(dotIdx + 3);
            // Navigate JSON tree manually: prefix is "$.thumbnails.entries"
            Object? node = data;
            for (final key in prefix.split('.')) {
              final clean = key.replaceAll(r'$', '').trim();
              if (clean.isEmpty || node is! Map) continue;
              node = node[clean];
            }
            if (node is List && node.isNotEmpty) {
              final urls = <String>[];
              final baseSel = builder['baseSelector'] as String?;
              final base = baseSel != null
                  ? _parser.extractString(
                      data,
                      FieldSelector(selector: baseSel),
                    )
                  : null;
              final pathKey = suffix.startsWith('.')
                  ? suffix.substring(1).trim()
                  : suffix.trim();
              if (pathKey.isNotEmpty) {
                for (final entry in node) {
                  if (entry is Map) {
                    final val = entry[pathKey];
                    if (val != null) {
                      urls.add(base != null ? '$base$val' : val.toString());
                    }
                  }
                }
              }
              if (urls.isNotEmpty) return urls;
            }
          }
        } catch (e) {
          _logger.w('Manual entry path traversal failed: $e');
        }
      }

      // Ultimate fallback: try data['thumbnails']['entries'] directly
      if (data is Map) {
        try {
          final tn = data['thumbnails'];
          if (tn is Map) {
            final entries = tn['entries'];
            if (entries is List && entries.isNotEmpty) {
              final tb = tn['base'] as String?;
              if (tb != null) {
                final ul = <String>[];
                for (final e in entries) {
                  if (e is Map) {
                    final p = e['path'];
                    if (p != null) ul.add('$tb$p');
                  }
                }
                if (ul.isNotEmpty) {
                  _logger.d('ultimate fallback extracted \${ul.length} URLs');
                  return ul;
                }
              }
            }
          }
        } catch (e) {
          _logger.w('Ultimate fallback failed: \$e');
        }
      }
      return const [];
    }

    // Entry-based reader image URL builder for sources like Schale Network.
    // Config:
    //   "template": "/books/data/{bookId}/{bookKey}/{pageId}/{pageKey}/1280",
    //   "entriesSelector": "$.thumbnails.entries[*]",
    //   "entryIdKey": "id", "entryKeyKey": "key",
    //   "bookIdSelector": "$.id", "bookKeySelector": "$.key",
    //   "crt": "{token}"
    final entriesSelector = builder['entriesSelector'] as String?;
    if (entriesSelector != null && entriesSelector.isNotEmpty) {
      final entries = _parser.extractItems(
        data,
        FieldSelector(selector: entriesSelector),
      );
      if (entries.isNotEmpty) {
        final urls = <String>[];
        final entryIdKey = builder['entryIdKey'] as String? ?? 'id';
        final entryKeyKey = builder['entryKeyKey'] as String? ?? 'key';
        final idSel = builder['bookIdSelector'] as String?;
        final keySel = builder['bookKeySelector'] as String?;
        final bookId = idSel != null
            ? _parser.extractString(data, FieldSelector(selector: idSel))
            : null;
        final bookKey = keySel != null
            ? _parser.extractString(data, FieldSelector(selector: keySel))
            : null;
        final crt = builder['crt'] as String? ?? '';
        if (bookId != null && bookKey != null) {
          for (final entry in entries) {
            final pageId = entry[entryIdKey]?.toString() ?? '';
            final pageKey = entry[entryKeyKey]?.toString() ?? '';
            if (pageId.isEmpty || pageKey.isEmpty) continue;
            var url = template
                .replaceAll('{bookId}', bookId)
                .replaceAll('{bookKey}', bookKey)
                .replaceAll('{pageId}', pageId)
                .replaceAll('{pageKey}', pageKey)
                .replaceAll('{crt}', crt);
            urls.add(url);
          }
          if (urls.isNotEmpty) {
            _logger.d('entry-based builder extracted \${urls.length} URLs');
            return urls;
          }
        }
      }
    }

    final mediaIdSel = builder['mediaIdSelector'] as String?;
    final mediaId = mediaIdSel != null
        ? _parser.extractString(data, FieldSelector(selector: mediaIdSel))
        : null;
    if (mediaId == null) {
      _logger.w('$_sourceId: imageUrlBuilder — media_id not found');
      return const [];
    }

    final pageExtSel = builder['pageExtSelector'] as String?;
    if (pageExtSel != null && pageExtSel.isNotEmpty) {
      final extCodes = _parser.extractList(
        data,
        FieldSelector(selector: pageExtSel),
      );
      if (extCodes.isEmpty) {
        _logger.w('$_sourceId: imageUrlBuilder — no page extensions found');
        return const [];
      }

      final mapping =
          (builder['extensionMapping'] as Map<String, dynamic>?)
              ?.cast<String, String>() ??
          const {};

      final urls = <String>[];
      for (int i = 0; i < extCodes.length; i++) {
        final extCode = extCodes[i];
        final ext = mapping[extCode] ?? 'jpg';
        final url = template
            .replaceAll('{mediaId}', mediaId)
            .replaceAll('{page}', (i + 1).toString())
            .replaceAll('{ext}', ext);
        urls.add(url);
      }
      return urls;
    }

    final pageCountSel = builder['pageCountSelector'] as String?;
    if (pageCountSel != null && pageCountSel.isNotEmpty) {
      final pageCountStr = _parser.extractString(
        data,
        FieldSelector(selector: pageCountSel),
      );
      final pageCount = int.tryParse(pageCountStr ?? '');
      if (pageCount == null || pageCount <= 0) {
        _logger.w('$_sourceId: imageUrlBuilder — invalid page count');
        return const [];
      }

      final pageStart =
          int.tryParse(builder['pageStart']?.toString() ?? '') ?? 1;
      final defaultExt = builder['defaultExtension']?.toString() ?? 'jpg';

      final urls = <String>[];
      for (int i = 0; i < pageCount; i++) {
        final page = pageStart + i;
        var url = template
            .replaceAll('{mediaId}', mediaId)
            .replaceAll('{page}', page.toString());
        if (url.contains('{ext}')) {
          url = url.replaceAll('{ext}', defaultExt);
        }
        urls.add(url);
      }
      return urls;
    }

    _logger.w(
      '$_sourceId: imageUrlBuilder — neither page extensions nor page count found',
    );
    return const [];
  }
}
