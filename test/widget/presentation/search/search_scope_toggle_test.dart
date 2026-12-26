import 'dart:ui' show SemanticsAction, Tristate;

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
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/cubits/network/network_cubit.dart';
import 'package:nhasixapp/presentation/cubits/source/source_cubit.dart';
import 'package:nhasixapp/presentation/cubits/source/source_state.dart';
import 'package:nhasixapp/presentation/downloads/state/download_bloc.dart';
import 'package:nhasixapp/presentation/search/search_screen.dart';
import 'package:nhasixapp/presentation/search/state/dynamic_form_search/dynamic_form_search_cubit.dart';
import 'package:nhasixapp/presentation/search/state/search/search_bloc.dart';

class _MockSourceCubit extends MockCubit<SourceState> implements SourceCubit {}

class _MockNetworkCubit extends MockCubit<NetworkState>
    implements NetworkCubit {}

class _MockDownloadBloc extends MockBloc<DownloadEvent, DownloadBlocState>
    implements DownloadBloc {}

class _MockSearchBloc extends MockBloc<SearchEvent, SearchState>
    implements SearchBloc {}

class _MockDynamicFormSearchCubit extends MockCubit<DynamicFormSearchState>
    implements DynamicFormSearchCubit {}

class _MockRemoteConfigService extends Mock implements RemoteConfigService {}

class _FakeContentSource extends Mock implements ContentSource {
  _FakeContentSource(this.id, this.displayName);

  @override
  final String id;

  @override
  final String displayName;
}

void main() {
  late _MockSourceCubit sourceCubit;
  late _MockNetworkCubit networkCubit;
  late _MockDownloadBloc downloadBloc;
  late _MockSearchBloc searchBloc;
  late _MockDynamicFormSearchCubit formCubit;
  late _MockRemoteConfigService remoteConfig;
  String? capturedGlobalLocation;

  final testFormConfig = SearchFormConfig(
    urlPattern: 'search',
    params: {
      'q': SearchFormFieldConfig(
        type: 'text',
        placeholder: 'Search title...',
        queryParam: 'q',
      ),
    },
  );

  void mockConnectivityChannels(WidgetTester tester) {
    const methodChannel = MethodChannel(
      'dev.fluttercommunity.plus/connectivity',
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      methodChannel,
      (call) async => call.method == 'check' ? <String>['none'] : null,
    );
    tester.binding.defaultBinaryMessenger.setMockStreamHandler(
      const EventChannel('dev.fluttercommunity.plus/connectivity_status'),
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
  }

  setUpAll(() {
    registerFallbackValue(const SearchInitializeEvent(sourceId: 'komikindo'));
    registerFallbackValue(
      SearchFormConfig(urlPattern: 'search', params: const {}),
    );
  });

  setUp(() async {
    await GetIt.I.reset();
    capturedGlobalLocation = null;
    sourceCubit = _MockSourceCubit();
    networkCubit = _MockNetworkCubit();
    downloadBloc = _MockDownloadBloc();
    searchBloc = _MockSearchBloc();
    formCubit = _MockDynamicFormSearchCubit();
    remoteConfig = _MockRemoteConfigService();

    final fakeSource = _FakeContentSource('komikindo', 'KomikIndo');
    when(() => sourceCubit.state).thenReturn(
      SourceState(activeSource: fakeSource, availableSources: [fakeSource]),
    );
    when(() => networkCubit.state).thenReturn(const NetworkInitial());
    when(() => downloadBloc.state).thenReturn(const DownloadInitial());
    when(() => searchBloc.state).thenReturn(const SearchInitial());
    when(() => formCubit.state).thenReturn(const DynamicFormSearchState());
    when(
      () => formCubit.initialize(
        sourceId: any(named: 'sourceId'),
        config: any(named: 'config'),
        canonicalContract: any(named: 'canonicalContract'),
      ),
    ).thenAnswer((_) async {});
    when(() => remoteConfig.getCanonicalSearchForm(any())).thenReturn(null);
    when(() => remoteConfig.getSearchFormConfig(any()))
        .thenReturn(testFormConfig);
  });

  tearDown(() async {
    await GetIt.I.reset();
  });

  Future<void> pumpSearch(
    WidgetTester tester, {
    String? initialQuery,
    double width = 360,
  }) async {
    tester.view.physicalSize = Size(width, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    mockConnectivityChannels(tester);

    final router = GoRouter(
      initialLocation: '/search',
      routes: [
        GoRoute(
          path: '/search',
          builder: (context, state) => SearchScreen(
            query: initialQuery,
            remoteConfigService: remoteConfig,
          ),
        ),
        GoRoute(
          path: '/search/global',
          builder: (context, state) {
            capturedGlobalLocation = state.uri.toString();
            return const Scaffold(body: Text('Global Stub'));
          },
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider<SourceCubit>.value(value: sourceCubit),
          BlocProvider<NetworkCubit>.value(value: networkCubit),
          BlocProvider<DownloadBloc>.value(value: downloadBloc),
          BlocProvider<SearchBloc>.value(value: searchBloc),
          BlocProvider<DynamicFormSearchCubit>.value(value: formCubit),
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
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  testWidgets('renders segmented toggle without floating chip', (tester) async {
    await pumpSearch(tester, width: 320);

    expect(find.byKey(const Key('searchAllSourcesChip')), findsNothing);
    expect(find.byKey(const Key('searchScopeToggle')), findsOneWidget);
    expect(find.text('KomikIndo'), findsOneWidget);
    expect(find.text('All Sources'), findsOneWidget);
    expect(find.byKey(const Key('searchHelperGlobalLink')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('preserves typed query when switching via segmented toggle', (
    tester,
  ) async {
    await pumpSearch(tester);

    await tester.enterText(find.byType(TextFormField).first, 'chizuru');
    await tester.pump();

    await tester.tap(find.byKey(const Key('searchScopeGlobalTab')));
    await tester.pumpAndSettle();

    expect(capturedGlobalLocation, '/search/global?from=local&q=chizuru');
  });

  testWidgets('preserves typed query when tapping helper link', (tester) async {
    await pumpSearch(tester);

    await tester.enterText(find.byType(TextFormField).first, 'mermaid');
    await tester.pump();

    await tester.tap(find.byKey(const Key('searchHelperGlobalLink')));
    await tester.pumpAndSettle();

    expect(capturedGlobalLocation, '/search/global?from=local&q=mermaid');
  });

  testWidgets('segmented toggle exposes selected and tap semantics', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    try {
      await pumpSearch(tester);
      final localNode = tester.getSemantics(find.text('KomikIndo'));
      expect(localNode.flagsCollection.isSelected, Tristate.isTrue);
      expect(
        localNode.getSemanticsData().hasAction(SemanticsAction.tap),
        isTrue,
      );
      final globalNode = tester.getSemantics(find.text('All Sources'));
      expect(globalNode.flagsCollection.isSelected, Tristate.isFalse);
      expect(
        globalNode.getSemanticsData().hasAction(SemanticsAction.tap),
        isTrue,
      );
    } finally {
      handle.dispose();
    }
  });
}
