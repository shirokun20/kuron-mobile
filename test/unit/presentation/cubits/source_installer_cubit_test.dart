import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:logger/logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/core/services/source_installer_service.dart';
import 'package:nhasixapp/core/utils/source_shelf_badges.dart';
import 'package:nhasixapp/domain/value_objects/watch_role.dart';
import 'package:nhasixapp/presentation/cubits/source/source_cubit.dart';
import 'package:nhasixapp/presentation/cubits/source/source_state.dart';
import 'package:nhasixapp/presentation/cubits/source_installer/source_installer_cubit.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MockContentSource extends Mock implements ContentSource {}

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

  group('SourceCubit.refreshSources', () {
    test(
      'emits updated state even when active sourceId is unchanged',
      () async {
        SharedPreferences.setMockInitialValues(<String, Object>{});
        final prefs = await SharedPreferences.getInstance();
        final registry = ContentSourceRegistry();

        final srcA = _MockContentSource();
        when(() => srcA.id).thenReturn('komikcast');
        when(() => srcA.displayName).thenReturn('Komikcast');
        registry.register(srcA);

        final cubit = SourceCubit(
          registry: registry,
          prefs: prefs,
          logger: Logger(level: Level.off),
        );

        final emitted = <SourceState>[];
        final sub = cubit.stream.listen(emitted.add);

        // Re-register with same sourceId (simulating in-place config update).
        final srcAUpdated = _MockContentSource();
        when(() => srcAUpdated.id).thenReturn('komikcast');
        when(() => srcAUpdated.displayName).thenReturn('Komikcast');
        registry.register(srcAUpdated);

        cubit.refreshSources();
        await Future<void>.delayed(Duration.zero);

        expect(emitted, hasLength(1));
        expect(emitted.single.activeSource?.id, 'komikcast');
        expect(emitted.single.refreshRevision, 1);

        await sub.cancel();
        await cubit.close();
      },
    );

    test(
      'blocks saved selection and switchSource for disabled sources',
      () async {
        SharedPreferences.setMockInitialValues(<String, Object>{
          'selected_source_id': 'manhwanex',
        });
        final prefs = await SharedPreferences.getInstance();
        final registry = ContentSourceRegistry();

        final disabledSrc = _MockContentSource();
        when(() => disabledSrc.id).thenReturn('manhwanex');
        when(() => disabledSrc.displayName).thenReturn('Manhwanex');
        final enabledSrc = _MockContentSource();
        when(() => enabledSrc.id).thenReturn('komikcast');
        when(() => enabledSrc.displayName).thenReturn('Komikcast');
        registry
          ..register(enabledSrc)
          ..register(disabledSrc);

        final cubit = SourceCubit(
          registry: registry,
          prefs: prefs,
          logger: Logger(level: Level.off),
          isSourceDisabled: (id) => id == 'manhwanex',
        );
        addTearDown(cubit.close);

        expect(cubit.state.activeSource?.id, 'komikcast');
        cubit.switchSource('manhwanex');
        expect(cubit.state.activeSource?.id, 'komikcast');
      },
    );
  });

  group('SourceInstallerCubit filtering, sorting & updates', () {
    late Directory tempDir;
    late Logger logger;
    late RemoteConfigService remoteConfig;
    late ContentSourceRegistry registry;
    late SourceInstallerService installerService;
    late SourceInstallerCubit cubit;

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
      SharedPreferences.setMockInitialValues(<String, Object>{});
      tempDir = await Directory.systemTemp.createTemp('installer-cubit-test');
      logger = Logger(level: Level.off);

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathProviderChannel, (call) async {
            return switch (call.method) {
              'getApplicationDocumentsDirectory' => tempDir.path,
              'getTemporaryDirectory' => tempDir.path,
              _ => tempDir.path,
            };
          });

      final dio = Dio();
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
                  'id': 'iwara',
                  'version': '1.0.1',
                  'url': 'config/global/iwara-config.json',
                  'meta': {
                    'displayName': 'Iwara',
                    'contentMode': 'hybrid',
                    'exposure': 'adult',
                    'language': 'global',
                    'languages': ['all'],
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
        final match = RegExp(r'/([a-z0-9_.-]+)-config\.json$').firstMatch(url);
        if (match != null) {
          final id = match.group(1)!;
          final version = switch (id) {
            'komikcast' => '1.2.0',
            'anichin' => '1.5.0',
            'iwara' => '1.0.1',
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

      cubit = SourceInstallerCubit(
        installerService: installerService,
        logger: logger,
      );
    });

    tearDown(() async {
      await cubit.close();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathProviderChannel, null);
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('filters by Mode, Rating (respecting showNsfwContent), Language, Search, and UpdatesOnly', () async {
      await installerService.installCandidates([
        SourceInstallCandidate(
          sourceId: 'komikcast',
          version: '1.0.0',
          displayName: 'Komikcast',
          description: null,
          rawJson: configJson('komikcast', '1.0.0'),
          isVerified: true,
        ),
      ], sourceLabel: 'test');

      final plan = SourceInstallSelectionPlan(
        baseLink: 'https://cdn.example.com/manifest.json',
        manifestUrl: 'https://cdn.example.com/manifest.json',
        rawBaseUrl: 'https://cdn.example.com/raw',
        entries: [
          GlobalManifestEntry.fromMap({
            'id': 'komikcast',
            'version': '1.2.0',
            'url': 'config/id/komikcast-config.json',
            'meta': {
              'displayName': 'Komikcast',
              'contentMode': 'read',
              'exposure': 'sfw',
              'languages': ['id'],
            },
          }),
          GlobalManifestEntry.fromMap({
            'id': 'anichin',
            'version': '1.5.0',
            'url': 'config/id/anichin-config.json',
            'meta': {
              'displayName': 'Anichin',
              'contentMode': 'stream',
              'exposure': 'sfw',
              'languages': ['id'],
            },
          }),
          GlobalManifestEntry.fromMap({
            'id': 'aicuncao',
            'version': '1.0.0',
            'url': 'config/zh/aicuncao-config.json',
            'meta': {
              'displayName': 'Aicuncao',
              'contentMode': 'stream',
              'exposure': 'mixedAdult',
              'language': 'ch',
            },
          }),
          GlobalManifestEntry.fromMap({
            'id': 'hentairead',
            'version': '1.0.0',
            'url': 'config/en/hentairead-config.json',
            'meta': {
              'displayName': 'HentaiRead',
              'contentMode': 'read',
              'contentType': 'doujinshi',
              'exposure': 'adult',
              'languages': ['en'],
            },
          }),
          GlobalManifestEntry.fromMap({
            'id': 'iwara',
            'version': '1.0.1',
            'url': 'config/global/iwara-config.json',
            'meta': {
              'displayName': 'Iwara',
              'contentMode': 'hybrid',
              'exposure': 'adult',
              'watchRole': WatchRole.adult.name,
              'languages': ['all'],
            },
          }),
        ],
      );

      cubit.openManifestPlan(plan, showNsfwContent: true);
      expect(cubit.state.filteredEntries, hasLength(5));
      // Updates first puts komikcast at index 0.
      expect(cubit.state.filteredEntries.first.id, 'komikcast');
      expect(cubit.state.availableLanguages, ['en', 'id', 'zh', 'all']);

      // Mode filter: Stream
      cubit.setModeFilter(SourceShelfCategory.movie);
      expect(cubit.state.filteredEntries.map((e) => e.id).toList(), [
        'anichin',
        'aicuncao',
      ]);

      // Rating filter: Mix
      cubit.setRatingFilter(SourceSafety.mixed);
      expect(cubit.state.filteredEntries.map((e) => e.id).toList(), [
        'aicuncao',
      ]);

      // Language filter: zh (normalized from 'ch')
      cubit.setLanguageFilter('zh');
      expect(cubit.state.filteredEntries.map((e) => e.id).toList(), [
        'aicuncao',
      ]);

      // Clear filters and test showNsfwContent = false gate.
      cubit.setModeFilter(null);
      cubit.setRatingFilter(SourceSafety.adult);
      cubit.setLanguageFilter(null);
      expect(cubit.state.filteredEntries.map((e) => e.id).toSet(), {
        'hentairead',
        'iwara',
      });

      cubit.updateShowNsfwContent(false);
      expect(cubit.state.ratingFilter, isNull);
      expect(cubit.state.filteredEntries.map((e) => e.id).toSet(), {
        'komikcast',
        'anichin',
        'aicuncao',
      });
      expect(cubit.state.availableLanguages, ['id', 'zh']);

      // Updates Only toggle
      cubit.toggleUpdatesOnly();
      expect(cubit.state.filteredEntries.map((e) => e.id).toList(), [
        'komikcast',
      ]);
    });

    test('installEntryInPlace, checkForUpdates, updateInstalledSource & updateAllAvailable work end-to-end', () async {
      await installerService.installCandidates([
        SourceInstallCandidate(
          sourceId: 'komikcast',
          version: '1.0.0',
          displayName: 'Komikcast',
          description: null,
          rawJson: configJson('komikcast', '1.0.0'),
          isVerified: true,
        ),
        SourceInstallCandidate(
          sourceId: 'anichin',
          version: '1.0.0',
          displayName: 'Anichin',
          description: null,
          rawJson: configJson('anichin', '1.0.0'),
          isVerified: true,
        ),
      ], sourceLabel: 'test');

      // Register saved manifest URL via inspectLink.
      final plan = await installerService.inspectLink(
        'https://cdn.example.com/manifest.json',
      ) as SourceInstallSelectionPlan;
      cubit.openManifestPlan(plan, showNsfwContent: true);

      // Inline install for iwara (in-place without clearing activePlan).
      final iwaraEntry = plan.entries.firstWhere((e) => e.id == 'iwara');
      final inlineRes = await cubit.installEntryInPlace(iwaraEntry);
      expect(inlineRes.isAllSuccess, isTrue);
      expect(cubit.state.activePlan, isNotNull);
      expect(cubit.state.installedVersions['iwara'], '1.0.1');

      // Check updates finds komikcast + anichin (>= 2 updates for Update All).
      await cubit.checkForUpdates();
      expect(cubit.state.compatibleUpdates, hasLength(2));

      // Single one-click update for komikcast.
      final singleRes = await cubit.updateInstalledSource('komikcast');
      expect(singleRes.isAllSuccess, isTrue);
      expect(cubit.state.installedVersions['komikcast'], '1.2.0');
      expect(cubit.state.compatibleUpdates, hasLength(1));

      // Update All clears remaining compatible updates.
      final allRes = await cubit.updateAllAvailable();
      expect(allRes.isAllSuccess, isTrue);
      expect(cubit.state.installedVersions['anichin'], '1.5.0');
      expect(cubit.state.compatibleUpdates, isEmpty);
    });

    test(
      'disabled entries are excluded from updatesOnly and compatibleUpdates',
      () {
        final disabledEntry = GlobalManifestEntry(
          id: 'manhwanex',
          version: '2.0.0',
          url: 'config/en/manhwanex-config.json',
          checksumSha256: null,
          displayName: 'Manhwanex',
          description: null,
          iconUrl: null,
          enabled: false,
        );
        final enabledEntry = GlobalManifestEntry(
          id: 'komikcast',
          version: '2.0.0',
          url: 'config/id/komikcast-config.json',
          checksumSha256: null,
          displayName: 'Komikcast',
          description: null,
          iconUrl: null,
          enabled: true,
        );
        final plan = SourceInstallSelectionPlan(
          baseLink: 'https://cdn.example.com/manifest.json',
          manifestUrl: 'https://cdn.example.com/manifest.json',
          entries: [disabledEntry, enabledEntry],
        );
        cubit
          ..openManifestPlan(plan, showNsfwContent: true)
          ..emit(
            cubit.state.copyWith(
              installedVersions: {'manhwanex': '1.0.0', 'komikcast': '1.0.0'},
              disabledSourceIds: {'manhwanex'},
              availableUpdates: {
                'manhwanex': SourceUpdateCandidate(
                  entry: disabledEntry,
                  installedVersion: '1.0.0',
                  isCompatible: true,
                  manifestUrl: 'https://cdn.example.com/manifest.json',
                  baseLink: 'https://cdn.example.com/manifest.json',
                ),
                'komikcast': SourceUpdateCandidate(
                  entry: enabledEntry,
                  installedVersion: '1.0.0',
                  isCompatible: true,
                  manifestUrl: 'https://cdn.example.com/manifest.json',
                  baseLink: 'https://cdn.example.com/manifest.json',
                ),
              },
            ),
          );

        cubit.toggleUpdatesOnly();
        expect(cubit.state.filteredEntries.map((e) => e.id).toList(), [
          'komikcast',
        ]);
        expect(cubit.state.compatibleUpdates.map((u) => u.entry.id).toList(), [
          'komikcast',
        ]);

        // Even an enabled entry from another manifest is excluded if its ID is
        // already in disabledSourceIds.
        final mirrorEntry = GlobalManifestEntry(
          id: 'manhwanex',
          version: '3.0.0',
          url: 'config/en/manhwanex-config.json',
          checksumSha256: null,
          displayName: 'Manhwanex',
          description: null,
          iconUrl: null,
          enabled: true,
        );
        cubit.openManifestPlan(
          SourceInstallSelectionPlan(
            baseLink: 'https://mirror.example.com/manifest.json',
            manifestUrl: 'https://mirror.example.com/manifest.json',
            entries: [mirrorEntry, enabledEntry],
          ),
          showNsfwContent: true,
        );
        cubit.emit(
          cubit.state.copyWith(
            installedVersions: {'manhwanex': '1.0.0', 'komikcast': '1.0.0'},
          ),
        );
        cubit.toggleUpdatesOnly();
        expect(cubit.state.filteredEntries.map((e) => e.id).toList(), [
          'komikcast',
        ]);
        cubit.toggleEntrySelection('manhwanex');
        expect(cubit.state.selectedIds, isEmpty);
      },
    );
  });
}
