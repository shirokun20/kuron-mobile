import 'package:bloc_test/bloc_test.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalCupertinoLocalizations, GlobalMaterialLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/core/constants/text_style_const.dart';
import 'package:nhasixapp/core/services/notification_service.dart';
import 'package:nhasixapp/domain/entities/entities.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/core/constants/colors_const.dart' show KuronColors;
import 'package:nhasixapp/presentation/cubits/theme/theme_cubit.dart';
import 'package:nhasixapp/presentation/downloads/downloads_screen.dart';
import 'package:nhasixapp/presentation/downloads/state/download_bloc.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MockDownloadBloc extends MockBloc<DownloadEvent, DownloadBlocState>
    implements DownloadBloc {}

class _MockNotificationService extends Mock implements NotificationService {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  late _MockDownloadBloc bloc;

  setUp(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('app_disguise'),
          (call) async => 'default',
        );
    await GetIt.instance.reset();
    final notif = _MockNotificationService();
    when(() => notif.hasPermission).thenReturn(true);
    GetIt.instance.registerSingleton<NotificationService>(notif);
    SharedPreferences.setMockInitialValues({
      // Custom storage root set: suppresses the location snackbar.
      'custom_storage_root': '/tmp/downloads',
    });
    bloc = _MockDownloadBloc();
    registerFallbackValue(const DownloadInitializeEvent());
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('app_disguise'), null);
    await bloc.close();
    await GetIt.instance.reset();
  });

  Future<void> pumpScreen(
    WidgetTester tester, {
    required String themeName,
    List<DownloadStatus> downloads = const [],
  }) async {
    // Dark: ThemeCubit's own initial factory (real dark palette).
    // Light: stock light ThemeData + KuronColors.light extension —
    // the ThemeCubit light pipeline calls GoogleFonts, whose font
    // load leaves a system-fonts relayout callback pending at fake-
    // async teardown (scheduler invariant failure, observed here).
    final themeData = themeName == 'dark'
        ? ThemeState.initial().themeData
        : ThemeData.light(useMaterial3: true)
              .copyWith(extensions: const [KuronColors.light]);
    final state = DownloadLoaded(
      downloads: downloads,
      settings: DownloadSettings.defaultSettings(),
    );
    when(() => bloc.state).thenReturn(state);
    whenListen(bloc, Stream.value(state), initialState: state);

    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      BlocProvider<DownloadBloc>.value(
        value: bloc,
        child: MaterialApp(
          theme: themeData,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: const [Locale('en')],
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
            child: const DownloadsScreen(),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  Future<void> disposeTree(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  // NOTE: the two tests above run first on purpose — they absorb the
  // one-time system-fonts relayout callback that the first real
  // DownloadsScreen pump schedules; a TabBar-props test placed first
  // would be torn down with that callback still pending.
  testWidgets('completed tab reachable by scroll at 360dp 1.5x', (
    tester,
  ) async {
    await pumpScreen(tester, themeName: 'dark');
    // All five labels exist in the tab bar; Completed is in the
    // scrollable range (drag the tab bar left until it is visible).
    final tabBarFinder = find.byType(TabBar);
    await tester.drag(tabBarFinder, const Offset(-300, 0));
    await tester.pumpAndSettle();
    final completed = find.text('Completed');
    expect(completed, findsWidgets);
    final rect = tester.getRect(completed.first);
    expect(rect.left, greaterThanOrEqualTo(0));
    expect(rect.right, lessThanOrEqualTo(360));
    expect(tester.takeException(), isNull);
    await disposeTree(tester);
  });

  testWidgets('tapping failed count in strip switches to Failed tab', (
    tester,
  ) async {
    DownloadStatus item(String id, DownloadState s) => DownloadStatus(
      contentId: id,
      state: s,
      title: 'Title-$id',
      sourceId: 'nhentai',
      totalPages: 10,
      downloadedPages: s == DownloadState.completed ? 10 : 0,
    );
    await pumpScreen(
      tester,
      themeName: 'dark',
      downloads: [
        item('done1', DownloadState.completed),
        item('fail1', DownloadState.failed),
        item('fail2', DownloadState.failed),
      ],
    );
    expect(find.text('Title-done1'), findsWidgets);
    await tester.tap(find.textContaining('2 downloads failed'));
    await tester.pumpAndSettle();
    final tabBar = tester.widget<TabBar>(find.byType(TabBar));
    expect(tabBar.controller?.index, 4);
    expect(find.text('Title-fail1'), findsWidgets);
    expect(find.text('Title-done1'), findsNothing);
    expect(tester.takeException(), isNull);
    await disposeTree(tester);
  });

  for (final themeName in ['dark', 'light']) {
    testWidgets('completed tab scrollable at 360dp 1.5x ($themeName)', (
      tester,
    ) async {
      await pumpScreen(tester, themeName: themeName);
      final tabBar = tester.widget<TabBar>(find.byType(TabBar));
      expect(tabBar.isScrollable, isTrue);
      expect(tabBar.tabAlignment, TabAlignment.start);
      expect(tabBar.indicatorWeight, 3);
      expect(tabBar.labelStyle?.fontSize, TextStyleConst.labelMedium.fontSize);
      expect(
        tabBar.unselectedLabelStyle?.fontSize,
        TextStyleConst.label.fontSize,
      );
      expect(tester.takeException(), isNull);
      for (final label in ['All', 'Active', 'Queued', 'Completed', 'Failed']) {
        expect(find.text(label), findsWidgets, reason: label);
      }
      await tester.pumpAndSettle();
      await disposeTree(tester);
    });
  }
}
