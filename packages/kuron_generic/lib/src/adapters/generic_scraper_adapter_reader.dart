part of 'generic_scraper_adapter.dart';

/// Reader surface: chapter images, nav ids, ajax/html image fallbacks.
extension _GenericScraperReader on GenericScraperAdapter {
  // ── fetchChapterImages ─────────────────────────────────────────────────────

  Future<ChapterData?> _fetchWebViewDomChapterImages({
    required String startUrl,
    required Map<String, dynamic> rawConfig,
    required Map<String, dynamic> readerConfig,
    required Map<String, String> headers,
    CancelToken? cancelToken,
  }) async {
    final extractor = webViewDomPageExtractor;
    if (extractor == null) {
      _logger.w(
        '$_sourceId webviewDom reader requested but no WebViewDomPageExtractor is configured',
      );
      return null;
    }

    final baseUri = Uri.tryParse(rawConfig['baseUrl'] as String? ?? '');
    final startUri = Uri.tryParse(startUrl);
    if (baseUri == null ||
        startUri == null ||
        startUri.host.isEmpty ||
        startUri.host != baseUri.host) {
      _logger.w('$_sourceId webviewDom: origin mismatch for $startUrl');
      return null;
    }

    final imagesDef = _toDefMap(readerConfig['images']);
    final imageSelector = (imagesDef?['selector'] as String?)?.trim() ?? '';
    final imageAttribute =
        (imagesDef?['attribute'] as String?)?.trim() ?? 'src';
    if (imageSelector.isEmpty) {
      _logger.w('$_sourceId webviewDom: reader.images.selector is missing');
      return null;
    }

    final paginationCfg = readerConfig['pagination'] as Map<String, dynamic>?;
    final nextSelector = (paginationCfg?['next'] as String?)?.trim();
    final lastSelector = (paginationCfg?['last'] as String?)?.trim();
    final pagePathSuffixRaw = (paginationCfg?['pagePathSuffix'] as String?)
        ?.trim();
    final maxPagesRaw = paginationCfg?['maxPages'];
    final maxPages =
        (maxPagesRaw is int
                ? maxPagesRaw
                : int.tryParse(maxPagesRaw?.toString() ?? '') ?? 200)
            .clamp(1, 200);

    final orderedImages = <String>{};
    final visited = <String>{};
    final queue = <String>[startUrl];

    for (
      var cursor = 0;
      cursor < queue.length && visited.length < maxPages;
      cursor++
    ) {
      if (cancelToken?.isCancelled ?? false) {
        throw DioException.requestCancelled(
          requestOptions: RequestOptions(path: queue[cursor]),
          reason: 'webviewDom cancelled',
        );
      }

      final pageUrl = queue[cursor];
      if (!visited.add(pageUrl)) continue;

      final pageUri = Uri.tryParse(pageUrl);
      if (pageUri == null || pageUri.host != baseUri.host) {
        _logger.w('$_sourceId webviewDom: skipping off-origin URL $pageUrl');
        continue;
      }

      final result = await extractor(
        url: pageUrl,
        imageSelector: imageSelector,
        imageAttribute: imageAttribute,
        nextSelector: (nextSelector != null && nextSelector.isNotEmpty)
            ? nextSelector
            : null,
        lastSelector: (lastSelector != null && lastSelector.isNotEmpty)
            ? lastSelector
            : null,
        headers: headers,
        timeout: const Duration(seconds: 20),
        cancelToken: cancelToken,
      );

      if (result == null) continue;
      if (result.cancelled) {
        throw DioException.requestCancelled(
          requestOptions: RequestOptions(path: pageUrl),
          reason: 'webview_dom_user_cancelled',
        );
      }
      if (result.resolvedUrl != null) {
        final resolvedUri = Uri.tryParse(result.resolvedUrl!);
        if (resolvedUri == null || resolvedUri.host != baseUri.host) {
          _logger.w(
            '$_sourceId webviewDom: resolvedUrl origin mismatch ${result.resolvedUrl}',
          );
          continue;
        }
      }

      for (final img in result.images) {
        final trimmed = img.trim();
        if (trimmed.isNotEmpty) orderedImages.add(trimmed);
      }

      // Enqueue numeric /pg-N pages if lastHref + pagePathSuffix are present on page 1.
      if (cursor == 0 &&
          result.lastHref != null &&
          result.lastHref!.isNotEmpty &&
          pagePathSuffixRaw != null &&
          pagePathSuffixRaw.isNotEmpty) {
        final suffixRx = RegExp(pagePathSuffixRaw);
        final lastMatch = suffixRx.firstMatch(result.lastHref!);
        final lastNum = int.tryParse(lastMatch?.group(1) ?? '');
        if (lastNum != null && lastNum > 1) {
          final cappedLast = lastNum.clamp(1, maxPages);
          final basePath = pageUri.path.replaceFirst(suffixRx, '');
          final trailingSlash = pageUri.path.endsWith('/') ? '/' : '';
          for (var n = 2; n <= cappedLast; n++) {
            final nextUri = pageUri.replace(
              path: '$basePath/pg-$n$trailingSlash',
            );
            final nextUrl = nextUri.toString();
            if (!visited.contains(nextUrl) && !queue.contains(nextUrl)) {
              queue.add(nextUrl);
            }
          }
          continue;
        }
      }

      // Fallback: follow nextHref one page at a time.
      final nextHref = result.nextHref?.trim();
      if (nextHref != null && nextHref.isNotEmpty && nextHref != '#') {
        final nextUri = pageUri.resolve(nextHref);
        if (nextUri.host == baseUri.host) {
          final nextUrl = nextUri.toString();
          if (!visited.contains(nextUrl) && !queue.contains(nextUrl)) {
            queue.add(nextUrl);
          }
        }
      }
    }

    if (orderedImages.isEmpty) return null;
    return ChapterData(
      images: _readerImages.normalizeChapterImageUrls(orderedImages.toList()),
    );
  }

