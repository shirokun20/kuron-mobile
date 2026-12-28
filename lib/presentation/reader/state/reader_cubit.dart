import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/painting.dart';
import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:kuron_generic/kuron_generic.dart'
    show PageResolutionPipeline, PageResolutionInput;
import 'package:kuron_special/kuron_special.dart';
import 'package:logger/logger.dart';
import 'package:path/path.dart' as path;
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:kuron_core/kuron_core.dart';

import '../../../domain/entities/reader_position.dart';
import '../../../domain/usecases/reader/get_reader_settings_usecase.dart';
import '../../../domain/usecases/reader/save_reader_settings_usecase.dart';
import '../../../domain/usecases/reader/save_reader_position_usecase.dart';
import '../../../domain/usecases/reader/clear_all_reader_positions_usecase.dart';
import '../../../domain/usecases/reader/get_reader_position_usecase.dart';
import '../../../domain/usecases/base_usecase.dart';
import '../../../domain/usecases/content/get_content_detail_usecase.dart';
import '../../../domain/usecases/content/get_chapter_images_usecase.dart';
import '../../../domain/usecases/history/add_to_history_usecase.dart';
import '../../../domain/repositories/reader_settings_repository.dart';
import '../../../domain/repositories/reader_repository.dart';
import '../../../domain/entities/reader_settings_entity.dart';
import '../../../domain/repositories/user_data_repository.dart';
import '../../../core/utils/offline_content_manager.dart';
import '../../../core/di/service_locator.dart';
import '../../../core/di/webview_session_registry.dart';
import '../../cubits/recommendations/recommendation_refresh_bus.dart';
import '../../../core/utils/chapter_id_classifier.dart';
import '../../../core/utils/reader_image_repair_utils.dart';
import '../../../core/models/image_metadata.dart';
import '../../../core/config/remote_config_service.dart';
import '../../../core/config/source_video_profile_resolver.dart';
import '../../../core/services/image_metadata_service.dart';
import '../../../core/services/local_image_preloader.dart';
import '../../../core/services/hls_download_service.dart';
import '../../../core/services/notification_service.dart';
import '../../widgets/content_list_widget.dart';
import '../../utils/chapter_language_presenter.dart';
import '../../utils/chapter_order_utils.dart';
import '../../cubits/base/base_cubit.dart';
import '../../cubits/network/network_cubit.dart';
import '../../../core/utils/webtoon_detector.dart';

part 'reader_state.dart';
part 'reader_cubit_chapters.dart';
part 'reader_cubit_settings.dart';
part 'reader_cubit_repair.dart';

/// Legacy instanceName registrations for factory-retained adapters
/// (see ReaderCubit._legacyAdapterFor).
const Map<String, String> _retainedFactoryAliases = {
  'komiktap': 'komiktap',
  'doujindesuv2': 'doujindesuv2',
};

typedef ReaderImageRepairResult = ({
  bool success,
  String reason,
  int? statusCode,
});

typedef ReaderManualRepairContext = ({
  String sourceId,
  String sourcePageUrl,
  String? initialCookie,
});

/// Seeds the static image-header caches for every bypass-declaring source
/// (cold-start bridge: a persisted `cf_clearance` in a source's cookie jar
/// must reach `main_grid_card` / reader image widgets without first
/// re-running a WebView bypass).
///
/// Resolution order per source is deliberate:
/// 1. [legacyAdapterFor] — `cf_<sourceId>`-named adapters. These delegate
///    to the registry with a custom `cookieJarKey` (e.g. `cf_hentairead`)
///    and per-source mutators, so they must win; a bare
///    `registry.get(sourceId)` would provision a SECOND session on the
///    wrong jar and seed nothing useful.
/// 2. [registryAdapterFor] — `WebViewSessionRegistry.get(sourceId)` for
///    config-driven registry sources (e.g. Mitaku) that have no legacy
///    `cf_<id>` registration. Merely checking `cf_<id>` silently skipped
///    every registry-only source.
///
/// Bounded: one pass over the enabled configs, at most one seed per
/// distinct adapter instance (identity-deduped — aliases can resolve to
/// the same session), per-source failures isolated so one bad config or
/// resolver cannot starve the rest.
@visibleForTesting
Future<void> seedBypassHeaderCaches({
  required RemoteConfigService configService,
  required WebViewSessionAdapter? Function(String sourceId) legacyAdapterFor,
  required WebViewSessionAdapter? Function(String sourceId) registryAdapterFor,
}) async {
  final List<WebViewSessionAdapter> seeded = <WebViewSessionAdapter>[];
  for (final cfg in configService.getAllSourceConfigs()) {
    final sourceId = cfg.source;
    try {
      final raw = configService.getRawConfig(sourceId);
      if (raw == null) continue;
      final network = raw['network'];
      if (network is! Map) continue;
      final isBypass =
          network['requiresBypass'] == true ||
          (network['cloudflare'] is Map &&
              (network['cloudflare'] as Map)['bypassEnabled'] == true);
      if (!isBypass) continue;
      final adapter =
          legacyAdapterFor(sourceId) ?? registryAdapterFor(sourceId);
      if (adapter == null) continue;
      if (seeded.any((a) => identical(a, adapter))) continue;
      seeded.add(adapter);
      await adapter.seedBypassHeaderCacheFromJar();
    } catch (_) {
      // Per-source isolation: keep seeding the remaining sources.
      continue;
    }
  }
}

