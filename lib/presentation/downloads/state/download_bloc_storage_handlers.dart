part of 'download_bloc.dart';

extension _DownloadStorageHandlers on DownloadBloc {
  String _generateFallbackUrl(String? sourceId, String contentId) {
    try {
      if (sourceId != null && sourceId.isNotEmpty) {
        final preferChapterPattern = contentId.contains('chapter');
        final normalizedContentId = _normalizeDetailContentId(
          sourceId: sourceId,
          contentId: contentId,
        );
        final targetContentId = preferChapterPattern
            ? contentId
            : normalizedContentId;
        final configDrivenUrl = SourceUrlResolver.buildContentUrl(
          remoteConfigService: _remoteConfigService,
          sourceId: sourceId,
          contentId: targetContentId,
          preferChapterPattern: preferChapterPattern,
        );
        if (configDrivenUrl.isNotEmpty) {
          return configDrivenUrl;
        }
      }
    } catch (e) {
      _logger.w(
        'DownloadBloc: Failed to build fallback URL for $sourceId/$contentId: $e',
      );
    }

    return '';
  }

  String _normalizeDetailContentId({
    required String sourceId,
    required String contentId,
  }) {
    if (_isEhentaiSource(sourceId)) {
      return contentId;
    }

    final lowerSourceId = sourceId.toLowerCase();
    final isMangaFireFamily =
        lowerSourceId == 'mangafire' || lowerSourceId == 'comix';
    if (isMangaFireFamily) {
      // MangaFire chapter IDs: "{chapterId}:{slug}" or "vol-{chapterId}:{slug}".
      // Detail endpoints expect the manga slug.
      final colonIndex = contentId.lastIndexOf(':');
      if (colonIndex >= 0 && colonIndex < contentId.length - 1) {
        final slug = contentId.substring(colonIndex + 1);
        if (slug.isNotEmpty) {
          return slug;
        }
      }
    }

    final slashIndex = contentId.lastIndexOf('/');
    if (slashIndex <= 0 || slashIndex >= contentId.length - 1) {
      return contentId;
    }

    final parentId = contentId.substring(0, slashIndex);
    final chapterSegment = contentId.substring(slashIndex + 1);
    final looksNumericChapter = int.tryParse(chapterSegment) != null;
    if (!looksNumericChapter || parentId.isEmpty) {
      return contentId;
    }

    final rawConfig = _remoteConfigService.getRawConfig(sourceId);
    final apiEndpoints =
        ((rawConfig?['api'] as Map?)?['endpoints'] as Map?)
            ?.cast<String, dynamic>() ??
        const <String, dynamic>{};
    final detailPath = _extractEndpointPath(apiEndpoints['detail']);
    final imagesPath =
        _extractEndpointPath(apiEndpoints['images']) ??
        _extractEndpointPath(apiEndpoints['pages']) ??
        _extractEndpointPath(apiEndpoints['chapterImages']);

    final detailExpectsSingleId = detailPath?.contains('{id}') ?? false;
    final chapterEndpointPresent =
        (imagesPath?.contains('{chapter}') ??
            imagesPath?.contains('{chapterId}') ??
            false) ||
        imagesPath?.contains('{chapterIdFull}') == true;

    if (detailExpectsSingleId && chapterEndpointPresent) {
      return parentId;
    }

    return contentId;
  }

