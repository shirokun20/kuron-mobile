part of 'download_bloc.dart';

extension _DownloadStartHandlers on DownloadBloc {
  Future<void> _onStart(
    DownloadStartEvent event,
    Emitter<DownloadBlocState> emit,
  ) async {
    final settingsVersionAtStart = _settingsVersion;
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

      // Never republish pre-reset settings captured at handler entry: if
      // settings changed while this handler awaited, emit the live ones.
      emit(
        currentState.copyWith(
          downloads: updatedDownloads,
          settings: _settingsVersion == settingsVersionAtStart
              ? currentState.settings
              : _settings,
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
          final backupFolderName =
              _remoteConfigService.appConfig?.storage?.folders?.backup ??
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
          final source = _contentSourceRegistry?.getSource(content.sourceId);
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
    final settingsVersionAtStart = _settingsVersion;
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
            settings: _settingsVersion == settingsVersionAtStart
                ? currentState.settings
                : _settings,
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
          settings: _settingsVersion == settingsVersionAtStart
              ? currentState.settings
              : _settings,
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
    final updatedDownload = await _runSerialized(
      () => _onPauseBody(event, emit),
    );
    if (updatedDownload == null) return;
    // Notification awaits stay OUTSIDE the serialized chain: slow platform
    // notification calls must not block queued pause/resume/exit decisions.
    final settings = _latestLoadedState()?.settings ?? _settings;
    if (settings.enableNotifications) {
      await _notificationService
          .updateDownloadProgress(
            contentId: event.contentId,
            progress: updatedDownload.progressPercentage.round(),
            title: updatedDownload.title ?? updatedDownload.contentId,
            isPaused: true,
          )
          .catchError((Object e) {
            _logger.w('DownloadBloc: Failed to update pause notification: $e');
          });
    }
    _updateDownloadGroupNotification();
  }

  Future<DownloadStatus?> _onPauseBody(
    DownloadPauseEvent event,
    Emitter<DownloadBlocState> emit,
  ) async {
    final currentState = _latestLoadedState();
    if (currentState == null) return null;

    // Stale auto-pause: entry queued this event, but the user exited before
    // it drained and the exit path already cleared the auto-paused set.
    // Executing it now would leave the download stuck paused with no resume
    // coming. User-initiated pauses (autoPaused=false) are never dropped.
    if (event.autoPaused && !_readerAutoPaused.contains(event.contentId)) {
      _logger.i(
        'DownloadBloc: Dropping stale auto-pause for ${event.contentId}',
      );
      return null;
    }

    try {
      _logger.i('DownloadBloc: Pausing download for ${event.contentId}');

      final download = currentState.downloads
          .where((d) => d.contentId == event.contentId)
          .firstOrNull;

      if (download == null || !download.canPause) {
        _logger.w('DownloadBloc: Cannot pause download: ${event.contentId}');
        return null;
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

      // Re-read the target row from the LATEST state AND the authoritative
      // DB row: concurrent progress must survive, and a committed cancel/
      // terminal transition in DB must never be overwritten back to
      // paused by a stale in-memory snapshot.
      final dbRow = await _dbRowFor(event.contentId);
      if (isClosed || emit.isDone) return null;
      final stateRow =
          _latestLoadedState()?.downloads
              .where((d) => d.contentId == event.contentId)
              .firstOrNull ??
          download;
      final fresh = dbRow != null ? _fresherRow(stateRow, dbRow) : stateRow;
      if (_isTerminalDownload(fresh)) {
        _logger.i(
          'DownloadBloc: Skipping pause overwrite for terminal ${event.contentId} (${fresh.state})',
        );
        return null;
      }

      final updatedDownload = fresh.copyWith(
        state: DownloadState.paused,
        endTime: DateTime.now(),
      );

      await _userDataRepository.saveDownloadStatus(updatedDownload);
      if (isClosed || emit.isDone) return updatedDownload;

      // Emit the paused state from the LATEST bloc state right away instead
      // of relying only on the async DownloadRefreshEvent reload (storage
      // settings + DB hops). The reader-exit snapshot check reads bloc
      // state; refresh-only visibility raced it and dropped resumes. The
      // emitted row is rebuilt from the emit-time row so concurrent
      // progress landed during the save await is preserved, and a
      // terminal row is never overwritten. If that newer progress is not
      // in the just-saved row, persist the merged row first so DB and
      // displayed state never diverge.
      var persistedDownload = updatedDownload;
      final latestLoaded = _latestLoadedState();
      if (latestLoaded != null && !emit.isDone) {
        final emitRow = latestLoaded.downloads
            .where((d) => d.contentId == event.contentId)
            .firstOrNull;
        if (emitRow != null && !_isTerminalDownload(emitRow)) {
          // Monotonic: only re-persist when emit-time progress is strictly
          // greater than what was saved; never re-persist lower progress.
          final merged = _fresherRow(emitRow, updatedDownload);
          if (merged.downloadedPages > updatedDownload.downloadedPages) {
            await _userDataRepository.saveDownloadStatus(merged);
            persistedDownload = merged;
            if (isClosed || emit.isDone) return persistedDownload;
          }
          // Re-read latest state AFTER the correction write so unrelated
          // concurrent updates landing during that await are not reverted
          // by emitting a captured snapshot. Revalidate the refreshed
          // target row: terminal rows are left alone, and newer progress
          // landed during the correction write is preserved.
          final emitBase = _latestLoadedState();
          if (emitBase != null && !emit.isDone) {
            final refreshedRow = emitBase.downloads
                .where((d) => d.contentId == event.contentId)
                .firstOrNull;
            if (refreshedRow == null || !_isTerminalDownload(refreshedRow)) {
              final toEmit =
                  refreshedRow != null &&
                      refreshedRow.downloadedPages > merged.downloadedPages
                  ? merged.copyWith(
                      downloadedPages: refreshedRow.downloadedPages,
                    )
                  : merged;
              emit(
                emitBase.copyWith(
                  downloads: emitBase.downloads.map((d) {
                    return d.contentId == event.contentId ? toEmit : d;
                  }).toList(),
                  lastUpdated: DateTime.now(),
                ),
              );
            }
          }
        }
      }

      if (isClosed || emit.isDone) return persistedDownload;
      add(const DownloadRefreshEvent());

      _logger.i('DownloadBloc: Paused download for ${event.contentId}');
      return persistedDownload;
    } catch (e, stackTrace) {
      _logger.e(
        'DownloadBloc: Error pausing download',
        error: e,
        stackTrace: stackTrace,
      );
      if (!emit.isDone) {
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
      return null;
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
    final updatedDownload = await _runSerialized(
      () => _onResumeBody(event, emit),
    );
    if (updatedDownload == null) return;
    // Notification awaits stay OUTSIDE the serialized chain (see _onPause).
    final settings = _latestLoadedState()?.settings ?? _settings;
    if (settings.enableNotifications) {
      await _notificationService
          .updateDownloadProgress(
            contentId: event.contentId,
            progress: updatedDownload.progressPercentage.round(),
            title: updatedDownload.title ?? updatedDownload.contentId,
            isPaused: false, // Resume means no longer paused
          )
          .catchError((Object e) {
            _logger.w('DownloadBloc: Failed to update resume notification: $e');
          });
    }
    _updateDownloadGroupNotification();
  }

  Future<DownloadStatus?> _onResumeBody(
    DownloadResumeEvent event,
    Emitter<DownloadBlocState> emit,
  ) async {
    final currentState = _latestLoadedState();

    try {
      _logger.i('DownloadBloc: Resuming download for ${event.contentId}');

      // Resolve rows reliably even when a concurrent handler flipped the
      // bloc to DownloadError: latest valid bloc rows first, DB rows when
      // no valid snapshot exists at all. The DB row (when available) is
      // authoritative over a stale DownloadError.previousState snapshot —
      // reader exit already confirmed the pause via DB, so the resumable
      // decision and progress must come from the freshest of the two.
      var rows = currentState?.downloads ?? const <DownloadStatus>[];
      if (currentState == null) {
        try {
          rows = await _loadAllDownloadsFromDb();
        } catch (_) {
          return null;
        }
      }
      if (isClosed || emit.isDone) return null;

      final stateRow = rows
          .where((d) => d.contentId == event.contentId)
          .firstOrNull;
      final dbRow = await _dbRowFor(event.contentId);
      if (isClosed || emit.isDone) return null;
      final download = stateRow != null && dbRow != null
          ? _fresherRow(stateRow, dbRow)
          : (dbRow ?? stateRow);

      if (download == null || download.state != DownloadState.paused) {
        _logger.w('DownloadBloc: Cannot resume download: ${event.contentId}');
        return null;
      }

      final task = _activeTasks[event.contentId];
      if (task != null) {
        task.resume();
        _logger.i('DownloadBloc: Resumed task for ${event.contentId}');
      }
      // Clears per-contentId pause bookkeeping; the re-queued native worker
      // skips already-downloaded pages (no duplicate worker, no re-download).
      _downloadManager.resumeDownload(event.contentId);

      // Build the resumed row from the FRESHEST available row so concurrent
      // progress survives; never overwrite a concurrent terminal state.
      DownloadStatus resumeRowFrom(DownloadStatus r) => DownloadStatus(
        contentId: r.contentId,
        state: DownloadState.queued,
        downloadedPages: r.downloadedPages,
        totalPages: r.totalPages,
        startTime: DateTime.now(),
        endTime: null, // Clear end time
        error: null,
        downloadPath: r.downloadPath,
        fileSize: r.fileSize,
        speed: r.speed,
        retryCount: r.retryCount,
        startPage: r.startPage,
        endPage: r.endPage,
        title: r.title,
        sourceId: r.sourceId,
        coverUrl: r.coverUrl,
      );

      // `download` above is already the freshest state/DB row (no await
      // since it was resolved, so in-memory state cannot have moved).
      final fresh = download;
      if (_isTerminalDownload(fresh)) {
        _logger.i(
          'DownloadBloc: Skipping resume overwrite for terminal ${event.contentId} (${fresh.state})',
        );
        return null;
      }

      final updatedDownload = resumeRowFrom(fresh);

      await _userDataRepository.saveDownloadStatus(updatedDownload);
      if (isClosed || emit.isDone) return updatedDownload;

      // Emit from the latest state at emit time, rebuilt from the
      // freshest emit-time row (progress landed during the save await
      // survives; terminal rows are never overwritten). Persist the
      // merged row first when it carries progress the save dropped, so
      // DB and displayed state stay consistent.
      var persistedDownload = updatedDownload;
      if (!emit.isDone) {
        final latestLoaded = _latestLoadedState();
        if (latestLoaded != null) {
          final emitRow = latestLoaded.downloads
              .where((d) => d.contentId == event.contentId)
              .firstOrNull;
          if (emitRow != null && !_isTerminalDownload(emitRow)) {
            final merged = resumeRowFrom(_fresherRow(emitRow, download));
            // Monotonic: only re-persist strictly greater progress.
            if (merged.downloadedPages > updatedDownload.downloadedPages) {
              await _userDataRepository.saveDownloadStatus(merged);
              persistedDownload = merged;
              if (isClosed || emit.isDone) return persistedDownload;
            }
            // Re-read latest state AFTER the correction write before
            // emitting, so concurrent updates are not reverted. Revalidate
            // the refreshed target row: terminal rows are left alone, and
            // newer progress landed during the correction write is kept.
            final emitBase = _latestLoadedState();
            if (emitBase != null && !emit.isDone) {
              final refreshedRow = emitBase.downloads
                  .where((d) => d.contentId == event.contentId)
                  .firstOrNull;
              if (refreshedRow == null || !_isTerminalDownload(refreshedRow)) {
                final toEmit =
                    refreshedRow != null &&
                        refreshedRow.downloadedPages > merged.downloadedPages
                    ? merged.copyWith(
                        downloadedPages: refreshedRow.downloadedPages,
                      )
                    : merged;
                emit(
                  emitBase.copyWith(
                    downloads: emitBase.downloads.map((d) {
                      return d.contentId == event.contentId ? toEmit : d;
                    }).toList(),
                    lastUpdated: DateTime.now(),
                  ),
                );
              }
            }
          }
        } else {
          emit(
            DownloadLoaded(
              downloads: rows.map((d) {
                return d.contentId == event.contentId ? resumeRowFrom(d) : d;
              }).toList(),
              settings: _settings,
              lastUpdated: DateTime.now(),
            ),
          );
        }
      }

      if (isClosed) return persistedDownload;
      await _processQueue();

      _logger.i('DownloadBloc: Resumed download for ${event.contentId}');
      return persistedDownload;
    } catch (e, stackTrace) {
      _logger.e(
        'DownloadBloc: Error resuming download',
        error: e,
        stackTrace: stackTrace,
      );
      if (!emit.isDone) {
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
      return null;
    }
  }
}