class ReaderCubit extends BaseCubit<ReaderState> {
  static const String _ehentaiPartPrefix = '__ehpart__';
  static const String _ehentaiChunkPrefix = '__ehchunk__';
  static const int _maxEhentaiRepairChunks = 150;

  ReaderCubit({
    required this.getContentDetailUseCase,
    required this.getChapterImagesUseCase,
    required this.addToHistoryUseCase,
    required this.getReaderSettingsUseCase,
    required this.saveReaderSettingsUseCase,
    required this.saveReaderPositionUseCase,
    required this.clearAllReaderPositionsUseCase,
    required this.getReaderPositionUseCase,
    required this.readerSettingsEntityRepository,
    required this.readerRepository,
    required this.offlineContentManager,
    required this.networkCubit,
    required this.imageMetadataService,
    required this.httpClient,
    required this.contentSourceRegistry,
    required this.ehentaiCookieJar,
    required this.remoteConfigService,
    required super.logger,
    this.userDataRepository,
    this.notificationService,
    this.webViewSessionRegistry,
    this.hlsDownloads = const HlsDownloadService(),
  }) : _logger = logger,
       super(initialState: const ReaderState());

  @override
  void emit(ReaderState state) {
    if (isClosed) return;
    super.emit(state);
  }

  /// Emits from [ReaderCubit] part-file extensions without tripping
  /// `invalid_use_of_protected_member`.
  void _emit(ReaderState state) => emit(state);

  final GetContentDetailUseCase getContentDetailUseCase;
  final GetChapterImagesUseCase getChapterImagesUseCase;
  final AddToHistoryUseCase addToHistoryUseCase;
  final GetReaderSettingsUseCase getReaderSettingsUseCase;
  final SaveReaderSettingsUseCase saveReaderSettingsUseCase;
  final SaveReaderPositionUseCase saveReaderPositionUseCase;
  final ClearAllReaderPositionsUseCase clearAllReaderPositionsUseCase;
  final GetReaderPositionUseCase getReaderPositionUseCase;
  final ReaderSettingsEntityRepository readerSettingsEntityRepository;
  final ReaderRepository readerRepository;
  final OfflineContentManager offlineContentManager;
  final NetworkCubit networkCubit;
  final ImageMetadataService imageMetadataService;
  final Dio httpClient;
  final ContentSourceRegistry contentSourceRegistry;
  final PersistCookieJar ehentaiCookieJar;
  final RemoteConfigService remoteConfigService;
  final NotificationService? notificationService;
  final WebViewSessionRegistry? webViewSessionRegistry;
  final HlsDownloadService hlsDownloads;
  final UserDataRepository? userDataRepository;
  final Logger _logger;

  Timer? _readingTimer;
  Timer? _autoHideTimer;

  /// Auto-hide overlay delay, resolved from the user preference
  /// (`readerAutoHideDelaySeconds`) with the remote-config duration (the same
  /// source `AppDurations.readerAutoHideDelay` reads) as fallback.
  /// Defaults to 3s — the same fallback `AppDurations` uses.
  Duration _autoHideDelay = const Duration(seconds: 3);

  /// Whether the overlay auto-hides at all (user preference `readerAutoHideUI`).
  /// Focus/immersive-reading gate: when off, [_startAutoHideTimer] is a no-op
  /// so the chrome stays put while the user reads.
  bool _autoHideUiEnabled = true;

  /// Per-screen brightness dimmer (1.0 = no dimming), persisted to the
  /// `readerBrightness` user preference and re-applied on next open.
  double _readerBrightness = 1.0;

  /// Current reader brightness (1.0 = full brightness).
  double get readerBrightness => _readerBrightness;

  // Webtoon/manhwa auto-detection
  bool _hasDetectedWebtoon = false;

  // Lifecycle state for background/foreground tracking
  bool _isBackgrounded = false;
  bool _wasKeepScreenOnBeforePause = false;

  // Chapter navigation context
  Content? _parentContent; // Parent series for chapter navigation
  List<Chapter>? _allChapters; // All chapters available for navigation
  int _lastTrackedPage =
      1; // Tracks current page for persistence even when state is silent

  // Recommendation refresh dedupe: fire once per content at ≥90% completion.
  String? _lastRecRefreshKey;

  // Silent page-save throttle state for swipe-driven updates.
  int _lastSilentSavedPage = -1;
  DateTime _lastSilentSaveAt = DateTime.fromMillisecondsSinceEpoch(0);
  static const Duration _silentSaveThrottle = Duration(seconds: 2);

  Content? get parentContent => _parentContent;

  ReaderState _withStatus(ReaderStatus newStatus) {
    final s = state;
    return ReaderState(
      status: newStatus,
      content: s.content,
      currentPage: s.currentPage,
      readingMode: s.readingMode,
      showUI: s.showUI,
      keepScreenOn: s.keepScreenOn,
      enableZoom: s.enableZoom,
      readingTimer: s.readingTimer ?? Duration.zero,
      message: s.message,
      isOfflineMode: s.isOfflineMode ?? false,
      imageMetadata: s.imageMetadata,
      chapterData: s.chapterData,
      currentChapter: s.currentChapter,
      tapDirection: s.tapDirection ?? TapDirection.normal,
      readerBrightness: s.readerBrightness,
    );
  }

  List<Chapter>? get allChapters => _allChapters;

  /// Monotonic id of the latest [loadContent] call. A settle (cancel, error,
  /// or loaded) from an older call is dropped so a late result can never
  /// clobber — or pop — a newer chapter.
  int _loadGeneration = 0;

