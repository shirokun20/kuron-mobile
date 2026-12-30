// ignore_for_file: prefer_initializing_formals
import 'dart:async';

import 'package:kuron_core/kuron_core.dart' show ChapterData, VideoStreamSource;
import 'package:kuron_generic/kuron_generic.dart' show IwaraRelay;
import 'package:logger/logger.dart';

import '../../../core/config/source_video_profile_resolver.dart';
import '../../../domain/entities/user_preferences.dart';
import '../../../domain/entities/watch_progress.dart';
import '../../../domain/repositories/settings_repository.dart';
import '../../../domain/repositories/user_data_repository.dart';
import '../../../domain/repositories/video_playback_repository.dart';
import '../../../core/utils/native_theme_helper.dart';
import '../../../domain/usecases/content/get_chapter_images_usecase.dart';
import '../base/base_cubit.dart';
import 'watch_playback_state.dart';

class _ActiveTrackedSession {
  _ActiveTrackedSession({
    required this.sessionId,
    required this.sourceId,
    required this.contentId,
    required this.chapterId,
    this.chapterTitle,
    this.title,
    this.coverUrl,
  });

  final String sessionId;
  final String sourceId;
  final String contentId;
  final String chapterId;
  final String? chapterTitle;
  final String? title;
  final String? coverUrl;
  int lastSequence = 0;
  bool invalidated = false;
}

/// App-wide Cubit coordinating tracked native video playback and serialized
/// [WatchProgress] persistence.
///
/// Only one tracked session can be in-flight at a time; double-taps are ignored.
/// Channel payloads carry only an opaque `sessionId`, while episode identity
/// remains immutable inside this Cubit.
class WatchPlaybackCubit extends BaseCubit<WatchPlaybackState> {
  WatchPlaybackCubit({
    required VideoPlaybackRepository videoPlaybackRepository,
    required UserDataRepository userDataRepository,
    required GetChapterImagesUseCase getChapterImagesUseCase,
    SourceVideoProfileResolver? sourceVideoProfileResolver,
    SettingsRepository? settingsRepository,
    Logger? logger,
  }) : _videoPlaybackRepository = videoPlaybackRepository,
       _userDataRepository = userDataRepository,
       _getChapterImagesUseCase = getChapterImagesUseCase,
       _sourceVideoProfileResolver = sourceVideoProfileResolver,
       _settingsRepository = settingsRepository,
       super(
         initialState: const WatchPlaybackState(),
         logger: logger ?? Logger(),
       );

  final VideoPlaybackRepository _videoPlaybackRepository;
  final UserDataRepository _userDataRepository;
  final GetChapterImagesUseCase _getChapterImagesUseCase;
  final SourceVideoProfileResolver? _sourceVideoProfileResolver;

  /// App [SettingsRepository] for the Iwara BYO relay ([NetworkSettings]).
  /// Null in tests/legacy call sites — playback then uses direct URLs.
  final SettingsRepository? _settingsRepository;

  /// Active video orientation mode from user preferences, or null when
  /// unavailable (native then defaults to `auto`).
  Future<String?> _activeOrientationMode() async {
    final repo = _settingsRepository;
    if (repo == null) return null;
    try {
      final prefs = await repo.getUserPreferences();
      return UserPreferences.normalizeVideoOrientationMode(
            prefs.videoOrientationMode,
          ) ??
          'auto';
    } catch (_) {
      return null;
    }
  }

  /// Active BYO Iwara relay template, or null when the relay is
  /// disabled/unconfigured/unavailable (direct URLs then play).
  Future<String?> _activeRelayTemplate() async {
    final repo = _settingsRepository;
    if (repo == null) return null;
    try {
      final settings = await repo.getNetworkSettings();
      if (!settings.iwaraProxyEnabled) return null;
      return IwaraRelay.normalizeTemplate(settings.iwaraProxyUrlTemplate);
    } catch (_) {
      return null;
    }
  }

  /// Wraps every Iwara `view` source in the relay template AFTER kind and
  /// `expiresAt` were inferred upstream. Only the URL is rewritten — ids,
  /// kind, headers (per-source `X-Site`), referer and expiry stay untouched,
  /// so resolution selection and auth survive. Null template = as-is.
  static List<VideoStreamSource> _relayedSources(
    List<VideoStreamSource> sources,
    String? template,
  ) {
    final relay = IwaraRelay.normalizeTemplate(template);
    if (relay == null) return sources;
    return [
      for (final s in sources)
        IwaraRelay.isViewUrl(s.url)
            ? s.copyWith(url: IwaraRelay.wrap(s.url, relay))
            : s,
    ];
  }