  Future<List<String>> _collectEhentaiChapterImages({
    required String initialChapterId,
    required String sourceId,
  }) async {
    const maxChunks = 150;
    final shouldFollowLinkedSegments = !_isEhentaiPartId(initialChapterId);

    final mergedImages = <String>[];
    final seenUrls = <String>{};

    String? nextChapterId = initialChapterId;
    var chunkCount = 0;

    while (nextChapterId != null &&
        nextChapterId.isNotEmpty &&
        chunkCount < maxChunks) {
      final chunkData = await _getChapterImagesUseCase.call(
        GetChapterImagesParams.fromString(nextChapterId, sourceId: sourceId),
      );

      chunkCount++;

      for (final imageUrl in chunkData.images) {
        if (seenUrls.add(imageUrl)) {
          mergedImages.add(imageUrl);
        }
      }

      final candidateNextId = chunkData.nextChapterId;
      if (!shouldFollowLinkedSegments ||
          candidateNextId == null ||
          candidateNextId.isEmpty ||
          candidateNextId == nextChapterId ||
          !_isEhentaiVirtualChapterId(candidateNextId)) {
        break;
      }

      nextChapterId = candidateNextId;
    }

    if (chunkCount >= maxChunks) {
      _logger.w(
        'DownloadBloc: EHentai chunk aggregation reached safety limit ($maxChunks) for $initialChapterId',
      );
    }

    _logger.i(
      'DownloadBloc: EHentai chunk aggregation complete for $initialChapterId with ${mergedImages.length} images across $chunkCount chunks',
    );

    return mergedImages;
  }

  String _getLocalizedString(
    String Function(AppLocalizations) getter,
    String fallback,
  ) {
    if (_appLocalizations != null) {
      return getter(_appLocalizations);
    }
    return fallback;
  }

  Future<List<DownloadStatus>> _loadAllDownloadsFromDb({
    DownloadState? state,
    String? sourceId,
  }) async {
    const batchSize = 500;
    var offset = 0;
    final allDownloads = <DownloadStatus>[];

    while (true) {
      final page = await _userDataRepository.getAllDownloads(
        state: state,
        sourceId: sourceId,
        limit: batchSize,
        offset: offset,
      );

      if (page.isEmpty) {
        break;
      }

      allDownloads.addAll(page);
      if (page.length < batchSize) {
        break;
      }
      offset += batchSize;
    }

    return allDownloads;
  }

  void _setupNotificationCallbacks() {
    _notificationService.setCallbacks(
      onDownloadPause: (contentId) {
        _logger.i('NotificationAction: Pause requested for $contentId');
        add(DownloadPauseEvent(contentId));
      },
      onDownloadResume: (contentId) {
        _logger.i('NotificationAction: Resume requested for $contentId');
        add(DownloadResumeEvent(contentId));
      },
      onDownloadCancel: (contentId) {
        _logger.i('NotificationAction: Cancel requested for $contentId');
        add(DownloadCancelEvent(contentId));
      },
      onDownloadRetry: (contentId) {
        _logger.i('NotificationAction: Retry requested for $contentId');
        add(DownloadRetryEvent(contentId));
      },
      onPdfRetry: (contentId) {
        _logger.i('NotificationAction: PDF retry requested for $contentId');
        _retryPdfConversion(contentId);
      },
      onCancelPdf: () {
        _logger.i('NotificationAction: PDF cancel requested');
        unawaited(_pdfConversionQueueManager.cancelCurrent());
      },
      onPauseAll: (token) {
        _logger.i('NotificationAction: Pause all requested');
        add(DownloadBulkActionEvent(BulkAction.pauseAll, token: token));
      },
      onCancelAll: (token) {
        _logger.i('NotificationAction: Cancel all requested');
        add(DownloadBulkActionEvent(BulkAction.cancelAll, token: token));
      },
      onResumeAll: (token) {
        _logger.i('NotificationAction: Resume all requested');
        add(DownloadBulkActionEvent(BulkAction.resumeAll, token: token));
      },
      onOpenDownload: (contentId) {
        _logger.i('NotificationAction: Open download requested for $contentId');
        _openDownloadedContent(contentId);
      },
      onNavigateToDownloads: (contentId) {
        _logger.i('NotificationAction: Navigate to downloads');
        AppRouter.router.push(AppRoute.downloads);
      },
    );
    _logger.i('DownloadBloc: Notification callbacks configured');
  }