  /// Quiet return after the user backs out of the visible webviewDom
  /// fallback: no error status, no toast — the reader screen pops when there
  /// is no chapter to restore, otherwise the loaded chapter stays put.
  /// Stale settles (a newer load started since) are dropped silently.
  void _emitQuietWebViewDomCancel(
    ReaderState? previousLoadedState,
    int requestGeneration,
  ) {
    if (isClosed || requestGeneration != _loadGeneration) return;
    _logger.i('Reader WebView DOM cancelled by user');
    _stopAutoHideTimer();
    if (previousLoadedState != null) {
      emit(previousLoadedState);
    } else {
      emit(
        _withStatus(ReaderStatus.initial)
            .copyWithMessage('webview_dom_user_cancelled'),
      );
    }
  }

  Future<void> loadContent(
    String contentId, {
    String? sourceId,
    int initialPage = 1,
    bool forceStartFromBeginning = false,
    Content? preloadedContent,
    List<ImageMetadata>? imageMetadata,
    ChapterData? chapterData,
    Content? parentContent,
    List<Chapter>? allChapters,
    Chapter? currentChapter,
  }) async {
    final previousLoadedState =
        (state.status == ReaderStatus.loaded && state.content != null)
        ? state
        : null;
    final int requestGeneration = ++_loadGeneration;
    try {
      _stopAutoHideTimer();
      emit(_withStatus(ReaderStatus.loading));

      _parentContent = parentContent;
      _allChapters = allChapters;

      final fastPathEligible =
          preloadedContent != null && preloadedContent.imageUrls.isNotEmpty;

      // Seed bypass header caches in background so route transition is never blocked.
      unawaited(_backgroundSeedBypassCaches());

      // 🔍 DEBUG LOGGING
      _logger.i('📥 ReaderCubit.loadContent - Received:');
      _logger.i('  contentId: $contentId');
      _logger.i('  preloadedContent: ${preloadedContent?.title ?? "NULL"}');
      _logger.i('  parentContent: ${parentContent?.title ?? "NULL"}');
      _logger.i('  parentContent.id: ${parentContent?.id ?? "NULL"}');
      _logger.i('  allChapters: ${allChapters?.length ?? 0} chapters');
      if (allChapters != null && allChapters.isNotEmpty) {
        _logger.i(
          '    First: ${allChapters.first.title} (${allChapters.first.id})',
        );
        _logger.i(
          '    Last: ${allChapters.last.title} (${allChapters.last.id})',
        );
      }
      _logger.i('  currentChapter: ${currentChapter?.title ?? "NULL"}');
      _logger.i(
        '  chapterData: prev=${chapterData?.prevChapterId}, next=${chapterData?.nextChapterId}',
      );
      _logger.i('');
      _logger.i('  Stored in ReaderCubit:');
      _logger.i('  _parentContent: ${_parentContent?.title ?? "NULL"}');
      _logger.i('  _allChapters: ${_allChapters?.length ?? 0} chapters');

      final isConnected = networkCubit.isConnected;
      final sourceHint = _resolveSourceHint(
        explicitSourceId: sourceId,
        preloadedContent: preloadedContent,
        parentContent: parentContent,
      );
      final isCrotpediaChapter = _isCrotpediaChapterId(
        contentId,
        sourceId: sourceHint,
      );

      // Fast-path: skip offline scan, assume remote for now, background check updates badge later
      bool? isOfflineAvailable;
      if (!fastPathEligible) {
        isOfflineAvailable = await offlineContentManager
            .isContentAvailableOffline(contentId);
      }

      final localResults = await Future.wait([
        _loadReaderSettingsEntityOptimized(),
        if (forceStartFromBeginning)
          Future<int>.value(1)
        else
          _restoreReaderPosition(contentId),
      ]);

      final savedSettings = localResults[0] as ReaderSettingsEntity;
      final restoredPage = localResults[1] as int;

      final startPage = initialPage > 1
          ? initialPage
          : (restoredPage > 1 ? restoredPage : initialPage);

      _lastTrackedPage = startPage;

      // Display prefs (auto-hide delay + brightness) before the Loaded emit
      // so the emitted state already carries the restored brightness.
      await _refreshReaderDisplayPrefs();

      Content? content;
      bool isOfflineMode = false;

      // Strategy A: Preloaded Content
      final hasPreloadedContent = preloadedContent != null;
      final hasVideoStream = chapterData?.videoUrls.isNotEmpty ?? false;
      final shouldUseImagePreloaded =
          hasPreloadedContent &&
          (preloadedContent.imageUrls.isNotEmpty || hasVideoStream);
      final shouldUseNoChapterPreloaded =
          hasPreloadedContent &&
          preloadedContent.imageUrls.isEmpty &&
          chapterData == null &&
          (allChapters == null || allChapters.isEmpty);
      if (shouldUseImagePreloaded) {
        final hasLocalPaths = preloadedContent.imageUrls.any(
          (url) => url.startsWith('/'),
        );
        if (hasLocalPaths) {
          _logger.i(
            '✅ Strategy A: Using preloaded OFFLINE content: $contentId',
          );
          content = preloadedContent;
          isOfflineMode = true;
        } else {
          final hasRemoteUrls = preloadedContent.imageUrls.any(
            (url) => url.startsWith('http'),
          );

          if (isOfflineAvailable == true && hasRemoteUrls) {
            _logger.i(
              '💾 Strategy A2: Found offline available, loading from local storage',
            );
            content = await offlineContentManager.createOfflineContent(
              contentId,
            );
            isOfflineMode = true;
          } else if (hasRemoteUrls || hasVideoStream) {
            _logger.i(
              '✅ Strategy A3: Using preloaded content (${hasVideoStream ? 'video stream' : 'remote URLs'}): $contentId',
            );
            content = preloadedContent;
            isOfflineMode = !isConnected;
            // Fast-path: schedule background offline check to update badge without blocking
            if (fastPathEligible && isOfflineAvailable == null) {
              unawaited(_backgroundOfflineCheck(contentId));
            }
          }
        }
      }
      // Strategy A4: Fast metadata-only shell (no images yet).
      // Upgrade to offline content with imageUrls if available.
      //  single fallback path, add multi-source retry if needed.
      if (content == null && shouldUseNoChapterPreloaded) {
        _logger.i(
          '✅ Strategy A4: Using preloaded no-chapters content shell: $contentId',
        );
        content = preloadedContent;
        isOfflineMode = !isConnected;
        if (isOfflineAvailable == true) {
          final offlineContent = await offlineContentManager
              .createOfflineContent(contentId);
          if (offlineContent != null) {
            content = offlineContent;
            isOfflineMode = true;
          }
        }
      }

      // Video chapter opened from Detail with parentContent (preloadedContent
      // may be null when navigated with chapterData + parentContent).
      if (content == null &&
          parentContent != null &&
          (chapterData?.videoUrls.isNotEmpty ?? false)) {
        final chapterTitle = currentChapter?.title.trim() ?? '';
        final resolvedTitle = chapterTitle.isNotEmpty
            ? '${parentContent.title} - $chapterTitle'
            : parentContent.title;
        _logger.i(
          '✅ Strategy A5: Using parentContent for video chapter: $resolvedTitle',
        );
        content = parentContent.copyWith(
          id: contentId,
          title: resolvedTitle,
          imageUrls: chapterData!.images,
          pageCount: chapterData.images.length,
          chapters: allChapters ?? parentContent.chapters,
        );
        isOfflineMode = !isConnected;
      }

      // Strategy B: Offline Content
      if (content == null && isOfflineAvailable == true) {
        _logger.i(
          '💾 Strategy B: Loading content from offline storage: $contentId',
        );
        final candidate = await offlineContentManager.createOfflineContent(
          contentId,
        );
        if (_offlineMatchesSource(candidate, sourceId)) {
          content = candidate;
          isOfflineMode = true;

          if (isConnected && !isCrotpediaChapter) {
            await _fetchOnlineDetailsInBackground(
              contentId,
              sourceId: sourceHint,
            );
          }
        }
      }
      // Strategy C: Online Content
      if (content == null && isConnected && !isCrotpediaChapter) {
        _logger.i('🌐 Strategy C: Fetching online content: $contentId');
        try {
          content = await getContentDetailUseCase(
            GetContentDetailParams.fromString(contentId, sourceId: sourceHint),
          );
          if ((content.title.trim().isEmpty ||
                  content.title.trim().toLowerCase() == 'unknown') &&
              parentContent != null) {
            final chapterTitle = currentChapter?.title.trim() ?? '';
            final fallbackTitle = chapterTitle.isNotEmpty
                ? '${parentContent.title} - $chapterTitle'
                : parentContent.title;
            content = content.copyWith(title: fallbackTitle);
          }
          isOfflineMode = false;
        } catch (e) {
          _logger.w('Online fetch failed: $e');
        }
      }
      // Strategy D: Last Resort Fallback
      if (content == null) {
        _logger.i('🔍 READER_CUBIT all strategies failed, entering Strategy D');
        if (preloadedContent != null && preloadedContent.imageUrls.isNotEmpty) {
          _logger.i(
            '🔍 READER_CUBIT Strategy D using preloaded fallback imageUrls=${preloadedContent.imageUrls.length}',
          );
          _logger.w(
            '⚠️ Strategy D: Using preloaded content as fallback: $contentId',
          );
          content = preloadedContent;
          isOfflineMode = !isConnected;
        } else {
          try {
            final candidate = await offlineContentManager.createOfflineContent(
              contentId,
            );
            if (_offlineMatchesSource(candidate, sourceId)) {
              content = candidate;
              isOfflineMode = true;
            }
          } catch (_) {
            _logger.w('Offline content creation fallback failed');
          }
        }
      }

      if (content == null) {
        if (isCrotpediaChapter) {
          throw Exception(
            'Chapter not available offline. Please access this chapter from the series detail page to read online.',
          );
        }
        throw Exception('Content not available online or offline');
      }

      // Fetch ChapterData if missing (for navigation)
      if (chapterData == null && isConnected && isCrotpediaChapter) {
        try {
          _logger.i(
            '🔍 Fetching missing chapter data for navigation: $contentId',
          );
          final fetchedChapterData = await getChapterImagesUseCase(
            GetChapterImagesParams.fromString(
              contentId,
              sourceId: content.sourceId,
            ),
          );
          chapterData = fetchedChapterData;
        } catch (e) {
          _logger.w('Failed to fetch chapter navigation data: $e');
          // Start without navigation rather than failing completely
        }
      }

      // Fallback: detail payload has no image URLs, fetch from chapter endpoint.
      //
      // The chapter endpoint is also the ONLY place a `reader.video` block gets
      // resolved into `videoUrls`/`videoIndex`. For a gallery source whose
      // detail page IS the chapter (cosplaytele: `features.chapters=false`, no
      // `detail.chapters`, `urlPatterns.chapter = /{id}`), `getDetail`
      // hydrates `content.imageUrls` from that same page — so an
      // `imageUrls.isEmpty` gate never fires, the video block is never read,
      // and the reader shows 110 photos with no video card at all.
      final missingVideoMetadata =
          chapterData == null &&
          _sourceDeclaresReaderVideo(content.sourceId) &&
          isConnected;

      if ((content.imageUrls.isEmpty || missingVideoMetadata) &&
          (isConnected || shouldUseNoChapterPreloaded)) {
        try {
          _logger.i(
            missingVideoMetadata && content.imageUrls.isNotEmpty
                ? '🎬 Reader video metadata: fetching chapter data for: $contentId'
                : '🖼️ Content has no imageUrls, fetching chapter images fallback: $contentId',
          );
          final fallbackChapterData = await getChapterImagesUseCase(
            GetChapterImagesParams.fromString(
              contentId,
              sourceId: content.sourceId,
            ),
          );

          if (fallbackChapterData.images.isNotEmpty) {
            if (content.imageUrls.isEmpty) {
              content = content.copyWith(
                imageUrls: fallbackChapterData.images,
                pageCount: fallbackChapterData.images.length,
              );
            }

            // Preserve any previously fetched chapterData, but if absent,
            // keep fallback navigation so next/prev can still work.
            chapterData ??= fallbackChapterData;

            // §8.2 — Run pipeline to emit download-readiness diagnostics.
            // Non-blocking; only logs. Full pipeline-based resolution is a
            // future enhancement once adapter outputs are wired through
            // ResolvedChapterPages end-to-end.
            final pipelineResult = const PageResolutionPipeline().resolve(
              PageResolutionInput(
                sourceId: content.sourceId,
                contentId: contentId,
                chapterId: null,
                imageUrls: fallbackChapterData.images,
              ),
            );
            if (!pipelineResult.pages.isDownloadReady) {
              _logger.w(
                'Reader pipeline: download not ready for $contentId — '
                '${pipelineResult.diagnostics.map((d) => d.code).join(', ')}',
              );
            }

            _logger.i(
              '✅ Fallback loaded ${fallbackChapterData.images.length} images for: $contentId',
            );
          } else {
            _logger.w(
              '⚠️ Fallback chapter image fetch returned empty for: $contentId',
            );
            // Video/HLS chapter (issue #68): 0 images is the *expected* result,
            // not a failure — keep the stream so the reader can play it.
            if (fallbackChapterData.videoUrls.isNotEmpty) {
              chapterData ??= fallbackChapterData;
              _logger.i(
                '🎬 Video chapter with ${fallbackChapterData.videoUrls.length} stream(s) for: $contentId',
              );
            }
          }
        } catch (e) {
          // User Back out of the visible fallback must reach the outer
          // cancel handler (quiet return, previous chapter restored) instead
          // of settling as a loaded-but-empty chapter.
          if (e is DioException && e.type == DioExceptionType.cancel) {
            rethrow;
          }
          if (e is OperationCancelledException) rethrow;
          _logger.w('Fallback chapter image fetch failed for $contentId: $e');
        }
      }

      // First-render guarantee for preloaded remote images: await this
      // source's header-cache seed before the Loaded emit builds image
      // widgets. Non-fast-path loads already awaited network fetches
      // (during which the background seed lands); the fast path has
      // not. Bounded + error-swallowing inside the adapter seed.
      if (shouldUseImagePreloaded && !isOfflineMode) {
        await _awaitCurrentSourceSeed(sourceHint);
      }

      if (isClosed) return;
      if (requestGeneration != _loadGeneration) return;

      // Emit Loaded State
      emit(
        ReaderState(
          status: ReaderStatus.loaded,
          content: content!,
          currentPage: startPage,
          readingMode: savedSettings.readingMode,
          showUI: savedSettings.showUI,
          keepScreenOn: savedSettings.keepScreenOn,
          readingTimer: Duration.zero,
          isOfflineMode: isOfflineMode,
          imageMetadata: imageMetadata,
          chapterData: chapterData,
          currentChapter: currentChapter,
          tapDirection: savedSettings.tapDirection,
          readerBrightness: _readerBrightness,
        ),
      );

      _logImageUrlMapping(content);
      emit(_withStatus(ReaderStatus.loaded));

      unawaited(_recordReadingStreak(content.id));
      await _handlePostLoadSetup(savedSettings);
    } on DioException catch (e, stackTrace) {
      if (requestGeneration != _loadGeneration) return;
      final isWebViewDomUserCancel =
          e.type == DioExceptionType.cancel &&
          ((e.error?.toString().contains('webview_dom_user_cancelled') ??
                  false) ||
              (e.message?.contains('webview_dom_user_cancelled') ?? false));
      if (isWebViewDomUserCancel) {
        _emitQuietWebViewDomCancel(previousLoadedState, requestGeneration);
        return;
      }
      _logger.e('Reader Cubit Error: $e', error: e, stackTrace: stackTrace);
      _stopAutoHideTimer();
      if (!isClosed) {
        emit(
          _withStatus(ReaderStatus.error)
              .copyWithMessage('failedLoadContentError'),
        );
      }
    } catch (e, stackTrace) {
      if (requestGeneration != _loadGeneration) return;
      // The repository converts the decorator's typed Dio cancel into an
      // [OperationCancelledException] that preserves the reason: an explicit
      // user Back returns quietly (previous chapter restored), every other
      // cancellation keeps the existing error path untouched.
      if (e is OperationCancelledException &&
          e.message.contains('webview_dom_user_cancelled')) {
        _emitQuietWebViewDomCancel(previousLoadedState, requestGeneration);
        return;
      }
      _logger.e('Reader Cubit Error: $e', error: e, stackTrace: stackTrace);
      _stopAutoHideTimer();
      if (!isClosed) {
        emit(
          _withStatus(ReaderStatus.error)
              .copyWithMessage('failedLoadContentError'),
        );
      }
    }
  }

