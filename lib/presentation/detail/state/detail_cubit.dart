import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:kuron_generic/kuron_generic.dart' show ReaderContentFilter;
import 'package:kuron_native/kuron_native.dart';
import 'package:kuron_special/kuron_special.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../domain/value_objects/source_video_layout.dart';
import '../../../domain/value_objects/value_objects.dart';
import '../../../domain/usecases/base_usecase.dart';
import '../../../domain/usecases/content/content_usecases.dart';
import '../../../domain/usecases/content/get_chapter_images_usecase.dart';
import '../../../domain/usecases/favorites/favorites_usecases.dart';
import '../../../domain/usecases/history/watch_progress_usecases.dart';
import '../../../domain/repositories/repositories.dart';
import '../../../core/models/image_metadata.dart';
import '../../../core/utils/native_theme_helper.dart';
import '../../../core/utils/offline_content_manager.dart';
import '../../../core/services/image_metadata_service.dart';
import '../../../core/services/hls_download_service.dart';
import '../../../core/services/notification_service.dart';
import '../../cubits/base/base_cubit.dart';

import 'package:kuron_core/kuron_core.dart';

import '../../../core/utils/error_message_utils.dart';
import '../../../domain/entities/history.dart';
import '../../../domain/entities/watch_progress.dart';
import '../../../core/config/config_models.dart';
import '../../../core/config/remote_config_service.dart';
import '../../../core/config/source_video_profile_resolver.dart';
import '../../../core/services/source_auth_service.dart';
import '../../../core/services/language_service.dart';
import '../../../core/utils/source_url_resolver.dart';
import '../../utils/chapter_language_presenter.dart';
import '../../cubits/comments/comments_cubit.dart';
import 'detail_video_state.dart';

export 'detail_video_state.dart';

part 'detail_state.dart';

/// Safety margin before a signed stream URL's `expiresAt` when deciding
/// whether cached [ChapterData] is still usable. Expired Iwara URLs answer
/// 403, so reuse within this margin must trigger a fresh fetch instead.
const kChapterDataExpiryMargin = Duration(seconds: 60);

/// Opens [url] in the ordinary authorized in-app browser for visible
/// reading. Returns the native result map (`cancelled: true` on explicit
/// user Back with no history when `readerSession` is set). [hideSelectors]
/// carries validated declarative ad-slot tokens only; empty disables
/// filtering.
typedef VisibleReaderLauncher = Future<Map<String, dynamic>?> Function({
  required String url,
  required bool readerSession,
  List<String>? hideSelectors,
});

/// Default [VisibleReaderLauncher]: plain visible WebView with no extraction
/// scripts or DOM selectors, so closing it can never seed a chapter load.
Future<Map<String, dynamic>?> _openVisibleReader({
  required String url,
  required bool readerSession,
  List<String>? hideSelectors,
}) => KuronNative.instance.showLoginWebView(
  url: url,
  backgroundColor: NativeThemeHelper.backgroundColorHex,
  textColor: NativeThemeHelper.textColorHex,
  readerSession: readerSession,
  contentHideSelectors: (hideSelectors == null || hideSelectors.isEmpty)
      ? null
      : hideSelectors,
);

/// True when [data] carries playable content whose signed URLs (if any) stay
/// valid beyond [kChapterDataExpiryMargin]. Stream-only data with empty
/// [ChapterData.images] counts as playable; sources without `expiresAt` are
/// treated as fresh. Null or unplayable (expired) data returns false so the
/// caller falls through to a fresh fetch.
bool isChapterDataFresh(ChapterData? data, {DateTime? now}) {
  if (data == null) return false;
  final sources = data.effectiveVideoSources;
  final playable =
      data.images.isNotEmpty ||
      sources.isNotEmpty ||
      (data.fallbackPageUrl?.trim().isNotEmpty ?? false);
  if (!playable) return false;
  final nowUtc = (now ?? DateTime.now()).toUtc();
  final cutoff = nowUtc.add(kChapterDataExpiryMargin);
  for (final source in sources) {
    final expiresAt = source.expiresAt?.toUtc();
    if (expiresAt != null && !expiresAt.isAfter(cutoff)) {
      return false;
    }
  }
  return true;
}

bool shouldReuseEmbeddedRelated(Content content) {
  return content.sourceId == 'mangafire' || content.relatedContent.isNotEmpty;
}

/// Fills a missing detail title/cover from the tapped card's
/// [preloaded] content. A fetched title that is empty or the literal
/// placeholder "Unknown" (trimmed, case-insensitive) yields to a real
/// preloaded title; an empty fetched cover yields to a non-empty
/// preloaded cover. Non-empty fetched values always win, and a
/// preloaded item for a different content id is ignored.
Content applyPreloadedContentFallback(Content detail, {Content? preloaded}) {
  final pre = preloaded;
  if (pre == null) return detail;
  if (pre.id.trim().isEmpty ||
      detail.id.trim().isEmpty ||
      pre.id != detail.id) {
    return detail;
  }
  if (pre.sourceId.trim().isEmpty ||
      detail.sourceId.trim().isEmpty ||
      pre.sourceId.trim() != detail.sourceId.trim()) {
    return detail;
  }
  final detailTitle = detail.title.trim();
  final preloadedTitle = pre.title.trim();
  final titleIsMissing =
      detailTitle.isEmpty || detailTitle.toLowerCase() == 'unknown';
  final preloadedTitleIsUsable =
      preloadedTitle.isNotEmpty && preloadedTitle.toLowerCase() != 'unknown';
  final title = titleIsMissing && preloadedTitleIsUsable
      ? pre.title
      : detail.title;
  final coverUrl =
      detail.coverUrl.trim().isEmpty && pre.coverUrl.trim().isNotEmpty
      ? pre.coverUrl
      : detail.coverUrl;
  if (title == detail.title && coverUrl == detail.coverUrl) return detail;
  return detail.copyWith(title: title, coverUrl: coverUrl);
}

/// Whether a fetched chapter is worth opening the reader for.
///
/// A stream-only chapter (video/HLS, issue #68) has no pages at all and is
/// still readable — the reader plays it. `images.isEmpty` on its own is the
/// "image logic" trap that stopped the reader from ever opening.
bool isChapterReadable({
  required List<String> images,
  required int streamCount,
}) => images.isNotEmpty || streamCount > 0;

/// Returns the normalized HTTP(S) URL for an explicitly verified text-only
/// chapter only when it has no images or video and matches [sourceBaseUrl]'s
/// exact origin. Fails closed (returns null) for any foreign, unsafe, or
/// malformed URL.
String? authorizedTextChapterUrl(ChapterData? data, {String? sourceBaseUrl}) {
  if (data == null || !data.isTextChapter) return null;
  final rawUrl = data.textPageUrl?.trim() ?? '';
  final targetUri = Uri.tryParse(rawUrl);
  final baseUri = Uri.tryParse(sourceBaseUrl?.trim() ?? '');
  if (baseUri == null ||
      targetUri == null ||
      (baseUri.scheme != 'http' && baseUri.scheme != 'https') ||
      (targetUri.scheme != 'http' && targetUri.scheme != 'https') ||
      baseUri.host.isEmpty ||
      targetUri.host.isEmpty ||
      targetUri.userInfo.isNotEmpty ||
      targetUri.origin != baseUri.origin) {
    return null;
  }
  return targetUri.toString();
}

List<Chapter> mergeChaptersById(
  List<Chapter> existing,
  List<Chapter> incoming,
) {
  final merged = <Chapter>[...existing];
  final seenIds = merged.map((chapter) => chapter.id).toSet();
  for (final chapter in incoming) {
    if (seenIds.add(chapter.id)) {
      merged.add(chapter);
    }
  }
  return merged;
}

// Cubit for managing content detail view and favorite toggle
// Simple state management for detail screen operations
class DetailCubit extends BaseCubit<DetailState> {
  DetailCubit({
    required this._getContentDetailUseCase,
    required this._getRelatedContentUseCase,
    required this._getContentChaptersUseCase,
    required this._addToFavoritesUseCase,
    required this._removeFromFavoritesUseCase,
    required this._userDataRepository,
    required this._imageMetadataService,
    required this._contentSourceRegistry,
    required this._offlineContentManager,
    this._sourceAuthService,
    this._remoteConfigService,
    this._languageService,
    this._commentsCubitFactory,
    this._sourceVideoProfileResolver,
    this._getWatchEpisodesUseCase,
    this._getChapterImagesUseCase,
    this._notificationService,
    this.hlsDownloads = const HlsDownloadService(),
    this._visibleReaderLauncher = _openVisibleReader,
    this._isSourceDisabled,
    required super.logger,
  }) : super(initialState: const DetailInitial());