  Future<void> _onSettingsUpdate(
    DownloadSettingsUpdateEvent event,
    Emitter<DownloadBlocState> emit,
  ) async {
    final currentState = state;
    // Record touched fields SYNCHRONOUSLY first — before any logging or
    // persistence await — so a cold-init merge that runs while this
    // write is still in flight can never overwrite the live values
    // with its stale persisted snapshot.
    _settingsVersion++;
    if (event.maxConcurrentDownloads != null) {
      _liveSettingsFields.add('maxConcurrentDownloads');
    }
    if (event.imageQuality != null) _liveSettingsFields.add('imageQuality');
    if (event.autoRetry != null) _liveSettingsFields.add('autoRetry');
    if (event.retryAttempts != null) {
      _liveSettingsFields.add('retryAttempts');
    }
    if (event.retryDelay != null) _liveSettingsFields.add('retryDelay');
    if (event.timeoutDuration != null) {
      _liveSettingsFields.add('timeoutDuration');
    }
    if (event.enableNotifications != null) {
      _liveSettingsFields.add('enableNotifications');
    }
    if (event.wifiOnly != null) _liveSettingsFields.add('wifiOnly');
    if (event.customStorageRoot != null || event.clearCustomStorageRoot) {
      _liveSettingsFields.add('customStorageRoot');
    }
    if (event.pauseOnOnlineReaderOnly != null) {
      _liveSettingsFields.add('pauseOnOnlineReaderOnly');
    }
    // Never drop the event just because the bloc has not reached
    // DownloadLoaded yet (e.g. Reset All during init): _settings is the
    // live contract start handlers read, and the persisted prefs below
    // are what init reloads — both must apply regardless of state.
    try {
      _logger.i('DownloadBloc: Updating download settings');

      final wasBlocked = isReaderDownloadBlocked;
      _settings = _settings.copyWith(
        maxConcurrentDownloads: event.maxConcurrentDownloads,
        imageQuality: event.imageQuality,
        autoRetry: event.autoRetry,
        retryAttempts: event.retryAttempts,
        retryDelay: event.retryDelay,
        timeoutDuration: event.timeoutDuration,
        enableNotifications: event.enableNotifications,
        wifiOnly: event.wifiOnly,
        customStorageRoot: event.customStorageRoot,
        clearCustomStorageRoot: event.clearCustomStorageRoot,
        pauseOnOnlineReaderOnly: event.pauseOnOnlineReaderOnly,
      );

      if (currentState is DownloadLoaded) {
        emit(currentState.copyWith(settings: _settings));
      }

      final currentUserPrefs = await _userDataRepository.getUserPreferences();
      final updatedUserPrefs = currentUserPrefs.copyWith(
        maxConcurrentDownloads: event.maxConcurrentDownloads,
        imageQuality: event.imageQuality,
        // Persisted mirror uses '' for "no custom root" (UserPreferences
        // default); a bare null event field means unchanged, hence the
        // clear flag must be translated explicitly.
        customStorageRoot: event.clearCustomStorageRoot
            ? ''
            : event.customStorageRoot,
        autoRetry: event.autoRetry,
        retryAttempts: event.retryAttempts,
        retryDelaySeconds: event.retryDelay?.inSeconds,
        timeoutDurationSeconds: event.timeoutDuration?.inSeconds,
        enableNotifications: event.enableNotifications,
        wifiOnly: event.wifiOnly,
        pauseOnOnlineReaderOnly: event.pauseOnOnlineReaderOnly,
      );

      await _userDataRepository.saveUserPreferences(updatedUserPrefs);

      final isNowBlocked = isReaderDownloadBlocked;
      if (wasBlocked != isNowBlocked) {
        handleReaderActiveChanged(isNowBlocked);
      }

      _logger.i(
        'DownloadBloc: Updated download settings - concurrent: ${_settings.maxConcurrentDownloads}, quality: ${_settings.imageQuality}, wifiOnly: ${_settings.wifiOnly}, notifications: ${_settings.enableNotifications}, customRoot: ${_settings.customStorageRoot}',
      );
    } catch (e, stackTrace) {
      _logger.e(
        'DownloadBloc: Error updating settings',
        error: e,
        stackTrace: stackTrace,
      );
      emit(
        DownloadError(
          message: _getLocalizedString(
            (l10n) => l10n.failedToUpdateDownloadSettings(e.toString()),
            'Failed to update download settings: ${e.toString()}',
          ),
          errorType: _determineErrorType(e),
          previousState: currentState is DownloadLoaded ? currentState : null,
          stackTrace: stackTrace,
        ),
      );
    }
  }