  /// Whether the source config declares a scoped `reader.video` block.
  ///
  /// Typed [SourceConfig] has no video field (json_serializable drops it), so
  /// this reads the raw JSON map — the same shape adapters receive.
  bool _sourceDeclaresReaderVideo(String sourceId) {
    final scraper = remoteConfigService.getRawConfig(sourceId)?['scraper'];
    if (scraper is! Map) return false;
    final selectors = scraper['selectors'];
    if (selectors is! Map) return false;
    final reader = selectors['reader'];
    if (reader is! Map) return false;
    final video = reader['video'];
    return video is Map && video.isNotEmpty;
  }

  /// Resolves optional WebView player overrides from `scraper.selectors.reader.video`.
  WebPlayerConfig webPlayerConfigFor(String? sourceId) {
    final id = sourceId?.trim();
    if (id == null || id.isEmpty) return const WebPlayerConfig();
    final rawConfig = remoteConfigService.getRawConfig(id);
    final baseUrl = rawConfig?['baseUrl']?.toString().trim() ?? '';
    return WebPlayerConfig.fromRawConfig(
      rawConfig,
      bypassUserAgent: baseUrl.isEmpty
          ? null
          : WebViewSessionAdapter.getCachedUserAgentForUrl(baseUrl),
    );
  }