  final GetContentDetailUseCase _getContentDetailUseCase;
  final GetRelatedContentUseCase _getRelatedContentUseCase;
  final GetContentChaptersUseCase _getContentChaptersUseCase;
  final AddToFavoritesUseCase _addToFavoritesUseCase;
  final RemoveFromFavoritesUseCase _removeFromFavoritesUseCase;
  final UserDataRepository _userDataRepository;
  final ImageMetadataService _imageMetadataService;
  final ContentSourceRegistry _contentSourceRegistry;
  final OfflineContentManager _offlineContentManager;
  final SourceAuthService? _sourceAuthService;
  final RemoteConfigService? _remoteConfigService;
  final LanguageService? _languageService;
  final CommentsCubit Function()? _commentsCubitFactory;
  final SourceVideoProfileResolver? _sourceVideoProfileResolver;
  final GetWatchEpisodesUseCase? _getWatchEpisodesUseCase;
  final GetChapterImagesUseCase? _getChapterImagesUseCase;
  final NotificationService? _notificationService;
  final HlsDownloadService hlsDownloads;
  final VisibleReaderLauncher _visibleReaderLauncher;
  final bool Function(String sourceId)? _isSourceDisabled;

  static const int _maxInitialLanguageLanes = 6;
  static const int _initialLaneConcurrency = 2;

  String? _lastSourceId;
  int _loadGeneration = 0;
  int _chapterLaneGeneration = 0;

  /// Last card passed to [loadContentDetail], retained so retry and
  /// refresh can reapply the same title/cover fallback.
  Content? _lastPreloadedContent;

  /// Cancellation callbacks registered by the in-flight detail fetch
  /// (possibly several bridges per fetch). Invoked and cleared when
  /// a newer load supersedes this one or the cubit closes.
  List<void Function()> _detailAbortCallbacks = [];
  int _episodeResolveGeneration = 0;
  // Serializes WebView-backed MangaFire chapter/volume fetches so a tab
  // switch (Chapters <-> Volumes) never spawns a second headless WebView
  // while the previous request is still active.
  Future<void>? _mangafireInFlight;
  // Tracks (sourceId, scanGroup, language) lanes known to be completely loaded
  // (e.g. MangaFire api/v2 fetchAllChaptersOrVolumes returned through last_page).
  final Set<String> _fullyLoadedChapterLanes = <String>{};
  // Chapter languages requested by the search filter that led here
  // (MangaDex `availableTranslatedLanguage[]`). Applied to the initial
  // chapter load; English fallback is preserved by the lane presenter
  // when a requested language has no chapters.
  List<String>? _requestedChapterLanguages;

  /// Requested chapter languages from the latest `loadContentDetail` call.
  List<String>? get requestedChapterLanguagesForTesting =>
      _requestedChapterLanguages;

  RemoteConfigService? get remoteConfigService => _remoteConfigService;
  NotificationService? get notificationService => _notificationService;

  SourceVideoLayout resolveVideoLayout(String? sourceId) {
    final normalized = sourceId?.trim() ?? '';
    if (normalized.isEmpty) return SourceVideoLayout.none;
    return _sourceVideoProfileResolver?.layoutFor(normalized) ??
        SourceVideoLayout.none;
  }

  CommentsCubit createCommentsCubit() {
    if (_commentsCubitFactory != null) {
      return _commentsCubitFactory();
    }
    throw StateError('CommentsCubit factory not configured');
  }

  bool isFeatureEnabled(
    String sourceId,
    bool Function(FeatureConfig) predicate,
  ) {
    return _remoteConfigService?.isFeatureEnabled(sourceId, predicate) ?? true;
  }

  MaintenanceInfo? getFeatureMaintenance(String source, String feature) {
    return _remoteConfigService?.getFeatureMaintenance(source, feature);
  }

  Map<String, dynamic>? getRawConfig(String sourceId) {
    return _remoteConfigService?.getRawConfig(sourceId);
  }

  bool hasPagination(String sourceId) {
    final rawConfig = _remoteConfigService?.getRawConfig(sourceId);
    return rawConfig != null &&
        (((rawConfig['scraper'] as Map?)?.cast<String, dynamic>()['selectors']
                            as Map?)
                        ?.cast<String, dynamic>()['reader']
                    as Map?)
                ?.containsKey('pagination') ==
            true;
  }

  String? buildContentUrl(Content content) {
    final remoteConfig = _remoteConfigService;
    if (remoteConfig == null) return null;
    return SourceUrlResolver.buildContentUrl(
      remoteConfigService: remoteConfig,
      sourceId: content.sourceId,
      contentId: content.id,
    );
  }

  Map<String, String>? getImageDownloadHeaders(
    String sourceId, {
    required String imageUrl,
  }) {
    return _contentSourceRegistry
        .getSource(sourceId)
        ?.getImageDownloadHeaders(imageUrl: imageUrl);
  }

  String resolveDisplayLanguage(Content content) {
    final lang = content.language.toLowerCase();
    if (lang.isNotEmpty && lang != 'unknown') {
      return _languageService?.displayName(lang) ?? lang;
    }
    final rawConfig = _remoteConfigService?.getRawConfig(content.sourceId);
    final defaultLang = (rawConfig?['defaultLanguage'] as String?)
        ?.toLowerCase();
    if (defaultLang != null && defaultLang.isNotEmpty) {
      return _languageService?.displayName(defaultLang) ?? defaultLang;
    }
    return content.language;
  }

  String resolveLanguageDisplayName(String normalized) {
    final service = _languageService;
    if (service == null) return normalized;
    return service.resolve(normalized)?.displayName ??
        (normalized.contains('-')
            ? service.displayName(normalized.split('-').first)
            : service.displayName(normalized));
  }

  String resolveLanguageLabel(String code, {String? defaultLabel}) {
    final normalized = ChapterLanguagePresenter.normalize(code);
    if (normalized == unknownChapterLanguageKey) {
      return defaultLabel ?? 'Language';
    }
    final displayName = resolveLanguageDisplayName(normalized);
    return '$displayName (${normalized.toUpperCase()})';
  }

  bool supportsOnlineFavorites(String sourceId) {
    return _sourceAuthService?.supportsOnlineFavoritesWrite(sourceId) ?? false;
  }

  Future<bool> hasOnlineSession(String sourceId) async {
    return await _sourceAuthService?.hasSession(sourceId) ?? false;
  }

  Future<bool> toggleOnlineFavorite({
    required String sourceId,
    required int galleryId,
  }) async {
    final authService = _sourceAuthService;
    if (authService == null) {
      throw StateError('SourceAuthService is not available');
    }
    final status = await authService.checkFavorite(
      sourceId: sourceId,
      galleryId: galleryId,
    );
    if (status.favorited) {
      await authService.removeFavorite(
        sourceId: sourceId,
        galleryId: galleryId,
      );
      return false;
    } else {
      await authService.addFavorite(sourceId: sourceId, galleryId: galleryId);
      return true;
    }
  }

  static int resolveMangaFirePageLimitForTesting(String? scanGroup) =>
      scanGroup == 'Volume' ? 30 : 20;

  bool isMangaFireV2Api() {
    final cfg = _remoteConfigService?.getRawConfig('mangafire');
    final detailEndpoint =
        (cfg?['api'] as Map?)?['endpoints']?['detail']?.toString() ?? '';
    return detailEndpoint.startsWith('/api/v2/titles/');
  }

  String _laneCompletionKey({
    required String sourceId,
    required String languageKey,
    String? scanGroup,
  }) {
    final normalizedGroup = (scanGroup != null && scanGroup.isNotEmpty)
        ? scanGroup
        : 'Chapter';
    final normalizedLang = ChapterLanguagePresenter.normalize(languageKey);
    return '$sourceId:$normalizedGroup:$normalizedLang';
  }

  bool isChapterLaneFullyLoaded({
    required String sourceId,
    required String languageKey,
    String? scanGroup,
  }) {
    return _fullyLoadedChapterLanes.contains(
      _laneCompletionKey(
        sourceId: sourceId,
        languageKey: languageKey,
        scanGroup: scanGroup,
      ),
    );
  }

  void markChapterLaneFullyLoaded({
    required String sourceId,
    required String languageKey,
    String? scanGroup,
  }) {
    _fullyLoadedChapterLanes.add(
      _laneCompletionKey(
        sourceId: sourceId,
        languageKey: languageKey,
        scanGroup: scanGroup,
      ),
    );
  }

  int resolveChapterPageLimit(String sourceId, {String? scanGroup}) {
    if (sourceId == 'mangafire') {
      return resolveMangaFirePageLimitForTesting(scanGroup);
    }
    final cfg = _remoteConfigService?.getRawConfig(sourceId);
    final chapterCfg =
        (cfg?['api']?['detail']?['chapters'] as Map?) ??
        (cfg?['api']?['chapters'] as Map?);
    final endpoint = chapterCfg?['endpoint']?.toString() ?? '';
    final match = RegExp(r'limit=(\d+)').firstMatch(endpoint);
    return match != null ? int.parse(match.group(1)!) : 100;
  }