  Future<ChapterData?> _fetchChapterImagesImpl(
    String chapterId,
    Map<String, dynamic> rawConfig, {
    CancelToken? cancelToken,
  }) async {
    final scraper = rawConfig['scraper'] as Map<String, dynamic>?;
    final urlPatternsCfg =
        (scraper?['urlPatterns'] as Map?)?.cast<String, dynamic>() ?? {};
    final selectors = (scraper?['selectors'] as Map<String, dynamic>?) ?? {};
    final readerConfig = selectors['reader'] as Map<String, dynamic>?;

    // `reader.video.mode: directChapterUrl`: the chapter id IS the final media
    // URL (e.g. XDuanju's HLS playlist). Validate it against network.allowedHosts
    // BEFORE checking urlPatterns.chapter or doing any HTTP GET — no chapter
    // HTML is fetched, no sniffing runs. A disallowed host yields an empty
    // result, never a network request.
    final directVideo = readerConfig == null
        ? null
        : (readerConfig['video'] as Map?)?.cast<String, dynamic>();
    if (directVideo?['mode'] == 'directChapterUrl') {
      final declaredReferer = (directVideo!['referer'] as String?)?.trim();
      final referer = (declaredReferer != null && declaredReferer.isNotEmpty)
          ? declaredReferer
          : null;
      final chapterUri = Uri.tryParse(chapterId.trim());
      final allowedHosts = _readAllowedHosts(
        (rawConfig['network'] as Map?)?['allowedHosts'],
      );
      final host = chapterUri?.host.trim().toLowerCase() ?? '';
      final allowed =
          chapterUri != null &&
          (chapterUri.scheme == 'http' || chapterUri.scheme == 'https') &&
          host.isNotEmpty &&
          chapterUri.userInfo.isEmpty &&
          allowedHosts.contains(host);
      if (allowed) {
        final label = (directVideo['label'] as String?)?.trim() ?? '';
        final source = VideoStreamSource(
          id: 'direct-chapter-url',
          label: label.isNotEmpty ? label : 'Direct Stream',
          url: chapterUri.toString(),
          kind: VideoStreamKind.hls,
          mimeType: 'application/x-mpegURL',
          serverId: 'direct-chapter-url',
          serverLabel: label.isNotEmpty ? label : 'Direct Stream',
          referer: referer ?? chapterUri.origin,
        );
        return ChapterData(
          images: const [],
          videoSources: [source],
          videoReferer: referer ?? chapterUri.origin,
        );
      }
      return ChapterData(images: const [], videoReferer: referer);
    }

    final chapterTemplate = _searchRouting.patternUrl(
      urlPatternsCfg,
      'chapter',
    );
    if (chapterTemplate.isEmpty) return null;

    // Normalize: strip the chapter template's static prefix from chapterId.
    // Some configs have a broad regex that produces IDs already containing the
    // prefix (e.g. "/manhwa/queen-bee/side-story-3"), causing double prefix when
    // buildDetailUrl prepends it again. Strip leading /baseUrl/path segments
    // that match the template's static part.
    final normalizedId = _normalizeChapterIdForTemplate(
      chapterId,
      chapterTemplate,
    );
    // MacCMS-style `/play/{id}.html` routes 404 for a bare vod-only id
    // (live-verified: `/play/618300.html` = 404, `/play/618300/1/1.html`
    // = 200). Listing/detail flows capture the bare vod id, while chapter
    // ids are composite (`618300/1/2`); canonicalize ONLY the request URL
    // here so saved favorite/watch-progress keys are untouched. Composite
    // ids (contain `/`) and non-`/play/` templates pass through unchanged.
    // Evidence gate: the `/play/{id}.html` template shape alone does not
    // prove MacCMS semantics — require the configured `jsonAssignment`
    // playback block (present on every live-verified source with this
    // template) before rewriting a bare id, so an unrelated source whose
    // bare `/play/{id}.html` is valid keeps its exact URL.
    final readerVideoCfg = (readerConfig?['video'] as Map?)
        ?.cast<String, dynamic>();
    final playCanonical = _canonicalPlayChapterRequest(
      chapterTemplate: chapterTemplate,
      normalizedId: normalizedId,
      hasMacCmsEvidence: readerVideoCfg?.containsKey('jsonAssignment') == true,
    );
    final url = _urlBuilder.buildDetailUrl(
      playCanonical.template,
      _normalizedContentId(playCanonical.id, rawConfig),
    );

    final chapterRequestHeaders = _resolveRequestHeaders(
      rawConfig,
      fallbackReferer: url,
      readerConfig: readerConfig,
      cookieId: normalizedId,
    );

    if (readerConfig?['mode'] == 'webviewDom') {
      return _fetchWebViewDomChapterImages(
        startUrl: url,
        rawConfig: rawConfig,
        readerConfig: readerConfig!,
        headers: chapterRequestHeaders.map(
          (key, value) => MapEntry(key, value.toString()),
        ),
        cancelToken: cancelToken,
      );
    }

    try {
      final response = await _executeRequest<Response<String>>(
        () => _dio.get<String>(
          url,
          cancelToken: cancelToken,
          options: Options(
            responseType: ResponseType.plain,
            headers: chapterRequestHeaders,
          ),
        ),
      );
      // Opt-in Yeshex shell decode (scraper.responseTransform): the chapter
      // document may be a base64 shell; every parse below consumes the
      // decoded HTML. Untouched when unconfigured.
      final htmlContent = _applyScraperResponseTransform(
        response.data ?? '',
        rawConfig,
      );

      // Check for captured image URLs from WebView bypass (JSON format)
      if (htmlContent.isNotEmpty && htmlContent.trimLeft().startsWith('{')) {
        try {
          final jsonData = json.decode(htmlContent);
          if (jsonData is Map && jsonData['images'] is List) {
            final imgList = (jsonData['images'] as List).cast<String>();
            if (imgList.isNotEmpty) {
              _logger.d(
                '$_sourceId using WebView-captured image URLs: ${imgList.length}',
              );
              return ChapterData(images: imgList);
            }
          }
        } catch (_) {}
      }

      if (readerConfig == null) return null;

      // ── Two-step fetch (config-driven) ────────────────────────────────────
      // The chapter shell carries zero `<img>`; images come from the
      // secondary endpoint's payload (dot path `imagesPath`). Failure falls
      // through to the inline `chaoticPayload` / DOM handlers below.
      final readerSecondarySpec = SecondaryFetchSpec.tryParse(
        readerConfig['secondaryFetch'],
      );
      if (readerSecondarySpec != null) {
        final secondaryPayload = await _fetchSecondaryPayload(
          spec: readerSecondarySpec,
          pageUrl: url,
          pageBody: htmlContent,
          rawConfig: rawConfig,
          cancelToken: cancelToken,
        );
        if (secondaryPayload != null) {
          final images = readerSecondarySpec.extractImages(secondaryPayload);
          if (images.isNotEmpty) {
            _logger.d(
              '$_sourceId secondaryFetch reader: ${images.length} images',
            );
            return ChapterData(
              images: _readerImages.normalizeChapterImageUrls(images),
            );
          }
        }
        _logger.w(
          '$_sourceId secondaryFetch reader: no images for $url '
          '— falling back to static selectors',
        );
      }

      // Next.js obfuscated JSON reader (nicomanga redesign): images live in
      // the page's `chaotic_payload` (decoded with the configured key).
      if (readerConfig['mode'] == 'chaoticPayload') {
        final decoded = _readerImages.decodeChaoticPayload(
          htmlContent,
          key: readerConfig['chaoticKey'] as String?,
        );
        if (decoded != null) {
          try {
            final payload = json.decode(decoded) as Map<String, dynamic>;
            final imagesRaw = (payload['images'] as List?) ?? const [];
            final images = imagesRaw
                .whereType<String>()
                .map((u) => u.trim())
                .where((u) => u.isNotEmpty)
                .toList();
            if (images.isNotEmpty) {
              _logger.d(
                '$_sourceId chaoticPayload reader: ${images.length} images',
              );
              return ChapterData(
                images: _readerImages.normalizeChapterImageUrls(images),
              );
            }
          } catch (e) {
            if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
            _logger.w('$_sourceId chaoticPayload reader parse failed: $e');
          }
        }
      }

      // JSON API mode: reader images are not in static HTML (e.g. Next.js
      // SPA), site exposes a POST endpoint returning the image URL list.
      if (readerConfig['mode'] == 'parseChapterApi') {
        final apiPath =
            (readerConfig['parseChapterApiUrl'] as String?) ??
            '/api/parse-chapter';
        try {
          final apiResponse = await _executeRequest<Response<String>>(
            () => _dio.post<String>(
              _urlBuilder.resolve(apiPath, const {}),
              cancelToken: cancelToken,
              data: json.encode({'chapterUrl': url}),
              options: Options(
                responseType: ResponseType.plain,
                headers: {
                  ...chapterRequestHeaders,
                  Headers.contentTypeHeader: 'application/json',
                },
              ),
            ),
          );
          final apiData =
              json.decode(apiResponse.data ?? '') as Map<String, dynamic>;
          final imagesRaw = apiData['images'];
          if (imagesRaw is List && imagesRaw.isNotEmpty) {
            final apiImages = imagesRaw
                .whereType<String>()
                .map((u) => u.trim())
                .where((u) => u.isNotEmpty)
                .toList();
            if (apiImages.isNotEmpty) {
              _logger.d(
                '$_sourceId parseChapterApi returned ${apiImages.length} images',
              );
              return ChapterData(
                images: _readerImages.normalizeChapterImageUrls(apiImages),
              );
            }
          }
          final apiError = apiData['error'];
          if (apiError != null && apiError.toString().isNotEmpty) {
            _logger.w('$_sourceId parseChapterApi error: $apiError');
          }
        } catch (e) {
          if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
          _logger.w(
            '$_sourceId parseChapterApi failed, falling back to DOM',
            error: e,
          );
        }
      }

      var workingUrl = url;
      Uri? workingRealUri = response.realUri;
      // ponytail: mangareader themes stash chapter <img> inside
      // <noscript> (JS swaps them in). The HTML parser treats noscript
      // content as text, so unwrap the tags to expose the images.
      var workingHtmlContent = htmlContent.replaceAll(
        RegExp(r'</?noscript[^>]*>', caseSensitive: false),
        '',
      );
      // ponytail: some mangareader hosts (scythescans) base64-encode the
      // inline `ts_reader.run({...})` script
      // (`<script src="data:text/javascript;base64,...">`). Decode those
      // blocks so tsReaderRegex sees the JSON.
      final b64Scripts = RegExp(
        r'''src="data:text/javascript;base64,([A-Za-z0-9+/=]+)"''',
      ).allMatches(workingHtmlContent);
      if (b64Scripts.isNotEmpty) {
        final decoded = StringBuffer();
        for (final m in b64Scripts) {
          try {
            final text = utf8.decode(
              base64.decode(m.group(1)!),
              allowMalformed: true,
            );
            if (text.contains('ts_reader')) decoded.writeln(text);
          } catch (_) {}
        }
        if (decoded.isNotEmpty) {
          workingHtmlContent = '$workingHtmlContent\n${decoded.toString()}';
        }
      }
      var workingDoc = _parser.parse(workingHtmlContent);

      final readerPageLinkDef = _toDefMap(readerConfig['readerPageLink']);
      if (readerPageLinkDef != null) {
        final readerPageSelector = _readerImages.fieldDefToSelector(
          readerPageLinkDef,
        );
        final extractedReaderPageUrl = readerPageSelector == null
            ? null
            : _parser.extractString(workingDoc, readerPageSelector)?.trim();
        final resolvedReaderPageUrl =
            extractedReaderPageUrl == null || extractedReaderPageUrl.isEmpty
            ? null
            : _urlBuilder.resolve(extractedReaderPageUrl, const {});

        if (resolvedReaderPageUrl != null &&
            resolvedReaderPageUrl.isNotEmpty &&
            resolvedReaderPageUrl != workingUrl) {
          final readerPageResponse = await _executeRequest<Response<String>>(
            () => _dio.get<String>(
              resolvedReaderPageUrl,
              cancelToken: cancelToken,
              options: Options(
                responseType: ResponseType.plain,
                headers: _resolveRequestHeaders(
                  rawConfig,
                  fallbackReferer: resolvedReaderPageUrl,
                ),
              ),
            ),
          );
          workingUrl = resolvedReaderPageUrl;
          workingRealUri = readerPageResponse.realUri;
          workingHtmlContent = readerPageResponse.data ?? '';
          workingDoc = _parser.parse(workingHtmlContent);
        }
      }

      List<String> imageUrls = [];
      String? nextId;
      String? prevId;
      Map<String, dynamic>? tsReaderData;

      // 1. Try ts_reader regex extraction first.
      final regexStr = readerConfig['tsReaderRegex'] as String?;
      if (regexStr != null && regexStr.isNotEmpty) {
        final regex = RegExp(regexStr, dotAll: true);
        final match = regex.firstMatch(workingHtmlContent);
        if (match != null) {
          final jsonStr = match.groupCount > 0
              ? match.group(1)
              : match.group(0);
          if (jsonStr != null) {
            final cleanJson = jsonStr
                .replaceAll(r'\/', '/')
                .replaceAll(r'\"', '"');
            try {
              final data = json.decode(cleanJson) as Map<String, dynamic>;
              tsReaderData = data;
              final sources = data['sources'] as List<dynamic>?;
              if (sources != null && sources.isNotEmpty) {
                final first = sources[0] as Map<String, dynamic>;
                final images = first['images'] as List<dynamic>?;
                if (images != null) {
                  imageUrls = images
                      .map((img) => img.toString())
                      .where((u) => u.isNotEmpty)
                      .toList();
                }
              }
              final prevUrlRaw = data['prevUrl'] as String?;
              final nextUrlRaw = data['nextUrl'] as String?;
              if (prevUrlRaw != null && prevUrlRaw.isNotEmpty) {
                prevId = _extractSlugFromUrl(prevUrlRaw.replaceAll(r'\/', '/'));
              }
              if (nextUrlRaw != null && nextUrlRaw.isNotEmpty) {
                nextId = _extractSlugFromUrl(nextUrlRaw.replaceAll(r'\/', '/'));
              }
            } catch (e) {
              if (e is DioException && e.type == DioExceptionType.cancel) {
                rethrow;
              }
              _logger.w('$_sourceId tsReaderRegex JSON parse failed', error: e);
            }
          }
        }
      }

      if (imageUrls.isEmpty) {
        final arrayRegexStr = readerConfig['scriptArrayRegex'] as String?;
        if (arrayRegexStr != null && arrayRegexStr.isNotEmpty) {
          final arrayMatch = RegExp(
            arrayRegexStr,
            dotAll: true,
          ).firstMatch(workingHtmlContent);
          if (arrayMatch != null) {
            final body = arrayMatch.groupCount > 0
                ? (arrayMatch.group(1) ?? '')
                : (arrayMatch.group(0) ?? '');
            final urlMatches = RegExp(r'''['"]((?:https?:)?//[^'"]+)['"]''')
                .allMatches(body);
            imageUrls = urlMatches
                .map((m) => m.group(1) ?? '')
                .where((u) => u.isNotEmpty)
                .toList();
          }
        }
      }

      if (imageUrls.isEmpty &&
          (readerConfig['mode'] as String?) == 'ajaxHtmlImages') {
        imageUrls = await _fetchAjaxHtmlImages(
          rawConfig: rawConfig,
          readerConfig: readerConfig,
          readerDocument: workingDoc,
          readerPageUrl: workingUrl,
          cancelToken: cancelToken,
        );
      }

      // 2. DOM fallback for images.
      if (imageUrls.isEmpty && readerConfig['mode'] == 'hentaifoxCdn') {
        // Prefer true full-res URL from /g/{id}/1/ page so extension follows
        // the actual gallery format (webp/jpg/jpeg/png).
        final readerPagePattern =
            (readerConfig['readerPageUrlPattern'] as String?) ?? '/g/{id}/1/';
        String? readerSampleUrl;
        var readerPageCount = 0;
        Map<int, String> readerExtByPage = const {};
        try {
          final readerPageUrl = _urlBuilder.resolve(
            readerPagePattern.replaceAll('{id}', chapterId),
            const {},
          );
          final readerResp = await _executeRequest<Response<String>>(
            () => _dio.get<String>(
              readerPageUrl,
              cancelToken: cancelToken,
              options: Options(
                responseType: ResponseType.plain,
                headers: _resolveRequestHeaders(
                  rawConfig,
                  fallbackReferer: readerPageUrl,
                ),
              ),
            ),
          );
          final readerHtml = readerResp.data ?? '';
          final readerDoc = _parser.parse(readerHtml);
          readerExtByPage = _readerImages.extractHentaiFoxExtensionsByPage(
            readerHtml,
          );

          final readerImageSelector =
              (readerConfig['readerImageSelector'] as String?) ?? '#gimg';
          final readerImageAttr =
              (readerConfig['readerImageAttr'] as String?) ?? 'data-src';
          readerSampleUrl = _parser.extractString(
            readerDoc,
            FieldSelector(
              selector: readerImageSelector,
              attribute: readerImageAttr,
            ),
          );
          if (readerSampleUrl == null || readerSampleUrl.isEmpty) {
            readerSampleUrl = _parser.extractString(
              readerDoc,
              FieldSelector(selector: readerImageSelector, attribute: 'src'),
            );
          }

          final readerPageCountSelector =
              (readerConfig['readerPageCountSelector'] as String?) ?? '#pages';
          final readerPageCountAttr =
              (readerConfig['readerPageCountAttr'] as String?) ?? 'value';
          final readerPageCountStr =
              _parser.extractString(
                readerDoc,
                FieldSelector(
                  selector: readerPageCountSelector,
                  attribute: readerPageCountAttr,
                ),
              ) ??
              _parser.extractString(
                readerDoc,
                const FieldSelector(selector: '.total_pages'),
              );

          final readerPagesMatch = RegExp(r'(\d+)')
              .firstMatch(readerPageCountStr ?? '');
          readerPageCount =
              int.tryParse(readerPagesMatch?.group(1) ?? '0') ?? 0;

          if ((readerSampleUrl?.isNotEmpty ?? false) && readerPageCount > 0) {
            imageUrls = _readerImages.buildHentaiFoxImageUrlsFromSample(
              readerSampleUrl!,
              readerPageCount,
              readerExtByPage,
            );
          }
        } catch (e) {
          if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
          _logger.w(
            '$_sourceId: failed to extract HentaiFox reader-page sample URL',
            error: e,
          );
        }

        final thumbSel = readerConfig['thumbSelector'] as String?;
        final thumbAttr = readerConfig['thumbSrcAttr'] as String? ?? 'src';
        final regexStr = readerConfig['cdnPathRegex'] as String?;
        final pageSelStr = readerConfig['pageCountSelector'] as String?;

        if (imageUrls.isEmpty &&
            thumbSel != null &&
            regexStr != null &&
            pageSelStr != null) {
          // Collect explicit thumb URLs as final fallback only.
          final thumbElements = _parser.selectAll(workingDoc, thumbSel);
          final explicitThumbs = <String>[];
          for (final el in thumbElements) {
            final raw = (el.attributes[thumbAttr] ?? el.attributes['src'] ?? '')
                .trim();
            if (raw.isEmpty || raw.startsWith('data:image/')) continue;
            if (raw.startsWith('http://') || raw.startsWith('https://')) {
              explicitThumbs.add(raw);
            }
          }

          final countStr = _parser.extractString(
            workingDoc,
            FieldSelector(selector: pageSelStr),
          );
          final pagesMatch = RegExp(r'(\d+)').firstMatch(countStr ?? '');
          final pageCount = int.tryParse(pagesMatch?.group(1) ?? '0') ?? 0;

          final thumbSrc = _parser.extractString(
            workingDoc,
            FieldSelector(selector: thumbSel, attribute: thumbAttr),
          );

          if (thumbSrc != null && pageCount > 0) {
            final regex = RegExp(regexStr);
            final match = regex.firstMatch(thumbSrc);
            if (match != null && match.groupCount >= 2) {
              final cdnHost = match.group(1);
              final internalPath = match.group(2);

              final preferredExt = _readerImages.inferImageExtension(
                readerSampleUrl?.isNotEmpty == true
                    ? readerSampleUrl
                    : thumbSrc,
              );

              // Prefer metadata-based URL building when hidden fields exist.
              final loadDir =
                  _parser.extractString(
                    workingDoc,
                    const FieldSelector(
                      selector: '#load_dir',
                      attribute: 'value',
                    ),
                  ) ??
                  _parser.extractString(
                    workingDoc,
                    const FieldSelector(
                      selector: '#image_dir',
                      attribute: 'value',
                    ),
                  );
              final loadId =
                  _parser.extractString(
                    workingDoc,
                    const FieldSelector(
                      selector: '#load_id',
                      attribute: 'value',
                    ),
                  ) ??
                  _parser.extractString(
                    workingDoc,
                    const FieldSelector(
                      selector: '#gallery_id',
                      attribute: 'value',
                    ),
                  );

              if ((loadDir?.isNotEmpty ?? false) &&
                  (loadId?.isNotEmpty ?? false)) {
                for (int i = 1; i <= pageCount; i++) {
                  imageUrls.add(
                    'https://$cdnHost/$loadDir/$loadId/$i.$preferredExt',
                  );
                }
              } else {
                for (int i = 1; i <= pageCount; i++) {
                  imageUrls.add(
                    'https://$cdnHost/$internalPath/$i.$preferredExt',
                  );
                }
              }
            }
          }

          // Absolute last fallback: keep using explicit thumb URLs.
          if (imageUrls.isEmpty && explicitThumbs.isNotEmpty) {
            imageUrls = explicitThumbs;
          }
        }
      }

      if (imageUrls.isEmpty && readerConfig['mode'] == 'chapterDataScript') {
        imageUrls = _readerImages.extractChapterDataScriptImageUrls(
          workingHtmlContent,
          readerConfig: readerConfig,
        );

        // Fallback: when chapterDataScript fails (e.g. Next.js SPA reader),
        // extract preview images from the detail page and rewrite CDN host.
        if (imageUrls.isEmpty) {
          imageUrls = await _extractDetailPreviewImages(
            rawConfig: rawConfig,
            readerConfig: readerConfig,
            chapterHtmlContent: workingHtmlContent,
            cancelToken: cancelToken,
          );
        }
      }

      if (imageUrls.isEmpty) {
        imageUrls = _readerImages.extractScriptSlidesImageUrls(
          workingHtmlContent,
        );
      }

      var scriptJsonSucceeded = false;
      if (imageUrls.isEmpty) {
        final imagesDef = readerConfig['images'];
        if (imagesDef != null) {
          final defMap = _toDefMap(imagesDef);
          if (defMap != null) {
            // ponytail: images embedded as JSON in a script tag
            // (hentai4free `h4f-r2-data`). Config:
            // `images: {scriptJson: {id, items, url}}`.
            final scriptJson = defMap['scriptJson'];
            if (scriptJson is Map) {
              imageUrls = _readerImages
                  .extractScriptJsonImages(
                    workingHtmlContent,
                    scriptId: (scriptJson['id'] ?? '').toString(),
                    itemsKey: (scriptJson['items'] ?? 'images').toString(),
                    urlKey: (scriptJson['url'] ?? 'src').toString(),
                  )
                  .map((u) => _readerImages.sanitizeImageUrl(u))
                  .map((u) => _urlBuilder.resolve(u, const {}))
                  .toList();
              scriptJsonSucceeded = imageUrls.isNotEmpty;
            }
            var sel = imageUrls.isEmpty
                ? _readerImages.fieldDefToSelector(defMap)
                : null;
            // Scope the fallback selector to reader.container when the
            // selector isn't already self-scoped: without this, a series-slug
            // fetch (detail page, no ts_reader) scrapes every page img —
            // logos, sidebar thumbs — as fake chapter pages. Regex selectors
            // scrape <script> content, not DOM elements — never scope those.
            final containerSel = (readerConfig['container'] as String?)?.trim();
            if (sel != null &&
                defMap['regex'] == null &&
                containerSel != null &&
                containerSel.isNotEmpty &&
                !sel.selector.startsWith(containerSel)) {
              sel = FieldSelector(
                selector: '$containerSel ${sel.selector}',
                attribute: sel.attribute,
                type: sel.type,
                regex: sel.regex,
                prefix: sel.prefix,
                suffix: sel.suffix,
                fallback: sel.fallback,
              );
            }
            if (sel != null) {
              imageUrls = _parser.extractList(workingDoc, sel);
            }
          }
        }
      }

      // ── Paginated detail galleries (WP <!--nextpage--> / ?page=) ──
      // e.g. misskon /{id}/2/, xiutaku ?page=2, beauty3600000 /2/
      // Config: reader.pagination.next = CSS selector for pagination links, maxPages guard.
      // Aggregates images from all sub-pages when selector present and first page had images.
      // Fallback auto-detects WP pagination even if config not yet updated (for cached installs).
      final paginationCfg = readerConfig['pagination'] as Map<String, dynamic>?;
      String? pagNextSel = (paginationCfg?['next'] as String?)?.trim();
      int maxPages = 8;
      if (paginationCfg != null) {
        final maxPagesRaw = paginationCfg['maxPages'];
        maxPages = maxPagesRaw is int
            ? maxPagesRaw
            : int.tryParse(maxPagesRaw?.toString() ?? '') ?? 8;
      }
      // Fallback auto-detect for already-installed cached configs without pagination field
      if ((pagNextSel == null || pagNextSel.isEmpty) && imageUrls.isNotEmpty) {
        const fallbackSelectors = [
          'div.page-link a.post-page-numbers',
          '.page-link a.post-page-numbers',
          'nav.pagination a.pagination-link:not(.is-current)',
          'nav.pagination a',
        ];
        for (final sel in fallbackSelectors) {
          final els = _parser.selectAll(workingDoc, sel);
          if (els.isNotEmpty) {
            pagNextSel = sel;
            maxPages = 8;
            _logger.d(
              '$_sourceId reader pagination fallback auto-detected selector "$sel" with ${els.length} links',
            );
            break;
          }
        }
      }
      // scriptJson already returned the full page list: crawling
      // sequential pagination sub-pages would only re-fetch and append
      // duplicates, so the BFS below is skipped entirely in that case.
      if (!scriptJsonSucceeded &&
          pagNextSel != null &&
          pagNextSel.isNotEmpty &&
          imageUrls.isNotEmpty) {
        try {
          // Build selector for image extraction on sub-pages (same as above with container prefix)
          FieldSelector? pagImageSel;
          final pagImagesDef = readerConfig['images'];
          if (pagImagesDef != null) {
            final pagDefMap = _toDefMap(pagImagesDef);
            if (pagDefMap != null) {
              var s = _readerImages.fieldDefToSelector(pagDefMap);
              final cSel = (readerConfig['container'] as String?)?.trim();
              if (s != null &&
                  pagDefMap['regex'] == null &&
                  cSel != null &&
                  cSel.isNotEmpty &&
                  !s.selector.startsWith(cSel)) {
                s = FieldSelector(
                  selector: '$cSel ${s.selector}',
                  attribute: s.attribute,
                  type: s.type,
                  regex: s.regex,
                  prefix: s.prefix,
                  suffix: s.suffix,
                  fallback: s.fallback,
                );
              }
              pagImageSel = s;
            }
          }
          if (pagImageSel != null) {
            // `visited` holds every page accounted for (first page + queued
            // sub-pages) so the maxPages guard cannot be gamed by re-queueing.
            final visited = <String>{workingUrl};
            // BFS queue drained through an index cursor. Appending discovered
            // URLs to the list a for-in loop is iterating threw
            // ConcurrentModificationError and aborted aggregation after page 2
            // (issue #66).
            final queue = <String>[];
            var fetched = 1;

            final nextSel = pagNextSel;
            void enqueueNextLinks(dom.Document doc, String baseUrl) {
              for (final el in _parser.selectAll(doc, nextSel)) {
                if (visited.length >= maxPages) break;
                if (el.classes.contains('is-current') ||
                    el.classes.contains('current')) {
                  continue;
                }
                final href = (el.attributes['href'] ?? '').trim();
                if (href.isEmpty || href == '#') continue;
                final resolved = Uri.parse(baseUrl).resolve(href).toString();
                if (visited.add(resolved)) queue.add(resolved);
              }
            }

            enqueueNextLinks(workingDoc, workingUrl);
            // fetch each sub-page sequentially (respects rate limit via _executeRequest)
            for (var cursor = 0; cursor < queue.length; cursor++) {
              final extraUrl = queue[cursor];
              try {
                final extraResp = await _executeRequest<Response<String>>(
                  () => _dio.get<String>(
                    extraUrl,
                    cancelToken: cancelToken,
                    options: Options(
                      responseType: ResponseType.plain,
                      headers: _resolveRequestHeaders(
                        rawConfig,
                        fallbackReferer: extraUrl,
                        readerConfig: readerConfig,
                        cookieId: normalizedId,
                      ),
                    ),
                  ),
                );
                final extraHtml = extraResp.data ?? '';
                if (extraHtml.isEmpty) continue;
                final extraDoc = _parser.parse(extraHtml);
                final extraImages = _parser.extractList(extraDoc, pagImageSel);
                if (extraImages.isNotEmpty) {
                  imageUrls.addAll(extraImages);
                }
                fetched++;
                // discover further pagination from this page if truncated
                enqueueNextLinks(extraDoc, extraUrl);
              } catch (e) {
                if (e is DioException && e.type == DioExceptionType.cancel) {
                  rethrow;
                }
                _logger.w(
                  '$_sourceId reader pagination fetch failed $extraUrl',
                  error: e,
                );
              }
            }
            if (queue.isNotEmpty) {
              // dedup preserve order
              final seen = <String>{};
              imageUrls = imageUrls.where((u) => seen.add(u)).toList();
              _logger.i(
                '$_sourceId reader pagination: aggregated ${imageUrls.length} images from $fetched pages (first + ${queue.length} sub-pages)',
              );
            }
          }
        } catch (e) {
          if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
          _logger.w('$_sourceId reader pagination failed', error: e);
        }
      }

      if (imageUrls.isEmpty &&
          (readerConfig['cdnHost'] as String?)?.isNotEmpty == true) {
        imageUrls = _readerImages.extractPreviewCdnImageUrls(
          workingHtmlContent,
        );
      }

      imageUrls = _readerImages.normalizeChapterImageUrls(imageUrls);

      // Madara `wp-manga-chapter-images-protection`: pages ship only
      // `.theimage > .loader` placeholders and the URL list is AES-encrypted
      // in `#chapter-protector-data` (issue #63). Decrypt it only when normal
      // extraction came up empty, so unprotected chapters are unaffected.
      if (imageUrls.isEmpty &&
          workingHtmlContent.contains('chapter-protector-data')) {
        final decrypted = _chapterProtector.extractImageUrls(
          workingHtmlContent,
        );
        if (decrypted.isNotEmpty) {
          _logger.i(
            '$_sourceId chapter-protector: ${decrypted.length} images decrypted',
          );
          imageUrls = _readerImages.normalizeChapterImageUrls(decrypted);
        }
      }

      // 3b. Re-write preview CDN → reader CDN if configured.
      final cdnHost = readerConfig['cdnHost'] as String?;
      if (cdnHost != null && cdnHost.isNotEmpty) {
        final previewHost =
            (readerConfig['previewHost'] as String?)?.trim().isNotEmpty == true
            ? (readerConfig['previewHost'] as String).trim()
            : 'hencover.xyz'; // legacy default
        final realMangaId =
            _parser.extractString(
              workingDoc,
              const FieldSelector(
                selector: '#wp-manga-manga-id',
                attribute: 'value',
              ),
            ) ??
            _parser.extractString(
              workingDoc,
              const FieldSelector(
                selector: '[data-bookmark]',
                attribute: 'data-bookmark',
              ),
            ) ??
            _parser.extractString(
              workingDoc,
              const FieldSelector(
                selector: '[data-post]',
                attribute: 'data-post',
              ),
            );
        final realChapterId =
            _parser.extractString(
              workingDoc,
              const FieldSelector(
                selector: '#wp-manga-chapter-id',
                attribute: 'value',
              ),
            ) ??
            _parser.extractString(
              workingDoc,
              const FieldSelector(
                selector: '[data-chapter]',
                attribute: 'data-chapter',
              ),
            );

        imageUrls = imageUrls.map((url) {
          String replaced = url.replaceAll('$previewHost/preview', cdnHost);

          if (realMangaId != null &&
              realMangaId.isNotEmpty &&
              realChapterId != null &&
              realChapterId.isNotEmpty) {
            try {
              final uri = Uri.tryParse(replaced);
              if (uri != null && uri.pathSegments.length >= 3) {
                final segments = List<String>.from(uri.pathSegments);
                final len = segments.length;
                segments[len - 3] = realMangaId;
                segments[len - 2] = realChapterId;
                replaced = uri.replace(pathSegments: segments).toString();
              }
            } catch (_) {}
          }
          return replaced;
        }).toList();

        // Extrapolate missing image URLs if lazy-loading only provided a few
        if (imageUrls.isNotEmpty) {
          int maxPage = imageUrls.length;

          final pageOptions = _parser.selectAll(
            workingDoc,
            'select#single-pager option, select.selectpicker.page-selection option, .wp-manga-nav select.selectpicker option',
          );
          if (pageOptions.isNotEmpty) {
            maxPage = pageOptions.length;
          } else {
            final scriptMatch =
                RegExp(r'\"pages\"?\s*:\s*(\d+)')
                    .firstMatch(workingHtmlContent) ??
                RegExp('total_pages[\\s"\\\'=]+(\\d+)')
                    .firstMatch(workingHtmlContent);
            if (scriptMatch != null) {
              maxPage = int.tryParse(scriptMatch.group(1) ?? '') ?? maxPage;
            }
          }

          // Fallback: scan entire HTML for reader CDN page images
          // (prefix from config, e.g. `hr_` for HentaiRead, `mr_` for
          // ManhwaRead).
          final imagePrefix =
              (readerConfig['imagePrefix'] as String?) ??
              'hr_'; // legacy default
          final prefixMatches = RegExp(
            '${RegExp.escape(imagePrefix)}(\\d{4})\\.(jpg|jpeg|png|webp)',
            caseSensitive: false,
          ).allMatches(workingHtmlContent);
          for (final m in prefixMatches) {
            final num = int.tryParse(m.group(1) ?? '0') ?? 0;
            if (num > maxPage) maxPage = num;
          }

          if (maxPage > imageUrls.length) {
            final firstUrl = imageUrls.first;
            final match = RegExp(r'(.+/)([^/]+?)(\d+)\.([a-zA-Z0-9]+)$')
                .firstMatch(firstUrl);
            if (match != null) {
              final basePath = match.group(1);
              final prefix = match.group(2);
              final width = match.group(3)?.length ?? 1;
              final ext = match.group(4);
              for (int i = imageUrls.length + 1; i <= maxPage; i++) {
                final padded = i.toString().padLeft(width, '0');
                imageUrls.add('$basePath$prefix$padded.$ext');
              }
            } else if (realMangaId != null && realChapterId != null) {
              final imagePrefix =
                  (readerConfig['imagePrefix'] as String?) ??
                  'hr_'; // legacy default
              for (int i = imageUrls.length + 1; i <= maxPage; i++) {
                final padded = i.toString().padLeft(4, '0');
                imageUrls.add(
                  'https://$cdnHost/$realMangaId/$realChapterId/'
                  '$imagePrefix$padded.jpg',
                );
              }
            }
          }
        }
      }

      // 4. DOM fallback for navigation via reader.nav.{next,prev}.
      final navCfg = readerConfig['nav'] as Map<String, dynamic>?;
      nextId ??= _extractNavChapterId(workingDoc, navCfg?['next']);
      prevId ??= _extractNavChapterId(workingDoc, navCfg?['prev']);

      // Video/HLS chapter (issue #68): `<video><source src="…master.m3u8">`
      // yields no images, so tag the chapter as a stream for the reader's
      // WebView player. Empty for an ordinary image chapter — same behavior.
      //
      // `reader.video` scopes this to the chapter's own video element; a
      // config without the block gets the legacy page-wide scan unchanged.
      final seenVideo = <String>{};
      final videoUrls = <String>[];
      final placement = _readerImages.extractVideoPlacement(
        workingHtmlContent,
        readerConfig,
      );
      for (final raw in placement.urls) {
        // Protocol-relative (`//cdn/x.m3u8`) and root-relative streams must be
        // absolute for the reader's WebView to load them. Dedupe runs AFTER
        // normalization so `//host/x.m3u8` and `https://host/x.m3u8` — the two
        // copies a wrapper + <source> pair can produce — collapse to one entry.
        final sanitized = _readerImages.sanitizeImageUrl(raw);
        final videoUrl = sanitized.contains(' ')
            ? sanitized.replaceAll(' ', '%20')
            : sanitized;
        if (videoUrl.isEmpty || !seenVideo.add(videoUrl)) continue;
        videoUrls.add(videoUrl);
      }
      // Counted against the pages the image selector matched, then clamped to
      // the surviving list: the reader inserts the card as an item among the
      // pages, and an out-of-range slot would drop it.
      int? videoIndex;
      if (videoUrls.isNotEmpty && placement.index != null) {
        videoIndex = placement.index!.clamp(0, imageUrls.length);
      }
      if (videoUrls.isNotEmpty) {
        _logger.i(
          '$_sourceId video chapter: ${videoUrls.length} stream(s)'
          '${videoIndex == null ? '' : ', after $videoIndex page(s)'}',
        );
      }

      // Follow-iframe fallback: the episode page carries no direct stream,
      // only an embed `<iframe>` whose player computes the stream in JS.
      // Fetch the framed page (Referer = episode URL) and re-run video
      // extraction on it. Config: `reader.video.followIframe: true`,
      // optional `reader.video.iframeSelector` (default `'iframe[src]'`).
      final videoCfg = readerConfig['video'];
      final videoMap = videoCfg is Map
          ? videoCfg.cast<String, dynamic>()
          : const <String, dynamic>{};
      final videoMode = (videoMap['mode'] as String?)?.trim() ?? '';
      String? sniffedReferer;
      final videoSources = <VideoStreamSource>[];
      // Sniffer-accepted media (may be extensionless / MIME-identified, so
      // extension checks cannot see it). Tracked separately from fallback
      // pages so the image branch below never discards a real stream.
      var sniffedMediaSeen = false;
      final declaredReferer = (videoMap['referer'] as String?)?.trim();
      final chapterReferer = declaredReferer?.isNotEmpty == true
          ? declaredReferer!
          : workingUrl;

      void addDirectMedia(
        Uri uri,
        VideoStreamKind kind, {
        required String serverId,
        required String label,
        List<VideoSubtitleTrack> subtitles = const [],
      }) {
        if (videoMode == 'page' ||
            uri.scheme != 'https' ||
            uri.host.isEmpty ||
            uri.userInfo.isNotEmpty) {
          return;
        }
        final streamUrl = uri.toString();
        if (videoSources.any((source) => source.url == streamUrl)) return;
        if (seenVideo.add(streamUrl)) videoUrls.add(streamUrl);
        sniffedReferer ??= chapterReferer;
        videoSources.add(
          VideoStreamSource(
            id: serverId,
            label: label,
            url: streamUrl,
            kind: kind,
            serverId: serverId,
            serverLabel: label,
            referer: chapterReferer,
            subtitles: subtitles,
          ),
        );
      }

      // Dynamic MacCMS routes (yeshex): ONE `/play/{vod}/{sid}/{ep}.html`
      // serves video (m3u8), comic (coms3 .webp) and photo (albs3 .jpg),
      // discriminated only by `player_aaaa.from` + url extension. An
      // image payload must branch to the image reader below instead of
      // falling through to the video-page fallback as an empty video.
      final jsonAssignmentImageUrls = <String>[];
      if (videoMode != 'page' && videoMap.containsKey('jsonAssignment')) {
        final uri = ServerTabExtractor.extractJsonAssignmentUrl(
          document: workingDoc,
          config: videoMap['jsonAssignment'],
        );
        if (uri != null) {
          final kind = EmbedHostExtractor.directMediaKind(uri);
          if (kind != null) {
            // F-DON: tracks declared by the MacCMS chapter page itself,
            // resolved against the page (never the CDN media URI).
            final pageBase = Uri.tryParse(workingUrl);
            addDirectMedia(
              uri,
              kind,
              serverId: 'assignment-0',
              label: 'Server 1',
              subtitles: pageBase == null
                  ? const []
                  : EmbedHostExtractor.subtitleTracksFromHtml(
                      workingHtmlContent,
                      pageBase,
                    ),
            );
          } else if (EmbedHostExtractor.isImageMediaUrl(uri)) {
            final seenAssignmentImages = <String>{};
            for (final candidate
                in ServerTabExtractor.extractJsonAssignmentImageUrls(
                  document: workingDoc,
                  config: videoMap['jsonAssignment'],
                )) {
              if (candidate.scheme != 'https' ||
                  candidate.host.isEmpty ||
                  candidate.userInfo.isNotEmpty ||
                  !EmbedHostExtractor.isImageMediaUrl(candidate)) {
                continue;
              }
              final imageUrl = _readerImages.sanitizeImageUrl(
                candidate.toString(),
              );
              if (imageUrl.isEmpty || !seenAssignmentImages.add(imageUrl)) {
                continue;
              }
              jsonAssignmentImageUrls.add(imageUrl);
            }
            // Live MacCMS gallery pages (yeshex comic/photo) render EVERY
            // page as a DOM `<img>` (35 comic / 20 photo pages verified
            // live) while `player_aaaa` mirrors only the first two. Harvest
            // the same-directory gallery in document order — anchored on
            // the payload image's scheme+host+directory so covers, related
            // items and ads on other paths/hosts stay out — then append
            // any payload image the DOM did not carry. Bounded at 500.
            if (jsonAssignmentImageUrls.isNotEmpty) {
              final anchor = Uri.tryParse(jsonAssignmentImageUrls.first);
              final pageUri = Uri.tryParse(workingUrl);
              if (anchor != null &&
                  anchor.path.contains('/') &&
                  pageUri != null) {
                final anchorDir = anchor.path.substring(
                  0,
                  anchor.path.lastIndexOf('/') + 1,
                );
                final gallery = <String>[];
                final seenGallery = <String>{};
                for (final el in workingDoc.querySelectorAll('img')) {
                  if (gallery.length >= 500) break;
                  final raw =
                      (el.attributes['src'] ?? el.attributes['data-src'] ?? '')
                          .trim();
                  if (raw.isEmpty) continue;
                  // Malformed candidates (bad percent-encoding etc.) are
                  // skipped, never allowed to abort the whole chapter.
                  final Uri resolved;
                  try {
                    resolved = pageUri.resolve(raw);
                  } on FormatException {
                    continue;
                  }
                  if (resolved.scheme != 'https' ||
                      resolved.host != anchor.host ||
                      resolved.userInfo.isNotEmpty ||
                      !resolved.path.startsWith(anchorDir) ||
                      !EmbedHostExtractor.isImageMediaUrl(resolved)) {
                    continue;
                  }
                  final imageUrl = _readerImages.sanitizeImageUrl(
                    resolved.toString(),
                  );
                  if (imageUrl.isEmpty || !seenGallery.add(imageUrl)) {
                    continue;
                  }
                  gallery.add(imageUrl);
                }
                if (gallery.isNotEmpty) {
                  final payloadExtras = jsonAssignmentImageUrls
                      .where(seenGallery.add)
                      .toList();
                  jsonAssignmentImageUrls
                    ..clear()
                    ..addAll(gallery)
                    ..addAll(payloadExtras);
                }
              }
            }
          }
        }
      }

      // Dart-first chapter-page extraction (Phase 4 hosts). Runs on the HTML
      // already fetched for this chapter, before `page` / `webviewSniff` fallbacks.
      if (videoMode == 'directExtract' ||
          (videoMode != 'page' && EmbedHostExtractor.canHandle(workingUrl))) {
        final directSources = await EmbedHostExtractor.extractFromPage(
          dio: _dio,
          pageUrl: workingUrl,
          html: workingHtmlContent,
          referer: url,
          serverIdPrefix: 'direct-0',
          cancelToken: cancelToken,
        );
        for (final src in directSources) {
          if (!seenVideo.add(src.url)) continue;
          videoUrls.add(src.url);
          sniffedReferer ??= src.referer;
          videoSources.add(
            src.copyWith(
              subtitles: SubtitleUrlFilter.dropSprites(src.subtitles),
            ),
          );
        }
        if (videoSources.isNotEmpty) {
          _logger.i(
            '$_sourceId video chapter: ${videoSources.length} stream(s) '
            'via directExtract',
          );
        }
      }

      if (videoUrls.isEmpty && videoMap['followIframe'] == true) {
        final iframeStreams = await _fetchIframeVideoStreams(
          readerDocument: workingDoc,
          episodeUrl: workingUrl,
          readerConfig: readerConfig,
          videoConfig: videoMap,
          rawConfig: rawConfig,
          cookieId: normalizedId,
          cancelToken: cancelToken,
        );
        for (final raw in iframeStreams) {
          final videoUrl = _readerImages.sanitizeImageUrl(raw);
          if (videoUrl.isEmpty || !seenVideo.add(videoUrl)) continue;
          videoUrls.add(videoUrl);
        }
        if (videoUrls.isNotEmpty) {
          _logger.i(
            '$_sourceId video chapter: ${videoUrls.length} stream(s) '
            'via followIframe',
          );
        }
      }

      // WebView-sniff fallback: the stream only exists after the embed's JS
      // runs, so the host app loads the page off-adapter and sniffs its
      // traffic. Runs when nothing was found, or whenever the config opts
      // into `reader.video.mode: webviewSniff` (sniffed streams merge with
      // any static ones). Never throws: a failed sniff keeps static results.
      final sniffer = videoStreamSniffer;
      final serverTabsCfg = videoMap['serverTabs'];
      final inlineEmbedPattern =
          (videoMap['inlineEmbedPattern'] as String?)?.trim() ?? '';
      final rawEmbedCandidates = <ServerEmbedCandidate>[];
      if (serverTabsCfg is Map) {
        final tabsConfig = serverTabsCfg.cast<String, dynamic>();
        rawEmbedCandidates.addAll(
          await ServerTabExtractor.extractFormAjaxEmbeds(
            dio: _dio,
            html: workingHtmlContent,
            chapterUrl: workingUrl,
            config: tabsConfig,
            cancelToken: cancelToken,
          ),
        );

        // `base64Options`: true => the serverTabs block itself carries the
        // option selectors; a Map => standalone decoder configuration.
        // `false` + an optionSelector => plaintext option URLs (Anichin
        // `select#acn-srv option[value]`); the extractor accepts both forms.
        final base64Def =
            tabsConfig['base64Options'] ?? videoMap['base64Options'];
        final hasOptionSelector =
            (tabsConfig['optionSelector'] as String?)?.trim().isNotEmpty ==
                true ||
            (videoMap['optionSelector'] as String?)?.trim().isNotEmpty == true;
        if (base64Def == true || (base64Def == false && hasOptionSelector)) {
          rawEmbedCandidates.addAll(
            ServerTabExtractor.extractBase64OptionEmbeds(
              html: workingHtmlContent,
              chapterUrl: workingUrl,
              config: tabsConfig,
            ),
          );
        } else if (base64Def is Map) {
          rawEmbedCandidates.addAll(
            ServerTabExtractor.extractBase64OptionEmbeds(
              html: workingHtmlContent,
              chapterUrl: workingUrl,
              config: base64Def.cast<String, dynamic>(),
            ),
          );
        }

        // `formGet`: GET tabs such as `.muvipro-player-tabs a[href]` with
        // `?player=N` (Ngefilm / DutaMovie21).
        if (tabsConfig['mode'] == 'formGet' || tabsConfig['formGet'] == true) {
          rawEmbedCandidates.addAll(
            await ServerTabExtractor.extractFormGetEmbeds(
              dio: _dio,
              html: workingHtmlContent,
              chapterUrl: workingUrl,
              config: tabsConfig,
              cancelToken: cancelToken,
            ),
          );
        }
      } else {
        final base64Def = videoMap['base64Options'];
        if (base64Def is Map) {
          rawEmbedCandidates.addAll(
            ServerTabExtractor.extractBase64OptionEmbeds(
              html: workingHtmlContent,
              chapterUrl: workingUrl,
              config: base64Def.cast<String, dynamic>(),
            ),
          );
        }
        if (videoMap['formGet'] == true) {
          rawEmbedCandidates.addAll(
            await ServerTabExtractor.extractFormGetEmbeds(
              dio: _dio,
              html: workingHtmlContent,
              chapterUrl: workingUrl,
              config: videoMap,
              cancelToken: cancelToken,
            ),
          );
        }
      }
      if (inlineEmbedPattern.isNotEmpty) {
        final inlineCandidates = ServerTabExtractor.extractInlineEmbeds(
          html: workingHtmlContent,
          chapterUrl: workingUrl,
          config: videoMap,
        );
        for (final candidate in inlineCandidates) {
          final uri = Uri.parse(candidate.embedUrl);
          final kind = EmbedHostExtractor.directMediaKind(uri);
          if (kind == null) {
            rawEmbedCandidates.add(candidate);
          } else {
            addDirectMedia(
              uri,
              kind,
              serverId: candidate.tabId,
              label: candidate.label,
            );
          }
        }
      }

      // Fallback page for the player's "Web Page" entry. A raw iframe URL
      // self-refers and drops tab context, so with several server tabs prefer
      // a non-abyss candidate page; when every tab is a raw abyss embed keep
      // the chapter page (tabs + proper chapter Referer) instead of the
      // first iframe. Computed before `reversedDataLinkOptions` derivation so
      // synthetic wrapper URLs (e.g. SupJav `lk1`) still enter Phase 1/2
      // resolution and sniffing without replacing the source detail page.
      final preferredFallbackPage = rawEmbedCandidates.isNotEmpty
          ? _preferFallbackPage(rawEmbedCandidates, workingUrl)
          : workingUrl;
      final fallbackPage = videoMap['fallbackToPage'] == true
          ? preferredFallbackPage
          : null;

      // Item #246 — reversed `data-link` token embeds (SupJav): the raw
      // attribute is an opaque reversed token, not a URL, so it can never
      // become a candidate via inlineEmbedPattern. The derivation (reverse
      // + encoded wrapper template) is config-driven; see
      // ServerTabExtractor.extractReversedDataLinkEmbeds for the schema.
      // Derived candidates flow into the same Phase 1/2 resolution and the
      // `embedHosts`-gated unresolved-page keep below as any other tab.
      final reversedDataLinkDef =
          (serverTabsCfg is Map
              ? serverTabsCfg.cast<String, dynamic>()['reversedDataLinkOptions']
              : null) ??
          videoMap['reversedDataLinkOptions'];
      if (reversedDataLinkDef is Map) {
        rawEmbedCandidates.addAll(
          ServerTabExtractor.extractReversedDataLinkEmbeds(
            html: workingHtmlContent,
            chapterUrl: workingUrl,
            config: reversedDataLinkDef.cast<String, dynamic>(),
          ),
        );
      }

      if (videoMode != 'page') {
        final embedCandidates = <ServerEmbedCandidate>[];
        for (final candidate in rawEmbedCandidates) {
          if (videoMap['expandKotakajaibMirrors'] == true) {
            embedCandidates.addAll(
              await ServerTabExtractor.expandKotakajaibMirrors(
                dio: _dio,
                candidate: candidate,
                chapterUrl: workingUrl,
                cancelToken: cancelToken,
              ),
            );
          } else {
            embedCandidates.add(candidate);
          }
        }

        if (embedCandidates.isNotEmpty) {
          // Phase 1: resolve every candidate with pure Dart before touching any
          // WebView. One successful host is enough to short-circuit sniffing.
          final dartHandled = List<bool>.filled(embedCandidates.length, false);
          // Tabs Dart resolved even to an already-known stream URL: still
          // handled, so the opt-in page fallback must not shadow them.
          final dartResolved = List<bool>.filled(embedCandidates.length, false);
          for (var i = 0; i < embedCandidates.length; i++) {
            final candidate = embedCandidates[i];
            _throwIfCancelled(cancelToken, candidate.embedUrl);
            if (!EmbedHostExtractor.canHandle(candidate.embedUrl)) continue;
            final directSources = await EmbedHostExtractor.extract(
              dio: _dio,
              embedUrl: candidate.embedUrl,
              referer: workingUrl,
              serverIdPrefix: candidate.tabId,
              serverLabelPrefix: candidate.label,
              cancelToken: cancelToken,
            );
            if (directSources.isEmpty) continue;
            dartResolved[i] = true;
            var added = false;
            for (final src in directSources) {
              if (!seenVideo.add(src.url)) continue;
              added = true;
              videoUrls.add(src.url);
              sniffedReferer ??= src.referer ?? candidate.embedUrl;
              videoSources.add(
                src.copyWith(
                  subtitles: SubtitleUrlFilter.dropSprites(src.subtitles),
                ),
              );
            }
            if (added) dartHandled[i] = true;
          }

          // Phase 2: sniff only unresolved candidates when no native playable
          // stream was already extracted by Dart for this chapter.
          final hasNativeDartSource = videoSources.any(
            (s) => s.isNativePlayable,
          );
          if (sniffer != null && !hasNativeDartSource) {
            for (var i = 0; i < embedCandidates.length; i++) {
              if (dartHandled[i]) continue;
              final candidate = embedCandidates[i];
              final embedHost =
                  Uri.tryParse(candidate.embedUrl)?.host.trim().toLowerCase() ??
                  '';
              final embedAllowed = <String>[
                if (embedHost.isNotEmpty) embedHost,
                ..._readAllowedHosts(videoMap['embedHosts']),
              ];
              final sniffed = await _sniffVideoStreams(
                sniffer: sniffer,
                pageUrl: candidate.embedUrl,
                readerConfig: readerConfig,
                videoConfig: {
                  ...videoMap,
                  'allowedHosts': [
                    ..._readAllowedHosts(videoMap['allowedHosts']),
                    ...embedAllowed,
                  ],
                  // Collected-media enforcement keys off the configured
                  // `reader.video.allowedHosts` ONLY — the merged sniff
                  // gate above also carries embed-page hosts, and sniffed
                  // CDN media legitimately lives off the embed host.
                  'hostEnforcementAllowedHosts': _readAllowedHosts(
                    videoMap['allowedHosts'],
                  ),
                },
                rawConfig: rawConfig,
                cookieId: normalizedId,
                cancelToken: cancelToken,
              );
              for (var j = 0; j < sniffed.length; j++) {
                final entry = sniffed[j];
                final raw = entry['url']?.toString() ?? '';
                final videoUrl = _readerImages.sanitizeImageUrl(raw);
                if (videoUrl.isEmpty || !seenVideo.add(videoUrl)) continue;
                videoUrls.add(videoUrl);
                final ref = entry['referer']?.toString().trim();
                final effectiveRef = (ref != null && ref.isNotEmpty)
                    ? ref
                    : candidate.embedUrl;
                sniffedReferer ??= effectiveRef;
                final entrySubs = <VideoSubtitleTrack>[];
                final seenEntrySubs = <String>{};
                final rawSubs = entry['subtitles'];
                if (rawSubs is List) {
                  for (final sub in rawSubs) {
                    if (sub is! String) continue;
                    final subUrl = _readerImages.sanitizeImageUrl(sub);
                    if (subUrl.isNotEmpty && seenEntrySubs.add(subUrl)) {
                      entrySubs.add(
                        VideoSubtitleTrack(
                          url: subUrl,
                          mimeType: VideoSubtitleTrack.inferSubtitleMimeType(
                            subUrl,
                          ),
                        ),
                      );
                    }
                  }
                }
                final mimeHint = entry['mimeHint']?.toString().trim();
                sniffedMediaSeen = true;
                videoSources.add(
                  VideoStreamSource(
                    id: '${candidate.tabId}-$j',
                    label: sniffed.length > 1
                        ? '${candidate.label} (${j + 1})'
                        : candidate.label,
                    url: videoUrl,
                    kind: _inferStreamKind(videoUrl, mimeHint),
                    mimeType: mimeHint,
                    serverId: candidate.tabId,
                    serverLabel: candidate.label,
                    referer: effectiveRef,
                    subtitles: SubtitleUrlFilter.dropSprites(entrySubs),
                  ),
                );
              }
            }
          }
          // Opt-in (`reader.video.includeUnresolvedServerPages`, C3): keep
          // valid-but-unresolved server tabs as WebView page entries so the
          // user can still open them. This runs even after Dart produced a
          // native stream: a single extractor's CDN can 403 in Media3, and
          // the other mirrors must stay selectable instead of disappearing.
          // Native streams stay first; no network runs here.
          if (videoMap['includeUnresolvedServerPages'] == true) {
            final resolvedTabIds = <String>{
              for (final src in videoSources)
                if (src.serverId != null) src.serverId!,
            };
            // Only confirmed `embedHosts` (plus the chapter's own host) may
            // become a WebView entry — that whitelist is what keeps ad tabs
            // out. Mirrors omitted from it are a config concern, not an
            // engine one: broadening this set would re-admit ad hosts.
            final allowedEmbedHosts = <String>{
              ..._readAllowedHosts(videoMap['embedHosts']),
            };
            var appendedPages = 0;
            for (var i = 0; i < embedCandidates.length; i++) {
              // Dart-resolved (fresh or duplicate URL) and sniff-resolved
              // tabs already play natively — never shadow them with a page.
              if (dartHandled[i] || dartResolved[i]) continue;
              final candidate = embedCandidates[i];
              if (resolvedTabIds.contains(candidate.tabId)) continue;
              if (!ServerTabExtractor.isUnresolvedPageCandidate(
                embedUrl: candidate.embedUrl,
                chapterUrl: workingUrl,
                allowedHosts: allowedEmbedHosts,
              )) {
                continue;
              }
              final pageUrl = candidate.embedUrl.trim();
              // Never duplicate the configured fallback page or an already
              // surfaced stream URL in the Sources dialog.
              if (fallbackPage != null && fallbackPage == pageUrl) continue;
              if (!seenVideo.add(pageUrl)) continue;
              videoSources.add(
                VideoStreamSource(
                  id: '${candidate.tabId}-page',
                  label: candidate.label,
                  url: pageUrl,
                  kind: VideoStreamKind.page,
                  serverId: candidate.tabId,
                  serverLabel: candidate.label,
                  referer: chapterReferer,
                ),
              );
              appendedPages++;
            }
            if (appendedPages > 0) {
              _logger.i(
                '$_sourceId video chapter: $appendedPages unresolved '
                'server page(s) kept after native streams',
              );
            }
          }
        }
      }

      if (videoMode == 'page') {
        videoUrls
          ..clear()
          ..add(preferredFallbackPage);
        videoSources.clear();
        sniffedReferer = workingUrl;
      } else if (videoSources.isEmpty || videoMode == 'webviewSniff') {
        // Also try pure-Dart EmbedHostExtractor for static iframe URLs (e.g.,
        // AniHentai nhplayer.com, AnimeXin dailymotion, Anoboy blogger.com)
        // before falling back to WebView sniffing.
        final staticEmbedUrls = List<String>.from(videoUrls);
        for (var idx = 0; idx < staticEmbedUrls.length; idx++) {
          final embedUrl = staticEmbedUrls[idx];
          if (!EmbedHostExtractor.canHandle(embedUrl)) continue;
          final directSources = await EmbedHostExtractor.extract(
            dio: _dio,
            embedUrl: embedUrl,
            referer: workingUrl,
            serverIdPrefix: 'embed-$idx',
            cancelToken: cancelToken,
          );
          if (directSources.isNotEmpty) {
            videoUrls.remove(embedUrl);
            seenVideo.remove(embedUrl);
            for (final src in directSources) {
              if (!seenVideo.add(src.url)) continue;
              videoUrls.add(src.url);
              sniffedReferer ??= src.referer ?? embedUrl;
              videoSources.add(
                src.copyWith(
                  subtitles: SubtitleUrlFilter.dropSprites(src.subtitles),
                ),
              );
            }
          }
        }

        if (videoSources.isEmpty && videoUrls.isNotEmpty) {
          for (var idx = 0; idx < videoUrls.length; idx++) {
            final uri = Uri.tryParse(videoUrls[idx]);
            if (uri == null) continue;
            final kind = EmbedHostExtractor.directMediaKind(uri);
            if (kind != null) {
              addDirectMedia(
                uri,
                kind,
                serverId: 'direct-$idx',
                label: 'Server ${idx + 1}',
              );
            }
          }
        }

        final sniffMode = videoMode == 'webviewSniff';
        // Javtiful media streams are extensionless and the page embeds `*_preview.mp4`
        // thumbnails that a generic sniffer can mistake for the main video.
        final skipGenericSniff = _sourceId == 'javtiful' && !sniffMode;
        if ((videoSources.isEmpty || sniffMode) &&
            !skipGenericSniff &&
            (videoUrls.isEmpty || sniffMode) &&
            sniffer != null) {
          final sniffed = await _sniffVideoStreams(
            sniffer: sniffer,
            pageUrl: workingUrl,
            readerConfig: readerConfig,
            videoConfig: videoMap,
            rawConfig: rawConfig,
            cookieId: normalizedId,
            cancelToken: cancelToken,
          );
          for (var entryIndex = 0; entryIndex < sniffed.length; entryIndex++) {
            final entry = sniffed[entryIndex];
            final raw = entry['url']?.toString() ?? '';
            final videoUrl = _readerImages.sanitizeImageUrl(raw);
            if (videoUrl.isEmpty) continue;
            // Tracks are examined BEFORE the seenVideo skip so a
            // duplicate-URL entry merges its tracks into the existing
            // structured source instead of dropping them.
            final entrySubs = <VideoSubtitleTrack>[];
            final seenEntrySubs = <String>{};
            final rawSubs = entry['subtitles'];
            if (rawSubs is List) {
              for (final sub in rawSubs) {
                if (sub is! String) continue;
                final subUrl = _readerImages.sanitizeImageUrl(sub);
                if (subUrl.isNotEmpty && seenEntrySubs.add(subUrl)) {
                  entrySubs.add(
                    VideoSubtitleTrack(
                      url: subUrl,
                      mimeType: VideoSubtitleTrack.inferSubtitleMimeType(
                        subUrl,
                      ),
                    ),
                  );
                }
              }
            }
            final filteredSubs = SubtitleUrlFilter.dropSprites(entrySubs);
            final existingIndex = videoSources.indexWhere(
              (s) => s.url == videoUrl,
            );
            if (existingIndex >= 0) {
              if (filteredSubs.isNotEmpty) {
                final existing = videoSources[existingIndex];
                final owned = {for (final s in existing.subtitles) s.url};
                videoSources[existingIndex] = existing.copyWith(
                  subtitles: [
                    ...existing.subtitles,
                    for (final s in filteredSubs)
                      if (owned.add(s.url)) s,
                  ].take(16).toList(),
                );
              }
              continue;
            }
            final isNewUrl = seenVideo.add(videoUrl);
            sniffedMediaSeen = true;
            if (isNewUrl) videoUrls.add(videoUrl);
            final ref = entry['referer']?.toString().trim();
            final effectiveRef = (ref != null && ref.isNotEmpty)
                ? ref
                : workingUrl;
            sniffedReferer ??= effectiveRef;
            final mimeHint = entry['mimeHint']?.toString().trim();
            videoSources.add(
              VideoStreamSource(
                id: 'sniff-$entryIndex',
                label: 'Server ${videoSources.length + 1}',
                url: videoUrl,
                kind: _inferStreamKind(videoUrl, mimeHint),
                mimeType: mimeHint,
                referer: effectiveRef,
                subtitles: filteredSubs,
              ),
            );
          }
          if (videoUrls.isNotEmpty) {
            _logger.i(
              '$_sourceId video chapter: ${videoUrls.length} stream(s) '
              'after webviewSniff',
            );
          } else if (videoMap['fallbackToPage'] == true) {
            _logger.i(
              '$_sourceId video chapter: webviewSniff empty, falling back to page URL',
            );
            videoUrls.add(workingUrl);
            sniffedReferer = workingUrl;
          }
        }
      }

      // Where the player came from. Hotlink-protected hosts validate it against
      // the page that framed them, so the chapter URL is the truthful default;
      // `reader.video.referer` overrides it when the site expects another origin.
      String? videoReferer;
      // Structured-only/page-mode chapters carry `videoSources` (or a
      // fallback page) without legacy `videoUrls`; they still need the
      // chapter Referer for the Web Page hop.
      if (videoUrls.isNotEmpty ||
          videoSources.isNotEmpty ||
          (fallbackPage != null && fallbackPage.isNotEmpty)) {
        if (declaredReferer != null && declaredReferer.isNotEmpty) {
          videoReferer = declaredReferer;
        } else {
          videoReferer = sniffedReferer ?? url;
        }
      }
      // Item 328 RCA: single-wrapper chapters derive sniffedReferer
      // from the embed source itself (the embedUrl), which equals the
      // explicit fallback page. A self-Referer is dropped by the
      // player, losing the episode framing Referer the wrapper was
      // loaded with; carry the chapter URL instead. Per-source native
      // media Referers are untouched.
      if (videoReferer != null &&
          fallbackPage != null &&
          videoReferer == fallbackPage) {
        // workingUrl, not url: readerPageLink resolution may have
        // moved the framing page, and workingUrl is the Referer the
        // extractor itself was given.
        videoReferer = workingUrl;
      }

      // madarascans-style configs declare dead→live image host rewrites in
      // `reader.imageHostRewrite`; apply once after all image sources ran.
      imageUrls = _applyImageHostRewrite(
        imageUrls,
        readerConfig['imageHostRewrite'],
      );

      // Image-vs-video branch (yeshex comic/photo): the assignment carried
      // still images and NO video stream was extracted by any path above
      // (directExtract, embeds, sniff). Payload images lead; DOM images
      // are appended deduped. Any playable video wins and this stays idle,
      // keeping the video path byte-identical for m3u8/mp4 payloads.
      // Page-only sources (unresolved embed tabs, the sniff-empty fallback
      // page `videoUrls == [workingUrl]`) are not video — they must not
      // defeat the branch. Only a natively playable stream (or a direct
      // media URL in the legacy list) does.
      final hasActualVideo =
          sniffedMediaSeen ||
          videoSources.any((s) => s.isNativePlayable) ||
          // Shared inference (not directMediaKind): legacy DOM/sniff lists
          // also carry .mov/.m4v/.mkv progressive streams the native
          // player classifies — those are actual video too.
          videoUrls.any((u) {
            if (u == workingUrl) return false;
            final inferred = VideoStreamSource.inferKindFromUrl(u);
            return inferred == VideoStreamKind.hls ||
                inferred == VideoStreamKind.dash ||
                inferred == VideoStreamKind.progressive;
          });
      final branchToAssignmentImages =
          jsonAssignmentImageUrls.isNotEmpty && !hasActualVideo;
      if (branchToAssignmentImages) {
        final seenImages = jsonAssignmentImageUrls.toSet();
        imageUrls = [
          ...jsonAssignmentImageUrls,
          ...imageUrls.where(seenImages.add),
        ];
        _logger.i(
          '$_sourceId jsonAssignment image chapter: '
          '${jsonAssignmentImageUrls.length} image(s), no video stream',
        );
      }

      String? textPageUrl;
      if (imageUrls.isEmpty &&
          videoUrls.isEmpty &&
          videoSources.isEmpty &&
          (fallbackPage == null || fallbackPage.isEmpty)) {
        final textRule = ReaderTextChapterRule.tryParse(
          readerConfig['textChapter'],
        );
        if (textRule != null &&
            textRule.matches(doc: workingDoc, tsReaderData: tsReaderData)) {
          textPageUrl = _resolveAuthorizedTextChapterUrl(
            workingUrl: workingUrl,
            rawConfig: rawConfig,
            responseRealUri: workingRealUri,
          );
          if (textPageUrl != null) {
            _logger.i(
              '$_sourceId text-only chapter verified via declarative marker',
            );
          }
        }
      }

      // Item 328 RCA: a single-source stream whose only native source
      // fails (e.g. gdvid.info 404/2004) must not dead-end in the
      // player terminal branch. Carry a recovery-only rescue page
      // (the chapter page itself) whenever playable video exists;
      // the explicit `fallbackPageUrl` keeps its user-visible
      // semantics (Web Page entry, Copy Link) unchanged.
      final rescueFallbackPage =
          (videoSources.isNotEmpty || videoUrls.isNotEmpty) ? workingUrl : null;

      return ChapterData(
        images: imageUrls,
        videoUrls: branchToAssignmentImages ? const [] : videoUrls,
        videoSources: branchToAssignmentImages ? const [] : videoSources,
        fallbackPageUrl: branchToAssignmentImages ? null : fallbackPage,
        rescueFallbackPageUrl: branchToAssignmentImages
            ? null
            : rescueFallbackPage,
        textPageUrl: textPageUrl,
        videoIndex: branchToAssignmentImages ? null : videoIndex,
        videoReferer: branchToAssignmentImages ? null : videoReferer,
        nextChapterId: nextId,
        prevChapterId: prevId,
      );
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) rethrow;
      // 🚀 Re-throw Cloudflare 403 so WebViewSessionAdapter can handle it
      if (e.response?.statusCode == 403) {
        final cfMitigated = e.response?.headers.value('cf-mitigated');
        if (cfMitigated != null) {
          _logger.w(
            '$_sourceId detected Cloudflare 403 in chapter fetch for $chapterId, re-throwing for WebViewSessionAdapter',
          );
          rethrow;
        }
      }
      _logger.e(
        '$_sourceId scraper chapter fetch failed for $chapterId',
        error: e,
      );
      FetchErrorReporter.notify(
        e,
        sourceId: _sourceId,
        url: url,
        feature: 'reader',
        statusCode: e.response?.statusCode,
      );
      return null;
    } catch (e) {
      if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
      _logger.e(
        '$_sourceId scraper chapter fetch failed for $chapterId',
        error: e,
      );
      FetchErrorReporter.notify(
        e,
        sourceId: _sourceId,
        url: url,
        feature: 'reader',
      );
      return null;
    }
  }

  String? _resolveAuthorizedTextChapterUrl({
    required String workingUrl,
    required Map<String, dynamic> rawConfig,
    Uri? responseRealUri,
  }) {
    final baseRaw =
        rawConfig['baseUrl']?.toString().trim() ?? _urlBuilder.baseUrl.trim();
    final baseUri = Uri.tryParse(baseRaw);
    final targetUri = Uri.tryParse(workingUrl.trim());
    if (baseUri == null ||
        targetUri == null ||
        (baseUri.scheme != 'http' && baseUri.scheme != 'https') ||
        (targetUri.scheme != 'http' && targetUri.scheme != 'https') ||
        baseUri.host.isEmpty ||
        targetUri.host.isEmpty ||
        targetUri.userInfo.isNotEmpty ||
        targetUri.origin != baseUri.origin) {
      return null;
    }
    if (responseRealUri != null &&
        responseRealUri.hasAuthority &&
        responseRealUri.host.isNotEmpty &&
        responseRealUri.origin != targetUri.origin) {
      return null;
    }
    return targetUri.toString();
  }

  /// Rewrite image hostnames declared in `reader.imageHostRewrite`
  /// (`{"dead.host": "live.host"}`). Only the host is replaced — scheme,
  /// path, query and fragment are preserved. Non-HTTP values pass through.
  List<String> _applyImageHostRewrite(List<String> urls, dynamic rewriteDef) {
    if (rewriteDef is! Map || rewriteDef.isEmpty) return urls;
    final rules = <MapEntry<String, String>>[];
    for (final entry in rewriteDef.entries) {
      final from = entry.key.toString().trim().toLowerCase();
      final to = entry.value.toString().trim();
      if (from.isNotEmpty && to.isNotEmpty) rules.add(MapEntry(from, to));
    }
    if (rules.isEmpty) return urls;
    return urls.map((raw) {
      final uri = Uri.tryParse(raw);
      if (uri == null || !uri.hasScheme || uri.host.isEmpty) return raw;
      final host = uri.host.toLowerCase();
      for (final rule in rules) {
        if (host == rule.key) return uri.replace(host: rule.value).toString();
      }
      return raw;
    }).toList();
  }

  /// Canonicalizes a bare single-segment id against a MacCMS-style
  /// `/play/{id}.html` chapter template (see the call site in
  /// [_fetchChapterImagesImpl]). Returns the input unchanged for composite
  /// ids (`618300/1/2`), ids carrying query/fragment, and every other
  /// template shape. Never mutates the caller's saved id — the result is
  /// only used to build the request URL.
  ({String template, String id}) _canonicalPlayChapterRequest({
    required String chapterTemplate,
    required String normalizedId,
    required bool hasMacCmsEvidence,
  }) {
    final unchanged = (template: chapterTemplate, id: normalizedId);
    if (!hasMacCmsEvidence) return unchanged;
    final id = normalizedId.trim();
    if (id.isEmpty ||
        id.contains('/') ||
        id.contains('?') ||
        id.contains('#')) {
      return unchanged;
    }
    final trimmed = chapterTemplate.trim();
    final match = RegExp(
      r'^/play/\{(id|contentId)\}\.html$',
      caseSensitive: false,
    ).firstMatch(trimmed);
    if (match == null) return unchanged;
    // A slug/id that still carries the `.html` suffix (full-path captures)
    // must not produce `/play/<id>.html/1/1.html`.
    final bareId = id.endsWith('.html')
        ? id.substring(0, id.length - '.html'.length)
        : id;
    if (bareId.isEmpty || bareId.contains('/')) return unchanged;
    // Deliberately NOT the configured `chapters` pattern: in the generic
    // engine that key names a chapter-LIST index page, not a playback
    // route. The MacCMS play route's first episode is derived from the
    // play template shape itself (`/play/{id}.html` -> `/1/1` suffix).
    final placeholder = '{${match.group(1)}}';
    return (
      template: trimmed.replaceFirst(
        '$placeholder.html',
        '$placeholder/1/1.html',
      ),
      id: bareId,
    );
  }

  // Normalize chapterId against template prefix to prevent double-prefix.
  ///
  // When a broad regex extracts an ID that already includes a URL path prefix
  // (e.g. `/manhwa/queen-bee/side-story-3`), and the template also has that
  // prefix (e.g. `/manhwa/{id}`), building the full URL produces
  // `/manhwa//manhwa/queen-bee/...`. Strip the template's static prefix from
  // the ID so substitution is clean.
  ///
  //  simple path-based stripping — works for all current configs.
  // Upgrade to template-aware AST parsing if exotic configs collide.
  String _normalizeChapterIdForTemplate(String chapterId, String template) {
    if (chapterId.isEmpty) return chapterId;

    final placeholder = template.contains('{contentId}')
        ? '{contentId}'
        : '{id}';
    if (!template.contains(placeholder)) return chapterId;

    final prefix = template.split(placeholder).first;
    if (prefix.isEmpty || prefix == '/') {
      // Template starts with placeholder — nothing to strip.
      // Still strip leading `/` if id starts with `/` and baseUrl is about to
      // prepend, so `https://host//path` doesn't appear.
      while (chapterId.startsWith('/')) {
        chapterId = chapterId.substring(1);
      }
      return chapterId;
    }

    // Strip prefix from the beginning of the id.
    final normPrefix = prefix.endsWith('/') ? prefix : '$prefix/';
    var stripped = chapterId;
    if (stripped.startsWith(normPrefix)) {
      stripped = stripped.substring(normPrefix.length);
    }
    // Strip any path separators at the start.
    while (stripped.startsWith('/')) {
      stripped = stripped.substring(1);
    }
    // Preserve a trailing slash: madara sites (mangaread.org) 301
    // `/manga/x/chapter-N` → `/manga/x/chapter-N/`, and their redirect chain
    // loops when followed, so dropping the slash breaks reader/download.
    // The `//path/` double-slash this once guarded against came from ids that
    // BOTH started and ended with `/` — leading slashes are already removed
    // above, so that case can't occur here.
    return stripped;
  }

  // Extract the last meaningful path slug from a URL.
  ///
  // We match the common `/manga/<slug>` and `/<slug>-chapter-<number>`
  // shapes before attempting [Uri.parse]. Regex matching tolerates raw
  // Unicode path characters such as `〜` and `ー`, which can appear in source
  // URLs and may throw inside `Uri.parse` when the path is not already
  // percent-encoded.
  ///
  // Examples:
  // - `https://komiku.org/manga/one-piece/` -> `one-piece`
  // - `https://komiku.org/manga/title-%E3%80%9Cspecial%E3%80%9C/` ->
  //   `title-〜special〜`
  // - `https://komiku.org/nishuume-cheat-〜-chapter-1/` ->
  //   `nishuume-cheat-〜-chapter-1`

  // Shared pure twin in `html_field_extract.dart` (isolate-safe).
  String _extractSlugFromUrl(String url) => shared.extractSlugFromUrl(url);

  String? _extractNavChapterId(dom.Document doc, dynamic navDef) {
    if (navDef is String) {
      final href = _parser.extractString(
        doc,
        FieldSelector(selector: navDef, attribute: 'href'),
      );
      if (href == null || href.isEmpty || href.startsWith('#')) {
        return null;
      }
      return _extractSlugFromUrl(href);
    }

    final defMap = _toDefMap(navDef);
    if (defMap == null) return null;

    final transform = defMap['transform'] as String?;
    final selector = _readerImages.fieldDefToSelector(defMap);
    if (selector == null) return null;

    var value = _parser.extractString(doc, selector)?.trim() ?? '';
    if (value.isEmpty || value == '#') return null;
    if (transform == 'slug') {
      value = _extractSlugFromUrl(value);
    } else if (transform == 'cleanText') {
      value = normalizeWhitespace(value);
    }

    return value.isEmpty ? null : value;
  }

  Future<List<String>> _fetchAjaxHtmlImages({
    required Map<String, dynamic> rawConfig,
    required Map<String, dynamic> readerConfig,
    required dom.Document readerDocument,
    required String readerPageUrl,
    CancelToken? cancelToken,
  }) async {
    final requestConfig = (readerConfig['request'] as Map?)
        ?.cast<String, dynamic>();
    if (requestConfig == null) {
      _logger.w('$_sourceId ajaxHtmlImages: missing reader.request config');
      return const [];
    }

    final method = ((requestConfig['method'] as String?) ?? 'POST')
        .trim()
        .toUpperCase();
    final requestUrlTemplate = (requestConfig['url'] as String?)?.trim() ?? '';
    if (requestUrlTemplate.isEmpty) {
      _logger.w('$_sourceId ajaxHtmlImages: request.url is empty');
      return const [];
    }

    final bodyFields = _readerImages.extractAjaxRequestFields(
      readerDocument: readerDocument,
      requestConfig: requestConfig,
      fieldGroup: 'body',
    );
    if (bodyFields == null) return const [];

    final queryFields = _readerImages.extractAjaxRequestFields(
      readerDocument: readerDocument,
      requestConfig: requestConfig,
      fieldGroup: 'query',
    );
    if (queryFields == null) return const [];

    final queryParameters = <String, dynamic>{...queryFields};
    if (method == 'GET' && bodyFields.isNotEmpty) {
      for (final entry in bodyFields.entries) {
        queryParameters.putIfAbsent(entry.key, () => entry.value);
      }
    }

    final headers = _resolveRequestHeaders(
      rawConfig,
      fallbackReferer: readerPageUrl,
    );
    headers['Referer'] = readerPageUrl;

    final origin = Uri.tryParse(readerPageUrl)?.origin;
    if (origin != null && origin.isNotEmpty) {
      headers.putIfAbsent('Origin', () => origin);
    }

    final ajaxHeaders =
        (requestConfig['headers'] as Map?)?.cast<String, dynamic>() ?? {};
    headers.addAll(ajaxHeaders);

    final requestUrl = _urlBuilder.resolve(requestUrlTemplate, const {});
    final configuredContentType = (requestConfig['contentType'] as String?)
        ?.trim();
    final contentType =
        configuredContentType == null || configuredContentType.isEmpty
        ? (method == 'POST' ? Headers.formUrlEncodedContentType : null)
        : configuredContentType;

    final response = await _executeRequest<Response<String>>(
      () => _dio.request<String>(
        requestUrl,
        cancelToken: cancelToken,
        data: method == 'GET' ? null : bodyFields,
        queryParameters: queryParameters.isEmpty ? null : queryParameters,
        options: Options(
          method: method,
          headers: headers,
          contentType: contentType,
          responseType: ResponseType.plain,
          validateStatus: (status) => status != null && status < 500,
        ),
      ),
    );

    if (!_isSuccessStatus(response.statusCode)) {
      if (response.statusCode == 403 &&
          (response.headers.value('cf-mitigated')?.isNotEmpty ?? false)) {
        _logger.w(
          '$_sourceId ajaxHtmlImages: blocked by site protection (403 cf-mitigated) for $requestUrl',
        );
      }
      _logger.w(
        '$_sourceId ajaxHtmlImages: request failed with status ${response.statusCode} for $requestUrl',
      );
      return const [];
    }

    final responseHtml = response.data ?? '';
    if (responseHtml.trim().isEmpty) {
      _logger.w(
        '$_sourceId ajaxHtmlImages: empty HTML response for $requestUrl',
      );
      return const [];
    }

    final responseConfig =
        (readerConfig['response'] as Map?)?.cast<String, dynamic>() ?? {};
    final imagesDef = responseConfig['images'] ?? readerConfig['images'];
    final defMap = _toDefMap(imagesDef);
    if (defMap == null) {
      _logger.w(
        '$_sourceId ajaxHtmlImages: response.images selector is missing',
      );
      return const [];
    }

    final selector = _readerImages.fieldDefToSelector(defMap);
    if (selector == null) {
      _logger.w(
        '$_sourceId ajaxHtmlImages: response.images selector is invalid',
      );
      return const [];
    }

    final responseDoc = _parser.parse(responseHtml);
    final rawUrls = _parser.extractList(responseDoc, selector);
    final normalizedUrls = _readerImages.normalizeChapterImageUrls(rawUrls);
    if (normalizedUrls.isEmpty) {
      _logger.w(
        '$_sourceId ajaxHtmlImages: no images extracted using selector "${selector.selector}"',
      );
    }

    return normalizedUrls;
  }

  // Fallback: when chapterDataScript fails (e.g. Next.js SPA reader),
  // fetch the detail page and extract preview image URLs from
  // `hencover.xyz/preview/{mangaId}/{chapterId}/hr_NNNN.jpg`, then
  // rewrite them to the reader CDN (`henread.xyz`).
  Future<List<String>> _extractDetailPreviewImages({
    required Map<String, dynamic> rawConfig,
    required Map<String, dynamic> readerConfig,
    required String chapterHtmlContent,
    CancelToken? cancelToken,
  }) async {
    final cdnHost = readerConfig['cdnHost'] as String?;
    if (cdnHost == null || cdnHost.isEmpty) return const [];

    final previewHost =
        (readerConfig['previewHost'] as String?)?.trim().isNotEmpty == true
        ? (readerConfig['previewHost'] as String).trim()
        : 'hencover.xyz';
    final imagePrefix = readerConfig['imagePrefix'] as String? ?? 'hr_';

    // Extract preview image URLs from the chapter page HTML.
    // Pattern: https://hencover.xyz/preview/{mangaId}/{chapterId}/hr_NNNN.jpg
    // CRITICAL: only match 4-digit page numbers (0001-9999) to avoid
    // matching cover images like hr_289618.jpg (6-digit manga ID).
    final previewRegex = RegExp(
      'https?://${RegExp.escape(previewHost)}/preview/(\\d+)/(\\d+)/'
      '${RegExp.escape(imagePrefix)}(\\d{4})\\.(jpg|jpeg|png|webp)',
      caseSensitive: false,
    );

    final matches = previewRegex.allMatches(chapterHtmlContent).toList();
    if (matches.isEmpty) {
      _logger.d(
        '$_sourceId detailPreviewImages: no preview URLs found in chapter HTML',
      );
      return const [];
    }

    // Extract mangaId and chapterId from the first match.
    final mangaId = matches.first.group(1)!;
    final chapterId = matches.first.group(2)!;
    final maxPage = matches
        .map((m) => int.tryParse(m.group(3)!) ?? 0)
        .reduce((a, b) => a > b ? a : b);

    _logger.d(
      '$_sourceId detailPreviewImages: found ${matches.length} previews, '
      'mangaId=$mangaId, chapterId=$chapterId, maxPage=$maxPage',
    );

    // Build reader CDN URLs.
    final ext = matches.first.group(4)!;
    const width = 4; // always 4-digit padded

    final urls = <String>[];
    for (int i = 1; i <= maxPage; i++) {
      final padded = i.toString().padLeft(width, '0');
      urls.add('https://$cdnHost/$mangaId/$chapterId/$imagePrefix$padded.$ext');
    }

    return urls;
  }

  /// Follow-iframe video fallback (config `reader.video.followIframe`).
  ///
  /// Collects embed `<iframe>` URLs from the episode page (matching
  /// `video.iframeSelector`, default `'iframe[src]'`), resolves each against
  /// the episode URL, fetches it with `Referer` = episode URL, and re-runs
  /// video extraction on the framed HTML. Returns raw stream values; the
  /// caller sanitizes and dedupes. Never throws except on cancellation.
  Future<List<String>> _fetchIframeVideoStreams({
    required dom.Document readerDocument,
    required String episodeUrl,
    required Map<String, dynamic> readerConfig,
    required Map<String, dynamic> videoConfig,
    required Map<String, dynamic> rawConfig,
    required String cookieId,
    CancelToken? cancelToken,
  }) async {
    final selector =
        (videoConfig['iframeSelector'] as String?)?.trim().isNotEmpty == true
        ? (videoConfig['iframeSelector'] as String).trim()
        : 'iframe[src]';
    final attribute =
        (videoConfig['attribute'] as String?)?.trim().isNotEmpty == true
        ? (videoConfig['attribute'] as String).trim()
        : 'src';

    final def = _readerImages.fieldDefToSelector({
      'selector': selector,
      'attribute': attribute,
    });
    if (def == null) return const [];
    final rawSrcs = _parser.extractList(readerDocument, def);

    // Bound the fetch storm: a page with many embeds only needs its players.
    const maxIframes = 5;
    final iframeUrls = <String>[];
    for (final src in rawSrcs) {
      final trimmed = src.trim();
      if (trimmed.isEmpty || trimmed.startsWith('data:')) continue;
      String resolved;
      try {
        resolved = Uri.parse(episodeUrl).resolve(trimmed).toString();
      } catch (_) {
        resolved = _urlBuilder.resolve(trimmed, const {});
      }
      if (resolved.isEmpty) continue;
      if (!iframeUrls.contains(resolved)) iframeUrls.add(resolved);
      if (iframeUrls.length >= maxIframes) break;
    }
    if (iframeUrls.isEmpty) {
      _logger.d('$_sourceId followIframe: no embed iframes on $episodeUrl');
      return const [];
    }

    final streams = <String>[];
    for (final iframeUrl in iframeUrls) {
      _throwIfCancelled(cancelToken, iframeUrl);
      try {
        final headers = _resolveRequestHeaders(
          rawConfig,
          fallbackReferer: episodeUrl,
          readerConfig: readerConfig,
          cookieId: cookieId,
        );
        headers['Referer'] = episodeUrl;
        final response = await _executeRequest<Response<String>>(
          () => _dio.get<String>(
            iframeUrl,
            cancelToken: cancelToken,
            options: Options(
              responseType: ResponseType.plain,
              headers: headers,
            ),
          ),
        );
        final iframeHtml = response.data ?? '';
        if (iframeHtml.isEmpty) continue;
        final placement = _readerImages.extractVideoPlacement(
          iframeHtml,
          readerConfig,
        );
        if (placement.urls.isNotEmpty) {
          _logger.d(
            '$_sourceId followIframe: ${placement.urls.length} stream(s) '
            'in $iframeUrl',
          );
          streams.addAll(placement.urls);
          break;
        }
      } catch (e) {
        if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
        _logger.w('$_sourceId followIframe fetch failed for $iframeUrl: $e');
      }
    }
    return streams;
  }

  /// WebView-sniff video fallback via the injected [VideoStreamSniffer].
  ///
  /// Returns the sniffer's raw `{'url', 'referer'?}` entries, or empty when
  /// the sniff fails. Never throws except on cancellation.
  /// Picks the fallback page without blindly taking the first raw iframe URL.
  static String _preferFallbackPage(
    List<ServerEmbedCandidate> candidates,
    String workingUrl,
  ) {
    if (candidates.length == 1) return candidates.first.embedUrl;
    for (final candidate in candidates) {
      final host =
          Uri.tryParse(candidate.embedUrl)?.host.trim().toLowerCase() ?? '';
      if (host.isNotEmpty && !host.contains('abyss')) {
        return candidate.embedUrl;
      }
    }
    return workingUrl;
  }

  Future<List<Map<String, dynamic>>> _sniffVideoStreams({
    required VideoStreamSniffer sniffer,
    required String pageUrl,
    required Map<String, dynamic> readerConfig,
    required Map<String, dynamic> videoConfig,
    required Map<String, dynamic> rawConfig,
    required String cookieId,
    CancelToken? cancelToken,
  }) async {
    _throwIfCancelled(cancelToken, pageUrl);
    final rawHeaders = _resolveRequestHeaders(
      rawConfig,
      fallbackReferer: pageUrl,
      readerConfig: readerConfig,
      cookieId: cookieId,
    );
    // Never overwrite the configured `Referer` with the candidate embed URL:
    // `_resolveRequestHeaders` already falls back to [pageUrl], so an
    // explicit assignment here would clobber the chapter `workingUrl` /
    // configured Referer hotlink-protected hosts validate against.
    final headers = <String, String>{
      for (final entry in rawHeaders.entries)
        entry.key.toString(): entry.value.toString(),
    };

    final allowedHosts = <String>[];
    final configured = videoConfig['allowedHosts'];
    if (configured is List) {
      for (final host in configured) {
        final value = host.toString().trim().toLowerCase();
        if (value.isNotEmpty && !allowedHosts.contains(value)) {
          allowedHosts.add(value);
        }
      }
    }
    // Configured gate only: when `reader.video.allowedHosts` is absent the
    // page-host fallback below still feeds the native sniffer, but the
    // collected-media filter stays permissive (backward compat). The embed
    // call site passes `hostEnforcementAllowedHosts` (config-only) because
    // its `allowedHosts` merges in embed-page hosts for the sniff gate.
    final enforcementRaw = videoConfig['hostEnforcementAllowedHosts'];
    final configuredHosts = enforcementRaw is List
        ? _readAllowedHosts(enforcementRaw)
        : List<String>.from(allowedHosts);
    if (allowedHosts.isEmpty) {
      final host = Uri.tryParse(pageUrl)?.host.trim().toLowerCase() ?? '';
      if (host.isNotEmpty) allowedHosts.add(host);
    }

    final extraAdHosts = <String>[];
    final configuredAdHosts = videoConfig['extraAdHosts'];
    if (configuredAdHosts is List) {
      for (final host in configuredAdHosts) {
        final value = host.toString().trim().toLowerCase();
        if (value.isNotEmpty && !extraAdHosts.contains(value)) {
          extraAdHosts.add(value);
        }
      }
    }

    // Generic config-driven sniff query-strip rule (see
    // SniffQueryStripRule): malformed/absent config degrades to null
    // (hook disabled), mirroring the host-list parsing above.
    Map<String, dynamic>? sniffQueryStrip;
    final stripRaw = videoConfig['sniffQueryStrip'];
    if (stripRaw is Map) {
      final urlContains = stripRaw['urlContains']?.toString().trim() ?? '';
      final param = stripRaw['param']?.toString().trim() ?? '';
      final stripValues = <String>[
        if (stripRaw['stripValues'] is List)
          for (final v in stripRaw['stripValues'] as List)
            if (v.toString().trim().isNotEmpty) v.toString().trim(),
      ];
      if (urlContains.isNotEmpty &&
          param.isNotEmpty &&
          stripValues.isNotEmpty) {
        sniffQueryStrip = {
          'urlContains': urlContains,
          'param': param,
          'stripValues': stripValues,
        };
      }
    }

    // Generic config-driven sniff trigger selectors: CSS selectors the
    // native repeating trigger clicks once each (embed-button sites).
    // Malformed/absent degrades to null (generic-only); Kotlin re-caps
    // (max 8, max 120 chars each) as defense in depth.
    List<String>? sniffTriggerSelectors;
    final triggerRaw = videoConfig['sniffTriggerSelectors'];
    if (triggerRaw is List) {
      final parsed = <String>[];
      for (final raw in triggerRaw) {
        if (raw is! String) continue;
        final sel = raw.trim();
        if (sel.isEmpty || sel.length > 120 || parsed.contains(sel)) {
          continue;
        }
        parsed.add(sel);
        if (parsed.length >= 8) break;
      }
      if (parsed.isNotEmpty) sniffTriggerSelectors = parsed;
    }

    final timeoutRaw = videoConfig['sniffTimeoutMs'];
    final timeoutMs = timeoutRaw is int
        ? timeoutRaw
        : int.tryParse(timeoutRaw?.toString() ?? '') ?? 15000;

    // Item #242 Fix A: pass the owning config's bypass policy explicitly.
    // The app-layer sniffer closure applies UA precedence only when
    // true; non-bypass sources keep their config headers untouched.
    final networkMap = rawConfig['network'];
    final cfMap = networkMap is Map ? networkMap['cloudflare'] : null;
    final requiresBypass =
        (networkMap is Map && networkMap['requiresBypass'] == true) ||
        (cfMap is Map && cfMap['bypassEnabled'] == true);

    try {
      final sniffed = await sniffer(
        url: pageUrl,
        headers: headers,
        timeoutMs: timeoutMs,
        allowedHosts: allowedHosts,
        extraAdHosts: extraAdHosts.isEmpty ? null : extraAdHosts,
        enforceAllowedHosts: configuredHosts.isEmpty ? null : configuredHosts,
        sniffQueryStrip: sniffQueryStrip,
        sniffTriggerSelectors: sniffTriggerSelectors,
        requiresBypass: requiresBypass,
      );
      _throwIfCancelled(cancelToken, pageUrl);
      // Defense in depth (native gate is primary): never collect sniffed
      // media whose parsed host is outside the configured allow-list, so
      // eporner/xhamster-style fallbacks cannot pick up ad/foreign media.
      return [
        for (final entry in sniffed)
          if (EmbedHostExtractor.isSniffedMediaHostAllowed(
            entry['url']?.toString() ?? '',
            configuredHosts,
          ))
            entry,
      ];
    } catch (e) {
      if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
      _logger.w('$_sourceId webviewSniff failed for $pageUrl: $e');
      return const [];
    }
  }

  List<String> _readAllowedHosts(Object? raw) {
    if (raw is! List) return const [];
    return [
      for (final item in raw)
        if (item.toString().trim().isNotEmpty)
          item.toString().trim().toLowerCase(),
    ];
  }

  VideoStreamKind _inferStreamKind(String url, String? mimeHint) {
    final mime = mimeHint?.toLowerCase() ?? '';
    if (mime.contains('mpegurl')) return VideoStreamKind.hls;
    if (mime.contains('dash')) return VideoStreamKind.dash;
    if (mime.startsWith('video/')) return VideoStreamKind.progressive;
    return VideoStreamSource.inferKindFromUrl(url);
  }
}
