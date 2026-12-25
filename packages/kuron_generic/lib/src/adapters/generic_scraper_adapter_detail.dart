part of 'generic_scraper_adapter.dart';

/// Detail surface: detail / related / comments, chaotic payloads, field extraction.
extension _GenericScraperDetail on GenericScraperAdapter {
  // ── fetchDetail ────────────────────────────────────────────────────────────

  Future<AdapterDetailResult> _fetchDetailImpl(
    String contentId,
    Map<String, dynamic> rawConfig, {
    CancelToken? cancelToken,
  }) async {
    final scraper = rawConfig['scraper'] as Map<String, dynamic>?;
    final urlPatternsCfg =
        (scraper?['urlPatterns'] as Map<String, dynamic>?) ?? {};
    final detailTemplate = _searchRouting.patternUrl(urlPatternsCfg, 'detail');
    Logger().i(
      '[$_sourceId] getDetail: contentId=$contentId, detailTemplate=$detailTemplate',
    );
    if (detailTemplate.isEmpty) {
      Logger().i('[$_sourceId] ERROR: no detail URL pattern configured');
      _logger.w('$_sourceId: no scraper detail URL pattern configured');
      return AdapterDetailResult(
        content: _emptyContent(contentId),
        imageUrls: [],
      );
    }

    final url = _urlBuilder.buildDetailUrl(
      detailTemplate,
      _normalizedContentId(contentId, rawConfig),
    );
    Logger().i('[$_sourceId] getDetail: fetching URL=$url');
    _logger.d('$_sourceId scraper detail: $url');
    final requestHeaders = _resolveRequestHeaders(
      rawConfig,
      fallbackReferer: url,
    );

    try {
      Logger().i('[$_sourceId] getDetail: about to fetch...');
      final response = await _executeRequest<Response<String>>(
        () => _dio.get<String>(
          url,
          cancelToken: cancelToken,
          options: Options(
            responseType: ResponseType.plain,
            headers: requestHeaders,
            // ponytail: permissive like other fetch paths — 5xx (e.g. b36's
            // intermittent 502) should surface as empty parse result so
            // callers can retry, not as a hard DioException.
            validateStatus: (status) => status != null && status < 500,
          ),
        ),
      );
      Logger().i(
        '[$_sourceId] getDetail: response received, status=${response.statusCode}',
      );
      Logger().i(
        '[$_sourceId] getDetail: response.data type=${response.data.runtimeType}, length=${response.data?.length}',
      );

      // Opt-in Yeshex shell decode (scraper.responseTransform): the detail
      // document may be a base64 shell; every parse below consumes the
      // decoded HTML. Untouched when unconfigured.
      final detailHtml = _applyScraperResponseTransform(
        response.data ?? '',
        rawConfig,
      );

      final selectors = (scraper?['selectors'] as Map<String, dynamic>?) ?? {};
      final detailCfg = (selectors['detail'] as Map<String, dynamic>?) ?? {};
      final fieldsConfig =
          (detailCfg['fields'] as Map?)?.cast<String, dynamic>() ?? {};

      // ── Two-step fetch (config-driven) ────────────────────────────────────
      // The page only carries a one-time token; the detail payload (manga
      // object + chapters_list) lives behind the secondary endpoint. When the
      // block is configured and decodes, it replaces DOM extraction entirely.
      final detailSecondarySpec = SecondaryFetchSpec.tryParse(
        detailCfg['secondaryFetch'],
      );
      if (detailSecondarySpec != null) {
        final secondaryPayload = await _fetchSecondaryPayload(
          spec: detailSecondarySpec,
          pageUrl: url,
          pageBody: detailHtml,
          rawConfig: rawConfig,
          cancelToken: cancelToken,
        );
        if (secondaryPayload is Map) {
          try {
            final payload = detailSecondarySpec.payloadOf(secondaryPayload);
            if (payload is Map) {
              final fields = payload.cast<String, dynamic>();
              final chaotic = _extractChaoticDetailFields(fields, detailCfg);
              final secondaryChapters = _chaoticChapters(fields);
              if (chaotic['title'] != null || secondaryChapters != null) {
                _logger.i(
                  '$_sourceId secondaryFetch detail: '
                  '${secondaryChapters?.length ?? 0} chapters for $url',
                );
                return AdapterDetailResult(
                  content: GenericContentMapper.toDetail(
                    contentId,
                    chaotic,
                    sourceId: _sourceId,
                    chapters: secondaryChapters,
                  ),
                  imageUrls: const [],
                );
              }
            }
          } catch (e) {
            if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
            _logger.w('$_sourceId secondaryFetch detail parse failed: $e');
          }
        }
        _logger.w(
          '$_sourceId secondaryFetch detail: no usable payload for $url '
          '— falling back to static selectors',
        );
      }

      // Next.js obfuscated JSON detail (nicomanga redesign): the static DOM
      // carries only skeletons; content lives in `chaotic_payload`. When a
      // decode succeeds it replaces DOM extraction entirely.
      final chaoticDecoded = _readerImages.decodeChaoticPayload(
        detailHtml,
        key: detailCfg['chaoticKey'] as String?,
      );
      if (chaoticDecoded != null) {
        try {
          final payload = json.decode(chaoticDecoded) as Map<String, dynamic>;
          final chaotic = _extractChaoticDetailFields(payload, detailCfg);
          return AdapterDetailResult(
            content: GenericContentMapper.toDetail(
              contentId,
              chaotic,
              sourceId: _sourceId,
              chapters: _chaoticChapters(payload),
            ),
            imageUrls: const [],
          );
        } catch (e) {
          if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
          _logger.w('$_sourceId chaotic detail parse failed: $e');
        }
      }

      // Detail DOM parse + field extraction runs on a worker isolate via
      // `Isolate.run()`; Dio/HTTP stays on the calling isolate. The local
      // `doc` below is parsed lazily — only chapter orchestration (ajax
      // POSTs interleaved with fragment parses) needs it.
      dom.Document? cachedDoc;
      dom.Document docOf() => cachedDoc ??= _parser.parse(detailHtml);

      Logger().i(
        '[$_sourceId] getDetail: fieldsConfig keys=${fieldsConfig.keys.toList()}',
      );

      // Thread the configured taxonomy archives (e.g. Madara
      // `/publication-genre/` + `/publication-tag/`) into the detail tag
      // fallback so main-content links under those paths are recognized.
      final fields = _materializeTagRows(
        await extractDocumentFieldsInIsolate(
          detailHtml,
          fields: fieldsConfig,
          baseUrl: _urlBuilder.baseUrl,
          genrePrefixes: GenericScraperAdapter._taxonomyPrefix(
            urlPatternsCfg,
            'genreSearch',
          ),
          tagPrefixes: GenericScraperAdapter._taxonomyPrefix(
            urlPatternsCfg,
            'tagSearch',
          ),
        ),
      );
      Logger().i(
        '[$_sourceId] getDetail: extracted fields=${fields.keys.toList()}',
      );

      // Optional secondary fetch: episode pages without tags (anihentai)
      // borrow taxonomy from the linked series page (`/hentai/{series}`).
      final seriesTagFields = await _fetchTagsFromSeries(
        detailCfg: detailCfg,
        fieldsConfig: fieldsConfig,
        pageUrl: url,
        docOf: docOf,
        rawConfig: rawConfig,
        requestHeaders: requestHeaders,
        urlPatternsCfg: urlPatternsCfg,
        cancelToken: cancelToken,
      );
      if (seriesTagFields != null) {
        _mergeMissingTagFields(fields, seriesTagFields);
      }

      // ── Chapters ──────────────────────────────────────────────────────────
      List<Chapter>? chapters;
      final chaptersCfg = detailCfg['chapters'] as Map<String, dynamic>?;
      if (chaptersCfg != null &&
          (chaptersCfg['mode'] as String?) == 'ajaxHtml' &&
          chaptersCfg['container'] is String) {
        // Madara-style: chapter list renders only via POST
        // `{detailUrl}ajax/chapters/` returning an HTML fragment with the
        // same container/fields markup as the static page.
        try {
          final ajaxUrl =
              '$url'
              'ajax/chapters/';
          final ajaxResponse = await _executeRequest<Response<String>>(
            () => _dio.post<String>(
              ajaxUrl,
              cancelToken: cancelToken,
              data: '',
              options: Options(
                responseType: ResponseType.plain,
                headers: requestHeaders,
              ),
            ),
          );
          final ajaxDoc = _parser.parse(ajaxResponse.data ?? '');
          final chFieldsCfg =
              (chaptersCfg['fields'] as Map?)?.cast<String, dynamic>() ?? {};
          chapters = _parser
              .selectAll(ajaxDoc, chaptersCfg['container'] as String)
              .map(
                (el) => GenericContentMapper.toChapter(
                  _extractElementFields(el, chFieldsCfg),
                ),
              )
              .where((ch) => ch.id.isNotEmpty)
              .toList();
          // Some madara theme builds answer `{detailUrl}ajax/chapters/` with
          // the FULL page (holder spinner still unresolved) instead of a
          // fragment — manhwaclub.net, mangaforfree.com. Those load the list
          // via admin-ajax `manga_get_chapters` keyed by the holder's
          // data-id. Fall back when the fragment yielded nothing.
          if (chapters.isEmpty &&
              docOf().querySelector('#manga-chapters-holder') != null) {
            final dataId =
                docOf()
                    .querySelector('#manga-chapters-holder')!
                    .attributes['data-id'] ??
                '';
            if (dataId.isNotEmpty) {
              final adminAjax = GenericScraperAdapter.adminAjaxUrl(url);
              final adminResponse = await _executeRequest<Response<String>>(
                () => _dio.post<String>(
                  adminAjax,
                  cancelToken: cancelToken,
                  data: 'action=manga_get_chapters&manga=$dataId',
                  options: Options(
                    responseType: ResponseType.plain,
                    headers: {
                      ...requestHeaders,
                      'Content-Type': 'application/x-www-form-urlencoded',
                    },
                  ),
                ),
              );
              final adminDoc = _parser.parse(adminResponse.data ?? '');
              chapters = _parser
                  .selectAll(adminDoc, chaptersCfg['container'] as String)
                  .map(
                    (el) => GenericContentMapper.toChapter(
                      _extractElementFields(el, chFieldsCfg),
                    ),
                  )
                  .where((ch) => ch.id.isNotEmpty)
                  .toList();
              _logger.d(
                '$_sourceId: madaraAdminAjax chapters=${chapters.length} for $contentId',
              );
            }
          }
          _logger.d(
            '$_sourceId: ajaxHtml chapters=${chapters.length} for $contentId',
          );
        } catch (e) {
          if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
          _logger.w(
            '$_sourceId ajaxHtml chapters failed, falling back to DOM',
            error: e,
          );
        }
      }
      if (chapters == null &&
          chaptersCfg != null &&
          (chaptersCfg['mode'] as String?) == 'adminAjax') {
        // Manganova-style: chapter <option>s render only via POST
        // `/wp-admin/admin-ajax.php` with `action=<action>&<idParam>=<postId>`,
        // where postId comes from a detail-page element (default
        // `div.bookmark[data-id]`). Response options carry value=chapter URL.
        try {
          final postIdSel =
              (chaptersCfg['postIdSelector'] as String?) ?? 'div.bookmark';
          final postIdAttr =
              (chaptersCfg['postIdAttr'] as String?) ?? 'data-id';
          final postId =
              docOf().querySelector(postIdSel)?.attributes[postIdAttr] ?? '';
          final action = (chaptersCfg['action'] as String?) ?? 'get_chapters';
          final idParam = (chaptersCfg['idParam'] as String?) ?? 'id';
          if (postId.isNotEmpty) {
            final adminAjax = GenericScraperAdapter.adminAjaxUrl(url);
            final adminResponse = await _executeRequest<Response<String>>(
              () => _dio.post<String>(
                adminAjax,
                cancelToken: cancelToken,
                data: 'action=$action&$idParam=$postId',
                options: Options(
                  responseType: ResponseType.plain,
                  headers: {
                    ...requestHeaders,
                    'Content-Type': 'application/x-www-form-urlencoded',
                  },
                ),
              ),
            );
            final adminDoc = _parser.parse(adminResponse.data ?? '');
            chapters = adminDoc
                .querySelectorAll('option[value]')
                .map((opt) {
                  final curl = opt.attributes['value'] ?? '';
                  final tail = curl
                      .split('?')
                      .first
                      .split('/')
                      .where((seg) => seg.isNotEmpty);
                  return Chapter(
                    id: tail.isNotEmpty ? tail.last : curl,
                    title: opt.text.trim(),
                    url: curl,
                  );
                })
                .where((ch) => ch.id.isNotEmpty && ch.url.isNotEmpty)
                .toList();
            _logger.d(
              '$_sourceId: adminAjax chapters=${chapters.length} for $contentId',
            );
          }
        } catch (e) {
          if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
          _logger.w(
            '$_sourceId adminAjax chapters failed, falling back',
            error: e,
          );
        }
      }
      if (chapters == null &&
          chaptersCfg != null &&
          (chaptersCfg['mode'] as String?) == 'json' &&
          (chaptersCfg['url'] as String?)?.trim().isNotEmpty == true) {
        // JSON chapter list: the static DOM carries only placeholders
        // (`href="#"`), the real list lives behind a JSON endpoint, e.g.
        // `GET /api/comics/{id}/chapters?per_page=-1&order=desc` ->
        // `data.chapters[]`. Config:
        // ```json
        // "chapters": {
        //   "mode": "json",
        //   "url": "/api/comics/{id}/chapters?per_page=-1&order=desc",
        //   "itemsPath": "data.chapters",
        //   "maxItems": 5000,
        //   "fields": {
        //     "id":    {"path": "chapter_slug", "template": "{id}/{chapter_slug}"},
        //     "title": {"path": "chapter_name"},
        //     "url":   {"path": "chapter_slug", "template": "/manga/{id}/{chapter_slug}"},
        //     "date":  {"path": "updated_at"}
        //   }
        // }
        // ```
        // Field defs: `path` (dot path into the item, alias `selector`),
        // optional `template` (`{id}`/`{contentId}` = detail content id,
        // other `{key}` = raw item value at that dot path; an unresolved
        // placeholder empties the field), optional `regex` on the plain
        // path value. Server order is preserved verbatim (decimal chapter
        // slugs included); duplicates collapse on id/url, first wins.
        // Any failure (transport, non-JSON body, missing itemsPath)
        // leaves `chapters` null so the DOM branch below runs as before.
        try {
          final endpoint = _urlBuilder.buildDetailUrl(
            (chaptersCfg['url'] as String).trim(),
            _normalizedContentId(contentId, rawConfig),
          );
          // Streamed read with a hard byte ceiling: a giant or hostile
          // body must never buffer unboundedly in memory before decode.
          const maxBytes = 8 * 1024 * 1024;
          // Local token linked to the caller token: caller cancellation
          // cancels this request too, and this token can also be cancelled
          // locally (byte-cap overflow / non-2xx) to stop the upstream
          // transfer instead of buffering into an abandoned stream. The
          // `linked` flag is cleared in `finally` below so a late caller
          // cancellation cannot touch this finished request (Dio offers
          // no listener removal on CancelToken).
          final localToken = CancelToken();
          var linked = true;
          // Mutable holder captured by the whenCancel closure: nulled in
          // `finally` so the caller token's pending listener retains
          // neither this token nor the closure once the request is done
          // (Dio has no listener removal on CancelToken.whenCancel).
          CancelToken? linkedLocalToken = localToken;
          if (cancelToken != null) {
            if (cancelToken.isCancelled) {
              localToken.cancel(cancelToken.cancelError?.error);
            } else {
              cancelToken.whenCancel.then((_) {
                final token = linkedLocalToken;
                if (linked && token != null && !token.isCancelled) {
                  token.cancel('Cancelled by caller');
                }
              }).ignore();
            }
          }
          try {
            final response = await _executeRequest<Response<ResponseBody>>(
              () => _dio.get<ResponseBody>(
                endpoint,
                cancelToken: localToken,
                options: Options(
                  responseType: ResponseType.stream,
                  receiveDataWhenStatusError: false,
                  headers: requestHeaders,
                  validateStatus: (status) => status != null && status < 500,
                ),
              ),
            );
            String? bodyText;
            final statusCode = response.statusCode;
            if (statusCode == null || statusCode < 200 || statusCode >= 300) {
              if (!localToken.isCancelled) {
                localToken.cancel('Non-2xx status $statusCode');
              }
              _logger.w(
                '$_sourceId json chapters: non-2xx status $statusCode '
                'for $contentId, falling back',
              );
            } else {
              final bodyBytes = <int>[];
              var exceeded = false;
              await for (final chunk in response.data!.stream) {
                if (bodyBytes.length + chunk.length > maxBytes) {
                  exceeded = true;
                  if (!localToken.isCancelled) {
                    localToken.cancel('Body exceeded $maxBytes bytes');
                  }
                  break;
                }
                bodyBytes.addAll(chunk);
              }
              if (exceeded) {
                _logger.w(
                  '$_sourceId json chapters: body exceeded $maxBytes bytes '
                  'for $contentId, falling back',
                );
              } else {
                bodyText = utf8.decode(bodyBytes, allowMalformed: true);
              }
            }
            final decoded = bodyText == null ? null : tryDecodeJson(bodyText);
            final itemsPath = (chaptersCfg['itemsPath'] as String?) ?? '';
            final rawItems = decoded == null
                ? null
                : resolvePath(decoded, itemsPath);
            if (rawItems is List) {
              final maxItems =
                  ((chaptersCfg['maxItems'] as num?)?.toInt() ?? 5000).clamp(
                    1,
                    10000,
                  );
              final chFieldsCfg =
                  (chaptersCfg['fields'] as Map?)?.cast<String, dynamic>() ??
                  {};
              final seenIds = <String>{};
              final seenUrls = <String>{};
              final mapped = <Chapter>[];
              for (final item in rawItems.take(maxItems)) {
                if (item is! Map) continue;
                final chapter = GenericContentMapper.toChapter(
                  _jsonChapterFields(
                    item.cast<String, dynamic>(),
                    chFieldsCfg,
                    contentId,
                  ),
                );
                if (chapter.id.isEmpty || chapter.id == '#') continue;
                // Dedupe on BOTH id and url (first row wins): distinct ids
                // sharing one url must not slip through.
                if (seenIds.contains(chapter.id)) continue;
                if (chapter.url.isNotEmpty && seenUrls.contains(chapter.url)) {
                  continue;
                }
                seenIds.add(chapter.id);
                if (chapter.url.isNotEmpty) seenUrls.add(chapter.url);
                mapped.add(chapter);
              }
              // Assign only when at least one usable row mapped; otherwise
              // leave `chapters` null so the DOM fallback branch below runs
              // with its own selectors.
              if (mapped.isNotEmpty) {
                chapters = mapped;
                _logger.d(
                  '$_sourceId: json chapters=${mapped.length} for $contentId',
                );
              } else {
                _logger.w(
                  '$_sourceId json chapters: no usable rows mapped '
                  'for $contentId, falling back to DOM',
                );
              }
            } else {
              _logger.w(
                '$_sourceId json chapters: no list at '
                '"$itemsPath" in response for $contentId',
              );
            }
          } finally {
            linked = false;
            linkedLocalToken = null;
            if (!localToken.isCancelled) {
              localToken.cancel('Request completed');
            }
          }
        } catch (e) {
          // Only a caller-token cancellation propagates; a locally
          // cancelled token (overflow / non-2xx above) falls back cleanly.
          if (e is DioException &&
              e.type == DioExceptionType.cancel &&
              (cancelToken?.isCancelled ?? false)) {
            rethrow;
          }
          _logger.w('$_sourceId json chapters failed, falling back', error: e);
        }
      }
      if (chapters == null && chaptersCfg != null) {
        final containerSel = chaptersCfg['container'] as String?;
        final chFieldsCfg =
            (chaptersCfg['fields'] as Map?)?.cast<String, dynamic>() ?? {};
        if (containerSel != null) {
          dom.Document chaptersDoc = docOf();
          final chaptersPatternKey =
              (chaptersCfg['urlPattern'] as String?)?.trim() ??
              (urlPatternsCfg.containsKey('chapters') ? 'chapters' : '');
          if (chaptersPatternKey.isNotEmpty) {
            final chaptersTemplate = _searchRouting.patternUrl(
              urlPatternsCfg,
              chaptersPatternKey,
            );
            if (chaptersTemplate.isNotEmpty) {
              final chaptersUrl = _urlBuilder.buildDetailUrl(
                chaptersTemplate,
                _normalizedContentId(contentId, rawConfig),
              );
              try {
                final chResponse = await _executeRequest<Response<String>>(
                  () => _dio.get<String>(
                    chaptersUrl,
                    cancelToken: cancelToken,
                    options: Options(
                      responseType: ResponseType.plain,
                      headers: _resolveRequestHeaders(
                        rawConfig,
                        fallbackReferer: url,
                      ),
                      validateStatus: (status) =>
                          status != null && status < 500,
                    ),
                  ),
                );
                final chHtml = _applyScraperResponseTransform(
                  chResponse.data ?? '',
                  rawConfig,
                );
                if (chHtml.isNotEmpty) {
                  chaptersDoc = _parser.parse(chHtml);
                }
              } catch (e) {
                if (e is DioException && e.type == DioExceptionType.cancel) {
                  rethrow;
                }
                _logger.w(
                  '$_sourceId chaptersUrl "$chaptersUrl" failed, falling back to detail DOM',
                  error: e,
                );
              }
            }
          }
          final chEls = _parser.selectAll(chaptersDoc, containerSel);
          var chList = chEls
              .map((el) {
                final chFields = _extractElementFields(el, chFieldsCfg);
                return GenericContentMapper.toChapter(chFields);
              })
              .where((ch) => ch.id.isNotEmpty)
              .toList();
          // Drop Read First/Last shortcut buttons only when a real chapter
          // list exists alongside them (madara nav buttons duplicate the
          // first/last chapter). Oneshot sources (e.g. hentai4free) expose
          // ONLY a "Read First" button — keep it so the gallery is readable.
          final hasRealChapters = chList.any(
            (ch) =>
                !ch.title.startsWith('Read First') &&
                !ch.title.startsWith('Read Last'),
          );
          if (hasRealChapters) {
            chList = chList
                .where(
                  (ch) =>
                      !ch.title.startsWith('Read First') &&
                      !ch.title.startsWith('Read Last'),
                )
                .toList();
          }
          chapters = chList;
          _logger.d(
            '$_sourceId: extracted ${chapters.length} chapters for $contentId',
          );
        }
        var usedInlineRegex = false;
        final inlineRegexCfg = chaptersCfg['inlineRegex'];
        final navigableDomCount =
            chapters?.where((ch) {
              final target = ch.url.isNotEmpty ? ch.url : ch.id;
              return target.isNotEmpty && !target.startsWith('#');
            }).length ??
            0;
        if ((chapters == null || navigableDomCount <= 1) &&
            inlineRegexCfg is Map) {
          final inlineChapters = await _extractInlineChaptersByRegex(
            detailHtml,
            inlineRegexCfg.cast<String, dynamic>(),
            contentId: contentId,
          );
          if (inlineChapters.isNotEmpty) {
            chapters = inlineChapters;
            usedInlineRegex = true;
            _logger.d(
              '$_sourceId: inlineRegex extracted ${chapters.length} chapters for $contentId',
            );
          }
        }
        if (!usedInlineRegex &&
            containerSel != null &&
            (chapters == null || chapters.length <= 1) &&
            detailHtml.contains('allEpisodes')) {
          final inlineChapters = _extractInlineAllEpisodes(
            detailHtml,
            fallbackSlug: contentId,
            baseUrl: _urlBuilder.baseUrl,
          );
          if (inlineChapters.isNotEmpty) {
            chapters = inlineChapters;
          }
        }
        // Deduplicate chapters by url/id (handles duplicate pagination blocks
        // like xiutaku top+bottom nav, or misskon repeated page-link).
        if (chapters != null && chapters.isNotEmpty) {
          final seen = <String>{};
          final deduped = <Chapter>[];
          for (final ch in chapters) {
            final key = ch.url.isNotEmpty ? ch.url : ch.id;
            if (seen.add(key)) deduped.add(ch);
          }
          chapters = deduped;
          _logger.d(
            '$_sourceId: deduped to ${chapters.length} chapters for $contentId',
          );
        }
        // If chapters were extracted but current page is not among them,
        // add it as chapter 1 so the detail page itself is readable.
        // Requires explicit opt-in via chapters.addCurrentPageAsChapter=true.
        final addCurrentPageAsChapter =
            (chaptersCfg['addCurrentPageAsChapter'] as bool?) ?? false;
        if (addCurrentPageAsChapter &&
            chapters == null &&
            inlineRegexCfg is Map) {
          chapters = <Chapter>[];
        }
        if (addCurrentPageAsChapter && chapters != null && !usedInlineRegex) {
          if (chapters.isEmpty) {
            final configuredTitle = (chaptersCfg['defaultTitle'] as String?)
                ?.trim();
            final detailTitle = fields['title']?.toString().trim();
            final soleTitle =
                (configuredTitle != null && configuredTitle.isNotEmpty)
                ? configuredTitle
                : (detailTitle != null && detailTitle.isNotEmpty)
                ? detailTitle
                : '1';
            chapters.add(Chapter(id: contentId, title: soleTitle, url: url));
            _logger.d(
              '$_sourceId: added current page as sole chapter "$soleTitle" for $contentId',
            );
          } else {
            final currentPath = Uri.parse(url).path;
            final hasCurrent = chapters.any((ch) {
              final chPath = ch.url.startsWith('http')
                  ? Uri.parse(ch.url).path
                  : ch.url;
              return ch.id == contentId ||
                  chPath == currentPath ||
                  ch.id == currentPath;
            });
            // Series parent pages (`/tv/...` on dutamovie21, ngefilm,
            // pusatfilm21) only carry a trailer or a combined-embed player:
            // when real episode chapters (`/eps/...`) already exist, do NOT
            // prepend a synthetic `"1"` chapter for the parent itself.
            final isSeriesParent = RegExp(
              r'/(tv|series|season)(/|$)',
              caseSensitive: false,
            ).hasMatch(currentPath);
            final hasEpisodeChapters = chapters.any((ch) {
              final haystack = '${ch.url} ${ch.id}'.toLowerCase();
              return haystack.contains('/eps') ||
                  haystack.contains('/episode') ||
                  haystack.contains('eps-') ||
                  haystack.contains('episode-');
            });
            if (!hasCurrent && !(isSeriesParent && hasEpisodeChapters)) {
              chapters.insert(
                0,
                Chapter(id: currentPath, title: '1', url: url),
              );
              _logger.d(
                '$_sourceId: added current page as chapter 1 for $contentId',
              );
            } else if (!hasCurrent) {
              _logger.d(
                '$_sourceId: skipped synthetic chapter 1 for series parent '
                '$contentId with ${chapters.length} episode chapters',
              );
            }
          }
        }
      }

      var content = GenericContentMapper.toDetail(
        contentId,
        fields,
        sourceId: _sourceId,
        chapters: chapters,
      );

      final defaultLang = rawConfig['defaultLanguage'] as String?;
      if (defaultLang != null &&
          (content.language.isEmpty || content.language == 'unknown')) {
        content = content.copyWith(language: defaultLang);
      }

      final readerConfig = selectors['reader'] as Map<String, dynamic>?;
      List<String> detailImageUrls = const [];
      final hasChapters = chapters?.isNotEmpty == true;
      final shouldHydrateDetailImages =
          readerConfig != null &&
          !hasChapters &&
          readerConfig['visibleOnly'] != true &&
          (readerConfig['mode'] as String?) != 'chapterDataScript';
      if (shouldHydrateDetailImages) {
        final imagesDef = readerConfig['images'];
        final defMap = _toDefMap(imagesDef);
        if (defMap != null) {
          final sel = _readerImages.fieldDefToSelector(defMap);
          if (sel != null) {
            final seen = <String>{};
            detailImageUrls = _parser
                .extractList(docOf(), sel)
                .map((u) => u.trim())
                .where((u) => u.isNotEmpty)
                .map((u) => _readerImages.sanitizeImageUrl(u))
                .map((u) => _urlBuilder.resolve(u, const {}))
                .where((u) => seen.add(u))
                .toList();
          }
        }
      }

      if (detailImageUrls.isNotEmpty) {
        content = content.copyWith(
          imageUrls: detailImageUrls,
          pageCount: detailImageUrls.length,
        );
      }

      return AdapterDetailResult(content: content, imageUrls: detailImageUrls);
    } on DioException catch (e, stack) {
      if (e.type == DioExceptionType.cancel) rethrow;
      Logger().i(
        '[$_sourceId] getDetail ERROR (DioException): ${e.message}, statusCode=${e.response?.statusCode}',
      );
      Logger().i('[$_sourceId] stack: $stack');
      // 🚀 Re-throw Cloudflare 403 so WebViewSessionAdapter can handle it
      if (e.response?.statusCode == 403) {
        final cfMitigated = e.response?.headers.value('cf-mitigated');
        if (cfMitigated != null) {
          _logger.w(
            '[$_sourceId] detected Cloudflare 403 in detail page for $contentId, re-throwing for WebViewSessionAdapter',
          );
          rethrow;
        }
      }
      _logger.e('$_sourceId scraper detail failed for $contentId', error: e);
      FetchErrorReporter.notify(
        e,
        sourceId: _sourceId,
        url: url,
        feature: 'detail',
        statusCode: e.response?.statusCode,
      );
      return AdapterDetailResult(
        content: _emptyContent(contentId),
        imageUrls: [],
      );
    } catch (e, stack) {
      if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
      Logger().e('[$_sourceId] getDetail ERROR (Exception): $e');
      Logger().e('[$_sourceId] stack: $stack');
      _logger.e('$_sourceId scraper detail failed for $contentId', error: e);
      FetchErrorReporter.notify(
        e,
        sourceId: _sourceId,
        url: url,
        feature: 'detail',
      );
      return AdapterDetailResult(
        content: _emptyContent(contentId),
        imageUrls: [],
      );
    }
  }

