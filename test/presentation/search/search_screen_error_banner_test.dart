import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/core/config/config_models.dart';
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/domain/entities/entities.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/blocs/content/content_bloc.dart';
import 'package:nhasixapp/presentation/cubits/source/source_cubit.dart';
import 'package:nhasixapp/presentation/cubits/source/source_state.dart';
import 'package:nhasixapp/presentation/downloads/state/download_bloc.dart';
import 'package:nhasixapp/presentation/search/search_screen.dart';
import 'package:nhasixapp/presentation/search/state/dynamic_form_search/dynamic_form_search_cubit.dart';
import 'package:nhasixapp/presentation/search/state/search/search_bloc.dart';

class _MockContentBloc extends MockBloc<ContentEvent, ContentState>
    implements ContentBloc {}

class _MockSourceCubit extends MockCubit<SourceState> implements SourceCubit {}

class _MockDownloadBloc extends MockBloc<DownloadEvent, DownloadBlocState>
    implements DownloadBloc {}

class _MockSearchBloc extends MockBloc<SearchEvent, SearchState>
    implements SearchBloc {}

class _MockDynamicFormSearchCubit extends MockCubit<DynamicFormSearchState>
    implements DynamicFormSearchCubit {}

class _MockRemoteConfigService extends Mock implements RemoteConfigService {}