  Future<({List<Chapter> newChapters, bool isFullyLoaded, int nextPage})>
  loadMoreChaptersForBottomSheet({
    required String contentId,
    required String sourceId,
    required String languageKey,
    required List<Chapter> currentChapters,
    String? scanGroup,
    int? page,
  }) async {
    final limit = resolveChapterPageLimit(sourceId, scanGroup: scanGroup);
    final loadedForLang = currentChapters
        .where(
          (c) =>
              (scanGroup == null ||
                  c.scanGroup == null ||
                  c.scanGroup == scanGroup) &&
              ChapterLanguagePresenter.normalize(c.language) ==
                  ChapterLanguagePresenter.normalize(languageKey),
        )
        .length;
    final isPageSource = sourceId == 'mangafire';
    final requestPage = page ?? (loadedForLang ~/ limit) + 1;
    final next = await _runSerializedChapterFetch(
      GetContentChaptersParams(
        contentId: ContentId(contentId),
        sourceId: sourceId,
        language: languageKey,
        // Use explicit page cursor when supplied; otherwise floor division + 1
        // so a partial page (e.g. 13/20) re-fetches and dedupes its remainder.
        page: isPageSource ? requestPage : null,
        offset: isPageSource ? null : loadedForLang,
        scanGroup: scanGroup ?? 'Chapter',
      ),
    );
    final existingIds = currentChapters.map((chapter) => chapter.id).toSet();
    final nextChapters = next
        .where((chapter) => existingIds.add(chapter.id))
        .toList(growable: false);
    final isFullyLoaded = isPageSource
        ? (next.isEmpty ||
              (isMangaFireV2Api() && requestPage > 1 && nextChapters.isEmpty))
        : next.length < limit;
    // Completion is committed by the caller after it checks mounted/active
    // state and merges the rows, so dismissing mid-fetch never hides Load more.
    return (
      newChapters: nextChapters,
      isFullyLoaded: isFullyLoaded,
      nextPage: requestPage + 1,
    );
  }

  // Per-language expanded chapter lists kept outside state so they survive
  // cubit rebuilds and language switches without cross-pollution.
  final Map<String, List<Chapter>> _allChaptersByLang = {};

  List<String>? _normalizeRequestedLanguages(List<String>? requested) {
    if (requested == null) return null;
    final seen = <String>[];
    for (final raw in requested) {
      final normalized = raw.trim().toLowerCase();
      if (normalized.isEmpty || normalized == 'all') continue;
      if (!seen.contains(normalized)) seen.add(normalized);
    }
    return seen.isEmpty ? null : List.unmodifiable(seen);
  }

  String _chapterCacheKey(String? language, {String? scanGroup}) {
    final lang = language ?? 'default';
    return scanGroup != null && scanGroup.isNotEmpty
        ? '$scanGroup:$lang'
        : lang;
  }

  // Save expanded chapter list from bottom sheet, keyed by scanGroup + language.
  void setAllChapters(
    List<Chapter> chapters, {
    String? sourceId,
    String? language,
    String? scanGroup,
  }) {
    final key = _chapterCacheKey(language, scanGroup: scanGroup);
    _allChaptersByLang[key] = chapters;
    final currentState = state;
    if (currentState is DetailLoaded) {
      final merged = mergeChaptersById(
        currentState.content.chapters ?? const <Chapter>[],
        chapters,
      );
      emit(
        currentState.copyWith(
          content: currentState.content.copyWith(chapters: merged),
          lastUpdated: DateTime.now(),
        ),
      );
    }
  }

  // Get chapters for a given language. Returns null for unknown language.
  List<Chapter>? chaptersByLang(String? language, {String? scanGroup}) {
    final scopedKey = _chapterCacheKey(language, scanGroup: scanGroup);
    if (language != null && _allChaptersByLang.containsKey(scopedKey)) {
      return _allChaptersByLang[scopedKey];
    }
    if (scanGroup == null &&
        language != null &&
        _allChaptersByLang.containsKey(language)) {
      return _allChaptersByLang[language];
    }
    return null;
  }

  /// Invokes and clears every registered detail-fetch abort callback.
  /// Superseded fetches surface as cancelled errors that the
  /// generation guard in [loadContentDetail] silently discards.
  void _cancelDetailAborts() {
    final callbacks = _detailAbortCallbacks;
    _detailAbortCallbacks = [];
    for (final callback in callbacks) {
      try {
        callback();
      } catch (_) {
        // One faulty bridge must not block cancelling the rest.
      }
    }
  }

  @override
  Future<void> close() {
    _cancelDetailAborts();
    return super.close();
  }

  // Load content detail by ID
  Future<void> loadContentDetail(
    String contentId, {
    String? sourceId,
    List<String>? requestedLanguages,
    Content? preloadedContent,
  }) async {
    final generation = ++_loadGeneration;
    // A new detail load supersedes the previous fetch: abort its
    // HTTP work instead of letting it run to completion.
    _cancelDetailAborts();
    _lastPreloadedContent = preloadedContent;
    // A new detail load supersedes any in-flight chapter-lane fetch.
    _chapterLaneGeneration++;
    final normalizedSourceId = (sourceId != null && sourceId.trim().isNotEmpty)
        ? sourceId.trim()
        : null;
    _lastSourceId = normalizedSourceId;
    _requestedChapterLanguages = _normalizeRequestedLanguages(
      requestedLanguages,
    );
    _allChaptersByLang.clear();
    _fullyLoadedChapterLanes.clear();
    try {
      logInfo('Loading content detail for ID: $contentId');
      emit(const DetailLoading());

      final params =
          GetContentDetailParams.fromString(
            contentId,
            sourceId: normalizedSourceId,
          ).copyWith(
            onCancel: (abort) {
              if (generation == _loadGeneration && !isClosed) {
                _detailAbortCallbacks.add(abort);
              } else {
                abort();
              }
            },
          );
      final fetchedContent = await _getContentDetailUseCase(params);

      if (isClosed || generation != _loadGeneration) return;

      final content = applyPreloadedContentFallback(
        fetchedContent,
        preloaded: preloadedContent,
      );

      // Check if content is favorited
      // For Crotpedia, we might need to check remote status if possible,
      // but usually we rely on local state or initial fetch status.
      // CrotpediaSource.getDetail should ideally return 'favorites' status if available.
      // Current implementation relies on UserDataRepository (Local DB) for 'isFavorited'.
      // If we want Crotpedia bookmarks to be source-of-truth, we may need to adjust.
      // BUT for now, let's keep consistency:
      // If Crotpedia, we might check local DB too? No, logic says Crotpedia bookmarks are REMOTE.
      // So checking _userDataRepository.isFavorite(contentId) might be wrong for Crotpedia if it's not synced.
      // Assuming 'isFavorited' in DetailLoaded is primarily for UI toggle state.

      bool isFavorited = false;
      if (content.sourceId == SourceType.crotpedia.id) {
        // Crotpedia content entity might have favorited status from source if parser supports it
        // But current parser just aggregates chapters.
        // We'll rely on what getDetail returns or check local if we decide to sync.
        // For now, let's assume getDetail sets content.favorites > 0 if bookmarked?
        // No, CrotpediaSource returns content.favorites = 0 (not available).
        // So we probably need to check local DB if we treat it as hybrid,
        // OR just assume false until user toggles (which is bad UX).
        // Ideally, CrotpediaSource should check bookmark status during getDetail if logged in.
        // Let's stick to existing code for now and refine if needed.
        isFavorited = await _checkIfFavorited(
          contentId,
          sourceId: content.sourceId,
        );
      } else {
        isFavorited = await _checkIfFavorited(
          contentId,
          sourceId: content.sourceId,
        );
      }

      if (isClosed || generation != _loadGeneration) return;

      // Generate image metadata for performance optimization
      final imageMetadata = await generateImageMetadata(
        contentId,
        content.imageUrls,
      );

      if (isClosed || generation != _loadGeneration) return;

      // Load chapter history
      final chapterHistoryList = await _userDataRepository.getAllChapterHistory(
        contentId,
      );
      final chapterHistory = {
        for (var history in chapterHistoryList) history.chapterId!: history,
      };

      if (isClosed || generation != _loadGeneration) return;

      // Fetch related content and comments in parallel (non-blocking)
      List<Content>? relatedContent;
      List<Comment>? comments;

      try {
        // Get the content source to call getRelated and getComments
        final isDisabled = _isSourceDisabled?.call(content.sourceId) ?? false;
        final source = isDisabled
            ? null
            : _contentSourceRegistry.getSource(content.sourceId);
        if (source != null) {
          Future<List<Content>>? relatedFuture;
          if (shouldReuseEmbeddedRelated(content)) {
            relatedContent = content.relatedContent;
          } else {
            relatedFuture = source
                .getRelated(content.id)
                .catchError((_) => <Content>[]);
          }
          final commentsFuture = source
              .getComments(content.id)
              .catchError((_) => <Comment>[]);

          if (relatedFuture != null) {
            final results = await Future.wait([relatedFuture, commentsFuture]);
            relatedContent = results[0] as List<Content>;
            comments = results[1] as List<Comment>;
          } else {
            comments = await commentsFuture;
          }

          logInfo(
            'Fetched ${(relatedContent ?? const <Content>[]).length} related, ${comments.length} comments for content: ${content.id}',
          );
        }
      } catch (e, stackTrace) {
        handleError(e, stackTrace, 'fetch related/comments');
        logWarning(
          'Failed to fetch related/comments for content: ${content.id}',
        );
        // Continue anyway - not critical
      }

      if (isClosed || generation != _loadGeneration) return;

      final hasChaptersFeature = isFeatureEnabled(
        content.sourceId,
        (f) => f.chapters,
      );
      final shouldLoadChaptersAsync =
          hasChaptersFeature && (content.chapters?.isEmpty ?? true);
      final videoLayout = resolveVideoLayout(content.sourceId);
      var watchEpisodes = const <WatchProgress>[];
      if (videoLayout.isVideo && _getWatchEpisodesUseCase != null) {
        try {
          watchEpisodes = await _getWatchEpisodesUseCase(
            GetWatchEpisodesParams(
              sourceId: content.sourceId,
              contentId: content.id,
            ),
          );
        } catch (e) {
          logWarning('Failed to load watch episodes for ${content.id}: $e');
        }
      }

      if (isClosed || generation != _loadGeneration) return;

      final chapters = content.chapters ?? const <Chapter>[];
      final effectiveVideoChapters =
          videoLayout.isVideo && chapters.isEmpty && !shouldLoadChaptersAsync
          ? [
              Chapter(
                id: content.id,
                title: content.title,
                url: content.url ?? '',
              ),
            ]
          : chapters;
      final initialCta = videoLayout.isVideo
          ? resolveVideoPrimaryCta(
              chapters: effectiveVideoChapters,
              watchEpisodes: watchEpisodes,
            )
          : null;

      emit(
        DetailLoaded(
          content: content,
          isFavorited: isFavorited,
          isChaptersLoading: shouldLoadChaptersAsync,
          lastUpdated: DateTime.now(),
          imageMetadata: imageMetadata,
          chapterHistory: chapterHistory,
          relatedContent: relatedContent,
          comments: comments,
          videoState: DetailVideoState(
            videoLayout: videoLayout,
            watchEpisodes: watchEpisodes,
            selectedEpisodeId:
                initialCta?.chapter.id ??
                (chapters.isNotEmpty ? chapters.first.id : null),
          ),
        ),
      );

      // Single-video sources (tube layout, or no chapters at all) resolve
      // the episode's streams now — non-blocking — so the quality picker is
      // populated before Play instead of on first tap.
      _maybeAutoResolveSingleVideo(effectiveVideoChapters);

      if (shouldLoadChaptersAsync) {
        // Load initial chapters filtered by the source's default language
        // (e.g. English for MangaDex and MangaFire) so users see the right language first.
        // A search-filter language preference (MangaDex
        // `availableTranslatedLanguage[]`) narrows/widens this lane and seeds
        // the highlighted chip; English fallback stays in the presenter.
        final requested = _requestedChapterLanguages;
        final initialLanguage = requested != null && requested.isNotEmpty
            ? requested.first
            : (content.sourceId == 'mangafire'
                  ? (content.tags.any(
                          (t) =>
                              t.type == '__mangafire_chapter_language' &&
                              t.name.toLowerCase() == 'en',
                        )
                        ? 'en'
                        : (content.language.isNotEmpty &&
                              content.language != 'unknown')
                        ? content.language
                        : 'en')
                  : null);
        unawaited(
          _loadInitialChapters(
            content.id,
            sourceId: content.sourceId,
            language: initialLanguage,
            languages: requested,
            generation: generation,
          ),
        );
      }

      logInfo('Successfully loaded content detail: ${content.title}');
    } on LoginRequiredException catch (e) {
      if (isClosed || generation != _loadGeneration) return;

      emit(
        DetailError(
          message: e.message,
          errorType: 'login_required',
          canRetry: false,
          contentId: contentId,
          sourceId: normalizedSourceId,
          error: e,
        ),
      );
    } catch (e, stackTrace) {
      if (isClosed || generation != _loadGeneration) return;
      handleError(e, stackTrace, 'load content detail');

      final errorType = determineErrorType(e);
      final message = ErrorMessageUtils.getFriendlyErrorMessage(e);

      emit(
        DetailError(
          message: message,
          errorType: errorType,
          canRetry: isRetryableError(errorType),
          contentId: contentId,
          sourceId: normalizedSourceId,
          error: e,
        ),
      );
    }
  }

