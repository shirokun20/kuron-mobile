import 'package:bloc_test/bloc_test.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalCupertinoLocalizations, GlobalMaterialLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/core/config/config_models.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/search/dynamic_form_search_ui.dart';
import 'package:nhasixapp/presentation/search/state/search/search_bloc.dart';

class _MockSearchBloc extends MockBloc<SearchEvent, SearchState>
    implements SearchBloc {}

class _MockFormCubit extends MockCubit<DynamicFormSearchState>
    implements DynamicFormSearchCubit {}

final _config = SearchFormConfig(
  urlPattern: 'search',
  params: {
    'query': SearchFormFieldConfig(
      type: 'text',
      queryParam: 'q',
      placeholder: 'Search title',
    ),
  },
);

void main() {
  late _MockFormCubit cubit;
  late _MockSearchBloc searchBloc;

  setUp(() {
    cubit = _MockFormCubit();
    searchBloc = _MockSearchBloc();
    registerFallbackValue(const SearchInitializeEvent(sourceId: 'src'));
    when(() => searchBloc.state).thenReturn(const SearchInitial());
    whenListen(
      searchBloc,
      const Stream<SearchState>.empty(),
      initialState: const SearchInitial(),
    );
    whenListen(
      cubit,
      const Stream<DynamicFormSearchState>.empty(),
      initialState: const DynamicFormSearchState(),
    );
    when(
      () => cubit.initialize(
        sourceId: 'src',
        config: _config,
        canonicalContract: null,
      ),
    ).thenAnswer((_) async {});
    when(() => cubit.clearSearchFilter(sourceId: 'src'))
        .thenAnswer((_) async => true);
  });

  tearDown(() async {
    await cubit.close();
    await searchBloc.close();
  });

  Widget harness() {
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) => Scaffold(
            body: DynamicFormSearchUI(
              sourceId: 'src',
              logger: Logger(level: Level.off),
              cubit: cubit,
              config: _config,
            ),
          ),
        ),
      ],
    );
    return MultiBlocProvider(
      providers: [
        BlocProvider<SearchBloc>.value(value: searchBloc),
        BlocProvider<DynamicFormSearchCubit>.value(value: cubit),
      ],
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

  testWidgets('pristine disables Reset; dirty enables; reset re-disables', (
    tester,
  ) async {
    await tester.pumpWidget(harness());
    await tester.pump();

    final resetFinder = find.byKey(const Key('searchFormResetButton'));
    final searchFinder = find.byKey(const Key('searchFormSearchButton'));
    expect(resetFinder, findsOneWidget);
    expect(searchFinder, findsOneWidget);
    expect(tester.widget<TextButton>(resetFinder).onPressed, isNull);
    expect(tester.widget<FilledButton>(searchFinder).onPressed, isNotNull);
    // Single row: both buttons share a Row ancestor; no OutlinedButton reset.
    expect(
      find.ancestor(of: resetFinder, matching: find.byType(Row)),
      findsWidgets,
    );
    expect(find.byKey(const Key('searchQueryPreview')), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.enterText(find.byType(TextFormField).first, 'one piece');
    await tester.pump();
    expect(tester.widget<TextButton>(resetFinder).onPressed, isNotNull);
    final preview = find.byKey(const Key('searchQueryPreview'));
    expect(preview, findsOneWidget);
    expect(find.byIcon(Icons.preview_rounded), findsNothing);
    final previewLabel = tester.widget<Text>(find.text('Active filters'));
    expect(previewLabel.style?.fontSize, 12);

    await tester.tap(resetFinder);
    await tester.pump();
    expect(tester.widget<TextButton>(resetFinder).onPressed, isNull);
    expect(find.byKey(const Key('searchQueryPreview')), findsNothing);
  });
}
