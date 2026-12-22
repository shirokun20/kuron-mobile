import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:kuron_core/kuron_core.dart' as core;
import 'package:logger/logger.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/core/di/service_locator.dart' show getIt;
import 'package:nhasixapp/core/services/tag_blacklist_service.dart';
import 'package:nhasixapp/domain/entities/entities.dart';
import 'package:nhasixapp/domain/repositories/content_repository.dart';
import 'package:nhasixapp/domain/repositories/user_data_repository.dart';
import 'package:nhasixapp/domain/usecases/content/content_usecases.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/cubits/network/network_cubit.dart';
import 'package:nhasixapp/presentation/cubits/settings/settings_cubit.dart';
import 'package:nhasixapp/presentation/cubits/source/source_cubit.dart';
import 'package:nhasixapp/presentation/cubits/source/source_state.dart';
import 'package:nhasixapp/presentation/downloads/state/download_bloc.dart';
import 'package:nhasixapp/presentation/pages/content_by_tag/content_by_tag_screen.dart';

class _MockSourceCubit extends MockCubit<SourceState> implements SourceCubit {}

class _MockSettingsCubit extends MockCubit<SettingsState>
    implements SettingsCubit {}

class _MockNetworkCubit extends MockCubit<NetworkState>
    implements NetworkCubit {}

class _MockDownloadBloc extends MockBloc<DownloadEvent, DownloadBlocState>
    implements DownloadBloc {}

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

// Name intentionally matches the data-layer typed exception: the bloc
// classifies strictly by exact type name / `code == '404'`.
class ContentNotFoundException implements Exception {
  const ContentNotFoundException();
  @override
  String toString() => 'Content not found: https://example.test/tag/x';
}

/// SekteDoujin v1.0.6 shape: REST list/search/detail/images only, no
/// tag/genre route, no navigation block, no contentByTag feature.
Map<String, dynamic> _sektedoujinLikeConfig() => {
  'api': {
    'endpoints': {
      'allGalleries': '/api/galleries?page={page}',
      'search': '/api/search?q={query}&page={page}',
      'detail': '/api/gallery/{id}',
      'images': '/api/images/{id}',
    },
  },
  'features': {'chapters': true, 'download': true},
};

Map<String, dynamic> _genreRoutedConfig() => {
  'scraper': {
    'urlPatterns': {
      'search': '/search?q={query}',
      'genreSearch': '/genre/{tag}/{page}/',
    },
  },
};

