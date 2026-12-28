// Item 318 (Mitaku): ReaderCubit._backgroundSeedBypassCaches must seed
// registry-provisioned bypass sessions (WebViewSessionRegistry.get), not
// only legacy cf_<sourceId>-named adapters. Registry-only sources such
// as Mitaku previously never got their image header caches seeded on
// reader open, so the first grid/reader images went out without the
// persisted cf_clearance + WebView UA.
import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_special/kuron_special.dart';
import 'package:logger/logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/core/config/config_models.dart';
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/core/di/webview_session_registry.dart';
import 'package:nhasixapp/core/services/image_metadata_service.dart';
import 'package:nhasixapp/core/utils/offline_content_manager.dart';
import 'package:nhasixapp/domain/repositories/reader_repository.dart';
import 'package:nhasixapp/domain/repositories/reader_settings_repository.dart';
import 'package:nhasixapp/domain/usecases/content/get_chapter_images_usecase.dart';
import 'package:nhasixapp/domain/usecases/content/get_content_detail_usecase.dart';
import 'package:nhasixapp/domain/usecases/history/add_to_history_usecase.dart';
import 'package:nhasixapp/domain/usecases/reader/clear_all_reader_positions_usecase.dart';
import 'package:nhasixapp/domain/usecases/reader/get_reader_position_usecase.dart';
import 'package:nhasixapp/domain/usecases/reader/get_reader_settings_usecase.dart';
import 'package:nhasixapp/domain/usecases/reader/save_reader_position_usecase.dart';
import 'package:nhasixapp/domain/usecases/reader/save_reader_settings_usecase.dart';
import 'package:nhasixapp/presentation/cubits/network/network_cubit.dart';
import 'package:nhasixapp/presentation/reader/state/reader_cubit.dart';

class _MockRemoteConfigService extends Mock implements RemoteConfigService {}

class _MockSourceConfig extends Mock implements SourceConfig {}

class _MockAdapter extends Mock implements WebViewSessionAdapter {}

class _MockRegistry extends Mock implements WebViewSessionRegistry {}

class _MockGetContentDetailUseCase extends Mock
    implements GetContentDetailUseCase {}

class _MockGetChapterImagesUseCase extends Mock
    implements GetChapterImagesUseCase {}

class _MockAddToHistoryUseCase extends Mock implements AddToHistoryUseCase {}

class _MockGetReaderSettingsUseCase extends Mock
    implements GetReaderSettingsUseCase {}

class _MockSaveReaderSettingsUseCase extends Mock
    implements SaveReaderSettingsUseCase {}

class _MockSaveReaderPositionUseCase extends Mock
    implements SaveReaderPositionUseCase {}

class _MockClearAllReaderPositionsUseCase extends Mock
    implements ClearAllReaderPositionsUseCase {}

class _MockGetReaderPositionUseCase extends Mock
    implements GetReaderPositionUseCase {}

class _MockReaderSettingsRepository extends Mock
    implements ReaderSettingsEntityRepository {}

class _MockReaderRepository extends Mock implements ReaderRepository {}

class _MockOfflineContentManager extends Mock
    implements OfflineContentManager {}

class _MockNetworkCubit extends Mock implements NetworkCubit {}

class _MockImageMetadataService extends Mock implements ImageMetadataService {}

class _MockContentSourceRegistry extends Mock
    implements ContentSourceRegistry {}

class _CountingAdapter {
  _CountingAdapter(this.mock);

  final _MockAdapter mock;
  int seedCalls = 0;

  WebViewSessionAdapter get adapter => mock;
}

