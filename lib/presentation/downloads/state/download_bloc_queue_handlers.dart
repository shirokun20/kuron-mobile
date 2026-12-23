part of 'download_bloc.dart';

extension DownloadQueueHandlers on DownloadBloc {
  /// Runs [op] after every previously serialized pause/resume/exit op.
  /// Errors reach the caller's future; the tail itself never fails, so one
  /// bad op cannot wedge the chain.
  Future<T> _runSerialized<T>(Future<T> Function() op) {
    final result = _pauseResumeTail.then((_) => op());
    _pauseResumeTail = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return result;
  }

  /// Latest usable [DownloadLoaded] rows/settings right now: the live
  /// state when loaded, or the snapshot carried by a [DownloadError].
  /// Lets pause/resume/exit decisions proceed reliably (instead of
  /// dropping) when a concurrent handler flipped the bloc to error.
  DownloadLoaded? _latestLoadedState() {
    final s = state;
    if (s is DownloadLoaded) return s;
    if (s is DownloadError) return s.previousState;
    return null;
  }

  bool _isTerminalDownload(DownloadStatus d) =>
      d.state == DownloadState.completed ||
      d.state == DownloadState.failed ||
      d.state == DownloadState.cancelled;

  /// Authoritative DB row for [contentId], or null when unavailable
  /// (repo error / no such row). Committed transitions (cancel/complete)
  /// land in the DB before any bloc state reflects them, so pause/resume
  /// decisions must consult it instead of trusting in-memory snapshots.
  Future<DownloadStatus?> _dbRowFor(String contentId) async {
    try {
      return await _userDataRepository.getDownloadStatus(contentId);
    } catch (_) {
      return null;
    }
  }

  /// Freshest of two rows for the same content ([b] is DB-authoritative):
  /// a DB-confirmed terminal status always wins over a stale in-memory
  /// row (even with more pages), and a DB paused status is preserved
  /// (only progress is merged, keeping max downloadedPages).
  DownloadStatus _fresherRow(DownloadStatus a, DownloadStatus b) {
    if (_isTerminalDownload(b)) return b;
    if (b.state == DownloadState.paused && !_isTerminalDownload(a)) {
      return a.downloadedPages > b.downloadedPages
          ? b.copyWith(downloadedPages: a.downloadedPages)
          : b;
    }
    return a.downloadedPages > b.downloadedPages ? a : b;
  }

