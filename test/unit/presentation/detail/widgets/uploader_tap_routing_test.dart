// Routed tap-through: real DetailScreen Uploader row -> production
// AppRouter.goToContentByTag -> production ContentByTag GoRoute
// pageBuilder (reused from AppRouter.router.configuration) -> real
// ContentByTagScreen dispatch, while the active source is B.
library;

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:kuron_core/kuron_core.dart' as core;
import 'package:logger/logger.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/core/di/service_locator.dart' show getIt;
import 'package:nhasixapp/core/routing/app_route.dart';
import 'package:nhasixapp/core/routing/app_router.dart';
import 'package:nhasixapp/core/services/tag_blacklist_service.dart';
import 'package:nhasixapp/domain/entities/entities.dart';
import 'package:nhasixapp/domain/repositories/content_repository.dart';
import 'package:nhasixapp/domain/repositories/user_data_repository.dart';
import 'package:nhasixapp/domain/usecases/content/content_usecases.dart';
import 'package:nhasixapp/domain/value_objects/source_video_layout.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/cubits/comments/comments_cubit.dart';
import 'package:nhasixapp/presentation/cubits/comments/comments_state.dart';
import 'package:nhasixapp/presentation/cubits/settings/settings_cubit.dart';
import 'package:nhasixapp/presentation/cubits/source/source_cubit.dart';
import 'package:nhasixapp/presentation/cubits/source/source_state.dart';
import 'package:nhasixapp/presentation/detail/detail_screen.dart';
import 'package:nhasixapp/presentation/detail/widgets/video_detail_view.dart';
import 'package:nhasixapp/presentation/detail/state/detail_cubit.dart';
import 'package:nhasixapp/presentation/downloads/state/download_bloc.dart';
import 'package:nhasixapp/presentation/cubits/network/network_cubit.dart';
import 'package:nhasixapp/presentation/cubits/recommendations/recommendation_cubit.dart';
import 'package:nhasixapp/presentation/cubits/recommendations/recommendation_refresh_bus.dart';

class _MockDetailCubit extends MockCubit<DetailState> implements DetailCubit {}

class _MockSourceCubit extends MockCubit<SourceState> implements SourceCubit {}

class _MockDownloadBloc extends MockBloc<DownloadEvent, DownloadBlocState>
    implements DownloadBloc {}

class _MockSettingsCubit extends MockCubit<SettingsState>
    implements SettingsCubit {}

class _MockCommentsCubit extends MockCubit<CommentsState>
    implements CommentsCubit {}

class _MockNetworkCubit extends MockCubit<NetworkState>
    implements NetworkCubit {}

class _MockRemoteConfigService extends Mock implements RemoteConfigService {}

class _MockSearchContentUseCase extends Mock implements SearchContentUseCase {}

class _MockGetContentListUseCase extends Mock
    implements GetContentListUseCase {}

class _MockGetContentByTagUseCase extends Mock
    implements GetContentByTagUseCase {}

class _MockGetPopularContentUseCase extends Mock
    implements GetPopularContentUseCase {}

class _MockUserDataRepository extends Mock implements UserDataRepository {}

class _MockTagBlacklistService extends Mock implements TagBlacklistService {}

class _MockContentSource extends Mock implements core.ContentSource {}

class _MockRecommendationCubit extends MockCubit<RecommendationState>
    implements RecommendationCubit {}

Map<String, dynamic> _uploaderConfig() => {
  'scraper': {
    'urlPatterns': {
      'home': {'url': '/'},
      'uploaderSearch': {
        'url': '/uploader/{tag}/',
        'list': {'container': 'div'},
      },
    },
  },
};