  // Load related content separately (independent API call)
  // Should be called after loadContentDetail completes successfully
  Future<void> loadRelatedContent() async {
    final currentState = state;
    if (currentState is! DetailLoaded) {
      logWarning('Cannot load related content: content not loaded');
      return;
    }

    // Skip when related content already present (embedded or parallel fetch).
    if ((currentState.content.relatedContent.isNotEmpty) ||
        ((currentState.relatedContent ?? const <Content>[]).isNotEmpty)) {
      logInfo(
        'Related content already available for: ${currentState.content.id}',
      );
      return;
    }

    if (_isSourceDisabled?.call(currentState.content.sourceId) ?? false) {
      logInfo(
        'Skipping related content for disabled source: ${currentState.content.sourceId}',
      );
      return;
    }

    // Skip sources without a related implementation to avoid useless calls.
    final source = _contentSourceRegistry.getSource(
      currentState.content.sourceId,
    );
    if (source == null || !source.supportsRelated) {
      logInfo(
        'Source does not support related content: ${currentState.content.sourceId}',
      );
      return;
    }

    try {
      logInfo('Loading related content for ID: ${currentState.content.id}');

      final contentId = ContentId(currentState.content.id);
      final relatedContents = await _getRelatedContentUseCase(
        GetRelatedContentParams(contentId: contentId, limit: 10),
      );

      if (isClosed) return;

      if (relatedContents.isNotEmpty) {
        // Create updated content with related items
        final updatedContent = Content(
          sourceId: currentState.content.sourceId,
          id: currentState.content.id,
          title: currentState.content.title,
          coverUrl: currentState.content.coverUrl,
          tags: currentState.content.tags,
          artists: currentState.content.artists,
          characters: currentState.content.characters,
          parodies: currentState.content.parodies,
          groups: currentState.content.groups,
          language: currentState.content.language,
          pageCount: currentState.content.pageCount,
          imageUrls: currentState.content.imageUrls,
          uploadDate: currentState.content.uploadDate,
          favorites: currentState.content.favorites,
          englishTitle: currentState.content.englishTitle,
          japaneseTitle: currentState.content.japaneseTitle,
          relatedContent: relatedContents,
          // CRITICAL FIX: Preserve chapters field to prevent UI from switching
          // from chapter list to "Read Now" button
          chapters: currentState.content.chapters,
        );

        emit(
          currentState.copyWith(
            content: updatedContent,
            lastUpdated: DateTime.now(),
          ),
        );

        logInfo(
          'Successfully loaded ${relatedContents.length} related content items',
        );
      } else {
        logInfo('No related content found');
      }
    } catch (e, stackTrace) {
      // Don't fail the whole page, just log the error
      handleError(e, stackTrace, 'load related content');
      logWarning('Failed to load related content: ${e.toString()}');
    }
  }

  Future<List<Chapter>> _runSerializedChapterFetch(
    GetContentChaptersParams params, {
    bool Function()? isStale,
  }) {
    if (params.sourceId != 'mangafire') {
      return _getContentChaptersUseCase(params);
    }
    final previous = _mangafireInFlight;
    final completer = Completer<List<Chapter>>();
    final current = completer.future;
    // Track completion without retaining errors on the tail future.
    final tail = current.then<void>((_) {}, onError: (_) {});
    _mangafireInFlight = tail;

    () async {
      if (previous != null) {
        await previous;
      }
      if (isClosed || (isStale?.call() ?? false)) {
        completer.complete(const <Chapter>[]);
        if (identical(_mangafireInFlight, tail)) {
          _mangafireInFlight = null;
        }
        return;
      }
      try {
        completer.complete(await _getContentChaptersUseCase(params));
      } catch (e, st) {
        completer.completeError(e, st);
      } finally {
        if (identical(_mangafireInFlight, tail)) {
          _mangafireInFlight = null;
        }
      }
    }();
    return current;
  }

  Future<void> loadChapterLane({
    required String language,
    required String scanGroup,
    int? page,
    int? limit,
  }) async {
    // Generation guard: rapid taps / refresh races resolve in order —
    // only the latest lane fetch may write to state.
    final laneGeneration = ++_chapterLaneGeneration;
    final currentState = state;
    if (currentState is! DetailLoaded) {
      return;
    }

    emit(
      currentState.copyWith(
        isChaptersLoading: true,
        clearChaptersError: true,
        clearChaptersChallengeUrl: true,
        clearChaptersChallengeUserAgent: true,
      ),
    );

    try {
      final incoming = await _runSerializedChapterFetch(
        GetContentChaptersParams(
          contentId: ContentId(currentState.content.id),
          sourceId: currentState.content.sourceId,
          language: language,
          scanGroup: scanGroup,
          page: page,
        ),
        isStale: () => laneGeneration != _chapterLaneGeneration,
      );
      if (isClosed || laneGeneration != _chapterLaneGeneration) {
        return;
      }

      final latestState = state;
      if (latestState is! DetailLoaded) {
        return;
      }

      final merged = mergeChaptersById(
        latestState.content.chapters ?? const <Chapter>[],
        incoming,
      );
      emit(
        latestState.copyWith(
          content: latestState.content.copyWith(chapters: merged),
          isChaptersLoading: false,
          clearChaptersError: true,
          clearChaptersChallengeUrl: true,
          clearChaptersChallengeUserAgent: true,
          lastUpdated: DateTime.now(),
        ),
      );
    } catch (e, stackTrace) {
      if (isClosed || laneGeneration != _chapterLaneGeneration) return;
      handleError(e, stackTrace, 'load chapter lane');
      final latestState = state;
      if (latestState is! DetailLoaded) {
        return;
      }
      final parts = _chapterErrorParts(e, latestState.content);
      emit(
        latestState.copyWith(
          isChaptersLoading: false,
          chaptersError: parts.message,
          chaptersChallengeUrl: parts.challengeUrl,
          chaptersChallengeUserAgent: parts.userAgent,
          lastUpdated: DateTime.now(),
        ),
      );
    }
  }