  // ── fetchRelated / fetchComments ───────────────────────────────────────────

  Future<List<Content>> _fetchRelatedImpl(
    String contentId,
    Map<String, dynamic> rawConfig, {
    CancelToken? cancelToken,
  }) async {
    final scraper = rawConfig['scraper'] as Map<String, dynamic>?;
    final urlPatternsCfg =
        (scraper?['urlPatterns'] as Map<String, dynamic>?) ?? {};
    final detailTemplate = _searchRouting.patternUrl(urlPatternsCfg, 'detail');
    if (detailTemplate.isEmpty) return const [];

    final selectors = (scraper?['selectors'] as Map<String, dynamic>?) ?? {};
    final relatedCfg = selectors['related'] as Map<String, dynamic>?;
    if (relatedCfg == null) return const [];

    final containerSel = relatedCfg['container'] as String?;
    final fieldsConfig =
        (relatedCfg['fields'] as Map<String, dynamic>?) ?? const {};
    if (containerSel == null || containerSel.isEmpty || fieldsConfig.isEmpty) {
      return const [];
    }

    final url = _urlBuilder.buildDetailUrl(
      detailTemplate,
      _normalizedContentId(contentId, rawConfig),
    );
    final requestHeaders = _resolveRequestHeaders(
      rawConfig,
      fallbackReferer: url,
    );

    try {
      final response = await _executeRequest<Response<String>>(
        () => _dio.get<String>(
          url,
          cancelToken: cancelToken,
          options: Options(
            responseType: ResponseType.plain,
            headers: requestHeaders,
          ),
        ),
      );
      // Related fetch honors the same opt-in shell transform as the other
      // scraper surfaces.
      final relatedHtml = _applyScraperResponseTransform(
        response.data ?? '',
        rawConfig,
      );
      // DOM parse + extraction runs on a worker isolate; only the raw
      // response string and JSON-safe config cross the boundary.
      final parsed = await extractListPageInIsolate(
        relatedHtml,
        job: shared.ListPageJob(container: containerSel, fields: fieldsConfig),
        pageUrl: url,
        baseUrl: _urlBuilder.baseUrl,
      );
      final rawItems =
          (parsed['items'] as List?)?.cast<Map<String, dynamic>>() ?? const [];
      if (rawItems.isEmpty) return const [];

      final defaultLang = rawConfig['defaultLanguage'] as String?;
      final seenIds = <String>{};
      final related = <Content>[];

      for (final fields in rawItems) {
        var item = GenericContentMapper.toListItem(fields, sourceId: _sourceId);

        if (defaultLang != null &&
            (item.language.isEmpty || item.language == 'unknown')) {
          item = item.copyWith(language: defaultLang);
        }

        if (item.id.isEmpty ||
            item.id == contentId ||
            seenIds.contains(item.id)) {
          continue;
        }

        seenIds.add(item.id);
        related.add(item);
      }

      return related;
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) rethrow;
      // 🚀 Re-throw Cloudflare 403 so WebViewSessionAdapter can handle it
      if (e.response?.statusCode == 403) {
        final cfMitigated = e.response?.headers.value('cf-mitigated');
        if (cfMitigated != null) {
          _logger.w(
            '$_sourceId detected Cloudflare 403 in related content for $contentId, re-throwing for WebViewSessionAdapter',
          );
          rethrow;
        }
      }
      _logger.e(
        '$_sourceId scraper related fetch failed for $contentId',
        error: e,
      );
      return const [];
    } catch (e) {
      if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
      _logger.e(
        '$_sourceId scraper related fetch failed for $contentId',
        error: e,
      );
      return const [];
    }
  }

  Future<List<Comment>> _fetchCommentsImpl(
    String contentId,
    Map<String, dynamic> rawConfig, {
    CancelToken? cancelToken,
  }) async {
    final scraper = rawConfig['scraper'] as Map<String, dynamic>?;
    final urlPatternsCfg =
        (scraper?['urlPatterns'] as Map<String, dynamic>?) ?? {};
    final detailTemplate = _searchRouting.patternUrl(urlPatternsCfg, 'detail');
    if (detailTemplate.isEmpty) return const [];

    final selectors = (scraper?['selectors'] as Map<String, dynamic>?) ?? {};
    final detailCfg = selectors['detail'] as Map<String, dynamic>?;
    final commentsCfg =
        (detailCfg?['comments'] as Map<String, dynamic>?) ??
        (selectors['comments'] as Map<String, dynamic>?);
    if (commentsCfg == null) return const [];

    final url = _urlBuilder.buildDetailUrl(
      detailTemplate,
      _normalizedContentId(contentId, rawConfig),
    );
    String? cachedDetailHtml;
    final detailRequestHeaders = _resolveRequestHeaders(
      rawConfig,
      fallbackReferer: url,
    );

    // 1) API-first comments path (e.g. HentaiFox includes/comments.php)
    final commentsEndpoint = commentsCfg['endpoint'] as String?;
    if (commentsEndpoint != null && commentsEndpoint.isNotEmpty) {
      try {
        final galleryIdParam =
            (commentsCfg['galleryIdParam'] as String?) ?? 'gallery_id';
        final commentsUrl = _urlBuilder.resolve(commentsEndpoint, const {});

        // comments.php is protected by CSRF/session checks.
        final detailResponse = await _executeRequest<Response<String>>(
          () => _dio.get<String>(
            url,
            cancelToken: cancelToken,
            options: Options(
              responseType: ResponseType.plain,
              headers: detailRequestHeaders,
            ),
          ),
        );
        cachedDetailHtml = detailResponse.data;

        final csrfToken = _extractCsrfToken(cachedDetailHtml ?? '');
        final cookieHeader = _buildCookieHeader(detailResponse.headers);
        final requestHeaders = <String, dynamic>{
          ...detailRequestHeaders,
          'Referer': url,
          'Origin': Uri.parse(url).origin,
          'X-Requested-With': 'XMLHttpRequest',
          if (csrfToken != null && csrfToken.isNotEmpty)
            'X-CSRF-TOKEN': csrfToken,
          if (cookieHeader.isNotEmpty) 'Cookie': cookieHeader,
        };

        final response = await _executeRequest<Response<dynamic>>(
          () => _dio.post<dynamic>(
            commentsUrl,
            cancelToken: cancelToken,
            data: {galleryIdParam: contentId},
            options: Options(
              contentType: Headers.formUrlEncodedContentType,
              responseType: ResponseType.plain,
              headers: requestHeaders,
              validateStatus: (status) => status != null && status < 500,
            ),
          ),
        );

        if (response.statusCode != 200) {
          _logger.w(
            '$_sourceId comments API returned ${response.statusCode} for $contentId',
          );
        }

        final apiComments = _parseApiComments(response.data);
        if (apiComments.isNotEmpty) {
          return apiComments;
        }
      } catch (e) {
        if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
        // 🚀 Re-throw Cloudflare 403 so WebViewSessionAdapter can handle it
        if (e is DioException && e.response?.statusCode == 403) {
          final cfMitigated = e.response?.headers.value('cf-mitigated');
          if (cfMitigated != null) {
            _logger.w(
              '$_sourceId detected Cloudflare 403 in comments API for $contentId, re-throwing for WebViewSessionAdapter',
            );
            rethrow;
          }
        }
        _logger.w('$_sourceId comments API failed for $contentId', error: e);
      }
    }

    // 2) HTML fallback comments path

    final containerSel = commentsCfg['container'] as String?;
    final fieldsConfig =
        (commentsCfg['fields'] as Map<String, dynamic>?) ?? const {};
    if (containerSel == null || containerSel.isEmpty || fieldsConfig.isEmpty) {
      return const [];
    }

    try {
      final html =
          cachedDetailHtml ??
          (await _executeRequest<Response<String>>(
            () => _dio.get<String>(
              url,
              cancelToken: cancelToken,
              options: Options(
                responseType: ResponseType.plain,
                headers: detailRequestHeaders,
              ),
            ),
          )).data ??
          '';
      final doc = _parser.parse(html);
      final commentEls = _parser.selectAll(doc, containerSel);
      if (commentEls.isEmpty) return const [];

      final seenIds = <String>{};
      final comments = <Comment>[];

      for (final el in commentEls) {
        final fields = _extractElementFields(el, fieldsConfig);

        final id = (fields['id']?.toString() ?? '').trim();
        final username = (fields['username']?.toString() ?? '').trim();
        final body = (fields['body']?.toString() ?? '').trim();
        if (id.isEmpty || username.isEmpty || body.isEmpty) continue;
        if (seenIds.contains(id)) continue;

        final avatarRaw = (fields['avatarUrl']?.toString() ?? '').trim();
        final avatar = avatarRaw.isEmpty
            ? null
            : _urlBuilder.resolve(avatarRaw, const {});
        final postDateRaw = (fields['postDate']?.toString() ?? '').trim();

        comments.add(
          Comment(
            id: id,
            username: username,
            body: body,
            avatarUrl: avatar,
            postDate: _parseRelativeOrAbsoluteDate(postDateRaw),
          ),
        );
        seenIds.add(id);
      }

      return comments;
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) rethrow;
      // 🚀 Re-throw Cloudflare 403 so WebViewSessionAdapter can handle it
      if (e.response?.statusCode == 403) {
        final cfMitigated = e.response?.headers.value('cf-mitigated');
        if (cfMitigated != null) {
          _logger.w(
            '$_sourceId detected Cloudflare 403 in HTML comments for $contentId, re-throwing for WebViewSessionAdapter',
          );
          rethrow;
        }
      }
      _logger.e(
        '$_sourceId scraper comments fetch failed for $contentId',
        error: e,
      );
      return const [];
    } catch (e) {
      if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
      _logger.e(
        '$_sourceId scraper comments fetch failed for $contentId',
        error: e,
      );
      return const [];
    }
  }

  String? _extractCsrfToken(String html) {
    if (html.isEmpty) return null;

    final doc = _parser.parse(html);
    final metaEls = _parser.selectAll(doc, 'meta[name="csrf-token"]');
    final token = metaEls.isNotEmpty
        ? metaEls.first.attributes['content']?.trim()
        : null;
    if (token != null && token.isNotEmpty) {
      return token;
    }

    return RegExp(
      '<meta\\s+name=["\\\']csrf-token["\\\']\\s+content=["\\\']([^"\\\']+)["\\\']',
      caseSensitive: false,
    ).firstMatch(html)?.group(1);
  }

  String _buildCookieHeader(Headers headers) {
    final setCookies = headers.map['set-cookie'];
    if (setCookies == null || setCookies.isEmpty) return '';

    final cookiePairs = setCookies
        .map((raw) => raw.split(';').first.trim())
        .where((pair) => pair.isNotEmpty)
        .toSet();

    return cookiePairs.join('; ');
  }
  // ── Private: field extraction ──────────────────────────────────────────────

  // Extract a fields map from a full [dom.Document] (detail pages).
  // ── chaotic_payload decoding (Next.js obfuscated JSON) ─────────────────────
  //
  // Nicomanga (2026-08 redesign) embeds detail/reader data as
  // `self.__next_f.push([1,"<obfuscated>"])` where each character is
  // `char - 0x4E00` then XOR'd with a rotating key byte:
  //   `(codePointAt(i) - 19968) ^ key.charCodeAt(i % key.length)`
  // The key is fixed per site (nicomanga: "NicoMangaX2"), config-driven
  // via `scraper.selectors.detail.chaoticKey` / `reader.chaoticKey`.

  // ── tagsFromSeries ──────────────────────────────────────────────────────
  //
  // Optional `detail.tagsFromSeries`: when an episode page carries no
  // taxonomy (anihentai episode pages are tagless), fetch the linked series
  // page (`/hentai/{series}`) and borrow its tags. Config:
  //   "tagsFromSeries": {
  //     "enabled": true,             // or simply `true`
  //     "linkSelector": "a.series",  // optional; defaults tried otherwise
  //     "fields": {...}              // optional; defaults to detail fields
  //   }
  // Returns the materialized series field map, or null when disabled,
  // unresolvable, or failed. The caller merges only missing taxonomy keys.
  Future<Map<String, dynamic>?> _fetchTagsFromSeries({
    required Map<String, dynamic> detailCfg,
    required Map<String, dynamic> fieldsConfig,
    required String pageUrl,
    required dom.Document Function() docOf,
    required Map<String, dynamic> rawConfig,
    required Map<String, dynamic> requestHeaders,
    required Map<String, dynamic> urlPatternsCfg,
    CancelToken? cancelToken,
  }) async {
    final tfs = detailCfg['tagsFromSeries'];
    if (tfs == null || tfs == false) return null;
    final tfsMap = tfs is Map<String, dynamic>
        ? tfs
        : const <String, dynamic>{};
    if (tfsMap['enabled'] == false) return null;

    String? seriesHref;
    final doc = docOf();
    final linkSelector = (tfsMap['linkSelector'] as String?)?.trim() ?? '';
    if (linkSelector.isNotEmpty) {
      seriesHref = doc.querySelector(linkSelector)?.attributes['href']?.trim();
    } else {
      const candidates = [
        'a[href*="/series/"]',
        'a[href*="/serie/"]',
        'a[href*="/hentai/"]',
        'a[href*="/anime/"]',
      ];
      for (final sel in candidates) {
        for (final anchor in doc.querySelectorAll(sel)) {
          final href = (anchor.attributes['href'] ?? '').trim();
          if (href.isEmpty) continue;
          final resolved = Uri.parse(pageUrl).resolve(href).toString();
          if (resolved != pageUrl) {
            seriesHref = href;
            break;
          }
        }
        if (seriesHref != null) break;
      }
    }
    if (seriesHref == null || seriesHref.isEmpty) return null;
    final seriesUrl = Uri.parse(pageUrl).resolve(seriesHref).toString();
    if (seriesUrl == pageUrl) return null;

    try {
      final response = await _executeRequest<Response<String>>(
        () => _dio.get<String>(
          seriesUrl,
          cancelToken: cancelToken,
          options: Options(
            responseType: ResponseType.plain,
            headers: requestHeaders,
            validateStatus: (status) => status != null && status < 500,
          ),
        ),
      );
      final seriesHtml = _applyScraperResponseTransform(
        response.data ?? '',
        rawConfig,
      );
      if (seriesHtml.trim().isEmpty) return null;
      final seriesFieldsConfig =
          (tfsMap['fields'] as Map?)?.cast<String, dynamic>() ?? fieldsConfig;
      final extracted = await extractDocumentFieldsInIsolate(
        seriesHtml,
        fields: seriesFieldsConfig,
        baseUrl: _urlBuilder.baseUrl,
        genrePrefixes: GenericScraperAdapter._taxonomyPrefix(
          urlPatternsCfg,
          'genreSearch',
        ),
        tagPrefixes: GenericScraperAdapter._taxonomyPrefix(
          urlPatternsCfg,
          'tagSearch',
        ),
      );
      if (extracted.isEmpty) return null;
      _logger.d('$_sourceId tagsFromSeries: borrowed tags from $seriesUrl');
      return _materializeTagRows(extracted);
    } catch (e) {
      if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
      _logger.w('$_sourceId tagsFromSeries fetch failed: $e');
      return null;
    }
  }

  static bool _isEmptyFieldValue(Object? value) {
    if (value == null) return true;
    if (value is String) return value.trim().isEmpty;
    if (value is List) return value.isEmpty;
    if (value is Map) return value.isEmpty;
    return false;
  }

  /// Fills taxonomy keys missing (or empty) on the episode page from the
  /// linked series page. Non-taxonomy keys (title, cover, …) are untouched.
  void _mergeMissingTagFields(
    Map<String, dynamic> fields,
    Map<String, dynamic> series,
  ) {
    const tagKeys = [
      'tagObjects',
      'tags',
      'tag',
      'genres',
      'genre',
      'categories',
      'category',
    ];
    for (final key in tagKeys) {
      if (!_isEmptyFieldValue(fields[key]) || _isEmptyFieldValue(series[key])) {
        continue;
      }
      fields[key] = series[key];
    }
  }

  /// Rebuilds `Tag` entities for keys listed in [shared.tagMapKeysMarker]
  /// and strips the marker so mappers never see it.
  Map<String, dynamic> _materializeTagRows(Map<String, dynamic> result) {
    final marker = result[shared.tagMapKeysMarker];
    if (marker is List && marker.isNotEmpty) {
      for (final key in marker.whereType<String>()) {
        final rows = result[key];
        if (rows is List) {
          result[key] = rows
              .whereType<Map<String, dynamic>>()
              .map(shared.tagFromRow)
              .toList();
        }
      }
      result.remove(shared.tagMapKeysMarker);
    }
    return result;
  }

  // Map a decoded chaotic detail payload to canonical detail fields.
  // Payload shape (nicomanga): `{"manga": {...}, "chapters_list": [...]}`.
  // All config keys are optional; missing keys fall back to existing
  // behavior. Multi-valued fields come through as comma-separated strings
  // for compatibility with the DOM extraction path.
  Map<String, dynamic> _extractChaoticDetailFields(
    Map<String, dynamic> payload,
    Map<String, dynamic> detailCfg,
  ) {
    final manga = (payload['manga'] as Map<String, dynamic>?) ?? const {};
    final cfg = (detailCfg['chaotic'] as Map<String, dynamic>?) ?? const {};
    String strVal(String key) => (manga[key]?.toString() ?? '').trim();
    List<String> listVal(String key) =>
        strVal(key)
            .split(',')
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty)
            .toList();
    List<Map<String, dynamic>> objectsOf(String listKey) =>
        ((manga[listKey] as List?) ?? const [])
            .whereType<Map<String, dynamic>>()
            .toList();

    final fields = <String, dynamic>{};
    final title = strVal(cfg['title'] ?? 'n');
    if (title.isNotEmpty) fields['title'] = title;
    final cover = strVal(cfg['coverUrl'] ?? 'c');
    if (cover.isNotEmpty) {
      fields['coverUrl'] = _readerImages.sanitizeImageUrl(cover);
    }
    final author = strVal(cfg['author'] ?? 'a');
    if (author.isNotEmpty) fields['author'] = author;

    final tagObjs = objectsOf(cfg['genresList'] ?? 'genres_list');
    if (tagObjs.isNotEmpty) {
      fields['tagObjects'] = tagObjs.map((t) {
        final n = t['n']?.toString() ?? '';
        final ur = t['ur']?.toString() ?? '';
        var type = 'tag';
        var slug = '';
        final uri = Uri.tryParse(ur);
        if (uri != null && uri.pathSegments.isNotEmpty) {
          final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
          if (segments.length >= 2) {
            type = segments[segments.length - 2].toLowerCase();
            slug = segments.last.toLowerCase();
          } else if (segments.isNotEmpty) {
            slug = segments.last.toLowerCase();
          }
        }
        return <String, dynamic>{
          'name': n,
          'type': type,
          'slug': slug,
          'count': 0,
        };
      }).toList();
    } else {
      final genreStr = strVal(cfg['genres'] ?? 'genres');
      if (genreStr.isNotEmpty) {
        fields['tags'] = listVal(cfg['genres'] ?? 'genres');
      }
    }

    final description = strVal(cfg['description'] ?? 'description');
    if (description.isNotEmpty) fields['description'] = description;
    final status = strVal(cfg['status'] ?? 'status_text');
    if (status.isNotEmpty) fields['status'] = status;

    return fields;
  }

  // Build chapter list from a decoded chaotic payload's `chapters_list`.
  // Each entry carries a display name (`n`) and absolute URL (`ur`) —
  // the URL is used verbatim as the chapter id (it already includes the
  // full `/manga{id}/{slug}/chapter-...` path).
  List<Chapter>? _chaoticChapters(Map<String, dynamic> payload) {
    final raw = (payload['chapters_list'] as List?) ?? const [];
    if (raw.isEmpty) return null;
    final chapters = <Chapter>[];
    for (final entry in raw.whereType<Map<String, dynamic>>()) {
      final url = entry['ur']?.toString() ?? '';
      final title = entry['n']?.toString() ?? '';
      if (url.isEmpty || title.isEmpty) continue;
      chapters.add(Chapter(id: url, title: title, url: url));
    }
    return chapters.isEmpty ? null : chapters;
  }

  // Extract a fields map from a single [dom.Element] (list items / chapters).
  // Delegates to the shared pure implementation so `Isolate.run()` jobs
  // extract list-item fields identically off-isolate.
  Map<String, dynamic> _extractElementFields(
    dom.Element el,
    Map<String, dynamic> fieldsConfig,
  ) => shared.extractElementFields(
    _parser,
    el,
    fieldsConfig,
    _urlBuilder.baseUrl,
  );

  // Map one decoded JSON chapter item to canonical chapter fields for the
  // `json` chapters mode. `{id}`/`{contentId}` in a `template` resolve to
  // the detail content id; any other `{key}` resolves to the item value at
  // that dot path, and an unresolved placeholder empties the whole field
  // (so a row missing its slug never yields a half-built id/url).
  Map<String, dynamic> _jsonChapterFields(
    Map<String, dynamic> item,
    Map<String, dynamic> fieldsConfig,
    String contentId,
  ) {
    // Percent-encode each slug component so a hostile/broken slug cannot
    // inject path traversal (`..`), query (`?a=b`), or fragment (`#x`)
    // into a built URL. Intentional `/` separators inside an id/slug are
    // preserved segment by segment.
    // Dot segments are double-encoded (`%252E`): single-encoded `%2E`
    // would still be normalized away as `.`/`..` by Uri resolution.
    String encodeSlugComponents(String raw) => raw
        .split('/')
        .map(
          (seg) => (seg == '.' || seg == '..')
              ? seg.replaceAll('.', '%252E')
              : Uri.encodeComponent(seg),
        )
        .join('/');
    final out = <String, dynamic>{};
    for (final entry in fieldsConfig.entries) {
      final def = entry.value;
      if (def is! Map) continue;
      final path = (def['path'] ?? def['selector'])?.toString() ?? '';
      final template = def['template']?.toString();
      String value;
      if (template != null && template.isNotEmpty) {
        var unresolved = false;
        final encodePlaceholders = entry.key == 'url' || entry.key == 'id';
        value = template.replaceAllMapped(RegExp(r'\{([^{}]+)\}'), (match) {
          final key = match.group(1)!;
          final raw = (key == 'id' || key == 'contentId')
              ? contentId
              : resolvePath(item, key)?.toString().trim() ?? '';
          if (raw.isEmpty) unresolved = true;
          return encodePlaceholders ? encodeSlugComponents(raw) : raw;
        });
        if (unresolved) value = '';
      } else {
        if (path.isEmpty) continue;
        value = resolvePath(item, path)?.toString().trim() ?? '';
        final regexSrc = def['regex']?.toString();
        if (value.isNotEmpty && regexSrc != null && regexSrc.isNotEmpty) {
          final regex = SecondaryFetchSpec.cachedRegex(regexSrc);
          final match = regex?.firstMatch(value);
          value = match == null
              ? ''
              : (match.groupCount >= 1
                    ? (match.group(1) ?? '')
                    : (match.group(0) ?? ''));
        }
      }
      if (value.isEmpty) continue;
      if (entry.key == 'url') {
        // Plain (non-template) slug values get the same component encoding
        // unless they already are absolute http(s) URLs.
        final parsedValue = Uri.tryParse(value);
        final isAbsoluteHttp =
            parsedValue != null &&
            (parsedValue.scheme == 'http' || parsedValue.scheme == 'https') &&
            parsedValue.host.isNotEmpty;
        if (!isAbsoluteHttp && !(template != null && template.isNotEmpty)) {
          value = encodeSlugComponents(value);
        }
        // Chapter URLs are stored absolute (same as DOM href extraction);
        // resolve against the normalized base (no doubled/missing slashes,
        // non-http(s) schemes rejected).
        value = _resolveJsonChapterUrl(value);
        if (value.isEmpty) continue;
      }
      out[entry.key] = value;
    }
    return out;
  }

  // Resolve a built chapter URL against the normalized source base: RFC
  // resolution collapses doubled/missing slashes, absolute http(s) URLs
  // pass through normalized, and any other scheme is rejected (empty).
  String _resolveJsonChapterUrl(String value) {
    final trimmed = value.trim();
    // Protocol-relative values (`//evil.example/...`) would replace the
    // source host on resolution; reject them outright.
    if (trimmed.startsWith('//')) return '';
    final parsed = Uri.tryParse(trimmed);
    if (parsed == null) return '';
    if (!parsed.hasScheme && parsed.host.isNotEmpty) return '';
    final base = Uri.tryParse(_urlBuilder.baseUrl.trim());
    if (base == null ||
        (base.scheme != 'http' && base.scheme != 'https') ||
        base.host.isEmpty) {
      return '';
    }
    if (parsed.hasScheme) {
      return (parsed.scheme == 'http' || parsed.scheme == 'https') &&
              parsed.host.isNotEmpty
          ? parsed.toString()
          : '';
    }
    final resolved = base.resolveUri(parsed);
    return (resolved.scheme == 'http' || resolved.scheme == 'https') &&
            resolved.host.isNotEmpty
        ? resolved.toString()
        : '';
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

  DateTime? _parseRelativeOrAbsoluteDate(String raw) {
    if (raw.isEmpty) return null;

    final absolute = DateTime.tryParse(raw);
    if (absolute != null) return absolute;

    final now = DateTime.now();
    final normalized = raw
        .toLowerCase()
        .replaceFirst(RegExp(r'^(posted|date)\s*:\s*'), '')
        .trim();

    if (normalized == 'just now' || normalized == 'today') return now;
    if (normalized == 'yesterday') {
      return now.subtract(const Duration(days: 1));
    }

    final match = RegExp(
      r'^(\d+|a|an)\s+(second|minute|hour|day|week|month|year)s?\s+ago$',
    ).firstMatch(normalized);
    if (match == null) return null;

    final quantityRaw = match.group(1) ?? '0';
    final unit = match.group(2) ?? '';
    final quantity = (quantityRaw == 'a' || quantityRaw == 'an')
        ? 1
        : (int.tryParse(quantityRaw) ?? 0);
    if (quantity <= 0) return null;

    switch (unit) {
      case 'second':
        return now.subtract(Duration(seconds: quantity));
      case 'minute':
        return now.subtract(Duration(minutes: quantity));
      case 'hour':
        return now.subtract(Duration(hours: quantity));
      case 'day':
        return now.subtract(Duration(days: quantity));
      case 'week':
        return now.subtract(Duration(days: quantity * 7));
      case 'month':
        return now.subtract(Duration(days: quantity * 30));
      case 'year':
        return now.subtract(Duration(days: quantity * 365));
      default:
        return null;
    }
  }

  List<Comment> _parseApiComments(dynamic data) {
    List<dynamic> rows;

    if (data is List) {
      rows = data;
    } else if (data is String) {
      final decoded = json.decode(data);
      if (decoded is List) {
        rows = decoded;
      } else {
        return const [];
      }
    } else {
      return const [];
    }

    final comments = <Comment>[];
    final seenIds = <String>{};

    for (final row in rows) {
      if (row is! Map) continue;

      final id = (row['comment_id'] ?? '').toString().trim();
      final username = (row['user_name'] ?? '').toString().trim();
      final body = (row['comment'] ?? '').toString().trim();
      if (id.isEmpty || username.isEmpty || body.isEmpty) continue;
      if (seenIds.contains(id)) continue;

      final avatarRaw = (row['user_avatar'] ?? '').toString().trim();
      String? avatarUrl;
      if (avatarRaw.isNotEmpty) {
        if (avatarRaw.startsWith('http://') ||
            avatarRaw.startsWith('https://')) {
          avatarUrl = avatarRaw;
        } else if (avatarRaw.startsWith('/')) {
          avatarUrl = _urlBuilder.resolve(avatarRaw, const {});
        } else {
          avatarUrl = _urlBuilder.resolve('/uploads/$avatarRaw', const {});
        }
      }

      final postedRaw = (row['posted'] ?? '').toString().trim();

      comments.add(
        Comment(
          id: id,
          username: username,
          body: body,
          avatarUrl: avatarUrl,
          postDate: _parseRelativeOrAbsoluteDate(postedRaw),
        ),
      );
      seenIds.add(id);
    }

    return comments;
  }

  /// Extracts episodes from Nontonanime-style inline `const allEpisodes = [...]`
  /// + `const animeSlug = "..."` scripts when DOM only renders the `WATCH` CTA.
  List<Chapter> _extractInlineAllEpisodes(
    String html, {
    required String fallbackSlug,
    required String baseUrl,
  }) {
    final arrayMatch = RegExp(
      r'const\s+allEpisodes\s*=\s*(\[.*?\])\s*;',
      dotAll: true,
    ).firstMatch(html);
    if (arrayMatch == null) return const [];
    Object? decoded;
    try {
      decoded = jsonDecode(arrayMatch.group(1)!);
    } catch (_) {
      return const [];
    }
    if (decoded is! List || decoded.isEmpty) return const [];

    final slugMatch = RegExp(r'''const\s+animeSlug\s*=\s*(['"])([^'"]+)\1''')
        .firstMatch(html);
    final slug = (slugMatch?.group(2)?.trim().isNotEmpty == true)
        ? slugMatch!.group(2)!.trim()
        : fallbackSlug;
    final cleanBase = baseUrl.endsWith('/')
        ? baseUrl.substring(0, baseUrl.length - 1)
        : baseUrl;

    final out = <Chapter>[];
    for (final item in decoded) {
      if (item is! Map) continue;
      final epRaw = item['episode_number']?.toString().trim() ?? '';
      if (epRaw.isEmpty) continue;
      final epNum = epRaw.endsWith('.0')
          ? epRaw.substring(0, epRaw.length - 2)
          : epRaw;
      final epTitle = (item['title'] ?? '').toString().trim();
      final chId = '$slug-episode-$epNum';
      final title = epTitle.isNotEmpty
          ? 'EP $epNum - $epTitle'
          : 'Episode $epNum';
      out.add(Chapter(id: chId, title: title, url: '$cleanBase/$chId'));
    }
    return out;
  }

  static final RegExp _placeholderPattern = RegExp(r'\{([^{}]+)\}');
  static final RegExp _validPercentOrPlain = RegExp(r'%[0-9A-Fa-f]{2}|[^%]+|%');
  static final RegExp _controlOrBackslash = RegExp(r'[\x00-\x1f\x7f\\]');
  static final RegExp _leadingSchemePattern = RegExp(
    r'^([a-zA-Z][a-zA-Z0-9+.-]*)://',
  );
  static final RegExp _leadingNonPathSchemePattern = RegExp(
    r'^(?:[a-zA-Z][a-zA-Z0-9+.-]*:|[^/?#]*[{}][^/?#]*://)',
  );
  // Conservative static guard against classic nested-quantifier ReDoS shapes
  // such as `(a+)+`, `(\w*)*`, or `([^/]+){2,}`.
  static final RegExp _nestedQuantifierPattern = RegExp(
    r'\((?:[^()\\]|\\.)*(?:[+*]|\{\d+,?\d*\})(?:[^()\\]|\\.)*\)(?:[+*?]|\{\d+,?\d*\})',
  );
  static const int _maxInlineRegexPatternLength = 512;
  static const int _maxInlineRegexRules = 8;
  static const int _defaultInlineRegexMaxHtmlLength = 2 * 1024 * 1024;
  static const int _maxInlineRegexMaxHtmlLength = 5 * 1024 * 1024;
  static const int _defaultInlineRegexTimeoutMs = 500;
  static const int _minInlineRegexTimeoutMs = 50;
  static const int _maxInlineRegexTimeoutMs = 5000;
  static const int _defaultInlineRegexMaxMatches = 2000;
  static const int _maxInlineRegexMaxMatches = 10000;
  static const int _defaultInlineRegexMaxChapters = 500;
  static const int _maxInlineRegexMaxChapters = 5000;
  static const int _maxInlineRegexOutputChars = 512 * 1024;

  /// Extracts chapters by scanning [html] with a config-driven regex
  /// (`chapters.inlineRegex`) inside a killable isolate with a hard deadline.
  /// Supports capture-group templates plus `{pageId}`/`{contentId}`/`{id}`
  /// injection for `id`, `title`, `url`, `dedupeKey`, `preferValue`/
  /// `preferOrder` quality ranking, numeric-aware `sortKey`/`sortOrder`,
  /// ordered `fallbackPatterns` (primary wins per `dedupeKey`; fallbacks fill
  /// missing keys only), and shared global `maxMatches`/`maxChapters`/
  /// `maxHtmlLength`/`timeoutMs` bounds.
  ///
  /// Returns an empty list on missing/invalid/overlong/unsafe patterns,
  /// oversized HTML input, timeout, or when no valid chapter matches are
  /// found, leaving callers to fall back cleanly.
  Future<List<Chapter>> _extractInlineChaptersByRegex(
    String html,
    Map<String, dynamic> config, {
    required String contentId,
  }) async {
    final maxHtmlLength = _clampInt(
      config['maxHtmlLength'],
      defaultValue: _defaultInlineRegexMaxHtmlLength,
      min: 1,
      max: _maxInlineRegexMaxHtmlLength,
    );
    if (html.isEmpty || html.length > maxHtmlLength) {
      return const [];
    }

    final parentIdTemplate = _trimmedString(config['id']);
    final effectiveParentIdTemplate = parentIdTemplate.isNotEmpty
        ? parentIdTemplate
        : '{0}';
    final parentTitleTemplate = _trimmedString(config['title']);
    final parentUrlTemplate = _trimmedString(config['url']);
    final parentDedupeKeyTemplate = _trimmedString(config['dedupeKey']);
    final parentPreferValueTemplate = _trimmedString(config['preferValue']);
    final parentSortKeyTemplate = _trimmedString(config['sortKey']);
    final sortOrder = _trimmedString(config['sortOrder']).toLowerCase();
    final sortDesc = sortOrder == 'desc';
    final parentPreferRanks = _parsePreferRanks(config['preferOrder']);

    final rules =
        <
          ({
            String pattern,
            String idTemplate,
            String titleTemplate,
            String urlTemplate,
            String dedupeKeyTemplate,
            String preferValueTemplate,
            Map<String, int> preferRanks,
            int unrankedValue,
            String sortKeyTemplate,
          })
        >[];

    void addRule(Map<String, dynamic> ruleConfig, {required bool isPrimary}) {
      if (rules.length >= _maxInlineRegexRules) return;
      final pattern = _trimmedString(ruleConfig['pattern']);
      if (pattern.isEmpty || pattern.length > _maxInlineRegexPatternLength) {
        return;
      }
      if (_nestedQuantifierPattern.hasMatch(pattern)) {
        _logger.w(
          '$_sourceId inlineRegex: unsafe nested quantifier "$pattern"',
        );
        return;
      }
      // Validate compilation once on the caller side (and warm cache) before
      // spawning an isolate.
      if (SecondaryFetchSpec.cachedRegex(pattern) == null) {
        _logger.w('$_sourceId inlineRegex: invalid pattern "$pattern"');
        return;
      }

      final idTemplate = !isPrimary && ruleConfig.containsKey('id')
          ? _trimmedString(ruleConfig['id'])
          : effectiveParentIdTemplate;
      final effectiveIdTemplate = idTemplate.isNotEmpty
          ? idTemplate
          : effectiveParentIdTemplate;
      final titleTemplate = !isPrimary && ruleConfig.containsKey('title')
          ? _trimmedString(ruleConfig['title'])
          : parentTitleTemplate;
      final urlTemplate = !isPrimary && ruleConfig.containsKey('url')
          ? _trimmedString(ruleConfig['url'])
          : parentUrlTemplate;
      if (urlTemplate.isNotEmpty && !_isSafeUrlTemplate(urlTemplate)) {
        _logger.w('$_sourceId inlineRegex: unsafe URL template "$urlTemplate"');
        return;
      }
      final dedupeKeyTemplate =
          !isPrimary && ruleConfig.containsKey('dedupeKey')
          ? _trimmedString(ruleConfig['dedupeKey'])
          : parentDedupeKeyTemplate;
      final preferValueTemplate =
          !isPrimary && ruleConfig.containsKey('preferValue')
          ? _trimmedString(ruleConfig['preferValue'])
          : parentPreferValueTemplate;
      final sortKeyTemplate = !isPrimary && ruleConfig.containsKey('sortKey')
          ? _trimmedString(ruleConfig['sortKey'])
          : parentSortKeyTemplate;
      final preferRanks = !isPrimary && ruleConfig.containsKey('preferOrder')
          ? _parsePreferRanks(ruleConfig['preferOrder'])
          : parentPreferRanks;

      rules.add((
        pattern: pattern,
        idTemplate: effectiveIdTemplate,
        titleTemplate: titleTemplate,
        urlTemplate: urlTemplate,
        dedupeKeyTemplate: dedupeKeyTemplate,
        preferValueTemplate: preferValueTemplate,
        preferRanks: preferRanks,
        unrankedValue: preferRanks.length,
        sortKeyTemplate: sortKeyTemplate,
      ));
    }

    addRule(config, isPrimary: true);
    final rawFallbacks = config['fallbackPatterns'];
    if (rawFallbacks is List) {
      // Bound inspected fallback entries (not only accepted rules) so rejected
      // entries cannot force unbounded caller-side regex validation.
      var inspectedFallbacks = 0;
      for (final raw in rawFallbacks) {
        if (inspectedFallbacks >= _maxInlineRegexRules - 1) break;
        inspectedFallbacks++;
        if (raw is Map) {
          addRule(raw.cast<String, dynamic>(), isPrimary: false);
        }
      }
    }
    if (rules.isEmpty) {
      return const [];
    }

    final maxMatches = _clampInt(
      config['maxMatches'],
      defaultValue: _defaultInlineRegexMaxMatches,
      min: 1,
      max: _maxInlineRegexMaxMatches,
    );
    final maxChapters = _clampInt(
      config['maxChapters'],
      defaultValue: _defaultInlineRegexMaxChapters,
      min: 1,
      max: _maxInlineRegexMaxChapters,
    );
    final timeoutMs = _clampInt(
      config['timeoutMs'],
      defaultValue: _defaultInlineRegexTimeoutMs,
      min: _minInlineRegexTimeoutMs,
      max: _maxInlineRegexTimeoutMs,
    );

    final deadline = Stopwatch()..start();
    var remainingMatches = maxMatches;
    var remainingOutputChars = _maxInlineRegexOutputChars;
    final mergedByKey =
        <String, ({Chapter chapter, String sortKey, int order})>{};
    var anySortKey = parentSortKeyTemplate.isNotEmpty;

    for (final rule in rules) {
      if (timeoutMs - deadline.elapsedMilliseconds <= 0 ||
          remainingMatches <= 0 ||
          remainingOutputChars <= 0) {
        break;
      }

      final referencedKeys = <String>{
        for (final tpl in [
          rule.idTemplate,
          rule.urlTemplate,
          rule.titleTemplate,
          rule.dedupeKeyTemplate,
          rule.preferValueTemplate,
          rule.sortKeyTemplate,
        ])
          if (tpl.isNotEmpty)
            for (final m in _placeholderPattern.allMatches(tpl))
              m.group(1)!.trim(),
      }..remove('');

      final remainingMs = timeoutMs - deadline.elapsedMilliseconds;
      if (remainingMs <= 0) {
        break;
      }

      final result = await _runInlineRegexWithDeadline(
        html: html,
        pattern: rule.pattern,
        maxMatches: remainingMatches,
        referencedKeys: referencedKeys.toList(growable: false),
        maxOutputChars: remainingOutputChars,
        timeout: Duration(milliseconds: remainingMs),
      );
      if (result == null) {
        continue;
      }

      remainingMatches -= result.consumedMatches;
      remainingOutputChars = result.budgetExceeded
          ? 0
          : remainingOutputChars - result.consumedChars;

      final ruleByKey =
          <String, ({Chapter chapter, int rank, String sortKey})>{};
      for (final match in result.rows) {
        final id = _formatInlineMatchTemplate(
          rule.idTemplate,
          match,
          contentId: contentId,
          sanitizePath: true,
        );
        if (id.isEmpty || !_isValidRenderedPath(id)) continue;

        final rawUrl = rule.urlTemplate.isNotEmpty
            ? _formatInlineMatchTemplate(
                rule.urlTemplate,
                match,
                contentId: contentId,
                sanitizePath: true,
              )
            : id;
        if (rawUrl.isEmpty || !_isValidRenderedUrlInput(rawUrl)) continue;
        final url = _resolveJsonChapterUrl(rawUrl);
        if (url.isEmpty) continue;

        final formattedTitle = rule.titleTemplate.isNotEmpty
            ? _formatInlineMatchTemplate(
                rule.titleTemplate,
                match,
                contentId: contentId,
                sanitizePath: false,
              )
            : '';
        final title = formattedTitle.isNotEmpty ? formattedTitle : id;

        final dedupeKey = rule.dedupeKeyTemplate.isNotEmpty
            ? _formatInlineMatchTemplate(
                rule.dedupeKeyTemplate,
                match,
                contentId: contentId,
                sanitizePath: false,
              )
            : url;
        if (dedupeKey.isEmpty) continue;

        final rank =
            (rule.preferValueTemplate.isNotEmpty && rule.preferRanks.isNotEmpty)
            ? (rule.preferRanks[_formatInlineMatchTemplate(
                    rule.preferValueTemplate,
                    match,
                    contentId: contentId,
                    sanitizePath: false,
                  ).trim().toLowerCase()] ??
                  rule.unrankedValue)
            : rule.unrankedValue;

        final sortKey = rule.sortKeyTemplate.isNotEmpty
            ? _formatInlineMatchTemplate(
                rule.sortKeyTemplate,
                match,
                contentId: contentId,
                sanitizePath: false,
              )
            : '';

        final existing = ruleByKey[dedupeKey];
        if (existing != null && rank >= existing.rank) continue;

        ruleByKey[dedupeKey] = (
          chapter: Chapter(id: id, title: title, url: url),
          rank: rank,
          sortKey: sortKey,
        );
      }

      if (rule.sortKeyTemplate.isNotEmpty) anySortKey = true;

      // Primary / earlier rules strictly win per dedupeKey; later rules only
      // fill missing keys.
      for (final entry in ruleByKey.entries) {
        if (mergedByKey.containsKey(entry.key)) continue;
        mergedByKey[entry.key] = (
          chapter: entry.value.chapter,
          sortKey: entry.value.sortKey,
          order: mergedByKey.length,
        );
      }

      if (result.budgetExceeded) break;
    }

    if (mergedByKey.isEmpty) return const [];

    final entries = mergedByKey.values.toList();
    if (anySortKey) {
      entries.sort((a, b) {
        final aNum = _parseFiniteNum(a.sortKey);
        final bNum = _parseFiniteNum(b.sortKey);
        final int cmp;
        if (aNum != null && bNum != null) {
          cmp = aNum.compareTo(bNum);
        } else if (aNum != null) {
          cmp = -1;
        } else if (bNum != null) {
          cmp = 1;
        } else {
          cmp = a.sortKey.compareTo(b.sortKey);
        }
        if (cmp != 0) return sortDesc ? -cmp : cmp;
        return a.order.compareTo(b.order);
      });
    }

    // Dedupe by final chapter identity (url/id) BEFORE applying maxChapters
    // so collisions between distinct dedupeKeys never underfill the cap.
    final seenIdentity = <String>{};
    final out = <Chapter>[];
    for (final entry in entries) {
      final identity = entry.chapter.url.isNotEmpty
          ? entry.chapter.url
          : entry.chapter.id;
      if (!seenIdentity.add(identity)) continue;
      out.add(entry.chapter);
      if (out.length >= maxChapters) break;
    }
    return out;
  }

  static Map<String, int> _parsePreferRanks(Object? rawPreferOrder) {
    final preferRanks = <String, int>{};
    if (rawPreferOrder is List) {
      for (final raw in rawPreferOrder) {
        final item = _trimmedString(raw).toLowerCase();
        if (item.isNotEmpty && !preferRanks.containsKey(item)) {
          preferRanks[item] = preferRanks.length;
        }
      }
    }
    return preferRanks;
  }

  static String _trimmedString(Object? raw) => raw is String ? raw.trim() : '';

  static num? _parseFiniteNum(String raw) {
    final parsed = num.tryParse(raw);
    return (parsed != null && parsed.isFinite) ? parsed : null;
  }

  Future<
    ({
      List<Map<String, String?>> rows,
      int consumedMatches,
      int consumedChars,
      bool budgetExceeded,
    })?
  >
  _runInlineRegexWithDeadline({
    required String html,
    required String pattern,
    required int maxMatches,
    required List<String> referencedKeys,
    required int maxOutputChars,
    required Duration timeout,
  }) async {
    final resultPort = ReceivePort();
    final errorPort = ReceivePort();
    final exitPort = ReceivePort();
    final completer =
        Completer<
          ({
            List<Map<String, String?>> rows,
            int consumedMatches,
            int consumedChars,
            bool budgetExceeded,
          })?
        >();
    Isolate? isolate;

    final timer = Timer(timeout, () {
      if (!completer.isCompleted) {
        _logger.w(
          '$_sourceId inlineRegex: timed out after ${timeout.inMilliseconds}ms',
        );
        completer.complete(null);
      }
      isolate?.kill(priority: Isolate.immediate);
    });

    resultPort.listen((message) {
      if (!completer.isCompleted) {
        if (message is Map && message['rows'] is List) {
          final rows = [
            for (final row in message['rows'] as List)
              if (row is Map) row.cast<String, String?>(),
          ];
          completer.complete((
            rows: rows,
            consumedMatches:
                (message['consumedMatches'] as int?) ?? rows.length,
            consumedChars: (message['consumedChars'] as int?) ?? 0,
            budgetExceeded: (message['budgetExceeded'] as bool?) ?? false,
          ));
        } else {
          completer.complete(null);
        }
      }
    });
    errorPort.listen((_) {
      if (!completer.isCompleted) {
        completer.complete(null);
      }
    });
    exitPort.listen((_) {
      if (!completer.isCompleted) {
        completer.complete(null);
      }
    });

    // Do NOT await Isolate.spawn before awaiting completer.future: if spawn
    // stalls, the deadline timer must still resolve fallback immediately and
    // any late-arriving isolate is killed in the .then handler.
    Isolate.spawn<Map<String, Object>>(
      _inlineRegexIsolateEntry,
      {
        'sendPort': resultPort.sendPort,
        'html': html,
        'pattern': pattern,
        'maxMatches': maxMatches,
        'referencedKeys': referencedKeys,
        'maxOutputChars': maxOutputChars,
      },
      onError: errorPort.sendPort,
      onExit: exitPort.sendPort,
    ).then(
      (spawned) {
        if (completer.isCompleted) {
          spawned.kill(priority: Isolate.immediate);
        } else {
          isolate = spawned;
        }
      },
      onError: (_) {
        if (!completer.isCompleted) {
          completer.complete(null);
        }
      },
    );

    try {
      return await completer.future;
    } finally {
      timer.cancel();
      resultPort.close();
      errorPort.close();
      exitPort.close();
      isolate?.kill(priority: Isolate.immediate);
    }
  }

  bool _isSafeUrlTemplate(String template) {
    if (template.startsWith('//')) return false;
    final schemeMatch = _leadingSchemePattern.firstMatch(template);
    if (schemeMatch != null) {
      final scheme = schemeMatch.group(1)!.toLowerCase();
      if (scheme != 'http' && scheme != 'https') return false;
      final afterScheme = template.substring(schemeMatch.end);
      final pathIdx = afterScheme.indexOf(RegExp(r'[/?#]'));
      final authority = pathIdx < 0
          ? afterScheme
          : afterScheme.substring(0, pathIdx);
      return authority.isNotEmpty &&
          !authority.contains('{') &&
          !authority.contains('}');
    }
    return !_leadingNonPathSchemePattern.hasMatch(template);
  }

  bool _isValidRenderedPath(String value) {
    if (value.isEmpty ||
        value.startsWith('//') ||
        _controlOrBackslash.hasMatch(value)) {
      return false;
    }
    return !_hasForbiddenPathSegment(value);
  }

  bool _isValidRenderedUrlInput(String value) {
    if (value.isEmpty ||
        value.startsWith('//') ||
        _controlOrBackslash.hasMatch(value)) {
      return false;
    }
    // Extract the raw path using a leading scheme check BEFORE Uri.tryParse
    // so an embedded `://` in a relative path or query string never masks a
    // forbidden segment (%2e%2e, %2f, %5c, ..) in the actual path.
    String rawPath = value;
    final schemeMatch = _leadingSchemePattern.firstMatch(rawPath);
    if (schemeMatch != null) {
      final scheme = schemeMatch.group(1)!.toLowerCase();
      if (scheme != 'http' && scheme != 'https') return false;
      final afterScheme = rawPath.substring(schemeMatch.end);
      final slashIdx = afterScheme.indexOf(RegExp(r'[/?#]'));
      if (slashIdx < 0) return true;
      rawPath = afterScheme.substring(slashIdx);
    }
    final cutoff = rawPath.indexOf(RegExp(r'[?#]'));
    if (cutoff >= 0) {
      rawPath = rawPath.substring(0, cutoff);
    }
    return !_hasForbiddenPathSegment(rawPath);
  }

  bool _hasForbiddenPathSegment(String rawPath) {
    for (final seg in rawPath.split('/')) {
      if (seg == '.' || seg == '..') return true;
      String decoded;
      try {
        decoded = Uri.decodeComponent(seg);
      } catch (_) {
        return true;
      }
      if (decoded == '.' ||
          decoded == '..' ||
          decoded.contains('/') ||
          decoded.contains(r'\') ||
          _controlOrBackslash.hasMatch(decoded)) {
        return true;
      }
    }
    return false;
  }

  String _formatInlineMatchTemplate(
    String template,
    Map<String, String?> match, {
    required String contentId,
    required bool sanitizePath,
  }) {
    var unresolved = false;
    final formatted = template.replaceAllMapped(_placeholderPattern, (m) {
      final key = m.group(1)!.trim();
      final raw = match.containsKey(key)
          ? match[key]
          : (key == 'pageId' || key == 'contentId' || key == 'id')
          ? contentId
          : null;
      if (sanitizePath &&
          key == 'pageId' &&
          raw != null &&
          _controlOrBackslash.hasMatch(raw)) {
        unresolved = true;
        return '';
      }
      final trimmed = raw?.trim() ?? '';
      if (trimmed.isEmpty) {
        unresolved = true;
        return '';
      }
      if (!sanitizePath) return trimmed;
      final sanitized = _sanitizeInlinePathSegments(trimmed);
      if (sanitized == null || sanitized.isEmpty) {
        unresolved = true;
        return '';
      }
      return sanitized;
    });
    return unresolved ? '' : formatted.trim();
  }

  // Preserves valid percent-encoded triplets (e.g. `SK%E2%88%9E`) and `/`
  // separators while encoding unsafe characters and rejecting raw or decoded
  // `.`/`..` traversal segments, encoded separators (`%2f`/`%5c`), and
  // control chars.
  String? _sanitizeInlinePathSegments(String raw) {
    if (_controlOrBackslash.hasMatch(raw) || _hasForbiddenPathSegment(raw)) {
      return null;
    }
    final segments = raw.split('/');
    final out = <String>[];
    for (final seg in segments) {
      final encoded = _validPercentOrPlain.allMatches(seg).map((m) {
        final token = m.group(0)!;
        if (token.length == 3 && token.startsWith('%')) {
          return token;
        }
        return Uri.encodeComponent(token);
      }).join();
      out.add(encoded);
    }
    return out.join('/');
  }

  static int _clampInt(
    Object? raw, {
    required int defaultValue,
    required int min,
    required int max,
  }) {
    final int? parsed;
    if (raw is int) {
      parsed = raw;
    } else if (raw is num) {
      parsed = raw.isFinite ? raw.toInt() : null;
    } else if (raw is String) {
      parsed = int.tryParse(raw.trim());
    } else {
      parsed = null;
    }
    if (parsed == null) return defaultValue;
    if (parsed < min) return min;
    if (parsed > max) return max;
    return parsed;
  }
}

void _inlineRegexIsolateEntry(Map<String, Object> args) {
  final sendPort = args['sendPort']! as SendPort;
  final html = args['html']! as String;
  final pattern = args['pattern']! as String;
  final maxMatches = args['maxMatches']! as int;
  final referencedKeys = (args['referencedKeys']! as List).cast<String>();
  final maxOutputChars = args['maxOutputChars']! as int;
  final regex = RegExp(pattern);
  final out = <Map<String, String?>>[];
  var consumedMatches = 0;
  var totalChars = 0;
  var budgetExceeded = false;
  for (final match in regex.allMatches(html).take(maxMatches)) {
    consumedMatches++;
    if (match.start == match.end) continue;
    final row = <String, String?>{};
    var rowChars = 0;
    for (final key in referencedKeys) {
      var recognized = false;
      String? val;
      if (match.groupNames.contains(key)) {
        recognized = true;
        val = match.namedGroup(key);
      } else {
        final idx = int.tryParse(key);
        if (idx != null && idx >= 0 && idx <= match.groupCount) {
          recognized = true;
          val = match.group(idx);
        }
      }
      if (!recognized) continue;
      if (val != null) {
        if (totalChars + rowChars + val.length > maxOutputChars) {
          budgetExceeded = true;
          break;
        }
        rowChars += val.length;
      }
      // Preserve null for recognized-but-unmatched groups so a declared
      // `(?<pageId>...)`, `(?<id>...)`, or `(?<contentId>...)` never falls
      // back to parent ID.
      row[key] = val;
    }
    if (budgetExceeded) break;
    totalChars += rowChars;
    out.add(row);
  }
  sendPort.send({
    'rows': out,
    'consumedMatches': consumedMatches,
    'consumedChars': totalChars,
    'budgetExceeded': budgetExceeded,
  });
}