  Future<void> _onConvertToPdf(
    DownloadConvertToPdfEvent event,
    Emitter<DownloadBlocState> emit,
  ) async {
    final currentState = state;
    if (currentState is! DownloadLoaded) {
      _logger.w('DownloadBloc: Cannot convert to PDF - not in loaded state');
      return;
    }

    try {
      _logger.i('DownloadBloc: Starting PDF conversion for ${event.contentId}');

      final download = currentState.downloads.firstWhere(
        (d) => d.contentId == event.contentId,
        orElse: () => throw Exception(
          'Download not found for content: ${event.contentId}',
        ),
      );

      if (!download.isCompleted) {
        _logger.w(
          'DownloadBloc: Cannot convert incomplete download to PDF: ${event.contentId}',
        );
        await _notificationService.showPdfConversionError(
          contentId: event.contentId,
          title: event.contentId,
          error: _getLocalizedString(
            (l10n) => l10n.downloadNotCompletedYet,
            'Download not completed yet',
          ),
        );
        return;
      }

      String? sourceId = event.sourceId;

      if (sourceId == null) {
        _logger.d(
          'DownloadBloc: sourceId not provided, attempting discovery for ${event.contentId}',
        );
        for (final source in AppStorage.knownSources) {
          final metadata = await DownloadStorageUtils.readLocalMetadata(
            event.contentId,
            sourceId: source,
          );
          if (metadata != null) {
            sourceId = source;
            _logger.i(
              'DownloadBloc: Discovered sourceId for ${event.contentId}: $sourceId',
            );
            break;
          }
        }
      }

      String contentTitle = event.contentId;
      final localMetadata = await DownloadStorageUtils.readLocalMetadata(
        event.contentId,
        sourceId: sourceId,
      );

      if (localMetadata != null) {
        // Use local metadata for offline support
        // FIX: Use safe title extraction to handle empty strings
        contentTitle = DownloadStorageUtils.getSafeTitleFromMetadata(
          localMetadata,
          event.contentId,
        );
        // If sourceId was still null (legacy path), try to get it from metadata
        if (sourceId == null && localMetadata['source'] != null) {
          sourceId = localMetadata['source'] as String;
        }
        _logger.i(
          'DownloadBloc: Using local metadata for PDF conversion - Title: $contentTitle, Source: $sourceId',
        );
      } else {
        try {
          final content = await _getContentDetailUseCase.call(
            GetContentDetailParams.fromString(event.contentId),
          );
          contentTitle = content.title;
          sourceId ??= content.sourceId;
          _logger.i(
            'DownloadBloc: Using API content details for PDF conversion - Title: $contentTitle, Source: $sourceId',
          );
        } catch (e) {
          _logger.w(
            'DownloadBloc: Failed to get content details from API, using contentId as title: $e',
          );
        }
      }

      final imagePaths = await DownloadStorageUtils.getDownloadedImagePaths(
        event.contentId,
        sourceId: sourceId,
      );

      if (imagePaths.isEmpty) {
        _logger.w(
          'DownloadBloc: No downloaded images found for PDF conversion: ${event.contentId}',
        );
        await _notificationService.showPdfConversionError(
          contentId: event.contentId,
          title: contentTitle,
          error: _getLocalizedString(
            (l10n) => l10n.noImagesFoundForConversion,
            'No images found for conversion',
          ),
        );
        return;
      }

      await _notificationService.cancelDownloadNotification(event.contentId);

      await _pdfConversionQueueManager.queueConversion(
        contentId: event.contentId,
        title: contentTitle,
        imagePaths: imagePaths,
        sourceId: sourceId,
      );

      _logger.i('DownloadBloc: PDF conversion queued for ${event.contentId}');
    } catch (e, stackTrace) {
      _logger.e(
        'DownloadBloc: Error during PDF conversion for ${event.contentId}',
        error: e,
        stackTrace: stackTrace,
      );

      await _notificationService.showPdfConversionError(
        contentId: event.contentId,
        title: event.contentId, // Use contentId as fallback title in error case
        error: e.toString(),
      );
    }
  }

