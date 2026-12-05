import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bloc/bloc.dart';
import 'package:flutter/foundation.dart';
import 'package:equatable/equatable.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:logger/logger.dart';
import 'package:connectivity_plus/connectivity_plus.dart';

import '../../cubits/network/network_cubit.dart';

import 'package:path/path.dart' as path;
import 'package:intl/intl.dart';

import '../../../l10n/app_localizations.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/config/remote_config_service.dart';
import '../../../core/utils/source_url_resolver.dart';

import '../../../domain/downloads/download_queue_policy.dart';
import '../../../domain/entities/entities.dart';
import '../../../domain/entities/download_task.dart';
import '../../../domain/usecases/downloads/downloads_usecases.dart';
import '../../../domain/usecases/content/content_usecases.dart';
import '../../../domain/usecases/content/get_chapter_images_usecase.dart';
import '../../../domain/repositories/repositories.dart';
import '../../../core/services/native_pdf_reader_service.dart';
import '../../../core/di/service_locator.dart';
import '../../../core/utils/offline_content_manager.dart';
import '../../../core/services/notification_service.dart';

import '../../../core/services/download_manager.dart';
import '../../../core/services/pdf_conversion_service.dart';
import '../../../core/services/pdf_conversion_queue_manager.dart';
import '../../../core/utils/download_storage_utils.dart';
import '../../../core/utils/storage_settings.dart';
import '../../../core/routing/app_router.dart';
import '../../../core/routing/app_route.dart';
import '../../../core/routing/reader_route_extra.dart';
import '../../widgets/content_list_widget.dart';

import 'package:nhasixapp/core/services/workers/background_download_utils.dart';
// import 'package:nhasixapp/core/services/workers/download_worker.dart'; // REMOVED

part 'download_event.dart';
part 'download_state.dart';
part 'download_bloc_helpers.dart';

class DownloadBloc extends Bloc<DownloadEvent, DownloadBlocState> {
  static const int _deleteTaskNotificationId = 777772;

  DownloadBloc({
    required this._downloadContentUseCase,
    required this._getContentDetailUseCase,
    required this._getChapterImagesUseCase,
    required this._userDataRepository,
    required this._offlineContentManager,
    required this._logger,
    required this._connectivity,
    this._networkCubit,
    required this._notificationService,
    required PdfConversionService pdfConversionService,
    required this._pdfConversionQueueManager,
    required this._remoteConfigService,
    this._appLocalizations,
    DownloadManager? downloadManager, // NEW: Optional for testing
    ValueNotifier<bool>? readerActiveNotifier,
    ValueNotifier<bool>? onlineReaderActiveNotifier,
  }) : _downloadManager =
           downloadManager ??
           DownloadManager(), // Use injected or default singleton
       super(const DownloadInitial()) {
    on<DownloadInitializeEvent>(_onInitialize);
    on<DownloadQueueEvent>(_onQueue);
    on<DownloadRangeEvent>(_onRange);
    on<DownloadStartEvent>(_onStart);
    on<DownloadPauseEvent>(_onPause);
    on<DownloadCancelEvent>(_onCancel);
    on<DownloadRetryEvent>(_onRetry);
    on<DownloadResumeEvent>(_onResume);
    on<DownloadRemoveEvent>(_onRemove);
    on<DownloadRefreshEvent>(_onRefresh);
    on<DownloadProgressUpdateEvent>(_onProgressUpdate);
    on<DownloadSettingsUpdateEvent>(_onSettingsUpdate);
    on<DownloadBulkActionEvent>(_onBulkAction);
    on<DownloadSelectionActionEvent>(_onSelectionAction);
    on<DownloadConvertToPdfEvent>(_onConvertToPdf);
    on<DownloadOpenContentEvent>(_onOpenContent);
    on<DownloadCleanupStorageEvent>(_onCleanupStorage);
    on<DownloadExportEvent>(_onExport);
    on<DownloadBulkDeleteEvent>(_onBulkDelete);
    on<DownloadCompletedEvent>(_onCompleted);
    on<DownloadNativeFailedEvent>(_onNativeFailed);

    // If permission not granted, service will be initialized later when user grants permission
    _notificationService.initialize();

    _setupNotificationCallbacks();

    _initializeProgressStream();

    _initReaderActiveListener(readerActiveNotifier, onlineReaderActiveNotifier);
  }