  _ActiveTrackedSession? _activeSession;
  StreamSubscription<VideoProgressEvent>? _progressSubscription;
  Future<void> _writeQueue = Future<void>.value();
  int _sessionCounter = 0;

  /// Plays an episode/chapter, resuming from the last saved [WatchProgress]
  /// unless [startOver] is `true`.
  Future<void> play({
    required String sourceId,
    required String contentId,
    required String chapterId,
    ChapterData? chapterData,
    String? chapterTitle,
    String? title,
    String? coverUrl,
    int selectedIndex = 0,
    bool startOver = false,
    // Active theme colors for native chrome; null reads the active theme.
    Map<String, int>? themeColors,
  }) async {
    if (_activeSession != null || state.isLoading || state.isPlaying) {
      return;
    }

    final sessionId =
        'wp_${++_sessionCounter}_${DateTime.now().microsecondsSinceEpoch}';
    final session = _ActiveTrackedSession(
      sessionId: sessionId,
      sourceId: sourceId,
      contentId: contentId,
      chapterId: chapterId,
      chapterTitle: chapterTitle,
      title: title,
      coverUrl: coverUrl,
    );
    _activeSession = session;

    emit(
      state.copyWith(
        isLoading: true,
        isPlaying: false,
        activeSessionId: sessionId,
        activeSourceId: sourceId,
        activeContentId: contentId,
        activeChapterId: chapterId,
        errorMessage: null,
      ),
    );

    try {
      final resolvedChapter =
          chapterData ??
          await _getChapterImagesUseCase(
            GetChapterImagesParams.fromString(chapterId, sourceId: sourceId),
          );

      final rawSources = resolvedChapter.effectiveVideoSources;
      final fallbackPageUrl = resolvedChapter.fallbackPageUrl;
      // Opt-in BYO Iwara relay on the primary playback path: wrap EVERY
      // resolution entry AFTER kind + expiresAt inference, preserving ids,
      // kind, headers (per-source X-Site), referer and expiry.
      final relayTemplate = await _activeRelayTemplate();
      final sources = _relayedSources(rawSources, relayTemplate);
      if (sources.isEmpty && (fallbackPageUrl?.trim().isEmpty ?? true)) {
        _finishSession(
          session,
          errorMessage: 'No playable video stream available.',
        );
        return;
      }

      final clampedIndex = sources.isNotEmpty
          ? selectedIndex.clamp(0, sources.length - 1)
          : 0;
      final selected = sources.isNotEmpty ? sources[clampedIndex] : null;

      if (selected != null && _isMagnetUrl(selected.url)) {
        final opened = await _videoPlaybackRepository.openExternalUrl(
          selected.url,
        );
        _finishSession(
          session,
          errorMessage: opened ? null : 'Unable to open magnet link.',
        );
        return;
      }

      var initialPositionMs = 0;
      if (!startOver) {
        final existing = await _userDataRepository.getWatchProgress(
          sourceId,
          contentId,
          chapterId,
        );
        if (existing != null &&
            !existing.isCompleted &&
            existing.positionMs > 0) {
          initialPositionMs = existing.positionMs;
        }
      }

      // Subscribe before launching native activity so early checkpoints are captured.
      await _progressSubscription?.cancel();
      _progressSubscription = _videoPlaybackRepository.progressEvents.listen(
        (event) => _onProgressEvent(session, event),
        onError: (_) {},
      );

      emit(state.copyWith(isLoading: false, isPlaying: true));

      final hasReferer =
          selected?.referer != null || sources.any((s) => s.referer != null);
      final webPlayer = _sourceVideoProfileResolver?.webPlayerConfigFor(
        sourceId,
      );

      final orientationMode = await _activeOrientationMode();
      final effectiveThemeColors =
          themeColors ?? NativeThemeHelper.videoPlayerThemeColors;
      final terminal = await _videoPlaybackRepository.openTrackedPlaylist(
        VideoPlaybackLaunchRequest(
          sessionId: sessionId,
          sourceId: sourceId,
          iwaraRelayTemplate: relayTemplate,
          orientationMode: orientationMode,
          themeColors: effectiveThemeColors,
          sources: [for (final s in sources) s.toMap()],
          initialPositionMs: initialPositionMs,
          selectedSourceId: selected?.id,
          fallbackPageUrl: fallbackPageUrl,
          rescueFallbackPageUrl: resolvedChapter.rescueFallbackPageUrl,
          title: title,
          sourcesLabel: 'Sources',
          openInBrowserLabel: !hasReferer ? 'Open in Browser' : null,
          copyLinkLabel: 'Copy Link',
          webSourceStripSelector: webPlayer?.sourceStripSelector,
          webSourceHostKeywords:
              webPlayer?.sourceHostKeywords ?? const <String>[],
          extraAdHosts: webPlayer?.extraAdHosts ?? const <String>[],
          webAllowedHosts: webPlayer?.webAllowedHosts ?? const <String>[],
          fallbackReferer: resolvedChapter.videoReferer,
          webHeaders: webPlayer?.webHeaders ?? const <String, String>{},
          webBaseHost: webPlayer?.webBaseHost,
          webBaseOrigin: webPlayer?.webBaseOrigin,
          webRequiresBypass: webPlayer?.requiresBypass ?? false,
          webBypassUserAgent: webPlayer?.bypassUserAgent,
        ),
      );

      if (terminal != null) {
        _onProgressEvent(session, terminal);
      }
      await _writeQueue;
      _finishSession(session);
    } catch (_) {
      await _writeQueue;
      _finishSession(session, errorMessage: 'Unable to start video playback.');
    }
  }

