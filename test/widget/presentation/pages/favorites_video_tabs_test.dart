import 'dart:async';
import 'dart:io';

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
import 'package:nhasixapp/core/services/favorite_cover_store.dart';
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

class MockFavoriteCoverStore extends Mock implements FavoriteCoverStore {}

/// Pre-errored completer used to prime the ImageCache in tests.
class _PrimedErrorCompleter extends ImageStreamCompleter {}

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
    registerFallbackValue(0);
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
    Stream<FavoriteState>? stateStream,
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
      stateStream ?? Stream<FavoriteState>.value(loaded),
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
      expect(find.text('Online'), findsOneWidget);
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

    FavoriteLoaded loadedWith(String id, String title, String coverUrl) =>
        FavoriteLoaded(
          favorites: [
            <String, dynamic>{
              'id': id,
              'source_id': 'src',
              'title': title,
              'cover_url': coverUrl,
              'added_at': 1710000000000,
            },
          ],
          collections: const [],
          currentPage: 1,
          hasMore: false,
          totalCount: 1,
          lastUpdated: DateTime(2026, 4, 12),
          totalAllCount: 1,
          uncategorizedCount: 1,
          mediaFilter: FavoriteMediaFilter.reading,
        );

    MockFavoriteCoverStore stubStore() {
      final store = MockFavoriteCoverStore();
      when(() => store.hasFailed(any(), any())).thenReturn(false);
      when(
        () => store.saveCover(
          sourceId: any(named: 'sourceId'),
          contentId: any(named: 'contentId'),
          coverUrl: any(named: 'coverUrl'),
        ),
      ).thenAnswer((_) async => true);
      when(() => store.deleteCover(any(), any())).thenAnswer((_) async {});
      when(() => store.resolveLocalFileEntry(any(), any()))
          .thenAnswer((_) async => null);
      when(() => store.deleteCoverIfVersionMatches(any(), any(), any()))
          .thenAnswer((_) async => false);
      GetIt.I.registerSingleton<FavoriteCoverStore>(store);
      return store;
    }

    bool hasLocalImage(String marker) => find
        .byWidgetPredicate((w) {
          if (w is! Image) return false;
          // Image.file may wrap its provider in ResizeImage.
          final provider = w.image;
          final inner = provider is ResizeImage
              ? provider.imageProvider
              : provider;
          return inner is FileImage && inner.file.path.contains(marker);
        })
        .evaluate()
        .isNotEmpty;

    testWidgets('local favorite visible card backfills its cover', (
      tester,
    ) async {
      final store = stubStore();
      when(() => store.resolveLocalFileEntry(any(), any()))
          .thenAnswer((_) async => null);
      await pumpScreen(
        tester,
        loadedWith('l1', 'Local One', 'https://cdn.example/c.jpg'),
      );
      await pumpFrames(tester);

      verify(
        () => store.saveCover(
          sourceId: 'src',
          contentId: 'l1',
          coverUrl: 'https://cdn.example/c.jpg',
        ),
      ).called(1);
    });

    testWidgets(
      'reused card ignores stale resolve completion after identity change',
      (tester) async {
        final store = stubStore();
        final gateA = Completer<LocalCoverEntry?>();
        when(() => store.resolveLocalFileEntry('src', 'a1'))
            .thenAnswer((_) => gateA.future);
        when(() => store.resolveLocalFileEntry('src', 'b1')).thenAnswer(
          (_) async => LocalCoverEntry(File('/tmp/b1-cover.img'), 7),
        );
        final controller = StreamController<FavoriteState>();
        addTearDown(controller.close);

        // Prime the ImageCache under the exact ResizeImage key the
        // card will use, with a corrupt (errored) completer: B's
        // load must hit it, error, and evict that exact key.
        final primedProvider = ResizeImage(
          FileImage(File('/tmp/b1-cover.img')),
          width: 400,
        );
        final primedCompleter = _PrimedErrorCompleter();
        final primedKey = await primedProvider.obtainKey(
          ImageConfiguration.empty,
        );
        PaintingBinding.instance.imageCache.putIfAbsent(
          primedKey,
          () => primedCompleter,
        );
        // Suppress FlutterError reporting for the primed error; the
        // stored error still delivers to the card's Image listener.
        primedCompleter.addListener(
          ImageStreamListener(
            (_, _) {},
            onError: (_, _) {},
            reportErrors: false,
          ),
        );
        primedCompleter.reportError(
          exception: StateError('corrupt'),
          stack: StackTrace.empty,
        );
        expect(
          PaintingBinding.instance.imageCache.containsKey(primedKey),
          isTrue,
        );
        // Prime the ambient width-48 key too: version-change eviction
        // must clear it alongside the foreground key.
        final primedAmbientProvider = ResizeImage(
          FileImage(File('/tmp/b1-cover.img')),
          width: 48,
        );
        final primedAmbientCompleter = _PrimedErrorCompleter();
        final primedAmbientKey = await primedAmbientProvider.obtainKey(
          ImageConfiguration.empty,
        );
        PaintingBinding.instance.imageCache.putIfAbsent(
          primedAmbientKey,
          () => primedAmbientCompleter,
        );
        primedAmbientCompleter.addListener(
          ImageStreamListener(
            (_, _) {},
            onError: (_, _) {},
            reportErrors: false,
          ),
        );
        primedAmbientCompleter.reportError(
          exception: StateError('corrupt'),
          stack: StackTrace.empty,
        );

        await pumpScreen(
          tester,
          loadedWith('a1', 'Alpha', ''),
          stateStream: controller.stream,
        );
        // Same grid slot now shows item B: the card state is reused
        // with a new identity, invalidating A's pending resolve.
        controller.add(loadedWith('b1', 'Beta', ''));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        // B's local Image carries the versioned load identity.
        expect(
          find.byKey(const ValueKey<String>('["src","b1"]:7')),
          findsOneWidget,
        );

        gateA.complete(null);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(hasLocalImage('a1-cover'), isFalse);
        // Let B's missing local file deliver its Image.file error so
        // the versioned corrupt cleanup runs for B only.
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        });
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        verify(() => store.deleteCoverIfVersionMatches('src', 'b1', 7))
            .called(1);
        // The exact ResizeImage cache key was evicted on version
        // change, so a same-path replacement decodes fresh bytes.
        expect(
          PaintingBinding.instance.imageCache.containsKey(primedKey),
          isFalse,
        );
        expect(
          PaintingBinding.instance.imageCache.containsKey(primedAmbientKey),
          isFalse,
        );
        verifyNever(
          () => store.deleteCoverIfVersionMatches('src', 'a1', any()),
        );
      },
    );

    testWidgets('Online tab skips local cover persistence', (tester) async {
      final store = stubStore();
      when(() => mockAuthService.getSourcesSupportingOnlineFavorites())
          .thenReturn(['online-src']);
      when(() => mockRemoteConfig.isFeatureEnabled(any(), any()))
          .thenReturn(true);
      when(() => mockAuthService.hasSession(any()))
          .thenAnswer((_) async => true);
      when(
        () => mockAuthService.getFavorites(
          'online-src',
          query: any(named: 'query'),
          page: any(named: 'page'),
        ),
      ).thenAnswer(
        (_) async => <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'o1',
            'english_title': 'Online One',
            'thumbnail': 'https://cdn.example/o.jpg',
            'cover': '',
            'source_id': 'online-src',
          },
        ],
      );

      await pumpScreen(tester, emptyLoaded());
      await tester.tap(find.text('Online'));
      await pumpFrames(tester);

      expect(find.text('Online One'), findsWidgets);
      verifyNever(() => store.resolveLocalFileEntry(any(), any()));
      verifyNever(
        () => store.saveCover(
          sourceId: any(named: 'sourceId'),
          contentId: any(named: 'contentId'),
          coverUrl: any(named: 'coverUrl'),
        ),
      );
    });

    testWidgets('Online card actually fetches bytes via coverStore and renders '
        'cover with zero disk writes', (tester) async {
      final store = stubStore();
      final jpegBytes = Uint8List.fromList(<int>[
        0xFF,
        0xD8,
        0xFF,
        0xE0,
        0,
        0,
        0,
        0,
        0,
        0,
        0,
        0,
      ]);
      when(
        () => store.fetchCoverBytes(
          sourceId: any(named: 'sourceId'),
          coverUrl: any(named: 'coverUrl'),
        ),
      ).thenAnswer((_) async => jpegBytes);
      when(() => mockAuthService.getSourcesSupportingOnlineFavorites())
          .thenReturn(['online-src']);
      when(() => mockRemoteConfig.isFeatureEnabled(any(), any()))
          .thenReturn(true);
      when(() => mockAuthService.hasSession(any()))
          .thenAnswer((_) async => true);
      when(
        () => mockAuthService.getFavorites(
          'online-src',
          query: any(named: 'query'),
          page: any(named: 'page'),
        ),
      ).thenAnswer(
        (_) async => <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'o2',
            'english_title': 'Online Two',
            'thumbnail': 'https://cdn.example/o2.jpg',
            'cover_url': 'https://cdn.example/o2.jpg',
            'cover': '',
            'source_id': 'online-src',
          },
        ],
      );

      await pumpScreen(tester, emptyLoaded());
      await tester.tap(find.text('Online'));
      await pumpFrames(tester);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump();

      // Positive fetch: the Online card must really call the
      // store's validated read-only byte fetch (screen passes
      // coverStore) and render the returned bytes.
      // At least once: screen-level rebuilds while the Online
      // tab settles may recreate the card State (each new State
      // kicks its own single-flight load), so exact-once is a
      // stage-level guarantee, not a screen-level one.
      verify(
        () => store.fetchCoverBytes(
          sourceId: 'online-src',
          coverUrl: 'https://cdn.example/o2.jpg',
        ),
      ).called(greaterThanOrEqualTo(1));
      final memoryImages = find
          .byWidgetPredicate((w) {
            if (w is! Image) return false;
            final provider = w.image;
            return provider is ResizeImage &&
                provider.imageProvider is MemoryImage;
          })
          .evaluate()
          .map((e) => e.widget as Image)
          .toList();
      expect(memoryImages, isNotEmpty);
      expect(
        memoryImages.every(
          (image) => identical(
            ((image.image as ResizeImage).imageProvider as MemoryImage).bytes,
            jpegBytes,
          ),
        ),
        isTrue,
      );
      // Zero writes to favorites_covers/: Online never persists.
      verifyNever(() => store.resolveLocalFileEntry(any(), any()));
      verifyNever(
        () => store.saveCover(
          sourceId: any(named: 'sourceId'),
          contentId: any(named: 'contentId'),
          coverUrl: any(named: 'coverUrl'),
        ),
      );
      verifyNever(() => store.deleteCover(any(), any()));
      verifyNever(() => store.deleteCoverIfVersionMatches(any(), any(), any()));
    });
  });
}