  Future<void> _onOpenContent(
    DownloadOpenContentEvent event,
    Emitter<DownloadBlocState> emit,
  ) async {
    await _openDownloadedContent(event.contentId);
  }

  Future<void> _onCleanupStorage(
    DownloadCleanupStorageEvent event,
    Emitter<DownloadBlocState> emit,
  ) async {
    final currentState = state;
    if (currentState is! DownloadLoaded) {
      _logger.w('DownloadBloc: Cannot cleanup storage - not in loaded state');
      return;
    }

    try {
      _logger.i('DownloadBloc: Starting storage cleanup');

      final downloadsPath = await DownloadStorageUtils.getDownloadsDirectory();
      final nhasixDir = Directory(path.join(downloadsPath, 'nhasix'));

      if (!await nhasixDir.exists()) {
        _logger.i(
          'DownloadBloc: No nhasix directory found, nothing to cleanup',
        );
        return;
      }

      int cleanedFiles = 0;
      int freedSpaceBytes = 0;

      final contentDirs = <Directory>[];
      await for (final entity in nhasixDir.list()) {
        if (entity is Directory) {
          contentDirs.add(entity);
        }
      }

      for (final contentDir in contentDirs) {
        final contentId = path.basename(contentDir.path);

        // Check if this content is still in downloads list
        final isActiveDownload = currentState.downloads.any(
          (download) => download.contentId == contentId,
        );

        if (!isActiveDownload) {
          // This is an orphaned download, safe to delete
          _logger.d('DownloadBloc: Cleaning up orphaned download: $contentId');

          try {
            final dirSize = await DownloadStorageUtils.getDirectorySize(
              contentDir,
            );

            await contentDir.delete(recursive: true);

            cleanedFiles++;
            freedSpaceBytes += dirSize;

            _logger.d(
              'DownloadBloc: Cleaned up ${(dirSize / 1024 / 1024).toStringAsFixed(2)} MB from: $contentId',
            );
          } catch (e) {
            _logger.w(
              'DownloadBloc: Failed to delete directory: ${contentDir.path}, error: $e',
            );
          }
        } else {
          // For active downloads, clean up temporary files
          await DownloadStorageUtils.cleanupTempFiles(contentDir);
        }
      }

      _logger.i(
        'DownloadBloc: Storage cleanup completed. Cleaned $cleanedFiles directories, freed ${(freedSpaceBytes / 1024 / 1024).toStringAsFixed(2)} MB',
      );

      _logger.i(
        'Storage Cleanup Complete: Cleaned $cleanedFiles items, freed ${(freedSpaceBytes / 1024 / 1024).toStringAsFixed(2)} MB',
      );
    } catch (e, stackTrace) {
      _logger.e(
        'DownloadBloc: Error during storage cleanup',
        error: e,
        stackTrace: stackTrace,
      );

      _logger.e('Storage Cleanup Failed: ${e.toString()}');
    }
  }

