part of 'download_bloc.dart';

extension DownloadQueueHandlers on DownloadBloc {
  void _initReaderActiveListener(
    ValueNotifier<bool>? anyNotifier,
    ValueNotifier<bool>? onlineNotifier,
  ) {
    ValueNotifier<bool>? resolvedAny = anyNotifier;
    if (resolvedAny == null) {
      try {
        resolvedAny = getIt<ValueNotifier<bool>>(
          instanceName: 'globalReaderActive',
        );
      } catch (_) {
        // Not registered in getIt (e.g. isolated unit tests)
      }
    }

    ValueNotifier<bool>? resolvedOnline = onlineNotifier;
    if (resolvedOnline == null) {
      try {
        resolvedOnline = getIt<ValueNotifier<bool>>(
          instanceName: 'globalOnlineReaderActive',
        );
      } catch (_) {
        // Not registered in getIt (e.g. isolated unit tests)
      }
    }

    if (resolvedAny != null) {
      _readerActiveNotifier = resolvedAny;
      _readerActiveListener = () {
        handleReaderActiveChanged(isReaderDownloadBlocked);
      };
      _readerActiveNotifier!.addListener(_readerActiveListener!);
    }

    if (resolvedOnline != null) {
      _onlineReaderActiveNotifier = resolvedOnline;
      _onlineReaderActiveListener = () {
        handleReaderActiveChanged(isReaderDownloadBlocked);
      };
      _onlineReaderActiveNotifier!.addListener(_onlineReaderActiveListener!);
    }

    if (isReaderDownloadBlocked) {
      handleReaderActiveChanged(true);
    }
  }

  /// Called with the `isReaderDownloadBlocked` value. On entry/transition to blocked,
  /// every content with downloading status in this bloc's own [DownloadLoaded] state is paused
  /// via [DownloadManager.pauseDownload] (native cancel) and recorded. On
  /// exit, exactly that recorded set is resumed; user-paused stays paused.
  Future<void> handleReaderActiveChanged(bool active) async {
    if (active) {
      final currentState = state;
      if (currentState is! DownloadLoaded) return;
      for (final download in currentState.downloads) {
        // Only running downloads are touched; user-paused stays paused and
        // is never recorded. Pause goes through the normal event path so
        // native cancel + DB + notification bookkeeping stay consistent
        // (_onPause routes through DownloadManager.pauseDownload).
        if (download.state == DownloadState.downloading &&
            !_readerAutoPaused.contains(download.contentId)) {
          _readerAutoPaused.add(download.contentId);
          add(DownloadPauseEvent(download.contentId, autoPaused: true));
        }
      }
    } else {
      final ids = List<String>.from(_readerAutoPaused);
      _readerAutoPaused.clear();
      final currentState = state;
      if (currentState is DownloadLoaded) {
        for (final contentId in ids) {
          final download = currentState.downloads
              .where((d) => d.contentId == contentId)
              .firstOrNull;
          // Only resume what is still paused — user may have cancelled/removed
          // it while the reader was open.
          if (download != null && download.state == DownloadState.paused) {
            add(DownloadResumeEvent(contentId));
          }
        }
      }
      // Ensure queued downloads start even if _readerAutoPaused was empty.
      await _processQueue();
    }
  }

  Future<void> _onInitialize(
    DownloadInitializeEvent event,
    Emitter<DownloadBlocState> emit,
  ) async {
    try {
      _logger.i('DownloadBloc: Initializing download manager');
      emit(const DownloadInitializing());

      final downloads = await _loadAllDownloadsFromDb();

      // Cold-process bulk taps (Pause/Cancel All while the MethodChannel was
      // absent) were already applied natively by the receiver via WorkManager
      // tag-cancel; replay them into the DB in tap order before the zombie
      // pass so rows reflect the stopped workers instead of resetting blind.
      final pendingDownloads = await _reconcilePendingBulkActions(downloads);

      final userPrefs = await _userDataRepository.getUserPreferences();
      final remoteMaxConcurrent =
          _remoteConfigService.appConfig?.limits?.maxConcurrentDownloads ?? 3;

      final customRoot = await StorageSettings.getCustomRootPath();
      _logger.i('DownloadBloc: Custom storage root loaded: $customRoot');
      _logger.d(
        '📁 DOWNLOAD_BLOC: Loading customStorageRoot from StorageSettings',
      );
      _logger.d('📁 DOWNLOAD_BLOC: customRoot value: $customRoot');

      _settings = DownloadSettings(
        maxConcurrentDownloads: userPrefs.maxConcurrentDownloads != 3
            ? userPrefs.maxConcurrentDownloads
            : remoteMaxConcurrent,
        imageQuality: userPrefs.imageQuality,
        autoRetry: userPrefs.autoRetry,
        retryAttempts: userPrefs.retryAttempts,
        retryDelay: userPrefs.retryDelay,
        timeoutDuration: userPrefs.timeoutDuration,
        enableNotifications: userPrefs.enableNotifications,
        wifiOnly: userPrefs.wifiOnly,
        customStorageRoot: customRoot,
        pauseOnOnlineReaderOnly: userPrefs.pauseOnOnlineReaderOnly,
      );
      _logger.d(
        '📁 DOWNLOAD_BLOC: DownloadSettings created with customStorageRoot: ${_settings.customStorageRoot}',
      );

      emit(
        DownloadLoaded(
          downloads: pendingDownloads,
          settings: _settings,
          lastUpdated: DateTime.now(),
        ),
      );

      _logger.i(
        'DownloadBloc: Initialized with ${pendingDownloads.length} downloads',
      );

      // 1. ZOMBIE STATE FIX: Reset any downloads stuck in "downloading" state
      // This happens if the app was killed while downloading. Rows already
      // replayed from cold-process bulk intents (paused/cancelled) pass
      // through untouched here.
      final correctedDownloads = <DownloadStatus>[];
      for (final download in pendingDownloads) {
        if (download.state == DownloadState.downloading) {
          _logger.w(
            'DownloadBloc: Found zombie download stuck in downloading state: ${download.contentId}. Resetting to Paused.',
          );
          final fixedDownload = download.copyWith(
            state: DownloadState.paused,
            error: 'Download interrupted (App Restart)',
          );
          await _userDataRepository.saveDownloadStatus(fixedDownload);
          correctedDownloads.add(fixedDownload);
        } else {
          correctedDownloads.add(download);
        }
      }

      emit(
        DownloadLoaded(
          downloads: correctedDownloads,
          settings: _settings,
          lastUpdated: DateTime.now(),
        ),
      );

      await _processQueue();
    } catch (e, stackTrace) {
      _logger.e(
        'DownloadBloc: Error initializing',
        error: e,
        stackTrace: stackTrace,
      );
      emit(
        DownloadError(
          message: _getLocalizedString(
            (l10n) => l10n.failedToInitializeDownloadManager(e.toString()),
            'Failed to initialize download manager: ${e.toString()}',
          ),
          errorType: _determineErrorType(e),
          stackTrace: stackTrace,
        ),
      );
    }
  }

  /// Replays cold-process bulk intents into the DB in tap order.
  ///
  /// The native receiver already stopped the workers; this only aligns DB
  /// rows with that reality (DB writes only, no native calls). Each intent
  /// is acknowledged only after all of its rows persist, so a crash
  /// redelivers an intent that replays as a no-op against updated rows.
  Future<List<DownloadStatus>> _reconcilePendingBulkActions(
    List<DownloadStatus> downloads,
  ) async {
    late final List<Map<String, dynamic>> intents;
    try {
      intents = await _notificationService.drainPendingBulkActions();
    } catch (e) {
      _logger.w(
        'DownloadBloc: Skipping bulk-intent reconcile (drain failed): $e',
      );
      return downloads;
    }
    if (intents.isEmpty) return downloads;

    _logger.i(
      'DownloadBloc: Replaying ${intents.length} cold-process bulk intent(s)',
    );
    final effects = replayBulkIntents(downloads: downloads, intents: intents);
    if (effects.isEmpty) return downloads;

    final reconciled = List<DownloadStatus>.from(downloads);
    for (final effect in effects) {
      var saved = true;
      for (final update in effect.updates) {
        try {
          await _userDataRepository.saveDownloadStatus(update);
        } catch (e) {
          saved = false;
          _logger.e(
            'DownloadBloc: Failed to persist reconciled ${update.contentId}',
            error: e,
          );
          break;
        }
        final index = reconciled.indexWhere(
          (d) => d.contentId == update.contentId,
        );
        if (index >= 0) reconciled[index] = update;
      }
      if (saved) {
        try {
          await _notificationService.acknowledgeBulkAction(effect.token);
        } catch (e) {
          _logger.w(
            'DownloadBloc: acknowledgeBulkAction failed for ${effect.token}: $e',
          );
        }
      }
    }
    return reconciled;
  }

