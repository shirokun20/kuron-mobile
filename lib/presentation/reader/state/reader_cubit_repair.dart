part of 'reader_cubit.dart';

extension ReaderRepair on ReaderCubit {
  Future<ReaderImageRepairResult> repairBrokenImage(int pageNumber) async {
    final currentContent = state.content;
    if (currentContent == null) {
      return (success: false, reason: 'content_unavailable', statusCode: null);
    }

    final sourceId = currentContent.sourceId.trim();
    if (sourceId.isEmpty) {
      return (success: false, reason: 'provider_unavailable', statusCode: null);
    }

    if (!networkCubit.isConnected) {
      return (success: false, reason: 'no_connection', statusCode: null);
    }

    final source = contentSourceRegistry.getSource(sourceId);
    if (source == null) {
      return (success: false, reason: 'provider_unavailable', statusCode: null);
    }

    if (pageNumber <= 0 || pageNumber > currentContent.imageUrls.length) {
      return (success: false, reason: 'page_unavailable', statusCode: null);
    }

    final currentImagePath = await _resolveCurrentImagePathForRepair(
      content: currentContent,
      pageNumber: pageNumber,
    );
    if (currentImagePath == null) {
      return (success: false, reason: 'page_unavailable', statusCode: null);
    }

    return _repairBrokenImageInternal(
      currentContent: currentContent,
      sourceId: sourceId,
      pageNumber: pageNumber,
      currentImagePath: currentImagePath,
    );
  }

  Future<ReaderImageRepairResult> _repairBrokenImageInternal({
    required Content currentContent,
    required String sourceId,
    required int pageNumber,
    required String currentImagePath,
    _ReaderRepairTarget? overrideTarget,
  }) async {
    try {
      final repairTarget =
          overrideTarget ??
          await _resolveRepairTarget(
            content: currentContent,
            sourceId: sourceId,
            pageNumber: pageNumber,
          );
      if (repairTarget == null) {
        return (success: false, reason: 'remote_unavailable', statusCode: null);
      }

      final headers = _buildRepairHeaders(
        sourceId: sourceId,
        imageUrl: repairTarget.requestUrl,
        readerPageUrl: repairTarget.readerPageUrl,
      );

      final response = await httpClient.get<List<int>>(
        repairTarget.requestUrl,
        options: Options(
          responseType: ResponseType.bytes,
          headers: headers,
          followRedirects: true,
          validateStatus: (_) => true,
        ),
      );

      final statusCode = response.statusCode;
      if (statusCode != 200) {
        _logger.w(
          'Reader repair rejected for page $pageNumber: '
          'status=$statusCode url=${repairTarget.requestUrl}',
        );
        return (success: false, reason: 'http_status', statusCode: statusCode);
      }

      final bytes = response.data;
      if (bytes == null || bytes.isEmpty) {
        return (
          success: false,
          reason: 'invalid_image',
          statusCode: statusCode,
        );
      }

      final extension = inferImageExtension(
        bytes: bytes,
        contentType: response.headers.value(Headers.contentTypeHeader),
        sourceUrl: repairTarget.requestUrl,
      );
      if (extension == null || extension.isEmpty) {
        _logger.w(
          'Reader repair rejected non-image payload for page $pageNumber '
          'from ${repairTarget.requestUrl}',
        );
        return (
          success: false,
          reason: 'invalid_image',
          statusCode: statusCode,
        );
      }

      final repairedImagePath = buildReplacementImagePath(
        currentImagePath: currentImagePath,
        extension: extension,
      );

      await _persistRepairedImage(
        currentImagePath: currentImagePath,
        repairedImagePath: repairedImagePath,
        bytes: bytes,
      );

      final updatedImageUrls = List<String>.from(currentContent.imageUrls);
      updatedImageUrls[pageNumber - 1] = repairedImagePath;

      final updatedContent = currentContent.copyWith(
        coverUrl:
            pageNumber == 1 && isLocalReaderImagePath(currentContent.coverUrl)
            ? repairedImagePath
            : currentContent.coverUrl,
        imageUrls: updatedImageUrls,
      );

      // Remove failed_pages from metadata so placeholder isn't re-injected
      await offlineContentManager.removeFailedPageFromMetadata(
        currentContent.id,
        pageNumber,
      );

      _emit(
        _withStatus(ReaderStatus.loaded)
            .copyWithContent(content: updatedContent),
      );

      _logger.i(
        'Reader repair succeeded for ${currentContent.id} '
        'page=$pageNumber -> $repairedImagePath',
      );
      return (success: true, reason: 'success', statusCode: statusCode);
    } catch (e, stackTrace) {
      _logger.e(
        'Reader repair failed for ${currentContent.id} page $pageNumber',
        error: e,
        stackTrace: stackTrace,
      );
      return (success: false, reason: 'failed', statusCode: null);
    }
  }

