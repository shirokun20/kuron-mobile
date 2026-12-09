import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:nhasixapp/core/services/hls_download_service.dart';
import 'package:nhasixapp/core/utils/storage_settings.dart';
import 'package:nhasixapp/domain/entities/user_preferences.dart';
import 'package:nhasixapp/domain/repositories/user_data_repository.dart';

const _channel = MethodChannel('kuron_native');
const _source = VideoStreamSource(
  id: 'test',
  label: 'Server',
  url: 'https://source.example/playlist',
  kind: VideoStreamKind.hls,
  referer: 'https://source.example/watch',
  headers: {'X-Test': 'test'},
);
const _media = '''
#EXTM3U
#EXT-X-TARGETDURATION:10
#EXTINF:10,
file.ts
#EXT-X-ENDLIST
''';

class _WifiOnlyPreferences implements UserDataRepository {
  const _WifiOnlyPreferences();

  @override
  Future<UserPreferences> getUserPreferences() async =>
      const UserPreferences(wifiOnly: true);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Matcher refused(String code) => throwsA(
  isA<HlsDownloadRefused>().having((error) => error.code, 'code', code),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const service = HlsDownloadService();
  const master = '''
#EXTM3U
#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=1280x720,CODECS="avc1.64001F"
720.m3u8
''';
  late List<MethodCall> calls;
  late Map<String, Object> environment;
  late String firstManifest;

  setUp(() {
    StorageSettings.setCustomRootForTesting(null);
    calls = [];
    firstManifest = master;
    environment = {
      'tempBytes': 5000000,
      'outputBytes': 5000000,
      'sharedVolume': true,
      'cellular': false,
      'metered': false,
    };
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call);
      return switch (call.method) {
        'getHlsDownloadEnvironment' => environment,
        'fetchHlsPlaylist' =>
          call.arguments['url'] == _source.url
              ? {
                  'url': 'https://cdn.example/new/master.m3u8',
                  'playlist': firstManifest,
                }
              : {'url': call.arguments['url'], 'playlist': _media},
        'startHlsDownload' => 'hls_1',
        _ => throw StateError('Unexpected method: ${call.method}'),
      };
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(_channel, null);
    StorageSettings.resetCacheForTesting();
  });

  test(
    'single variant bypasses selection and preserves source request headers',
    () async {
      final options = await service.prepare(_source);
      expect(options.needsQualitySelection, isFalse);
      final quality = options.qualities.single;
      expect(quality.estimatedBytes, 1000000);
      final id = await service.start(
        _source,
        quality,
        fileName: 'video.mp4',
        allowLargeCellular: false,
      );
      expect(id, 'hls_1');
      expect(
        calls.where((call) => call.method == 'fetchHlsPlaylist').last.arguments,
        containsPair('url', 'https://cdn.example/new/720.m3u8'),
      );
      expect(calls.last.arguments, containsPair('referer', _source.referer));
      expect(calls.last.arguments, containsPair('headers', _source.headers));
      expect(calls.last.arguments, containsPair('outputDir', null));
    },
  );

  test(
    'direct media uses its final URI with no extra playlist probe',
    () async {
      firstManifest = _media;
      final options = await service.prepare(_source);
      expect(options.needsQualitySelection, isFalse);
      expect(options.qualities.single.variant.uri.host, 'cdn.example');
      expect(
        calls.where((call) => call.method == 'fetchHlsPlaylist'),
        hasLength(1),
      );
    },
  );

  test(
    'checks custom output capacity and starts in the configured directory',
    () async {
      const custom = '/storage/ABCD-1234/Video';
      StorageSettings.setCustomRootForTesting(custom);
      final quality = (await service.prepare(_source)).qualities.single;
      environment['sharedVolume'] = false;
      environment['outputBytes'] = 999999;
      Future<String> start() => service.start(
        _source,
        quality,
        fileName: 'video.mp4',
        allowLargeCellular: false,
      );
      await expectLater(start(), refused('HLS_SPACE'));
      expect(calls.any((call) => call.method == 'startHlsDownload'), isFalse);

      environment['outputBytes'] = 1000000;
      expect(await start(), 'hls_1');
      expect(
        calls
            .where((call) => call.method == 'getHlsDownloadEnvironment')
            .map((call) => call.arguments['outputDir']),
        everyElement(custom),
      );
      expect(calls.last.arguments, containsPair('outputDir', custom));
    },
  );

  test(
    'refuses early if shared storage cannot hold all three copies',
    () async {
      final quality = (await service.prepare(_source)).qualities.single;
      environment['tempBytes'] = 2999999;
      await expectLater(
        service.start(
          _source,
          quality,
          fileName: 'video.mp4',
          allowLargeCellular: false,
        ),
        refused('HLS_SPACE'),
      );
      expect(calls.any((call) => call.method == 'startHlsDownload'), isFalse);
    },
  );

  test(
    'refuses metered requests when unmetered downloads are enabled',
    () async {
      environment['metered'] = true;
      const wifiOnly = HlsDownloadService(preferences: _WifiOnlyPreferences());
      await expectLater(wifiOnly.prepare(_source), refused('HLS_METERED'));
      expect(calls.map((call) => call.method), ['getHlsDownloadEnvironment']);
    },
  );
}
