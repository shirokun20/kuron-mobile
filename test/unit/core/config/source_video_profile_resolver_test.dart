import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:nhasixapp/core/config/config_models.dart';
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/core/config/source_video_profile_resolver.dart';
import 'package:nhasixapp/domain/value_objects/source_video_layout.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');

  late Directory tempDir;
  late RemoteConfigService remoteConfigService;
  late SourceVideoProfileResolver resolver;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    tempDir = await Directory.systemTemp.createTemp('video-profile-resolver');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, (call) async {
          return tempDir.path;
        });

    remoteConfigService = RemoteConfigService(
      dio: Dio(),
      logger: Logger(level: Level.off),
    );
    resolver = SourceVideoProfileResolver(
      remoteConfigService: remoteConfigService,
    );
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, null);
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('SourceVideoLayout', () {
    test('isVideo is false for none and true for poster/tube', () {
      expect(SourceVideoLayout.none.isVideo, isFalse);
      expect(SourceVideoLayout.poster.isVideo, isTrue);
      expect(SourceVideoLayout.tube.isVideo, isTrue);
    });

    test('tryParse handles valid, padded, invalid, and non-string values', () {
      expect(SourceVideoLayout.tryParse('none'), SourceVideoLayout.none);
      expect(SourceVideoLayout.tryParse('POSTER'), SourceVideoLayout.poster);
      expect(SourceVideoLayout.tryParse(' tube '), SourceVideoLayout.tube);
      expect(SourceVideoLayout.tryParse('vertical'), isNull);
      expect(SourceVideoLayout.tryParse(''), isNull);
      expect(SourceVideoLayout.tryParse(null), isNull);
      expect(SourceVideoLayout.tryParse(123), isNull);
      expect(SourceVideoLayout.tryParse(true), isNull);
      expect(SourceVideoLayout.tryParse(<String>['tube']), isNull);
      expect(SourceVideoLayout.tryParse(<String, Object?>{}), isNull);
    });
  });

  group('Config model decoding for videoLayout', () {
    test('UiConfig decodes valid, absent, unknown, and wrong-type values', () {
      final valid = UiConfig.fromJson(<String, dynamic>{
        'displayName': 'Test',
        'iconPath': 'icon.png',
        'videoLayout': 'tube',
      });
      expect(valid.videoLayout, SourceVideoLayout.tube);

      final absent = UiConfig.fromJson(<String, dynamic>{
        'displayName': 'Test',
        'iconPath': 'icon.png',
      });
      expect(absent.videoLayout, isNull);

      for (final bad in <Object?>['vertical', 42, true, <Object>[], <String, Object>{}]) {
        final decoded = UiConfig.fromJson(<String, dynamic>{
          'displayName': 'Test',
          'iconPath': 'icon.png',
          'videoLayout': bad,
        });
        expect(decoded.videoLayout, isNull, reason: 'bad value: $bad');
      }
    });

    test('SourceManifestMeta decodes valid, absent, unknown, and wrong-type values', () {
      final valid = SourceManifestMeta.fromJson(<String, dynamic>{
        'displayName': 'Test',
        'videoLayout': 'poster',
      });
      expect(valid.videoLayout, SourceVideoLayout.poster);

      final absent = SourceManifestMeta.fromJson(<String, dynamic>{
        'displayName': 'Test',
      });
      expect(absent.videoLayout, isNull);

      for (final bad in <Object?>['portrait', 99, false, <Object>[], <String, Object>{}]) {
        final decoded = SourceManifestMeta.fromJson(<String, dynamic>{
          'displayName': 'Test',
          'videoLayout': bad,
        });
        expect(decoded.videoLayout, isNull, reason: 'bad value: $bad');
      }
    });
  });

  group('SourceVideoProfileResolver precedence', () {
    test('explicit local ui.videoLayout wins over manifest and legacy anime', () async {
      await remoteConfigService.applySourceConfigFromJson(
        sourceId: 'lk21',
        rawJson: jsonEncode(<String, dynamic>{
          'source': 'lk21',
          'version': '1.0.0',
          'ui': <String, dynamic>{
            'displayName': 'LK21',
            'iconPath': 'icon.png',
            'videoLayout': 'none',
          },
        }),
        sourceLabel: 'test',
      );

      expect(resolver.layoutFor('lk21'), SourceVideoLayout.none);
      expect(resolver.isVideoSource('lk21'), isFalse);
    });

    test('explicit ui.videoLayout tube/poster works and updates on re-register', () {
      remoteConfigService.registerSourceConfig('custom_vid', <String, dynamic>{
        'source': 'custom_vid',
        'version': '1.0.0',
        'ui': <String, dynamic>{
          'displayName': 'Custom',
          'iconPath': 'icon.png',
          'videoLayout': 'poster',
        },
      });
      expect(resolver.layoutFor('custom_vid'), SourceVideoLayout.poster);

      remoteConfigService.registerSourceConfig('custom_vid', <String, dynamic>{
        'source': 'custom_vid',
        'version': '1.0.1',
        'ui': <String, dynamic>{
          'displayName': 'Custom',
          'iconPath': 'icon.png',
          'videoLayout': 'tube',
        },
      });
      expect(resolver.layoutFor('custom_vid'), SourceVideoLayout.tube);
    });

    test('invalid ui.videoLayout falls back to legacy/hanime/none', () {
      remoteConfigService.registerSourceConfig('hanime', <String, dynamic>{
        'source': 'hanime',
        'version': '1.0.0',
        'ui': <String, dynamic>{
          'displayName': 'Hanime',
          'iconPath': 'icon.png',
          'videoLayout': 'invalid_value',
        },
        'adapterConfig': <String, dynamic>{
          'mode': 'hanime_catalog_v11',
        },
      });

      expect(resolver.layoutFor('hanime'), SourceVideoLayout.tube);
    });

    test('legacy hanime_catalog_v11 resolves to tube without videoLayout', () {
      remoteConfigService.registerSourceConfig('hanime_legacy', <String, dynamic>{
        'source': 'hanime_legacy',
        'version': '1.0.0',
        'adapterConfig': <String, dynamic>{
          'mode': 'hanime_catalog_v11',
        },
      });

      expect(resolver.layoutFor('hanime_legacy'), SourceVideoLayout.tube);
    });

    test('mixed sources with reader.video only resolve to none', () {
      for (final mixedId in const ['mangadistrict', 'cosplaytele', 'mitaku']) {
        remoteConfigService.registerSourceConfig(mixedId, <String, dynamic>{
          'source': mixedId,
          'version': '1.0.0',
          'reader': <String, dynamic>{
            'video': <String, dynamic>{'enabled': true},
          },
        });
        expect(
          resolver.layoutFor(mixedId),
          SourceVideoLayout.none,
          reason: '$mixedId is mixed image/video and must stay none',
        );
      }
    });

    test('all 40 audited legacy anime source IDs resolve to poster offline', () {
      expect(SourceVideoProfileResolver.legacyAnimeSourceIds.length, 40);
      for (final id in SourceVideoProfileResolver.legacyAnimeSourceIds) {
        expect(
          resolver.layoutFor(id),
          SourceVideoLayout.poster,
          reason: 'legacy anime source $id must default to poster offline',
        );
      }
    });

    test('unknown source resolves to none', () {
      expect(resolver.layoutFor('unknown_new_source'), SourceVideoLayout.none);
      expect(resolver.layoutFor(''), SourceVideoLayout.none);
    });
  });
}