  Future<void> _onExport(
    DownloadExportEvent event,
    Emitter<DownloadBlocState> emit,
  ) async {
    final currentState = state;
    if (currentState is! DownloadLoaded) {
      _logger.w('DownloadBloc: Cannot export - not in loaded state');
      return;
    }

    try {
      _logger.i('DownloadBloc: Starting export operation');

      final exportData = <String, dynamic>{
        'exported_at': DateTime.now().toIso8601String(),
        'app_version': '1.0.0', // You can get this from package_info_plus
        'total_downloads': currentState.downloads.length,
        'downloads': currentState.downloads
            .map(
              (download) => {
                'content_id': download.contentId,
                'state': download.state.toString(),
                'progress': download.progress,
                'downloaded_pages': download.downloadedPages,
                'total_pages': download.totalPages,
                'file_size': download.fileSize,
                'speed': download.speed,
                'start_time': download.startTime?.toIso8601String(),
                'end_time': download.endTime?.toIso8601String(),
                'download_path': download.downloadPath,
                'error': download.error,
                'is_completed': download.isCompleted,
                'is_paused': download.isPaused,
                'is_cancelled': download.isCancelled,
                'is_failed': download.isFailed,
              },
            )
            .toList(),
      };

      final jsonString = const JsonEncoder.withIndent('  ').convert(exportData);

      final downloadsPath = await DownloadStorageUtils.getDownloadsDirectory();
      final exportFileName =
          'nhasix_downloads_export_${DateFormat('yyyyMMdd_HHmmss').format(DateTime.now())}.json';
      final exportFile = File(path.join(downloadsPath, exportFileName));

      await exportFile.writeAsString(jsonString);

      _logger.i('DownloadBloc: Export completed: ${exportFile.path}');

      _logger.i('Export Complete: Downloads exported to $exportFileName');
    } catch (e, stackTrace) {
      _logger.e(
        'DownloadBloc: Error during export',
        error: e,
        stackTrace: stackTrace,
      );

      _logger.e('Export Failed: ${e.toString()}');
    }
  }

  Future<void> _retryPdfConversion(String contentId) async {
    try {
      final downloads = await _loadAllDownloadsFromDb();
      final download = downloads.firstWhere(
        (d) => d.contentId == contentId,
        orElse: () =>
            throw Exception('Download not found for content: $contentId'),
      );

      if (download.state == DownloadState.completed) {
        add(DownloadConvertToPdfEvent(contentId));
        _logger.i('DownloadBloc: PDF retry initiated for $contentId');
      } else {
        _logger.w(
          'DownloadBloc: Cannot retry PDF - download not completed for $contentId',
        );
      }
    } catch (e) {
      _logger.e('DownloadBloc: Error retrying PDF conversion: $e');
    }
  }