  final DownloadContentUseCase _downloadContentUseCase;
  final GetContentDetailUseCase _getContentDetailUseCase;
  final GetChapterImagesUseCase _getChapterImagesUseCase;
  final UserDataRepository _userDataRepository;
  final OfflineContentManager _offlineContentManager;
  final Logger _logger;
  final Connectivity _connectivity;
  final NetworkCubit? _networkCubit;
  final NotificationService _notificationService;
  // final PdfConversionService _pdfConversionService;
  final PdfConversionQueueManager _pdfConversionQueueManager;
  final RemoteConfigService _remoteConfigService;
  final AppLocalizations? _appLocalizations;
  final DownloadManager
  _downloadManager; // Use instance variable instead of singleton directly

  /// Test hook: whether the periodic DB-flush ticker is currently armed.
  /// Production invariant: false whenever no saves are queued, so an idle
  /// app has zero perpetual timers from this bloc.
  @visibleForTesting
  bool get isFlushTimerActive => _dbFlushTimer != null;

  // Batch DB save infrastructure
  final Map<String, int> _dbSaveSkipCount = {};
  final Set<String> _pendingDbSave = {};
  Timer? _dbFlushTimer;
  static const int _kDbSaveInterval = 10;
  // Session download completion counter (not total in DB)
  int _sessionCompletedCount = 0;
  final List<String> _sessionCompletedTitles = [];

  // 2.2: foreground-aware maxParallelImages
  // LifecycleWatcher sets this; DownloadBloc reads it before starting downloads
  static bool _isForeground = true;
  static int get defaultMaxParallelImages => _isForeground ? 1 : 3;

  static void updateForeground(bool foreground) {
    _isForeground = foreground;
  }

  void pauseBackgroundWork() {
    _logger.i('DownloadBloc: Pausing background work');
    _flushPendingDbSaves();
    _dbFlushTimer?.cancel();
    _dbFlushTimer = null;
  }

  void resumeBackgroundWork() {
    _logger.i('DownloadBloc: Resuming background work');
    // Only restart the timer when saves are actually queued — a permanent
    // 5s ticker wakes the isolate forever even when the app is fully idle.
    _dbFlushTimer?.cancel();
    _dbFlushTimer = null;
    _ensureFlushTimer();
  }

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

  DownloadSettings _settings = DownloadSettings.defaultSettings();
  final Map<String, DownloadTask> _activeTasks = {};
  // Reader-driven auto-pause (1.1/1.3): contents the bloc itself paused on
  // reader entry. User-paused contents are never added here and never resumed.
  final Set<String> _readerAutoPaused = {};

  /// Contents auto-paused on the current/last reader session (for tests).
  Set<String> get readerAutoPaused => Set.unmodifiable(_readerAutoPaused);
  ValueNotifier<bool>? _readerActiveNotifier;
  VoidCallback? _readerActiveListener;
  ValueNotifier<bool>? _onlineReaderActiveNotifier;
  VoidCallback? _onlineReaderActiveListener;

  /// Evaluates whether active reader sessions should pause/block downloads.
  /// If [settings.pauseOnOnlineReaderOnly] is true, downloads are only blocked
  /// when an online reader session is active. If false, any active reader blocks downloads.
  /// When [onlineReaderActiveNotifier] is omitted (e.g. isolated legacy unit tests),
  /// falls back to checking [_readerActiveNotifier].
  bool get isReaderDownloadBlocked {
    if (_onlineReaderActiveNotifier == null) {
      return _readerActiveNotifier?.value ?? false;
    }
    final onlineActive = _onlineReaderActiveNotifier!.value;
    if (onlineActive) return true;
    final anyActive = _readerActiveNotifier?.value ?? false;
    return !_settings.pauseOnOnlineReaderOnly && anyActive;
  }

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

  StreamSubscription<DownloadProgressUpdate>? _progressSubscription;
  // Coalesce native per-page progress: animated galleries emit dozens/sec;
  // each emit rebuilds every DownloadBloc listener + respawns image work.
  // Min 1s between non-terminal emits per content; terminal always passes.
  // Live in-flight transfers bypass the throttle: the native worker already
  // throttles them to ~1/s, and dropping them would freeze the UI at e.g.
  // 19/20 with no indication the final image is still moving.
  static const _progressEmitInterval = Duration(seconds: 1);
  final Map<String, DateTime> _lastProgressEmit = {};

