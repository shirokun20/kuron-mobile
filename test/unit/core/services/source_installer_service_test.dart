import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:logger/logger.dart';
import 'package:nhasixapp/core/config/config_models.dart';
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/core/config/source_loader.dart';
import 'package:nhasixapp/core/config/source_install_metadata.dart';
import 'package:nhasixapp/core/di/webview_session_registry.dart';
import 'package:nhasixapp/core/services/source_installer_service.dart';
import 'package:nhasixapp/domain/value_objects/watch_role.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

class _MemoryStorage implements Storage {
  final Map<String, String> data = {};

  @override
  Future<void> init(bool persistSession, bool ignoreExpires) async {}

  @override
  Future<String?> read(String key) async => data[key];

  @override
  Future<void> write(String key, String value) async {
    data[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    data.remove(key);
  }

  @override
  Future<void> deleteAll(List<String> keys) async {
    for (final key in keys) {
      data.remove(key);
    }
  }
}

typedef _StubHandler = Future<ResponseBody> Function(RequestOptions options);

class _FakeHttpAdapter implements HttpClientAdapter {
  _FakeHttpAdapter(this.handler);

  final _StubHandler handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => handler(options);

  @override
  void close({bool force = false}) {}
}

class _FailingGenericSourceFactory extends GenericSourceFactory {
  _FailingGenericSourceFactory({
    required super.dio,
    required super.logger,
    required this.targetId,
  });

  final String targetId;
  bool shouldFail = false;

