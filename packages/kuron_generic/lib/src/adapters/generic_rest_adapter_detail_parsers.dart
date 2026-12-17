part of 'generic_rest_adapter.dart';

// Pure parsing/conversion helpers for detail responses: scalar/field
// extraction, comment + detail models, tags, language, cover URL builders,
// path extraction, chapter parsing and fallback fields.
extension _GenericRestDetailParsers on GenericRestAdapter {
  // Extract a scalar string from [data] using a field def `{path: "…"}`.
  String? _extractRestScalar(dynamic data, dynamic fieldDef) {
    if (fieldDef == null) return null;
    if (fieldDef is num) return fieldDef.toString();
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

  // Extract a de-duplicated string list (e.g. `api.images.cdnFallbackHosts`).
  List<String> _readStringList(Object? raw) {
    if (raw is! List) return const [];
    final out = <String>[];
    for (final item in raw) {
      final s = item?.toString().trim() ?? '';
      if (s.isNotEmpty && !out.contains(s)) out.add(s);
    }
    return out;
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
      final cFieldsExtracted = _extractRestFields(
        c,
        cFields,
        rawConfig: rawConfig,
      );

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
}
