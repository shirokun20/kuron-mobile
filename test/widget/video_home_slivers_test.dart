import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalCupertinoLocalizations, GlobalMaterialLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:go_router/go_router.dart';
import 'package:kuron_core/kuron_core.dart' hide SortOption;
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/core/config/config_models.dart';
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/core/config/source_loader.dart';
import 'package:nhasixapp/core/config/source_video_profile_resolver.dart';
import 'package:nhasixapp/core/services/language_service.dart';
import 'package:nhasixapp/core/services/source_auth_service.dart';
import 'package:nhasixapp/domain/entities/entities.dart';
import 'package:nhasixapp/presentation/cubits/video_home_rails/video_home_rails_cubit.dart';
import 'package:nhasixapp/presentation/cubits/video_home_rails/video_home_rails_state.dart';
import 'package:nhasixapp/domain/usecases/reader_identity/reader_identity_usecases.dart';
import 'package:nhasixapp/domain/value_objects/source_video_layout.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/cubits/network/network_cubit.dart';
import 'package:nhasixapp/presentation/cubits/settings/settings_cubit.dart';
import 'package:nhasixapp/presentation/cubits/source/source_cubit.dart';
import 'package:nhasixapp/presentation/cubits/source/source_state.dart';
import 'package:nhasixapp/presentation/cubits/streak/streak_cubit.dart';
import 'package:nhasixapp/presentation/cubits/watch_history/watch_history_cubit.dart';
import 'package:nhasixapp/presentation/cubits/watch_history/watch_history_state.dart';
import 'package:nhasixapp/presentation/downloads/state/download_bloc.dart';
import 'package:nhasixapp/presentation/pages/main/widgets/main_grid_card.dart';
import 'package:nhasixapp/presentation/pages/main/widgets/video_home_slivers.dart';
import 'package:nhasixapp/presentation/widgets/app_drawer_content.dart';
import 'package:nhasixapp/presentation/widgets/ambient_cover_stage.dart';
import 'package:nhasixapp/presentation/widgets/app_scaffold_with_offline.dart';

class _MockVideoHomeRailsCubit extends MockCubit<VideoHomeRailsState>
    implements VideoHomeRailsCubit {}

class _MockWatchHistoryCubit extends MockCubit<WatchHistoryState>
    implements WatchHistoryCubit {}

class _MockDownloadBloc extends MockBloc<DownloadEvent, DownloadBlocState>
    implements DownloadBloc {}

class _MockSourceCubit extends MockCubit<SourceState> implements SourceCubit {}

class _MockNetworkCubit extends MockCubit<NetworkState>
    implements NetworkCubit {}

class _MockSettingsCubit extends MockCubit<SettingsState>
    implements SettingsCubit {}

class _MockStreakCubit extends MockCubit<StreakState> implements StreakCubit {}

class _MockRemoteConfigService extends Mock implements RemoteConfigService {}

class _MockSourceLoader extends Mock implements SourceLoader {}

class _MockSourceAuthService extends Mock implements SourceAuthService {}

class _MockContentSourceRegistry extends Mock
    implements ContentSourceRegistry {}

class _MockLanguageService extends Mock implements LanguageService {}

class _MockGetReaderBadgeUseCase extends Mock
    implements GetReaderBadgeUseCase {}

class _FakeContentSource extends Mock implements ContentSource {}

Content _videoItem(
  String id, {
  String sourceId = 'lk21',
  String? title,
  String? subTitle,
}) {
  return Content(
    id: id,
    sourceId: sourceId,
    title: title ?? 'Video $id',
    coverUrl: '',
    tags: const [],
    artists: const [],
    characters: const [],
    parodies: const [],
    groups: const [],
    language: '',
    pageCount: 0,
    imageUrls: const [],
    uploadDate: DateTime.fromMillisecondsSinceEpoch(0),
    subTitle: subTitle,
  );
}