  @override
  ContentSource create(Map<String, dynamic> config) {
    if (shouldFail && config['source'] == targetId) {
      throw StateError('Simulated factory failure for $targetId');
    }
    return super.create(config);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');

  Map<String, Object?> entryFor(
    String id, {
    Map<String, Object?>? extraMeta,
    Map<String, Object?>? extraRoot,
  }) => <String, Object?>{
    'id': id,
    'version': '1.0.5',
    'url': 'config/global/$id-config.json',
    'checksum':
        '0a7bc422c8f7aefb1483ace71ff38008c9ca28a1f48034e02eff474af6841145',
    ...?extraRoot,
    'meta': <String, Object?>{
      'displayName': 'Manga18 Club',
      'description': 'Manga18.club reader',
      'iconUrl': 'images/manga18.png',
      ...?extraMeta,
    },
  };

  group('GlobalManifestEntry.fromMap source-ID validation & v2 fields', () {
    test('accepts dotted ID manga18.club', () {
      final entry = GlobalManifestEntry.fromMap(entryFor('manga18.club'));
      expect(entry.id, 'manga18.club');
      expect(entry.version, '1.0.5');
      expect(entry.url, 'config/global/manga18.club-config.json');
    });

    test('accepts previously valid IDs (incl. single char + hyphen)', () {
      for (final id in [
        'a',
        'komikcast',
        'schale-network',
        'doujindesu_v2',
        'manga18.club',
      ]) {
        expect(
          GlobalManifestEntry.fromMap(entryFor(id)).id,
          id,
          reason: 'expected $id to be accepted',
        );
      }
    });

    test('rejects traversal and malformed IDs', () {
      for (final id in [
        '..',
        'a..b',
        'foo..bar',
        '.manga18',
        'manga18.',
        '.',
        'foo/bar',
        '../evil',
        'foo\\bar',
        '',
        '   ',
        'FOO',
        'foo bar',
        '-foo',
        'foo-',
        '_foo',
        'foo_',
      ]) {
        expect(
          () => GlobalManifestEntry.fromMap(entryFor(id)),
          throwsA(isA<FormatException>()),
          reason: 'expected "$id" to be rejected',
        );
      }
    });

    test('parses v2 metadata and normalizes language codes', () {
      final entry = GlobalManifestEntry.fromMap(
        entryFor(
          'aicuncao',
          extraRoot: {
            'minAppVersion': '0.10.0',
            'updatedAt': '2026-12-15T22:03:42+07:00',
          },
          extraMeta: {
            'contentMode': 'stream',
            'language': 'ch',
            'languages': ['ch', 'Indonesian', 'en', 'zh'],
            'exposure': 'mixedAdult',
            'requiredPrimitives': ['pagination.page', 'auth.none'],
            'schemaVersion': '2.0',
          },
        ),
      );

      expect(entry.contentMode, 'stream');
      expect(entry.language, 'zh');
      expect(entry.languages, ['zh', 'id', 'en']);
      expect(entry.effectiveLanguages, ['zh', 'id', 'en']);
      expect(entry.exposure, WatchExposure.mixedAdult);
      expect(entry.requiredPrimitives, ['pagination.page', 'auth.none']);
      expect(entry.schemaVersion, '2.0');
      expect(entry.minAppVersion, '0.10.0');
      expect(entry.updatedAt, '2026-12-15T22:03:42+07:00');
    });

    test('resolvedIconUrl resolves relative paths against manifest and rawBaseUrl', () {
      final relativeEntry = GlobalManifestEntry.fromMap(entryFor('anichin'));
      expect(
        relativeEntry.resolvedIconUrl(
          'https://raw.githubusercontent.com/shirokun20/kuron-extensions/main/manifest.json',
        ),
        'https://raw.githubusercontent.com/shirokun20/kuron-extensions/main/images/manga18.png',
      );
      expect(
        relativeEntry.resolvedIconUrl(
          'https://raw.githubusercontent.com/shirokun20/kuron-extensions/main',
        ),
        'https://raw.githubusercontent.com/shirokun20/kuron-extensions/main/images/manga18.png',
      );
      expect(relativeEntry.resolvedIconUrl(null), isNull);

      final absoluteEntry = GlobalManifestEntry.fromMap(
        entryFor(
          'anichin',
          extraMeta: {'iconUrl': 'https://cdn.example.com/icon.png'},
        ),
      );
      expect(
        absoluteEntry.resolvedIconUrl(null),
        'https://cdn.example.com/icon.png',
      );
    });
  });

  group('SourcePackageManifest.fromMap source-ID validation', () {
    Map<String, Object?> packageFor(String sourceId) => <String, Object?>{
      'schemaVersion': 2,
      'sourceId': sourceId,
      'version': '1.0.5',
      'configPath': 'config/global/$sourceId-config.json',
      'checksumSha256': 'abc',
    };

    test('accepts dotted ID manga18.club', () {
      final manifest = SourcePackageManifest.fromMap(
        packageFor('manga18.club'),
      );
      expect(manifest.sourceId, 'manga18.club');
      expect(manifest.configPath, 'config/global/manga18.club-config.json');
    });

    test('rejects traversal IDs', () {
      for (final id in ['..', 'a..b', '.foo', 'foo.', 'foo/bar']) {
        expect(
          () => SourcePackageManifest.fromMap(packageFor(id)),
          throwsA(isA<FormatException>()),
          reason: 'expected "$id" to be rejected',
        );
      }
    });
  });

  group('SourceInstallMetadata serialization', () {
    test('roundtrips all provenance fields via JSON', () {
      const meta = SourceInstallMetadata(
        sourceId: 'anichin',
        installedVersion: '1.0.5',
        manifestUrl: 'https://example.com/manifest.json',
        configUrl: 'https://example.com/config/id/anichin-config.json',
        checksumSha256: 'deadbeef',
        originType: 'manifest',
        languages: ['id', 'en'],
        contentType: 'anime',
        contentMode: 'stream',
        safetyRating: 'sfw',
        updatedAt: '2026-12-15T12:00:00Z',
      );

      final decoded = SourceInstallMetadata.fromJson(meta.toJson());
      expect(decoded, meta);
    });
  });

  group(
    'SourceInstallerService provenance, validation, rollback & concurrency',
    () {
      late Directory tempDir;
      late Logger logger;

      setUp(() async {
        SharedPreferences.setMockInitialValues(<String, Object>{});
        tempDir = await Directory.systemTemp.createTemp(
          'source-installer-test',
        );
        logger = Logger(level: Level.off);

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(pathProviderChannel, (call) async {
              return switch (call.method) {
                'getApplicationDocumentsDirectory' => tempDir.path,
                'getTemporaryDirectory' => tempDir.path,
                _ => tempDir.path,
              };
            });
      });

      tearDown(() async {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(pathProviderChannel, null);
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      SourceInstallerService buildService({
        required Dio dio,
        required RemoteConfigService remoteConfig,
        required ContentSourceRegistry registry,
        WebViewSessionRegistry? sessionRegistry,
        GenericSourceFactory? genericFactoryOverride,
        String? appVersion,
      }) {
        final genericFactory =
            genericFactoryOverride ??
            GenericSourceFactory(dio: dio, logger: logger);
        final resolver = SourceFactoryResolver(
          factories: const [],
          defaultFactory: genericFactory,
        );
        return SourceInstallerService(
          dio: dio,
          remoteConfig: remoteConfig,
          registry: registry,
          resolver: resolver,
          genericFactory: genericFactory,
          logger: logger,
          sessionRegistry: sessionRegistry,
          cookieJarFactory: (_) => PersistCookieJar(storage: _MemoryStorage()),
          appVersion: appVersion,
        );
      }

      String sampleConfigJson(
        String id,
        String version, {
        String baseUrl = 'https://example.com',
        bool requiresBypass = false,
      }) => jsonEncode({
        'source': id,
        'version': version,
        'baseUrl': baseUrl,
        'network': {'requiresBypass': requiresBypass},
        'scraper': {
          'enabled': true,
          'urlPatterns': {'home': '/'},
          'selectors': <String, dynamic>{},
        },
        'ui': {'displayName': id, 'iconPath': 'images/$id.png'},
      });

      test('persists provenance sidecar, synthesizes legacy, and cleans up metadata + icon on uninstall', () async {
        final dio = Dio();
        final remoteConfig = RemoteConfigService(dio: dio, logger: logger);
        final registry = ContentSourceRegistry();
        final sessionRegistry = WebViewSessionRegistry(
          configService: remoteConfig,
          dio: dio,
          logger: logger,
          cookieJarFactory: (_) => PersistCookieJar(storage: _MemoryStorage()),
        );
        final installer = buildService(
          dio: dio,
          remoteConfig: remoteConfig,
          registry: registry,
          sessionRegistry: sessionRegistry,
        );

        // Simulate legacy source installed prior to sidecar persistence.
        await remoteConfig.applySourceConfigFromJson(
          sourceId: 'legacy-src',
          rawJson: sampleConfigJson('legacy-src', '0.9.0'),
        );
        await remoteConfig.markSourceInstalled('legacy-src');

        final initialMeta = await installer.loadInstallMetadataMap();
        expect(initialMeta['legacy-src']?.originType, 'legacy');
        expect(initialMeta['legacy-src']?.manifestUrl, isNull);
        expect(initialMeta['legacy-src']?.installedVersion, '0.9.0');

        // Install source with full manifest provenance and cached icon file.
        final iconDir = Directory(p.join(tempDir.path, 'source_icons'));
        await iconDir.create(recursive: true);
        final iconFile = File(p.join(iconDir.path, 'komikcast.png'));
        await iconFile.writeAsBytes([1, 2, 3, 4]);

        final configRaw = sampleConfigJson(
          'komikcast',
          '1.2.0',
          requiresBypass: true,
        );
        final result = await installer.installCandidates([
          SourceInstallCandidate(
            sourceId: 'komikcast',
            version: '1.2.0',
            displayName: 'Komikcast',
            description: 'ID reader',
            rawJson: configRaw,
            isVerified: true,
            manifestUrl: 'https://repo-a.example/manifest.json',
            configUrl: 'https://repo-a.example/config/id/komikcast-config.json',
            checksumSha256: 'abc123',
            originType: 'manifest',
            languages: const ['id'],
            contentType: 'manga',
            contentMode: 'read',
            safetyRating: 'sfw',
          ),
        ], sourceLabel: 'link');

        expect(result.isAllSuccess, isTrue);
        // Provision bypass session so we can assert invalidation on update & uninstall.
        final firstSession = sessionRegistry.get('komikcast');
        expect(firstSession, isNotNull);

        final loaded = await installer.loadInstallMetadataMap();
        expect(
          loaded['komikcast']?.manifestUrl,
          'https://repo-a.example/manifest.json',
        );
        expect(loaded['komikcast']?.originType, 'manifest');
        expect(loaded['komikcast']?.contentMode, 'read');
        expect(loaded['komikcast']?.languages, ['id']);

        // Origin conflict check against a different manifestUrl.
        final conflicts = await installer.detectOriginConflicts([
          (
            sourceId: 'komikcast',
            manifestUrl: 'https://repo-b.example/manifest.json',
          ),
          (
            sourceId: 'legacy-src',
            manifestUrl: 'https://repo-b.example/manifest.json',
          ),
        ]);
        expect(conflicts, hasLength(1));
        expect(conflicts.single.sourceId, 'komikcast');

        // Re-register invalidates stale WebViewSessionRegistry entry.
        await installer.registerSourceInRegistry('komikcast');
        final secondSession = sessionRegistry.get('komikcast');
        expect(identical(firstSession, secondSession), isFalse);

        // Uninstall removes config, sidecar metadata entry, cached icon, and invalidates session.
        await installer.uninstallSource('komikcast');
        expect(await iconFile.exists(), isFalse);
        final afterUninstall = await installer.loadInstallMetadataMap();
        expect(afterUninstall.containsKey('komikcast'), isFalse);
        expect(sessionRegistry.get('komikcast'), isNull);
      });

      test('validates JSON/source/SHA-256 pre-write and rolls back on registerSourceInRegistry failure', () async {
        final dio = Dio();
        final remoteConfig = RemoteConfigService(dio: dio, logger: logger);
        final registry = ContentSourceRegistry();
        final failingFactory = _FailingGenericSourceFactory(
          dio: dio,
          logger: logger,
          targetId: 'badsource',
        );
        final installer = buildService(
          dio: dio,
          remoteConfig: remoteConfig,
          registry: registry,
          genericFactoryOverride: failingFactory,
        );

        // 1. Pre-write validation failures (no file written).
        final mismatchRes = await installer.installCandidates([
          SourceInstallCandidate(
            sourceId: 'badsource',
            version: '1.0.0',
            displayName: null,
            description: null,
            rawJson: sampleConfigJson('other', '1.0.0'),
            isVerified: false,
          ),
        ], sourceLabel: 'link');
        expect(mismatchRes.hasFailures, isTrue);
        expect(remoteConfig.getRawConfig('badsource'), isNull);

        final shaMismatchRes = await installer.installCandidates([
          SourceInstallCandidate(
            sourceId: 'badsource',
            version: '1.0.0',
            displayName: null,
            description: null,
            rawJson: sampleConfigJson('badsource', '1.0.0'),
            isVerified: false,
            expectedRawSha256: '0000000000000000',
          ),
        ], sourceLabel: 'link');
        expect(shaMismatchRes.hasFailures, isTrue);
        expect(remoteConfig.getRawConfig('badsource'), isNull);

        // 2. Install healthy v1.0.0 first.
        final v1Json = sampleConfigJson('badsource', '1.0.0');
        final v1Sha = sha256.convert(utf8.encode(v1Json)).toString();
        final v1Res = await installer.installCandidates([
          SourceInstallCandidate(
            sourceId: 'badsource',
            version: '1.0.0',
            displayName: 'Bad Source',
            description: null,
            rawJson: v1Json,
            isVerified: true,
            expectedRawSha256: v1Sha,
            manifestUrl: 'https://origin-v1.example/manifest.json',
          ),
        ], sourceLabel: 'link');
        expect(v1Res.isAllSuccess, isTrue);
        expect(remoteConfig.getInstalledVersion('badsource'), '1.0.0');

        // 3. Simulate registerSourceInRegistry failure during v2.0.0 update -> rolls back to v1.0.0!
        failingFactory.shouldFail = true;
        final v2Res = await installer.installCandidates([
          SourceInstallCandidate(
            sourceId: 'badsource',
            version: '2.0.0',
            displayName: 'Bad Source',
            description: null,
            rawJson: sampleConfigJson('badsource', '2.0.0'),
            isVerified: true,
            manifestUrl: 'https://origin-v2.example/manifest.json',
          ),
        ], sourceLabel: 'link');

        expect(v2Res.hasFailures, isTrue);
        expect(remoteConfig.getInstalledVersion('badsource'), '1.0.0');
        final rolledBackMeta = await installer.loadInstallMetadataMap();
        expect(
          rolledBackMeta['badsource']?.manifestUrl,
          'https://origin-v1.example/manifest.json',
        );
      });

      test('bounds concurrent downloads in fetchSelectedLinkCandidates and checks updates from saved_manifest_urls', () async {
        var inFlight = 0;
        var peakInFlight = 0;

        final manifestBody = jsonEncode({
          'schemaVersion': 2,
          'lastUpdated': '2026-12-15T00:00:00Z',
          'manifestUrl': 'https://cdn.example.com/manifest.json',
          'rawBaseUrl': 'https://cdn.example.com/raw',
          'installableSources': [
            for (var i = 0; i < 10; i++)
              {
                'id': 'src$i',
                'version': '2.0.0',
                'url': 'config/en/src$i-config.json',
                'meta': {
                  'displayName': 'Source $i',
                  'contentMode': 'read',
                  'exposure': 'sfw',
                  'languages': ['en'],
                },
                if (i == 9) 'minAppVersion': '99.0.0',
              },
          ],
        });

        final dio = Dio();
        dio.httpClientAdapter = _FakeHttpAdapter((options) async {
          inFlight++;
          if (inFlight > peakInFlight) peakInFlight = inFlight;
          await Future<void>.delayed(const Duration(milliseconds: 15));
          inFlight--;

          final url = options.uri.toString();
          if (url == 'https://cdn.example.com/manifest.json') {
            return ResponseBody.fromString(
              manifestBody,
              200,
              headers: {
                Headers.contentTypeHeader: ['application/json'],
              },
            );
          }
          final match = RegExp(r'src(\d+)-config\.json$').firstMatch(url);
          if (match != null) {
            final id = 'src${match.group(1)}';
            return ResponseBody.fromString(
              sampleConfigJson(id, '2.0.0'),
              200,
              headers: {
                Headers.contentTypeHeader: ['application/json'],
              },
            );
          }
          return ResponseBody.fromString('', 404);
        });

        final remoteConfig = RemoteConfigService(dio: dio, logger: logger);
        final registry = ContentSourceRegistry();
        final installer = buildService(
          dio: dio,
          remoteConfig: remoteConfig,
          registry: registry,
          appVersion: '0.11.0',
        );

        final plan = await installer.inspectLink(
          'https://cdn.example.com/manifest.json',
        );
        expect(plan, isA<SourceInstallSelectionPlan>());
        final selectionPlan = plan as SourceInstallSelectionPlan;
        expect(selectionPlan.rawBaseUrl, 'https://cdn.example.com/raw');
        expect(
          await installer.getSavedManifestUrls(),
          contains('https://cdn.example.com/manifest.json'),
        );

        // Fetch all 10 candidates with default bounded concurrency (<= 5).
        final candidates = await installer.resolveSelection(
          selectionPlan,
          selectionPlan.entries,
        );
        expect(candidates, hasLength(10));
        expect(peakInFlight, lessThanOrEqualTo(5));
        expect(peakInFlight, greaterThan(1));

        // Install src0 and src9 at v1.0.0, then check updates via saved_manifest_urls.
        await installer.installCandidates([
          SourceInstallCandidate(
            sourceId: 'src0',
            version: '1.0.0',
            displayName: 'Source 0',
            description: null,
            rawJson: sampleConfigJson('src0', '1.0.0'),
            isVerified: true,
          ),
          SourceInstallCandidate(
            sourceId: 'src9',
            version: '1.0.0',
            displayName: 'Source 9',
            description: null,
            rawJson: sampleConfigJson('src9', '1.0.0'),
            isVerified: true,
          ),
        ], sourceLabel: 'test');

        final checkOutcome = await installer.checkUpdatesFromSavedManifests();
        expect(checkOutcome.checkedManifestCount, 1);
        expect(checkOutcome.updates.keys, containsAll(['src0', 'src9']));
        expect(checkOutcome.updates['src0']!.isCompatible, isTrue);
        expect(checkOutcome.updates['src9']!.isCompatible, isFalse);

        // Batch update compatible candidate (src0 -> 2.0.0).
        final updateResult = await installer.updateBatch([
          checkOutcome.updates['src0']!,
        ]);
        expect(updateResult.isAllSuccess, isTrue);
        expect(remoteConfig.getInstalledVersion('src0'), '2.0.0');
      });

      test(
        'GlobalManifestEntry parses enabled flag and toJson round-trips',
        () {
          final omitted = GlobalManifestEntry.fromMap(entryFor('komikcast'));
          expect(omitted.enabled, isTrue);
          expect(omitted.toJson()['enabled'], isTrue);

          final explicitTrue = GlobalManifestEntry.fromMap(
            entryFor('komikcast', extraRoot: {'enabled': true}),
          );
          expect(explicitTrue.enabled, isTrue);

          final rootFalse = GlobalManifestEntry.fromMap(
            entryFor('manhwanex', extraRoot: {'enabled': false}),
          );
          expect(rootFalse.enabled, isFalse);
          expect(rootFalse.toJson()['enabled'], isFalse);

          final metaFalse = GlobalManifestEntry.fromMap(
            entryFor('manhwanex', extraMeta: {'enabled': false}),
          );
          expect(metaFalse.enabled, isFalse);
          expect(metaFalse.toJson()['enabled'], isFalse);
        },
      );

      test('checkUpdatesFromSavedManifests flags disabled installed sources even when version is unchanged', () async {
        SharedPreferences.setMockInitialValues(<String, Object>{
          'saved_manifest_urls': ['https://cdn.example.com/manifest.json'],
        });

        final dio = Dio();
        dio.httpClientAdapter = _FakeHttpAdapter((options) async {
          final url = options.uri.toString();
          if (url == 'https://cdn.example.com/manifest.json') {
            return ResponseBody.fromString(
              jsonEncode({
                'schemaVersion': 2,
                'manifestUrl': 'https://cdn.example.com/manifest.json',
                'rawBaseUrl': 'https://cdn.example.com/raw',
                'installableSources': [
                  {
                    'id': 'manhwanex',
                    'version': '1.0.5',
                    'url': 'config/en/manhwanex-config.json',
                    'enabled': false,
                  },
                  {
                    'id': 's2readcom',
                    'version': '2.0.0',
                    'url': 'config/en/s2readcom-config.json',
                    'enabled': false,
                  },
                  {
                    'id': 'komikcast',
                    'version': '1.2.0',
                    'url': 'config/id/komikcast-config.json',
                  },
                ],
              }),
              200,
              headers: {
                Headers.contentTypeHeader: ['application/json'],
              },
            );
          }
          return ResponseBody.fromString('', 404);
        });

        final remoteConfig = RemoteConfigService(dio: dio, logger: logger);
        final registry = ContentSourceRegistry();
        final installer = buildService(
          dio: dio,
          remoteConfig: remoteConfig,
          registry: registry,
          appVersion: '0.11.0',
        );

        await installer.installCandidates([
          SourceInstallCandidate(
            sourceId: 'manhwanex',
            version: '1.0.5',
            displayName: 'Manhwanex',
            description: null,
            rawJson: sampleConfigJson('manhwanex', '1.0.5'),
            isVerified: true,
          ),
          SourceInstallCandidate(
            sourceId: 's2readcom',
            version: '1.0.0',
            displayName: 'S2Read',
            description: null,
            rawJson: sampleConfigJson('s2readcom', '1.0.0'),
            isVerified: true,
          ),
          SourceInstallCandidate(
            sourceId: 'komikcast',
            version: '1.0.0',
            displayName: 'Komikcast',
            description: null,
            rawJson: sampleConfigJson('komikcast', '1.0.0'),
            isVerified: true,
          ),
        ], sourceLabel: 'test');

        final outcome = await installer.checkUpdatesFromSavedManifests();
        expect(outcome.disabledIds, {'manhwanex', 's2readcom'});
        expect(outcome.updates.keys, ['komikcast']);
      });

      test('SourceLoader.applyManifest keeps disabled source registered and tracks it', () {
        final dio = Dio();
        final remoteConfig = _FixedManifestRemoteConfig(
          dio: dio,
          logger: logger,
          fixedManifest: SourceManifest(
            schemaVersion: 2,
            lastUpdated: '2026-12-26T00:00:00Z',
            installableSources: [
              SourceManifestEntry(
                id: 'manhwanex',
                version: '1.0.6',
                url: 'config/en/manhwanex-config.json',
                enabled: false,
              ),
            ],
          ),
        );
        final registry = ContentSourceRegistry();
        final genericFactory = GenericSourceFactory(dio: dio, logger: logger);
        final configMap = jsonDecode(
          sampleConfigJson('manhwanex', '1.0.6'),
        ) as Map<String, dynamic>;
        registry.register(genericFactory.create(configMap));

        final loader = SourceLoader(
          configService: remoteConfig,
          logger: logger,
        );
        loader.applyManifest(registry);

        expect(registry.hasSource('manhwanex'), isTrue);
        expect(loader.isDisabled('manhwanex'), isTrue);
      });
    },
  );
}

class _FixedManifestRemoteConfig extends RemoteConfigService {
  _FixedManifestRemoteConfig({
    required super.dio,
    required super.logger,
    required this.fixedManifest,
  });

  final SourceManifest fixedManifest;

  @override
  SourceManifest? get manifest => fixedManifest;
}