void main() {
  // ReaderCubit.close() touches WakelockPlus (platform channel).
  TestWidgetsFlutterBinding.ensureInitialized();

  group('seedBypassHeaderCaches (ReaderCubit background seeding)', () {
    late _MockRemoteConfigService configService;
    final configs = <String, _MockSourceConfig>{};
    final raws = <String, Map<String, dynamic>?>{};

    _MockSourceConfig cfgFor(String sourceId) {
      final cfg = configs.putIfAbsent(sourceId, () {
        final c = _MockSourceConfig();
        when(() => c.source).thenReturn(sourceId);
        return c;
      });
      return cfg;
    }

    _CountingAdapter countingAdapter() {
      final mock = _MockAdapter();
      final counting = _CountingAdapter(mock);
      when(() => mock.seedBypassHeaderCacheFromJar()).thenAnswer((_) async {
        counting.seedCalls++;
      });
      return counting;
    }

    setUp(() {
      configService = _MockRemoteConfigService();
      configs.clear();
      raws.clear();
    });

    void stubConfigs() {
      when(() => configService.getAllSourceConfigs())
          .thenReturn(configs.values.toList());
      when(() => configService.getRawConfig(any())).thenAnswer(
        (invocation) => raws[invocation.positionalArguments.first as String],
      );
    }

    test('registry-only source (Mitaku shape) is seeded via the registry '
        'resolver when no legacy cf_<id> adapter exists', () async {
      cfgFor('mitaku');
      raws['mitaku'] = {
        'network': {'requiresBypass': true},
      };
      stubConfigs();
      final mitaku = countingAdapter();
      final registryCalls = <String>[];

      await seedBypassHeaderCaches(
        configService: configService,
        legacyAdapterFor: (_) => null,
        registryAdapterFor: (sourceId) {
          registryCalls.add(sourceId);
          return sourceId == 'mitaku' ? mitaku.adapter : null;
        },
      );

      expect(registryCalls, ['mitaku']);
      expect(mitaku.seedCalls, 1);
    });

    test('legacy cf_<id> adapter wins and the registry is not consulted '
        '(custom cookieJarKey sessions must not be re-provisioned)', () async {
      cfgFor('hentairead');
      raws['hentairead'] = {
        'network': {
          'cloudflare': {'bypassEnabled': true},
        },
      };
      stubConfigs();
      final legacy = countingAdapter();
      final registryCalls = <String>[];

      await seedBypassHeaderCaches(
        configService: configService,
        legacyAdapterFor: (sourceId) =>
            sourceId == 'hentairead' ? legacy.adapter : null,
        registryAdapterFor: (sourceId) {
          registryCalls.add(sourceId);
          return countingAdapter().adapter;
        },
      );

      expect(registryCalls, isEmpty);
      expect(legacy.seedCalls, 1);
    });

    test('non-bypass sources are skipped without touching either resolver, '
        'and an adapter shared by two sources is seeded once', () async {
      cfgFor('plain-not-bypass');
      cfgFor('alias-a');
      cfgFor('alias-b');
      raws['plain-not-bypass'] = {'network': <String, dynamic>{}};
      raws['alias-a'] = {
        'network': {'requiresBypass': true},
      };
      raws['alias-b'] = {
        'network': {'requiresBypass': true},
      };
      stubConfigs();
      final shared = countingAdapter();
      final resolved = <String>[];

      await seedBypassHeaderCaches(
        configService: configService,
        legacyAdapterFor: (sourceId) {
          resolved.add(sourceId);
          return null;
        },
        registryAdapterFor: (sourceId) {
          resolved.add(sourceId);
          return shared.adapter;
        },
      );

      expect(resolved, isNot(contains('plain-not-bypass')));
      expect(shared.seedCalls, 1);
    });

    test(
      'ReaderCubit wiring: background seed resolves Mitaku through the '
      'injected registry (actual _backgroundSeedBypassCaches path)',
      () async {
        cfgFor('mitaku');
        raws['mitaku'] = {
          'network': {'requiresBypass': true},
        };
        stubConfigs();
        final mitaku = countingAdapter();
        final registry = _MockRegistry();
        when(() => registry.get('mitaku')).thenReturn(mitaku.adapter);

        final cubit = ReaderCubit(
          getContentDetailUseCase: _MockGetContentDetailUseCase(),
          getChapterImagesUseCase: _MockGetChapterImagesUseCase(),
          addToHistoryUseCase: _MockAddToHistoryUseCase(),
          getReaderSettingsUseCase: _MockGetReaderSettingsUseCase(),
          saveReaderSettingsUseCase: _MockSaveReaderSettingsUseCase(),
          saveReaderPositionUseCase: _MockSaveReaderPositionUseCase(),
          clearAllReaderPositionsUseCase: _MockClearAllReaderPositionsUseCase(),
          getReaderPositionUseCase: _MockGetReaderPositionUseCase(),
          readerSettingsEntityRepository: _MockReaderSettingsRepository(),
          readerRepository: _MockReaderRepository(),
          offlineContentManager: _MockOfflineContentManager(),
          networkCubit: _MockNetworkCubit(),
          imageMetadataService: _MockImageMetadataService(),
          httpClient: Dio(),
          contentSourceRegistry: _MockContentSourceRegistry(),
          ehentaiCookieJar: PersistCookieJar(),
          remoteConfigService: configService,
          webViewSessionRegistry: registry,
          logger: Logger(printer: SimplePrinter(printTime: false)),
        );
        // No cubit.close(): it hits the WakelockPlus platform channel,
        // which this seam test does not exercise.

        await cubit.backgroundSeedBypassCachesForTest();

        verify(() => registry.get('mitaku')).called(1);
        expect(mitaku.seedCalls, 1);
      },
    );

    test(
      'a throwing resolver for one source does not starve the rest',
      () async {
        cfgFor('broken');
        cfgFor('mitaku');
        raws['broken'] = {
          'network': {'requiresBypass': true},
        };
        raws['mitaku'] = {
          'network': {'requiresBypass': true},
        };
        stubConfigs();
        final mitaku = countingAdapter();

        await seedBypassHeaderCaches(
          configService: configService,
          legacyAdapterFor: (_) => null,
          registryAdapterFor: (sourceId) {
            if (sourceId == 'broken') throw StateError('boom');
            return mitaku.adapter;
          },
        );

        expect(mitaku.seedCalls, 1);
      },
    );
  });
}
