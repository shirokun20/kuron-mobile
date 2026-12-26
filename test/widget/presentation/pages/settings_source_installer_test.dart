import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:logger/logger.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/core/network/source_health_monitor.dart';
import 'package:nhasixapp/core/services/source_installer_service.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/cubits/source/source_cubit.dart';
import 'package:nhasixapp/presentation/cubits/source_installer/source_installer_cubit.dart';
import 'package:nhasixapp/presentation/pages/settings/settings_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeHttpAdapter implements HttpClientAdapter {
  _FakeHttpAdapter(this.handler);

  final Future<ResponseBody> Function(RequestOptions options) handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => handler(options);

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');

  late Directory tempDir;
  late Logger logger;
  late Dio dio;
  late RemoteConfigService remoteConfig;
  late ContentSourceRegistry registry;
  late SourceInstallerService installerService;
  late SourceCubit sourceCubit;
  late SourceInstallerCubit installerCubit;
  late SourceHealthMonitor healthMonitor;

  String configJson(String id, String version) => jsonEncode({
    'source': id,
    'version': version,
    'baseUrl': 'https://example.com/$id',
    'scraper': {
      'enabled': true,
      'urlPatterns': {'home': '/'},
      'selectors': <String, dynamic>{},
    },
    'ui': {'displayName': id, 'iconPath': 'images/$id.png'},
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'saved_manifest_urls': ['https://cdn.example.com/manifest.json'],
    });
    tempDir = await Directory.systemTemp.createTemp('settings-installer-ui');
    logger = Logger(level: Level.off);

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, (call) async {
          return switch (call.method) {
            'getApplicationDocumentsDirectory' => tempDir.path,
            'getTemporaryDirectory' => tempDir.path,
            _ => tempDir.path,
          };
        });

    dio = Dio();
    dio.httpClientAdapter = _FakeHttpAdapter((options) async {
      final url = options.uri.toString();
      if (url == 'https://cdn.example.com/manifest.json') {
        return ResponseBody.fromString(
          jsonEncode({
            'schemaVersion': 2,
            'lastUpdated': '2026-12-15T00:00:00Z',
            'manifestUrl': 'https://cdn.example.com/manifest.json',
            'rawBaseUrl': 'https://cdn.example.com/raw',
            'installableSources': [
              {
                'id': 'komikcast',
                'version': '1.2.0',
                'url': 'config/id/komikcast-config.json',
                'meta': {
                  'displayName': 'Komikcast',
                  'contentMode': 'read',
                  'exposure': 'sfw',
                  'languages': ['id'],
                },
              },
              {
                'id': 'anichin',
                'version': '1.5.0',
                'url': 'config/id/anichin-config.json',
                'meta': {
                  'displayName': 'Anichin',
                  'contentMode': 'stream',
                  'exposure': 'sfw',
                  'languages': ['id'],
                },
              },
              {
                'id': 'hentairead',
                'version': '1.1.0',
                'url': 'config/en/hentairead-config.json',
                'meta': {
                  'displayName': 'HentaiRead',
                  'contentMode': 'read',
                  'contentType': 'doujinshi',
                  'exposure': 'adult',
                  'languages': ['en'],
                },
              },
            ],
          }),
          200,
          headers: {
            Headers.contentTypeHeader: ['application/json'],
          },
        );
      }
      if (url == 'https://cdn.example.com/preview-manifest.json') {
        return ResponseBody.fromString(
          jsonEncode({
            'schemaVersion': 2,
            'lastUpdated': '2026-12-15T00:00:00Z',
            'manifestUrl': 'https://cdn.example.com/preview-manifest.json',
            'rawBaseUrl': 'https://cdn.example.com/raw',
            'installableSources': [
              {
                'id': 'komikcast',
                'version': '1.0.0',
                'url': 'preview/komikcast-config.json',
                'meta': {
                  'displayName': 'komikcast',
                  'contentMode': 'read',
                  'exposure': 'sfw',
                  'languages': ['id'],
                },
              },
            ],
          }),
          200,
          headers: {
            Headers.contentTypeHeader: ['application/json'],
          },
        );
      }
      if (url.contains('/preview/komikcast-config.json')) {
        return ResponseBody.fromString(
          configJson('komikcast', '1.0.0'),
          200,
          headers: {
            Headers.contentTypeHeader: ['application/json'],
          },
        );
      }
      final match = RegExp(r'/([a-z0-9_.-]+)-config\.json$').firstMatch(url);
      if (match != null) {
        final id = match.group(1)!;
        final version = switch (id) {
          'komikcast' => '1.2.0',
          'anichin' => '1.5.0',
          'hentairead' => '1.1.0',
          _ => '1.0.0',
        };
        return ResponseBody.fromString(
          configJson(id, version),
          200,
          headers: {
            Headers.contentTypeHeader: ['application/json'],
          },
        );
      }
      return ResponseBody.fromString('', 404);
    });

    remoteConfig = RemoteConfigService(dio: dio, logger: logger);
    registry = ContentSourceRegistry();
    final genericFactory = GenericSourceFactory(dio: dio, logger: logger);
    installerService = SourceInstallerService(
      dio: dio,
      remoteConfig: remoteConfig,
      registry: registry,
      resolver: SourceFactoryResolver(
        factories: const [],
        defaultFactory: genericFactory,
      ),
      genericFactory: genericFactory,
      logger: logger,
      appVersion: '0.11.0',
    );

    await installerService.installCandidates([
      SourceInstallCandidate(
        sourceId: 'komikcast',
        version: '1.0.0',
        displayName: 'Komikcast',
        description: null,
        rawJson: configJson('komikcast', '1.0.0'),
        isVerified: true,
        manifestUrl: 'https://cdn.example.com/manifest.json',
      ),
      SourceInstallCandidate(
        sourceId: 'anichin',
        version: '1.0.0',
        displayName: 'Anichin',
        description: null,
        rawJson: configJson('anichin', '1.0.0'),
        isVerified: true,
        manifestUrl: 'https://cdn.example.com/manifest.json',
      ),
    ], sourceLabel: 'test');

    final prefs = await SharedPreferences.getInstance();
    sourceCubit = SourceCubit(registry: registry, prefs: prefs, logger: logger);
    installerCubit = SourceInstallerCubit(
      installerService: installerService,
      logger: logger,
    );
    healthMonitor = SourceHealthMonitor(
      registry: registry,
      dio: dio,
      logger: logger,
    );
  });

  tearDown(() async {
    await installerCubit.close();
    await sourceCubit.close();
    healthMonitor.dispose();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, null);
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Widget wrap(Widget child) => MultiRepositoryProvider(
    providers: [
      RepositoryProvider<SourceInstallerService>.value(value: installerService),
      RepositoryProvider<SourceHealthMonitor>.value(value: healthMonitor),
    ],
    child: MultiBlocProvider(
      providers: [
        BlocProvider<SourceCubit>.value(value: sourceCubit),
        BlocProvider<SourceInstallerCubit>.value(value: installerCubit),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: const [Locale('en')],
        home: child,
      ),
    ),
  );

  testWidgets(
    'SourceManagerScreen checks updates, renders Update All banner, and executes one-click update',
    (tester) async {
      tester.view.physicalSize = const Size(1080, 1920);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        wrap(
          SourceManagerScreen(
            healthMonitor: healthMonitor,
            installerService: installerService,
            installerCubit: installerCubit,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Check Updates'), findsOneWidget);

      await tester.tap(find.text('Check Updates'));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();

      // Update All banner appears when >= 2 updates are available.
      expect(find.text('2 updates available'), findsOneWidget);
      expect(find.text('Update All'), findsOneWidget);

      // Interactive Update (vOld -> vNew) button appears per updatable row.
      expect(find.text('Update (1.0.0 → 1.2.0)'), findsOneWidget);
      expect(find.text('Update (1.0.0 → 1.5.0)'), findsOneWidget);

      // One-click update for komikcast directly without re-entering link.
      final komikUpdateBtn = find.text('Update (1.0.0 → 1.2.0)');
      await tester.ensureVisible(komikUpdateBtn);
      await tester.pumpAndSettle();
      await tester.tap(komikUpdateBtn);
      await tester.pump();
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 10));
        if (installerCubit.state.activeItemIds.isEmpty) break;
      }
      expect(
        installerCubit.state.activeItemIds,
        isEmpty,
        reason: 'errors=${installerCubit.state.itemErrors}',
      );
      await tester.pumpAndSettle();

      expect(remoteConfig.getInstalledVersion('komikcast'), '1.2.0');
      expect(find.text('Update (1.0.0 → 1.2.0)'), findsNothing);
      // Banner disappears when fewer than 2 updates remain.
      expect(find.text('Update All'), findsNothing);
    },
  );

  testWidgets(
    'Manifest Browser Sheet renders Read/Stream/Hybrid, Safe/Mix/18+, dynamic languages & inline install',
    (tester) async {
      tester.view.physicalSize = const Size(1080, 1920);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        wrap(
          SourceManagerScreen(
            healthMonitor: healthMonitor,
            installerService: installerService,
            installerCubit: installerCubit,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Open "Add via Link" dialog.
      await tester.tap(find.text('Add via Link'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byType(TextField).last,
        'https://cdn.example.com/manifest.json',
      );
      await tester.tap(find.text('Install'));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();

      // Verify Mode filter chips: Read, Stream, Hybrid (plus All).
      expect(find.text('Read'), findsWidgets);
      expect(find.text('Stream'), findsWidgets);
      expect(find.text('Hybrid'), findsWidgets);

      // Verify Rating filter chips: Safe, Mix, 18+.
      expect(find.text('Safe'), findsOneWidget);
      expect(find.text('Mix'), findsOneWidget);
      expect(find.text('18+'), findsOneWidget);

      // Verify Updates Only toggle & inline Install / Update buttons.
      expect(find.text('Updates Only'), findsOneWidget);
      expect(find.text('Update'), findsNWidgets(2));
      expect(find.text('Install'), findsOneWidget);

      // Tap inline Install for hentairead — updates in place without closing sheet.
      final installBtn = find.text('Install');
      await tester.ensureVisible(installBtn);
      await tester.pumpAndSettle();
      await tester.tap(installBtn);
      await tester.pump();
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 10));
        if (installerCubit.state.activeItemIds.isEmpty &&
            remoteConfig.getInstalledVersion('hentairead') == '1.1.0') {
          break;
        }
      }
      expect(
        installerCubit.state.activeItemIds.isEmpty &&
            remoteConfig.getInstalledVersion('hentairead') == '1.1.0',
        isTrue,
        reason:
            'Inline hentairead install did not finish within the bounded '
            'poll (active=${installerCubit.state.activeItemIds}, '
            'version=${remoteConfig.getInstalledVersion('hentairead')}); '
            'refusing pumpAndSettle while the busy spinner may be active.',
      );
      await tester.pumpAndSettle();

      expect(remoteConfig.getInstalledVersion('hentairead'), '1.1.0');
      expect(find.text('From Manifest'), findsOneWidget);
      expect(find.text('Installed'), findsOneWidget);

      // Verify checkboxes update Install Selected (N).
      await tester.tap(find.byType(Checkbox).first);
      await tester.pumpAndSettle();
      expect(find.textContaining('(1)'), findsOneWidget);

      // Close sheet cleanly.
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'SourceManagerScreen prompts confirmation when overwriting installed source from a different manifestUrl origin',
    (tester) async {
      tester.view.physicalSize = const Size(1080, 1920);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // Re-install komikcast with a different manifestUrl origin.
      await tester.runAsync(
        () => installerService.installCandidates([
          SourceInstallCandidate(
            sourceId: 'komikcast',
            version: '1.0.0',
            displayName: 'Komikcast',
            description: null,
            rawJson: configJson('komikcast', '1.0.0'),
            isVerified: true,
            manifestUrl: 'https://other-origin.example/manifest.json',
          ),
        ], sourceLabel: 'test'),
      );

      await tester.pumpWidget(
        wrap(
          SourceManagerScreen(
            healthMonitor: healthMonitor,
            installerService: installerService,
            installerCubit: installerCubit,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Check Updates'));
      await tester.pump();
      // checkForUpdates does real async work (manifest fetch + metadata
      // loads) behind an indeterminate CircularProgressIndicator. A fixed
      // delay + pumpAndSettle stalls forever on a slow runner: the fake
      // clock never drives the real futures, so the spinner never clears.
      // Poll the cubit state in the real zone instead, bounded, and only
      // pumpAndSettle once no spinner can be on screen.
      for (var i = 0; i < 500 && installerCubit.state.isCheckingUpdates; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(
        installerCubit.state.isCheckingUpdates,
        isFalse,
        reason:
            'Update check did not finish within the bounded poll; '
            'refusing pumpAndSettle while the checking spinner may be active.',
      );
      await tester.pumpAndSettle();

      final komikUpdateBtn = find.text('Update (1.0.0 → 1.2.0)');
      await tester.ensureVisible(komikUpdateBtn);
      await tester.pumpAndSettle();
      await tester.tap(komikUpdateBtn);
      await tester.pump();
      // Origin-conflict detection also awaits real async metadata loads
      // before the dialog is pushed; poll for it (bounded) in the real
      // zone rather than pumpAndSettle on a fixed delay.
      for (
        var i = 0;
        i < 500 && find.text('Different Manifest Origin').evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(
        find.text('Different Manifest Origin').evaluate().isNotEmpty,
        isTrue,
        reason:
            'Origin-conflict dialog did not appear within the bounded poll; '
            'refusing pumpAndSettle before the dialog is on screen.',
      );
      await tester.pumpAndSettle();

      // Origin conflict confirmation dialog appears.
      expect(find.text('Different Manifest Origin'), findsOneWidget);
      expect(find.text('Overwrite'), findsOneWidget);

      // Confirm overwrite -> proceeds to install v1.2.0.
      await tester.tap(find.text('Overwrite'));
      await tester.pump();
      // Bounded condition poll (was 20x10ms, too tight for slow CI): the
      // install runs real async IO leaving the busy spinner up, so
      // pumpAndSettle before this condition holds would time out.
      for (var i = 0; i < 500; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 10));
        if (installerCubit.state.activeItemIds.isEmpty &&
            remoteConfig.getInstalledVersion('komikcast') == '1.2.0') {
          break;
        }
      }
      expect(
        installerCubit.state.activeItemIds.isEmpty &&
            remoteConfig.getInstalledVersion('komikcast') == '1.2.0',
        isTrue,
        reason:
            'Overwrite install did not finish within the bounded poll '
            '(active=${installerCubit.state.activeItemIds}, '
            'version=${remoteConfig.getInstalledVersion('komikcast')}); '
            'refusing pumpAndSettle while the busy spinner may be active.',
      );
      await tester.pumpAndSettle();

      expect(remoteConfig.getInstalledVersion('komikcast'), '1.2.0');
    },
  );

  testWidgets(
    'Manifest Browser Sheet row aligns icon, title, checkbox, and inline action cleanly on mobile width',
    (tester) async {
      tester.view.physicalSize = const Size(480, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        wrap(
          SourceManagerScreen(
            healthMonitor: healthMonitor,
            installerService: installerService,
            installerCubit: installerCubit,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Add via Link'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byType(TextField).last,
        'https://cdn.example.com/manifest.json',
      );
      await tester.tap(find.text('Install'));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);

      final listViewFinder = find.byType(ListView);
      final firstRowFinder = find
          .descendant(of: listViewFinder, matching: find.byType(InkWell))
          .first;
      final thumbFinder = find
          .descendant(
            of: firstRowFinder,
            matching: find.byWidgetPredicate(
              (w) =>
                  w is Container &&
                  w.constraints?.minWidth == 40 &&
                  w.constraints?.minHeight == 40,
            ),
          )
          .first;
      final titleFinder = find.descendant(
        of: firstRowFinder,
        matching: find.text('Komikcast'),
      );
      final checkboxFinder = find.descendant(
        of: firstRowFinder,
        matching: find.byType(Checkbox),
      );
      final updateBtnFinder = find.descendant(
        of: firstRowFinder,
        matching: find.text('Update'),
      );

      final thumbRect = tester.getRect(thumbFinder);
      final titleRect = tester.getRect(titleFinder);
      final checkboxRect = tester.getRect(checkboxFinder);
      final updateRect = tester.getRect(updateBtnFinder);

      // Icon is strictly left of title with breathing room and shares header band.
      expect(thumbRect.right, lessThanOrEqualTo(titleRect.left - 8));
      expect(
        (thumbRect.center.dy - checkboxRect.center.dy).abs(),
        lessThan(12),
      );

      // Title sits cleanly left of checkbox without crowding it.
      expect(titleRect.right, lessThanOrEqualTo(checkboxRect.left));

      // Inline Update button sits below the header, not squeezed into the checkbox column.
      expect(updateRect.top, greaterThanOrEqualTo(titleRect.bottom));
      expect(updateRect.left, greaterThanOrEqualTo(thumbRect.right));

      // Tapping the row toggles selection via InkWell.
      await tester.tap(titleFinder);
      await tester.pumpAndSettle();
      expect(find.textContaining('(1)'), findsOneWidget);
    },
  );

  testWidgets(
    'Manifest Browser Sheet filter chips keep icons, disable checkmarks, and render high-contrast active vs inactive state',
    (tester) async {
      tester.view.physicalSize = const Size(1080, 1920);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        wrap(
          SourceManagerScreen(
            healthMonitor: healthMonitor,
            installerService: installerService,
            installerCubit: installerCubit,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Add via Link'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byType(TextField).last,
        'https://cdn.example.com/manifest.json',
      );
      await tester.tap(find.text('Install'));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();

      final choiceChips = tester
          .widgetList<ChoiceChip>(find.byType(ChoiceChip))
          .toList();
      expect(choiceChips, isNotEmpty);

      // Checkmarks are disabled on all ChoiceChips so selected icons stay clean.
      for (final chip in choiceChips) {
        expect(chip.showCheckmark, isFalse);
      }

      // Mode/Rating/All chips keep their avatar icons visible in both states.
      final firstAllChip = choiceChips.first;
      final hybridChip = tester.widget<ChoiceChip>(
        find.ancestor(
          of: find.text('Hybrid'),
          matching: find.byType(ChoiceChip),
        ),
      );
      expect(firstAllChip.avatar, isA<Icon>());
      expect(hybridChip.avatar, isA<Icon>());
      expect(firstAllChip.selected, isTrue);
      expect(hybridChip.selected, isFalse);
      expect(firstAllChip.selectedColor, isNotNull);
      expect(
        firstAllChip.selectedColor,
        isNot(equals(hybridChip.backgroundColor)),
      );
      expect(firstAllChip.labelStyle?.fontWeight, FontWeight.w700);
      expect(hybridChip.labelStyle?.fontWeight, FontWeight.w500);
      expect(
        firstAllChip.labelStyle?.color,
        isNot(equals(hybridChip.labelStyle?.color)),
      );
      expect(
        (firstAllChip.avatar! as Icon).color,
        equals(firstAllChip.labelStyle?.color),
      );
      expect(
        (hybridChip.avatar! as Icon).color,
        equals(hybridChip.labelStyle?.color),
      );

      // Updates Only FilterChip uses the same clean no-checkmark contrast treatment.
      final updatesChip = tester.widget<FilterChip>(
        find.ancestor(
          of: find.text('Updates Only'),
          matching: find.byType(FilterChip),
        ),
      );
      expect(updatesChip.showCheckmark, isFalse);
      expect(updatesChip.selected, isFalse);

      // Selecting "Stream" switches active state and filters entries cleanly.
      final streamChipFinder = find.ancestor(
        of: find.text('Stream'),
        matching: find.byType(ChoiceChip),
      );
      await tester.tap(streamChipFinder);
      await tester.pumpAndSettle();

      final streamChipAfter = tester.widget<ChoiceChip>(streamChipFinder);
      final allChipAfter = tester
          .widgetList<ChoiceChip>(find.byType(ChoiceChip))
          .first;
      expect(streamChipAfter.selected, isTrue);
      expect(allChipAfter.selected, isFalse);
      expect(find.text('Anichin'), findsOneWidget);
      expect(find.text('Komikcast'), findsNothing);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'installed rows re-rank after an update completes outside the cubit',
    (tester) async {
      tester.view.physicalSize = const Size(1080, 1920);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        wrap(
          SourceManagerScreen(
            healthMonitor: healthMonitor,
            installerService: installerService,
            installerCubit: installerCubit,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Check Updates'));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      expect(find.text('Update (1.0.0 → 1.2.0)'), findsOneWidget);
      expect(find.text('Update (1.0.0 → 1.5.0)'), findsOneWidget);

      // Install the newer komikcast directly through the service (no
      // cubit update flow), then refresh cubit metadata. The ranked
      // order must drop komikcast below the still-updatable anichin.
      await tester.runAsync(
        () => installerService.installCandidates([
          SourceInstallCandidate(
            sourceId: 'komikcast',
            version: '1.2.0',
            displayName: 'Komikcast',
            description: null,
            rawJson: configJson('komikcast', '1.2.0'),
            isVerified: true,
            manifestUrl: 'https://cdn.example.com/manifest.json',
          ),
        ], sourceLabel: 'test'),
      );
      await tester.runAsync(() => installerCubit.loadInstalledMetadata());
      await tester.pumpAndSettle();

      // Display names mirror the source ids in this harness.
      final anichinDy = tester.getTopLeft(find.text('anichin')).dy;
      final komikcastDy = tester.getTopLeft(find.text('komikcast')).dy;
      expect(
        anichinDy,
        lessThan(komikcastDy),
        reason: 'anichin (update available) must rank above komikcast',
      );
    },
  );

  testWidgets('installed rows beyond the viewport are built lazily', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(480, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.runAsync(
      () => installerService.installCandidates([
        for (var i = 0; i < 28; i++)
          SourceInstallCandidate(
            sourceId: 'bulk$i',
            version: '1.0.0',
            displayName: 'bulk$i',
            description: null,
            rawJson: configJson('bulk$i', '1.0.0'),
            isVerified: true,
            manifestUrl: 'https://cdn.example.com/manifest.json',
          ),
      ], sourceLabel: 'test'),
    );
    sourceCubit.refreshSources();

    await tester.pumpWidget(
      wrap(
        SourceManagerScreen(
          healthMonitor: healthMonitor,
          installerService: installerService,
          installerCubit: installerCubit,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.text('bulk27'),
      findsNothing,
      reason: 'off-screen rows must not be built eagerly',
    );

    await tester.dragUntilVisible(
      find.text('bulk27'),
      find.byType(CustomScrollView),
      const Offset(0, -200),
    );
    await tester.pumpAndSettle();

    expect(find.text('bulk27'), findsOneWidget);
  });

  testWidgets(
    'candidate version change from a preview re-ranks installed rows',
    (tester) async {
      tester.view.physicalSize = const Size(1080, 1920);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        wrap(
          SourceManagerScreen(
            healthMonitor: healthMonitor,
            installerService: installerService,
            installerCubit: installerCubit,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Check Updates'));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      expect(find.text('Update (1.0.0 → 1.2.0)'), findsOneWidget);
      expect(find.text('Update (1.0.0 → 1.5.0)'), findsOneWidget);

      // Display names mirror the source ids in this harness. Both rows
      // are update-available, so insertion order wins: komikcast first.
      expect(
        tester.getTopLeft(find.text('komikcast')).dy,
        lessThan(tester.getTopLeft(find.text('anichin')).dy),
      );

      // A cancelled preview records komikcast's candidate as the already
      // installed version, without touching sources/updates/revision.
      installerService.rememberCandidateVersions([
        (id: 'komikcast', version: '1.0.0'),
      ]);

      // Health re-check forces a rebuild with otherwise-identical keys.
      await tester.tap(find.text('Check All'));
      await tester.pumpAndSettle();

      expect(
        tester.getTopLeft(find.text('anichin')).dy,
        lessThan(tester.getTopLeft(find.text('komikcast')).dy),
        reason: 'candidate change must invalidate the ranking memo',
      );
    },
  );

  testWidgets(
    'cancelling a direct preview re-ranks installed rows immediately',
    (tester) async {
      tester.view.physicalSize = const Size(1080, 1920);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        wrap(
          SourceManagerScreen(
            healthMonitor: healthMonitor,
            installerService: installerService,
            installerCubit: installerCubit,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Check Updates'));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      expect(find.text('Update (1.0.0 → 1.2.0)'), findsOneWidget);
      expect(find.text('Update (1.0.0 → 1.5.0)'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('komikcast')).dy,
        lessThan(tester.getTopLeft(find.text('anichin')).dy),
      );

      // Actual cancel path: Add via Link -> preview manifest ->
      // origin-conflict Overwrite -> preview dialog -> Cancel. The
      // preview records komikcast candidate 1.0.0 (== installed), so
      // cancelling must still re-rank anichin first with NO health
      // refresh in between.
      await tester.tap(find.text('Add via Link'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(TextField).last,
        'https://cdn.example.com/preview-manifest.json',
      );
      await tester.tap(find.text('Install'));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();

      // The preview manifest differs from the installed origin, so an
      // overwrite confirmation appears before the preview dialog.
      if (find.text('Overwrite').evaluate().isNotEmpty) {
        await tester.tap(find.text('Overwrite'));
        await tester.pumpAndSettle();
      }
      expect(find.text('Install Source Preview'), findsOneWidget);

      // Cancel the actual preview dialog (records candidate 1.0.0,
      // then aborts) — no health refresh anywhere in this test.
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(
        tester.getTopLeft(find.text('anichin')).dy,
        lessThan(tester.getTopLeft(find.text('komikcast')).dy),
        reason: 'cancelled preview must re-rank immediately',
      );
    },
  );

  testWidgets(
    'installed source flagged disabled shows Disabled badge and keeps Uninstall enabled',
    (tester) async {
      tester.view.physicalSize = const Size(1080, 1920);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final disabledConfig = jsonEncode({
        'source': 'komikcast',
        'version': '1.0.0',
        'enabled': false,
        'baseUrl': 'https://example.com/komikcast',
        'scraper': {
          'enabled': true,
          'urlPatterns': {'home': '/'},
          'selectors': <String, dynamic>{},
        },
        'ui': {'displayName': 'komikcast', 'iconPath': 'images/komikcast.png'},
      });

      await tester.runAsync(
        () => installerService.installCandidates([
          SourceInstallCandidate(
            sourceId: 'komikcast',
            version: '1.0.0',
            displayName: 'Komikcast',
            description: null,
            rawJson: disabledConfig,
            isVerified: true,
          ),
        ], sourceLabel: 'test'),
      );
      sourceCubit.refreshSources();

      await tester.pumpWidget(
        wrap(
          SourceManagerScreen(
            healthMonitor: healthMonitor,
            installerService: installerService,
            installerCubit: installerCubit,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final row = find.byKey(const ValueKey('installed-source-komikcast'));
      expect(row, findsOneWidget);
      expect(
        find.descendant(of: row, matching: find.text('Disabled')),
        findsOneWidget,
      );

      final deleteButton = find.descendant(
        of: row,
        matching: find.byIcon(Icons.delete_outline),
      );
      expect(deleteButton, findsOneWidget);
      await tester.tap(deleteButton);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
    },
  );

  test('SourceInstallerCubit refuses to select disabled manifest entries', () {
    final plan = SourceInstallSelectionPlan(
      baseLink: 'https://cdn.example.com/manifest.json',
      manifestUrl: 'https://cdn.example.com/manifest.json',
      entries: [
        GlobalManifestEntry(
          id: 'manhwanex',
          version: '1.0.6',
          url: 'config/en/manhwanex-config.json',
          checksumSha256: null,
          displayName: 'Manhwanex',
          description: null,
          iconUrl: null,
          enabled: false,
        ),
      ],
    );
    installerCubit.openManifestPlan(plan, showNsfwContent: true);
    expect(installerCubit.state.filteredEntries.single.enabled, isFalse);
    installerCubit.toggleEntrySelection('manhwanex');
    expect(installerCubit.state.selectedIds, isEmpty);
    installerCubit.toggleSelectAllFiltered();
    expect(installerCubit.state.selectedIds, isEmpty);
  });
}
