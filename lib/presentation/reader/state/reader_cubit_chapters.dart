part of 'reader_cubit.dart';

extension ReaderChapters on ReaderCubit {
  void nextPage() {
    if (!isClosed && state.content != null) {
      final currentPage = state.currentPage ?? 1;
      final pageCount = state.content!.pageCount;

      // Allow +1 for navigation page if exists
      final hasNavigationPage =
          !(state.isOfflineMode ?? false) &&
          state.content!.imageUrls.isNotEmpty;

      final maxPage = hasNavigationPage ? pageCount + 1 : pageCount;

      if (currentPage < maxPage) {
        final newPage = _clampToPages(currentPage + 1, maxPage);

        _logger.d(
          'Next page: $currentPage -> $newPage (total: $pageCount, max with nav: $maxPage)',
        );

        _lastTrackedPage = newPage;
        _emit(state.copyWithPage(newPage));
        _saveReaderPosition();
        _saveToHistory();
      } else {
        _logger.d('Already at last page ($currentPage), cannot go further');
      }
    }
  }

  void previousPage() {
    if (!state.isFirstPage && !isClosed && state.content != null) {
      final currentPage = state.currentPage ?? 1;
      final newPage = _clampToPages(currentPage - 1, state.content!.pageCount);

      _logger.d(
        'Previous page: $currentPage -> $newPage (total: ${state.content!.pageCount})',
      );

      _lastTrackedPage = newPage;
      _emit(state.copyWithPage(newPage));
      _saveReaderPosition();
      _saveToHistory();
    }
  }

  Future<void> loadNextChapter() async {
    await _saveToHistory();

    var nextChapterId = _resolveNextChapterId();
    // If boundary hit, try fetching the next page.
    if (nextChapterId == null) {
      final poolSize = _allChapters?.length ?? 0;
      if (poolSize > 0) {
        // Pool expanded by bottom sheet — no more pages to fetch.
        if (poolSize > _configuredPageLimit) {
          _logger.d('No next chapter (pool already expanded)');
          return;
        }
        final nextPage = poolSize ~/ _configuredPageLimit + 1;
        await _fetchAndMergePage(nextPage);
        nextChapterId = _resolveNextChapterId();
      }
    }

    if (nextChapterId == null) {
      _logger.d('No next chapter available');
      return;
    }

    if (_isEhentaiPartId(nextChapterId)) {
      await loadChapter(nextChapterId);
      return;
    }

    if (_isEhentaiChunkId(nextChapterId)) {
      await _appendEhentaiChunk(nextChapterId);
      return;
    }

    await loadChapter(nextChapterId);
  }

  Future<void> loadPreviousChapter() async {
    await _saveToHistory();

    var previousChapterId = _resolvePreviousChapterId();
    // If boundary hit, try fetching the previous page.
    if (previousChapterId == null) {
      final poolSize = _allChapters?.length ?? 0;
      if (poolSize > 0) {
        // Pool expanded by bottom sheet — no more pages to fetch.
        if (poolSize > _configuredPageLimit) {
          _logger.d('No previous chapter (pool already expanded)');
          return;
        }
        await _fetchAndMergePage(1);
        previousChapterId = _resolvePreviousChapterId();
      }
    }

    if (previousChapterId == null) {
      _logger.d('No previous chapter available');
      return;
    }

    if (_isEhentaiPartId(previousChapterId)) {
      await loadChapter(previousChapterId);
      return;
    }

    if (_isEhentaiChunkId(previousChapterId)) {
      _logger.d('Previous EHentai chunk navigation is not enabled');
      return;
    }

    await loadChapter(previousChapterId);
  }

  bool _isEhentaiPartId(String id) =>
      id.startsWith(ReaderCubit._ehentaiPartPrefix);

  bool _isEhentaiChunkId(String id) =>
      id.startsWith(ReaderCubit._ehentaiChunkPrefix);

  bool _isEhentaiVirtualChapterId(String id) {
    return _isEhentaiPartId(id) || _isEhentaiChunkId(id);
  }

