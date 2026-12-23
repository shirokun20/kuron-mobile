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
import '../../../core/utils/offline_content_manager.dart';
import '../../../core/services/notification_service.dart';

import '../../../core/services/download_manager.dart';
import '../../../core/services/pdf_conversion_service.dart';
import '../../../core/services/pdf_conversion_queue_manager.dart';
import '../../../core/services/video_download_coordinator.dart';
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
part 'download_bloc_queue_handlers.dart';
part 'download_bloc_start_handlers.dart';
part 'download_bloc_progress_handlers.dart';
part 'download_bloc_storage_handlers.dart';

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
    ContentSourceRegistry? sourceRegistry,
    NativePdfReaderService? pdfReaderService,
  }) : _downloadManager =
           downloadManager ??
           DownloadManager(), // Use injected or default singleton
       _contentSourceRegistry = sourceRegistry,
       _nativePdfReaderService = pdfReaderService,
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
  final ContentSourceRegistry? _contentSourceRegistry;
  final NativePdfReaderService? _nativePdfReaderService;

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

  DownloadSettings _settings = DownloadSettings.defaultSettings();

  /// Fields a live settings update touched since init started; init
  /// merges these over its persisted snapshot instead of discarding
  /// either side.
  final Set<String> _liveSettingsFields = {};

  /// Monotonic counter bumped synchronously on every live settings update.
  /// Lets in-flight refresh/init snapshots detect that settings changed
  /// while they were awaiting, so they never replay stale values (e.g. a
  /// pre-reset storage root) over the update.
  int _settingsVersion = 0;
  final Map<String, DownloadTask> _activeTasks = {};
  // Reader-driven auto-pause (1.1/1.3): contents the bloc itself paused on
  // reader entry. User-paused contents are never added here and never resumed.
  final Set<String> _readerAutoPaused = {};
  // Serializes pause/resume handlers and the reader-exit resume decision.
  // Bloc events are processed concurrently by default; these handlers read
  // a captured state snapshot, await, then emit from it — concurrent runs
  // clobber each other's emits and the exit decision can read state before
  // a pause lands, dropping the resume (download stuck paused).
  Future<void> _pauseResumeTail = Future<void>.value();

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

  DateTime _lastNotifUpdate = DateTime.fromMillisecondsSinceEpoch(0);
  static const Duration _notifThrottle = Duration(milliseconds: 300);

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
