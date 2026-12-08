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
import 'package:nhasixapp/core/config/config_models.dart';
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/core/config/source_loader.dart';
import 'package:nhasixapp/core/services/source_auth_service.dart';
import 'package:nhasixapp/domain/value_objects/favorite_key.dart';
import 'package:nhasixapp/domain/value_objects/favorite_media_filter.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/downloads/state/download_bloc.dart';
import 'package:nhasixapp/presentation/cubits/favorite/favorite_cubit.dart';
import 'package:nhasixapp/presentation/cubits/network/network_cubit.dart';
import 'package:nhasixapp/presentation/cubits/settings/settings_cubit.dart';
import 'package:nhasixapp/presentation/cubits/source/source_cubit.dart';
import 'package:nhasixapp/presentation/cubits/source/source_state.dart';
import 'package:nhasixapp/presentation/cubits/streak/streak_cubit.dart';
import 'package:nhasixapp/presentation/pages/favorites/favorites_screen.dart';

class MockFavoriteCubit extends Mock implements FavoriteCubit {}

class MockSettingsCubit extends Mock implements SettingsCubit {}

class MockSourceAuthService extends Mock implements SourceAuthService {}

class MockContentSourceRegistry extends Mock implements ContentSourceRegistry {}

class MockRemoteConfigService extends Mock implements RemoteConfigService {}

class MockSourceCubit extends Mock implements SourceCubit {}

class MockNetworkCubit extends Mock implements NetworkCubit {}

class MockDownloadBloc extends Mock implements DownloadBloc {}

class MockStreakCubit extends Mock implements StreakCubit {}

class MockSourceLoader extends Mock implements SourceLoader {}

void main() {
  late MockFavoriteCubit mockCubit;
  late MockSettingsCubit mockSettingsCubit;
  late MockSourceAuthService mockAuthService;
  late MockContentSourceRegistry mockRegistry;
  late MockRemoteConfigService mockRemoteConfig;
  late MockSourceCubit mockSourceCubit;
  late MockNetworkCubit mockNetworkCubit;
  late MockDownloadBloc mockDownloadBloc;
  late MockStreakCubit mockStreakCubit;
  late MockSourceLoader mockSourceLoader;

  FavoriteLoaded testLoaded({FavoriteMediaFilter? mediaFilter}) =>
      FavoriteLoaded(
        favorites: const [
          {
            'id': '1',
            'source_id': 'lk21',
            'title': 'Video One',
            'cover_url': '',
            'added_at': 1710000000000,
          },
        ],
        collections: const [],
        currentPage: 1,
        hasMore: false,
        totalCount: 1,
        lastUpdated: DateTime(2026, 4, 12),
        totalAllCount: 3,
        uncategorizedCount: 1,
        mediaFilter: mediaFilter,
      );

  FavoriteLoaded emptyLoaded({FavoriteMediaFilter? mediaFilter}) =>
      FavoriteLoaded(
        favorites: const [],
        collections: const [],
        currentPage: 1,
        hasMore: false,
        totalCount: 0,
        lastUpdated: DateTime(2026, 4, 12),
        totalAllCount: 0,
        uncategorizedCount: 0,
        mediaFilter: mediaFilter,
      );

  setUpAll(() {
    registerFallbackValue('');
    registerFallbackValue(<String>[]);
    registerFallbackValue((id: '', sourceId: ''));
    registerFallbackValue(<FavoriteKey>[]);
    registerFallbackValue((FeatureConfig _) => false);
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
    mockCubit = MockFavoriteCubit();
    mockSettingsCubit = MockSettingsCubit();
    mockAuthService = MockSourceAuthService();
    mockRegistry = MockContentSourceRegistry();
    mockRemoteConfig = MockRemoteConfigService();
    mockSourceCubit = MockSourceCubit();
    mockNetworkCubit = MockNetworkCubit();
    mockDownloadBloc = MockDownloadBloc();
    mockStreakCubit = MockStreakCubit();
    mockSourceLoader = MockSourceLoader();

    when(() => mockAuthService.getSourcesSupportingOnlineFavorites())
        .thenReturn([]);
    when(() => mockRegistry.getSource(any())).thenReturn(null);
    when(() => mockRemoteConfig.getRawConfig(any())).thenReturn(null);
    when(() => mockRemoteConfig.isFeatureEnabled(any(), any()))
        .thenReturn(false);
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
    when(() => mockCubit.setMediaFilter(any())).thenAnswer((_) async {});
    when(() => mockCubit.close()).thenAnswer((_) async {});

    GetIt.I.registerSingleton<FavoriteCubit>(mockCubit);
    GetIt.I.registerSingleton<SourceAuthService>(mockAuthService);
    GetIt.I.registerSingleton<ContentSourceRegistry>(mockRegistry);
    GetIt.I.registerSingleton<RemoteConfigService>(mockRemoteConfig);
    GetIt.I.registerSingleton<SourceLoader>(mockSourceLoader);
    GetIt.I.registerSingleton<StreakCubit>(mockStreakCubit);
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
    WidgetTester tester,
    FavoriteLoaded loaded, {
    FavoritesMediaScope? initialScope,
  }) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    mockConnectivityChannels(tester);

    when(() => mockCubit.state).thenReturn(loaded);
    whenListen<FavoriteState>(
      mockCubit,
      Stream<FavoriteState>.value(loaded),
      initialState: loaded,
    );

    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) =>
              FavoritesScreen(initialScope: initialScope),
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

  group('FavoritesScreen Bookmarks vs Watchlist tabs', () {
    testWidgets('defaults to Bookmarks and applies reading filter on init', (
      tester,
    ) async {
      await pumpScreen(tester, testLoaded());

      expect(find.text('Bookmarks'), findsOneWidget);
      expect(find.text('Watchlist'), findsOneWidget);
      verify(() => mockCubit.setMediaFilter(FavoriteMediaFilter.reading))
          .called(1);
    });

    testWidgets('initialScope watchlist applies video filter on init', (
      tester,
    ) async {
      await pumpScreen(
        tester,
        testLoaded(mediaFilter: FavoriteMediaFilter.video),
        initialScope: FavoritesMediaScope.watchlist,
      );

      verify(() => mockCubit.setMediaFilter(FavoriteMediaFilter.video))
          .called(1);
      expect(find.text('Video One'), findsOneWidget);
    });

    testWidgets('tapping Watchlist switches scope without touching Online', (
      tester,
    ) async {
      await pumpScreen(tester, testLoaded());

      await tester.tap(find.text('Watchlist'));
      await pumpFrames(tester);

      verify(() => mockCubit.setMediaFilter(FavoriteMediaFilter.video))
          .called(1);
      // Online tab untouched: no login forced, offline content intact.
      expect(find.text('ONLINE'), findsOneWidget);
      expect(find.text('Video One'), findsOneWidget);
    });

    testWidgets('empty watchlist shows watchlist message', (tester) async {
      await pumpScreen(
        tester,
        emptyLoaded(mediaFilter: FavoriteMediaFilter.video),
        initialScope: FavoritesMediaScope.watchlist,
      );

      expect(find.textContaining('Your watchlist is empty'), findsWidgets);
    });
  });
}