  Future<ReaderManualRepairContext?> prepareManualRepairContext(
    int pageNumber,
  ) async {
    final currentContent = state.content;
    if (currentContent == null) {
      return null;
    }

    final sourceId = currentContent.sourceId.trim();
    if (sourceId.isEmpty ||
        !supportsSourcePageManualRepair(
          remoteConfigService.getRawConfig(sourceId),
        )) {
      return null;
    }

    if (pageNumber <= 0 || pageNumber > currentContent.imageUrls.length) {
      return null;
    }

    try {
      final repairTarget = await _resolveRepairTarget(
        content: currentContent,
        sourceId: sourceId,
        pageNumber: pageNumber,
      );
      if (repairTarget == null) {
        return null;
      }

      final sourcePageUrl = repairTarget.readerPageUrl;
      if (sourcePageUrl == null || sourcePageUrl.trim().isEmpty) {
        return null;
      }

      return (
        sourceId: sourceId,
        sourcePageUrl: sourcePageUrl,
        initialCookie: await _buildCookieHeaderForUrl(sourceId, sourcePageUrl),
      );
    } catch (e) {
      _logger.w(
        'Failed to prepare manual repair context for '
        '${currentContent.id} page $pageNumber: $e',
      );
      return null;
    }
  }

  Future<ReaderImageRepairResult> retryRepairAfterManualSession({
    required int pageNumber,
    required String sourcePageUrl,
    String? sessionUrl,
    String? resolvedImageUrl,
    List<String> rawCookies = const <String>[],
    String? userAgent,
  }) async {
    final effectiveSessionUrl = sessionUrl?.trim().isNotEmpty == true
        ? sessionUrl!.trim()
        : sourcePageUrl;

    try {
      final currentSourceId = state.content?.sourceId.trim();
      if (rawCookies.isNotEmpty &&
          currentSourceId != null &&
          currentSourceId.isNotEmpty) {
        await _saveRawSourceCookies(
          currentSourceId,
          rawCookies,
          effectiveSessionUrl,
        );
      }

      final normalizedUserAgent = userAgent?.trim();
      if (normalizedUserAgent != null && normalizedUserAgent.isNotEmpty) {
        httpClient.options.headers['User-Agent'] = normalizedUserAgent;
      }
    } catch (e) {
      _logger.w(
        'Failed to refresh manual repair session for page $pageNumber: $e',
      );
    }

    final directImageUrl = resolvedImageUrl?.trim();
    if (directImageUrl != null && directImageUrl.isNotEmpty) {
      final currentContent = state.content;
      if (currentContent == null) {
        return (
          success: false,
          reason: 'content_unavailable',
          statusCode: null,
        );
      }

      final sourceId = currentContent.sourceId.trim();
      if (sourceId.isEmpty) {
        return (
          success: false,
          reason: 'provider_unavailable',
          statusCode: null,
        );
      }

      if (!networkCubit.isConnected) {
        return (success: false, reason: 'no_connection', statusCode: null);
      }

      if (contentSourceRegistry.getSource(sourceId) == null) {
        return (
          success: false,
          reason: 'provider_unavailable',
          statusCode: null,
        );
      }

      if (pageNumber <= 0 || pageNumber > currentContent.imageUrls.length) {
        return (success: false, reason: 'page_unavailable', statusCode: null);
      }

      final currentImagePath = await _resolveCurrentImagePathForRepair(
        content: currentContent,
        pageNumber: pageNumber,
      );
      if (currentImagePath == null) {
        return (success: false, reason: 'page_unavailable', statusCode: null);
      }

      return _repairBrokenImageInternal(
        currentContent: currentContent,
        sourceId: sourceId,
        pageNumber: pageNumber,
        currentImagePath: currentImagePath,
        overrideTarget: _ReaderRepairTarget(
          requestUrl: directImageUrl,
          readerPageUrl: _resolveManualRepairReferer(
            sourcePageUrl: sourcePageUrl,
            sessionUrl: effectiveSessionUrl,
          ),
        ),
      );
    }

    return repairBrokenImage(pageNumber);
  }