  void _initReaderActiveListener(
    ValueNotifier<bool>? anyNotifier,
    ValueNotifier<bool>? onlineNotifier,
  ) {
    // No getIt fallback: in isolated unit tests the notifiers are simply
    // absent (null) and reader-blocking stays off.
    final ValueNotifier<bool>? resolvedAny = anyNotifier;
    final ValueNotifier<bool>? resolvedOnline = onlineNotifier;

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
    if (isClosed) return;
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
      // Decide inside the serialized chain: any pause op already in flight
      // finishes (and emits its paused state) before this read, so an
      // auto-paused download is never missed by the snapshot check.
      await _runSerialized(() async {
        if (isClosed) return;
        // Rows come from the DB (pause saves land there before any emit):
        // a concurrent DownloadError state must never drop eligible
        // resumes. Fall back to the latest valid bloc rows when the DB
        // read fails.
        List<DownloadStatus> rows;
        try {
          rows = await _loadAllDownloadsFromDb();
        } catch (_) {
          rows = _latestLoadedState()?.downloads ?? const [];
        }
        if (isClosed) return;
        for (final contentId in ids) {
          final download = rows
              .where((d) => d.contentId == contentId)
              .firstOrNull;
          // Only resume what is still paused — user may have cancelled/removed
          // it while the reader was open.
          if (download != null &&
              download.state == DownloadState.paused &&
              !isClosed) {
            add(DownloadResumeEvent(contentId));
          }
        }
        if (isClosed) return;
        // Ensure queued downloads start even if _readerAutoPaused was empty.
        await _processQueue();
      });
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

      final loadedSettings = DownloadSettings(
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
      // Merge whenever live fields were recorded — NOT gated on a
      // version delta: an update that landed (and suspended on its
      // persistence) BEFORE init started already bumped the version, so
      // a version comparison would miss it and overwrite live values
      // with this stale snapshot.
      if (_liveSettingsFields.isEmpty) {
        _settings = loadedSettings;
      } else {
        // Merge field-by-field so neither the touched live values nor
        // unrelated persisted settings are discarded.
        final live = _settings;
        _settings = loadedSettings.copyWith(
          maxConcurrentDownloads:
              _liveSettingsFields.contains('maxConcurrentDownloads')
              ? live.maxConcurrentDownloads
              : null,
          imageQuality: _liveSettingsFields.contains('imageQuality')
              ? live.imageQuality
              : null,
          autoRetry: _liveSettingsFields.contains('autoRetry')
              ? live.autoRetry
              : null,
          retryAttempts: _liveSettingsFields.contains('retryAttempts')
              ? live.retryAttempts
              : null,
          retryDelay: _liveSettingsFields.contains('retryDelay')
              ? live.retryDelay
              : null,
          timeoutDuration: _liveSettingsFields.contains('timeoutDuration')
              ? live.timeoutDuration
              : null,
          enableNotifications:
              _liveSettingsFields.contains('enableNotifications')
              ? live.enableNotifications
              : null,
          wifiOnly: _liveSettingsFields.contains('wifiOnly')
              ? live.wifiOnly
              : null,
          customStorageRoot: _liveSettingsFields.contains('customStorageRoot')
              ? live.customStorageRoot
              : null,
          clearCustomStorageRoot:
              _liveSettingsFields.contains('customStorageRoot') &&
              live.customStorageRoot == null,
          pauseOnOnlineReaderOnly:
              _liveSettingsFields.contains('pauseOnOnlineReaderOnly')
              ? live.pauseOnOnlineReaderOnly
              : null,
        );
        _liveSettingsFields.clear();
      }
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

      if (isClosed) return;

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

      if (isVideoDownloadEntry(download) &&
          download.downloadPath != null &&
          download.downloadPath!.trim().isNotEmpty) {
        await deleteVideoLocalUri(download.downloadPath!);
      }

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
        _offlineContentManager.invalidateCacheFor(event.contentId);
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
    final settingsVersionAtRead = _settingsVersion;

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

      final downloads = await _loadAllDownloadsFromDb();

      // Settings merged from the LATEST published settings, never copied
      // back wholesale into live _settings (a stale published snapshot
      // must not clobber live fields). If a live settings update landed
      // while this handler awaited (version moved), the published
      // settings already carry it — overlaying the root read above would
      // replay a pre-update value (e.g. revert a clearCustomStorageRoot
      // reset), so publish the latest settings verbatim instead.
      final latestLoaded = _latestLoadedState();
      final baseSettings = latestLoaded?.settings ?? _settings;
      final settingsTouched = _settingsVersion != settingsVersionAtRead;
      final mergedSettings = settingsTouched
          ? baseSettings
          : baseSettings.copyWith(
              customStorageRoot: customRoot,
              clearCustomStorageRoot: customRoot == null,
            );
      if (!settingsTouched) {
        // Root-only overlay on live _settings; every other live field
        // (possibly newer than the published snapshot) stays untouched.
        _settings = _settings.copyWith(
          customStorageRoot: customRoot,
          clearCustomStorageRoot: customRoot == null,
        );
      }

      final emitBase = latestLoaded ?? currentState;
      if (emitBase is DownloadLoaded) {
        emit(
          emitBase.copyWith(
            downloads: downloads,
            settings: mergedSettings,
            lastUpdated: DateTime.now(),
          ),
        );
      } else {
        emit(
          DownloadLoaded(
            downloads: downloads,
            settings: mergedSettings,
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

          if (download != null &&
              isVideoDownloadEntry(download) &&
              download.downloadPath != null &&
              download.downloadPath!.trim().isNotEmpty) {
            await deleteVideoLocalUri(download.downloadPath!);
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
            _offlineContentManager.invalidateCacheFor(contentId);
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
