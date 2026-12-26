import 'package:bloc_test/bloc_test.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalCupertinoLocalizations, GlobalMaterialLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:go_router/go_router.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:logger/logger.dart';
import 'package:nhasixapp/core/services/analytics_service.dart';
import 'package:nhasixapp/core/services/history_cleanup_service.dart';
import 'package:nhasixapp/core/services/tag_blacklist_service.dart';
import 'package:nhasixapp/core/services/source_auth_service.dart';
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/core/config/config_models.dart';
import 'package:nhasixapp/domain/entities/history.dart';
import 'package:nhasixapp/domain/entities/watch_progress.dart';
import 'package:nhasixapp/domain/usecases/history/get_all_chapter_history_usecase.dart';
import 'package:nhasixapp/domain/usecases/history/history_usecases.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/downloads/state/download_bloc.dart';
import 'package:nhasixapp/presentation/cubits/network/network_cubit.dart';
import 'package:nhasixapp/presentation/cubits/settings/settings_cubit.dart';
import 'package:nhasixapp/presentation/cubits/source/source_cubit.dart';
import 'package:nhasixapp/presentation/cubits/source/source_state.dart';
import 'package:nhasixapp/presentation/cubits/streak/streak_cubit.dart';
import 'package:nhasixapp/presentation/cubits/watch_history/watch_history_cubit.dart';
import 'package:nhasixapp/presentation/cubits/watch_history/watch_history_state.dart';
import 'package:nhasixapp/presentation/cubits/watch_playback/watch_playback_cubit.dart';
import 'package:nhasixapp/presentation/cubits/watch_playback/watch_playback_state.dart';
import 'package:nhasixapp/presentation/pages/history/history_screen.dart';
import 'package:nhasixapp/core/config/source_loader.dart';

class MockSourceLoader extends Mock implements SourceLoader {}

class MockContentSourceRegistry extends Mock implements ContentSourceRegistry {}

class MockRemoteConfigService extends Mock implements RemoteConfigService {}

class MockSourceAuthService extends Mock implements SourceAuthService {}

class MockWatchHistoryCubit extends Mock implements WatchHistoryCubit {}

class MockWatchPlaybackCubit extends Mock implements WatchPlaybackCubit {}

class MockSettingsCubit extends Mock implements SettingsCubit {}

class MockSourceCubit extends Mock implements SourceCubit {}

class MockNetworkCubit extends Mock implements NetworkCubit {}

class MockDownloadBloc extends Mock implements DownloadBloc {}

class MockStreakCubit extends Mock implements StreakCubit {}

class MockAnalyticsService extends Mock implements AnalyticsService {}

class MockTagBlacklistService extends Mock implements TagBlacklistService {}

class MockGetHistoryUseCase extends Mock implements GetHistoryUseCase {}

class MockClearHistoryUseCase extends Mock implements ClearHistoryUseCase {}

class MockRemoveHistoryItemUseCase extends Mock
    implements RemoveHistoryItemUseCase {}

class MockGetHistoryCountUseCase extends Mock
    implements GetHistoryCountUseCase {}

class MockHistoryCleanupService extends Mock implements HistoryCleanupService {}

class MockGetAllChapterHistoryUseCase extends Mock
    implements GetAllChapterHistoryUseCase {}

class MockAddToHistoryUseCase extends Mock implements AddToHistoryUseCase {}

class MockLogger extends Mock implements Logger {}

