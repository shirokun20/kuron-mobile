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
import 'package:logger/logger.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/core/config/source_video_profile_resolver.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/cubits/network/network_cubit.dart';
import 'package:nhasixapp/presentation/cubits/source/source_cubit.dart';
import 'package:nhasixapp/presentation/cubits/source/source_state.dart';
import 'package:nhasixapp/presentation/cubits/streak/streak_cubit.dart';
import 'package:nhasixapp/presentation/downloads/state/download_bloc.dart';
import 'package:nhasixapp/presentation/widgets/app_drawer_content.dart';

class MockSourceCubit extends Mock implements SourceCubit {}

class MockNetworkCubit extends Mock implements NetworkCubit {}

class MockDownloadBloc extends MockBloc<DownloadEvent, DownloadBlocState>
    implements DownloadBloc {}

class MockStreakCubit extends Mock implements StreakCubit {}

Map<String, dynamic> _rawConfig({Map<String, dynamic>? directory}) {
  final ui = <String, dynamic>{
    'displayName': 'NHentai',
    'iconPath': 'icon.png',
  };
  if (directory != null) ui['directory'] = directory;
  return {
    'source': 'nhentai',
    'version': '1.0.0',
    'features': {'search': true},
    'ui': ui,
  };
}

Map<String, dynamic> _azDirectory() => {
  'enabled': true,
  'title': 'Hentai List',
  'icon': 'list_alt',
  'patternKey': 'directory',
  'mode': 'azIndex',
  'layout': 'text',
  'cacheTtlHours': 24,
};

void main() {
  late MockSourceCubit mockSourceCubit;
  late MockNetworkCubit mockNetworkCubit;
  late MockDownloadBloc mockDownloadBloc;
  late MockStreakCubit mockStreakCubit;
  late RemoteConfigService configService;
  late SourceVideoProfileResolver resolver;

  void mockConnectivityChannels(WidgetTester tester) {
    const methodChannel = MethodChannel(
      'dev.fluttercommunity.plus/connectivity',
    );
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

  setUp(() {
    mockSourceCubit = MockSourceCubit();
    mockNetworkCubit = MockNetworkCubit();
    mockDownloadBloc = MockDownloadBloc();
    mockStreakCubit = MockStreakCubit();
    configService = RemoteConfigService(
      dio: Dio(),
      logger: Logger(level: Level.off),
    );
    resolver = SourceVideoProfileResolver(remoteConfigService: configService);

    whenListen<SourceState>(
      mockSourceCubit,
      Stream<SourceState>.value(const SourceState()),
      initialState: const SourceState(),
    );
    whenListen<NetworkState>(
      mockNetworkCubit,
      Stream<NetworkState>.value(
        const NetworkConnected(connectionType: NetworkConnectionType.wifi),
      ),
      initialState: const NetworkConnected(
        connectionType: NetworkConnectionType.wifi,
      ),
    );
    whenListen<DownloadBlocState>(
      mockDownloadBloc,
      Stream<DownloadBlocState>.value(const DownloadInitial()),
      initialState: const DownloadInitial(),
    );
    whenListen<StreakState>(
      mockStreakCubit,
      Stream<StreakState>.value(
        StreakState(referenceDate: DateTime(2026, 1, 1)),
      ),
      initialState: StreakState(referenceDate: DateTime(2026, 1, 1)),
    );
    when(() => mockStreakCubit.loadStreak()).thenAnswer((_) async {});
    when(() => mockStreakCubit.close()).thenAnswer((_) async {});

    GetIt.I.registerSingleton<RemoteConfigService>(configService);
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

  Future<void> pumpDrawer(WidgetTester tester) async {
    mockConnectivityChannels(tester);

    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, _) => Scaffold(
            drawer: AppDrawerContent(
              isDrawer: true,
              videoProfileResolver: resolver,
            ),
            body: const SizedBox(),
          ),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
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
    tester.state<ScaffoldState>(find.byType(Scaffold)).openDrawer();
    await pumpFrames(tester);
  }

  group('AppDrawerContent directory entry', () {
    testWidgets('shows the directory entry when ui.directory is declared', (
      tester,
    ) async {
      configService.registerSourceConfig(
        'nhentai',
        _rawConfig(directory: _azDirectory()),
      );
      await pumpDrawer(tester);
      expect(find.text('Hentai List'), findsOneWidget);
    });

    testWidgets('hides the directory entry when ui.directory is absent', (
      tester,
    ) async {
      configService.registerSourceConfig('nhentai', _rawConfig());
      await pumpDrawer(tester);
      expect(find.text('Hentai List'), findsNothing);
    });
  });
}