  List<String> _resolveInitialAdvertisedLanguages(
    Content content, {
    List<String>? requested,
  }) {
    final tagType = content.sourceId == 'mangafire'
        ? '__mangafire_chapter_language'
        : (content.sourceId == 'mangadex' ? 'available_language' : null);
    if (tagType == null) return const [];

    // MangaDex supports multi-language `translatedLanguage[]` in a single call
    // when the user explicitly narrowed via search filter.
    if (content.sourceId == 'mangadex' &&
        requested != null &&
        requested.isNotEmpty) {
      return const [];
    }

    final sourceKeys = (requested != null && requested.isNotEmpty)
        ? requested
        : content.tags.where((t) => t.type == tagType).map((t) => t.name);

    final unique = <String>{};
    for (final raw in sourceKeys) {
      final normalized = ChapterLanguagePresenter.normalize(raw);
      if (normalized.isNotEmpty && normalized != unknownChapterLanguageKey) {
        unique.add(normalized);
      }
    }
    if (unique.length < 2) return const [];

    // Prioritize EN and ID first so English is never starved behind another
    // high-volume language in a flat offset feed.
    final prioritized = <String>[
      if (unique.remove('en')) 'en',
      if (unique.remove('id')) 'id',
      ...(unique.toList()..sort()),
    ];
    return prioritized.take(_maxInitialLanguageLanes).toList(growable: false);
  }

  Future<void> _loadInitialChapters(
    String contentId, {
    required String sourceId,
    String? language,
    List<String>? languages,
    int? generation,
  }) async {
    final laneGeneration = _chapterLaneGeneration;
    final currentState = state;
    if (currentState is! DetailLoaded) {
      return;
    }

    try {
      final advertisedMultiLangs = _resolveInitialAdvertisedLanguages(
        currentState.content,
        requested: languages,
      );

      List<Chapter> incoming;
      if (advertisedMultiLangs.length >= 2) {
        final collected = <Chapter>[];
        Object? firstError;
        StackTrace? firstStack;
        var successCount = 0;
        var emittedInitial = false;
        var nextIndex = 0;

        Future<void> worker() async {
          while (true) {
            if (isClosed ||
                (generation != null && generation != _loadGeneration) ||
                laneGeneration != _chapterLaneGeneration) {
              return;
            }
            if (nextIndex >= advertisedMultiLangs.length) return;
            final lang = advertisedMultiLangs[nextIndex++];
            try {
              final laneChapters = await _runSerializedChapterFetch(
                GetContentChaptersParams(
                  contentId: ContentId(contentId),
                  sourceId: sourceId,
                  language: lang,
                  scanGroup: sourceId == 'mangafire' ? 'Chapter' : null,
                ),
                isStale: () =>
                    (generation != null && generation != _loadGeneration) ||
                    laneGeneration != _chapterLaneGeneration,
              );
              if (isClosed ||
                  (generation != null && generation != _loadGeneration) ||
                  laneGeneration != _chapterLaneGeneration) {
                return;
              }
              successCount++;
              final mergedSoFar = mergeChaptersById(collected, laneChapters);
              collected
                ..clear()
                ..addAll(mergedSoFar);

              // Emit progressively as soon as any lane returns chapters so the
              // Chapters tab unblocks immediately instead of waiting for every
              // advertised language lane to settle.
              if (collected.isNotEmpty) {
                final latestState = state;
                if (latestState is! DetailLoaded) return;
                final mergedChapters = mergeChaptersById(
                  latestState.content.chapters ?? const <Chapter>[],
                  collected,
                );
                emittedInitial = true;
                emit(
                  latestState.copyWith(
                    content: latestState.content.copyWith(
                      chapters: mergedChapters,
                    ),
                    isChaptersLoading: false,
                    clearChaptersError: true,
                    clearChaptersChallengeUrl: true,
                    clearChaptersChallengeUserAgent: true,
                    lastUpdated: DateTime.now(),
                  ),
                );
              }
            } catch (e, st) {
              firstError ??= e;
              firstStack ??= st;
            }
          }
        }

        // Run MangaFire WebView lanes strictly sequentially so two headless
        // WebViews never contend on the same SPA/cookie state.
        final maxConcurrency = sourceId == 'mangafire'
            ? 1
            : _initialLaneConcurrency;
        final workerCount = advertisedMultiLangs.length < maxConcurrency
            ? advertisedMultiLangs.length
            : maxConcurrency;
        await Future.wait([for (var i = 0; i < workerCount; i++) worker()]);

        if (isClosed ||
            (generation != null && generation != _loadGeneration) ||
            laneGeneration != _chapterLaneGeneration) {
          return;
        }
        if (successCount == 0 && firstError != null) {
          Error.throwWithStackTrace(
            firstError!,
            firstStack ?? StackTrace.current,
          );
        }
        if (emittedInitial) {
          _maybeAutoResolveSingleVideo(collected);
          return;
        }
        incoming = collected;
      } else {
        incoming = await _runSerializedChapterFetch(
          GetContentChaptersParams(
            contentId: ContentId(contentId),
            sourceId: sourceId,
            language: language,
            languages: languages,
          ),
          isStale: () =>
              (generation != null && generation != _loadGeneration) ||
              laneGeneration != _chapterLaneGeneration,
        );
      }

      if (isClosed ||
          (generation != null && generation != _loadGeneration) ||
          laneGeneration != _chapterLaneGeneration) {
        return;
      }

      final latestState = state;
      if (latestState is! DetailLoaded) {
        return;
      }

      final mergedChapters = incoming.isEmpty
          ? (latestState.content.chapters ?? const <Chapter>[])
          : mergeChaptersById(
              latestState.content.chapters ?? const <Chapter>[],
              incoming,
            );
      final effectiveVideoChapters =
          latestState.videoState.videoLayout.isVideo && mergedChapters.isEmpty
          ? [
              Chapter(
                id: latestState.content.id,
                title: latestState.content.title,
                url: latestState.content.url ?? '',
              ),
            ]
          : mergedChapters;
      final updatedVideoState =
          latestState.videoState.videoLayout.isVideo &&
              latestState.videoState.selectedEpisodeId == null &&
              effectiveVideoChapters.isNotEmpty
          ? latestState.videoState.copyWith(
              selectedEpisodeId:
                  resolveVideoPrimaryCta(
                    chapters: effectiveVideoChapters,
                    watchEpisodes: latestState.videoState.watchEpisodes,
                  )?.chapter.id ??
                  effectiveVideoChapters.first.id,
            )
          : latestState.videoState;

      emit(
        latestState.copyWith(
          content: latestState.content.copyWith(
            chapters: incoming.isEmpty
                ? latestState.content.chapters
                : mergedChapters,
          ),
          isChaptersLoading: false,
          clearChaptersError: true,
          clearChaptersChallengeUrl: true,
          clearChaptersChallengeUserAgent: true,
          videoState: updatedVideoState,
          lastUpdated: DateTime.now(),
        ),
      );

      // The chapters lane just landed: single-video sources still need their
      // streams resolved for the pre-Play quality picker.
      _maybeAutoResolveSingleVideo(effectiveVideoChapters);
    } catch (e, stackTrace) {
      if (isClosed ||
          (generation != null && generation != _loadGeneration) ||
          laneGeneration != _chapterLaneGeneration) {
        return;
      }
      handleError(e, stackTrace, 'load initial chapters');
      final latestState = state;
      if (latestState is! DetailLoaded) {
        return;
      }
      final parts = _chapterErrorParts(e, latestState.content);
      emit(
        latestState.copyWith(
          isChaptersLoading: false,
          chaptersError: parts.message,
          chaptersChallengeUrl: parts.challengeUrl,
          chaptersChallengeUserAgent: parts.userAgent,
          lastUpdated: DateTime.now(),
        ),
      );
    }
  }

  /// Clears any chapter error state and reloads the initial chapter lane.
  Future<void> retryChapters() async {
    final currentState = state;
    if (currentState is! DetailLoaded) {
      return;
    }
    if (isClosed) return;
    emit(
      currentState.copyWith(
        isChaptersLoading: true,
        clearChaptersError: true,
        clearChaptersChallengeUrl: true,
        clearChaptersChallengeUserAgent: true,
        lastUpdated: DateTime.now(),
      ),
    );
    final requested = _requestedChapterLanguages;
    await _loadInitialChapters(
      currentState.content.id,
      sourceId: currentState.content.sourceId,
      language: requested != null && requested.isNotEmpty
          ? requested.first
          : null,
      languages: requested,
    );
  }