  Future<void> _appendEhentaiChunk(String chunkId) async {
    if (state.content == null) {
      return;
    }

    final sourceId = _parentContent?.sourceId ?? state.content!.sourceId;
    final beforeCount = state.content!.imageUrls.length;

    try {
      final chunkData = await getChapterImagesUseCase(
        GetChapterImagesParams.fromString(chunkId, sourceId: sourceId),
      );

      if (chunkData.images.isEmpty) {
        _logger.w('EHentai chunk returned no images: $chunkId');
        return;
      }

      final merged = <String>[];
      final seen = <String>{};
      for (final url in state.content!.imageUrls) {
        if (seen.add(url)) merged.add(url);
      }
      for (final url in chunkData.images) {
        if (seen.add(url)) merged.add(url);
      }

      final newContent = state.content!.copyWith(
        imageUrls: merged,
        pageCount: merged.length,
      );

      var targetPage = state.currentPage ?? 1;
      if (targetPage >= beforeCount) {
        targetPage = (beforeCount + 1).clamp(1, merged.length);
      }

      _lastTrackedPage = targetPage;

      _emit(
        _withStatus(ReaderStatus.loaded)
            .copyWithContent(content: newContent, chapterData: chunkData)
            .copyWithPage(targetPage),
      );

      _logger.i(
        'Appended EHentai chunk: +${chunkData.images.length} images (total ${merged.length})',
      );

      await _saveReaderPosition();
      await _saveToHistory();
    } catch (e) {
      _logger.e('Failed to append EHentai chunk $chunkId: $e');
    }
  }

  bool get hasNextChapter => _resolveNextChapterId() != null;

  bool get hasPreviousChapter => _resolvePreviousChapterId() != null;

  Future<void> loadMoreChapters() async {
    if (_allChapters == null || _allChapters!.isEmpty) return;
    final nextPage = _allChapters!.length ~/ _configuredPageLimit + 1;
    await _fetchAndMergePage(nextPage);
  }

  int get _configuredPageLimit {
    final sourceId = _parentContent?.sourceId ?? state.content?.sourceId;
    if (sourceId == null) return 100;
    final rawCfg = remoteConfigService.getRawConfig(sourceId);
    final chapterCfg =
        rawCfg?['api']?['detail']?['chapters'] as Map? ??
        rawCfg?['api']?['chapters'] as Map?;
    final endpoint = chapterCfg?['endpoint']?.toString() ?? '';
    final match = RegExp(r'limit=(\d+)').firstMatch(endpoint);
    return match != null ? int.parse(match.group(1)!) : 100;
  }

  Future<int> _fetchAndMergePage(int page) async {
    final sourceId = _parentContent?.sourceId ?? state.content?.sourceId;
    final currentChapter = state.currentChapter;
    if (sourceId == null || currentChapter == null) return 0;

    final source = contentSourceRegistry.getSource(sourceId);
    if (source == null) return 0;

    final limit = _configuredPageLimit;

    try {
      final incoming = await source.getChapters(
        _parentContent?.id ?? state.content?.id ?? '',
        language: currentChapter.language,
        scanGroup: currentChapter.scanGroup,
        page: page,
        limit: limit,
      );
      if (incoming.isEmpty) return 0;

      final existing = _allChapters ?? [];
      final seenIds = existing.map((c) => c.id).toSet();
      final merged = <Chapter>[...existing];
      for (final chapter in incoming) {
        if (seenIds.add(chapter.id)) merged.add(chapter);
      }

      // Sort ascending by chapter number
      merged.sort((a, b) {
        final aNum =
            ChapterOrderUtils.parseChapterNumber(a.title) ?? double.infinity;
        final bNum =
            ChapterOrderUtils.parseChapterNumber(b.title) ?? double.infinity;
        final cmp = aNum.compareTo(bNum);
        return cmp != 0 ? cmp : a.id.compareTo(b.id);
      });

      _allChapters = merged;
      return incoming.length;
    } catch (_) {
      return 0;
    }
  }

  Future<void> _ensureChapterInPool(String chapterId) async {
    if (_allChapters == null) return;
    final exists = _allChapters!.any((c) => c.id == chapterId);
    if (exists || _allChapters!.isEmpty) return;

    // Pool already expanded by bottom-sheet load more — chapter genuinely missing.
    if (_allChapters!.length > _configuredPageLimit) return;

    // Try a reasonable range of pages forward
    for (int page = 1; page <= 5; page++) {
      final added = await _fetchAndMergePage(page);
      if (_allChapters!.any((c) => c.id == chapterId)) return;
      if (added == 0) break; // no more pages
    }
  }

