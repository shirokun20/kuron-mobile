import 'package:bloc_test/bloc_test.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalCupertinoLocalizations, GlobalMaterialLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:go_router/go_router.dart';
import 'package:kuron_core/kuron_core.dart' show Content;
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/domain/entities/video_rail_section.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/cubits/source_directory/source_directory_cubit.dart';
import 'package:nhasixapp/presentation/cubits/source_directory/source_directory_state.dart';
import 'package:nhasixapp/presentation/downloads/state/download_bloc.dart';
import 'package:nhasixapp/presentation/pages/source_directory/source_directory_screen.dart';
import 'package:nhasixapp/presentation/widgets/shimmer_loading_widgets.dart';

class MockSourceDirectoryCubit extends MockCubit<SourceDirectoryState>
    implements SourceDirectoryCubit {}

class MockDownloadBloc extends MockBloc<DownloadEvent, DownloadBlocState>
    implements DownloadBloc {}

Content _content(String id, String title) => Content(
  id: id,
  sourceId: 'anichin',
  title: title,
  coverUrl: '',
  tags: const [],
  artists: const [],
  characters: const [],
  parodies: const [],
  groups: const [],
  language: 'en',
  pageCount: 0,
  imageUrls: const [],
  uploadDate: DateTime(2026, 1, 1),
);

const _azIndex = DirectorySpec(
  sourceId: 'anichin',
  title: 'Anime List',
  patternKey: 'directory',
  mode: 'azIndex',
  layout: 'text',
);

const _letter = DirectorySpec(
  sourceId: 'anichin',
  title: 'A-Z List',
  patternKey: 'directory',
  letterPatternKey: 'letterSearch',
  mode: 'letter',
  layout: 'text',
  letters: ['A', 'S'],
);

const _paginated = DirectorySpec(
  sourceId: 'samehadaku',
  title: 'Anime Directory',
  patternKey: 'directory',
  mode: 'paginated',
  layout: 'card',
);

void main() {
  setUpAll(() {
    registerFallbackValue(const DirectorySpec(sourceId: '', patternKey: ''));
  });

  late MockSourceDirectoryCubit mockCubit;
  late MockDownloadBloc mockDownloadBloc;

  setUp(() {
    mockCubit = MockSourceDirectoryCubit();
    mockDownloadBloc = MockDownloadBloc();
    when(() => mockDownloadBloc.state).thenReturn(const DownloadInitial());
    when(() => mockCubit.load(any())).thenAnswer((_) async {});
    when(() => mockCubit.loadMore()).thenAnswer((_) async {});
    when(() => mockCubit.refresh()).thenAnswer((_) async {});
    when(() => mockCubit.selectLetter(any())).thenAnswer((_) async {});
    when(() => mockCubit.searchOnServer(any())).thenAnswer((_) async {});
    if (GetIt.instance.isRegistered<SourceDirectoryCubit>()) {
      GetIt.instance.unregister<SourceDirectoryCubit>();
    }
    GetIt.instance.registerFactory<SourceDirectoryCubit>(() => mockCubit);
  });

  tearDown(() {
    GetIt.instance.reset();
  });

  Future<void> pumpFrames(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> pumpScreen(
    WidgetTester tester,
    DirectorySpec spec,
    SourceDirectoryState state,
  ) async {
    when(() => mockCubit.state).thenReturn(state);
    whenListen<SourceDirectoryState>(
      mockCubit,
      Stream<SourceDirectoryState>.value(state),
      initialState: state,
    );

    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          // Mirrors the route-level ownership in `AppRouter.sourceDirectory`:
          // the provider (not the screen build) creates the cubit once.
          builder: (context, _) => BlocProvider<SourceDirectoryCubit>(
            create: (_) => mockCubit..load(spec),
            child: SourceDirectoryScreen(spec: spec),
          ),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [BlocProvider<DownloadBloc>.value(value: mockDownloadBloc)],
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

  group('SourceDirectoryScreen', () {
    testWidgets('shows shimmer while initial load is in flight', (
      tester,
    ) async {
      await pumpScreen(
        tester,
        _azIndex,
        const SourceDirectoryState(spec: _azIndex, isLoading: true),
      );
      expect(find.byType(BaseShimmer), findsWidgets);
      expect(find.byType(TextField), findsNothing);
    });

    testWidgets('azIndex lists titles with highlight tiles', (tester) async {
      final items = [
        _content('naruto', 'Naruto'),
        _content('solo-leveling', 'Solo Leveling'),
      ];
      await pumpScreen(
        tester,
        _azIndex,
        SourceDirectoryState(
          spec: _azIndex,
          items: items,
          filteredItems: items,
        ),
      );
      expect(find.text('Naruto'), findsOneWidget);
      expect(find.text('Solo Leveling'), findsOneWidget);
      expect(find.text('N'), findsWidgets);
      verify(() => mockCubit.load(_azIndex)).called(1);
    });

    testWidgets('typing filters through setSearchQuery', (tester) async {
      final items = [_content('naruto', 'Naruto')];
      await pumpScreen(
        tester,
        _azIndex,
        SourceDirectoryState(
          spec: _azIndex,
          items: items,
          filteredItems: items,
        ),
      );
      await tester.enterText(find.byType(TextField), 'naru');
      verify(() => mockCubit.setSearchQuery('naru')).called(1);
    });

    testWidgets('letter mode shows the letter strip', (tester) async {
      await pumpScreen(
        tester,
        _letter,
        const SourceDirectoryState(spec: _letter, selectedLetter: 'A'),
      );
      expect(find.text('A'), findsOneWidget);
      expect(find.text('S'), findsOneWidget);
    });

    testWidgets('tapping a letter chip switches via selectLetter', (
      tester,
    ) async {
      await pumpScreen(
        tester,
        _letter,
        const SourceDirectoryState(spec: _letter, selectedLetter: 'A'),
      );
      await tester.tap(find.text('S'));
      verify(() => mockCubit.selectLetter('S')).called(1);
    });

    testWidgets('in-flight load over rows shows a progress bar', (
      tester,
    ) async {
      final items = [_content('naruto', 'Naruto')];
      await pumpScreen(
        tester,
        _azIndex,
        SourceDirectoryState(
          spec: _azIndex,
          items: items,
          filteredItems: items,
          isLoading: true,
        ),
      );
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.text('Naruto'), findsOneWidget);
    });

    testWidgets('empty list shows the empty notice', (tester) async {
      await pumpScreen(
        tester,
        _azIndex,
        const SourceDirectoryState(spec: _azIndex),
      );
      expect(find.text('No entries found'), findsOneWidget);
    });

    testWidgets('paginated mode offers load more', (tester) async {
      final items = [_content('one-piece', 'One Piece')];
      await pumpScreen(
        tester,
        _paginated,
        SourceDirectoryState(
          spec: _paginated,
          items: items,
          filteredItems: items,
          hasNextPage: true,
        ),
      );
      expect(find.text('One Piece'), findsOneWidget);
      expect(find.text('Load more'), findsOneWidget);

      await tester.tap(find.text('Load more'));
      verify(() => mockCubit.loadMore()).called(1);
    });

    testWidgets('server search button appears when local filter is empty', (
      tester,
    ) async {
      await pumpScreen(
        tester,
        _paginated,
        const SourceDirectoryState(spec: _paginated, searchQuery: 'bleach'),
      );
      expect(find.text('Search on server'), findsOneWidget);

      await tester.tap(find.text('Search on server'));
      verify(() => mockCubit.searchOnServer('bleach')).called(1);
    });
  });
}