  /// The bypass adapter [sourceId] actually uses: legacy `cf_<id>`-
  /// named registration first (custom cookieJarKey + mutators), then the
  /// config-driven registry session.
  WebViewSessionAdapter? _resolveBypassAdapterFor(String sourceId) {
    final legacy = _legacyAdapterFor(sourceId);
    if (legacy != null) return legacy;
    final registry =
        webViewSessionRegistry ??
        (getIt.isRegistered<WebViewSessionRegistry>()
            ? getIt<WebViewSessionRegistry>()
            : null);
    return registry?.get(sourceId);
  }

  /// Legacy resolutions that must win over a bare registry session:
  /// `cf_<id>`-named registrations (custom cookieJarKey + mutators),
  /// the Komiktap/DoujinDesu legacy alias registrations (their
  /// factories retain the resolved instance for life, while the
  /// installer invalidates registry entries on reinstall — a fresh
  /// registry.get would provision a second adapter on the same jar),
  /// and Crotpedia's DEFAULT-instance registration (its factory
  /// resolves api.baseUrl itself and retains the instance).
  WebViewSessionAdapter? _legacyAdapterFor(String sourceId) {
    final instanceNames = <String>[
      'cf_$sourceId',
      if (_retainedFactoryAliases.containsKey(sourceId))
        _retainedFactoryAliases[sourceId]!,
    ];
    for (final instanceName in instanceNames) {
      if (getIt.isRegistered<WebViewSessionAdapter>(
        instanceName: instanceName,
      )) {
        return getIt<WebViewSessionAdapter>(instanceName: instanceName);
      }
    }
    if (sourceId == 'crotpedia' &&
        getIt.isRegistered<WebViewSessionAdapter>()) {
      return getIt<WebViewSessionAdapter>();
    }
    return null;
  }