  Future<_ReaderRepairTarget?> _resolveRepairTarget({
    required Content content,
    required String sourceId,
    required int pageNumber,
  }) async {
    final metadata = _metadataForPage(pageNumber);
    if (metadata != null) {
      final resolved = await _normalizeRepairTarget(
        sourceId: sourceId,
        candidateUrl: metadata.imageUrl,
      );
      if (resolved != null) {
        return resolved;
      }
    }

    final currentPageUrl = _extractRepairCandidateUrl(
      content.imageUrls[pageNumber - 1],
    );
    if (currentPageUrl != null && !isLocalReaderImagePath(currentPageUrl)) {
      final resolved = await _normalizeRepairTarget(
        sourceId: sourceId,
        candidateUrl: currentPageUrl,
      );
      if (resolved != null) {
        return resolved;
      }
    }

    final fetchTargetId = state.currentChapter?.id ?? content.id;
    final chapterTarget = await _resolveRepairTargetFromChapterImages(
      chapterId: fetchTargetId,
      sourceId: sourceId,
      pageNumber: pageNumber,
    );
    if (chapterTarget != null) {
      return chapterTarget;
    }

    try {
      final detail = await getContentDetailUseCase(
        GetContentDetailParams.fromString(content.id, sourceId: sourceId),
      );
      if (pageNumber <= detail.imageUrls.length) {
        return await _normalizeRepairTarget(
          sourceId: sourceId,
          candidateUrl: detail.imageUrls[pageNumber - 1],
        );
      }
    } catch (e) {
      _logger.w(
        'Reader repair detail fallback failed for ${content.id} '
        'page $pageNumber: $e',
      );
    }

    return null;
  }

  String? _extractRepairCandidateUrl(String rawUrl) {
    if (!OfflineContentManager.isFailedPagePlaceholder(rawUrl)) {
      return rawUrl;
    }

    final originalUrl = OfflineContentManager.extractOriginalUrlFromPlaceholder(
      rawUrl,
    );
    if (originalUrl == null || originalUrl.trim().isEmpty) {
      return null;
    }

    return originalUrl.trim();
  }

  Future<String?> _resolveCurrentImagePathForRepair({
    required Content content,
    required int pageNumber,
  }) async {
    final rawUrl = content.imageUrls[pageNumber - 1];
    if (!OfflineContentManager.isFailedPagePlaceholder(rawUrl)) {
      final currentImagePath = normalizeLocalReaderImagePath(rawUrl);
      if (!isLocalReaderImagePath(currentImagePath)) {
        return null;
      }
      return currentImagePath;
    }

    for (final candidateUrl in content.imageUrls) {
      final normalizedCandidate = normalizeLocalReaderImagePath(candidateUrl);
      if (isLocalReaderImagePath(normalizedCandidate)) {
        final siblingDirectory = path.dirname(normalizedCandidate);
        return path.join(
          siblingDirectory,
          'page_${pageNumber.toString().padLeft(3, '0')}.jpg',
        );
      }
    }

    final contentPath = await offlineContentManager.getOfflineContentPath(
      content.id,
    );
    if (contentPath == null || contentPath.trim().isEmpty) {
      return null;
    }

    final imagesDir = path.join(contentPath, 'images');
    final targetDirectory = await Directory(imagesDir).exists()
        ? imagesDir
        : contentPath;

    return path.join(
      targetDirectory,
      'page_${pageNumber.toString().padLeft(3, '0')}.jpg',
    );
  }

