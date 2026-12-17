import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart'
    show ChapterData, VideoStreamKind, VideoStreamSource;
import 'package:logger/logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/domain/entities/settings/network_settings.dart';
import 'package:nhasixapp/domain/entities/watch_progress.dart';
import 'package:nhasixapp/domain/repositories/settings_repository.dart';
import 'package:nhasixapp/domain/repositories/user_data_repository.dart';
import 'package:nhasixapp/domain/repositories/video_playback_repository.dart';
import 'package:nhasixapp/domain/usecases/content/get_chapter_images_usecase.dart';
import 'package:nhasixapp/presentation/cubits/watch_playback/watch_playback_cubit.dart';

class _MockVideoPlaybackRepository extends Mock
    implements VideoPlaybackRepository {}

class _MockUserDataRepository extends Mock implements UserDataRepository {}

class _MockSettingsRepository extends Mock implements SettingsRepository {}

class _MockGetChapterImagesUseCase extends Mock
    implements GetChapterImagesUseCase {}

void main() {
  late _MockVideoPlaybackRepository playbackRepo;
  late _MockUserDataRepository userDataRepo;
  late _MockGetChapterImagesUseCase getChapterImagesUseCase;
  late StreamController<VideoProgressEvent> eventController;
  late WatchPlaybackCubit cubit;

  const sampleChapter = ChapterData(
    images: <String>[],
    videoSources: <VideoStreamSource>[
      VideoStreamSource(
        id: 'srv-1',
        label: 'Server 1',
        url: 'https://cdn.example/video.m3u8',
        kind: VideoStreamKind.hls,
        referer: 'https://example.com/',
      ),
      VideoStreamSource(
        id: 'srv-2',
        label: 'Server 2',
        url: 'https://cdn2.example/video.mp4',
        kind: VideoStreamKind.progressive,
      ),
    ],
    fallbackPageUrl: 'https://example.com/watch/ep-1',
  );

  setUpAll(() {
    registerFallbackValue(
      const VideoPlaybackLaunchRequest(
        sessionId: 's0',
        sources: <Map<String, dynamic>>[],
      ),
    );
    registerFallbackValue(
      WatchProgress(
        sourceId: 'lk21',
        contentId: 'c1',
        chapterId: 'ep1',
        lastViewed: DateTime(2026),
      ),
    );
    registerFallbackValue(
      GetChapterImagesParams.fromString('ep1', sourceId: 'lk21'),
    );
  });

  setUp(() {
    playbackRepo = _MockVideoPlaybackRepository();
    userDataRepo = _MockUserDataRepository();
    getChapterImagesUseCase = _MockGetChapterImagesUseCase();
    eventController = StreamController<VideoProgressEvent>.broadcast();

    when(() => playbackRepo.progressEvents)
        .thenAnswer((_) => eventController.stream);
    when(() => userDataRepo.getWatchProgress(any(), any(), any()))
        .thenAnswer((_) async => null);
    when(() => userDataRepo.saveWatchProgress(any())).thenAnswer((_) async {});

    cubit = WatchPlaybackCubit(
      videoPlaybackRepository: playbackRepo,
      userDataRepository: userDataRepo,
      getChapterImagesUseCase: getChapterImagesUseCase,
      logger: Logger(level: Level.off),
    );
  });

  tearDown(() async {
    await cubit.close();
    await eventController.close();
  });

  test('resumes from 734000/1440000 ms, saves checkpoints, and handles backward seek', () async {
    when(() => userDataRepo.getWatchProgress('lk21', 'series-1', 'ep-1'))
        .thenAnswer(
      (_) async => WatchProgress(
        sourceId: 'lk21',
        contentId: 'series-1',
        chapterId: 'ep-1',
        positionMs: 734000,
        durationMs: 1440000,
        lastViewed: DateTime(2026, 12, 8),
        isCompleted: false,
      ),
    );

    final launched = Completer<void>();
    final launchCompleter = Completer<VideoProgressEvent?>();
    late VideoPlaybackLaunchRequest capturedRequest;
    when(() => playbackRepo.openTrackedPlaylist(any())).thenAnswer((inv) {
      capturedRequest = inv.positionalArguments[0] as VideoPlaybackLaunchRequest;
      if (!launched.isCompleted) launched.complete();
      return launchCompleter.future;
    });

    final playFuture = cubit.play(
      sourceId: 'lk21',
      contentId: 'series-1',
      chapterId: 'ep-1',
      chapterData: sampleChapter,
      title: 'Series 1',
      chapterTitle: 'Episode 1',
      selectedIndex: 1,
    );

    await launched.future;
    expect(capturedRequest.initialPositionMs, 734000);
    expect(capturedRequest.selectedSourceId, 'srv-2');

    // Wrong sessionId & stale sequence are ignored
    eventController.add(const VideoProgressEvent(
      sessionId: 'other-session',
      sequence: 1,
      positionMs: 999999,
      durationMs: 1440000,
    ));
    eventController.add(VideoProgressEvent(
      sessionId: capturedRequest.sessionId,
      sequence: 0,
      positionMs: 999999,
      durationMs: 1440000,
    ));

    // Valid forward checkpoint
    eventController.add(VideoProgressEvent(
      sessionId: capturedRequest.sessionId,
      sequence: 1,
      positionMs: 800000,
      durationMs: 1440000,
    ));
    // Backward seek with higher sequence
    eventController.add(VideoProgressEvent(
      sessionId: capturedRequest.sessionId,
      sequence: 2,
      positionMs: 500000,
      durationMs: 1440000,
    ));

    // Duplicate sequence 2 ignored
    eventController.add(VideoProgressEvent(
      sessionId: capturedRequest.sessionId,
      sequence: 2,
      positionMs: 900000,
      durationMs: 1440000,
    ));

    // Allow async broadcast stream to deliver checkpoints before player exits.
    await Future<void>.delayed(Duration.zero);

    // Terminal exit with completed = true
    launchCompleter.complete(VideoProgressEvent(
      sessionId: capturedRequest.sessionId,
      sequence: 3,
      positionMs: 1440000,
      durationMs: 1440000,
      completed: true,
    ));

    await playFuture;

    final saved = verify(() => userDataRepo.saveWatchProgress(captureAny()))
        .captured
        .cast<WatchProgress>();
    expect(saved.map((p) => p.positionMs).toList(), [800000, 500000, 1440000]);
    expect(saved.last.isCompleted, isTrue);
    expect(cubit.state.progressRevision, 3);
    expect(cubit.state.isPlaying, isFalse);
  });

  test('ignores double-tap while a tracked session is in-flight', () async {
    final launchCompleter = Completer<VideoProgressEvent?>();
    when(() => playbackRepo.openTrackedPlaylist(any()))
        .thenAnswer((_) => launchCompleter.future);

    final first = cubit.play(
      sourceId: 'lk21',
      contentId: 's1',
      chapterId: 'ep1',
      chapterData: sampleChapter,
    );
    await Future<void>.delayed(Duration.zero);

    // Second call while active must be ignored
    await cubit.play(
      sourceId: 'lk21',
      contentId: 's1',
      chapterId: 'ep2',
      chapterData: sampleChapter,
    );

    verify(() => playbackRepo.openTrackedPlaylist(any())).called(1);
    launchCompleter.complete(null);
    await first;
  });

  test('exit/fallback without native playback writes nothing', () async {
    when(() => playbackRepo.openTrackedPlaylist(any()))
        .thenAnswer((_) async => null);

    await cubit.play(
      sourceId: 'lk21',
      contentId: 's1',
      chapterId: 'ep1',
      chapterData: sampleChapter,
    );

    verifyNever(() => userDataRepo.saveWatchProgress(any()));
    expect(cubit.state.progressRevision, 0);
    expect(cubit.state.errorMessage, isNull);
  });

  test('invalidateActiveSession prevents late checkpoints from saving', () async {
    final launchCompleter = Completer<VideoProgressEvent?>();
    late VideoPlaybackLaunchRequest capturedRequest;
    when(() => playbackRepo.openTrackedPlaylist(any())).thenAnswer((inv) {
      capturedRequest = inv.positionalArguments[0] as VideoPlaybackLaunchRequest;
      return launchCompleter.future;
    });

    final playFuture = cubit.play(
      sourceId: 'lk21',
      contentId: 's1',
      chapterId: 'ep1',
      chapterData: sampleChapter,
    );
    await Future<void>.delayed(Duration.zero);

    // User clears watch history while player is open
    cubit.invalidateActiveSession();

    eventController.add(VideoProgressEvent(
      sessionId: capturedRequest.sessionId,
      sequence: 1,
      positionMs: 120000,
      durationMs: 1440000,
    ));
    launchCompleter.complete(VideoProgressEvent(
      sessionId: capturedRequest.sessionId,
      sequence: 2,
      positionMs: 130000,
      durationMs: 1440000,
    ));

    await playFuture;
    verifyNever(() => userDataRepo.saveWatchProgress(any()));
  });

  test('resolves chapterData via GetChapterImagesUseCase with explicit sourceId when null', () async {
    when(() => getChapterImagesUseCase(any()))
        .thenAnswer((_) async => sampleChapter);
    when(() => playbackRepo.openTrackedPlaylist(any()))
        .thenAnswer((_) async => null);

    await cubit.play(
      sourceId: 'otakudesu',
      contentId: 's1',
      chapterId: 'ep1',
    );

    final params = verify(() => getChapterImagesUseCase(captureAny()))
        .captured
        .single as GetChapterImagesParams;
    expect(params.sourceId, 'otakudesu');
    expect(params.chapterId.value, 'ep1');
  });

  test('wraps iwara view sources in the enabled relay and passes sourceId',
      () async {
    const iwaraChapter = ChapterData(
      images: <String>[],
      videoSources: <VideoStreamSource>[
        VideoStreamSource(
          id: 'iwara-360',
          label: '360',
          url:
              'https://acheron.iwara.tv/view?filename=a_360.mp4&expires=1796831517',
          kind: VideoStreamKind.progressive,
          headers: {'X-Site': 'www.iwara.tv'},
        ),
        VideoStreamSource(
          id: 'iwara-src',
          label: 'Source',
          url: 'https://cdn.example.com/clip.mp4',
          kind: VideoStreamKind.progressive,
        ),
      ],
    );
    final settingsRepo = _MockSettingsRepository();
    when(() => settingsRepo.getNetworkSettings()).thenAnswer(
      (_) async => const NetworkSettings(
        connectionTimeout: 30,
        readTimeout: 30,
        maxRetries: 3,
        useProxy: false,
        iwaraProxyEnabled: true,
        iwaraProxyUrlTemplate: 'https://ss.ixq.pp.ua',
      ),
    );
    final relayCubit = WatchPlaybackCubit(
      videoPlaybackRepository: playbackRepo,
      userDataRepository: userDataRepo,
      getChapterImagesUseCase: getChapterImagesUseCase,
      settingsRepository: settingsRepo,
      logger: Logger(level: Level.off),
    );
    late VideoPlaybackLaunchRequest capturedRequest;
    when(() => playbackRepo.openTrackedPlaylist(any())).thenAnswer((inv) {
      capturedRequest =
          inv.positionalArguments[0] as VideoPlaybackLaunchRequest;
      return Future<VideoProgressEvent?>.value();
    });

    await relayCubit.play(
      sourceId: 'iwara',
      contentId: 'c1',
      chapterId: 'ep1',
      chapterData: iwaraChapter,
    );
    await relayCubit.close();

    expect(capturedRequest.sourceId, 'iwara');
    expect(capturedRequest.iwaraRelayTemplate,
        'https://ss.ixq.pp.ua/view?url={url}');
    final sources = capturedRequest.sources;
    expect(sources, hasLength(2));
    expect(
      (sources[0]['url'] as String).startsWith('https://ss.ixq.pp.ua/view?url='),
      isTrue,
    );
    expect(sources[0]['headers'], {'X-Site': 'www.iwara.tv'});
    expect(sources[1]['url'], 'https://cdn.example.com/clip.mp4');
  });

  test('disabled relay leaves primary playback urls direct', () async {
    final settingsRepo = _MockSettingsRepository();
    when(() => settingsRepo.getNetworkSettings()).thenAnswer(
      (_) async => const NetworkSettings(
        connectionTimeout: 30,
        readTimeout: 30,
        maxRetries: 3,
        useProxy: false,
      ),
    );
    final directCubit = WatchPlaybackCubit(
      videoPlaybackRepository: playbackRepo,
      userDataRepository: userDataRepo,
      getChapterImagesUseCase: getChapterImagesUseCase,
      settingsRepository: settingsRepo,
      logger: Logger(level: Level.off),
    );
    late VideoPlaybackLaunchRequest capturedRequest;
    when(() => playbackRepo.openTrackedPlaylist(any())).thenAnswer((inv) {
      capturedRequest =
          inv.positionalArguments[0] as VideoPlaybackLaunchRequest;
      return Future<VideoProgressEvent?>.value();
    });

    await directCubit.play(
      sourceId: 'iwara',
      contentId: 'c1',
      chapterId: 'ep1',
      chapterData: const ChapterData(
        images: <String>[],
        videoSources: <VideoStreamSource>[
          VideoStreamSource(
            id: 'iwara-360',
            label: '360',
            url:
                'https://acheron.iwara.tv/view?filename=a_360.mp4&expires=1796831517',
            kind: VideoStreamKind.progressive,
          ),
        ],
      ),
    );
    await directCubit.close();

    expect(capturedRequest.iwaraRelayTemplate, isNull);
    expect(
      capturedRequest.sources.single['url'],
      'https://acheron.iwara.tv/view?filename=a_360.mp4&expires=1796831517',
    );
  });

  test('routes magnet stream to openExternalUrl without writing progress', () async {
    when(() => playbackRepo.openExternalUrl(any()))
        .thenAnswer((_) async => true);

    await cubit.play(
      sourceId: 'sukebei',
      contentId: 's1',
      chapterId: 'ep1',
      chapterData: const ChapterData(
        images: <String>[],
        videoUrls: <String>['magnet:?xt=urn:btih:abcdef'],
      ),
    );

    verify(() => playbackRepo.openExternalUrl('magnet:?xt=urn:btih:abcdef'))
        .called(1);
    verifyNever(() => playbackRepo.openTrackedPlaylist(any()));
    verifyNever(() => userDataRepo.saveWatchProgress(any()));
  });
}