  /// Awaits the seed for the chapter's own source only. Used on the
  /// preloaded fast path, where the Loaded emit (and the first image
  /// widgets) happen immediately — the background all-sources seed is
  /// fire-and-forget and may not have landed yet. Bounded by the
  /// adapter-side seed IO timeouts; a cache hit returns instantly.
  Future<void> _awaitCurrentSourceSeed(String? sourceId) async {
    if (sourceId == null || sourceId.isEmpty) return;
    try {
      await _resolveBypassAdapterFor(sourceId)?.seedBypassHeaderCacheFromJar();
    } catch (_) {}
  }

  /// Test seam for the startup seeding wiring (DI + resolver order).
  @visibleForTesting
  Future<void> backgroundSeedBypassCachesForTest() =>
      _backgroundSeedBypassCaches();

  Future<void> _backgroundSeedBypassCaches() async {
    try {
      await seedBypassHeaderCaches(
        configService: remoteConfigService,
        legacyAdapterFor: _legacyAdapterFor,
        registryAdapterFor: (sourceId) {
          final registry =
              webViewSessionRegistry ??
              (getIt.isRegistered<WebViewSessionRegistry>()
                  ? getIt<WebViewSessionRegistry>()
                  : null);
          return registry?.get(sourceId);
        },
      );
    } catch (_) {}
  }

  Future<void> _backgroundOfflineCheck(String contentId) async {
    try {
      final available = await offlineContentManager.isContentAvailableOffline(
        contentId,
      );
      if (available && !isClosed && state.content?.id == contentId) {
        // Update badge only, don't reload content while reading
        _logger.i(
          '🔄 Background offline check: $contentId is offline available',
        );
      }
    } catch (_) {}
  }