SortingConfig _sortingWithPopular() {
  return const SortingConfig(
    allowDynamicReSort: true,
    defaultSort: 'newest',
    widgetType: SortWidgetType.chips,
    options: [
      SortOptionConfig(
        value: 'newest',
        apiValue: 'newest',
        label: 'Newest',
        displayLabel: 'Newest',
        isDefault: true,
      ),
      SortOptionConfig(
        value: 'popular',
        apiValue: 'popular',
        label: 'Popular',
        displayLabel: 'Popular',
      ),
    ],
    messages: SortingMessages(dropdownLabel: 'Sort'),
  );
}

void main() {
  late _MockWatchHistoryCubit watchHistoryCubit;
  late _MockDownloadBloc downloadBloc;
  late _MockSourceCubit sourceCubit;
  late _MockNetworkCubit networkCubit;
  late _MockSettingsCubit settingsCubit;
  late _MockStreakCubit streakCubit;
  late _MockRemoteConfigService remoteConfigService;
  late _MockSourceLoader sourceLoader;
  late _MockSourceAuthService sourceAuthService;
  late _MockContentSourceRegistry registry;
  late _MockLanguageService languageService;
  late _MockGetReaderBadgeUseCase getReaderBadge;

  setUp(() async {
    await GetIt.instance.reset();
    watchHistoryCubit = _MockWatchHistoryCubit();
    downloadBloc = _MockDownloadBloc();
    sourceCubit = _MockSourceCubit();
    networkCubit = _MockNetworkCubit();
    settingsCubit = _MockSettingsCubit();
    streakCubit = _MockStreakCubit();
    remoteConfigService = _MockRemoteConfigService();
    sourceLoader = _MockSourceLoader();
    sourceAuthService = _MockSourceAuthService();
    registry = _MockContentSourceRegistry();
    languageService = _MockLanguageService();
    getReaderBadge = _MockGetReaderBadgeUseCase();

    when(() => watchHistoryCubit.state).thenReturn(const WatchHistoryState());
    when(() => downloadBloc.state).thenReturn(DownloadInitial());
    when(() => networkCubit.state).thenReturn(
      const NetworkConnected(connectionType: NetworkConnectionType.wifi),
    );
    when(() => settingsCubit.state).thenReturn(SettingsInitial());
    when(() => settingsCubit.getColumnsForOrientation(any())).thenReturn(2);
    when(() => streakCubit.state)
        .thenReturn(StreakState(referenceDate: DateTime(2026, 12, 8)));
    when(() => streakCubit.loadStreak()).thenAnswer((_) async {});
    when(() => registry.getSource(any())).thenReturn(null);
    when(() => registry.allSources).thenReturn(const []);
    when(() => languageService.flagEmoji(any())).thenReturn(null);
    when(() => languageService.displayName(any())).thenReturn('EN');
    when(() => remoteConfigService.getConfig(any())).thenReturn(null);
    when(() => remoteConfigService.getRawConfig(any())).thenReturn(null);
    when(() => remoteConfigService.manifest).thenReturn(null);
    when(() => remoteConfigService.isFeatureEnabled(any(), any()))
        .thenReturn(true);
    when(() => sourceLoader.isDisabled(any())).thenReturn(false);
    when(() => sourceLoader.isUnderMaintenance(any())).thenReturn(false);
    when(() => sourceLoader.maintenanceSourceIds).thenReturn(const <String>{});
    when(() => sourceAuthService.hasSession(any()))
        .thenAnswer((_) async => false);
    when(() => getReaderBadge())
        .thenAnswer((_) async => throw Exception('none'));

    GetIt.instance.registerSingleton<RemoteConfigService>(remoteConfigService);
    GetIt.instance.registerSingleton<SourceLoader>(sourceLoader);
    GetIt.instance.registerSingleton<SourceAuthService>(sourceAuthService);
    GetIt.instance.registerSingleton<ContentSourceRegistry>(registry);
    GetIt.instance.registerSingleton<LanguageService>(languageService);
    GetIt.instance.registerSingleton<GetReaderBadgeUseCase>(getReaderBadge);
    GetIt.instance.registerSingleton<StreakCubit>(streakCubit);
    GetIt.instance.registerSingleton<SourceVideoProfileResolver>(
      SourceVideoProfileResolver(remoteConfigService: remoteConfigService),
    );
  });

  tearDown(() async {
    await GetIt.instance.reset();
  });

  Widget buildVideoHomeHarness({
    required WidgetTester tester,
    required Size screenSize,
    required SourceVideoLayout layout,
    required List<Content> contents,
    String sourceId = 'lk21',
    SortingConfig? sortingConfig,
    bool hasSearchFilterSupport = true,
    bool blurThumbnails = false,
    Set<String> blacklistedIds = const {},
    void Function(Content)? onContentTap,
    void Function(Content)? onWatchNowTap,
    void Function(SortOption)? onSortChanged,
    void Function(WatchProgress)? onResumeTap,
    VoidCallback? onSeeAllWatchingTap,
    VideoHomeRailsCubit? railsCubit,
    void Function(VideoRailSpec)? onSeeAllRail,
    bool showFilterButton = false,
    int activeFilterCount = 0,
    VoidCallback? onOpenFilterSheet,
    bool wrapInScaffoldWithOffline = false,
  }) {
    tester.view.physicalSize = screenSize;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final activeSource = _FakeContentSource();
    when(() => activeSource.id).thenReturn(sourceId);
    when(() => activeSource.displayName).thenReturn(sourceId.toUpperCase());
    when(() => activeSource.supportsAuthentication).thenReturn(false);
    when(() => activeSource.iconPath).thenReturn('');
    when(() => sourceCubit.state).thenReturn(
      SourceState(activeSource: activeSource, availableSources: [activeSource]),
    );

    final scrollBody = CustomScrollView(
      slivers: [
        VideoHomeSlivers(
          sourceId: sourceId,
          videoLayout: layout,
          contents: contents,
          currentSortOption: SortOption.newest,
          sortingConfig: sortingConfig,
          hasSearchFilterSupport: hasSearchFilterSupport,
          blurThumbnails: blurThumbnails,
          isBlacklisted: (c) => blacklistedIds.contains(c.id),
          onContentTap: onContentTap ?? (_) {},
          onWatchNowTap: onWatchNowTap ?? (_) {},
          onSortChanged: onSortChanged ?? (_) {},
          onNavigateToSearch: () {},
          onResumeTap: onResumeTap ?? (_) {},
          onSeeAllWatchingTap: onSeeAllWatchingTap ?? () {},
          watchHistoryCubit: watchHistoryCubit,
          railsCubit: railsCubit,
          onSeeAllRail: onSeeAllRail,
          showFilterButton: showFilterButton,
          activeFilterCount: activeFilterCount,
          onOpenFilterSheet: onOpenFilterSheet,
        ),
      ],
    );

    final child = wrapInScaffoldWithOffline
        ? AppScaffoldWithOffline(
            title: 'Kuron',
            drawer: const Drawer(child: AppDrawerContent(isDrawer: true)),
            body: scrollBody,
          )
        : Scaffold(body: scrollBody);

    final providers = [
      BlocProvider<WatchHistoryCubit>.value(value: watchHistoryCubit),
      BlocProvider<DownloadBloc>.value(value: downloadBloc),
      BlocProvider<SourceCubit>.value(value: sourceCubit),
      BlocProvider<NetworkCubit>.value(value: networkCubit),
      BlocProvider<SettingsCubit>.value(value: settingsCubit),
      BlocProvider<StreakCubit>.value(value: streakCubit),
    ];

    if (wrapInScaffoldWithOffline) {
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (context, state) => SizedBox(
              width: screenSize.width,
              height: screenSize.height,
              child: child,
            ),
          ),
        ],
      );
      return MultiBlocProvider(
        providers: providers,
        child: MaterialApp.router(
          routerConfig: router,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: const [Locale('en')],
        ),
      );
    }

    return MultiBlocProvider(
      providers: providers,
      child: MaterialApp(
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: const [Locale('en')],
        home: MediaQuery(
          data: MediaQueryData(size: screenSize),
          child: SizedBox(
            width: screenSize.width,
            height: screenSize.height,
            child: child,
          ),
        ),
      ),
    );
  }

  group('VideoHomeSlivers adaptive grid & breakpoints', () {
    testWidgets('360dp compact uses 2 columns for poster layout', (
      tester,
    ) async {
      final items = List.generate(7, (i) => _videoItem('v$i'));
      await tester.pumpWidget(
        buildVideoHomeHarness(
          tester: tester,
          screenSize: const Size(360, 1400),
          layout: SourceVideoLayout.poster,
          contents: items,
        ),
      );
      await tester.pump();

      final cards = tester.widgetList<MainGridCard>(find.byType(MainGridCard));
      expect(cards.length, 6); // 7 items minus 1 spotlight = 6 grid items

      final rects = find
          .byType(MainGridCard)
          .evaluate()
          .map((e) => tester.getRect(find.byWidget(e.widget)))
          .toList();
      // First two cards share the same Y top row -> 2 columns.
      expect(rects[0].top, equals(rects[1].top));
      expect(rects[2].top, greaterThan(rects[0].top));
    });

    testWidgets('compact split <320dp falls back to 1 column', (tester) async {
      final items = List.generate(4, (i) => _videoItem('v$i'));
      await tester.pumpWidget(
        buildVideoHomeHarness(
          tester: tester,
          screenSize: const Size(300, 1400),
          layout: SourceVideoLayout.poster,
          contents: items,
        ),
      );
      await tester.pump();

      final rects = find
          .byType(MainGridCard)
          .evaluate()
          .map((e) => tester.getRect(find.byWidget(e.widget)))
          .toList();
      expect(rects.length, 3);
      expect(rects[1].top, greaterThan(rects[0].top));
      expect(rects[2].top, greaterThan(rects[1].top));
    });

    testWidgets(
      '900dp uses drawer (no sidebar); 901dp shows persistent sidebar',
      (tester) async {
        final items = List.generate(8, (i) => _videoItem('v$i'));
        await tester.pumpWidget(
          buildVideoHomeHarness(
            tester: tester,
            screenSize: const Size(900, 1400),
            layout: SourceVideoLayout.poster,
            contents: items,
            wrapInScaffoldWithOffline: true,
          ),
        );
        await tester.pump();
        expect(find.byType(AppDrawerContent), findsNothing);

        await tester.pumpWidget(
          buildVideoHomeHarness(
            tester: tester,
            screenSize: const Size(901, 1400),
            layout: SourceVideoLayout.poster,
            contents: items,
            wrapInScaffoldWithOffline: true,
          ),
        );
        await tester.pump();
        expect(find.byType(AppDrawerContent), findsOneWidget);

        // At 901dp, body after 300dp sidebar = 601dp -> poster = 3 columns.
        final rects = find
            .byType(MainGridCard)
            .evaluate()
            .map((e) => tester.getRect(find.byWidget(e.widget)))
            .toList();
        expect(rects[0].top, equals(rects[1].top));
        expect(rects[1].top, equals(rects[2].top));
        expect(rects[3].top, greaterThan(rects[0].top));
      },
    );

    testWidgets('1280dp sidebar fits 6 poster columns or 4 tube columns', (
      tester,
    ) async {
      final items = List.generate(10, (i) => _videoItem('v$i'));
      await tester.pumpWidget(
        buildVideoHomeHarness(
          tester: tester,
          screenSize: const Size(1280, 1400),
          layout: SourceVideoLayout.poster,
          contents: items,
          wrapInScaffoldWithOffline: true,
        ),
      );
      await tester.pump();

      final posterRects = find
          .byType(MainGridCard)
          .evaluate()
          .map((e) => tester.getRect(find.byWidget(e.widget)))
          .toList();
      // 6 columns on first row
      for (var i = 1; i < 6; i++) {
        expect(posterRects[i].top, equals(posterRects[0].top));
      }
      expect(posterRects[6].top, greaterThan(posterRects[0].top));
      final posterRatio = posterRects[0].width / posterRects[0].height;
      expect(posterRatio, closeTo(2 / 3, 0.02));

      await tester.pumpWidget(
        buildVideoHomeHarness(
          tester: tester,
          screenSize: const Size(1280, 1400),
          layout: SourceVideoLayout.tube,
          contents: items,
          wrapInScaffoldWithOffline: true,
        ),
      );
      await tester.pump();

      final tubeRects = find
          .byType(MainGridCard)
          .evaluate()
          .map((e) => tester.getRect(find.byWidget(e.widget)))
          .toList();
      // 4 columns on first row
      for (var i = 1; i < 4; i++) {
        expect(tubeRects[i].top, equals(tubeRects[0].top));
      }
      expect(tubeRects[4].top, greaterThan(tubeRects[0].top));
      final tubeRatio = tubeRects[0].width / tubeRects[0].height;
      // 0.85 cell: Expanded stage + 2-row footer (dangling-blur fix).
      expect(tubeRatio, closeTo(0.85, 0.02));
      final firstCard = find.byType(MainGridCard).first;
      final footerRect = tester.getRect(
        find.descendant(
          of: firstCard,
          matching: find.byKey(const Key('mainGridFooter')),
        ),
      );
      expect(footerRect.bottom, closeTo(tubeRects[0].bottom, 1));
    });
  });

  group('Spotlight, Quick Filters, Continue Watching & Drawer', () {
    testWidgets(
      'spotlight selects first non-blacklisted item and dedups grid',
      (tester) async {
        final items = [
          _videoItem('b1', title: 'Blacklisted Item'),
          _videoItem('s1', title: 'Spotlight Hero'),
          _videoItem('g1', title: 'Grid Item 1'),
        ];
        Content? watched;
        Content? tapped;

        await tester.pumpWidget(
          buildVideoHomeHarness(
            tester: tester,
            screenSize: const Size(800, 1200),
            layout: SourceVideoLayout.poster,
            contents: items,
            blacklistedIds: {'b1'},
            onWatchNowTap: (c) => watched = c,
            onContentTap: (c) => tapped = c,
          ),
        );
        await tester.pump();

        expect(find.text('Spotlight Hero'), findsOneWidget);
        // Spotlight item should not also appear as a MainGridCard.
        final gridTitles = tester
            .widgetList<MainGridCard>(find.byType(MainGridCard))
            .map((c) => c.content.id)
            .toList();
        expect(gridTitles, containsAll(['b1', 'g1']));
        expect(gridTitles, isNot(contains('s1')));
        // Unified L1 shelf at every width: ambient stage present,
        // zero BackdropFilter / sigma 20/24 anywhere on the surface.
        expect(find.byType(AmbientCoverStage), findsWidgets);
        expect(find.byType(BackdropFilter), findsNothing);
        for (final f in find.byType(ImageFiltered).evaluate()) {
          expect(
            (f.widget as ImageFiltered).imageFilter.toString(),
            isNot(contains('20.0')),
          );
          expect(
            (f.widget as ImageFiltered).imageFilter.toString(),
            isNot(contains('24.0')),
          );
        }

        await tester.tap(find.text('Watch Now'));
        await tester.pump();
        expect(watched?.id, 's1');

        await tester.tap(find.text('Details'));
        await tester.pump();
        expect(tapped?.id, 's1');
      },
    );

    testWidgets('quick filters omit For You and show only supported options', (
      tester,
    ) async {
      SortOption? selectedSort;
      await tester.pumpWidget(
        buildVideoHomeHarness(
          tester: tester,
          screenSize: const Size(400, 800),
          layout: SourceVideoLayout.poster,
          contents: [_videoItem('v1'), _videoItem('v2')],
          sortingConfig: _sortingWithPopular(),
          hasSearchFilterSupport: true,
          onSortChanged: (s) => selectedSort = s,
        ),
      );
      await tester.pump();

      expect(find.text('For You'), findsNothing);
      expect(find.text('Newest'), findsOneWidget);
      expect(find.text('Popular'), findsOneWidget);
      expect(find.text('Tags'), findsNothing);

      await tester.tap(find.text('Popular'));
      await tester.pump();
      expect(selectedSort, SortOption.popular);
    });

    testWidgets(
      'newest sort with no quick-filter extras shows no Newest text',
      (tester) async {
        await tester.pumpWidget(
          buildVideoHomeHarness(
            tester: tester,
            screenSize: const Size(400, 800),
            layout: SourceVideoLayout.poster,
            contents: [_videoItem('v1'), _videoItem('v2')],
            hasSearchFilterSupport: false,
          ),
        );
        await tester.pump();
        expect(find.text('Newest'), findsNothing);
        expect(find.byType(ChoiceChip), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('spotlight is one unified shelf for poster, tube, wide', (
      tester,
    ) async {
      for (final (layout, size) in <(SourceVideoLayout, Size)>[
        (SourceVideoLayout.poster, const Size(360, 800)),
        (SourceVideoLayout.tube, const Size(360, 800)),
        (SourceVideoLayout.poster, const Size(1024, 900)),
      ]) {
        await tester.pumpWidget(
          buildVideoHomeHarness(
            tester: tester,
            screenSize: size,
            layout: layout,
            contents: [
              _videoItem('s1', title: '🎬 Some Video'),
              _videoItem('g1'),
            ],
            hasSearchFilterSupport: false,
          ),
        );
        await tester.pump();
        expect(find.text('Some Video'), findsOneWidget);
        expect(find.widgetWithText(FilledButton, 'Watch Now'), findsOneWidget);
        expect(find.widgetWithText(TextButton, 'Details'), findsOneWidget);
        expect(find.byType(BackdropFilter), findsNothing);
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('spotlight holds at 320dp and 1.5x text scale', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(
        buildVideoHomeHarness(
          tester: tester,
          screenSize: const Size(320, 800),
          layout: SourceVideoLayout.poster,
          contents: [
            _videoItem('s1', title: 'Spotlight Hero'),
            _videoItem('g1'),
          ],
          hasSearchFilterSupport: false,
        ),
      );
      await tester.pump();
      expect(find.text('Spotlight Hero'), findsWidgets);
      expect(find.widgetWithText(FilledButton, 'Watch Now'), findsOneWidget);
      expect(find.widgetWithText(TextButton, 'Details'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('newest featured rail shows no Newest or Popular title', (
      tester,
    ) async {
      await tester.pumpWidget(
        buildVideoHomeHarness(
          tester: tester,
          screenSize: const Size(800, 1200),
          layout: SourceVideoLayout.poster,
          contents: [for (var i = 0; i < 16; i++) _videoItem('v$i')],
          hasSearchFilterSupport: false,
        ),
      );
      await tester.pump();
      // >=14 items force the featured rail; newest sort => title null.
      expect(find.text('Newest'), findsNothing);
      expect(find.text('Popular'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('all-blacklisted fallback still spotlights with blur', (
      tester,
    ) async {
      await tester.pumpWidget(
        buildVideoHomeHarness(
          tester: tester,
          screenSize: const Size(400, 800),
          layout: SourceVideoLayout.poster,
          contents: [_videoItem('b1', title: 'Only Item')],
          blacklistedIds: {'b1'},
          hasSearchFilterSupport: false,
        ),
      );
      await tester.pump();
      expect(find.widgetWithText(FilledButton, 'Watch Now'), findsOneWidget);
      final filtered = find.byType(ImageFiltered);
      expect(filtered, findsWidgets);
      for (final f in filtered.evaluate()) {
        expect(
          (f.widget as ImageFiltered).imageFilter.toString(),
          contains('10.0'),
        );
      }
      expect(find.byType(BackdropFilter), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'continue watching rail hides on empty/error and resumes on tap',
      (tester) async {
        WatchProgress? resumed;
        var seeAllCount = 0;
        final stateController = StreamController<WatchHistoryState>.broadcast();
        addTearDown(stateController.close);

        whenListen(
          watchHistoryCubit,
          stateController.stream,
          initialState: const WatchHistoryState(
            activeSourceId: 'lk21',
            inProgressSeriesOnly: true,
            items: [],
          ),
        );
        await tester.pumpWidget(
          buildVideoHomeHarness(
            tester: tester,
            screenSize: const Size(400, 900),
            layout: SourceVideoLayout.poster,
            contents: [_videoItem('v1'), _videoItem('v2')],
            onResumeTap: (p) => resumed = p,
            onSeeAllWatchingTap: () => seeAllCount++,
          ),
        );
        await tester.pump();
        expect(find.text('Continue Watching'), findsNothing);

        // Error state -> hidden, grid unaffected
        stateController.add(
          const WatchHistoryState(
            activeSourceId: 'lk21',
            inProgressSeriesOnly: true,
            errorMessage: 'db error',
          ),
        );
        await tester.pump();
        expect(find.text('Continue Watching'), findsNothing);
        expect(find.byType(MainGridCard), findsOneWidget);

        // Populated state -> visible with formatted time and progress bar
        final progress = WatchProgress(
          sourceId: 'lk21',
          contentId: 'ep-series',
          chapterId: 'ep-3',
          chapterTitle: 'Episode 3',
          title: 'Test Series',
          positionMs: 125000, // 02:05
          durationMs: 600000, // 10:00
          lastViewed: DateTime(2026, 12, 8),
        );
        stateController.add(
          WatchHistoryState(
            activeSourceId: 'lk21',
            inProgressSeriesOnly: true,
            items: [progress],
          ),
        );
        await tester.pump();

        expect(find.text('Continue Watching'), findsOneWidget);
        expect(find.text('Test Series'), findsOneWidget);
        expect(find.text('Episode 3 • 02:05'), findsOneWidget);
        expect(find.byType(LinearProgressIndicator), findsOneWidget);

        await tester.tap(find.text('Test Series'));
        await tester.pump();
        expect(resumed?.chapterId, 'ep-3');

        await tester.tap(find.text('View all'));
        await tester.pump();
        expect(seeAllCount, 1);
      },
    );

    testWidgets('video MainGridCard hides READ badge and supports blur', (
      tester,
    ) async {
      await tester.pumpWidget(
        buildVideoHomeHarness(
          tester: tester,
          screenSize: const Size(400, 800),
          layout: SourceVideoLayout.poster,
          contents: [_videoItem('v1'), _videoItem('v2')],
          blurThumbnails: true,
          blacklistedIds: {'v2'},
        ),
      );
      await tester.pump();

      expect(find.text('READ'), findsNothing);
      expect(find.text('BLACKLISTED'), findsOneWidget);
    });

    testWidgets(
      'AppDrawerContent shows video labels and active source subtitle',
      (tester) async {
        final videoSource = _FakeContentSource();
        when(() => videoSource.id).thenReturn('lk21');
        when(() => videoSource.displayName).thenReturn('LK21');
        when(() => videoSource.supportsAuthentication).thenReturn(false);
        when(() => videoSource.iconPath).thenReturn('');
        when(() => sourceCubit.state).thenReturn(
          SourceState(
            activeSource: videoSource,
            availableSources: [videoSource],
          ),
        );

        final router = GoRouter(
          routes: [
            GoRoute(
              path: '/',
              builder: (context, state) => MultiBlocProvider(
                providers: [
                  BlocProvider<SourceCubit>.value(value: sourceCubit),
                  BlocProvider<NetworkCubit>.value(value: networkCubit),
                  BlocProvider<StreakCubit>.value(value: streakCubit),
                ],
                child: const Scaffold(
                  body: SizedBox(
                    width: 300,
                    child: AppDrawerContent(isDrawer: false),
                  ),
                ),
              ),
            ),
          ],
        );

        await tester.pumpWidget(
          MaterialApp.router(
            routerConfig: router,
            localizationsDelegates: const [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            supportedLocales: const [Locale('en')],
          ),
        );
        await tester.pump();

        expect(find.text('Watch History'), findsOneWidget);
        expect(find.text('Watchlist'), findsOneWidget);
        expect(find.text('LK21'), findsNWidgets(2));
      },
    );
    group('Video rails & in-home filter', () {
      late _MockVideoHomeRailsCubit railsCubit;

      setUp(() {
        railsCubit = _MockVideoHomeRailsCubit();
        when(() => railsCubit.retryRail(any())).thenAnswer((_) async {});
      });

      VideoHomeRailsState railsStateWith({
        required List<VideoRailEntry> entries,
        bool isLoading = false,
      }) {
        return VideoHomeRailsState(
          sourceId: 'lk21',
          requestGeneration: 1,
          rails: {for (final entry in entries) entry.spec.id: entry},
          isLoading: isLoading,
        );
      }

      VideoRailSpec railSpec(String id, {bool paginated = true}) {
        return VideoRailSpec(
          id: id,
          title: 'Rail $id',
          patternKey: '/genre/$id/',
          paginated: paginated,
        );
      }

      testWidgets('loading rails render skeleton without See All', (
        tester,
      ) async {
        when(() => railsCubit.state).thenReturn(
          railsStateWith(
            entries: [VideoRailEntry(spec: railSpec('action'))],
            isLoading: true,
          ),
        );
        await tester.pumpWidget(
          buildVideoHomeHarness(
            tester: tester,
            screenSize: const Size(400, 1600),
            layout: SourceVideoLayout.poster,
            contents: [_videoItem('v1'), _videoItem('v2')],
            railsCubit: railsCubit,
          ),
        );
        await tester.pump();

        expect(find.text('Rail action'), findsNothing);
        expect(find.text('See All'), findsNothing);
        expect(find.byType(MainGridCard), findsWidgets);
      });

      testWidgets('See All appears only for paginated rails', (tester) async {
        var seenAllId = '';
        when(() => railsCubit.state).thenReturn(
          railsStateWith(
            entries: [
              VideoRailEntry(
                spec: railSpec('paged', paginated: true),
                status: VideoRailStatus.loaded,
                contents: [_videoItem('r1'), _videoItem('r2')],
              ),
              VideoRailEntry(
                spec: railSpec('preview', paginated: false),
                status: VideoRailStatus.loaded,
                contents: [_videoItem('r3')],
              ),
            ],
          ),
        );
        await tester.pumpWidget(
          buildVideoHomeHarness(
            tester: tester,
            screenSize: const Size(400, 1600),
            layout: SourceVideoLayout.poster,
            contents: [_videoItem('v1'), _videoItem('v2')],
            railsCubit: railsCubit,
            onSeeAllRail: (spec) => seenAllId = spec.id,
          ),
        );
        await tester.pump();

        expect(find.text('Rail paged'), findsOneWidget);
        expect(find.text('Rail preview'), findsOneWidget);
        expect(find.text('See All'), findsOneWidget);

        await tester.tap(find.text('See All'));
        await tester.pump();
        expect(seenAllId, 'paged');
      });

      testWidgets('failed rails omit cards and offer retry', (tester) async {
        when(() => railsCubit.state).thenReturn(
          railsStateWith(
            entries: [
              VideoRailEntry(
                spec: railSpec('broken'),
                status: VideoRailStatus.error,
                errorMessage: 'boom',
              ),
            ],
          ),
        );
        await tester.pumpWidget(
          buildVideoHomeHarness(
            tester: tester,
            screenSize: const Size(400, 1600),
            layout: SourceVideoLayout.poster,
            contents: [_videoItem('v1'), _videoItem('v2')],
            railsCubit: railsCubit,
          ),
        );
        await tester.pump();

        expect(find.text('Rail broken'), findsOneWidget);
        expect(find.text('See All'), findsNothing);

        await tester.tap(find.text('Retry'));
        await tester.pump();
        verify(() => railsCubit.retryRail('broken')).called(1);
      });

      testWidgets('filter button opens sheet and shows active count', (
        tester,
      ) async {
        var opened = 0;
        await tester.pumpWidget(
          buildVideoHomeHarness(
            tester: tester,
            screenSize: const Size(400, 900),
            layout: SourceVideoLayout.poster,
            contents: [_videoItem('v1'), _videoItem('v2')],
            showFilterButton: true,
            activeFilterCount: 2,
            onOpenFilterSheet: () => opened++,
          ),
        );
        await tester.pump();

        expect(find.text('Video Filters (2)'), findsOneWidget);
        await tester.ensureVisible(find.text('Video Filters (2)'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Video Filters (2)'));
        await tester.pump();
        expect(opened, 1);
      });
    });
  });
}