void main() {
  late _MockContentBloc contentBloc;
  late _MockSourceCubit sourceCubit;
  late _MockDownloadBloc downloadBloc;

  setUpAll(() {
    registerFallbackValue(const ContentRetryEvent());
    registerFallbackValue(
      SearchFormConfig(urlPattern: 'search', params: const {}),
    );
  });

  setUp(() {
    contentBloc = _MockContentBloc();
    sourceCubit = _MockSourceCubit();
    downloadBloc = _MockDownloadBloc();
    when(() => sourceCubit.state).thenReturn(const SourceState());
    whenListen<SourceState>(
      sourceCubit,
      const Stream<SourceState>.empty(),
      initialState: const SourceState(),
    );
    when(() => downloadBloc.state).thenReturn(const DownloadInitial());
    whenListen<DownloadBlocState>(
      downloadBloc,
      const Stream<DownloadBlocState>.empty(),
      initialState: const DownloadInitial(),
    );
  });

  Widget wrap(Widget child) {
    return MultiBlocProvider(
      providers: [
        BlocProvider<SourceCubit>.value(value: sourceCubit),
        BlocProvider<DownloadBloc>.value(value: downloadBloc),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: child,
      ),
    );
  }

  testWidgets(
    'shows inline error banner and dispatches retry when searchFilter matches',
    (tester) async {
      final errorState = const ContentError(
        message: 'Timed out waiting for WebView',
        canRetry: true,
        errorType: ContentErrorType.network,
        searchFilter: SearchFilter(query: 'the honor student'),
      );
      when(() => contentBloc.state).thenReturn(errorState);
      whenListen<ContentState>(
        contentBloc,
        Stream<ContentState>.value(errorState),
        initialState: errorState,
      );

      await tester.pumpWidget(
        wrap(
          SearchScreen(query: 'the honor student', contentBloc: contentBloc),
        ),
      );
      await tester.pump();

      expect(find.byKey(const Key('searchErrorBanner')), findsOneWidget);
      expect(find.byKey(const Key('searchErrorRetryButton')), findsOneWidget);

      await tester.tap(find.byKey(const Key('searchErrorRetryButton')));
      await tester.pump();

      verify(() => contentBloc.add(const ContentRetryEvent())).called(1);
    },
  );

  testWidgets(
    'hides inline error banner when ContentError query does not match',
    (tester) async {
      final errorState = const ContentError(
        message: 'Timed out waiting for WebView',
        canRetry: true,
        errorType: ContentErrorType.network,
        searchFilter: SearchFilter(query: 'other query'),
      );
      when(() => contentBloc.state).thenReturn(errorState);
      whenListen<ContentState>(
        contentBloc,
        Stream<ContentState>.value(errorState),
        initialState: errorState,
      );

      await tester.pumpWidget(
        wrap(
          SearchScreen(query: 'the honor student', contentBloc: contentBloc),
        ),
      );
      await tester.pump();

      expect(find.byKey(const Key('searchErrorBanner')), findsNothing);
    },
  );

  testWidgets(
    'hides inline error banner when ContentError has null searchFilter',
    (tester) async {
      const errorState = ContentError(
        message: 'Home load failed',
        canRetry: true,
        errorType: ContentErrorType.network,
      );
      when(() => contentBloc.state).thenReturn(errorState);
      whenListen<ContentState>(
        contentBloc,
        Stream<ContentState>.value(errorState),
        initialState: errorState,
      );

      await tester.pumpWidget(wrap(SearchScreen(contentBloc: contentBloc)));
      await tester.pump();

      expect(find.byKey(const Key('searchErrorBanner')), findsNothing);
    },
  );

  testWidgets(
    'shows banner when failed searchFilter uses raw:keyword= format',
    (tester) async {
      const errorState = ContentError(
        message: 'Timed out waiting for WebView',
        canRetry: true,
        errorType: ContentErrorType.network,
        searchFilter: SearchFilter(query: 'raw:keyword=the+honor+student'),
      );
      when(() => contentBloc.state).thenReturn(errorState);
      whenListen<ContentState>(
        contentBloc,
        Stream<ContentState>.value(errorState),
        initialState: errorState,
      );

      await tester.pumpWidget(
        wrap(
          SearchScreen(query: 'the honor student', contentBloc: contentBloc),
        ),
      );
      await tester.pump();

      expect(find.byKey(const Key('searchErrorBanner')), findsOneWidget);
    },
  );

  testWidgets(
    'tapping retry on pushed SearchScreen pops false and avoids duplicate reload',
    (tester) async {
      const errorState = ContentError(
        message: 'Timed out waiting for WebView',
        canRetry: true,
        errorType: ContentErrorType.network,
        searchFilter: SearchFilter(query: 'raw:keyword=the+honor+student'),
      );
      when(() => contentBloc.state).thenReturn(errorState);
      whenListen<ContentState>(
        contentBloc,
        Stream<ContentState>.value(errorState),
        initialState: errorState,
      );

      Object? popResult = 'unset';
      await tester.pumpWidget(
        wrap(
          Builder(
            builder: (context) => ElevatedButton(
              key: const Key('openSearch'),
              onPressed: () async {
                popResult = await Navigator.of(context).push<Object?>(
                  MaterialPageRoute(
                    builder: (_) => SearchScreen(
                      query: 'the honor student',
                      contentBloc: contentBloc,
                    ),
                  ),
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('openSearch')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('searchErrorRetryButton')), findsOneWidget);

      await tester.tap(find.byKey(const Key('searchErrorRetryButton')));
      await tester.pumpAndSettle();

      verify(() => contentBloc.add(const ContentRetryEvent())).called(1);
      expect(popResult, isFalse);
    },
  );

  testWidgets(
    'clearing query in dynamic search form hides stale error banner and Retry',
    (tester) async {
      final searchBloc = _MockSearchBloc();
      final formCubit = _MockDynamicFormSearchCubit();
      final remoteConfig = _MockRemoteConfigService();
      when(() => searchBloc.state).thenReturn(const SearchInitial());
      whenListen<SearchState>(
        searchBloc,
        const Stream<SearchState>.empty(),
        initialState: const SearchInitial(),
      );
      when(() => formCubit.state).thenReturn(const DynamicFormSearchState());
      whenListen<DynamicFormSearchState>(
        formCubit,
        const Stream<DynamicFormSearchState>.empty(),
        initialState: const DynamicFormSearchState(),
      );
      when(
        () => formCubit.initialize(
          sourceId: any(named: 'sourceId'),
          config: any(named: 'config'),
          canonicalContract: any(named: 'canonicalContract'),
        ),
      ).thenAnswer((_) async {});
      when(() => remoteConfig.getCanonicalSearchForm(any())).thenReturn(null);
      when(() => remoteConfig.getSearchFormConfig(any())).thenReturn(
        SearchFormConfig(
          urlPattern: 'search',
          params: {
            'q': SearchFormFieldConfig(
              type: 'text',
              placeholder: 'Search title...',
              queryParam: 'q',
            ),
          },
        ),
      );
      const errorState = ContentError(
        message: 'Timed out waiting for WebView',
        canRetry: true,
        errorType: ContentErrorType.network,
        searchFilter: SearchFilter(query: 'raw:keyword=the+honor+student'),
      );
      when(() => contentBloc.state).thenReturn(errorState);
      whenListen<ContentState>(
        contentBloc,
        Stream<ContentState>.value(errorState),
        initialState: errorState,
      );

      await tester.pumpWidget(
        MultiBlocProvider(
          providers: [
            BlocProvider<SearchBloc>.value(value: searchBloc),
            BlocProvider<DynamicFormSearchCubit>.value(value: formCubit),
          ],
          child: wrap(
            SearchScreen(
              query: 'the honor student',
              remoteConfigService: remoteConfig,
              contentBloc: contentBloc,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byKey(const Key('searchErrorBanner')), findsOneWidget);
      expect(find.byKey(const Key('searchErrorRetryButton')), findsOneWidget);

      await tester.enterText(find.byType(TextField).first, '');
      await tester.pump();

      expect(find.byKey(const Key('searchErrorBanner')), findsNothing);
      expect(find.byKey(const Key('searchErrorRetryButton')), findsNothing);
    },
  );
}