  Future<void> _openDownloadedContent(String contentId) async {
    try {
      final videoPayload = VideoDownloadCoordinator.parseVideoOpenPayload(
        contentId,
      );
      if (videoPayload != null) {
        await openLocalVideoUri(
          videoPayload.uri,
          title: videoPayload.title,
          orientationMode: await activeLocalVideoOrientationMode(),
        );
        return;
      }

      final downloads = await _loadAllDownloadsFromDb();

      final download = downloads
          .where((d) => d.contentId == contentId)
          .firstOrNull;

      if (download == null) {
        _logger.w('DownloadBloc: Download not found for content: $contentId');
        return;
      }

      if (isVideoDownloadEntry(download) &&
          download.downloadPath != null &&
          download.downloadPath!.trim().isNotEmpty) {
        await openLocalVideoUri(
          download.downloadPath!,
          title: download.title,
          orientationMode: await activeLocalVideoOrientationMode(),
        );
        return;
      }

      String? downloadPath = download.downloadPath;
      if (downloadPath == null || downloadPath.isEmpty) {
        if (_settings.customStorageRoot != null &&
            _settings.customStorageRoot!.isNotEmpty) {
          final sourceId =
              (download.sourceId != null && download.sourceId!.isNotEmpty)
              ? download.sourceId!
              : 'unknown';
          final rawDir = path.join(
            _settings.customStorageRoot!,
            'nhasix',
            sourceId,
            contentId,
          );
          final safeDir = path.join(
            _settings.customStorageRoot!,
            'nhasix',
            sourceId,
            DownloadStorageUtils.getSafeContentId(contentId),
          );
          downloadPath = await Directory(rawDir).exists() ? rawDir : safeDir;
          _logger.d('DownloadBloc: Reconstructed path for open: $downloadPath');
        }
      }

      if (downloadPath != null) {
        final directory = Directory(downloadPath);
        // Relaxed check: Exist on disk is enough, even if state is not "Completed"
        if (await directory.exists()) {
          _logger.i('DownloadBloc: Opening download directory: $downloadPath');

          // Check if this is a PDF file (has pdf/ subdirectory with .pdf files)
          final pdfDir = Directory(path.join(downloadPath, 'pdf'));
          if (await pdfDir.exists()) {
            try {
              final pdfFiles = await pdfDir
                  .list()
                  .where((entity) => entity.path.endsWith('.pdf'))
                  .toList();

              if (pdfFiles.isNotEmpty) {
                _logger.i(
                  'DownloadBloc: Found PDF file, opening with native reader',
                );
                final pdfReaderService = _nativePdfReaderService;
                if (pdfReaderService == null) {
                  _logger.w('DownloadBloc: NativePdfReaderService unavailable');
                } else {
                  // Sort by name to get the latest/main one if multiple
                  final sortedFiles = pdfFiles.toList()
                    ..sort((a, b) => b.path.compareTo(a.path));

                  await pdfReaderService.openPdf(sortedFiles.first.path);
                  return;
                }
              }
            } catch (e) {
              _logger.w('DownloadBloc: Error checking for PDF: $e');
            }
          }

          // Route to in-app Reader (offline) instead of file manager.
          try {
            final offlineContent = await _offlineContentManager
                .createOfflineContent(contentId);
            final encodedId = Uri.encodeComponent(contentId);
            if (offlineContent != null && offlineContent.imageUrls.isNotEmpty) {
              AppRouter.router.push(
                '/reader/$encodedId?fromOffline=true',
                extra: buildReaderRouteExtra(
                  content: offlineContent,
                  fromOffline: true,
                ),
              );
              return;
            }
          } catch (e) {
            _logger.w('DownloadBloc: Offline content load failed: $e');
          }

          // Fallback: minimal Content stub so ReaderCubit loads from offline.
          final stub = Content(
            id: contentId,
            title: download.title ?? contentId,
            coverUrl: download.coverUrl ?? '',
            pageCount: download.totalPages,
            imageUrls: const [],
            sourceId:
                (download.sourceId != null && download.sourceId!.isNotEmpty)
                ? download.sourceId!
                : 'nhentai',
            uploadDate: DateTime.now(),
            tags: const [],
            artists: const [],
            characters: const [],
            groups: const [],
            parodies: const [],
            language: '',
            favorites: 0,
          );
          final encodedId = Uri.encodeComponent(contentId);
          AppRouter.router.push(
            '/reader/$encodedId?fromOffline=true',
            extra: buildReaderRouteExtra(content: stub, fromOffline: true),
          );
        } else {
          _logger.w(
            'DownloadBloc: Download directory not found: $downloadPath',
          );
        }
      } else {
        _logger.w(
          'DownloadBloc: Cannot open - path missing and could not be reconstructed for $contentId',
        );
      }
    } catch (e) {
      _logger.e('DownloadBloc: Error opening downloaded content: $e');
    }
  }

  String? _resolveDeleteDirPath(
    DownloadStatus? download,
    String contentId,
    DownloadSettings settings,
  ) {
    final savedPath = download?.downloadPath;
    if (savedPath != null && savedPath.isNotEmpty) {
      return savedPath;
    }
    final customRoot = settings.customStorageRoot;
    if (customRoot != null && customRoot.isNotEmpty) {
      final sourceId = download?.sourceId ?? 'unknown';
      return path.join(customRoot, 'nhasix', sourceId, contentId);
    }
    return null;
  }
}