  Future<_ReaderRepairTarget?> _resolveRepairTargetFromChapterImages({
    required String chapterId,
    required String sourceId,
    required int pageNumber,
  }) async {
    try {
      if (sourceId.toLowerCase() == 'ehentai') {
        return await _resolveEhentaiRepairTarget(
          chapterId: chapterId,
          sourceId: sourceId,
          pageNumber: pageNumber,
        );
      }

      final chapterData = await getChapterImagesUseCase(
        GetChapterImagesParams.fromString(chapterId, sourceId: sourceId),
      );
      if (pageNumber <= 0 || pageNumber > chapterData.images.length) {
        return null;
      }

      return await _normalizeRepairTarget(
        sourceId: sourceId,
        candidateUrl: chapterData.images[pageNumber - 1],
      );
    } catch (e) {
      _logger.w(
        'Reader repair chapter-image lookup failed for $chapterId '
        'page $pageNumber: $e',
      );
      return null;
    }
  }

  Future<_ReaderRepairTarget?> _resolveEhentaiRepairTarget({
    required String chapterId,
    required String sourceId,
    required int pageNumber,
  }) async {
    String? nextChapterId = chapterId;
    final seenUrls = <String>{};
    var mergedIndex = 0;
    var chunkCount = 0;

    while (nextChapterId != null &&
        nextChapterId.isNotEmpty &&
        chunkCount < ReaderCubit._maxEhentaiRepairChunks) {
      final chunkData = await getChapterImagesUseCase(
        GetChapterImagesParams.fromString(nextChapterId, sourceId: sourceId),
      );
      chunkCount++;

      for (final candidateUrl in chunkData.images) {
        if (!seenUrls.add(candidateUrl)) {
          continue;
        }

        mergedIndex++;
        if (mergedIndex == pageNumber) {
          return _normalizeRepairTarget(
            sourceId: sourceId,
            candidateUrl: candidateUrl,
          );
        }
      }

      final candidateNextId = chunkData.nextChapterId;
      if (candidateNextId == null ||
          candidateNextId.isEmpty ||
          candidateNextId == nextChapterId ||
          !_isEhentaiVirtualChapterId(candidateNextId)) {
        break;
      }
      nextChapterId = candidateNextId;
    }

    if (chunkCount >= ReaderCubit._maxEhentaiRepairChunks) {
      _logger.w(
        'Reader repair EHentai chunk lookup hit safety limit '
        'for $chapterId page $pageNumber',
      );
    }

    return null;
  }

  Future<_ReaderRepairTarget?> _normalizeRepairTarget({
    required String sourceId,
    required String candidateUrl,
  }) async {
    final trimmed = candidateUrl.trim();
    if (trimmed.isEmpty || isLocalReaderImagePath(trimmed)) {
      return null;
    }

    final rawConfig = remoteConfigService.getRawConfig(sourceId);
    if (!supportsSourcePageManualRepair(rawConfig)) {
      return _ReaderRepairTarget(requestUrl: trimmed);
    }

    if (!_shouldResolveSourceReaderPage(
      sourceId: sourceId,
      url: trimmed,
      rawConfig: rawConfig,
    )) {
      return _ReaderRepairTarget(requestUrl: trimmed);
    }

    final resolvedImageUrl = await _resolveSourceReaderImageUrl(
      sourceId: sourceId,
      readerPageUrl: trimmed,
      rawConfig: rawConfig,
    );
    if (resolvedImageUrl == null || resolvedImageUrl.isEmpty) {
      return null;
    }

    return _ReaderRepairTarget(
      requestUrl: resolvedImageUrl,
      readerPageUrl: trimmed,
    );
  }

  Map<String, String> _buildRepairHeaders({
    required String sourceId,
    required String imageUrl,
    String? readerPageUrl,
  }) {
    final headers = <String, String>{};
    final source = contentSourceRegistry.getSource(sourceId);
    if (source != null) {
      headers.addAll(source.getImageDownloadHeaders(imageUrl: imageUrl));
    }
    if (readerPageUrl != null && readerPageUrl.isNotEmpty) {
      headers['Referer'] = readerPageUrl;
    }
    return headers;
  }

