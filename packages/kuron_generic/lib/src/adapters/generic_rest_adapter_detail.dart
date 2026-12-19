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
      final idUrl = _resolveRestUrl(idEndpoint, contentId);
      await _prepareRequest(rawConfig, referer: _getBaseUrl(rawConfig));
      _logger.d('$_sourceId REST related (batch phase1): $idUrl');
      final response = await _executeRequest<dynamic>(
        () => _dio.get<dynamic>(idUrl, cancelToken: cancelToken),
      );
      final data = decodeRestJsonBody(response.data);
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
      final data = decodeRestJsonBody(response.data);
      final rawItems = _parser.extractItems(
        data,
        FieldSelector(selector: itemsPath),
      );
      final byId = <String, Content>{};
      for (final item in rawItems) {
        final fields = _extractRestFields(
          item,
          fieldsConfig,
          rawConfig: rawConfig,
        );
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

    final url = _resolveRestUrl(template, idForDetail);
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
      final data = decodeRestJsonBody(response.data);

      final fieldsConfig = (apiDetail['fields'] as Map<String, dynamic>?) ?? {};
      final fields = _extractRestFields(
        data,
        fieldsConfig,
        rawConfig: rawConfig,
      );
      final idPrefixFromType =
          (api['list'] as Map?)?['idPrefixFromType'] == true;
      if (idPrefixFromType && contentId.contains('/')) {
        final extractedId = fields['id']?.toString().trim() ?? '';
        if (extractedId.isEmpty || !extractedId.contains('/')) {
          fields['id'] = contentId;
        }
      }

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
              '$baseApiUrl${_substituteCompositeIds(fullPath, contentId)}';

          try {
            final statsRes = await _executeRequest<dynamic>(
              () => _dio.get<dynamic>(statsUrl, cancelToken: cancelToken),
            );
            final statsData = decodeRestJsonBody(statsRes.data);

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
              '$baseApiUrl${_substituteCompositeIds(fullPath, idForDetail)}';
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
          var volUrl =
              '$baseApiUrl${_substituteCompositeIds(fullPath, idForDetail)}';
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
    Map<String, dynamic> fieldsConfig, {
    Map<String, dynamic>? rawConfig,
  }) {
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
          var builtCover = _buildCoverUrl(data, def, null) ?? '';
          if (builtCover.isEmpty) {
            final fallbacks = def['fallbackSelectors'];
            if (fallbacks is List) {
              for (final fb in fallbacks) {
                if (fb is Map<String, dynamic>) {
                  builtCover = _buildCoverUrl(data, fb, null) ?? '';
                  if (builtCover.isNotEmpty) break;
                } else if (fb is Map) {
                  builtCover =
                      _buildCoverUrl(data, fb.cast<String, dynamic>(), null) ??
                      '';
                  if (builtCover.isNotEmpty) break;
                }
              }
            }
          }
          result[fieldName] = builtCover;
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
            result[fieldName] = _extractRestScalarField(
              data,
              sel,
              def,
              fieldsConfig,
              rawConfig,
            );
          }
          result[fieldName] = _applyRestSplitDelimiterIfConfigured(
            result[fieldName],
            def,
          );

          // Support field composition: compose `id` from `$.id` + `$.key`.
          // Config: `"id": { "selector": "$.id", "composeWith": { "field": "key", "joiner": "/" } }`
          final composeWith = def['composeWith'] as Map<String, dynamic>?;
          if (composeWith != null && result[fieldName] is! List) {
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

          // Composite ID template: substitute sibling fields into a template.
          // Config: `"id": { "selector": "$.id",
          //   "composeTemplate": "{service}/{user}/{id}" }` with sibling
          // `service`/`user` defs in the same `fields` map. Any missing or
          // empty part keeps the plain extracted value.
          final composeTemplate = def['composeTemplate'] as String?;
          if (composeTemplate != null &&
              composeTemplate.isNotEmpty &&
              result[fieldName] is! List) {
            final composed = _composeIdTemplate(
              composeTemplate,
              fieldName,
              result[fieldName]?.toString() ?? '',
              fieldsConfig,
              data,
            );
            if (composed != null) result[fieldName] = composed;
          }

          break;
      }
    }
    return result;
  }

  // Scalar extraction with opt-in `fallbackSelectors` and media-base
  // resolution (`resolveBase: true` or explicit `base`). Returns the raw
  // value untouched when neither is configured, preserving the previous
  // behavior (including non-String scalars like numeric IDs).
  dynamic _extractRestScalarField(
    dynamic data,
    FieldSelector selector,
    Map<String, dynamic> def,
    Map<String, dynamic> fieldsConfig,
    Map<String, dynamic>? rawConfig,
  ) {
    final value = _parser.extractRaw(data, selector);
    var str = value?.toString().trim() ?? '';
    var fromFallback = false;
    final fallbacks = def['fallbackSelectors'];
    if (str.isEmpty && fallbacks is List) {
      for (final fallback in fallbacks) {
        final fallbackPath = fallback is String
            ? fallback
            : fallback is Map
            ? (fallback['selector']?.toString() ??
                  fallback['path']?.toString() ??
                  '')
            : '';
        if (fallbackPath.isEmpty) continue;
        final fallbackValue = _parser.extractString(
          data,
          FieldSelector(selector: fallbackPath),
        );
        if (fallbackValue != null && fallbackValue.trim().isNotEmpty) {
          str = fallbackValue.trim();
          fromFallback = true;
          break;
        }
      }
      if (str.isEmpty) return value;
    }
    if (str.isEmpty) return value;
    final base = def['base']?.toString();
    if (def['resolveBase'] == true ||
        (base != null && base.trim().isNotEmpty)) {
      return _resolveRestMediaUrl(
        str,
        rawConfig ?? const <String, dynamic>{},
        explicitBase: (base == null || base.trim().isEmpty) ? null : base,
      );
    }
    return fromFallback ? str : value;
  }

  // Substitutes sibling fields into a composite ID template such as
  // `{service}/{user}/{id}`. Returns null when any part is missing or when
  // placeholders remain, letting the caller keep the plain extracted value.
  String? _composeIdTemplate(
    String template,
    String fieldName,
    String baseValue,
    Map<String, dynamic> fieldsConfig,
    dynamic data,
  ) {
    if (baseValue.isEmpty) return null;
    final values = <String, String>{fieldName: baseValue};
    final keys = RegExp(r'\{([^{}]+)\}')
        .allMatches(template)
        .map((m) => m.group(1)!)
        .toSet();
    for (final key in keys) {
      if (key == fieldName) continue;
      final sibling = fieldsConfig[key];
      if (sibling is! Map<String, dynamic>) return null;
      final siblingValue =
          _parser.extractString(data, FieldSelector.fromMap(sibling))?.trim() ??
          '';
      if (siblingValue.isEmpty) return null;
      values[key] = siblingValue;
    }
    var composed = template;
    values.forEach((key, val) {
      composed = composed.replaceAll('{$key}', val);
    });
    if (RegExp(r'\{[^{}]+\}').hasMatch(composed)) return null;
    return composed;
  }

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
      final cData = decodeRestJsonBody(chapterRes.data);

      final rawChapters = _parser.extractItems(
        cData,
        FieldSelector(selector: itemsSelector),
      );
      for (final c in rawChapters) {
        final cFieldsExtracted = _extractRestFields(
          c,
          cFields,
          rawConfig: rawConfig,
        );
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

const int _maxRestSplitDelimiterItems = 128;

/// Splits an extracted scalar string or iterable of strings on a configured
/// `splitDelimiter` (e.g. `","`), trimming each part, dropping empty items,
/// and deduplicating while preserving first-seen order.
///
/// Leaves [value] untouched when `splitDelimiter` is absent or empty, or when
/// [value] is `null`. Output length is capped at [_maxRestSplitDelimiterItems].
dynamic _applyRestSplitDelimiterIfConfigured(
  dynamic value,
  Map<String, dynamic> def,
) {
  final rawDelimiter = def['splitDelimiter'];
  if (rawDelimiter is! String || rawDelimiter.isEmpty) return value;
  if (value == null) return null;

  final seen = <String>{};
  final out = <String>[];

  void appendSplit(String input) {
    var start = 0;
    while (out.length < _maxRestSplitDelimiterItems) {
      final idx = input.indexOf(rawDelimiter, start);
      final part = idx == -1
          ? input.substring(start)
          : input.substring(start, idx);
      final trimmed = part.trim();
      if (trimmed.isNotEmpty && seen.add(trimmed)) {
        out.add(trimmed);
      }
      if (idx == -1) break;
      start = idx + rawDelimiter.length;
    }
  }

  if (value is String) {
    appendSplit(value);
    return out;
  }
  if (value is Iterable) {
    for (final item in value) {
      if (out.length >= _maxRestSplitDelimiterItems) break;
      if (item == null) continue;
      appendSplit(item.toString());
    }
    return out;
  }
  return value;
}
