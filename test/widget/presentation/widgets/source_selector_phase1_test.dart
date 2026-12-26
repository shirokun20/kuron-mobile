import 'package:bloc_test/bloc_test.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalCupertinoLocalizations, GlobalMaterialLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:go_router/go_router.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:logger/logger.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/core/config/config_models.dart';
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/core/config/source_video_profile_resolver.dart';
import 'package:nhasixapp/domain/value_objects/watch_role.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/cubits/combined_home/combined_home_cubit.dart';
import 'package:nhasixapp/presentation/cubits/combined_home/combined_home_state.dart';
import 'package:nhasixapp/presentation/cubits/network/network_cubit.dart';
import 'package:nhasixapp/presentation/cubits/source/source_cubit.dart';
import 'package:nhasixapp/presentation/cubits/streak/streak_cubit.dart';
import 'package:nhasixapp/presentation/cubits/watch_hub/watch_hub_cubit.dart';
import 'package:nhasixapp/presentation/cubits/watch_hub/watch_hub_state.dart';
import 'package:nhasixapp/presentation/downloads/state/download_bloc.dart';
import 'package:nhasixapp/presentation/widgets/app_drawer_content.dart';
import 'package:nhasixapp/presentation/widgets/common/source_selector.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MockRemoteConfigService extends Mock implements RemoteConfigService {}

class _MockContentSource extends Mock implements ContentSource {}

class _MockCombinedHomeCubit extends MockCubit<CombinedHomeState>
    implements CombinedHomeCubit {}

class _MockWatchHubCubit extends MockCubit<WatchHubState>
    implements WatchHubCubit {}

class _MockNetworkCubit extends Mock implements NetworkCubit {}

class _MockDownloadBloc extends MockBloc<DownloadEvent, DownloadBlocState>
    implements DownloadBloc {}

class _MockStreakCubit extends Mock implements StreakCubit {}

_MockContentSource _source(String id, String name) {
  final source = _MockContentSource();
  when(() => source.id).thenReturn(id);
  when(() => source.displayName).thenReturn(name);
  when(() => source.iconPath).thenReturn('');
  when(() => source.supportsAuthentication).thenReturn(false);
  return source;
}

void _mockConnectivityChannels(WidgetTester tester) {
  const methodChannel = MethodChannel('dev.fluttercommunity.plus/connectivity');
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    methodChannel,
    (call) async {
      if (call.method == 'check') return <String>['wifi'];
      return null;
    },
  );
  tester.binding.defaultBinaryMessenger.setMockStreamHandler(
    const EventChannel('dev.fluttercommunity.plus/connectivity_status'),
    MockStreamHandler.inline(onListen: (args, sink) {}),
  );
}