  /// Latest in-flight image snapshot per content, kept outside DownloadStatus
  /// so completed counts (DB + UI) are never derived from partial transfers.
  final Map<String, _ActiveImageProgress> _activeImages = {};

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
              now.difference(last) < _progressEmitInterval) {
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
            id: _deleteTaskNotificationId,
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
            id: _deleteTaskNotificationId,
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
            id: _deleteTaskNotificationId,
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

  DateTime _lastNotifUpdate = DateTime.fromMillisecondsSinceEpoch(0);
  static const Duration _notifThrottle = Duration(milliseconds: 300);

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
    if (now.difference(_lastNotifUpdate) < _notifThrottle) return;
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
      if (skip >= _kDbSaveInterval) {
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
    if (now.difference(_lastNotifUpdate) >= _notifThrottle) {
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

  Future<void> _onSettingsUpdate(
    DownloadSettingsUpdateEvent event,
    Emitter<DownloadBlocState> emit,
  ) async {
    final currentState = state;
    if (currentState is! DownloadLoaded) return;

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
        pauseOnOnlineReaderOnly: event.pauseOnOnlineReaderOnly,
      );

      emit(currentState.copyWith(settings: _settings));

      final currentUserPrefs = await _userDataRepository.getUserPreferences();
      final updatedUserPrefs = currentUserPrefs.copyWith(
        maxConcurrentDownloads: event.maxConcurrentDownloads,
        imageQuality: event.imageQuality,
        customStorageRoot: event.customStorageRoot,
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
          previousState: currentState,
          stackTrace: stackTrace,
        ),
      );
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
      final downloads = await _loadAllDownloadsFromDb();

      final download = downloads
          .where((d) => d.contentId == contentId)
          .firstOrNull;

      if (download == null) {
        _logger.w('DownloadBloc: Download not found for content: $contentId');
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
                final pdfReaderService = getIt<NativePdfReaderService>();
                // Sort by name to get the latest/main one if multiple
                final sortedFiles = pdfFiles.toList()
                  ..sort((a, b) => b.path.compareTo(a.path));

                await pdfReaderService.openPdf(sortedFiles.first.path);
                return;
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
              id: _deleteTaskNotificationId,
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
            id: _deleteTaskNotificationId,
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
            id: _deleteTaskNotificationId,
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

  @override
  Future<void> close() {
    _progressSubscription?.cancel();
    _logger.i('DownloadBloc: Progress stream subscription cancelled');

    if (_readerActiveNotifier != null && _readerActiveListener != null) {
      _readerActiveNotifier!.removeListener(_readerActiveListener!);
      _readerActiveListener = null;
    }

    if (_onlineReaderActiveNotifier != null &&
        _onlineReaderActiveListener != null) {
      _onlineReaderActiveNotifier!.removeListener(_onlineReaderActiveListener!);
      _onlineReaderActiveListener = null;
    }

    _dbFlushTimer?.cancel();
    //  fire-and-forget — may not complete if event loop shutting down
    _flushPendingDbSaves();
    _logger.i('DownloadBloc: DB flush timer cancelled, pending saves flushed');

    for (final task in _activeTasks.values) {
      if (!task.isCancelled) {
        task.cancel('BLoC is closing');
      }
      _downloadManager.unregisterTask(task.contentId);
    }
    _activeTasks.clear();

    return super.close();
  }
}

class BulkDeleteException implements Exception {
  final String message;
  const BulkDeleteException(this.message);

  @override
  String toString() => message;
}

/// Latest in-flight image snapshot for one content download.
/// Kept in bloc memory only: partial bytes must never reach DownloadStatus,
/// the DB, or the completed count.
class _ActiveImageProgress {
  const _ActiveImageProgress({
    required this.page,
    required this.bytes,
    required this.total,
  });

  final int page;
  final int bytes;
  final int total;

  @override
  bool operator ==(Object other) =>
      other is _ActiveImageProgress &&
      other.page == page &&
      other.bytes == bytes &&
      other.total == total;

  @override
  int get hashCode => Object.hash(page, bytes, total);
}
