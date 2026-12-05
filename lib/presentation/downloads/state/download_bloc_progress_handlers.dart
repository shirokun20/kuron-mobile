part of 'download_bloc.dart';

extension _DownloadProgressHandlers on DownloadBloc {
  /// Starts the periodic DB-flush timer only when saves are queued.
  /// No-op when nothing is pending or a timer already runs.
  void _ensureFlushTimer() {
    if (_pendingDbSave.isEmpty || _dbFlushTimer != null) return;
    _dbFlushTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => _flushPendingDbSaves(),
    );
  }

  /// Stops the flush timer once the queue drains so idle has zero tickers.
  void _cancelFlushTimerIfIdle() {
    if (_pendingDbSave.isEmpty) {
      _dbFlushTimer?.cancel();
      _dbFlushTimer = null;
    }
  }

  void _initializeProgressStream() {
    _progressSubscription = _downloadManager.progressStream.listen(
      (update) {
        if (kDebugMode) {
          _logger.d('DownloadBloc: Received progress update: $update');
        }

        if (update.downloadedPages == -1) {
          _lastProgressEmit.remove(update.contentId);
          _activeImages.remove(update.contentId);
          if (update.totalPages == -1) {
            _logger.d(
              'DownloadBloc: Received completion event for ${update.contentId}',
            );
            add(
              DownloadCompletedEvent(
                update.contentId,
                failedPages: update.failedPages,
              ),
            );
          } else if (update.totalPages == -2) {
            _logger.w(
              'DownloadBloc: Received native failed event for ${update.contentId}',
            );
            add(
              DownloadNativeFailedEvent(
                update.contentId,
                error: 'Native download reported failure',
              ),
            );
          } else {
            _logger.w(
              'DownloadBloc: Ignored unknown terminal marker for ${update.contentId}: ${update.totalPages}',
            );
          }
        } else {
          final now = DateTime.now();
          final last = _lastProgressEmit[update.contentId];
          // Count-only repeats stay throttled; live in-flight transfers pass
          // through so a long final image still shows forward movement.
          if (!update.hasActiveTransfer &&
              last != null &&
              now.difference(last) < DownloadBloc._progressEmitInterval) {
            return;
          }
          _lastProgressEmit[update.contentId] = now;
          add(
            DownloadProgressUpdateEvent(
              contentId: update.contentId,
              downloadedPages: update.downloadedPages,
              totalPages: update.totalPages,
              downloadSpeed: update.downloadSpeed,
              estimatedTimeRemaining: update.estimatedTimeRemaining,
              activePage: update.activePage,
              activeBytes: update.activeBytes,
              activeTotal: update.activeTotal,
            ),
          );
        }
      },
      onError: (error) {
        _logger.e('DownloadBloc: Progress stream error: $error');
      },
    );

    // No permanent ticker here: the flush timer starts on demand via
    // _ensureFlushTimer() whenever saves are queued (see _onProgressUpdate).
    _logger.i('DownloadBloc: Progress stream subscription initialized');
  }

  Future<void> _flushPendingDbSaves() async {
    if (_pendingDbSave.isEmpty) {
      _cancelFlushTimerIfIdle();
      return;
    }
    final ids = List<String>.from(_pendingDbSave);
    _pendingDbSave.clear();
    for (final id in ids) {
      try {
        final currentState = state;
        if (currentState is DownloadLoaded) {
          final dl = currentState.downloads.firstWhere(
            (d) => d.contentId == id,
            orElse: () => throw Exception('pending save $id not found'),
          );
          await _userDataRepository.saveDownloadStatus(dl);
        }
      } catch (e) {
        _logger.w('DownloadBloc: flush save failed for $id: $e');
      }
    }
    // Queue drained by this flush: stop the ticker until new saves queue.
    _cancelFlushTimerIfIdle();
  }

  /// Syncs the in-flight image snapshot for [event]. Returns true when the
  /// visible activity changed. Completed counts are never derived from this.
  bool _syncActiveImage(DownloadProgressUpdateEvent event) {
    if (!event.hasActiveTransfer) {
      return _activeImages.remove(event.contentId) != null;
    }
    final candidate = _ActiveImageProgress(
      page: event.activePage,
      bytes: event.activeBytes,
      total: event.activeTotal,
    );
    final prev = _activeImages[event.contentId];
    if (prev == candidate) return false;
    _activeImages[event.contentId] = candidate;
    return true;
  }

  /// Human-readable in-flight activity, e.g. `Page 20 · 62%` (known length)
  /// or `Page 20 · downloading…` (unknown length). Null when idle.
  String? _activityTextFor(String contentId) {
    final active = _activeImages[contentId];
    if (active == null) return null;
    if (active.total > 0) {
      final pct = (active.bytes * 100 / active.total).clamp(0, 100).round();
      return 'Page ${active.page} · $pct%';
    }
    return 'Page ${active.page} · downloading…';
  }

  /// Refreshes the notification tray with the latest in-flight activity.
  /// Throttled like count updates; clears nothing and writes nothing to DB.
  void _refreshActiveNotification() {
    final now = DateTime.now();
    if (now.difference(_lastNotifUpdate) < DownloadBloc._notifThrottle) return;
    _lastNotifUpdate = now;
    _updateDownloadGroupNotification();
  }

  Future<void> _onProgressUpdate(
    DownloadProgressUpdateEvent event,
    Emitter<DownloadBlocState> emit,
  ) async {
    final cs = state;
    if (cs is! DownloadLoaded && cs is! DownloadProcessing) return;

    final dl = cs.downloads;
    final idx = dl.indexWhere((d) => d.contentId == event.contentId);
    if (idx == -1) return;

    final cur = dl[idx];
    // Queue mutation wins over late observations: the native worker is
    // cancelled on pause, so any trailing progress for a paused row is
    // stale. Drop it (and any resurrected in-flight snapshot) instead of
    // letting partial bytes advance the persisted completed count.
    if (cur.state == DownloadState.paused) {
      _activeImages.remove(event.contentId);
      return;
    }
    if (event.downloadedPages < cur.downloadedPages &&
        event.downloadedPages >= 0) {
      _logger.w(
        'DownloadBloc: Ignoring regressive progress for ${event.contentId}',
      );
      return;
    }
    // In-flight-only movement (same completed count, e.g. a long final image
    // still streaming, possibly restarted after pause/resume): never touches
    // state or the DB, only refreshes the visible activity signal.
    final inFlightChanged = _syncActiveImage(event);
    if (event.downloadedPages == cur.downloadedPages) {
      if (inFlightChanged && cur.state == DownloadState.downloading) {
        _refreshActiveNotification();
      }
      return;
    }

    final targetState = cur.state == DownloadState.queued
        ? DownloadState.downloading
        : cur.state;

    final effectiveTotal = event.totalPages > 0
        ? event.totalPages
        : cur.totalPages;

    final updated = cur.copyWith(
      state: targetState,
      downloadedPages: event.downloadedPages,
      totalPages: effectiveTotal,
      speed: event.downloadSpeed,
    );

    final newDownloads = [...dl]..[idx] = updated;
    emit(
      DownloadLoaded(
        downloads: newDownloads,
        settings: cs is DownloadLoaded
            ? cs.settings
            : (cs as DownloadProcessing).settings,
        lastUpdated: DateTime.now(),
      ),
    );

    // Batch DB save
    final isTerminal = updated.downloadedPages >= updated.totalPages;
    if (isTerminal) {
      await _userDataRepository
          .saveDownloadStatus(updated)
          .catchError(
            (e) => _logger.w('DownloadBloc: Failed to save progress: $e'),
          );
      _pendingDbSave.remove(event.contentId);
    } else {
      final skip = (_dbSaveSkipCount[event.contentId] ?? 0) + 1;
      _dbSaveSkipCount[event.contentId] = skip;
      if (skip >= DownloadBloc._kDbSaveInterval) {
        _dbSaveSkipCount[event.contentId] = 0;
        await _userDataRepository
            .saveDownloadStatus(updated)
            .catchError(
              (e) => _logger.w('DownloadBloc: Failed to save progress: $e'),
            );
        _pendingDbSave.remove(event.contentId);
      } else {
        _pendingDbSave.add(event.contentId);
        _ensureFlushTimer();
      }
    }

    // Throttle notification update to max 1 per 300ms (platform channel is expensive)
    final now = DateTime.now();
    if (now.difference(_lastNotifUpdate) >= DownloadBloc._notifThrottle) {
      _lastNotifUpdate = now;
      _updateDownloadGroupNotification();
    }

    _logger.d(
      'DownloadBloc: Progress ${event.contentId}: ${event.downloadedPages}/${event.totalPages}',
    );
  }

  void _updateDownloadGroupNotification() {
    final cs = state;
    if (cs is! DownloadLoaded) return;
    if (!cs.settings.enableNotifications) {
      _notificationService.cancelDownloadGroup();
      return;
    }
    final active = cs.downloads
        .where((d) => d.state == DownloadState.downloading)
        .toList();
    if (active.isEmpty) {
      // Group lifecycle: when everything actionable is paused, keep the
      // group card in paused state (Resume All) instead of dismissing it.
      final paused = cs.downloads
          .where((d) => d.state == DownloadState.paused)
          .toList();
      if (paused.isNotEmpty && _sessionCompletedCount == 0) {
        final total = paused.fold<int>(0, (s, d) => s + d.totalPages);
        final done = paused.fold<int>(0, (s, d) => s + d.downloadedPages);
        final pct = total > 0 ? (done / total * 100).round() : 0;
        final queued = cs.downloads
            .where((d) => d.state == DownloadState.queued)
            .toList();
        _notificationService.updateDownloadGroupProgress(
          activeCount: 0,
          totalProgress: pct,
          pausedCount: paused.length,
          status: 'paused',
          activeTitle: '${paused.length} paused — tap Resume All',
          queuePages: done,
          queueTotalPages: total,
          upNextText: queued.isNotEmpty
              ? 'Up next: ${queued.take(2).map((q) => q.title ?? q.contentId).join(' • ')}'
              : '',
        );
        return;
      }
      if (_sessionCompletedCount == 0) {
        _notificationService.cancelDownloadGroup();
      }
      return;
    }
    if (active.length == 1) {
      // Single active download: cancel the redundant group notification (777778)
      // and update the rich per-content notification with title & action buttons.
      _notificationService.cancelDownloadGroup();
      final dl = active.first;
      final progress = dl.progressPercentage.round();
      final speedText = _formatSpeedForNotif(dl.speed);
      _notificationService.updateDownloadProgress(
        contentId: dl.contentId,
        progress: progress,
        title: dl.title ?? dl.contentId,
        isPaused: false,
        pagesPacked: dl.downloadedPages,
        totalPages: dl.totalPages,
        speedText: speedText,
        activityText: _activityTextFor(dl.contentId),
      );
      return;
    }

    // Multiple active downloads (>1): cancel per-content notifications to avoid
    // tray spam and show one aggregated group notification.
    for (final dl in active) {
      _notificationService.cancelDownloadNotification(dl.contentId);
    }
    final total = active.fold<int>(0, (s, d) => s + d.totalPages);
    final done = active.fold<int>(0, (s, d) => s + d.downloadedPages);
    final pct = total > 0 ? (done / total * 100).round() : 0;
    final speed = active.fold<double>(0, (s, d) => s + d.speed);
    final speedText = _formatSpeedForNotif(speed);
    final activeChapter = active.first;
    final queued = cs.downloads
        .where((d) => d.state == DownloadState.queued)
        .toList();
    final upNextText = queued.isNotEmpty
        ? 'Up next: ${queued.take(2).map((q) => q.title ?? q.contentId).join(' • ')}'
        : (active.length > 1
              ? 'Up next: ${active.skip(1).take(2).map((a) => a.title ?? a.contentId).join(' • ')}'
              : '');

    _notificationService.updateDownloadGroupProgress(
      activeCount: active.length,
      totalProgress: pct,
      speedText: speedText,
      activeTitle:
          '[Active 1/${active.length}] ${activeChapter.title ?? activeChapter.contentId}',
      queuePages: done,
      queueTotalPages: total,
      upNextText: upNextText,
    );
  }

  String _formatSpeedForNotif(double speed) {
    if (speed <= 0) return '';
    const units = ['B/s', 'KB/s', 'MB/s', 'GB/s'];
    var v = speed;
    var i = 0;
    while (v >= 1024 && i < units.length - 1) {
      v /= 1024;
      i++;
    }
    return '${v.toStringAsFixed(1)} ${units[i]}';
  }

  void _notifyAllDownloadsComplete() {
    final cs = state;
    if (cs is! DownloadLoaded) return;
    final hasRemaining = cs.downloads.any(
      (d) =>
          d.state == DownloadState.downloading ||
          d.state == DownloadState.queued,
    );
    if (!hasRemaining && _sessionCompletedCount > 0) {
      if (_sessionCompletedCount > 1) {
        _notificationService.showDownloadGroupCompleted(
          _sessionCompletedCount,
          titles: List.unmodifiable(_sessionCompletedTitles),
        );
      }
      _sessionCompletedCount = 0;
      _sessionCompletedTitles.clear();
    }
  }

  Future<void> _onCompleted(
    DownloadCompletedEvent event,
    Emitter<DownloadBlocState> emit,
  ) async {
    final currentState = state;

    // We need to be in a loaded state to process this, or at least have access to the lists
    // If state is not loaded, we might just want to refresh to get latest state from DB
    // But importantly, we MUST update the DB to say "completed" first.

    try {
      _logger.i('🎯 DownloadBloc: Handling completion for ${event.contentId}');
      _activeImages.remove(event.contentId);

      // We need to fetch current status to preserve other fields (like title, etc)
      // If we are in Loaded state, use that. Otherwise fetch from DB.

      DownloadStatus? currentDownload;

      if (currentState is DownloadLoaded) {
        currentDownload = currentState.getDownload(event.contentId);
        _logger.d('Found download in state: ${currentDownload != null}');
      }

      // If not found in state or state not loaded, fetch from DB
      if (currentDownload == null) {
        _logger.d('Fetching download from database...');
        currentDownload = await _userDataRepository.getDownloadStatus(
          event.contentId,
        );
      }

      if (currentDownload == null) {
        _logger.w(
          'DownloadBloc: Completing unknown download ${event.contentId}',
        );
        add(const DownloadRefreshEvent());
        return;
      }

      currentDownload = currentDownload.copyWith(
        downloadedPages: currentDownload.pagesToDownload,
        totalPages: currentDownload.totalPages > 0
            ? currentDownload.totalPages
            : currentDownload.pagesToDownload,
        state: DownloadState.completed,
      );

      int totalSize = currentDownload.fileSize;
      String? downloadPath = currentDownload.downloadPath;

      // FALLBACK: If downloadPath is missing or invalid, use smart lookup
      if (downloadPath == null ||
          downloadPath.isEmpty ||
          !await File(downloadPath).parent.exists()) {
        _logger.w('⚠️ Download path missing or invalid, using smart lookup');
        try {
          downloadPath = await DownloadStorageUtils.getContentDirectory(
            event.contentId,
            sourceId: currentDownload.sourceId,
          );
          _logger.i('✅ Resolved path via smart lookup: $downloadPath');
        } catch (e) {
          _logger.e('Failed to resolve path via smart lookup', error: e);
        }
      }

      if (downloadPath != null && downloadPath.isNotEmpty) {
        String currentPath = downloadPath;
        _logger.d('Calculating file size for path: $currentPath');

        // Try multiple times with delays in case filesystem is still syncing
        for (int attempt = 1; attempt <= 3; attempt++) {
          try {
            final dir = Directory(currentPath);
            if (!await dir.exists()) {
              _logger.w(
                'Directory does not exist (attempt $attempt): $currentPath',
              );

              // LAST RESORT: Try to find ANY valid directory for this content
              // This handles cases where downloadPath might point to "images" subdir or parent
              final smartPath = await DownloadStorageUtils.getContentDirectory(
                event.contentId,
                sourceId: currentDownload.sourceId,
              );

              if (await Directory(smartPath).exists()) {
                currentPath = smartPath; // Update checks to use this valid path
                downloadPath = smartPath; // Update main variable too
                _logger.i(
                  'Found valid directory via smart lookup recovery: $smartPath',
                );
                // Don't continue, just let the next lines use this new path
              } else {
                if (attempt < 3) {
                  await Future.delayed(Duration(milliseconds: 500 * attempt));
                  continue;
                }
              }
            }

            // Double check existence after potential recovery
            if (await Directory(currentPath).exists()) {
              totalSize = await DownloadStorageUtils.getDirectorySize(
                Directory(currentPath),
              );
              _logger.i(
                '💾 Calculated final size for ${event.contentId}: ${DownloadStorageUtils.formatBytes(totalSize)} ($totalSize bytes)',
              );
              break; // Success
            }
          } catch (e) {
            _logger.w('Failed to calculate size (attempt $attempt/3): $e');
            if (attempt < 3) {
              await Future.delayed(Duration(milliseconds: 500 * attempt));
            }
          }
        }
      } else {
        _logger.e(
          '❌ Cannot calculate file size: downloadPath is null or empty',
        );
      }

      final downloadedImagesCount = await _countDownloadedImages(
        contentId: event.contentId,
        sourceId: currentDownload.sourceId,
        downloadPath: downloadPath,
      );
      final hasPathHint =
          (downloadPath != null && downloadPath.isNotEmpty) ||
          (currentDownload.downloadPath != null &&
              currentDownload.downloadPath!.isNotEmpty);
      if (hasPathHint && downloadedImagesCount <= 0) {
        _logger.e(
          '❌ DownloadBloc: Native completion arrived but no image files were found '
          'for ${event.contentId}. Marking as failed.',
        );
        await _handleDownloadFailure(
          event.contentId,
          'Native download completed without saved image files',
          null,
          emit,
        );
        add(const DownloadRefreshEvent());
        return;
      }

      // Partial success: the worker finished but some pages could not be
      // downloaded (e.g. corrupt image or 404 on a single page). Allow the
      // download to complete at 100% with the skipped pages recorded in
      // metadata.json instead of blocking/pausing at ~90% in a retry loop.
      final workerFailedPages = event.failedPages;
      if (workerFailedPages.isNotEmpty) {
        _logger.w(
          'DownloadBloc: Completed ${event.contentId} with ${workerFailedPages.length} skipped page(s): ${workerFailedPages.join(", ")}',
        );
      }

      try {
        await _offlineContentManager
            .reconcileChapterMetadataForCompletedDownload(
              contentId: event.contentId,
              contentPath: downloadPath,
            );
      } catch (e) {
        _logger.w(
          'DownloadBloc: metadata reconciliation skipped for ${event.contentId}: $e',
        );
      }

      final completedDownload = DownloadStatus(
        contentId: currentDownload.contentId,
        state: DownloadState.completed,
        downloadedPages: downloadedImagesCount,
        totalPages: currentDownload.totalPages > 0
            ? currentDownload.totalPages
            : downloadedImagesCount,
        startTime: currentDownload.startTime,
        endTime: DateTime.now(),
        error: null,
        downloadPath: downloadPath, // Update path if retrieved
        fileSize: totalSize, // Save calculated size
        speed: currentDownload.speed,
        retryCount: currentDownload.retryCount,
        startPage: currentDownload.startPage,
        endPage: currentDownload.endPage,
        title: currentDownload.title,
        sourceId: currentDownload.sourceId,
        coverUrl: currentDownload.coverUrl,
      );

      _logger.d('Saving completed download to database...');
      await _userDataRepository.saveDownloadStatus(completedDownload);
      _logger.i(
        '✅ Saved "completed" status to DB for ${event.contentId} with size: ${DownloadStorageUtils.formatBytes(totalSize)}',
      );

      _activeTasks.remove(event.contentId);
      _downloadManager.unregisterTask(event.contentId);
      _readerAutoPaused.remove(event.contentId);
      _logger.d('Removed ${event.contentId} from active tasks');

      if (currentState is DownloadLoaded) {
        final updatedDownloads = currentState.downloads
            .map((d) => d.contentId == event.contentId ? completedDownload : d)
            .toList();

        emit(
          currentState.copyWith(
            downloads: updatedDownloads,
            lastUpdated: DateTime.now(),
          ),
        );
        _logger.d('Updated state with completed download');
      }

      final latestState = state;
      final notificationsEnabled =
          latestState is DownloadLoaded &&
          latestState.settings.enableNotifications;
      final hasMoreWork =
          latestState is DownloadLoaded &&
          latestState.downloads.any(
            (d) =>
                d.state == DownloadState.downloading ||
                d.state == DownloadState.queued,
          );
      final completedTitle = completedDownload.title ?? event.contentId;

      if (notificationsEnabled) {
        _sessionCompletedCount++;
        _sessionCompletedTitles.add(completedTitle);
        if (_sessionCompletedCount == 1 && !hasMoreWork) {
          // Single standalone download: show one rich card with Read Now,
          // no duplicate group summary notification.
          _logger.d('Showing completion notification for ${event.contentId}');
          await _notificationService
              .showDownloadCompleted(
                contentId: event.contentId,
                title: completedTitle,
                downloadPath: downloadPath ?? '',
              )
              .catchError((e) {
                _logger.w(
                  'DownloadBloc: Failed to show completion notification: $e',
                );
              });
          _sessionCompletedCount = 0;
          _sessionCompletedTitles.clear();
        } else {
          // Batch / multi-chapter download: clear per-item progress/complete
          // card and consolidate into one summary notification so Android
          // does not stack N identical cards.
          await _notificationService
              .cancelDownloadNotification(event.contentId)
              .catchError((e) {
                _logger.w(
                  'DownloadBloc: Failed to cancel per-item notification: $e',
                );
              });
          await _notificationService
              .showDownloadGroupCompleted(
                _sessionCompletedCount,
                titles: List.unmodifiable(_sessionCompletedTitles),
              )
              .catchError((e) {
                _logger.w(
                  'DownloadBloc: Failed to show group completion notification: $e',
                );
              });
        }
      } else {
        await _notificationService
            .cancelDownloadNotification(event.contentId)
            .catchError((e) {
              _logger.w(
                'DownloadBloc: Failed to cancel download notification: $e',
              );
            });
      }

      _updateDownloadGroupNotification();
      _notifyAllDownloadsComplete();

      _logger.d('Triggering refresh to sync offline content...');
      add(const DownloadRefreshEvent());

      await _processQueue();

      _logger.i('🎉 Completion handling finished for ${event.contentId}');
    } catch (e, stackTrace) {
      _logger.e(
        '❌ DownloadBloc: Error handling completion',
        error: e,
        stackTrace: stackTrace,
      );
      add(const DownloadRefreshEvent());
    }
  }

  Future<void> _onNativeFailed(
    DownloadNativeFailedEvent event,
    Emitter<DownloadBlocState> emit,
  ) async {
    _logger.e(
      'DownloadBloc: Native layer reported failure for ${event.contentId}',
    );
    await _handleDownloadFailure(
      event.contentId,
      event.error ?? 'Native download failed',
      null,
      emit,
    );
  }
}