  String? _resolveNextChapterId() {
    final preferredLanguage = _currentChapterLanguageKey();
    if (preferredLanguage != null) {
      return _resolveAdjacentChapterId(
        step: 1,
        preferredLanguage: preferredLanguage,
      );
    }

    // Prefer pool lookup so IDs match _allChapters format.
    // Fallback to chapterData only when pool gives nothing.
    final poolId = _resolveAdjacentChapterId(step: 1);
    if (poolId != null) return poolId;

    final directNextId = state.chapterData?.nextChapterId;
    if (directNextId != null && directNextId.isNotEmpty) {
      return directNextId;
    }

    return null;
  }

  String? _resolvePreviousChapterId() {
    final preferredLanguage = _currentChapterLanguageKey();
    if (preferredLanguage != null) {
      return _resolveAdjacentChapterId(
        step: -1,
        preferredLanguage: preferredLanguage,
      );
    }

    // Prefer pool lookup so IDs match _allChapters format.
    // Fallback to chapterData only when pool gives nothing.
    final poolId = _resolveAdjacentChapterId(step: -1);
    if (poolId != null) return poolId;

    final directPrevId = state.chapterData?.prevChapterId;
    if (directPrevId != null && directPrevId.isNotEmpty) {
      return directPrevId;
    }

    return null;
  }

  /// Title of the chapter [loadNextChapter] would open, for button labels when
  /// the source did not provide one.
  String? resolvedNextChapterTitle() => _findAdjacentChapter(step: 1)?.title;

  /// Title of the chapter [loadPreviousChapter] would open.
  String? resolvedPreviousChapterTitle() =>
      _findAdjacentChapter(step: -1)?.title;

  String? _resolveAdjacentChapterId({
    required int step,
    String? preferredLanguage,
  }) {
    return _findAdjacentChapter(
      step: step,
      preferredLanguage: preferredLanguage,
    )?.id;
  }

  /// Shared lookup for both navigation IDs and resolved button labels. Keeps
  /// the existing scanGroup + preferredLanguage filtering intact.
  Chapter? _findAdjacentChapter({
    required int step,
    String? preferredLanguage,
  }) {
    if (_allChapters == null || _allChapters!.isEmpty) {
      return null;
    }

    // Filter by current scanGroup (chapters vs volumes) so prev/next navigation
    // stays within the same type.
    final currentScanGroup = state.currentChapter?.scanGroup;
    var chapterPool = currentScanGroup == null
        ? _allChapters!
        : _allChapters!
              .where((chapter) => chapter.scanGroup == currentScanGroup)
              .toList();

    if (chapterPool.isEmpty) {
      return null;
    }

    if (preferredLanguage != null) {
      chapterPool = chapterPool
          .where(
            (chapter) =>
                _normalizeLanguageKey(chapter.language) == preferredLanguage,
          )
          .toList();
    }

    if (chapterPool.isEmpty) {
      return null;
    }

    Chapter? currentChapter = state.currentChapter;
    if (currentChapter == null) {
      // Preserve the old content.id lookup when no explicit chapter is set.
      final contentId = state.content?.id;
      if (contentId != null) {
        for (final candidate in chapterPool) {
          if (candidate.id == contentId) {
            currentChapter = candidate;
            break;
          }
        }
      }
    }
    if (currentChapter == null) {
      return null;
    }

    return ChapterOrderUtils.resolveAdjacentChapter(
      pool: chapterPool,
      currentChapter: currentChapter,
      step: step,
    );
  }

  String? _currentChapterLanguageKey() {
    return _normalizeLanguageKey(state.currentChapter?.language);
  }

  String? _normalizeLanguageKey(String? value) {
    if (value == null || value.trim().isEmpty) return null;
    return ChapterLanguagePresenter.normalize(value);
  }