void main() {
  late _MockSourceCubit mockSourceCubit;
  late _MockSettingsCubit mockSettingsCubit;
  late _MockNetworkCubit mockNetworkCubit;
  late _MockDownloadBloc mockDownloadBloc;
  late _MockRemoteConfigService mockRemoteConfig;
  late _MockSearchContentUseCase mockSearch;
  late _MockUserDataRepository mockUserDataRepository;
  late _MockTagBlacklistService mockBlacklist;
  late _MockContentSource mockSource;

  setUpAll(() {
    registerFallbackValue(const SearchFilter());
    if (!getIt.isRegistered<Logger>()) {
      getIt.registerSingleton<Logger>(Logger(level: Level.off));
    }
  });

  tearDownAll(() {
    getIt.reset();
  });

  setUp(() {
    mockSourceCubit = _MockSourceCubit();
    mockSettingsCubit = _MockSettingsCubit();
    mockNetworkCubit = _MockNetworkCubit();
    mockDownloadBloc = _MockDownloadBloc();
    mockRemoteConfig = _MockRemoteConfigService();
    mockSearch = _MockSearchContentUseCase();
    mockUserDataRepository = _MockUserDataRepository();
    mockBlacklist = _MockTagBlacklistService();
    mockSource = _MockContentSource();

    when(() => mockSource.id).thenReturn('sektedoujin');
    when(() => mockSource.displayName).thenReturn('SekteDoujin');
    when(() => mockSourceCubit.state).thenReturn(
      SourceState(availableSources: [mockSource], activeSource: mockSource),
    );
    when(() => mockSettingsCubit.state).thenReturn(const SettingsInitial());
    when(() => mockDownloadBloc.state).thenReturn(const DownloadInitial());
    when(() => mockNetworkCubit.state).thenReturn(
      const NetworkConnected(connectionType: NetworkConnectionType.wifi),
    );
    when(() => mockUserDataRepository.getSortingPreference())
        .thenAnswer((_) async => SortOption.newest);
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

    getIt.registerSingleton<SearchContentUseCase>(mockSearch);
    getIt.registerSingleton<GetContentListUseCase>(
      _MockGetContentListUseCase(),
    );
    getIt.registerSingleton<GetContentByTagUseCase>(
      _MockGetContentByTagUseCase(),
    );
    getIt.registerSingleton<GetPopularContentUseCase>(
      _MockGetPopularContentUseCase(),
    );
    getIt.registerSingleton<RemoteConfigService>(mockRemoteConfig);
    getIt.registerSingleton<TagBlacklistService>(mockBlacklist);
    getIt.registerSingleton<UserDataRepository>(mockUserDataRepository);
  });

  tearDown(() {
    getIt
      ..unregister<SearchContentUseCase>()
      ..unregister<GetContentListUseCase>()
      ..unregister<GetContentByTagUseCase>()
      ..unregister<GetPopularContentUseCase>()
      ..unregister<RemoteConfigService>()
      ..unregister<TagBlacklistService>()
      ..unregister<UserDataRepository>();
  });

  Widget buildScreen(String tagQuery) {
    return MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: MultiBlocProvider(
        providers: [
          BlocProvider<SourceCubit>.value(value: mockSourceCubit),
          BlocProvider<SettingsCubit>.value(value: mockSettingsCubit),
          BlocProvider<NetworkCubit>.value(value: mockNetworkCubit),
          BlocProvider<DownloadBloc>.value(value: mockDownloadBloc),
        ],
        child: ContentByTagScreen(tagQuery: tagQuery),
      ),
    );
  }

  testWidgets(
    'routeless source shows unsupported state and never fires keyword search',
    (tester) async {
      when(() => mockRemoteConfig.getRawConfig(any()))
          .thenReturn(_sektedoujinLikeConfig());

      await tester.pumpWidget(buildScreen('Gangbang'));
      await tester.pumpAndSettle();

      expect(
        find.text('Tag browsing is not supported for this source'),
        findsOneWidget,
      );
      verifyNever(() => mockSearch(any(), onCancel: any(named: 'onCancel')));
    },
  );

  testWidgets('routeless source blocks unresolvable genre prefixes too', (
    tester,
  ) async {
    when(() => mockRemoteConfig.getRawConfig(any()))
        .thenReturn(_sektedoujinLikeConfig());

    await tester.pumpWidget(buildScreen('genre:ecchi'));
    await tester.pumpAndSettle();

    expect(
      find.text('Tag browsing is not supported for this source'),
      findsOneWidget,
    );
    verifyNever(() => mockSearch(any(), onCancel: any(named: 'onCancel')));
  });

  testWidgets('supported source keeps tag routing behavior unchanged', (
    tester,
  ) async {
    when(() => mockRemoteConfig.getRawConfig(any()))
        .thenReturn(_genreRoutedConfig());

    await tester.pumpWidget(buildScreen('genre:ecchi'));
    await tester.pumpAndSettle();

    expect(
      find.text('Tag browsing is not supported for this source'),
      findsNothing,
    );
    verify(() => mockSearch(any(), onCancel: any(named: 'onCancel'))).called(1);
  });

  testWidgets('unrelated 404-looking errors are NOT classified as not-found', (
    tester,
  ) async {
    when(() => mockRemoteConfig.getRawConfig(any()))
        .thenReturn(_genreRoutedConfig());
    when(() => mockSearch(any(), onCancel: any(named: 'onCancel')))
        .thenThrow(Exception('video 4040 not found in cache for item 404404'));

    await tester.pumpWidget(buildScreen('genre:ecchi'));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('contentByTagNotFound')), findsNothing);
  });

  testWidgets('404 surfaces explicit not-found state instead of empty list', (
    tester,
  ) async {
    when(() => mockRemoteConfig.getRawConfig(any()))
        .thenReturn(_genreRoutedConfig());
    when(() => mockSearch(any(), onCancel: any(named: 'onCancel')))
        .thenThrow(const ContentNotFoundException());

    await tester.pumpWidget(buildScreen('genre:ecchi'));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('contentByTagNotFound')), findsOneWidget);
  });

  testWidgets('explicit raw routing on a routeless source stays supported', (
    tester,
  ) async {
    when(() => mockRemoteConfig.getRawConfig(any()))
        .thenReturn(_sektedoujinLikeConfig());

    await tester.pumpWidget(buildScreen('raw:tag_id=12345'));
    await tester.pumpAndSettle();

    expect(
      find.text('Tag browsing is not supported for this source'),
      findsNothing,
    );
    verify(() => mockSearch(any(), onCancel: any(named: 'onCancel'))).called(1);
  });
}
