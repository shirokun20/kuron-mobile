import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalCupertinoLocalizations, GlobalMaterialLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:logger/logger.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nhasixapp/core/services/preferences_service.dart';
import 'package:nhasixapp/domain/entities/entities.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/cubits/settings/settings_cubit.dart';
import 'package:nhasixapp/presentation/cubits/theme/theme_cubit.dart';
import 'package:nhasixapp/presentation/widgets/download_item_widget.dart';
import 'package:nhasixapp/presentation/widgets/progressive_image_widget.dart';
import 'package:shared_preferences/shared_preferences.dart';

DownloadStatus _dl(
  DownloadState state, {
  String? coverUrl = 'https://example.invalid/cover.jpg',
  int downloaded = 10,
  int total = 20,
  int fileSize = 1048576,
  double speed = 0,
  String? error,
}) {
  return DownloadStatus(
    contentId: 'content-1',
    state: state,
    title: 'Some Title',
    sourceId: 'nhentai',
    coverUrl: coverUrl,
    downloadedPages: downloaded,
    totalPages: total,
    fileSize: fileSize,
    speed: speed,
    error: error,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('app_disguise'),
          (call) async => 'default',
        );
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('app_disguise'), null);
  });

  // Real ThemeCubit colorScheme with stock textTheme swapped in
  // (kuron_motion_policy_themes_test precedent): keeps the app
  // palette without leaving a GoogleFonts system-fonts callback.
  Future<ThemeData> appTheme(String name) async {
    final logger = Logger(level: Level.off);
    SharedPreferences.setMockInitialValues({'theme': name});
    final prefs = await SharedPreferences.getInstance();
    final settings = SettingsCubit(
      preferencesService: PreferencesService(prefs, logger: logger),
      logger: logger,
    );
    await settings.stream.firstWhere((s) => s is SettingsLoaded);
    final themeCubit = ThemeCubit(settingsCubit: settings, logger: logger);
    addTearDown(settings.close);
    addTearDown(themeCubit.close);
    final data = themeCubit.state.themeData;
    return data.copyWith(
      textTheme: ThemeData(brightness: data.brightness).textTheme,
    );
  }

  Future<List<String>> pumpItem(
    WidgetTester tester,
    DownloadStatus dl, {
    ThemeData? theme,
    bool isVideoItem = false,
    double textScale = 1.5,
  }) async {
    final actions = <String>[];
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        theme: theme ?? ThemeData.dark(useMaterial3: true),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: const [Locale('en')],
        home: MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
          child: Scaffold(
            body: DownloadItemWidget(
              download: dl,
              onAction: actions.add,
              isVideoItem: isVideoItem,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    return actions;
  }

  testWidgets('downloading: cover thumb, bar+percent, pause 48dp, speed', (
    tester,
  ) async {
    final actions = await pumpItem(
      tester,
      _dl(DownloadState.downloading, speed: 2048),
    );
    final img = tester.widget<ProgressiveImageWidget>(
      find.byType(ProgressiveImageWidget),
    );
    // Cover-fit fills the thumb box (no floating contain stamp);
    // portrait downloads get the 64x84 box.
    expect(img.fit, BoxFit.cover);
    expect(img.width, 64);
    expect(img.height, 84);
    expect(img.networkUrl, 'https://example.invalid/cover.jpg');
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.text('50%'), findsOneWidget);
    expect(find.byIcon(Icons.pause), findsOneWidget);
    expect(find.textContaining('·'), findsWidgets);
    expect(find.byType(ImageFiltered), findsNothing);
    expect(find.byType(BackdropFilter), findsNothing);
    await tester.tap(find.byIcon(Icons.pause));
    await tester.pump();
    expect(actions, ['pause']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('paused: play button, bar shown, tap fires start', (
    tester,
  ) async {
    final actions = await pumpItem(tester, _dl(DownloadState.paused));
    expect(find.byIcon(Icons.play_arrow), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    await tester.tap(find.byIcon(Icons.play_arrow));
    await tester.pump();
    expect(actions, ['start']);
  });

  testWidgets('queued: determinate bar, no percent, no pause/play', (
    tester,
  ) async {
    await pumpItem(tester, _dl(DownloadState.queued, downloaded: 0));
    final bar = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(bar.value, 0.0);
    expect(find.text('0%'), findsNothing);
    expect(find.byIcon(Icons.pause), findsNothing);
    expect(find.byIcon(Icons.play_arrow), findsNothing);
    expect(find.text('Queued'), findsWidgets);
  });

  testWidgets('completed portrait card is compact (height < 110dp)', (
    tester,
  ) async {
    await pumpItem(
      tester,
      _dl(DownloadState.completed, downloaded: 20),
      textScale: 1.0,
    );
    final size = tester.getSize(find.byType(DownloadItemWidget));
    // 84 thumb + 16 vertical padding + 8 bottom margin + 2 border.
    expect(size.height, lessThanOrEqualTo(110));
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('video item thumb is 96x54 landscape', (tester) async {
    await pumpItem(
      tester,
      _dl(DownloadState.completed, downloaded: 20),
      isVideoItem: true,
      textScale: 1.0,
    );
    final img = tester.widget<ProgressiveImageWidget>(
      find.byType(ProgressiveImageWidget),
    );
    expect(img.width, 96);
    expect(img.height, 54);
    final size = tester.getSize(find.byType(DownloadItemWidget));
    expect(size.height, lessThan(110));
    expect(tester.takeException(), isNull);
  });

  testWidgets('completed: no bar, no check_circle, no action button', (
    tester,
  ) async {
    await pumpItem(tester, _dl(DownloadState.completed, downloaded: 20));
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.byIcon(Icons.check_circle), findsNothing);
    expect(find.byIcon(Icons.pause), findsNothing);
    expect(find.byIcon(Icons.play_arrow), findsNothing);
    expect(find.text('Completed'), findsOneWidget);
  });

  testWidgets('failed: error text visible, no bar', (tester) async {
    await pumpItem(tester, _dl(DownloadState.failed, error: 'Network timeout'));
    expect(find.text('Network timeout'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.byIcon(Icons.pause), findsNothing);
    expect(find.byIcon(Icons.play_arrow), findsNothing);
  });

  testWidgets('legacy empty coverUrls render placeholder, zero providers', (
    tester,
  ) async {
    for (final cover in <String?>[null, '', '  ']) {
      await pumpItem(tester, _dl(DownloadState.completed, coverUrl: cover));
      expect(find.byType(ProgressiveImageWidget), findsNothing);
      expect(find.byIcon(Icons.image_not_supported), findsOneWidget);
      expect(find.byType(ImageFiltered), findsNothing);
      expect(find.byType(BackdropFilter), findsNothing);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('more_vert is 48dp and tooltipped in every state', (
    tester,
  ) async {
    for (final state in DownloadState.values) {
      await pumpItem(tester, _dl(state));
      final btnFinder = find.ancestor(
        of: find.byIcon(Icons.more_vert),
        matching: find.byType(IconButton),
      );
      expect(btnFinder, findsOneWidget, reason: '$state');
      final btn = tester.widget<IconButton>(btnFinder);
      expect(btn.tooltip, isNotNull, reason: '$state');
      final size = tester.getSize(btnFinder);
      expect(size.width, greaterThanOrEqualTo(48), reason: '$state');
      expect(size.height, greaterThanOrEqualTo(48), reason: '$state');
    }
  });

  testWidgets('title/metadata/percent resolve onSurface on app palettes', (
    tester,
  ) async {
    for (final name in ['dark', 'light']) {
      final theme = await appTheme(name);
      await pumpItem(
        tester,
        _dl(DownloadState.downloading, speed: 2048),
        theme: theme,
      );
      final cs = theme.colorScheme;
      expect(
        tester.widget<Text>(find.text('Some Title')).style?.color,
        cs.onSurface,
        reason: name,
      );
      final prefix = tester.widget<Text>(find.textContaining('nhentai'));
      expect(prefix.style?.color, cs.onSurface, reason: '$name prefix');
      expect(
        tester.widget<Text>(find.text('50%')).style?.color,
        cs.onSurface,
        reason: '$name percent',
      );
      expect(
        find.byWidgetPredicate(
          (w) => w is Text && w.style != null && w.style!.fontSize == 9,
        ),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
    }
  });
}
