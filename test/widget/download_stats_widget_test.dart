import 'dart:typed_data';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart'
    show FontLoader, MethodChannel, rootBundle;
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
import 'package:nhasixapp/presentation/downloads/state/download_bloc.dart';
import 'package:nhasixapp/presentation/widgets/download_stats_widget.dart';
import 'package:shared_preferences/shared_preferences.dart';

DownloadStatus _status(
  DownloadState state, {
  int downloaded = 0,
  int total = 0,
  int fileSize = 0,
  double speed = 0,
}) {
  return DownloadStatus(
    contentId: 'c-${state.name}-$downloaded-$total-$fileSize',
    state: state,
    downloadedPages: downloaded,
    totalPages: total,
    fileSize: fileSize,
    speed: speed,
    title: 'T',
  );
}

DownloadLoaded _loaded(List<DownloadStatus> ds, {bool processing = false}) =>
    DownloadLoaded(
      downloads: ds,
      settings: DownloadSettings.defaultSettings(),
      isProcessing: processing,
    );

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

  // Real ThemeCubit light colorScheme, stock textTheme swapped in
  // (kuron_motion_policy_themes_test precedent).
  Future<ThemeData> appLightTheme() async {
    final logger = Logger(level: Level.off);
    SharedPreferences.setMockInitialValues({'theme': 'light'});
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
      textTheme: ThemeData(brightness: data.brightness).textTheme
          .apply(fontFamily: 'Inter'),
    );
  }

  setUpAll(() async {
    // Real glyphs from the bundled Inter asset (portable to CI):
    // the Ahem test font inflates intrinsic value widths (e.g.
    // '2.0 KB/s') past any 360dp row at 1.5x.
    final bytes = await rootBundle.load('assets/fonts/Inter-Regular.ttf');
    final loader = FontLoader('Inter');
    loader.addFont(
      Future<ByteData>.value(
        ByteData.sublistView(
          bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
        ),
      ),
    );
    await loader.load();
  });

  Future<void> pumpStrip(
    WidgetTester tester,
    DownloadLoaded state, {
    VoidCallback? onShowFailed,
    double textScale = 1.0,
    ThemeData? theme,
  }) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme:
            theme ??
            ThemeState.initial().themeData.copyWith(
              textTheme: ThemeState.initial().themeData.textTheme.apply(
                fontFamily: 'Inter',
              ),
            ),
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
            body: DownloadStatsWidget(state: state, onShowFailed: onShowFailed),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('empty downloads renders nothing', (tester) async {
    await pumpStrip(tester, _loaded(const []));
    expect(find.byType(DownloadStatsWidget), findsOneWidget);
    expect(find.byType(Container), findsNothing);
    expect(tester.getSize(find.byType(DownloadStatsWidget)).height, 0);
    expect(tester.takeException(), isNull);
  });

  // Real-device defect: idle strip rendered "Download:289.1 MB" with
  // the value glued to the label. Pin a visible gap between them.
  testWidgets('idle strip: space between "Download:" and size value', (
    tester,
  ) async {
    await pumpStrip(
      tester,
      _loaded([
        _status(
          DownloadState.completed,
          fileSize: (289.1 * 1024 * 1024).round(),
          total: 20,
        ),
      ]),
    );
    final label = find.textContaining('Download:');
    expect(label, findsOneWidget);
    final value = find.textContaining('289');
    expect(value, findsOneWidget);
    final gap = tester.getRect(value).left - tester.getRect(label).right;
    expect(gap, greaterThan(0));
    // Real-device typo "Download: · 289.1 MB": no stray dot widget.
    expect(find.textContaining(': ·'), findsNothing);
    expect(find.text(' · '), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('completed-only shows total size without speed or 0%', (
    tester,
  ) async {
    await pumpStrip(
      tester,
      _loaded([_status(DownloadState.completed, fileSize: 1048576, total: 20)]),
    );
    expect(find.textContaining('MB'), findsOneWidget);
    expect(find.textContaining('B/s'), findsNothing);
    expect(find.textContaining('0%'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('active shows speed and overall progress', (tester) async {
    await pumpStrip(
      tester,
      _loaded([
        _status(
          DownloadState.downloading,
          downloaded: 5,
          total: 10,
          speed: 2048,
        ),
      ]),
    );
    expect(find.textContaining('KB/s'), findsOneWidget);
    expect(find.textContaining('50%'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('active stall still shows speed segment (0 B/s)', (tester) async {
    await pumpStrip(
      tester,
      _loaded([
        _status(DownloadState.downloading, downloaded: 1, total: 10, speed: 0),
      ]),
    );
    expect(find.textContaining('0 B/s'), findsOneWidget);
    expect(find.textContaining('10%'), findsOneWidget);
  });

  testWidgets('failed count taps to onShowFailed with 48dp target', (
    tester,
  ) async {
    var tapped = 0;
    await pumpStrip(
      tester,
      _loaded([_status(DownloadState.failed), _status(DownloadState.failed)]),
      onShowFailed: () => tapped++,
    );
    final target = find.ancestor(
      of: find.textContaining('2 downloads failed'),
      matching: find.byType(InkWell),
    );
    expect(target, findsOneWidget);
    expect(tester.getSize(target).height, greaterThanOrEqualTo(48));
    await tester.tap(target);
    await tester.pump();
    expect(tapped, 1);
  });

  testWidgets('no dead View button anywhere in strip', (tester) async {
    await pumpStrip(
      tester,
      _loaded([_status(DownloadState.failed)]),
      onShowFailed: () {},
    );
    expect(find.text('View'), findsNothing);
    expect(find.byType(TextButton), findsNothing);
    expect(find.textContaining('1 download failed'), findsOneWidget);
  });

  testWidgets('mixed active+failed at 360dp 1.5x keeps values visible', (
    tester,
  ) async {
    await pumpStrip(
      tester,
      _loaded([
        _status(
          DownloadState.downloading,
          downloaded: 5,
          total: 10,
          speed: 2048,
        ),
        _status(DownloadState.failed),
        _status(DownloadState.failed),
      ]),
      onShowFailed: () {},
      textScale: 1.5,
    );
    for (final text in ['50%', '2.0 KB/s']) {
      final finder = find.text(text);
      expect(finder, findsOneWidget, reason: text);
      final rect = tester.getRect(finder);
      expect(rect.left, greaterThanOrEqualTo(0), reason: text);
      expect(rect.right, lessThanOrEqualTo(360), reason: text);
    }
    final failed = find.textContaining('2 downloads failed');
    expect(failed, findsOneWidget);
    final failedRect = tester.getRect(failed);
    expect(failedRect.left, greaterThanOrEqualTo(0));
    expect(failedRect.right, lessThanOrEqualTo(360));
    // Visible space, not a zero-width ellipsized sliver.
    expect(failedRect.width, greaterThan(48));
    expect(tester.takeException(), isNull);
  });

  testWidgets('failed without callback renders plain text, no InkWell', (
    tester,
  ) async {
    await pumpStrip(tester, _loaded([_status(DownloadState.failed)]));
    expect(find.textContaining('failed'), findsWidgets);
    expect(
      find.ancestor(
        of: find.textContaining('1 download failed'),
        matching: find.byType(InkWell),
      ),
      findsNothing,
    );
  });

  testWidgets('light app palette: segments onSurface, failed AA-blended', (
    tester,
  ) async {
    final theme = await appLightTheme();
    final cs = theme.colorScheme;
    await pumpStrip(
      tester,
      _loaded([
        _status(
          DownloadState.downloading,
          downloaded: 5,
          total: 10,
          speed: 2048,
        ),
        _status(DownloadState.failed),
      ]),
      theme: theme,
    );
    expect(
      tester.widget<Text>(find.text('Overall Progress')).style?.color,
      cs.onSurface,
    );
    expect(tester.widget<Text>(find.text('50%')).style?.color, cs.onSurface);
    final failed = tester.widget<Text>(
      find.textContaining('1 download failed'),
    );
    expect(
      failed.style?.color,
      Color.alphaBlend(Colors.black.withValues(alpha: 0.3), cs.error),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
  });
}