  Future<void> loadChapter(String chapterId) async {
    try {
      if (_allChapters == null || _allChapters!.isEmpty) {
        _logger.e('⛔ Cannot navigate: No chapter list available');
        _emit(
          _withStatus(ReaderStatus.error)
              .copyWithMessage('chapterNavNotAvailable'),
        );
        return;
      }

      // Clear Flutter image cache before loading new chapter
      // Prevents stale decoded frames from previous chapter (fix image mixup)
      PaintingBinding.instance.imageCache.clear();
      _emit(_withStatus(ReaderStatus.loading));

      // Expand pool if chapter not in current _allChapters
      await _ensureChapterInPool(chapterId);

      final chapter = _allChapters!.firstWhere(
        (ch) => ch.id == chapterId,
        orElse: () =>
            Chapter(id: chapterId, title: 'unknownChapter', url: chapterId),
      );

      _logger.i('Loading chapter: ${chapter.title} (${chapter.id})');

      // Check offline availability first
      final isOfflineAvailable = await offlineContentManager
          .isContentAvailableOffline(chapterId);

      List<String> chapterImages = [];
      bool loadedFromOffline = false;

      if (isOfflineAvailable) {
        _logger.i(
          '✅ Chapter $chapterId found offline, loading from local storage',
        );
        chapterImages = await offlineContentManager.getOfflineImageUrls(
          chapterId,
        );

        if (chapterImages.isNotEmpty) {
          loadedFromOffline = true;
          _logger.i(
            '✅ Loaded ${chapterImages.length} images from offline storage',
          );
        } else {
          _logger.w('⚠️ Offline chapter directory exists but no images found');
        }
      }

      // A video chapter (issue #68) is already active — advancing must drop its
      // stream, or the reader keeps playing the previous episode over the new
      // chapter's images.
      final wasVideoChapter = state.chapterData?.videoUrls.isNotEmpty ?? false;

      // Fallback to online API
      ChapterData? chapterData;
      if (!loadedFromOffline) {
        _logger.i('📡 Fetching chapter from online API');

        // Check connectivity before online request
        final hasConnection = networkCubit.isConnected;

        if (!hasConnection) {
          _logger.e(
            '❌ No internet connection and chapter not available offline',
          );
          _emit(
            _withStatus(ReaderStatus.error).copyWithMessage(
              'Cannot load chapter: No internet connection and chapter not downloaded',
            ),
          );
          return;
        }

        try {
          chapterData = await getChapterImagesUseCase(
            GetChapterImagesParams.fromString(
              chapterId,
              sourceId: _parentContent?.sourceId ?? state.content?.sourceId,
            ),
          );

          if (isClosed) return;

          if (chapterData.images.isEmpty && chapterData.videoUrls.isEmpty) {
            _emit(
              _withStatus(ReaderStatus.error)
                  .copyWithMessage('failedLoadChapterImages'),
            );
            return;
          }

          chapterImages = chapterData.images;
        } catch (e) {
          _logger.e('Failed to load chapter from online API: $e');
          _emit(
            _withStatus(ReaderStatus.error)
                .copyWithMessage('failedLoadChapter'),
          );
          return;
        }
      }

      // Build combined title from parent series + chapter
      final parentTitle =
          _parentContent?.title ?? state.content?.title.split(' - ')[0] ?? '';
      final fullTitle = '$parentTitle - ${chapter.title}';

      final newContent = (_parentContent ?? state.content!).copyWith(
        id: chapterId,
        title: fullTitle,
        imageUrls: chapterImages,
        pageCount: chapterImages.length,
        chapters: _allChapters ?? [],
      );

      _lastTrackedPage = 1;

      _emit(
        _withStatus(ReaderStatus.loaded)
            .copyWithContent(
              content: newContent,
              chapterData: wasVideoChapter ? null : chapterData,
              currentChapter: chapter,
            )
            .copyWithPage(1)
            .copyWithTimer(Duration.zero)
            .copyWithOffline(loadedFromOffline),
      );

      // Save to history
      await _saveToHistory();
    } catch (e) {
      _logger.e('Failed to load chapter: $e');
      _emit(
        _withStatus(ReaderStatus.error).copyWithMessage('failedLoadChapter'),
      );
    }
  }

  /// Page clamp that survives a page-less chapter (a video chapter reports 0
  /// pages). `page.clamp(1, 0)` throws ArgumentError, which took the reader
  /// screen down the moment a video chapter opened.
  int _clampToPages(int page, int pageCount) =>
      page.clamp(1, pageCount < 1 ? 1 : pageCount);

  void jumpToPage(int page) {
    goToPage(page);
  }

  void goToPage(int page) {
    if (!isClosed && state.content != null) {
      final totalPages = state.content!.pageCount;
      final validPage = _clampToPages(page, totalPages);

      if (page != validPage) {
        _logger.w(
          'Invalid page requested: $page, clamped to: $validPage (total: $totalPages)',
        );
      }

      _logger.d(
        'Navigating to page: $validPage (requested: $page, total: $totalPages)',
      );

      _lastTrackedPage = validPage;
      _emit(state.copyWithPage(validPage));
      _saveReaderPosition();
      _saveToHistory();
    } else {
      _logger.e(
        'Cannot navigate to page $page - cubit closed or content not loaded',
      );
    }
  }