  Future<void> _fetchOnlineDetailsInBackground(
    String contentId, {
    String? sourceId,
  }) async {
    try {
      // For composite chapter IDs (e.g. "doctors-rebirth/234"), extract only
      // the parent slug for the series detail request. Using the full composite
      // ID would build an invalid URL like /series/doctors-rebirth/234 → 404.
      final parentId = _extractParentContentId(contentId);
      await getContentDetailUseCase(
        GetContentDetailParams.fromString(parentId, sourceId: sourceId),
      );
      // Results are cached by repository, so next load handles it.
      // We don't update current UI to avoid jarring changes while reading.
    } catch (e) {
      // Ignore background errors
    }
  }

  Future<ReaderSettingsEntity> _loadReaderSettingsEntityOptimized() async {
    try {
      return await getReaderSettingsUseCase();
    } catch (e) {
      _logger.w('Failed to load reader settings, using defaults: $e');
      return const ReaderSettingsEntity();
    }
  }

  Future<void> _recordReadingStreak(String contentId) async {
    try {
      final repo =
          userDataRepository ??
          (getIt.isRegistered<UserDataRepository>()
              ? getIt<UserDataRepository>()
              : null);
      await repo?.recordReadingDay(contentId: contentId);
    } catch (e) {
      _logger.w('Failed to record reading streak: $e');
    }
  }

  Future<void> _handlePostLoadSetup(ReaderSettingsEntity savedSettings) async {
    try {
      if (savedSettings.keepScreenOn) {
        await WakelockPlus.enable();
      }

      _startReadingTimer();

      await _saveToHistory();
    } catch (e) {
      _logger.w('Post-load setup failed: $e');
    }
  }

  // Fires the recommendation refresh bus once per content when reading
  // passes 90% completion (spec 7.1). Page-by-page saves below the
  // threshold stay silent so the engine is not recomputed per page turn.
  void _maybeRequestRecommendationRefresh(
    String historyContentId,
    int page,
    int totalPages,
    String sourceId,
  ) {
    if (totalPages <= 0) return;
    if (page / totalPages < 0.9) return;
    final key = '$sourceId|$historyContentId';
    if (_lastRecRefreshKey == key) return;
    _lastRecRefreshKey = key;
    RecommendationRefreshBus.requestGlobalRefresh();
  }

  Future<void> _saveToHistory() async {
    if (state.isOfflineMode == true) return;
    final chapterData = state.chapterData;
    if (chapterData != null &&
        chapterData.images.isEmpty &&
        chapterData.hasVideo) {
      return;
    }

    try {
      _logger.d('📝 _saveToHistory called');
      _logger.d(
        '   state.currentChapter: ${state.currentChapter?.title ?? "NULL"}',
      );
      _logger.d(
        '   state.currentChapter.id: ${state.currentChapter?.id ?? "NULL"}',
      );
      _logger.d('   state.content.id: ${state.content!.id}');

      int? chapterIndex;
      if (state.currentChapter != null && state.content?.chapters != null) {
        chapterIndex = state.content!.chapters!.indexWhere(
          (c) => c.id == state.currentChapter!.id,
        );
      }

      String? chapterId = state.currentChapter?.id;
      String? chapterTitle = state.currentChapter?.title;

      _logger.d('   Initial chapterId: $chapterId');
      _logger.d('   Initial chapterTitle: $chapterTitle');

      // If currentChapter is null but content.id looks like a chapter ID, use it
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
          _logger.d('📝 Using content.id as chapterId: $chapterId');
        }
      }

      // chapterTitle may contain "-chapter-", use as fallback ID
      if ((chapterId == null || chapterId.isEmpty) &&
          chapterTitle != null &&
          chapterTitle.isNotEmpty &&
          chapterTitle.contains('-chapter-')) {
        chapterId = chapterTitle;
        _logger.d('📝 Using chapterTitle as chapterId: $chapterId');
      }

      _logger.d('   Final chapterId: $chapterId');
      _logger.d('   _parentContent.id: ${_parentContent?.id ?? "NULL"}');

      final bool isChapterMode = chapterId != null && chapterId.isNotEmpty;
      final String historyContentId;
      final String? historyParentId;

      if (isChapterMode) {
        historyContentId = chapterId;
        historyParentId = _parentContent?.id;
      } else {
        historyContentId = state.content!.id;
        historyParentId = null;
        _logger.d('📖 NON-CHAPTER MODE: contentId=$historyContentId');
      }

      final safePage = _clampToPages(
        _lastTrackedPage,
        state.content!.pageCount,
      );