  /// Splits a chapter loading failure into a user-visible message, an
  /// optional absolute verification URL for WAF/bot challenges, and the
  /// request User-Agent to reuse for interactive verification (WAF cookies
  /// can be User-Agent bound).
  ({String message, String? challengeUrl, String? userAgent})
  _chapterErrorParts(Object e, Content content) {
    String? challengePath;
    String? challengePageUrl;
    String? userAgent;
    if (e is WebViewChallengeException) {
      challengePath = e.challengePath;
      challengePageUrl = e.pageUrl;
      userAgent = e.userAgent;
    } else if (e is PlatformException && e.code == 'WEBVIEW_PROXY') {
      final message = e.message ?? '';
      if (message.startsWith('CAPTCHA_REQUIRED:')) {
        challengePath = message.substring('CAPTCHA_REQUIRED:'.length);
      }
    }
    String? challengeUrl;
    if (challengePath != null && challengePath.isNotEmpty) {
      if (challengePath.startsWith('http')) {
        challengeUrl = challengePath;
      } else {
        final pageOrigin = challengePageUrl != null
            ? Uri.tryParse(challengePageUrl)
            : null;
        final contentOrigin = content.sourceUrl != null
            ? Uri.tryParse(content.sourceUrl!)
            : null;
        final origin = (pageOrigin != null && pageOrigin.host.isNotEmpty)
            ? pageOrigin
            : contentOrigin;
        final host = origin != null && origin.host.isNotEmpty
            ? '${origin.scheme.isEmpty ? 'https' : origin.scheme}://${origin.host}'
            : 'https://comix.li';
        final path = challengePath.startsWith('/')
            ? challengePath
            : '/$challengePath';
        challengeUrl = '$host$path';
      }
    }
    if (challengeUrl != null) {
      return (
        message: 'Verification required to load chapters',
        challengeUrl: challengeUrl,
        userAgent: userAgent,
      );
    }
    return (
      message: ErrorMessageUtils.getFriendlyErrorMessage(e),
      challengeUrl: null,
      userAgent: null,
    );
  }

  // Toggle favorite status of current content
  Future<void> toggleFavorite() async {
    final currentState = state;
    if (currentState is! DetailLoaded) {
      logWarning('Cannot toggle favorite: content not loaded');
      return;
    }

    // DEFAULT HANDLING (Nhentai / Local)
    try {
      logInfo('Toggling favorite for content: ${currentState.content.id}');

      // Show optimistic update
      emit(
        currentState.copyWith(
          isFavorited: !currentState.isFavorited,
          isTogglingFavorite: true,
        ),
      );

      // Perform actual toggle operation
      if (currentState.isFavorited) {
        await _removeFromFavorites(
          currentState.content.id,
          sourceId: currentState.content.sourceId,
        );
        logInfo('Removed from favorites: ${currentState.content.title}');
      } else {
        await _addToFavorites(currentState.content);
        logInfo('Added to favorites: ${currentState.content.title}');
      }

      if (isClosed) return;

      // Update state with final result
      emit(
        currentState.copyWith(
          isFavorited: !currentState.isFavorited,
          isTogglingFavorite: false,
          lastUpdated: DateTime.now(),
        ),
      );
    } catch (e, stackTrace) {
      if (isClosed) return;
      handleError(e, stackTrace, 'toggle favorite');

      // Revert optimistic update on error
      emit(
        currentState.copyWith(
          isFavorited: currentState.isFavorited, // Revert to original state
          isTogglingFavorite: false,
        ),
      );

      // Show error as snackbar or toast (handled by UI)
      logWarning('Failed to toggle favorite: ${e.toString()}');
    }
  }

  // Refresh content detail
  Future<void> refreshContent() async {
    final currentState = state;
    if (currentState is DetailLoaded) {
      logInfo('Refreshing content detail');
      final sourceId = currentState.content.sourceId.isNotEmpty
          ? currentState.content.sourceId
          : _lastSourceId;
      await loadContentDetail(
        currentState.content.id,
        sourceId: sourceId,
        preloadedContent: _lastPreloadedContent?.id == currentState.content.id
            ? _lastPreloadedContent
            : null,
      );
    }
  }

  // Retry loading content after error
  Future<void> retryLoading() async {
    final currentState = state;
    if (currentState is DetailError && currentState.contentId != null) {
      logInfo('Retrying content load');
      await loadContentDetail(
        currentState.contentId!,
        sourceId: currentState.sourceId ?? _lastSourceId,
        preloadedContent: _lastPreloadedContent?.id == currentState.contentId
            ? _lastPreloadedContent
            : null,
      );
    }
  }

  // Update content in current state (for external updates)
  void updateContent(Content updatedContent) {
    final currentState = state;
    if (currentState is DetailLoaded &&
        currentState.content.id == updatedContent.id) {
      logInfo('Updating content in detail state');
      emit(
        currentState.copyWith(
          content: updatedContent,
          lastUpdated: DateTime.now(),
        ),
      );
    }
  }

  // Check if content is favorited
  Future<bool> _checkIfFavorited(String contentId, {String? sourceId}) async {
    try {
      return await _userDataRepository.isFavorite(
        contentId,
        sourceId: sourceId,
      );
    } catch (e) {
      logWarning('Failed to check favorite status: ${e.toString()}');
      return false;
    }
  }

  // Add content to favorites
  Future<void> _addToFavorites(Content content) async {
    try {
      final params = AddToFavoritesParams.create(content);
      await _addToFavoritesUseCase(params);
      logDebug('Added to favorites: ${content.title}');
    } catch (e) {
      throw Exception('Failed to add to favorites: ${e.toString()}');
    }
  }

  // Remove content from favorites
  Future<void> _removeFromFavorites(
    String contentId, {
    String? sourceId,
  }) async {
    try {
      final params = RemoveFromFavoritesParams.fromString(
        contentId,
        sourceId: sourceId,
      );
      await _removeFromFavoritesUseCase(params);
      logDebug('Removed from favorites: $contentId');
    } catch (e) {
      throw Exception('Failed to remove from favorites: ${e.toString()}');
    }
  }

  // Get current content
  Content? get currentContent {
    final currentState = state;
    if (currentState is DetailLoaded) {
      return currentState.content;
    }
    return null;
  }

  // Check if current content is favorited
  bool get isFavorited {
    final currentState = state;
    if (currentState is DetailLoaded) {
      return currentState.isFavorited;
    }
    return false;
  }

  // Generate image metadata for content
  // Returns null if generation fails (with timeout and error handling)
  Future<List<ImageMetadata>?> generateImageMetadata(
    String contentId,
    List<String> imageUrls,
  ) async {
    try {
      logInfo(
        'Generating image metadata for content: $contentId (${imageUrls.length} images)',
      );

      // Generate metadata with timeout to prevent blocking UI
      final metadata = await _imageMetadataService
          .generateMetadataBatch(imageUrls: imageUrls, contentId: contentId)
          .timeout(
            const Duration(seconds: 5),
            onTimeout: () {
              logWarning(
                'Metadata generation timed out for content: $contentId',
              );
              return [];
            },
          );

      logInfo(
        'Successfully generated ${metadata.length} metadata entries for content: $contentId',
      );
      return metadata;
    } catch (e, stackTrace) {
      handleError(e, stackTrace, 'generate image metadata');
      logWarning(
        'Failed to generate metadata for content: $contentId, error: ${e.toString()}',
      );
      return null; // Return null on error to allow fallback to raw URLs
    }
  }

  // Open a specific chapter.
  //
  // [resolvedData] (or the state's already-resolved [ChapterData] for the
  // same chapter, e.g. from `selectEpisode`/`resolveChapterDataForPlay`) is
  // reused when fresh (see [isChapterDataFresh]), avoiding a redundant
  // `/video/{id}` + signed-URL hop (Iwara `fileUrl` mode). Falls back to
  // offline/network fetch when the cached data is missing, unplayable, or
  // expired (signed URLs past [kChapterDataExpiryMargin]).
  Future<void> openChapter(
    Chapter chapter, {
    int initialPage = 1,
    ChapterData? resolvedData,
  }) async {
    final currentState = state;
    if (currentState is! DetailLoaded) return;

    // Prevent double opening
    if (currentState is DetailOpeningChapter) return;

    // External chapters are hosted on third-party sites (e.g. MangaDex
    // chapters that redirect to comikey.com). Open them in the external
    // browser instead of fetching images.
    if (chapter.isExternal) {
      final rawUrl = chapter.externalUrl!.trim();
      final uri = Uri.tryParse(rawUrl);
      if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
        try {
          final launched = await _launchExternalUrl(uri);
          if (!launched) {
            logWarning('Failed to launch external chapter URL: $rawUrl');
          }
          return;
        } catch (e) {
          logWarning('Error launching external chapter URL: $e');
          return;
        }
      }
      logWarning('Invalid external chapter URL: $rawUrl');
      return;
    }

