import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/core/config/config_models.dart';
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/core/utils/source_config_display_utils.dart';

class _MockRemoteConfigService extends Mock implements RemoteConfigService {}

void main() {
  late _MockRemoteConfigService remoteConfigService;

  setUp(() {
    remoteConfigService = _MockRemoteConfigService();
  });

  test('resolves version from typed config and description from raw meta', () {
    when(() => remoteConfigService.getConfig('ehentai'))
        .thenReturn(SourceConfig(source: 'ehentai', version: '1.4.2'));
    when(() => remoteConfigService.getRawConfig('ehentai')).thenReturn({
      'meta': {'description': 'Mirror with gallery-page resolver'},
    });

    final info = resolveSourceConfigDisplayInfo(
      remoteConfigService: remoteConfigService,
      sourceId: 'ehentai',
    );

    expect(info.version, '1.4.2');
    expect(info.description, 'Mirror with gallery-page resolver');
    expect(info.idWithVersion, 'ehentai • v1.4.2');
  });

  test('falls back to source id when version is unavailable', () {
    when(() => remoteConfigService.getConfig('komiktap')).thenReturn(null);
    when(() => remoteConfigService.getRawConfig('komiktap')).thenReturn({
      'ui': {'description': 'Bundled webtoon source'},
    });

    final info = resolveSourceConfigDisplayInfo(
      remoteConfigService: remoteConfigService,
      sourceId: 'komiktap',
    );

    expect(info.version, isNull);
    expect(info.description, 'Bundled webtoon source');
    expect(info.idWithVersion, 'komiktap');
    expect(info.isEnabled, isTrue);
  });

  test('marks isEnabled false when typed config has enabled false', () {
    when(() => remoteConfigService.getConfig('manhwanex')).thenReturn(
      SourceConfig(source: 'manhwanex', version: '1.0.6', enabled: false),
    );
    when(() => remoteConfigService.getRawConfig('manhwanex')).thenReturn(null);
    when(() => remoteConfigService.manifest).thenReturn(null);

    final info = resolveSourceConfigDisplayInfo(
      remoteConfigService: remoteConfigService,
      sourceId: 'manhwanex',
    );

    expect(info.isEnabled, isFalse);
  });

  test('marks isEnabled false when raw config has enabled false', () {
    when(() => remoteConfigService.getConfig('s2readcom')).thenReturn(null);
    when(() => remoteConfigService.getRawConfig('s2readcom'))
        .thenReturn({'source': 's2readcom', 'enabled': false});
    when(() => remoteConfigService.manifest).thenReturn(null);

    final info = resolveSourceConfigDisplayInfo(
      remoteConfigService: remoteConfigService,
      sourceId: 's2readcom',
    );

    expect(info.isEnabled, isFalse);
  });

  test('marks isEnabled false when saved manifest entry has enabled false', () {
    when(() => remoteConfigService.getConfig('hdoujin')).thenReturn(
      SourceConfig(source: 'hdoujin', version: '1.0.4', enabled: true),
    );
    when(() => remoteConfigService.getRawConfig('hdoujin'))
        .thenReturn({'source': 'hdoujin', 'enabled': true});
    when(() => remoteConfigService.manifest).thenReturn(
      SourceManifest(
        schemaVersion: 2,
        lastUpdated: '2026-12-26T00:00:00Z',
        installableSources: [
          SourceManifestEntry(
            id: 'hdoujin',
            version: '1.0.4',
            url: 'config/global/hdoujin-config.json',
            enabled: false,
          ),
        ],
      ),
    );

    final info = resolveSourceConfigDisplayInfo(
      remoteConfigService: remoteConfigService,
      sourceId: 'hdoujin',
    );

    expect(info.isEnabled, isFalse);
  });

  test(
    'detects requiresBypass from legacy network.cloudflare.bypassEnabled',
    () {
      when(() => remoteConfigService.manifest).thenReturn(null);
      when(() => remoteConfigService.getConfig('legacycf')).thenReturn(
        SourceConfig(source: 'legacycf', version: '1.0.0', enabled: true),
      );
      when(() => remoteConfigService.getRawConfig('legacycf')).thenReturn({
        'source': 'legacycf',
        'network': {
          'cloudflare': {'bypassEnabled': true},
        },
      });

      final info = resolveSourceConfigDisplayInfo(
        remoteConfigService: remoteConfigService,
        sourceId: 'legacycf',
      );

      expect(info.requiresBypass, isTrue);
    },
  );
}