      final params = AddToHistoryParams.fromString(
        historyContentId,
        safePage,
        state.content!.pageCount,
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

      _logger.d(
        '📤 Saving history with contentId: ${params.contentId.value}, parentId: ${params.parentId}, chapterId: ${params.chapterId}',
      );
      await addToHistoryUseCase(params);
      _maybeRequestRecommendationRefresh(
        historyContentId,
        safePage,
        state.content!.pageCount,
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
        'Failed to save reading progress to history',
        error: e,
        stackTrace: stackTrace,
      );
      // Log error but don't emit error state for history saving
    }
  }

  Future<void> _saveReaderPosition() async {
    if (state.content == null) return;
    final chapterData = state.chapterData;
    if (chapterData != null &&
        chapterData.images.isEmpty &&
        chapterData.hasVideo) {
      return;
    }

    try {
      final position = ReaderPosition.create(
        contentId: state.content!.id,
        currentPage: _lastTrackedPage,
        totalPages: state.content!.pageCount,
        title: state.content!.title,
        coverUrl: state.content!.coverUrl,
        readingTimeMinutes: (state.readingTimer?.inMinutes ?? 0),
      );
      // if (position.currentPage <= position.totalPages) {
      await saveReaderPositionUseCase(position);
      // }
      // _logger.i(
      //     '✅ Saved reader position: ${state.content!.id} at page ${state.currentPage}/${state.content!.pageCount}');
    } catch (e) {
      _logger.e('Failed to save reader position: $e');
      // Don't emit error state for position saving
    }
  }

  Future<int> _restoreReaderPosition(String contentId) async {
    try {
      final position = await getReaderPositionUseCase(contentId);
      if (position != null) {
        _logger.i(
          '📖 Restored reader position: $contentId at page ${position.currentPage}/${position.totalPages}',
        );
        return position.currentPage;
      }
    } catch (e) {
      _logger.e('Failed to restore reader position: $e');
    }

    return 1;
  }

  void _startReadingTimer() {
    _logger.i('start reading timer');
    _readingTimer?.cancel();
    _readingTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!isClosed) {
        final currentTimer = state.readingTimer ?? Duration.zero;
        emit(state.copyWithTimer(currentTimer + const Duration(seconds: 1)));
      } else {
        // Cancel timer if cubit is closed
        timer.cancel();
      }
    });
    _logger.i('end reading timer');
  }

  void _stopReadingTimer() {
    _readingTimer?.cancel();
    _readingTimer = null;
  }

  void _startAutoHideTimer() {
    _stopAutoHideTimer();
    // Focus Mode gate: when the user disabled auto-hide, the chrome stays.
    if (!_autoHideUiEnabled) return;
    // Delay comes from the user preference / remote config (see
    // [_refreshReaderDisplayPrefs]), never a hardcoded constant.
    _autoHideTimer = Timer(_autoHideDelay, () {
      // Check if cubit is still active before calling hideUI
      if (!isClosed && (state.showUI ?? false)) {
        hideUI();
      }
    });
  }

  // Extracts the parent content ID from a composite chapter ID.
  ///
  // Komikcast and similar sources store chapter IDs as composite slugs:
  //   - "doctors-rebirth/234"  → parent = "doctors-rebirth"
  //   - "doctor-rebirth/chapter/234" → parent = "doctors-rebirth"
  ///
  // Returns the original [contentId] if it is not a composite ID (i.e. no `/`).
  String _extractParentContentId(String contentId) {
    final trimmed = contentId.trim();
    final slashIndex = trimmed.indexOf('/');
    if (slashIndex <= 0) return trimmed; // not composite, return as-is
    return trimmed.substring(0, slashIndex);
  }

  // Check if contentId is a Crotpedia chapter ID
  // Crotpedia chapter IDs typically contain "chapter" in the slug
  // e.g., "manga-name-chapter-1-bahasa-indonesia"
  bool _isCrotpediaChapterId(String contentId, {String? sourceId}) {
    return ChapterIdClassifier.isCrotpediaChapterId(
      contentId,
      sourceId: sourceId,
    );
  }

  /// Returns true when [candidate] is non-null and matches [explicitSource]
  /// (or when no explicit source was requested).
  static bool _offlineMatchesSource(
    Content? candidate,
    String? explicitSource,
  ) {
    if (candidate == null) return false;
    final wanted = explicitSource?.trim();
    if (wanted == null || wanted.isEmpty) return true;
    final actual = candidate.sourceId.trim();
    return actual.isEmpty || actual == wanted;
  }

  String? _resolveSourceHint({
    String? explicitSourceId,
    Content? preloadedContent,
    Content? parentContent,
  }) {
    final explicit = explicitSourceId?.trim();
    if (explicit != null && explicit.isNotEmpty) {
      return explicit;
    }

    final preloadedSource = preloadedContent?.sourceId.trim();
    if (preloadedSource != null && preloadedSource.isNotEmpty) {
      return preloadedSource;
    }

    final parentSource = parentContent?.sourceId.trim();
    if (parentSource != null && parentSource.isNotEmpty) {
      return parentSource;
    }

    final stateSource = state.content?.sourceId.trim();
    if (stateSource != null && stateSource.isNotEmpty) {
      return stateSource;
    }

    return null;
  }

  void handleLifecyclePause() {
    if (_isBackgrounded) return;
    _isBackgrounded = true;

    _wasKeepScreenOnBeforePause = state.keepScreenOn ?? false;

    _stopReadingTimer();

    // Fire-and-forget: disable wakelock in background
    WakelockPlus.disable().catchError((_) {});
  }

  void handleLifecycleResume() {
    if (!_isBackgrounded) return;
    _isBackgrounded = false;

    if (_wasKeepScreenOnBeforePause) {
      WakelockPlus.enable().catchError((_) {});
    }

    _startReadingTimer();
  }

  void _stopAutoHideTimer() {
    _autoHideTimer?.cancel();
    _autoHideTimer = null;
  }

  @override
  Future<void> close() async {
    // Reset lifecycle state in case we're closed while backgrounded
    _isBackgrounded = false;
    _wasKeepScreenOnBeforePause = false;

    // Stop timers
    _stopReadingTimer();
    _stopAutoHideTimer();

    // Save final reading progress
    await _saveToHistory();

    // Disable wakelock
    await WakelockPlus.disable();

    return super.close();
  }
}