  /// Invalidates the active tracked session (e.g. after watch history is cleared
  /// or this title is removed while the native player is open) so late
  /// checkpoints or exit snapshots do not resurrect deleted rows.
  void invalidateActiveSession({String? sourceId, String? contentId}) {
    final session = _activeSession;
    if (session == null) return;
    if (sourceId != null && session.sourceId != sourceId) return;
    if (contentId != null && session.contentId != contentId) return;
    session.invalidated = true;
  }

  void _onProgressEvent(
    _ActiveTrackedSession session,
    VideoProgressEvent event,
  ) {
    if (session.invalidated) return;
    if (event.sessionId != session.sessionId) return;
    if (event.sequence <= session.lastSequence) return;
    session.lastSequence = event.sequence;

    final progress = WatchProgress(
      sourceId: session.sourceId,
      contentId: session.contentId,
      chapterId: session.chapterId,
      chapterTitle: session.chapterTitle,
      title: session.title,
      coverUrl: session.coverUrl,
      positionMs: event.positionMs < 0 ? 0 : event.positionMs,
      durationMs: event.durationMs != null && event.durationMs! > 0
          ? event.durationMs
          : null,
      lastViewed: DateTime.now(),
      isCompleted: event.completed,
    );

    _writeQueue = _writeQueue.then((_) async {
      if (session.invalidated || isClosed) return;
      try {
        await _userDataRepository.saveWatchProgress(progress);
        if (!isClosed && !session.invalidated) {
          emit(
            state.copyWith(
              progressRevision: state.progressRevision + 1,
              lastSavedProgress: progress,
            ),
          );
        }
      } catch (_) {
        // DB errors during background checkpoints must not crash playback.
      }
    });
  }

  void _finishSession(_ActiveTrackedSession session, {String? errorMessage}) {
    if (_activeSession == session) {
      _activeSession = null;
    }
    unawaited(_progressSubscription?.cancel());
    _progressSubscription = null;
    if (isClosed) return;
    emit(
      state.copyWith(
        isLoading: false,
        isPlaying: false,
        activeSessionId: null,
        activeSourceId: null,
        activeContentId: null,
        activeChapterId: null,
        errorMessage: errorMessage,
      ),
    );
  }

  static bool _isMagnetUrl(String url) =>
      url.trim().toLowerCase().startsWith('magnet:');

  @override
  Future<void> close() async {
    _activeSession?.invalidated = true;
    _activeSession = null;
    await _progressSubscription?.cancel();
    _progressSubscription = null;
    await _writeQueue;
    return super.close();
  }
}