  bool _shouldResolveSourceReaderPage({
    required String sourceId,
    required String url,
    Map<String, dynamic>? rawConfig,
  }) {
    if (!supportsSourcePageManualRepair(rawConfig)) {
      return false;
    }

    final lowered = url.toLowerCase();
    if (lowered.startsWith('/')) {
      return !looksLikeDirectImagePath(lowered);
    }

    if (lowered.startsWith('/s/') || lowered.startsWith('/fullimg/')) {
      return true;
    }

    final uri = Uri.tryParse(url);
    if (uri == null) {
      return false;
    }

    final host = uri.host.toLowerCase();
    if (!_isSourceRepairHost(
      sourceId: sourceId,
      host: host,
      rawConfig: rawConfig,
    )) {
      return false;
    }

    final loweredPath = uri.path.toLowerCase();
    if (loweredPath.contains('/s/') || loweredPath.contains('/fullimg/')) {
      return true;
    }

    return !looksLikeDirectImagePath(loweredPath);
  }

  Future<String?> _resolveSourceReaderImageUrl({
    required String sourceId,
    required String readerPageUrl,
    Map<String, dynamic>? rawConfig,
  }) async {
    try {
      final headers = _buildRepairHeaders(
        sourceId: sourceId,
        imageUrl: readerPageUrl,
        readerPageUrl: readerPageUrl,
      );

      final response = await httpClient.get<dynamic>(
        readerPageUrl,
        options: Options(
          responseType: ResponseType.plain,
          headers: headers,
          followRedirects: true,
          validateStatus: (status) => (status ?? 0) < 400,
        ),
      );

      final html = response.data?.toString() ?? '';
      if (html.isEmpty) {
        return null;
      }

      return extractSourceImageUrlFromHtml(
        html,
        readerPageUrl,
        rawConfig: rawConfig ?? remoteConfigService.getRawConfig(sourceId),
      );
    } catch (e) {
      _logger.w(
        'Reader repair source-page resolve failed for '
        '$sourceId $readerPageUrl: $e',
      );
      return null;
    }
  }

  Future<void> _persistRepairedImage({
    required String currentImagePath,
    required String repairedImagePath,
    required List<int> bytes,
  }) async {
    final repairedFile = File(repairedImagePath);
    final repairDirectory = repairedFile.parent;
    if (!await repairDirectory.exists()) {
      await repairDirectory.create(recursive: true);
    }

    final tempFile = File('$repairedImagePath.repairing');
    if (await tempFile.exists()) {
      await tempFile.delete();
    }

    await tempFile.writeAsBytes(bytes, flush: true);
    await _deleteRepairConflicts(
      currentImagePath: currentImagePath,
      repairedImagePath: repairedImagePath,
    );

    if (await repairedFile.exists()) {
      await repairedFile.delete();
    }

    await tempFile.rename(repairedImagePath);
  }

  Future<String?> _buildCookieHeaderForUrl(String sourceId, String url) async {
    if (sourceId.toLowerCase() != 'ehentai') {
      return null;
    }

    try {
      final cookies = await ehentaiCookieJar.loadForRequest(Uri.parse(url));
      if (cookies.isEmpty) {
        return null;
      }

      return cookies
          .map((cookie) => '${cookie.name}=${cookie.value}')
          .join('; ');
    } catch (e) {
      _logger.w('Failed to build cookie header for $url: $e');
      return null;
    }
  }

  Future<void> _saveRawSourceCookies(
    String sourceId,
    List<String> rawCookies,
    String url,
  ) async {
    if (sourceId.toLowerCase() != 'ehentai') {
      return;
    }

    if (rawCookies.isEmpty) {
      return;
    }

    final uri = Uri.parse(url);
    final cookiesToSave = <Cookie>[];

    for (final rawCookie in rawCookies) {
      final separatorIndex = rawCookie.indexOf('=');
      if (separatorIndex <= 0) {
        continue;
      }

      final name = rawCookie.substring(0, separatorIndex).trim();
      final value = rawCookie.substring(separatorIndex + 1).trim();
      if (name.isEmpty) {
        continue;
      }

      cookiesToSave.add(
        Cookie(name, value)
          ..domain = uri.host
          ..path = '/',
      );
    }

    if (cookiesToSave.isEmpty) {
      return;
    }

    await ehentaiCookieJar.saveFromResponse(uri, cookiesToSave);
    _logger.d(
      'Saved ${cookiesToSave.length} manual repair cookies for ${uri.host}',
    );
  }