void main() {
  tearDown(() async {
    await GetIt.instance.reset();
  });

  group('SourceSelector Phase 1 redesign & Semua sync', () {
    late _MockRemoteConfigService remoteConfig;
    late ContentSourceRegistry registry;

    setUp(() {
      remoteConfig = _MockRemoteConfigService();
      when(() => remoteConfig.manifest).thenReturn(null);
      registry = ContentSourceRegistry()
        ..register(_source('mitaku', 'Mitaku'))
        ..register(_source('hanime1', 'Hanime1'))
        ..register(_source('komikcast', 'Komikcast'))
        ..register(_source('manhwanex', 'Manhwanex'));

      when(() => remoteConfig.getConfig('mitaku')).thenReturn(
        SourceConfig(
          source: 'mitaku',
          version: '1.0.0',
          ui: UiConfig(
            displayName: 'Mitaku',
            iconPath: '',
            exposure: WatchExposure.mixedAdult,
          ),
        ),
      );
      when(() => remoteConfig.getRawConfig('mitaku')).thenReturn({
        'source': 'mitaku',
        'meta': {
          'contentMode': 'hybrid',
          'exposure': 'mixedAdult',
          'languages': ['en', 'id', 'ja'],
        },
        'network': {'requiresBypass': true},
      });

      when(() => remoteConfig.getConfig('hanime1')).thenReturn(
        SourceConfig(
          source: 'hanime1',
          version: '2.0.0',
          ui: UiConfig(
            displayName: 'Hanime1',
            iconPath: '',
            watchRole: WatchRole.anime,
            exposure: WatchExposure.adult,
          ),
        ),
      );
      when(() => remoteConfig.getRawConfig('hanime1')).thenReturn({
        'source': 'hanime1',
        'meta': {
          'contentMode': 'stream',
          'exposure': 'adult',
          'languages': ['en'],
        },
      });

      when(() => remoteConfig.getConfig('komikcast')).thenReturn(
        SourceConfig(
          source: 'komikcast',
          version: '1.2.0',
          ui: UiConfig(
            displayName: 'Komikcast',
            iconPath: '',
            exposure: WatchExposure.sfw,
          ),
        ),
      );
      when(() => remoteConfig.getRawConfig('komikcast')).thenReturn({
        'source': 'komikcast',
        'meta': {
          'contentMode': 'read',
          'exposure': 'sfw',
          'languages': ['id'],
        },
      });

      when(() => remoteConfig.getConfig('manhwanex')).thenReturn(
        SourceConfig(
          source: 'manhwanex',
          version: '1.0.5',
          enabled: false,
          ui: UiConfig(
            displayName: 'Manhwanex',
            iconPath: '',
            exposure: WatchExposure.sfw,
          ),
        ),
      );
      when(() => remoteConfig.getRawConfig('manhwanex')).thenReturn({
        'source': 'manhwanex',
        'enabled': false,
        'meta': {
          'contentMode': 'read',
          'exposure': 'sfw',
          'languages': ['en'],
        },
      });
    });

    Future<void> pumpSelector(
      WidgetTester tester, {
      required CombinedHomeCubit combinedCubit,
      WatchHubCubit? watchHubCubit,
      Size size = const Size(320, 800),
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      SharedPreferences.setMockInitialValues(<String, Object>{
        'selected_source_id': 'mitaku',
      });
      final prefs = await SharedPreferences.getInstance();
      final sourceCubit = SourceCubit(
        registry: registry,
        prefs: prefs,
        logger: Logger(level: Level.off),
      );
      addTearDown(sourceCubit.close);

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: const [Locale('en')],
          home: Scaffold(
            body: MultiBlocProvider(
              providers: [
                BlocProvider.value(value: sourceCubit),
                BlocProvider<CombinedHomeCubit>.value(value: combinedCubit),
              ],
              child: SourceSelector(
                remoteConfigService: remoteConfig,
                watchHubCubit: watchHubCubit,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets(
      'syncs preview card and clears checkmark on underlying source when Semua is active, with no 320dp overflow',
      (tester) async {
        final combinedCubit = _MockCombinedHomeCubit();
        whenListen(
          combinedCubit,
          Stream<CombinedHomeState>.value(
            const CombinedHomeState(isCombinedSelected: true),
          ),
          initialState: const CombinedHomeState(isCombinedSelected: true),
        );
        addTearDown(combinedCubit.close);

        await pumpSelector(tester, combinedCubit: combinedCubit);

        // Trigger shows Semua with hub icon.
        expect(find.text('Semua'), findsOneWidget);
        expect(find.byIcon(Icons.hub_outlined), findsOneWidget);

        // Open sheet at narrow 320dp width.
        await tester.tap(find.byType(SourceSelector));
        await tester.pumpAndSettle();

        // Grouping headers with counts are visible in All mode (plus matching
        // category pills on each row).
        expect(find.text('STREAM'), findsNWidgets(2));
        expect(find.text('HYBRID'), findsNWidgets(2));
        expect(find.text('(1)'), findsNWidgets(2));
        expect(find.text('CF'), findsOneWidget);
        expect(find.text('+1'), findsOneWidget);
        expect(find.text('Tap to switch'), findsNothing);
        // Selected Semua row displays the Active label.
        expect(find.text('Active'), findsOneWidget);
        // Only preview card + Semua row show check_circle_rounded (not Mitaku row).
        expect(find.byIcon(Icons.check_circle_rounded), findsNWidgets(2));
        expect(tester.takeException(), isNull);

        // Scroll down to verify MANGA group & Disabled badge below the fold at 320dp.
        await tester.scrollUntilVisible(
          find.text('MANGA'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(find.text('MANGA'), findsOneWidget);
        expect(find.text('(2)'), findsOneWidget);
        expect(find.text('READ'), findsWidgets);
        expect(find.text('Disabled'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'tight 320x568 viewport with 300dp keyboard does not overflow',
      (tester) async {
        final combinedCubit = _MockCombinedHomeCubit();
        whenListen(
          combinedCubit,
          Stream<CombinedHomeState>.value(
            const CombinedHomeState(isCombinedSelected: true),
          ),
          initialState: const CombinedHomeState(isCombinedSelected: true),
        );
        addTearDown(combinedCubit.close);

        tester.view.viewInsets = const FakeViewPadding(bottom: 300);
        addTearDown(tester.view.resetViewInsets);

        await pumpSelector(
          tester,
          combinedCubit: combinedCubit,
          size: const Size(320, 568),
        );

        await tester.tap(find.byType(SourceSelector));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'pinned Semua and pills stay AA-legible without overflow at 320dp 200% text in light Note theme',
      (tester) async {
        final combinedCubit = _MockCombinedHomeCubit();
        whenListen(
          combinedCubit,
          Stream<CombinedHomeState>.value(
            const CombinedHomeState(isCombinedSelected: true),
          ),
          initialState: const CombinedHomeState(isCombinedSelected: true),
        );
        addTearDown(combinedCubit.close);

        tester.view.physicalSize = const Size(320, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        SharedPreferences.setMockInitialValues(<String, Object>{
          'selected_source_id': 'mitaku',
        });
        final prefs = await SharedPreferences.getInstance();
        final sourceCubit = SourceCubit(
          registry: registry,
          prefs: prefs,
          logger: Logger(level: Level.off),
        );
        addTearDown(sourceCubit.close);

        // Light Note monochrome theme colors (surface #F5F5F5, card #EEEEEE,
        // textSub #757575).
        const noteScheme = ColorScheme.light(
          primary: Color(0xFF000000),
          onPrimary: Color(0xFFFFFFFF),
          surface: Color(0xFFF5F5F5),
          onSurface: Color(0xFF000000),
          surfaceContainer: Color(0xFFEEEEEE),
          surfaceContainerHighest: Color(0xFFE0E0E0),
          onSurfaceVariant: Color(0xFF757575),
          outline: Color(0xFFBDBDBD),
        );

        double contrast(Color a, Color b) {
          final l1 = a.computeLuminance();
          final l2 = b.computeLuminance();
          return ((l1 > l2 ? l1 : l2) + 0.05) / ((l1 > l2 ? l2 : l1) + 0.05);
        }

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.from(colorScheme: noteScheme),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(2.0)),
              child: child!,
            ),
            localizationsDelegates: const [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            supportedLocales: const [Locale('en')],
            home: Scaffold(
              body: MultiBlocProvider(
                providers: [
                  BlocProvider.value(value: sourceCubit),
                  BlocProvider<CombinedHomeCubit>.value(value: combinedCubit),
                ],
                child: SourceSelector(remoteConfigService: remoteConfig),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byType(SourceSelector));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        final sheetElement = tester.element(find.text('Manga'));
        expect(MediaQuery.textScalerOf(sheetElement).scale(1.0), 2.0);
        final unselectedChip = tester.widget<Text>(find.text('Manga'));
        expect(
          contrast(unselectedChip.style!.color!, noteScheme.surface),
          greaterThanOrEqualTo(4.5),
        );
        await tester.drag(find.byType(CustomScrollView), const Offset(0, -350));
        await tester.pumpAndSettle();
        final langPill = tester.widget<Text>(find.text('EN').first);
        expect(
          contrast(langPill.style!.color!, noteScheme.surfaceContainerHighest),
          greaterThanOrEqualTo(4.5),
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'mode/safety chips filter flat list and hide Mixed/18+ when NSFW is locked',
      (tester) async {
        final combinedCubit = _MockCombinedHomeCubit();
        whenListen(
          combinedCubit,
          Stream<CombinedHomeState>.value(
            const CombinedHomeState(isCombinedSelected: false),
          ),
          initialState: const CombinedHomeState(isCombinedSelected: false),
        );
        addTearDown(combinedCubit.close);

        final watchHub = _MockWatchHubCubit();
        const lockedState = WatchHubState(showNsfwContent: false);
        whenListen(
          watchHub,
          Stream<WatchHubState>.value(lockedState),
          initialState: lockedState,
        );
        when(() => watchHub.canAccessSource(any())).thenAnswer((invocation) {
          final id = invocation.positionalArguments.first as String;
          return id == 'komikcast' || id == 'manhwanex';
        });
        when(() => watchHub.matchesActiveRole(any())).thenReturn(true);
        addTearDown(watchHub.close);

        await pumpSelector(
          tester,
          combinedCubit: combinedCubit,
          watchHubCubit: watchHub,
          size: const Size(520, 900),
        );

        await tester.tap(find.byType(SourceSelector));
        await tester.pumpAndSettle();

        // Adult chips hidden when locked.
        expect(find.text('SFW'), findsWidgets);
        expect(find.text('Mixed'), findsNothing);
        expect(find.text('18+'), findsNothing);

        // Tapping mode chip flattens groups.
        await tester.tap(find.text('Stream'));
        await tester.pumpAndSettle();
        expect(find.text('MANGA'), findsNothing);
        expect(find.text('Komikcast'), findsNothing);
        expect(find.text('No source matches your search'), findsOneWidget);

        // Tapping Manga chip shows read sources in a flat list.
        await tester.tap(find.text('Manga'));
        await tester.pumpAndSettle();
        expect(find.text('MANGA'), findsNothing);
        expect(find.text('Komikcast'), findsOneWidget);
        expect(find.text('Manhwanex'), findsOneWidget);

        // Reset to All and toggle SFW safety chip.
        await tester.tap(find.text('All'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('SFW').first);
        await tester.pumpAndSettle();
        expect(find.text('MANGA'), findsNothing);
        expect(find.text('Komikcast'), findsOneWidget);

        // Untoggle SFW so search test starts unfiltered.
        await tester.tap(find.text('SFW').first);
        await tester.pumpAndSettle();

        // Searching flattens groups.
        await tester.enterText(find.byType(TextField), 'komik');
        await tester.pumpAndSettle();
        expect(find.text('MANGA'), findsNothing);
        expect(find.text('Komikcast'), findsOneWidget);
        expect(find.text('Manhwanex'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('AppDrawerContent header Semua sync', () {
    Future<void> pumpDrawerHeader(
      WidgetTester tester, {
      CombinedHomeCubit? combinedCubit,
    }) async {
      _mockConnectivityChannels(tester);
      final sourceCubit = SourceCubit(
        registry: ContentSourceRegistry()
          ..register(_source('mitaku', 'Mitaku')),
        prefs: await SharedPreferences.getInstance(),
        logger: Logger(level: Level.off),
      );
      addTearDown(sourceCubit.close);

      final networkCubit = _MockNetworkCubit();
      whenListen<NetworkState>(
        networkCubit,
        Stream<NetworkState>.value(
          const NetworkConnected(connectionType: NetworkConnectionType.wifi),
        ),
        initialState: const NetworkConnected(
          connectionType: NetworkConnectionType.wifi,
        ),
      );
      final downloadBloc = _MockDownloadBloc();
      whenListen<DownloadBlocState>(
        downloadBloc,
        Stream<DownloadBlocState>.value(const DownloadInitial()),
        initialState: const DownloadInitial(),
      );
      final streakCubit = _MockStreakCubit();
      whenListen<StreakState>(
        streakCubit,
        Stream<StreakState>.value(
          StreakState(referenceDate: DateTime(2026, 1, 1)),
        ),
        initialState: StreakState(referenceDate: DateTime(2026, 1, 1)),
      );
      when(() => streakCubit.loadStreak()).thenAnswer((_) async {});
      when(() => streakCubit.close()).thenAnswer((_) async {});
      GetIt.instance.registerFactory<StreakCubit>(() => streakCubit);

      final remoteConfig = RemoteConfigService(
        dio: Dio(),
        logger: Logger(level: Level.off),
      );
      GetIt.instance.registerSingleton<RemoteConfigService>(remoteConfig);
      final resolver = SourceVideoProfileResolver(
        remoteConfigService: remoteConfig,
      );

      final providers = <BlocProvider<dynamic>>[
        BlocProvider<SourceCubit>.value(value: sourceCubit),
        BlocProvider<NetworkCubit>.value(value: networkCubit),
        BlocProvider<DownloadBloc>.value(value: downloadBloc),
        BlocProvider<StreakCubit>.value(value: streakCubit),
      ];
      if (combinedCubit != null) {
        providers.add(
          BlocProvider<CombinedHomeCubit>.value(value: combinedCubit),
        );
      }

      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (context, state) => Scaffold(
              body: AppDrawerContent(
                isDrawer: false,
                videoProfileResolver: resolver,
              ),
            ),
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(
        MultiBlocProvider(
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
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }

    setUp(() {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'selected_source_id': 'mitaku',
      });
    });

    testWidgets('shows Semua when isCombinedSelected is true', (tester) async {
      final combinedCubit = _MockCombinedHomeCubit();
      whenListen(
        combinedCubit,
        Stream<CombinedHomeState>.value(
          const CombinedHomeState(isCombinedSelected: true),
        ),
        initialState: const CombinedHomeState(isCombinedSelected: true),
      );
      addTearDown(combinedCubit.close);

      await pumpDrawerHeader(tester, combinedCubit: combinedCubit);

      final headerBadge = find.byKey(const Key('drawerHeaderSourceBadge'));
      expect(headerBadge, findsOneWidget);
      expect(
        find.descendant(of: headerBadge, matching: find.text('Semua')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: headerBadge,
          matching: find.byIcon(Icons.hub_outlined),
        ),
        findsOneWidget,
      );
    });

    testWidgets('shows active source when CombinedHomeCubit is absent', (
      tester,
    ) async {
      await pumpDrawerHeader(tester, combinedCubit: null);

      final headerBadge = find.byKey(const Key('drawerHeaderSourceBadge'));
      expect(headerBadge, findsOneWidget);
      expect(
        find.descendant(of: headerBadge, matching: find.text('Mitaku')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: headerBadge, matching: find.text('Semua')),
        findsNothing,
      );
    });
  });
}