    try {
      logInfo('Opening chapter: ${chapter.title} (${chapter.id})');
      emit(
        DetailOpeningChapter(
          content: currentState.content,
          isFavorited: currentState.isFavorited,
          lastUpdated: currentState.lastUpdated,
          imageMetadata: currentState.imageMetadata,
          chapterHistory: currentState.chapterHistory,
          relatedContent: currentState.relatedContent,
          comments: currentState.comments,
          videoState: currentState.videoState,
        ),
      );

      final source = _contentSourceRegistry.getSource(
        currentState.content.sourceId,
      );

      List<String> images = [];
      ChapterData? chapterData;

      // Reuse already-resolved streams/images for this chapter when fresh.
      // Stream-only data (empty images, non-empty video sources) is
      // playable: it must NOT fall through to the image fetch below.
      final stateCached =
          currentState.videoState.selectedEpisodeId == chapter.id
          ? currentState.videoState.selectedChapterData
          : null;
      final candidate = resolvedData ?? stateCached;
      final reusable = isChapterDataFresh(candidate) ? candidate : null;
      if (reusable != null) {
        chapterData = reusable;
        images = List<String>.of(reusable.images);
        logInfo('Reusing resolved chapter data for ${chapter.id} (no refetch)');
      } else if (candidate != null) {
        logInfo(
          'Cached chapter data for ${chapter.id} is stale/expired; refetching',
        );
      }

      // 🚀 OFFLINE-FIRST: Check if chapter is available offline
      final isOfflineAvailable = await _offlineContentManager
          .isContentAvailableOffline(chapter.id);

      if (isOfflineAvailable) {
        logInfo(
          'Chapter ${chapter.id} found offline, loading from local storage',
        );
        images = await _offlineContentManager.getOfflineImageUrls(chapter.id);

        if (images.isNotEmpty) {
          logInfo('✅ Loaded ${images.length} images from offline storage');
        } else {
          logWarning('⚠️ Offline chapter directory exists but no images found');
        }
      }

      // Explicit opt-in only (`scraper.selectors.reader.visibleOnly:
      // true`, served here by [WebViewDomReaderSource]): open the exact
      // chapter page in the ordinary visible WebView and return — never a
      // fetch job, never a native reader route. Any close outcome (Back
      // cancel or plain dismiss) is silent; only a genuine launch failure
      // surfaces. This wins over reusable/stale cached chapter images too:
      // only genuinely offline local files (loaded above) keep the native
      // route. Plain webviewDom sources (e.g. legacy configs without the
      // flag) keep their original behavior.
      final visibleReader = source is WebViewDomReaderSource ? source : null;
      if (visibleReader != null &&
          visibleReader.visibleOnly &&
          !(isOfflineAvailable && images.isNotEmpty)) {
        await _launchVisibleReaderSession(
          currentState,
          url: visibleReader.pageUrlFor(chapter.id),
          hideSelectors: visibleReader.contentFilter?.hideSelectors,
        );
        return;
      }

      // Fallback to online API if offline content not available or failed.
      // Stream-only reuse (images empty, video sources present) skips the
      // image fetch: there is nothing to fetch for a pure stream chapter.
      if (images.isEmpty && !(chapterData?.hasVideo ?? false)) {
        logInfo('📡 Fetching chapter from online API');

        if (source != null) {
          chapterData = await source.getChapterImages(chapter.id);
          if (chapterData != null) {
            images = chapterData.images;
          } else {
            logWarning(
              'Source ${source.displayName} returned null chapter data or does not support getChapterImages',
            );
          }
        } else {
          logWarning('Source is null, cannot fetch chapter images directly');
        }
      }

      if (isClosed) return;

      if (chapterData != null && chapterData.isTextChapter) {
        final rawConfig = _remoteConfigService?.getRawConfig(
          currentState.content.sourceId,
        );
        final textUrl = authorizedTextChapterUrl(
          chapterData,
          sourceBaseUrl: source?.baseUrl ?? rawConfig?['baseUrl']?.toString(),
        );
        if (textUrl != null) {
          final selectors = _resolveReaderHideSelectors(rawConfig);
          await _launchVisibleReaderSession(
            currentState,
            url: textUrl,
            hideSelectors: selectors,
          );
          return;
        }
      }

      // A stream-only chapter (video/HLS, issue #68) has no pages at all and
      // is still perfectly readable — the reader plays it. Reject only when
      // there is neither an image nor a stream; `images.isEmpty` alone is the
      // "no image logic" trap that kept the reader from ever opening.
      if (!isChapterReadable(
        images: images,
        streamCount: chapterData?.videoCount ?? 0,
      )) {
        // Use ActionFailure to preserve UI instead of replacing with Error screen
        String message = 'Failed to load chapter images';
        bool needsLogin = false;

        // Crotpedia specific heuristic (Generic source might need its own heuristic later)
        if (currentState.content.sourceId == 'crotpedia') {
          message = 'This chapter requires login or is unavailable.';
          needsLogin = true;
        }
        emit(
          DetailActionFailure(
            message: message,
            content: currentState.content,
            isFavorited: currentState.isFavorited,
            lastUpdated: currentState.lastUpdated,
            imageMetadata: currentState.imageMetadata,
            chapterHistory: currentState.chapterHistory,
            relatedContent: currentState.relatedContent,
            comments: currentState.comments,
            videoState: currentState.videoState,
            needsLogin: needsLogin,
          ),
        );

        // Return to clean state so subsequent clicks work even if error repeats
        emit(currentState);
        return;
      }

      // Create a temporary chapter Content object for Reader.
      // Use chapter.id so offline lookup and chapter-specific history stay
      // aligned with download metadata/folder IDs.
      final chapterContent = currentState.content.copyWith(
        id: chapter.id,
        title: '${currentState.content.title} - ${chapter.title}',
        imageUrls: images,
        pageCount: images.length,
        chapters: null,
      );

      emit(
        DetailReaderReady(
          chapterContent: chapterContent,
          content: currentState.content,
          isFavorited: currentState.isFavorited,
          lastUpdated: currentState.lastUpdated,
          imageMetadata: currentState.imageMetadata,
          chapterHistory: currentState.chapterHistory,
          relatedContent: currentState.relatedContent,
          comments: currentState.comments,
          videoState: currentState.videoState,
          chapterData: chapterData,
          currentChapter: chapter, // Add this field to DetailReaderReady state
          initialPage: initialPage,
        ),
      );
    } catch (e) {
      // Explicit Back / superseded fetch: stay silent (cancellation is
      // never UI state). Genuine errors keep the failure path below.
      if (e is OperationCancelledException ||
          (e is DioException && e.type == DioExceptionType.cancel)) {
        if (!isClosed) emit(currentState);
        return;
      }
      logger.e('Failed to open chapter: $e');
      ErrorMessageUtils.getFriendlyErrorMessage(e);

      emit(
        DetailActionFailure(
          message: 'failedOpenChapter',
          content: currentState.content,
          isFavorited: currentState.isFavorited,
          lastUpdated: currentState.lastUpdated,
          imageMetadata: currentState.imageMetadata,
          chapterHistory: currentState.chapterHistory,
          relatedContent: currentState.relatedContent,
          comments: currentState.comments,
          videoState: currentState.videoState,
          error: e,
        ),
      );
    }
  }

  /// No-chapter direct read: when [content]'s source is an opted-in
  /// visible-only WebViewDom source, open its read page (via the source's
  /// chapter URL pattern, e.g. HentaiKun `/{id}/read/`) in the visible
  /// WebView instead of the native reader. Returns true when handled
  /// (caller must not navigate natively); false keeps the original route.
  /// Genuinely offline/downloaded local files keep the native route.
  Future<bool> tryOpenVisibleReaderForDirectContent(Content content) async {
    final currentState = state;
    if (currentState is! DetailLoaded || currentState is DetailOpeningChapter) {
      return false;
    }
    final source = _contentSourceRegistry.getSource(content.sourceId);
    final visibleReader = source is WebViewDomReaderSource ? source : null;
    if (visibleReader == null || !visibleReader.visibleOnly) return false;
    if (await _offlineContentManager.isContentAvailableOffline(content.id)) {
      final offlineImages = await _offlineContentManager.getOfflineImageUrls(
        content.id,
      );
      if (offlineImages.isNotEmpty) return false;
    }
    if (isClosed) return false;
    await _launchVisibleReaderSession(
      currentState,
      url: visibleReader.contentReadUrlFor(content.id),
      hideSelectors: visibleReader.contentFilter?.hideSelectors,
    );
    return true;
  }

  List<String> _resolveReaderHideSelectors(Map<String, dynamic>? rawConfig) {
    final scraper = rawConfig?['scraper'];
    if (scraper is! Map) return const [];
    final selectors = scraper['selectors'];
    if (selectors is! Map) return const [];
    final reader = selectors['reader'];
    if (reader is! Map) return const [];
    return ReaderContentFilter.parse(reader['contentFilter'])?.hideSelectors ??
        const [];
  }

  Future<void> _launchVisibleReaderSession(
    DetailLoaded currentState, {
    required String url,
    List<String>? hideSelectors,
  }) async {
    try {
      await _visibleReaderLauncher(
        url: url,
        readerSession: true,
        hideSelectors: hideSelectors ?? const [],
      );
    } catch (e) {
      if (e is OperationCancelledException ||
          (e is DioException && e.type == DioExceptionType.cancel)) {
        if (!isClosed) emit(currentState);
        return;
      }
      logger.e('Failed to open visible reader: $e');
      if (!isClosed) {
        emit(
          DetailActionFailure(
            message: 'failedOpenBrowser',
            content: currentState.content,
            isFavorited: currentState.isFavorited,
            lastUpdated: currentState.lastUpdated,
            imageMetadata: currentState.imageMetadata,
            chapterHistory: currentState.chapterHistory,
            relatedContent: currentState.relatedContent,
            comments: currentState.comments,
            videoState: currentState.videoState,
            error: e,
          ),
        );
        emit(currentState);
      }
      return;
    }
    if (!isClosed) emit(currentState);
  }

  // Reset state after navigation
  void resetToLoaded() {
    final currentState = state;
    if (currentState is DetailReaderReady) {
      emit(
        DetailLoaded(
          content: currentState.content,
          isFavorited: currentState.isFavorited,
          lastUpdated: currentState.lastUpdated,
          imageMetadata: currentState.imageMetadata,
          chapterHistory: currentState.chapterHistory,
          relatedContent: currentState.relatedContent,
          comments: currentState.comments,
          videoState: currentState.videoState,
        ),
      );
    } else if (currentState is DetailActionFailure) {
      emit(
        DetailLoaded(
          content: currentState.content,
          isFavorited: currentState.isFavorited,
          lastUpdated: currentState.lastUpdated,
          imageMetadata: currentState.imageMetadata,
          chapterHistory: currentState.chapterHistory,
          relatedContent: currentState.relatedContent,
          comments: currentState.comments,
          videoState: currentState.videoState,
        ),
      );
    }
  }

  /// Toggles ascending/descending episode display order without changing the
  /// default primary CTA target.
  void toggleEpisodeSortOrder() {
    final currentState = state;
    if (currentState is! DetailLoaded) return;
    emit(
      currentState.copyWith(
        videoState: currentState.videoState.copyWith(
          episodesAscending: !currentState.videoState.episodesAscending,
        ),
      ),
    );
  }

  /// Auto-resolves streams for single-video content (`tube` layout or no
  /// chapters) without blocking the caller. No-op when already resolved,
  /// already resolving, or when there is nothing single to resolve.
  void _maybeAutoResolveSingleVideo(List<Chapter> effectiveVideoChapters) {
    final currentState = state;
    if (currentState is! DetailLoaded || isClosed) return;
    final videoState = currentState.videoState;
    if (!videoState.videoLayout.isVideo) return;
    final isSingle =
        videoState.videoLayout == SourceVideoLayout.tube ||
        (currentState.content.chapters?.isEmpty ?? true);
    if (!isSingle) return;
    if (videoState.selectedChapterData != null ||
        videoState.isResolvingEpisode) {
      return;
    }
    final selectedId = videoState.selectedEpisodeId;
    Chapter? target;
    for (final chapter in effectiveVideoChapters) {
      if (chapter.id == selectedId) {
        target = chapter;
        break;
      }
    }
    target ??= effectiveVideoChapters.isNotEmpty
        ? effectiveVideoChapters.first
        : null;
    if (target == null) return;
    unawaited(selectEpisode(target));
  }

  /// Selects a server/quality index for the currently resolved episode.
  void selectServerIndex(int index) {
    final currentState = state;
    if (currentState is! DetailLoaded) return;
    final sources =
        currentState.videoState.selectedChapterData?.effectiveVideoSources ??
        const <VideoStreamSource>[];
    final clamped = sources.isEmpty ? 0 : index.clamp(0, sources.length - 1);
    emit(
      currentState.copyWith(
        videoState: currentState.videoState.copyWith(
          selectedServerIndex: clamped,
        ),
      ),
    );
  }

  /// Selects [chapter] as the active episode and optionally resolves its
  /// streams using [GetChapterImagesUseCase] with explicit `sourceId`.
  Future<ChapterData?> selectEpisode(
    Chapter chapter, {
    bool resolveStreams = true,
  }) async {
    final currentState = state;
    if (currentState is! DetailLoaded) return null;

    final loadGen = _loadGeneration;
    final resolveGen = ++_episodeResolveGeneration;
    final sourceId = currentState.content.sourceId;

    emit(
      currentState.copyWith(
        videoState: currentState.videoState.copyWith(
          selectedEpisodeId: chapter.id,
          selectedServerIndex: 0,
          selectedChapterData: null,
          isResolvingEpisode: resolveStreams,
          episodeResolveError: null,
        ),
      ),
    );

    if (!resolveStreams) return null;

    try {
      ChapterData? chapterData;
      if (_getChapterImagesUseCase != null) {
        chapterData = await _getChapterImagesUseCase(
          GetChapterImagesParams.fromString(chapter.id, sourceId: sourceId),
        );
      } else {
        chapterData = await _contentSourceRegistry
            .getSource(sourceId)
            ?.getChapterImages(chapter.id);
      }

      if (isClosed ||
          loadGen != _loadGeneration ||
          resolveGen != _episodeResolveGeneration) {
        return null;
      }

      final latestState = state;
      if (latestState is! DetailLoaded) return null;

      final hasPlayable =
          chapterData != null &&
          (chapterData.images.isNotEmpty ||
              chapterData.effectiveVideoSources.isNotEmpty ||
              (chapterData.fallbackPageUrl?.trim().isNotEmpty ?? false));

      emit(
        latestState.copyWith(
          videoState: latestState.videoState.copyWith(
            selectedEpisodeId: chapter.id,
            selectedChapterData: hasPlayable ? chapterData : null,
            selectedServerIndex: 0,
            isResolvingEpisode: false,
            episodeResolveError: hasPlayable
                ? null
                : 'No playable stream or pages available for this episode.',
          ),
        ),
      );
      return hasPlayable ? chapterData : null;
    } catch (e) {
      if (isClosed ||
          loadGen != _loadGeneration ||
          resolveGen != _episodeResolveGeneration) {
        return null;
      }
      final latestState = state;
      if (latestState is! DetailLoaded) return null;
      emit(
        latestState.copyWith(
          videoState: latestState.videoState.copyWith(
            selectedEpisodeId: chapter.id,
            isResolvingEpisode: false,
            episodeResolveError: ErrorMessageUtils.getFriendlyErrorMessage(e),
          ),
        ),
      );
      return null;
    }
  }

  /// Returns cached [ChapterData] for [chapter] if freshly resolved, or
  /// resolves it now. Stale cache (signed URLs within
  /// [kChapterDataExpiryMargin] of expiry) triggers a fresh [selectEpisode]
  /// so expired Iwara URLs never reach the player.
  Future<ChapterData?> resolveChapterDataForPlay(Chapter chapter) async {
    final currentState = state;
    if (currentState is! DetailLoaded) return null;
    final cached = currentState.videoState.selectedEpisodeId == chapter.id
        ? currentState.videoState.selectedChapterData
        : null;
    if (isChapterDataFresh(cached)) {
      return cached;
    }
    return selectEpisode(chapter);
  }

  /// Refreshes per-episode [WatchProgress] for the currently loaded video title.
  Future<void> refreshWatchProgress() async {
    final currentState = state;
    if (currentState is! DetailLoaded || _getWatchEpisodesUseCase == null) {
      return;
    }
    final generation = _loadGeneration;
    try {
      final episodes = await _getWatchEpisodesUseCase(
        GetWatchEpisodesParams(
          sourceId: currentState.content.sourceId,
          contentId: currentState.content.id,
        ),
      );
      if (isClosed || generation != _loadGeneration) return;
      final latestState = state;
      if (latestState is! DetailLoaded) return;
      emit(
        latestState.copyWith(
          videoState: latestState.videoState.copyWith(watchEpisodes: episodes),
          lastUpdated: DateTime.now(),
        ),
      );
    } catch (e) {
      logWarning('Failed to refresh watch progress: $e');
    }
  }

  // Refresh chapter history from database
  Future<bool> _launchExternalUrl(Uri uri) async {
    if (await canLaunchUrl(uri)) {
      return launchUrl(uri, mode: LaunchMode.externalApplication);
    }
    return false;
  }

  // Call this when returning from reader to update read indicators
  Future<void> refreshChapterHistory() async {
    final currentState = state;
    if (currentState is! DetailLoaded) {
      logWarning('Cannot refresh chapter history: content not loaded');
      return;
    }

    try {
      logInfo('Refreshing chapter history for: ${currentState.content.id}');

      final chapterHistoryList = await _userDataRepository.getAllChapterHistory(
        currentState.content.id,
      );
      final chapterHistory = {
        for (var history in chapterHistoryList) history.chapterId!: history,
      };

      if (isClosed) return;

      emit(
        currentState.copyWith(
          chapterHistory: chapterHistory,
          lastUpdated: DateTime.now(),
        ),
      );

      logInfo('Chapter history refreshed: ${chapterHistory.length} entries');
    } catch (e) {
      logWarning('Failed to refresh chapter history: $e');
      // Don't emit error, just keep current state
    }
  }
}