  String _resolveManualRepairReferer({
    required String sourcePageUrl,
    required String sessionUrl,
  }) {
    final normalizedSessionUrl = sessionUrl.trim();
    if (normalizedSessionUrl.isEmpty) {
      return sourcePageUrl;
    }

    final currentSourceId = state.content?.sourceId.trim();
    if ((currentSourceId != null &&
            currentSourceId.isNotEmpty &&
            _shouldResolveSourceReaderPage(
              sourceId: currentSourceId,
              url: normalizedSessionUrl,
              rawConfig: remoteConfigService.getRawConfig(currentSourceId),
            )) ||
        !looksLikeDirectImagePath(normalizedSessionUrl)) {
      return normalizedSessionUrl;
    }

    return sourcePageUrl;
  }

  bool _isSourceRepairHost({
    required String sourceId,
    required String host,
    Map<String, dynamic>? rawConfig,
  }) {
    final normalizedHost = host.trim().toLowerCase();
    if (normalizedHost.isEmpty) {
      return false;
    }

    final config = rawConfig ?? remoteConfigService.getRawConfig(sourceId);
    final networkConfig = _asDynamicMap(config?['network']);
    final uiConfig = _asDynamicMap(config?['ui']);
    final allowedHosts = <String>{
      ..._extractRepairHostsFromValue(config?['baseUrl']),
      ..._extractRepairHostsFromValue(networkConfig['exBaseUrl']),
      ..._extractRepairHostsFromValue(uiConfig['openInBrowserUrl']),
    };

    if (allowedHosts.isEmpty) {
      return true;
    }

    for (final allowedHost in allowedHosts) {
      if (normalizedHost == allowedHost ||
          normalizedHost.endsWith('.$allowedHost')) {
        return true;
      }
    }

    return false;
  }

  Set<String> _extractRepairHostsFromValue(dynamic value) {
    if (value == null) {
      return const <String>{};
    }

    final candidates = <String>{};
    if (value is String && value.trim().isNotEmpty) {
      candidates.add(value.trim());
    } else if (value is Iterable) {
      for (final entry in value) {
        final stringValue = entry?.toString().trim();
        if (stringValue != null && stringValue.isNotEmpty) {
          candidates.add(stringValue);
        }
      }
    }

    final hosts = <String>{};
    for (final candidate in candidates) {
      final normalizedCandidate = candidate.contains('://')
          ? candidate
          : 'https://$candidate';
      final uri = Uri.tryParse(normalizedCandidate);
      if (uri != null && uri.host.isNotEmpty) {
        hosts.add(uri.host.toLowerCase());
      }
    }
    return hosts;
  }

  Map<String, dynamic> _asDynamicMap(dynamic value) {
    if (value is Map<String, dynamic>) {
      return value;
    }
    if (value is Map) {
      return value.map((key, entry) => MapEntry(key.toString(), entry));
    }
    return <String, dynamic>{};
  }

  Future<void> _deleteRepairConflicts({
    required String currentImagePath,
    required String repairedImagePath,
  }) async {
    final directory = Directory(path.dirname(currentImagePath));
    if (!await directory.exists()) {
      return;
    }

    final targetBasename = path.basenameWithoutExtension(currentImagePath);
    await for (final entity in directory.list()) {
      if (entity is! File) {
        continue;
      }

      if (entity.path == '$repairedImagePath.repairing') {
        continue;
      }

      final extension = path.extension(entity.path).toLowerCase();
      if (!kReaderRepairSupportedImageExtensions.contains(extension)) {
        continue;
      }

      if (path.basenameWithoutExtension(entity.path) != targetBasename) {
        continue;
      }

      try {
        await entity.delete();
      } catch (e) {
        _logger.w('Failed to delete stale repaired image ${entity.path}: $e');
      }
    }
  }