  // ponytail: single sync read of NetworkCubit instead of per-event
  // checkConnectivity platform-channel calls. Null (tests/legacy callers)
  // falls back to a direct Connectivity check.
  Future<bool> _isOnUnmeteredLink() async {
    final network = _networkCubit;
    if (network != null) return network.isSuitableForHeavyOperations;
    final results = await _connectivity.checkConnectivity();
    return results.contains(ConnectivityResult.wifi) ||
        results.contains(ConnectivityResult.ethernet);
  }

  Future<void> _processQueue() async {
    if (state is! DownloadLoaded) return;
    final currentState = state as DownloadLoaded;

    // Do not start new queued downloads while reader is blocking downloads!
    if (isReaderDownloadBlocked) {
      _logger.d(
        'DownloadBloc: Reader is active and blocking downloads, deferring queue processing',
      );
      return;
    }

    try {
      final queuedDownloads = currentState.downloads
          .where((d) => d.state == DownloadState.queued)
          .toList();
      final activeDownloads = currentState.downloads
          .where((d) => d.state == DownloadState.downloading)
          .toList();

      if (queuedDownloads.isEmpty) {
        _logger.d('DownloadBloc: No queued downloads to process');
        return;
      }

      // ponytail: single Wi-Fi gate here so N queued items cost one lookup;
      // per-item gate in _onStart stays as fallback.
      if (currentState.settings.wifiOnly && !await _isOnUnmeteredLink()) {
        _logger.d(
          'DownloadBloc: Wi-Fi only enabled, deferring ${queuedDownloads.length} queued download(s) until Wi-Fi',
        );
        return;
      }

      final maxConcurrent = currentState.settings.maxConcurrentDownloads;

      if (activeDownloads.length >= maxConcurrent) {
        _logger.d(
          'DownloadBloc: Already at max concurrent downloads: $maxConcurrent',
        );
        return;
      }

      final sortedQueue = List<DownloadStatus>.from(queuedDownloads);

      final availableSlots = maxConcurrent - activeDownloads.length;
      final toStart = sortedQueue.take(availableSlots).toList();

      _logger.d(
        'DownloadBloc: Starting ${toStart.length} downloads from queue',
      );

      for (final download in toStart) {
        add(DownloadStartEvent(download.contentId));
      }
    } catch (e, stackTrace) {
      _logger.e(
        'DownloadBloc: Error processing queue',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> _onQueue(
    DownloadQueueEvent event,
    Emitter<DownloadBlocState> emit,
  ) async {
    final currentState = state;
    if (currentState is! DownloadLoaded) {
      _logger.w('DownloadBloc: Cannot queue download - not in loaded state');
      return;
    }

    try {
      _logger.i('DownloadBloc: Queuing download for ${event.content.id}');

      // STRICT CHECK: Verify storage root is set before queuing
      if (currentState.settings.customStorageRoot == null ||
          currentState.settings.customStorageRoot!.isEmpty) {
        _logger.e('❌ Download blocked: No custom storage root selected.');
        emit(
          DownloadError(
            message:
                'Storage location not set. Please select a folder in Settings.',
            errorType: DownloadErrorType.storage,
            previousState: currentState,
          ),
        );
        return;
      }

      // Check if this is chapter-based content (Crotpedia manga)
      // We now ALLOW this, but we need to ensure the UI handles it correctly
      // (e.g. by downloading individual chapters if they are passed as content)
      /*
      if (event.content.imageUrls.isEmpty &&
          event.content.chapters != null &&
          event.content.chapters!.isNotEmpty) {
        _logger.w(
            'DownloadBloc: Cannot download chapter-based content ${event.content.id}');
        
        return;
      }
      */

      // Exception: For chapter-based content, images may be fetched lazily during download.
      // Slug-based IDs, composite chapter IDs (with ':'), sources with dynamic chapters (comix, mangafire),
      // or items with a valid content URL indicate content whose images will be fetched during _onStart.
      final isLazyChapterContent =
          !RegExp(r'^\d+$').hasMatch(event.content.id) ||
          event.content.id.contains(':') ||
          event.content.sourceId == 'comix' ||
          event.content.sourceId == 'mangafire' ||
          (event.content.url != null && event.content.url!.isNotEmpty);

      if (event.content.imageUrls.isEmpty &&
          event.content.pageCount == 0 &&
          !isLazyChapterContent) {
        _logger.w(
          'DownloadBloc: Content ${event.content.id} has no downloadable images',
        );

        emit(
          DownloadError(
            message: 'noDownloadableImages',
            errorType: DownloadErrorType.unknown,
            previousState: currentState,
          ),
        );
        return;
      }

      if (isLazyChapterContent && event.content.imageUrls.isEmpty) {
        _logger.i(
          'DownloadBloc: Chapter/slug content ${event.content.id} - images will be fetched during download',
        );
      }
      final existingDownload = currentState.downloads
          .where((d) => d.contentId == event.content.id)
          .firstOrNull;

      if (existingDownload != null) {
        _logger.w(
          'DownloadBloc: Content ${event.content.id} already in download list',
        );

        if (existingDownload.canRetry) {
          _logger.i(
            'DownloadBloc: Retrying existing download for ${event.content.id}',
          );
          add(DownloadRetryEvent(event.content.id));
        }

        return;
      }

      final downloadStatus = DownloadStatus.initial(
        event.content.id,
        event.content.pageCount,
        startPage: event.startPage,
        endPage: event.endPage,
        title: event.content.title,
        coverUrl: event.content.coverUrl,
        sourceId: event.content.sourceId,
      );

      await _userDataRepository.saveDownloadStatus(downloadStatus);

      final updatedDownloads = [...currentState.downloads, downloadStatus];
      emit(
        currentState.copyWith(
          downloads: updatedDownloads,
          lastUpdated: DateTime.now(),
        ),
      );

      _updateDownloadGroupNotification();

      _logger.i('DownloadBloc: Queued download for ${event.content.id}');

      await _processQueue();
    } catch (e, stackTrace) {
      _logger.e(
        'DownloadBloc: Error queuing download',
        error: e,
        stackTrace: stackTrace,
      );
      emit(
        DownloadError(
          message: _getLocalizedString(
            (l10n) => l10n.failedToQueueDownload(e.toString()),
            'Failed to queue download: ${e.toString()}',
          ),
          errorType: _determineErrorType(e),
          previousState: currentState,
          stackTrace: stackTrace,
        ),
      );
    }
  }

  Future<void> _onRange(
    DownloadRangeEvent event,
    Emitter<DownloadBlocState> emit,
  ) async {
    final currentState = state;
    if (currentState is! DownloadLoaded) {
      _logger.w(
        'DownloadBloc: Cannot queue range download - not in loaded state',
      );
      return;
    }

    try {
      _logger.i(
        'DownloadBloc: Queuing range download for ${event.content.id} (pages ${event.startPage}-${event.endPage})',
      );

      // STRICT CHECK: Verify storage root is set before queuing
      if (currentState.settings.customStorageRoot == null ||
          currentState.settings.customStorageRoot!.isEmpty) {
        _logger.e('❌ Range download blocked: No custom storage root selected.');
        emit(
          DownloadError(
            message:
                'Storage location not set. Please select a folder in Settings.',
            errorType: DownloadErrorType.storage,
            previousState: currentState,
          ),
        );
        return;
      }

      if (!event.isValidRange) {
        throw ArgumentError(
          'Invalid page range: ${event.startPage}-${event.endPage} (total: ${event.content.pageCount})',
        );
      }

      final existingDownload = currentState.downloads
          .where((d) => d.contentId == event.content.id)
          .firstOrNull;

      if (existingDownload != null) {
        _logger.w(
          'DownloadBloc: Content ${event.content.id} already in download list',
        );

        if (existingDownload.canRetry) {
          _logger.i(
            'DownloadBloc: Retrying existing download for ${event.content.id}',
          );
          add(DownloadRetryEvent(event.content.id));
        }

        return;
      }

      final downloadStatus = DownloadStatus.initial(
        event.content.id,
        event.content.pageCount,
        startPage: event.startPage,
        endPage: event.endPage,
        title: event.content.title,
        coverUrl: event.content.coverUrl,
        sourceId: event.content.sourceId,
      );

      await _userDataRepository.saveDownloadStatus(downloadStatus);

      final updatedDownloads = [...currentState.downloads, downloadStatus];
      emit(
        currentState.copyWith(
          downloads: updatedDownloads,
          lastUpdated: DateTime.now(),
        ),
      );

      _updateDownloadGroupNotification();

      _logger.i('DownloadBloc: Queued range download for ${event.content.id}');

      await _processQueue();
    } catch (e, stackTrace) {
      _logger.e(
        'DownloadBloc: Error queuing range download',
        error: e,
        stackTrace: stackTrace,
      );
      emit(
        DownloadError(
          message: _getLocalizedString(
            (l10n) => l10n.failedToQueueRangeDownload(e.toString()),
            'Failed to queue range download: ${e.toString()}',
          ),
          errorType: _determineErrorType(e),
          previousState: currentState,
          stackTrace: stackTrace,
        ),
      );
    }
  }

  Future<void> _onStart(
    DownloadStartEvent event,
    Emitter<DownloadBlocState> emit,
  ) async {
    final currentState = state;
    if (currentState is! DownloadLoaded) {
      _logger.w('DownloadBloc: Cannot start download - not in loaded state');
      return;
    }

    try {
      _logger.i('DownloadBloc: Starting download for ${event.contentId}');

      final download = currentState.downloads
          .where((d) => d.contentId == event.contentId)
          .firstOrNull;

      if (download == null) {
        _logger.w('DownloadBloc: Download not found: ${event.contentId}');
        return;
      }

      if (download.isInProgress) {
        _logger.d(
          'DownloadBloc: Download already in progress: ${event.contentId}',
        );
        return;
      }

      if (currentState.settings.wifiOnly && !await _isOnUnmeteredLink()) {
        final waitingError = _getLocalizedString(
          (l10n) => l10n.waitingForWifiConnection,
          'Waiting for WiFi connection',
        );
        // Already parked: skip DB write + event to break the
        // Start -> Refresh -> Queue -> Start loop on metered/slow links.
        if (download.state == DownloadState.queued &&
            download.error == waitingError) {
          _logger.d(
            'DownloadBloc: WiFi required, download already queued: ${event.contentId}',
          );
          return;
        }
        _logger.d(
          'DownloadBloc: WiFi required but not connected, queuing download for ${event.contentId}',
        );

        final waitingDownload = download.copyWith(
          state: DownloadState.queued,
          error: waitingError,
        );

        await _userDataRepository.saveDownloadStatus(waitingDownload);
        final latestState = state;
        if (latestState is DownloadLoaded) {
          emit(
            latestState.copyWith(
              downloads: latestState.downloads
                  .map(
                    (d) => d.contentId == event.contentId ? waitingDownload : d,
                  )
                  .toList(),
              lastUpdated: DateTime.now(),
            ),
          );
        }
        return;
      }

      var updatedDownload = DownloadStatus(
        contentId: download.contentId,
        state: DownloadState.downloading,
        downloadedPages: download.downloadedPages,
        totalPages: download.totalPages,
        startTime: DateTime.now(),
        endTime: download.endTime,
        error: null,
        downloadPath: download.downloadPath,
        fileSize: download.fileSize,
        speed: download.speed,
        retryCount: download.retryCount,
        startPage: download.startPage,
        endPage: download.endPage,
        title: download.title,
        sourceId: download.sourceId,
        coverUrl: download.coverUrl,
      );

      await _userDataRepository.saveDownloadStatus(updatedDownload);

      final updatedDownloads = currentState.downloads
          .map((d) => d.contentId == event.contentId ? updatedDownload : d)
          .toList();

      emit(
        currentState.copyWith(
          downloads: updatedDownloads,
          lastUpdated: DateTime.now(),
        ),
      );

      late Content content;
      final detailContentId = _normalizeDetailContentId(
        sourceId: updatedDownload.sourceId ?? '',
        contentId: event.contentId,
      );
      final isCompositeChapterDownload = detailContentId != event.contentId;
      try {
        content = await _getContentDetailUseCase.call(
          GetContentDetailParams.fromString(
            detailContentId,
            sourceId: updatedDownload.sourceId,
          ),
        );

        // Keep chapter ID stable for chapter downloads (e.g. "slug/17").
        // Detail APIs may require parent slug only, but offline metadata,
        // download status, and reader routing must keep the original chapter ID.
        if (isCompositeChapterDownload) {
          final chapterUrl = _generateFallbackUrl(
            updatedDownload.sourceId,
            event.contentId,
          );
          content = content.copyWith(
            id: event.contentId,
            url: chapterUrl.isNotEmpty ? chapterUrl : content.url,
          );
        }
      } catch (e) {
        // getContentDetail failed - fallback
        _logger.w(
          'DownloadBloc: getContentDetail failed for ${event.contentId}, will try getChapterImages fallback: $e',
        );
        final fallbackUrl = _generateFallbackUrl(
          updatedDownload.sourceId,
          event.contentId,
        );

        content = Content(
          id: event.contentId,
          title: event.contentId,
          coverUrl: '',
          pageCount: 0,
          imageUrls: const [],
          tags: const [],
          artists: const [],
          characters: const [],
          parodies: const [],
          groups: const [],
          language: '',
          url: fallbackUrl,
          uploadDate: DateTime.now(),
          favorites: 0,
          sourceId: updatedDownload.sourceId ?? '',
        );
      }

      final effectiveSourceId = updatedDownload.sourceId ?? content.sourceId;
      final shouldFetchChapterImages =
          content.imageUrls.isEmpty ||
          _isEhentaiSource(effectiveSourceId) ||
          _hasPaginationConfig(
            effectiveSourceId,
            remoteConfigService: _remoteConfigService,
          ) ||
          isCompositeChapterDownload;

      // Fallback chapter image logic
      if (shouldFetchChapterImages) {
        _logger.i(
          'DownloadBloc: Fetching chapter images for ${event.contentId} (source: $effectiveSourceId)',
        );
        try {
          List<String> resolvedImages = const [];

          if (_isEhentaiSource(effectiveSourceId)) {
            // EHentai uses virtual part IDs and may still expose legacy chunk
            // IDs. Aggregate all linked segments before native download.
            resolvedImages = await _collectEhentaiChapterImages(
              initialChapterId: event.contentId,
              sourceId: effectiveSourceId,
            );
          } else {
            // FIX: Pass sourceId so the correct source (e.g. komiktap) is used,
            // not the currently active source which may be different.
            final chapterData = await _getChapterImagesUseCase.call(
              GetChapterImagesParams.fromString(
                event.contentId,
                sourceId: updatedDownload.sourceId,
              ),
            );
            resolvedImages = chapterData.images;
          }

          if (resolvedImages.isNotEmpty) {
            // Keep resolved images even if subsequent metadata/state updates fail.
            var fallbackUrl = content.url;
            if (fallbackUrl == null || fallbackUrl.isEmpty) {
              try {
                fallbackUrl = _generateFallbackUrl(
                  updatedDownload.sourceId,
                  event.contentId,
                );
              } catch (e) {
                _logger.w(
                  'DownloadBloc: Failed to generate fallback chapter URL for ${event.contentId}: $e',
                );
              }
            }

            content = content.copyWith(
              imageUrls: resolvedImages,
              pageCount: resolvedImages.length,
              url: fallbackUrl,
            );

            // Persist download metadata/state best-effort, but do not fail the
            // whole start flow after images are already resolved.
            try {
              updatedDownload = updatedDownload.copyWith(
                totalPages: resolvedImages.length,
                sourceId: updatedDownload.sourceId,
              );
              await _userDataRepository.saveDownloadStatus(updatedDownload);

              final latestState = state;
              if (latestState is DownloadLoaded) {
                emit(
                  latestState.copyWith(
                    downloads: latestState.downloads
                        .map(
                          (d) => d.contentId == event.contentId
                              ? updatedDownload
                              : d,
                        )
                        .toList(),
                    lastUpdated: DateTime.now(),
                  ),
                );
              }
            } catch (e) {
              _logger.w(
                'DownloadBloc: Chapter image metadata update failed for ${event.contentId}: $e',
              );
            }
          }
        } catch (e) {
          _logger.w('Fallback chapter image fetch failed: $e');
        }
      }

      // FIX: Restore the correct title from updatedDownload since getDetail might fail or return junk for chapters
      final hasValidStoredTitle =
          updatedDownload.title != null && updatedDownload.title!.isNotEmpty;
      final isFetchedTitleInvalid =
          content.title.isEmpty ||
          content.title == event.contentId ||
          content.title != updatedDownload.title;

      if (hasValidStoredTitle && isFetchedTitleInvalid) {
        content = content.copyWith(
          title: updatedDownload.title!,
          // Also restore cover if it was lost during fallback
          coverUrl:
              updatedDownload.coverUrl != null &&
                  updatedDownload.coverUrl!.isNotEmpty
              ? updatedDownload.coverUrl!
              : content.coverUrl,
        );
        _logger.d(
          'DownloadBloc: Restored correct title from pending download status: ${content.title}',
        );
      }

      if (content.imageUrls.isEmpty) {
        _logger.e(
          'DownloadBloc: No image URLs resolved for ${event.contentId} '
          '(source: ${content.sourceId}). Aborting download start.',
        );
        await _handleDownloadFailure(
          event.contentId,
          'No chapter images resolved for download',
          null,
          emit,
        );
        return;
      }

      final task = DownloadTask(
        contentId: event.contentId,
        title: content.title,
      );
      _activeTasks[event.contentId] = task;

      _downloadManager.registerTask(task);

      _updateDownloadGroupNotification();

      String? savePath;
      try {
        // 🐛 CRITICAL FIX: Ensure we don't reuse an UNSAFE (too long) path from a previous failed attempt
        // If contentId is long (>50 chars) and the existing path ends with it, it's likely unsafe.
        bool isExistingPathUnsafe = false;
        if (updatedDownload.downloadPath != null &&
            event.contentId.length > 50 &&
            updatedDownload.downloadPath!.endsWith(event.contentId)) {
          _logger.w(
            '⚠️ Detected unsafe existing path (too long), forcing regeneration: ${updatedDownload.downloadPath}',
          );
          isExistingPathUnsafe = true;
        }

        if (updatedDownload.downloadPath != null &&
            updatedDownload.downloadPath!.isNotEmpty &&
            !isExistingPathUnsafe) {
          savePath = updatedDownload.downloadPath;
          _logger.d('Using existing download path: $savePath');
        } else if (currentState.settings.customStorageRoot != null &&
            currentState.settings.customStorageRoot!.isNotEmpty) {
          final baseDownloadPath = currentState.settings.customStorageRoot!;

          // Get backup folder name from AppConfig via RemoteConfigService (default: "nhasix")
          final remoteConfigService = getIt<RemoteConfigService>();
          final backupFolderName =
              remoteConfigService.appConfig?.storage?.folders?.backup ??
              'nhasix';

          final safeContentId = DownloadStorageUtils.getSafeContentId(
            event.contentId,
          );
          savePath = path.join(
            baseDownloadPath,
            backupFolderName,
            content.sourceId,
            safeContentId,
          );
        } else {
          // STRICT REQUIREMENT: If customStorageRoot is empty, DO NOT ALLOW DOWNLOAD.
          _logger.e('❌ Download blocked: No custom storage root selected.');

          _activeTasks.remove(event.contentId);
          _downloadManager.unregisterTask(event.contentId);

          emit(
            DownloadError(
              message: 'Storage location not set. Please select a folder in Settings.',
              // or check string in UI to show DownloadStorageErrorWidget
              errorType: DownloadErrorType.storage,
              previousState: currentState,
            ),
          );
          return;
        }

        // 🐛 CRITICAL FIX: If we generated a NEW path (either brand new or regenerated safe path),
        // we MUST save it to the database immediately. Otherwise, if the download fails early (e.g. network),
        // the next retry might pick up the old unsafe path or no path at all.
        if (savePath != null && (updatedDownload.downloadPath != savePath)) {
          _logger.i('💾 Saving new safe download path to DB: $savePath');
          final newPathDownload = updatedDownload.copyWith(
            downloadPath: savePath,
          );
          await _userDataRepository
              .saveDownloadStatus(newPathDownload)
              .catchError((e) {
                _logger.w('Failed to save new download path to DB: $e');
              });
        }

        if (savePath != null) {
          await BackgroundDownloadUtils.saveResumeState(
            event.contentId,
            downloadUrl: content.imageUrls.isNotEmpty
                ? content.imageUrls.first
                : '',
            savePath: savePath,
            title: content.title,
            totalImages: content.pageCount,
          );
        }
      } catch (e) {
        _logger.w('Failed to save resume state for worker: $e');
      }

      Map<String, String>? cookies;

      Map<String, String>? networkHeaders;
      try {
        final rawConfig = _remoteConfigService.getRawConfig(content.sourceId);
        if (rawConfig != null) {
          final network = (rawConfig['network'] as Map?)
              ?.cast<String, dynamic>();
          final configHeaders = network?['headers'];
          if (configHeaders is Map) {
            networkHeaders = configHeaders.cast<String, dynamic>().map(
              (k, v) => MapEntry(k, v.toString()),
            );
          }
        }

        // Keep download headers aligned with Reader behavior: always overlay
        // source-provided `getImageDownloadHeaders(...)` on top of config
        // headers. For bypass sources this carries the runtime Cookie header
        // (cf_clearance) and WebView UA that static config can never hold —
        // cf_clearance is UA-bound, so the native worker MUST send both.
        // Source referer policy: comix/mangafire deliberately STRIP
        // Referer/Origin (CDN answers 403 to any Referer — live-proven).
        // The source contract flag is authoritative: dynamic injection
        // below must not re-add what the source omits.
        var sourceStripsReferer = false;
        var sourceStripsOrigin = false;
        {
          final sampleUrl = content.imageUrls.isNotEmpty
              ? content.imageUrls.first
              : (content.url ?? content.coverUrl);
          final source = getIt<ContentSourceRegistry>().getSource(
            content.sourceId,
          );
          if (source != null && sampleUrl.isNotEmpty) {
            final sourceHeaders = source.getImageDownloadHeaders(
              imageUrl: sampleUrl,
            );
            if (sourceHeaders.isNotEmpty) {
              networkHeaders ??= <String, String>{};
              networkHeaders.addAll(sourceHeaders);
              _logger.i(
                '🌐 Source headers merged for ${content.sourceId}: ${sourceHeaders.keys.join(", ")}',
              );
            }
            sourceStripsReferer = source.omitImageReferer;
            sourceStripsOrigin = source.omitImageReferer;
            if (source.omitImageReferer && networkHeaders != null) {
              // Config `network.headers` may carry its own Referer/Origin
              // (map overlay can't delete keys). The source contract wins:
              // drop every case-variant so the worker sends none — the
              // reader path already behaves this way via interceptor.
              const stripped = {'referer', 'origin'};
              networkHeaders.removeWhere(
                (k, _) => stripped.contains(k.toLowerCase()),
              );
              _logger.i(
                '🌐 Source ${content.sourceId} strips Referer/Origin — removed from download headers',
              );
            }
          }
        }

        if (networkHeaders != null && networkHeaders.isNotEmpty) {
          _logger.i(
            '🌐 Loaded ${networkHeaders.length} network headers for ${content.sourceId}: ${networkHeaders.keys.join(", ")}',
          );
        }

        // Anti-hotlink hardening: prefer dynamic referer/origin from current
        // content URL only when config/source did not provide explicit values.
        if (content.url != null && content.url!.isNotEmpty) {
          final parsedContentUri = Uri.tryParse(content.url!);
          if (parsedContentUri != null && parsedContentUri.scheme.isNotEmpty) {
            networkHeaders ??= <String, String>{};

            final normalizedReferer = content.url!.endsWith('/')
                ? content.url!
                : '${content.url!}/';
            final origin =
                '${parsedContentUri.scheme}://${parsedContentUri.host}';
            final hasExplicitReferer = networkHeaders.entries.any(
              (entry) =>
                  entry.key.toLowerCase() == 'referer' &&
                  entry.value.trim().isNotEmpty,
            );
            final hasExplicitOrigin = networkHeaders.entries.any(
              (entry) =>
                  entry.key.toLowerCase() == 'origin' &&
                  entry.value.trim().isNotEmpty,
            );

            final injectedReferer = !hasExplicitReferer && !sourceStripsReferer;
            final injectedOrigin = !hasExplicitOrigin && !sourceStripsOrigin;
            if (injectedReferer) {
              networkHeaders['Referer'] = normalizedReferer;
              networkHeaders['referer'] = normalizedReferer;
            }
            if (injectedOrigin) {
              networkHeaders['Origin'] = origin;
              networkHeaders['origin'] = origin;
            }

            if (injectedReferer || injectedOrigin) {
              _logger.i(
                '🌐 Applied dynamic referer/origin for ${content.sourceId}: '
                '$normalizedReferer',
              );
            } else if (sourceStripsReferer || sourceStripsOrigin) {
              _logger.d(
                '🌐 Skipped dynamic referer/origin for ${content.sourceId} (source strips them)',
              );
            } else {
              _logger.d(
                '🌐 Keeping configured referer/origin for ${content.sourceId}',
              );
            }
          }
        }
      } catch (e) {
        _logger.w('DownloadBloc: Failed to extract network headers: $e');
      }

      final downloadParams = DownloadContentParams.immediate(
        content,
        imageQuality: currentState.settings.imageQuality,
        timeoutDuration: currentState.settings.timeoutDuration,
        startPage: updatedDownload.startPage,
        endPage: updatedDownload.endPage,
        cookies: cookies,
        headers: networkHeaders,
        savePath: savePath,
        enableNotifications: currentState.settings.enableNotifications,
        maxParallelImages: DownloadBloc.defaultMaxParallelImages,
      );

      final result = await _downloadContentUseCase.call(downloadParams);

      if (result.isFailed) {
        _logger.w('Download failed immediately to start: ${result.error}');
        await _handleDownloadFailure(
          event.contentId,
          result.error ?? 'Unknown error',
          null,
          emit,
        );
        return;
      }

      _activeTasks.remove(event.contentId);
      _downloadManager.unregisterTask(event.contentId);

      await _processQueue();
    } catch (e, stackTrace) {
      _logger.e(
        'DownloadBloc: Error starting download',
        error: e,
        stackTrace: stackTrace,
      );

      _activeTasks.remove(event.contentId);
      _downloadManager.unregisterTask(event.contentId);

      await _handleDownloadFailure(event.contentId, e, stackTrace, emit);
    }
  }

  Future<void> _handleDownloadFailure(
    String contentId,
    Object error,
    StackTrace? stackTrace,
    Emitter<DownloadBlocState> emit,
  ) async {
    // Terminal failure: no stale in-flight activity may survive.
    _activeImages.remove(contentId);
    final currentState = state;
    if (currentState is! DownloadLoaded) {
      if (error is! Exception) {
        emit(
          DownloadError(
            message: 'failedToStartDownload',
            errorType: _determineErrorType(error),
            previousState: null,
            stackTrace: stackTrace,
          ),
        );
      }
      return;
    }

    final currentDownload = currentState.getDownload(contentId);

    if (currentDownload != null) {
      if (currentState.settings.autoRetry &&
          currentDownload.retryCount < currentState.settings.retryAttempts) {
        _logger.i(
          'DownloadBloc: Auto-retrying download $contentId (attempt ${currentDownload.retryCount + 1}/${currentState.settings.retryAttempts})',
        );

        final retryDownload = currentDownload.copyWith(
          retryCount: currentDownload.retryCount + 1,
          state: DownloadState.queued,
          error: _getLocalizedString(
            (l10n) => l10n.retryingDownload(
              currentDownload.retryCount + 1,
              currentState.settings.retryAttempts,
            ),
            'Retrying download (attempt ${currentDownload.retryCount + 1}/${currentState.settings.retryAttempts})',
          ),
          endTime: null, // Reset end time for retry
        );

        await _userDataRepository.saveDownloadStatus(retryDownload);

        final updatedDownloads = currentState.downloads
            .map((d) => d.contentId == contentId ? retryDownload : d)
            .toList();

        emit(
          currentState.copyWith(
            downloads: updatedDownloads,
            lastUpdated: DateTime.now(),
          ),
        );

        Timer(
          Duration(
            milliseconds: currentState.settings.retryDelay.inMilliseconds,
          ),
          () {
            if (!isClosed) {
              add(DownloadStartEvent(contentId));
            }
          },
        );
        return;
      }

      final failedDownload = currentDownload.copyWith(
        state: DownloadState.failed,
        error: error.toString(),
        endTime: DateTime.now(),
      );

      await _userDataRepository.saveDownloadStatus(failedDownload);

      /*
      if (currentState.settings.enableNotifications) {
        _notificationService.showDownloadError(
          contentId: contentId,
          title: failedDownload.title ?? contentId,
          error: error.toString(),
        );
      }
      */

      final updatedDownloads = currentState.downloads
          .map((d) => d.contentId == contentId ? failedDownload : d)
          .toList();

      emit(
        currentState.copyWith(
          downloads: updatedDownloads,
          lastUpdated: DateTime.now(),
        ),
      );

      await _processQueue();
    } else {
      emit(
        DownloadError(
          message: 'failedToStartDownload',
          errorType: _determineErrorType(error),
          previousState: currentState,
          stackTrace: stackTrace,
        ),
      );
    }
  }

  Future<void> _onPause(
    DownloadPauseEvent event,
    Emitter<DownloadBlocState> emit,
  ) async {
    final currentState = state;
    if (currentState is! DownloadLoaded) return;

    // Stale auto-pause: entry queued this event, but the user exited before
    // it drained and the exit path already cleared the auto-paused set.
    // Executing it now would leave the download stuck paused with no resume
    // coming. User-initiated pauses (autoPaused=false) are never dropped.
    if (event.autoPaused && !_readerAutoPaused.contains(event.contentId)) {
      _logger.i(
        'DownloadBloc: Dropping stale auto-pause for ${event.contentId}',
      );
      return;
    }

    try {
      _logger.i('DownloadBloc: Pausing download for ${event.contentId}');

      final download = currentState.downloads
          .where((d) => d.contentId == event.contentId)
          .firstOrNull;

      if (download == null || !download.canPause) {
        _logger.w('DownloadBloc: Cannot pause download: ${event.contentId}');
        return;
      }

      final task = _activeTasks[event.contentId];
      if (task != null) {
        task.pause();
        _logger.i('DownloadBloc: Paused task for ${event.contentId}');
      }

      await _downloadManager.pauseDownload(event.contentId);

      // The worker is cancelled: drop any in-flight snapshot so a stale
      // "page N downloading" can never linger past the pause.
      _activeImages.remove(event.contentId);

      final updatedDownload = download.copyWith(
        state: DownloadState.paused,
        endTime: DateTime.now(),
      );

      await _userDataRepository.saveDownloadStatus(updatedDownload);

      if (currentState.settings.enableNotifications) {
        final progressPercentage = updatedDownload.progressPercentage.round();
        await _notificationService
            .updateDownloadProgress(
              contentId: event.contentId,
              progress: progressPercentage,
              title: updatedDownload.title ?? updatedDownload.contentId,
              isPaused: true,
            )
            .catchError((e) {
              _logger.w(
                'DownloadBloc: Failed to update pause notification: $e',
              );
            });
      }
      _updateDownloadGroupNotification();

      add(const DownloadRefreshEvent());

      _logger.i('DownloadBloc: Paused download for ${event.contentId}');
    } catch (e, stackTrace) {
      _logger.e(
        'DownloadBloc: Error pausing download',
        error: e,
        stackTrace: stackTrace,
      );
      emit(
        DownloadError(
          message: _getLocalizedString(
            (l10n) => l10n.failedToPauseDownload(e.toString()),
            'Failed to pause download: ${e.toString()}',
          ),
          errorType: _determineErrorType(e),
          previousState: currentState,
          stackTrace: stackTrace,
        ),
      );
    }
  }

  Future<void> _onCancel(
    DownloadCancelEvent event,
    Emitter<DownloadBlocState> emit,
  ) async {
    final currentState = state;
    if (currentState is! DownloadLoaded) return;

    try {
      _logger.i('DownloadBloc: Cancelling download for ${event.contentId}');

      final download = currentState.downloads
          .where((d) => d.contentId == event.contentId)
          .firstOrNull;

      if (download == null || !download.canCancel) {
        _logger.w('DownloadBloc: Cannot cancel download: ${event.contentId}');
        return;
      }

      _cancelDownloadTask(event.contentId);

      await _downloadManager.cancelDownload(event.contentId);

      _activeImages.remove(event.contentId);

      final updatedDownload = download.copyWith(
        state: DownloadState.cancelled,
        endTime: DateTime.now(),
      );

      await _userDataRepository.saveDownloadStatus(updatedDownload);

      await _notificationService
          .cancelDownloadNotification(event.contentId)
          .catchError((e) {
            _logger.w(
              'DownloadBloc: Failed to cancel download notification: $e',
            );
          });
      _updateDownloadGroupNotification();

      add(const DownloadRefreshEvent());

      _logger.i('DownloadBloc: Cancelled download for ${event.contentId}');
    } catch (e, stackTrace) {
      _logger.e(
        'DownloadBloc: Error cancelling download',
        error: e,
        stackTrace: stackTrace,
      );
      emit(
        DownloadError(
          message: _getLocalizedString(
            (l10n) => l10n.failedToCancelDownload(e.toString()),
            'Failed to cancel download: ${e.toString()}',
          ),
          errorType: _determineErrorType(e),
          previousState: currentState,
          stackTrace: stackTrace,
        ),
      );
    }
  }

  Future<void> _onRetry(
    DownloadRetryEvent event,
    Emitter<DownloadBlocState> emit,
  ) async {
    final currentState = state;
    if (currentState is! DownloadLoaded) return;

    try {
      _logger.i('DownloadBloc: Retrying download for ${event.contentId}');

      final download = currentState.downloads
          .where((d) => d.contentId == event.contentId)
          .firstOrNull;

      if (download == null) {
        _logger.w('DownloadBloc: Cannot retry download: ${event.contentId}');
        return;
      }

      final updatedDownload = DownloadStatus(
        contentId: download.contentId,
        state: DownloadState.queued,
        downloadedPages: download.downloadedPages,
        totalPages: download.totalPages,
        startTime: download.startTime,
        endTime: download.endTime,
        error: null,
        downloadPath: download.downloadPath,
        fileSize: download.fileSize,
        speed: download.speed,
        retryCount: download.retryCount,
        startPage: download.startPage,
        endPage: download.endPage,
        title: download.title,
        sourceId: download.sourceId,
        coverUrl: download.coverUrl,
      );

      await _userDataRepository.saveDownloadStatus(updatedDownload);

      // ✅ FIXED: Reset notification when retrying
      // This prevents the notification from being stuck at the last progress (e.g., 92%)
      /*
      if (currentState.settings.enableNotifications) {
        _notificationService
            .showDownloadStarted(
          contentId: event.contentId,
          title: download.title ?? download.contentId,
        )
            .catchError((e) {
          _logger.w('DownloadBloc: Failed to reset notification on retry: $e');
        });
        _logger
            .i('DownloadBloc: Reset notification for retry ${event.contentId}');
      }
      */

      add(const DownloadRefreshEvent());

      _logger.i('DownloadBloc: Queued retry for ${event.contentId}');
    } catch (e, stackTrace) {
      _logger.e(
        'DownloadBloc: Error retrying download',
        error: e,
        stackTrace: stackTrace,
      );
      emit(
        DownloadError(
          message: _getLocalizedString(
            (l10n) => l10n.failedToRetryDownload(e.toString()),
            'Failed to retry download: ${e.toString()}',
          ),
          errorType: _determineErrorType(e),
          previousState: currentState,
          stackTrace: stackTrace,
        ),
      );
    }
  }

  Future<void> _onResume(
    DownloadResumeEvent event,
    Emitter<DownloadBlocState> emit,
  ) async {
    final currentState = state;
    if (currentState is! DownloadLoaded) return;

    try {
      _logger.i('DownloadBloc: Resuming download for ${event.contentId}');

      final download = currentState.downloads
          .where((d) => d.contentId == event.contentId)
          .firstOrNull;

      if (download == null || download.state != DownloadState.paused) {
        _logger.w('DownloadBloc: Cannot resume download: ${event.contentId}');
        return;
      }

      final task = _activeTasks[event.contentId];
      if (task != null) {
        task.resume();
        _logger.i('DownloadBloc: Resumed task for ${event.contentId}');
      }
      // Clears per-contentId pause bookkeeping; the re-queued native worker
      // skips already-downloaded pages (no duplicate worker, no re-download).
      _downloadManager.resumeDownload(event.contentId);

      final updatedDownload = DownloadStatus(
        contentId: download.contentId,
        state: DownloadState.queued,
        downloadedPages: download.downloadedPages,
        totalPages: download.totalPages,
        startTime: DateTime.now(),
        endTime: null, // Clear end time
        error: null,
        downloadPath: download.downloadPath,
        fileSize: download.fileSize,
        speed: download.speed,
        retryCount: download.retryCount,
        startPage: download.startPage,
        endPage: download.endPage,
        title: download.title,
        sourceId: download.sourceId,
        coverUrl: download.coverUrl,
      );

      await _userDataRepository.saveDownloadStatus(updatedDownload);

      if (currentState.settings.enableNotifications) {
        final progressPercentage = updatedDownload.progressPercentage.round();
        await _notificationService
            .updateDownloadProgress(
              contentId: event.contentId,
              progress: progressPercentage,
              title: updatedDownload.title ?? updatedDownload.contentId,
              isPaused: false, // Resume means no longer paused
            )
            .catchError((e) {
              _logger.w(
                'DownloadBloc: Failed to update resume notification: $e',
              );
            });
      }
      _updateDownloadGroupNotification();

      final updatedDownloads = currentState.downloads.map((d) {
        return d.contentId == event.contentId ? updatedDownload : d;
      }).toList();

      emit(
        currentState.copyWith(
          downloads: updatedDownloads,
          lastUpdated: DateTime.now(),
        ),
      );

      await _processQueue();

      _logger.i('DownloadBloc: Resumed download for ${event.contentId}');
    } catch (e, stackTrace) {
      _logger.e(
        'DownloadBloc: Error resuming download',
        error: e,
        stackTrace: stackTrace,
      );
      emit(
        DownloadError(
          message: _getLocalizedString(
            (l10n) => l10n.failedToResumeDownload(e.toString()),
            'Failed to resume download: ${e.toString()}',
          ),
          errorType: _determineErrorType(e),
          previousState: currentState,
          stackTrace: stackTrace,
        ),
      );
    }
  }

  Future<void> _onRemove(
    DownloadRemoveEvent event,
    Emitter<DownloadBlocState> emit,
  ) async {
    final currentState = state;
    if (currentState is! DownloadLoaded) return;

    try {
      _logger.i('DownloadBloc: Removing download for ${event.contentId}');

      final download = currentState.downloads
          .where((d) => d.contentId == event.contentId)
          .firstOrNull;

      if (download == null) {
        _logger.w('DownloadBloc: Download not found: ${event.contentId}');
        return;
      }

      if (download.isInProgress) {
        _cancelDownloadTask(event.contentId);
      }

      // Optimistic update: Remove from state immediately to prevent race conditions
      // if user tries to re-download while deletion is in progress
      final updatedDownloads = currentState.downloads
          .where((d) => d.contentId != event.contentId)
          .toList();

      emit(
        currentState.copyWith(
          downloads: updatedDownloads,
          lastUpdated: DateTime.now(),
        ),
      );

      final title = download.title ?? event.contentId;
      await _notificationService
          .showTaskProgress(
            id: DownloadBloc._deleteTaskNotificationId,
            title: _notificationService.localize(
              'notifDeleteTitle',
              fallback: 'Deleting download',
            ),
            speech: _notificationService.localize(
              'notifDeleteSingleSpeech',
              args: {'title': title},
              fallback: '🐾 Kuron: Removing $title...',
            ),
            meta: title,
            indeterminate: true,
          )
          .catchError((Object error) {
            _logger.w(
              'DownloadBloc: Failed to show delete progress notification: $error',
            );
          });

      await _userDataRepository.deleteDownloadStatus(event.contentId);

      await _notificationService
          .cancelDownloadNotification(event.contentId)
          .catchError((e) {
            _logger.w(
              'DownloadBloc: Failed to cancel download notification: $e',
            );
          });
      _updateDownloadGroupNotification();

      final pathToDelete = _resolveDeleteDirPath(
        download,
        event.contentId,
        currentState.settings,
      );

      await _downloadContentUseCase.deleteCall(
        event.contentId,
        dirPath: pathToDelete,
      );

      await _notificationService
          .showTaskCompleted(
            id: DownloadBloc._deleteTaskNotificationId,
            title: _notificationService.localize(
              'notifDeleteCompletedTitle',
              fallback: 'Delete complete',
            ),
            speech: _notificationService.localize(
              'notifDeleteCompletedSingle',
              args: {'title': title},
              fallback: '🐾 Kuron: Removed $title ✨',
            ),
            meta: title,
            autoCancelAfter: const Duration(seconds: 4),
          )
          .catchError((Object error) {
            _logger.w(
              'DownloadBloc: Failed to show delete completion notification: $error',
            );
          });

      ContentDownloadCache.invalidateCache(event.contentId);

      // 🐛 FIX Bug B: Invalidate OfflineContentManager path/image cache so the
      // reader does not serve stale offline paths after the files are deleted.
      try {
        getIt<OfflineContentManager>().invalidateCacheFor(event.contentId);
      } catch (e) {
        _logger.e('Cache invalidation failed', error: e);
      }

      add(const DownloadRefreshEvent());

      _logger.i('DownloadBloc: Removed download for ${event.contentId}');
    } catch (e, stackTrace) {
      _logger.e(
        'DownloadBloc: Error removing download',
        error: e,
        stackTrace: stackTrace,
      );
      final title =
          currentState.downloads
              .where((download) => download.contentId == event.contentId)
              .firstOrNull
              ?.title ??
          event.contentId;
      await _notificationService
          .showTaskError(
            id: DownloadBloc._deleteTaskNotificationId,
            title: _notificationService.localize(
              'notifDeleteFailedTitle',
              fallback: 'Delete failed',
            ),
            speech: _notificationService.localize(
              'notifDeleteFailedTitle',
              fallback: 'Delete failed',
            ),
            meta: title,
            autoCancelAfter: const Duration(seconds: 6),
          )
          .catchError((Object error) {
            _logger.w(
              'DownloadBloc: Failed to show delete error notification: $error',
            );
          });
      emit(
        DownloadError(
          message: _getLocalizedString(
            (l10n) => l10n.failedToRemoveDownload(e.toString()),
            'Failed to remove download: ${e.toString()}',
          ),
          errorType: _determineErrorType(e),
          previousState: currentState,
          stackTrace: stackTrace,
        ),
      );
    }
  }

  Future<void> _onRefresh(
    DownloadRefreshEvent event,
    Emitter<DownloadBlocState> emit,
  ) async {
    final currentState = state;

    try {
      _logger.d('DownloadBloc: Refreshing download list');

      // 🔄 CRITICAL: Reload customStorageRoot from StorageSettings
      // This ensures UI always shows correct storage location even if:
      // 1. DownloadBloc was initialized before storage location was set
      // 2. User changed storage location via settings dialog
      final customRoot = await StorageSettings.getCustomRootPath();
      _logger.d(
        '📁 DOWNLOAD_BLOC: Refreshing customStorageRoot from StorageSettings',
      );
      _logger.d('📁 DOWNLOAD_BLOC: customRoot value on refresh: $customRoot');

      _settings = _settings.copyWith(customStorageRoot: customRoot);
      _logger.d(
        '📁 DOWNLOAD_BLOC: Updated _settings.customStorageRoot: ${_settings.customStorageRoot}',
      );

      final downloads = await _loadAllDownloadsFromDb();

      if (currentState is DownloadLoaded) {
        emit(
          currentState.copyWith(
            downloads: downloads,
            lastUpdated: DateTime.now(),
          ),
        );
      } else {
        emit(
          DownloadLoaded(
            downloads: downloads,
            settings: _settings,
            lastUpdated: DateTime.now(),
          ),
        );
      }

      _logger.d('DownloadBloc: Refreshed with ${downloads.length} downloads');

      // Single choke point for tray state: bulk Pause/Cancel/Resume only
      // emit a refresh, so the group card (including the paused Resume All
      // card) is reconciled here against the freshly loaded rows.
      _updateDownloadGroupNotification();

      await _processQueue();
    } catch (e, stackTrace) {
      _logger.e(
        'DownloadBloc: Error refreshing downloads',
        error: e,
        stackTrace: stackTrace,
      );

      if (currentState is! DownloadLoaded) {
        emit(
          DownloadError(
            message: _getLocalizedString(
              (l10n) => l10n.failedToRefreshDownloads(e.toString()),
              'Failed to refresh downloads: ${e.toString()}',
            ),
            errorType: _determineErrorType(e),
            previousState: currentState is DownloadLoaded ? currentState : null,
            stackTrace: stackTrace,
          ),
        );
      }
    }
  }

  void _cancelDownloadTask(String contentId) {
    final task = _activeTasks[contentId];
    if (task != null && !task.isCancelled) {
      task.cancel('Download cancelled by user');
      _activeTasks.remove(contentId);

      _downloadManager.unregisterTask(contentId);
      _logger.d('DownloadBloc: Cancelled task for $contentId');
    }
  }

  Future<void> _onBulkAction(
    DownloadBulkActionEvent event,
    Emitter<DownloadBlocState> emit,
  ) async {
    final currentState = state;
    if (currentState is! DownloadLoaded) {
      // Dropped without applying: release the token claim but keep the
      // durable entry so a later drain replays the intent.
      final droppedToken = event.token;
      if (droppedToken != null) {
        _logger.w(
          'DownloadBloc: Dropping bulk action ${event.action} (not loaded)',
        );
        _notificationService.releaseBulkActionToken(droppedToken);
      }
      return;
    }

    try {
      _logger.i('DownloadBloc: Bulk action ${event.action}');

      List<DownloadStatus> targets;
      DownloadState newState;
      String operation;

      switch (event.action) {
        case BulkAction.pauseAll:
          targets = currentState.downloads
              .where((d) => const DownloadQueuePolicy().canPause(d.state))
              .toList();
          if (targets.isEmpty) {
            _logger.i('DownloadBloc: No active downloads to pause');
            if (event.token != null) {
              await _notificationService.acknowledgeBulkAction(event.token!);
            }
            emit(currentState.copyWith(lastUpdated: DateTime.now()));
            return;
          }
          newState = DownloadState.paused;
          operation = 'Pausing all downloads';
        case BulkAction.resumeAll:
          targets = currentState.downloads
              .where((d) => const DownloadQueuePolicy().canResume(d.state))
              .toList();
          if (targets.isEmpty) {
            _logger.i('DownloadBloc: No paused downloads to resume');
            if (event.token != null) {
              await _notificationService.acknowledgeBulkAction(event.token!);
            }
            emit(currentState.copyWith(lastUpdated: DateTime.now()));
            return;
          }
          newState = DownloadState.queued;
          operation = 'Resuming all downloads';
        case BulkAction.cancelAll:
          // Paused rows are included: cancelling the paused queue is the
          // group notification's Cancel All contract.
          targets = currentState.downloads
              .where((d) => const DownloadQueuePolicy().canCancel(d.state))
              .toList();
          if (targets.isEmpty) {
            _logger.i(
              'DownloadBloc: No active, queued, or paused downloads to cancel',
            );
            if (event.token != null) {
              await _notificationService.acknowledgeBulkAction(event.token!);
            }
            emit(currentState.copyWith(lastUpdated: DateTime.now()));
            return;
          }
          newState = DownloadState.cancelled;
          operation = 'Cancelling all downloads';
        case BulkAction.clearCompleted:
          targets = currentState.downloads
              .where((d) => d.state == DownloadState.completed)
              .toList();
          if (targets.isEmpty) {
            _logger.i('DownloadBloc: No completed downloads to clear');
            emit(currentState.copyWith(lastUpdated: DateTime.now()));
            return;
          }
          emit(
            DownloadProcessing(
              downloads: currentState.downloads,
              settings: currentState.settings,
              operation: 'Clearing completed downloads',
              lastUpdated: currentState.lastUpdated,
            ),
          );
          for (final d in targets) {
            await _userDataRepository.deleteDownloadStatus(d.contentId);
          }
          add(const DownloadRefreshEvent());
          _logger.i(
            'DownloadBloc: Cleared ${targets.length} completed downloads',
          );
          return;
      }

      emit(
        DownloadProcessing(
          downloads: currentState.downloads,
          settings: currentState.settings,
          operation: operation,
          lastUpdated: currentState.lastUpdated,
        ),
      );

      // Bulk pause/cancel must reach the native WorkManager worker per item:
      // the Dart task alone does not stop native downloads. Each item is
      // attempted independently; only native-confirmed items get a DB state
      // update so DB state never claims success for a still-running worker.
      final failedIds = <String>[];
      for (final download in targets) {
        try {
          if (event.action == BulkAction.pauseAll) {
            _cancelDownloadTask(download.contentId);
            await _downloadManager.pauseDownload(download.contentId);
          } else if (event.action == BulkAction.cancelAll) {
            _cancelDownloadTask(download.contentId);
            await _downloadManager.cancelDownload(download.contentId);
          } else if (event.action == BulkAction.resumeAll) {
            // Clear pause bookkeeping so the re-queued worker's progress
            // is not mistaken for a stale paused download.
            _downloadManager.resumeDownload(download.contentId);
          }
          if (event.action == BulkAction.pauseAll ||
              event.action == BulkAction.cancelAll) {
            // Native worker stopped: drop stale in-flight activity.
            _activeImages.remove(download.contentId);
          }
          final updated = download.copyWith(
            state: newState,
            endTime: newState == DownloadState.queued ? null : DateTime.now(),
          );
          await _userDataRepository.saveDownloadStatus(updated);
        } catch (e) {
          failedIds.add(download.contentId);
          _logger.e(
            'DownloadBloc: Bulk action ${event.action} failed for ${download.contentId}',
            error: e,
          );
        }
      }

      final isBulkNativeAction =
          event.action == BulkAction.pauseAll ||
          event.action == BulkAction.cancelAll;
      if (isBulkNativeAction && failedIds.isNotEmpty) {
        _logger.w(
          'DownloadBloc: Bulk action ${event.action} failed for '
          '${failedIds.length}/${targets.length}: $failedIds',
        );
      }
      if (isBulkNativeAction && failedIds.length == targets.length) {
        // Nothing took effect: surface the failure instead of emitting a
        // refresh that would claim every item succeeded. The intent is
        // retained (no ack) so redelivery retries it.
        emit(
          DownloadError(
            message: _getLocalizedString(
              (l10n) => l10n.failedToPauseAllDownloads(
                'Bulk action ${event.action} failed for ${failedIds.length} item(s)',
              ),
              'Bulk action ${event.action} failed for ${failedIds.length} item(s)',
            ),
            errorType: _determineErrorType(
              Exception('Bulk action ${event.action} failed'),
            ),
            previousState: currentState,
          ),
        );
        return;
      }

      // Ack lifecycle: the durable intent is removed natively only when the
      // bulk work AND every DB write succeeded. Partial failure retains the
      // entry so redelivery retries just the missing rows (applied rows
      // replay as no-ops). In-app events carry no token and skip this.
      final pendingToken = event.token;
      if (pendingToken != null) {
        if (failedIds.isEmpty) {
          await _notificationService.acknowledgeBulkAction(pendingToken);
        } else {
          _logger.w(
            'DownloadBloc: Retaining bulk intent $pendingToken for retry '
            '(${failedIds.length}/${targets.length} failed): $failedIds',
          );
        }
      }

      add(const DownloadRefreshEvent());
      if (event.action == BulkAction.resumeAll) await _processQueue();

      _logger.i('DownloadBloc: Bulk action ${event.action} completed');
    } catch (e, stackTrace) {
      _logger.e(
        'DownloadBloc: Error in bulk action ${event.action}',
        error: e,
        stackTrace: stackTrace,
      );
      emit(
        DownloadError(
          message: _getLocalizedString(
            (l10n) => l10n.failedToPauseAllDownloads(e.toString()),
            'Bulk action failed: ${e.toString()}',
          ),
          errorType: _determineErrorType(e),
          previousState: currentState,
          stackTrace: stackTrace,
        ),
      );
    }
  }

  Future<void> _onSelectionAction(
    DownloadSelectionActionEvent event,
    Emitter<DownloadBlocState> emit,
  ) async {
    final currentState = state;
    if (currentState is! DownloadLoaded) return;

    try {
      _logger.i('DownloadBloc: Selection action ${event.action}');

      switch (event.action) {
        case SelectionAction.selectItem:
          if (event.contentId == null || event.isSelected == null) return;
          final updated = Set<String>.from(currentState.selectedItems);
          if (event.isSelected!) {
            updated.add(event.contentId!);
          } else {
            updated.remove(event.contentId!);
          }
          emit(
            currentState.copyWith(
              selectedItems: updated,
              lastUpdated: DateTime.now(),
            ),
          );

        case SelectionAction.selectAll:
          final allIds = currentState.downloads.map((d) => d.contentId).toSet();
          emit(
            currentState.copyWith(
              selectedItems: allIds,
              lastUpdated: DateTime.now(),
            ),
          );

        case SelectionAction.clearSelection:
          emit(
            currentState.copyWith(
              selectedItems: const {},
              lastUpdated: DateTime.now(),
            ),
          );

        case SelectionAction.toggleSelectionMode:
          emit(
            currentState.copyWith(
              isSelectionMode: !currentState.isSelectionMode,
              selectedItems: const {},
              lastUpdated: DateTime.now(),
            ),
          );
      }

      _logger.i('DownloadBloc: Selection action ${event.action} completed');
    } catch (e, stackTrace) {
      _logger.e(
        'DownloadBloc: Error in selection action',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> _onBulkDelete(
    DownloadBulkDeleteEvent event,
    Emitter<DownloadBlocState> emit,
  ) async {
    final currentState = state;
    if (currentState is! DownloadLoaded) return;

    try {
      _logger.i(
        'DownloadBloc: Starting bulk delete of ${event.contentIds.length} items',
      );

      emit(
        DownloadProcessing(
          downloads: currentState.downloads,
          settings: currentState.settings,
          operation: 'Deleting ${event.contentIds.length} downloads',
          lastUpdated: currentState.lastUpdated,
        ),
      );

      int successCount = 0;
      int failureCount = 0;
      final errors = <String>[];
      final total = event.contentIds.length;

      for (var index = 0; index < total; index++) {
        final contentId = event.contentIds[index];
        final download = currentState.getDownload(contentId);
        try {
          if (download?.isInProgress == true) {
            _cancelDownloadTask(contentId);
          }

          await _userDataRepository.deleteDownloadStatus(contentId);
          await _notificationService
              .cancelDownloadNotification(contentId)
              .catchError((e) {
                _logger.w(
                  'DownloadBloc: Failed to cancel download notification: $e',
                );
              });
          await _downloadContentUseCase.deleteCall(
            contentId,
            dirPath: _resolveDeleteDirPath(
              download,
              contentId,
              currentState.settings,
            ),
          );

          ContentDownloadCache.invalidateCache(contentId);

          // 🐛 FIX Bug B: Invalidate OfflineContentManager cache for each deleted item
          try {
            getIt<OfflineContentManager>().invalidateCacheFor(contentId);
          } catch (e) {
            _logger.e('Cache invalidation failed for $contentId', error: e);
          }

          successCount++;
          _logger.d('DownloadBloc: Successfully deleted $contentId');
        } catch (e) {
          failureCount++;
          errors.add('$contentId: $e');
          _logger.w('DownloadBloc: Failed to delete $contentId: $e');
        }

        final progress = index + 1;
        await _notificationService
            .showTaskProgress(
              id: DownloadBloc._deleteTaskNotificationId,
              title: _notificationService.localize(
                'notifDeleteTitle',
                fallback: 'Deleting download',
              ),
              speech: _notificationService.localize(
                'notifDeleteBulkSpeech',
                args: {
                  'current': progress.toString(),
                  'total': total.toString(),
                },
                fallback: '🐾 Kuron: Removing $progress of $total items...',
              ),
              meta: '$progress/$total',
              progress: progress,
              max: total,
              indeterminate: false,
            )
            .catchError((Object error) {
              _logger.w(
                'DownloadBloc: Failed to show bulk delete progress notification: $error',
              );
            });
      }

      final updatedDownloads = currentState.downloads
          .where((d) => !event.contentIds.contains(d.contentId))
          .toList();

      emit(
        DownloadLoaded(
          downloads: updatedDownloads,
          settings: currentState.settings,
          isSelectionMode: false,
          selectedItems: const {},
          lastUpdated: DateTime.now(),
        ),
      );

      _logger.i(
        'DownloadBloc: Bulk delete completed. Success: $successCount, Failures: $failureCount',
      );
      _updateDownloadGroupNotification();

      add(const DownloadRefreshEvent());

      if (errors.isNotEmpty) {
        throw BulkDeleteException(
          'Bulk delete completed with $failureCount failures: ${errors.join(', ')}',
        );
      }

      await _notificationService
          .showTaskCompleted(
            id: DownloadBloc._deleteTaskNotificationId,
            title: _notificationService.localize(
              'notifDeleteCompletedTitle',
              fallback: 'Delete complete',
            ),
            speech: _notificationService.localize(
              'notifDeleteCompletedBulk',
              args: {'count': successCount.toString()},
              fallback: '🐾 Kuron: Removed $successCount items ✨',
            ),
            meta: successCount.toString(),
            autoCancelAfter: const Duration(seconds: 4),
          )
          .catchError((Object error) {
            _logger.w(
              'DownloadBloc: Failed to show bulk delete completion notification: $error',
            );
          });
    } catch (e, stackTrace) {
      _logger.e(
        'DownloadBloc: Error during bulk delete',
        error: e,
        stackTrace: stackTrace,
      );
      await _notificationService
          .showTaskError(
            id: DownloadBloc._deleteTaskNotificationId,
            title: _notificationService.localize(
              'notifDeleteFailedTitle',
              fallback: 'Delete failed',
            ),
            speech: _notificationService.localize(
              'notifDeleteFailedTitle',
              fallback: 'Delete failed',
            ),
            meta: e.toString(),
            autoCancelAfter: const Duration(seconds: 6),
          )
          .catchError((Object error) {
            _logger.w(
              'DownloadBloc: Failed to show bulk delete error notification: $error',
            );
          });

      emit(
        DownloadError(
          message: _getLocalizedString(
            (l10n) => l10n.failedToRemoveDownload(e.toString()),
            'Bulk delete failed: ${e.toString()}',
          ),
          errorType: _determineErrorType(e),
          previousState: currentState,
          stackTrace: stackTrace,
        ),
      );
    }
  }
}