void main() {
  late _MockDetailCubit mockDetailCubit;
  late _MockSourceCubit mockSourceCubit;
  late _MockDownloadBloc mockDownloadBloc;
  late _MockSettingsCubit mockSettingsCubit;
  late _MockNetworkCubit mockNetworkCubit;
  late _MockRemoteConfigService mockRemoteConfig;
  late _MockSearchContentUseCase mockSearch;
  late _MockUserDataRepository mockUserDataRepository;
  late _MockTagBlacklistService mockBlacklist;
  late _MockContentSource sourceB;

  setUpAll(() {
    registerFallbackValue(const SearchFilter());
    registerFallbackValue(
      const core.Chapter(id: 'fb', title: 'fb', url: '/fb'),
    );
    registerFallbackValue(const <String>[]);
    registerFallbackValue(
      Content(
        id: 'fb',
        sourceId: 'fb',
        title: 'fb',
        coverUrl: '',
        tags: const [],
        artists: const [],
        characters: const [],
        parodies: const [],
        groups: const [],
        language: 'en',
        pageCount: 0,
        imageUrls: const [],
        uploadDate: DateTime(2026),
      ),
    );
    if (!getIt.isRegistered<Logger>()) {
      getIt.registerSingleton<Logger>(Logger(level: Level.off));
    }
  });

  tearDownAll(() async {
    await getIt.reset();
  });

  setUp(() {
    mockDetailCubit = _MockDetailCubit();
    mockSourceCubit = _MockSourceCubit();
    mockDownloadBloc = _MockDownloadBloc();
    mockSettingsCubit = _MockSettingsCubit();
    mockNetworkCubit = _MockNetworkCubit();
    mockRemoteConfig = _MockRemoteConfigService();
    mockSearch = _MockSearchContentUseCase();
    mockUserDataRepository = _MockUserDataRepository();
    mockBlacklist = _MockTagBlacklistService();
    sourceB = _MockContentSource();

    when(() => sourceB.id).thenReturn('B');
    when(() => sourceB.displayName).thenReturn('Source B');
    when(() => mockSourceCubit.state).thenReturn(
      SourceState(availableSources: [sourceB], activeSource: sourceB),
    );
    when(() => mockSettingsCubit.state).thenReturn(const SettingsInitial());
    when(() => mockSettingsCubit.getColumnsForOrientation(any())).thenReturn(3);
    when(() => mockDownloadBloc.state).thenReturn(const DownloadInitial());
    when(() => mockNetworkCubit.state).thenReturn(
      const NetworkConnected(connectionType: NetworkConnectionType.wifi),
    );
    when(() => mockUserDataRepository.getSortingPreference())
        .thenAnswer((_) async => SortOption.newest);
    final mockRecommendationCubit = _MockRecommendationCubit();
    when(() => mockRecommendationCubit.state)
        .thenReturn(const RecommendationInitial());
    when(
      () => mockRecommendationCubit.loadSimilarContent(
        any(),
        sourceId: any(named: 'sourceId'),
      ),
    ).thenAnswer((_) async {});
    getIt.registerSingleton<RecommendationCubit>(mockRecommendationCubit);
    getIt.registerSingleton<RecommendationRefreshBus>(
      RecommendationRefreshBus(),
    );
    when(
      () => mockBlacklist.syncOnlineEntries(
        any(),
        forceRefresh: any(named: 'forceRefresh'),
      ),
    ).thenAnswer((_) async {});
    when(() => mockSearch(any(), onCancel: any(named: 'onCancel'))).thenAnswer(
      (_) async => const ContentListResult(
        contents: [],
        currentPage: 1,
        totalPages: 1,
        totalCount: 0,
      ),
    );

    // Router gate registry: source-a + B registered, no WatchHubCubit
    // (fail-open accessible), mirroring production registration.
    final registry = core.ContentSourceRegistry();
    final sourceA = _MockContentSource();
    when(() => sourceA.id).thenReturn('source-a');
    when(() => sourceA.displayName).thenReturn('Source A');
    registry
      ..register(sourceA)
      ..register(sourceB);

    getIt
      ..registerSingleton<SearchContentUseCase>(mockSearch)
      ..registerSingleton<GetContentListUseCase>(_MockGetContentListUseCase())
      ..registerSingleton<GetContentByTagUseCase>(_MockGetContentByTagUseCase())
      ..registerSingleton<GetPopularContentUseCase>(
        _MockGetPopularContentUseCase(),
      )
      ..registerSingleton<RemoteConfigService>(mockRemoteConfig)
      ..registerSingleton<TagBlacklistService>(mockBlacklist)
      ..registerSingleton<UserDataRepository>(mockUserDataRepository)
      ..registerSingleton<core.ContentSourceRegistry>(registry);
  });

  tearDown(() async {
    await getIt.reset();
  });

  testWidgets(
    'uploader tap on source A dispatches typed slug filter while B active',
    (tester) async {
      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final content = Content(
        id: '123/some-dir',
        sourceId: 'source-a',
        title: 'Some Video',
        coverUrl: 'https://cdn.example.com/cover.jpg',
        tags: const [
          Tag(id: 7, name: '上传者', type: 'uploader', count: 3, slug: 'alice-up'),
        ],
        artists: const [],
        characters: const [],
        parodies: const [],
        groups: const [],
        language: 'en',
        pageCount: 1,
        imageUrls: const [],
        uploadDate: DateTime(2026, 1, 2),
      );
      final mockCommentsCubit = _MockCommentsCubit();
      when(() => mockCommentsCubit.state).thenReturn(CommentsInitial());
      when(() => mockCommentsCubit.supportsCommentSubmission(any()))
          .thenReturn(false);

      when(() => mockDetailCubit.state).thenReturn(
        DetailLoaded(
          content: content,
          isFavorited: false,
          lastUpdated: DateTime(2026, 1, 2),
          relatedContent: const [],
          videoState: const DetailVideoState(
            videoLayout: SourceVideoLayout.poster,
          ),
        ),
      );
      when(
        () => mockDetailCubit.loadContentDetail(
          any(),
          sourceId: any(named: 'sourceId'),
          requestedLanguages: any(named: 'requestedLanguages'),
          preloadedContent: any(named: 'preloadedContent'),
        ),
      ).thenAnswer((_) async {});
      when(
        () => mockDetailCubit.getImageDownloadHeaders(
          any(),
          imageUrl: any(named: 'imageUrl'),
        ),
      ).thenReturn(null);
      when(() => mockDetailCubit.isFeatureEnabled(any(), any()))
          .thenReturn(false);
      // Video branch (poster): the tap must travel through the real
      // Varian B creator pill, not the manga metadata row.
      when(() => mockDetailCubit.resolveVideoLayout(any()))
          .thenReturn(SourceVideoLayout.poster);
      when(() => mockDetailCubit.getRawConfig(any()))
          .thenReturn(_uploaderConfig());
      when(() => mockDetailCubit.resolveDisplayLanguage(any()))
          .thenReturn('English');
      when(() => mockDetailCubit.notificationService).thenReturn(null);
      when(() => mockDetailCubit.loadRelatedContent()).thenAnswer((_) async {});
      when(() => mockDetailCubit.refreshWatchProgress())
          .thenAnswer((_) async {});
      when(() => mockDetailCubit.createCommentsCubit())
          .thenReturn(mockCommentsCubit);

      final configArgs = <Object?>[];
      when(() => mockRemoteConfig.getRawConfig(any())).thenAnswer((inv) {
        configArgs.add(inv.positionalArguments.first);
        return _uploaderConfig();
      });

      // Reuse the PRODUCTION ContentByTag GoRoute pageBuilder.
      final productionRoute = AppRouter.router.configuration.routes
          .whereType<GoRoute>()
          .firstWhere((r) => r.path == AppRoute.contentByTag);
      final router = GoRouter(
        initialLocation: '/',
        routes: [
          GoRoute(
            path: '/',
            builder: (context, state) => DetailScreen(
              contentId: content.id,
              sourceId: 'source-a',
              preloadedContent: content,
              detailCubit: mockDetailCubit,
            ),
          ),
          GoRoute(
            path: productionRoute.path,
            name: productionRoute.name,
            pageBuilder: productionRoute.pageBuilder,
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(
        MaterialApp.router(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          routerConfig: router,
          builder: (context, child) => MultiBlocProvider(
            providers: [
              BlocProvider<SourceCubit>.value(value: mockSourceCubit),
              BlocProvider<SettingsCubit>.value(value: mockSettingsCubit),
              BlocProvider<NetworkCubit>.value(value: mockNetworkCubit),
              BlocProvider<DownloadBloc>.value(value: mockDownloadBloc),
            ],
            child: child!,
          ),
        ),
      );
      // DetailScreen keeps perpetual animations: bounded pumps, no settle.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // Real Varian B branch: video view + creator pill (not manga row).
      expect(find.byType(VideoDetailView), findsOneWidget);
      expect(find.text('上传者'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('video-creator-uploader-上传者')),
        findsOneWidget,
      );
      await tester.tap(find.text('上传者'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 100));

      // CBT screen (production builder) dispatched with router source A.
      expect(configArgs, contains('source-a'));
      expect(configArgs, isNot(contains('B')));
      final captured = verify(
        () => mockSearch(captureAny(), onCancel: any(named: 'onCancel')),
      ).captured;
      expect(captured, hasLength(1));
      final filter = captured.single as SearchFilter;
      expect(filter.explicitSourceId, 'source-a');
      expect(filter.artists, hasLength(1));
      expect(filter.artists.single.tagType, 'uploader');
      expect(filter.artists.single.value, 'alice-up');
    },
  );
}