  ImageMetadata? _metadataForPage(int pageNumber) {
    final metadataList = state.imageMetadata;
    if (metadataList == null) {
      return null;
    }

    for (final metadata in metadataList) {
      if (metadata.pageNumber == pageNumber) {
        return metadata;
      }
    }

    return null;
  }

  void _logImageUrlMapping(Content content) {
    if (content.imageUrls.isEmpty) {
      _logger.w('⚠️ No image URLs found for content: ${content.id}');
      return;
    }

    _logger.i(
      '🖼️ Image URL Mapping for ${content.id} (${content.imageUrls.length} pages):',
    );

    for (int i = 0; i < content.imageUrls.length && i < 10; i++) {
      final pageNumber = i + 1;
      final url = content.imageUrls[i];

      // Extract page number from URL if possible
      final urlPageNumber = _extractPageNumberFromUrl(url);

      final isMatch = urlPageNumber == pageNumber;
      final status = isMatch ? '✅' : '❌';

      _logger.i('  Page $pageNumber: $status URL contains page $urlPageNumber');
      _logger.d('    URL: $url');

      // Additional validation for first few pages
      if (i < 3) {
        _validateImageUrl(url, pageNumber, content.id);
      }
    }

    if (content.imageUrls.length > 10) {
      _logger.i('  ... and ${content.imageUrls.length - 10} more pages');
    }

    // Check for duplicate URLs in first few pages
    _checkForDuplicateUrls(content);
  }

  void _validateImageUrl(String url, int expectedPage, String contentId) {
    try {
      // Check if URL is accessible (basic validation)
      // Allow local file paths (start with /)
      if (url.startsWith('/')) {
        _logger.d(
          '✅ Local file path validation passed for page $expectedPage: $url',
        );
        return;
      }

      final uri = Uri.parse(url);
      if (!uri.hasScheme || !uri.hasAuthority) {
        _logger.w('⚠️ Invalid URL format for page $expectedPage: $url');
        return;
      }

      // Extract gallery ID from URL
      final galleryMatch = RegExp(r'/galleries/(\d+)/').firstMatch(url);
      if (galleryMatch != null) {
        final galleryId = galleryMatch.group(1);
        if (galleryId != contentId) {
          _logger.w(
            '⚠️ URL gallery ID mismatch! Expected $contentId, got $galleryId in URL: $url',
          );
        }
      }

      _logger.d('✅ URL validation passed for page $expectedPage: $url');
    } catch (e) {
      _logger.w('⚠️ URL validation failed for page $expectedPage: $e');
    }
  }

  void _checkForDuplicateUrls(Content content) {
    final urlSet = <String>{};
    final duplicates = <String>[];

    for (final url in content.imageUrls) {
      if (!urlSet.add(url)) {
        duplicates.add(url);
      }
    }

    if (duplicates.isNotEmpty) {
      _logger.e('🚨 DUPLICATE URLs FOUND in content ${content.id}:');
      for (final duplicate in duplicates) {
        final indices = <int>[];
        for (int i = 0; i < content.imageUrls.length; i++) {
          if (content.imageUrls[i] == duplicate) {
            indices.add(i + 1); // Convert to 1-based page numbers
          }
        }
        _logger.e('  URL: $duplicate appears on pages: ${indices.join(", ")}');
      }
    } else {
      _logger.i('✅ No duplicate URLs found in content ${content.id}');
    }
  }

  int? _extractPageNumberFromUrl(String url) {
    // Try to extract page number from patterns like:
    // https://i.nhentai.net/galleries/123456/1.jpg -> 1
    // https://i.nhentai.net/galleries/123456/86.jpg -> 86
    final match = RegExp(r'/galleries/\d+/(\d+)\.[^/]+$').firstMatch(url);
    if (match != null) {
      return int.tryParse(match.group(1)!);
    }

    // Try other patterns if needed
    final match2 = RegExp(r'/(\d+)\.[^/]*$').firstMatch(url);
    if (match2 != null) {
      return int.tryParse(match2.group(1)!);
    }

    return null;
  }
}

class _ReaderRepairTarget {
  const _ReaderRepairTarget({required this.requestUrl, this.readerPageUrl});

  final String requestUrl;
  final String? readerPageUrl;
}
