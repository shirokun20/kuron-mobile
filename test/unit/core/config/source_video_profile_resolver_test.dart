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
import 'package:nhasixapp/domain/value_objects/watch_role.dart';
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

  group('WebPlayerConfig bypass UA precedence (Item #242 Fix A)', () {
    const configUa =
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
    const bypassUa =
        'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';

    Map<String, dynamic> raw({required bool bypass}) => <String, dynamic>{
      'baseUrl': 'https://supjav.example/',
      'network': <String, dynamic>{
        'requiresBypass': bypass,
        'headers': <String, dynamic>{
          'User-Agent': configUa,
          'Referer': 'https://supjav.example/',
        },
      },
    };

    test('bypass + stored bypass UA: bypass UA wins, config UA replaced', () {
      final cfg = WebPlayerConfig.fromRawConfig(
        raw(bypass: true),
        bypassUserAgent: bypassUa,
      );
      expect(cfg.requiresBypass, isTrue);
      expect(cfg.bypassUserAgent, bypassUa);
      expect(cfg.webHeaders['User-Agent'], bypassUa);
      expect(cfg.webHeaders.values, isNot(contains(configUa)));
      expect(cfg.webHeaders['Referer'], 'https://supjav.example/');
    });

    test('bypass + null bypass UA: config desktop UA stripped (stock UA)', () {
      final cfg = WebPlayerConfig.fromRawConfig(raw(bypass: true));
      expect(cfg.requiresBypass, isTrue);
      expect(cfg.bypassUserAgent, isNull);
      expect(
        cfg.webHeaders.keys.map((k) => k.toLowerCase()),
        isNot(contains('user-agent')),
      );
    });

    test('bypass + empty/blank bypass UA: config desktop UA stripped', () {
      final cfg = WebPlayerConfig.fromRawConfig(
        raw(bypass: true),
        bypassUserAgent: '  ',
      );
      expect(cfg.bypassUserAgent, isNull);
      expect(cfg.webHeaders.containsKey('User-Agent'), isFalse);
    });

    test('bypass + CRLF bypass UA: treated as absent, config UA stripped', () {
      final cfg = WebPlayerConfig.fromRawConfig(
        raw(bypass: true),
        bypassUserAgent: 'bad\r\nInjected: 1',
      );
      expect(cfg.bypassUserAgent, isNull);
      expect(cfg.webHeaders.containsKey('User-Agent'), isFalse);
    });

    test('non-bypass: config UA kept, bypass UA ignored', () {
      final cfg = WebPlayerConfig.fromRawConfig(
        raw(bypass: false),
        bypassUserAgent: bypassUa,
      );
      expect(cfg.requiresBypass, isFalse);
      expect(cfg.bypassUserAgent, isNull);
      expect(cfg.webHeaders['User-Agent'], configUa);
    });

    test('legacy cloudflare.bypassEnabled also counts as bypass', () {
      final cfg = WebPlayerConfig.fromRawConfig(<String, dynamic>{
        'baseUrl': 'https://x.example/',
        'network': <String, dynamic>{
          'cloudflare': <String, dynamic>{'bypassEnabled': true},
          'headers': <String, dynamic>{'user-agent': configUa},
        },
      });
      expect(cfg.requiresBypass, isTrue);
      expect(cfg.webHeaders.containsKey('user-agent'), isFalse);
    });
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

      for (final bad in <Object?>[
        'vertical',
        42,
        true,
        <Object>[],
        <String, Object>{},
      ]) {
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

      for (final bad in <Object?>[
        'portrait',
        99,
        false,
        <Object>[],
        <String, Object>{},
      ]) {
        final decoded = SourceManifestMeta.fromJson(<String, dynamic>{
          'displayName': 'Test',
          'videoLayout': bad,
        });
        expect(decoded.videoLayout, isNull, reason: 'bad value: $bad');
      }
    });
  });

  group('SourceVideoProfileResolver precedence', () {
    test(
      'explicit local ui.videoLayout wins over manifest and legacy anime',
      () async {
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
      },
    );

    test(
      'explicit ui.videoLayout tube/poster works and updates on re-register',
      () {
        remoteConfigService.registerSourceConfig(
          'custom_vid',
          <String, dynamic>{
            'source': 'custom_vid',
            'version': '1.0.0',
            'ui': <String, dynamic>{
              'displayName': 'Custom',
              'iconPath': 'icon.png',
              'videoLayout': 'poster',
            },
          },
        );
        expect(resolver.layoutFor('custom_vid'), SourceVideoLayout.poster);

        remoteConfigService.registerSourceConfig(
          'custom_vid',
          <String, dynamic>{
            'source': 'custom_vid',
            'version': '1.0.1',
            'ui': <String, dynamic>{
              'displayName': 'Custom',
              'iconPath': 'icon.png',
              'videoLayout': 'tube',
            },
          },
        );
        expect(resolver.layoutFor('custom_vid'), SourceVideoLayout.tube);
      },
    );

    test('invalid ui.videoLayout falls back to legacy/hanime/none', () {
      remoteConfigService.registerSourceConfig('hanime', <String, dynamic>{
        'source': 'hanime',
        'version': '1.0.0',
        'ui': <String, dynamic>{
          'displayName': 'Hanime',
          'iconPath': 'icon.png',
          'videoLayout': 'invalid_value',
        },
        'adapterConfig': <String, dynamic>{'mode': 'hanime_catalog_v11'},
      });

      expect(resolver.layoutFor('hanime'), SourceVideoLayout.tube);
    });

    test('legacy hanime_catalog_v11 resolves to tube without videoLayout', () {
      remoteConfigService.registerSourceConfig(
        'hanime_legacy',
        <String, dynamic>{
          'source': 'hanime_legacy',
          'version': '1.0.0',
          'adapterConfig': <String, dynamic>{'mode': 'hanime_catalog_v11'},
        },
      );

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

    test(
      'all 40 audited legacy anime source IDs resolve to poster offline',
      () {
        expect(SourceVideoProfileResolver.legacyAnimeSourceIds.length, 40);
        for (final id in SourceVideoProfileResolver.legacyAnimeSourceIds) {
          expect(
            resolver.layoutFor(id),
            SourceVideoLayout.poster,
            reason: 'legacy anime source $id must default to poster offline',
          );
        }
      },
    );

    test('unknown source resolves to none', () {
      expect(resolver.layoutFor('unknown_new_source'), SourceVideoLayout.none);
      expect(resolver.layoutFor(''), SourceVideoLayout.none);
    });
  });

  group('WatchRole and WatchExposure parsing', () {
    test('WatchRole.tryParse handles valid, padded, invalid values', () {
      expect(WatchRole.tryParse('anime'), WatchRole.anime);
      expect(WatchRole.tryParse('MOVIE'), WatchRole.movie);
      expect(WatchRole.tryParse(' adult '), WatchRole.adult);
      expect(WatchRole.tryParse('drama'), isNull);
      expect(WatchRole.tryParse(''), isNull);
      expect(WatchRole.tryParse(null), isNull);
      expect(WatchRole.tryParse(42), isNull);
    });

    test('WatchExposure.tryParse handles variants and invalid values', () {
      expect(WatchExposure.tryParse('sfw'), WatchExposure.sfw);
      expect(WatchExposure.tryParse('mixedAdult'), WatchExposure.mixedAdult);
      expect(WatchExposure.tryParse('mixed_adult'), WatchExposure.mixedAdult);
      expect(WatchExposure.tryParse('mixed-adult'), WatchExposure.mixedAdult);
      expect(WatchExposure.tryParse('ADULT'), WatchExposure.adult);
      expect(WatchExposure.tryParse('nsfw'), isNull);
      expect(WatchExposure.tryParse(''), isNull);
      expect(WatchExposure.tryParse(null), isNull);
    });

    test('requiresAdultUnlock is true for mixedAdult and adult only', () {
      expect(WatchExposure.sfw.requiresAdultUnlock, isFalse);
      expect(WatchExposure.mixedAdult.requiresAdultUnlock, isTrue);
      expect(WatchExposure.adult.requiresAdultUnlock, isTrue);
    });
  });

  group('Config model decoding for watchRole/exposure/homeRails', () {
    test('VideoRailConfigDto decodes full, minimal, and invalid shapes', () {
      final full = VideoRailConfigDto.fromJson(<String, dynamic>{
        'id': 'trending',
        'title': 'Trending Now',
        'patternKey': 'home',
        'params': {
          'genre': 'action',
          'tag': ['a', 'b'],
        },
        'paginated': false,
      });
      expect(full.id, 'trending');
      expect(full.paginated, isFalse);
      expect(full.isValid, isTrue);
      expect(full.toJson()['patternKey'], 'home');

      final minimal = VideoRailConfigDto.fromJson(<String, dynamic>{
        'id': 'x',
        'title': 'X',
        'patternKey': 'home',
      });
      expect(minimal.paginated, isTrue);
      expect(minimal.params, isNull);
      expect(minimal.isValid, isTrue);

      final blank = VideoRailConfigDto.fromJson(<String, dynamic>{
        'id': ' ',
        'title': 'X',
        'patternKey': 'home',
      });
      expect(blank.isValid, isFalse);
    });

    test('UiConfig decodes watchRole, exposure, and homeRails', () {
      final ui = UiConfig.fromJson(<String, dynamic>{
        'displayName': 'Test',
        'iconPath': 'icon.png',
        'watchRole': 'anime',
        'exposure': 'sfw',
        'homeRails': [
          {
            'id': 'ongoing',
            'title': 'Ongoing',
            'patternKey': 'ongoing',
            'params': {'status': 'ongoing'},
          },
        ],
      });
      expect(ui.watchRole, WatchRole.anime);
      expect(ui.exposure, WatchExposure.sfw);
      expect(ui.homeRails, hasLength(1));
      expect(ui.homeRails.first.patternKey, 'ongoing');

      final absent = UiConfig.fromJson(<String, dynamic>{
        'displayName': 'Test',
        'iconPath': 'icon.png',
      });
      expect(absent.watchRole, isNull);
      expect(absent.exposure, isNull);
      expect(absent.homeRails, isEmpty);

      final bad = UiConfig.fromJson(<String, dynamic>{
        'displayName': 'Test',
        'iconPath': 'icon.png',
        'watchRole': 'drama',
        'exposure': 'nsfw',
      });
      expect(bad.watchRole, isNull);
      expect(bad.exposure, isNull);
    });

    test('SourceManifestMeta decodes watchRole and exposure', () {
      final meta = SourceManifestMeta.fromJson(<String, dynamic>{
        'displayName': 'Test',
        'watchRole': 'adult',
        'exposure': 'adult',
      });
      expect(meta.watchRole, WatchRole.adult);
      expect(meta.exposure, WatchExposure.adult);

      final absent = SourceManifestMeta.fromJson(<String, dynamic>{
        'displayName': 'Test',
      });
      expect(absent.watchRole, isNull);
      expect(absent.exposure, isNull);
    });
  });

  group('isPureWatchingSource / roleFor', () {
    test('audited pure sources resolve roles, mixes and sukebei do not', () {
      expect(resolver.roleFor('samehadaku'), WatchRole.anime);
      expect(resolver.roleFor('nontonanimeid'), WatchRole.anime);
      expect(resolver.roleFor('lk21'), WatchRole.movie);
      expect(resolver.roleFor('ngefilm'), WatchRole.movie);
      expect(resolver.roleFor('erodrama'), WatchRole.movie);
      expect(resolver.roleFor('airugutv'), WatchRole.movie);
      expect(resolver.roleFor('hanime'), WatchRole.adult);
      expect(resolver.roleFor('javtiful'), WatchRole.adult);

      for (final id in SourceVideoProfileResolver.excludedWatchSourceIds) {
        expect(resolver.roleFor(id), isNull, reason: '$id must stay excluded');
        expect(
          resolver.isPureWatchingSource(id),
          isFalse,
          reason: '$id must not be pure-watching',
        );
      }
      expect(resolver.roleFor('unknown_new_source'), isNull);
      expect(resolver.roleFor(''), isNull);
      expect(resolver.roleFor('nhentai'), isNull);

      expect(resolver.isPureWatchingSource('samehadaku'), isTrue);
      expect(resolver.isPureWatchingSource('lk21'), isTrue);
      expect(resolver.isPureWatchingSource('hanime'), isTrue);
      expect(resolver.isPureWatchingSource('nhentai'), isFalse);
      expect(resolver.isPureWatchingSource(''), isFalse);
    });

    test('explicit ui.watchRole overrides the audited snapshot', () {
      remoteConfigService.registerSourceConfig('samehadaku', <String, dynamic>{
        'source': 'samehadaku',
        'version': '9.9.9',
        'ui': <String, dynamic>{
          'displayName': 'Samehadaku',
          'iconPath': 'icon.png',
          'watchRole': 'movie',
        },
      });
      expect(resolver.roleFor('samehadaku'), WatchRole.movie);
      expect(resolver.isPureWatchingSource('samehadaku'), isTrue);
    });

    test('exclusion wins even when a config declares a watch role', () {
      remoteConfigService.registerSourceConfig('sukebei', <String, dynamic>{
        'source': 'sukebei',
        'version': '9.9.9',
        'ui': <String, dynamic>{
          'displayName': 'Sukebei',
          'iconPath': 'icon.png',
          'watchRole': 'adult',
        },
      });
      expect(resolver.roleFor('sukebei'), isNull);
      expect(resolver.isPureWatchingSource('sukebei'), isFalse);
    });
  });

  group('exposureFor', () {
    test('audited SFW sources stay sfw', () {
      for (final id in const [
        'samehadaku',
        'nontonanimeid',
        'otakudesu',
        'lk21',
        'dutamovie21',
        'ngefilm',
        'pusatfilm21',
        'aidorama',
      ]) {
        expect(
          resolver.exposureFor(id),
          WatchExposure.sfw,
          reason: '$id must be sfw',
        );
      }
    });

    test('adult and mixed-adult sources require unlock', () {
      for (final id in const ['hanime', 'javtiful', 'erodrama']) {
        expect(
          resolver.exposureFor(id),
          WatchExposure.adult,
          reason: '$id must be adult',
        );
      }
      for (final id in const [
        'airugutv',
        'aicuncao',
        'aiyemu',
        'aimiqin',
        'ailieyan',
      ]) {
        expect(
          resolver.exposureFor(id),
          WatchExposure.mixedAdult,
          reason: '$id must be mixedAdult',
        );
      }
    });

    test('excluded hybrids and unknown video layouts are gated', () {
      for (final id in SourceVideoProfileResolver.excludedWatchSourceIds) {
        expect(
          resolver.exposureFor(id),
          WatchExposure.mixedAdult,
          reason: '$id must be gated',
        );
      }
      remoteConfigService.registerSourceConfig('custom_tube', <String, dynamic>{
        'source': 'custom_tube',
        'version': '1.0.0',
        'ui': <String, dynamic>{
          'displayName': 'Custom',
          'iconPath': 'icon.png',
          'videoLayout': 'tube',
        },
      });
      expect(resolver.exposureFor('custom_tube'), WatchExposure.mixedAdult);
    });

    test('pure reading sources and blanks stay sfw', () {
      expect(resolver.exposureFor('nhentai'), WatchExposure.sfw);
      expect(resolver.exposureFor('unknown_new_source'), WatchExposure.sfw);
      expect(resolver.exposureFor(''), WatchExposure.sfw);
    });

    test('explicit ui.exposure overrides the audited snapshot', () {
      remoteConfigService.registerSourceConfig('lk21', <String, dynamic>{
        'source': 'lk21',
        'version': '9.9.9',
        'ui': <String, dynamic>{
          'displayName': 'LK21',
          'iconPath': 'icon.png',
          'exposure': 'adult',
        },
      });
      expect(resolver.exposureFor('lk21'), WatchExposure.adult);
    });
  });

  group('homeRailsFor', () {
    test('returns empty when the source has no rails', () {
      expect(resolver.homeRailsFor('samehadaku'), isEmpty);
      expect(resolver.homeRailsFor('unknown_new_source'), isEmpty);
      expect(resolver.homeRailsFor(''), isEmpty);
    });

    test('reads typed ui.homeRails with normalized params', () {
      remoteConfigService.registerSourceConfig('samehadaku', <String, dynamic>{
        'source': 'samehadaku',
        'version': '9.9.9',
        'ui': <String, dynamic>{
          'displayName': 'Samehadaku',
          'iconPath': 'icon.png',
          'watchRole': 'anime',
          'exposure': 'sfw',
          'homeRails': [
            {
              'id': 'ongoing',
              'title': 'Ongoing',
              'patternKey': 'ongoing',
              'params': {
                'status': 'ongoing',
                'genre': ['action', 'drama'],
              },
            },
            {
              'id': 'completed',
              'title': 'Completed',
              'patternKey': 'completed',
              'paginated': false,
            },
            {'id': ' ', 'title': 'Bad', 'patternKey': 'home'},
          ],
        },
      });
      final rails = resolver.homeRailsFor('samehadaku');
      expect(rails, hasLength(2));
      expect(rails[0].id, 'ongoing');
      expect(rails[0].params['status'], ['ongoing']);
      expect(rails[0].params['genre'], ['action', 'drama']);
      expect(rails[0].paginated, isTrue);
      expect(rails[0].isAdapterRail, isFalse);
      expect(rails[1].paginated, isFalse);
    });

    test('adapter rails are flagged', () {
      remoteConfigService.registerSourceConfig('hanime', <String, dynamic>{
        'source': 'hanime',
        'version': '9.9.9',
        'ui': <String, dynamic>{
          'displayName': 'Hanime',
          'iconPath': 'icon.png',
          'watchRole': 'adult',
          'exposure': 'adult',
          'homeRails': [
            {'id': 'newest', 'title': 'Newest', 'patternKey': 'adapter:recent'},
          ],
        },
      });
      final rails = resolver.homeRailsFor('hanime');
      expect(rails, hasLength(1));
      expect(rails.first.isAdapterRail, isTrue);
    });
  });

  group('WebPlayerConfig from scraper.selectors.reader.video', () {
    test('returns defaults when omitted or blank', () {
      expect(
        resolver.webPlayerConfigFor('missing').sourceStripSelector,
        isNull,
      );
      expect(
        resolver.webPlayerConfigFor('missing').sourceHostKeywords,
        isEmpty,
      );
      expect(resolver.webPlayerConfigFor('missing').extraAdHosts, isEmpty);
    });

    test('parses strip selector, host keywords, and extraAdHosts cleanly', () {
      remoteConfigService.registerSourceConfig('pusatfilm21', <String, dynamic>{
        'source': 'pusatfilm21',
        'version': '1.0.10',
        'scraper': <String, dynamic>{
          'enabled': true,
          'selectors': <String, dynamic>{
            'reader': <String, dynamic>{
              'video': <String, dynamic>{
                'webSourceStripSelector': ' #kp-bar ',
                'webSourceHostKeywords': ['VIKINGFILE', '  ', 'GDPLAYER'],
                'extraAdHosts': ['ads.example.com', ''],
                'allowedHosts': ['Abyss.to', 'abyss.to', '  ', 'iamcdn.net'],
              },
            },
          },
        },
      });
      final cfg = resolver.webPlayerConfigFor('pusatfilm21');
      expect(cfg.sourceStripSelector, '#kp-bar');
      expect(cfg.sourceHostKeywords, ['VIKINGFILE', 'GDPLAYER']);
      expect(cfg.extraAdHosts, ['ads.example.com']);
      expect(cfg.webAllowedHosts, ['abyss.to', 'iamcdn.net']);
    });

    test('merges embedHosts and baseUrl host into webAllowedHosts', () {
      remoteConfigService.registerSourceConfig('lk21', <String, dynamic>{
        'source': 'lk21',
        'version': '1.0.0',
        'baseUrl': 'https://lk21layarkaca21.cam',
        'scraper': <String, dynamic>{
          'enabled': true,
          'selectors': <String, dynamic>{
            'reader': <String, dynamic>{
              'video': <String, dynamic>{
                'allowedHosts': ['abyss.to'],
                'embedHosts': ['Player.AbyssPlayer.com', 'abyss.to'],
              },
            },
          },
        },
      });
      final cfg = resolver.webPlayerConfigFor('lk21');
      expect(cfg.webAllowedHosts, [
        'abyss.to',
        'player.abyssplayer.com',
        'lk21layarkaca21.cam',
      ]);
    });

    test('merges network.allowedHosts, sanitized and deduped', () {
      remoteConfigService.registerSourceConfig('rotated', <String, dynamic>{
        'source': 'rotated',
        'version': '1.0.0',
        'baseUrl': 'https://rotated.example',
        'network': <String, dynamic>{
          'allowedHosts': [
            'CDN-Rotated.example',
            'cdn-rotated.example',
            'Edge.Example.com',
            // Everything below is rejected whole by the strict sanitizer
            // (never truncated into a partial host):
            'https://evil.example:8443/path',
            'user@evil2.example',
            '*.wild.example',
            'back\\slash.example',
            'white space.example',
            'under_score.example',
            'trailingdot.example.',
            '-lead.example',
            'double..dot.example',
            'good2.example',
            '  ',
            42,
          ],
          'headers': <String, dynamic>{
            'User-Agent': ' DesktopUA/1.0 ',
            'Cookie': 'dekstop=1',
            'X-Blank': '  ',
            'X-Bad': 'line1\nline2',
            'X-Num': 7,
          },
        },
        'scraper': <String, dynamic>{
          'enabled': true,
          'selectors': <String, dynamic>{
            'reader': <String, dynamic>{
              'video': <String, dynamic>{
                'allowedHosts': ['abyss.to'],
                'extraAdHosts': ['ads.example.com'],
              },
            },
          },
        },
      });
      final cfg = resolver.webPlayerConfigFor('rotated');
      expect(cfg.webAllowedHosts, [
        'abyss.to',
        'cdn-rotated.example',
        'edge.example.com',
        'good2.example',
        'rotated.example',
      ]);
      expect(cfg.webBaseHost, 'rotated.example');
      expect(cfg.webBaseOrigin, 'https://rotated.example');
      // extraAdHosts stays separate so the native ad check still wins.
      expect(cfg.extraAdHosts, ['ads.example.com']);
      expect(cfg.webHeaders, {
        'User-Agent': 'DesktopUA/1.0',
        'Cookie': 'dekstop=1',
      });
    });

    test('network hosts/headers apply without a reader.video block', () {
      remoteConfigService.registerSourceConfig('plainnet', <String, dynamic>{
        'source': 'plainnet',
        'version': '1.0.0',
        'network': <String, dynamic>{
          'allowedHosts': ['cdn.only.example'],
          'headers': <String, dynamic>{'User-Agent': 'DesktopUA/2.0'},
        },
      });
      final cfg = resolver.webPlayerConfigFor('plainnet');
      expect(cfg.webAllowedHosts, ['cdn.only.example']);
      expect(cfg.webHeaders, {'User-Agent': 'DesktopUA/2.0'});
      expect(cfg.webBaseHost, isNull);
      expect(cfg.webBaseOrigin, isNull);
      expect(cfg.sourceStripSelector, isNull);
    });

    test('malformed baseUrl host is excluded and yields no webBaseHost', () {
      remoteConfigService.registerSourceConfig('badbase', <String, dynamic>{
        'source': 'badbase',
        'version': '1.0.0',
        'baseUrl': 'https://bad_host.example/play',
        'network': <String, dynamic>{
          'allowedHosts': ['cdn.ok.example'],
        },
      });
      final cfg = resolver.webPlayerConfigFor('badbase');
      expect(cfg.webAllowedHosts, ['cdn.ok.example']);
      expect(cfg.webBaseHost, isNull);
      expect(cfg.webBaseOrigin, isNull);
    });

    test('base origin keeps a non-default port, drops userinfo urls', () {
      remoteConfigService.registerSourceConfig('ported', <String, dynamic>{
        'source': 'ported',
        'version': '1.0.0',
        'baseUrl': 'https://ported.example:8443/app',
      });
      expect(
        resolver.webPlayerConfigFor('ported').webBaseOrigin,
        'https://ported.example:8443',
      );
      remoteConfigService.registerSourceConfig('userinfo', <String, dynamic>{
        'source': 'userinfo',
        'version': '1.0.0',
        'baseUrl': 'https://user:pass@userinfo.example/app',
      });
      final cfg = resolver.webPlayerConfigFor('userinfo');
      expect(cfg.webBaseOrigin, isNull);
      expect(cfg.webBaseHost, 'userinfo.example');
    });
  });
}