  void updateCurrentPageFromSwipe(int page) {
    if (!isClosed && state.content != null) {
      final totalPages = state.content!.pageCount;

      // Allow +1 for navigation page (if exists)
      final hasNavigationPage =
          !(state.isOfflineMode ?? false) &&
          state.content!.imageUrls.isNotEmpty;
      final maxPage = hasNavigationPage ? totalPages + 1 : totalPages;

      final validPage = _clampToPages(page, maxPage);

      _logger.d(
        'Updating page from swipe: $validPage (total: $totalPages, max with nav: $maxPage)',
      );

      _lastTrackedPage = validPage;

      _emit(state.copyWithPage(validPage));
      _saveReaderPosition();
      _saveToHistory();
    }
  }

  void updateCurrentPageSilent(int page) async {
    if (!isClosed && state.content == null) return;
    final chapterData = state.chapterData;
    if (chapterData != null &&
        chapterData.images.isEmpty &&
        chapterData.hasVideo) {
      return;
    }

    final totalPages = state.content!.pageCount;
    final validPage = _clampToPages(page, totalPages);

    _lastTrackedPage = validPage;

    // Skip if same page or too soon
    final now = DateTime.now();
    if (validPage == _lastSilentSavedPage &&
        now.difference(_lastSilentSaveAt) < ReaderCubit._silentSaveThrottle) {
      _logger.d(
        '📍 Skipping silent DB save for $validPage (throttled, last saved $_lastSilentSavedPage)',
      );
      return;
    }
    _lastSilentSavedPage = validPage;
    _lastSilentSaveAt = now;

    _logger.d(
      '📍 Silent page update for continuous scroll: $validPage (total: $totalPages)',
    );

    // Don't emit state — prevents BlocBuilder rebuilds, still save position + history
    try {
      final position = ReaderPosition.create(
        contentId: state.content!.id,
        currentPage: validPage,
        totalPages: totalPages,
        title: state.content!.title,
        coverUrl: state.content!.coverUrl,
        readingTimeMinutes: (state.readingTimer?.inMinutes ?? 0),
      );

      await saveReaderPositionUseCase(position);

      if (state.isOfflineMode == true) return;

      int? chapterIndex;
      if (state.currentChapter != null && state.content?.chapters != null) {
        chapterIndex = state.content!.chapters!.indexWhere(
          (c) => c.id == state.currentChapter!.id,
        );
      }

      String? chapterId = state.currentChapter?.id;
      String? chapterTitle = state.currentChapter?.title;

      if (chapterId == null || chapterId.isEmpty) {
        final contentId = state.content!.id;
        if (_isCrotpediaChapterId(
          contentId,
          sourceId: state.content?.sourceId ?? _parentContent?.sourceId,
        )) {
          chapterId = contentId;
          final title = state.content!.title;
          if (title.contains(' - ')) {
            chapterTitle = title.split(' - ').last;
          } else {
            chapterTitle = title;
          }
        }
      }

      if ((chapterId == null || chapterId.isEmpty) &&
          chapterTitle != null &&
          chapterTitle.isNotEmpty &&
          chapterTitle.contains('-chapter-')) {
        chapterId = chapterTitle;
      }

      final bool isChapterMode = chapterId != null && chapterId.isNotEmpty;
      final String historyContentId;
      final String? historyParentId;

      if (isChapterMode) {
        historyContentId = chapterId;
        historyParentId = _parentContent?.id;
      } else {
        historyContentId = state.content!.id;
        historyParentId = null;
      }

      final params = AddToHistoryParams.fromString(
        historyContentId,
        validPage,
        totalPages,
        timeSpent: state.readingTimer ?? Duration.zero,
        title: state.content!.title,
        coverUrl: state.content!.coverUrl,
        sourceId: state.content!.sourceId,
        parentId: historyParentId,
        chapterId: chapterId,
        chapterIndex: chapterIndex,
        chapterTitle: chapterTitle,
        content: state.content,
      );
      await addToHistoryUseCase(params);
      _maybeRequestRecommendationRefresh(
        historyContentId,
        validPage,
        totalPages,
        state.content!.sourceId,
      );
      ContentReadCache.invalidateCache(
        historyContentId,
        sourceId: state.content!.sourceId,
      );
      if (historyParentId != null && historyParentId.isNotEmpty) {
        ContentReadCache.invalidateCache(
          historyParentId,
          sourceId: state.content!.sourceId,
        );
      }
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to save silent page update to history',
        error: e,
        stackTrace: stackTrace,
      );
      // Don't emit error state
    }
  }
}