void main() {
  late MockWatchHistoryCubit mockWatchHistoryCubit;
  late MockWatchPlaybackCubit mockWatchPlaybackCubit;
  late MockSettingsCubit mockSettingsCubit;
  late MockSourceCubit mockSourceCubit;
  late MockNetworkCubit mockNetworkCubit;
  late MockDownloadBloc mockDownloadBloc;
  late MockStreakCubit mockStreakCubit;
  late MockAnalyticsService mockAnalytics;
  late MockTagBlacklistService mockBlacklist;
  late MockGetHistoryUseCase mockGetHistory;
  late MockClearHistoryUseCase mockClearHistory;
  late MockRemoveHistoryItemUseCase mockRemoveItem;
  late MockGetHistoryCountUseCase mockGetCount;
  late MockHistoryCleanupService mockCleanup;
  late MockGetAllChapterHistoryUseCase mockGetAllChapters;
  late MockAddToHistoryUseCase mockAddHistory;
  late MockLogger mockLogger;
  late MockSourceLoader mockSourceLoader;
  late MockContentSourceRegistry mockRegistry;
  late MockRemoteConfigService mockRemoteConfig;
  late MockSourceAuthService mockAuthService;

  final tReading = History(
    contentId: 'g123',
    sourceId: 'nhentai',
    lastViewed: DateTime(2026, 12, 7),
    title: 'Reading Title',
    coverUrl: '',
    totalPages: 20,
    lastPage: 5,
  );

  setUpAll(() {
    registerFallbackValue(const GetHistoryParams(page: 1, limit: 50));
    registerFallbackValue(const GetWatchHistoryParams());
    registerFallbackValue(<String>[]);
    registerFallbackValue((FeatureConfig _) => false);
    registerFallbackValue(
      Content(
        id: '',
        sourceId: '',
        title: '',
        coverUrl: '',
        tags: const [],
        artists: const [],
        characters: const [],
        parodies: const [],
        groups: const [],
        language: '',
        pageCount: 0,
        imageUrls: const [],
        uploadDate: DateTime(2026, 1, 1),
        favorites: 0,
      ),
    );
  });

  WatchProgress watchItem(String id) => WatchProgress(
    sourceId: 'lk21',
    contentId: id,
    chapterId: 'ep3',
    chapterTitle: 'Episode 3',
    title: 'Series $id',
    coverUrl: '',
    positionMs: 734000,
    durationMs: 1440000,
    lastViewed: DateTime(2026, 12, 8),
  );

  setUpAll(() {
    registerFallbackValue(const GetHistoryParams(page: 1, limit: 50));
    registerFallbackValue(const GetWatchHistoryParams());
  });

  void mockConnectivityChannels(WidgetTester tester) {
    const methodChannel = MethodChannel(
      'dev.fluttercommunity.plus/connectivity',
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      methodChannel,
      (call) async {
        if (call.method == 'check') return <String>['none'];
        return null;
      },
    );
    tester.binding.defaultBinaryMessenger.setMockStreamHandler(
      const EventChannel('dev.fluttercommunity.plus/connectivity_status'),
      MockStreamHandler.inline(onListen: (args, sink) {}),
    );
  }

  setUp(() {
    mockWatchHistoryCubit = MockWatchHistoryCubit();
    mockWatchPlaybackCubit = MockWatchPlaybackCubit();
    mockSettingsCubit = MockSettingsCubit();
    mockSourceCubit = MockSourceCubit();
    mockNetworkCubit = MockNetworkCubit();
    mockDownloadBloc = MockDownloadBloc();
    mockStreakCubit = MockStreakCubit();
    mockAnalytics = MockAnalyticsService();
    mockBlacklist = MockTagBlacklistService();
    mockGetHistory = MockGetHistoryUseCase();
    mockClearHistory = MockClearHistoryUseCase();
    mockRemoveItem = MockRemoveHistoryItemUseCase();
    mockGetCount = MockGetHistoryCountUseCase();
    mockCleanup = MockHistoryCleanupService();
    mockGetAllChapters = MockGetAllChapterHistoryUseCase();
    mockAddHistory = MockAddToHistoryUseCase();
    mockLogger = MockLogger();
    mockSourceLoader = MockSourceLoader();
    mockRegistry = MockContentSourceRegistry();
    mockRemoteConfig = MockRemoteConfigService();
    mockAuthService = MockSourceAuthService();
    when(() => mockRegistry.getSource(any())).thenReturn(null);
    when(() => mockAuthService.getSourcesSupportingOnlineFavorites())
        .thenReturn([]);
    when(() => mockRemoteConfig.getRawConfig(any())).thenReturn(null);
    when(() => mockRemoteConfig.isFeatureEnabled(any(), any()))
        .thenReturn(false);

    when(
      () => mockAnalytics.trackScreenView(
        any(),
        parameters: any(named: 'parameters'),
      ),
    ).thenAnswer((_) async {});
    when(() => mockBlacklist.syncAllAvailableSources())
        .thenAnswer((_) async {});
    when(
      () => mockBlacklist.isContentBlacklisted(
        any(),
        localEntries: any(named: 'localEntries'),
      ),
    ).thenReturn(false);

    when(() => mockGetHistory(any())).thenAnswer((_) async => [tReading]);

    when(() => mockWatchHistoryCubit.load()).thenAnswer((_) async {});
    when(() => mockWatchHistoryCubit.refresh()).thenAnswer((_) async {});
    when(() => mockWatchHistoryCubit.loadMore()).thenAnswer((_) async {});
    when(() => mockWatchHistoryCubit.clear()).thenAnswer((_) async {});
    when(
      () => mockWatchHistoryCubit.removeItem(
        sourceId: any(named: 'sourceId'),
        contentId: any(named: 'contentId'),
      ),
    ).thenAnswer((_) async {});
    when(
      () => mockWatchPlaybackCubit.play(
        sourceId: any(named: 'sourceId'),
        contentId: any(named: 'contentId'),
        chapterId: any(named: 'chapterId'),
        chapterData: any(named: 'chapterData'),
        chapterTitle: any(named: 'chapterTitle'),
        title: any(named: 'title'),
        coverUrl: any(named: 'coverUrl'),
        selectedIndex: any(named: 'selectedIndex'),
        startOver: any(named: 'startOver'),
      ),
    ).thenAnswer((_) async {});
    when(() => mockWatchPlaybackCubit.state)
        .thenReturn(const WatchPlaybackState());

    whenListen<SettingsState>(
      mockSettingsCubit,
      Stream<SettingsState>.empty(),
      initialState: const SettingsInitial(),
    );
    whenListen<SourceState>(
      mockSourceCubit,
      Stream<SourceState>.value(const SourceState()),
      initialState: const SourceState(),
    );
    whenListen<NetworkState>(
      mockNetworkCubit,
      Stream<NetworkState>.value(const NetworkInitial()),
      initialState: const NetworkInitial(),
    );
    whenListen<DownloadBlocState>(
      mockDownloadBloc,
      Stream<DownloadBlocState>.value(const DownloadInitial()),
      initialState: const DownloadInitial(),
    );
    when(() => mockSettingsCubit.getColumnsForOrientation(any())).thenReturn(2);
    when(() => mockStreakCubit.loadStreak()).thenAnswer((_) async {});
    when(() => mockStreakCubit.close()).thenAnswer((_) async {});
    whenListen<StreakState>(
      mockStreakCubit,
      Stream<StreakState>.value(
        StreakState(referenceDate: DateTime(2026, 1, 1)),
      ),
      initialState: StreakState(referenceDate: DateTime(2026, 1, 1)),
    );

    final getIt = GetIt.I;
    getIt.registerSingleton<WatchHistoryCubit>(mockWatchHistoryCubit);
    getIt.registerSingleton<WatchPlaybackCubit>(mockWatchPlaybackCubit);
    getIt.registerSingleton<AnalyticsService>(mockAnalytics);
    getIt.registerSingleton<TagBlacklistService>(mockBlacklist);
    getIt.registerSingleton<GetHistoryUseCase>(mockGetHistory);
    getIt.registerSingleton<ClearHistoryUseCase>(mockClearHistory);
    getIt.registerSingleton<RemoveHistoryItemUseCase>(mockRemoveItem);
    getIt.registerSingleton<GetHistoryCountUseCase>(mockGetCount);
    getIt.registerSingleton<HistoryCleanupService>(mockCleanup);
    getIt.registerSingleton<GetAllChapterHistoryUseCase>(mockGetAllChapters);
    getIt.registerSingleton<AddToHistoryUseCase>(mockAddHistory);
    getIt.registerSingleton<Logger>(mockLogger);
    getIt.registerSingleton<SourceLoader>(mockSourceLoader);
    getIt.registerSingleton<ContentSourceRegistry>(mockRegistry);
    getIt.registerSingleton<RemoteConfigService>(mockRemoteConfig);
    getIt.registerSingleton<SourceAuthService>(mockAuthService);
    getIt.registerSingleton<StreakCubit>(mockStreakCubit);
  });

  tearDown(() {
    GetIt.I.reset();
  });

  Future<void> pumpFrames(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> pumpScreen(
    WidgetTester tester, {
    HistoryTab initialTab = HistoryTab.reading,
    List<WatchProgress> watching = const [],
    bool watchingError = false,
  }) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    mockConnectivityChannels(tester);

    final watchState = WatchHistoryState(
      items: watching,
      errorMessage: watchingError ? 'db down' : null,
    );
    when(() => mockWatchHistoryCubit.state).thenReturn(watchState);
    whenListen<WatchHistoryState>(
      mockWatchHistoryCubit,
      Stream<WatchHistoryState>.value(watchState),
      initialState: watchState,
    );

    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) => HistoryScreen(initialTab: initialTab),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider<SettingsCubit>.value(value: mockSettingsCubit),
          BlocProvider<SourceCubit>.value(value: mockSourceCubit),
          BlocProvider<NetworkCubit>.value(value: mockNetworkCubit),
          BlocProvider<DownloadBloc>.value(value: mockDownloadBloc),
        ],
        child: MaterialApp.router(
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: const [Locale('en')],
          routerConfig: router,
        ),
      ),
    );
    await pumpFrames(tester);
  }

  group('HistoryScreen Reading vs Watching tabs', () {
    testWidgets('defaults to Reading and shows reading rows', (tester) async {
      await pumpScreen(tester);

      expect(find.text('Reading'), findsOneWidget);
      expect(find.text('Watching'), findsOneWidget);
      expect(find.text('Reading Title'), findsOneWidget);
    });

    testWidgets('initialTab watching shows watch rows with progress', (
      tester,
    ) async {
      await pumpScreen(
        tester,
        initialTab: HistoryTab.watching,
        watching: [watchItem('s1')],
      );

      verify(() => mockWatchHistoryCubit.load()).called(1);
      expect(find.text('Series s1'), findsOneWidget);
      // resume label carries episode + mm:ss position text
      expect(find.textContaining('Episode 3'), findsOneWidget);
      expect(find.textContaining('12:14'), findsOneWidget);
    });

    testWidgets('tapping Watching switches scope and tapping a row resumes', (
      tester,
    ) async {
      await pumpScreen(tester, watching: [watchItem('s1')]);

      await tester.tap(find.text('Watching'));
      await pumpFrames(tester);
      verify(() => mockWatchHistoryCubit.load()).called(1);
      expect(find.text('Series s1'), findsOneWidget);

      await tester.tap(find.text('Series s1'));
      await pumpFrames(tester);
      verify(
        () => mockWatchPlaybackCubit.play(
          sourceId: 'lk21',
          contentId: 's1',
          chapterId: 'ep3',
          chapterData: null,
          chapterTitle: 'Episode 3',
          title: 'Series s1',
          coverUrl: '',
          selectedIndex: 0,
          startOver: false,
        ),
      ).called(1);
    });

    testWidgets('watching remove asks confirm then removes the series', (
      tester,
    ) async {
      await pumpScreen(
        tester,
        initialTab: HistoryTab.watching,
        watching: [watchItem('s1')],
      );

      await tester.tap(find.byKey(const Key('historyMoreButton')).first);
      await pumpFrames(tester);
      await tester.tap(find.text('Remove'));
      await pumpFrames(tester);
      expect(
        find.text('Remove this title from watch history?'),
        findsOneWidget,
      );

      await tester.tap(find.text('Remove').last);
      await pumpFrames(tester);
      verify(
        () =>
            mockWatchHistoryCubit.removeItem(sourceId: 'lk21', contentId: 's1'),
      ).called(1);
    });

    testWidgets(
      'reading resume passes sourceId to reader and Details opens content',
      (tester) async {
        String? lastRoute;
        tester.view.physicalSize = const Size(1400, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        mockConnectivityChannels(tester);

        const watchState = WatchHistoryState();
        when(() => mockWatchHistoryCubit.state).thenReturn(watchState);
        whenListen<WatchHistoryState>(
          mockWatchHistoryCubit,
          Stream<WatchHistoryState>.value(watchState),
          initialState: watchState,
        );

        final router = GoRouter(
          initialLocation: '/',
          routes: [
            GoRoute(
              path: '/',
              builder: (context, state) => const HistoryScreen(),
            ),
            GoRoute(
              path: '/reader/:id',
              builder: (context, state) {
                lastRoute = state.uri.toString();
                return const Scaffold(body: Text('Reader Stub'));
              },
            ),
            GoRoute(
              path: '/content/:id',
              builder: (context, state) {
                lastRoute = state.uri.toString();
                return const Scaffold(body: Text('Detail Stub'));
              },
            ),
          ],
        );
        addTearDown(router.dispose);

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider<SettingsCubit>.value(value: mockSettingsCubit),
              BlocProvider<SourceCubit>.value(value: mockSourceCubit),
              BlocProvider<NetworkCubit>.value(value: mockNetworkCubit),
              BlocProvider<DownloadBloc>.value(value: mockDownloadBloc),
            ],
            child: MaterialApp.router(
              localizationsDelegates: const [
                AppLocalizations.delegate,
                GlobalMaterialLocalizations.delegate,
                GlobalWidgetsLocalizations.delegate,
                GlobalCupertinoLocalizations.delegate,
              ],
              supportedLocales: const [Locale('en')],
              routerConfig: router,
            ),
          ),
        );
        await pumpFrames(tester);

        await tester.tap(find.byKey(const Key('historyResumeButton')).first);
        await pumpFrames(tester);
        expect(
          lastRoute,
          '/reader/g123?page=5&forceStartFromBeginning=false&sourceId=nhentai',
        );
        router.pop();
        await pumpFrames(tester);

        await tester.tap(find.byKey(const Key('historyMoreButton')).first);
        await pumpFrames(tester);
        await tester.tap(find.text('Details'));
        await pumpFrames(tester);
        expect(lastRoute, '/content/g123?sourceId=nhentai');
      },
    );

    testWidgets('watching empty shows empty message', (tester) async {
      await pumpScreen(tester, initialTab: HistoryTab.watching);

      expect(find.textContaining('No watch history yet'), findsWidgets);
    });
  });
}
