import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:nhasixapp/core/config/config_models.dart';
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/core/config/source_video_profile_resolver.dart';

Map<String, dynamic> _rawConfig({
  Map<String, dynamic>? directory,
  bool featuresDirectory = true,
}) {
  final ui = <String, dynamic>{
    'displayName': 'Anichin',
    'iconPath': 'icon.png',
  };
  if (directory != null) ui['directory'] = directory;
  return {
    'source': 'anichin',
    'version': '1.0.0',
    'features': {'directory': featuresDirectory},
    'ui': ui,
  };
}

Map<String, dynamic> _letterDirectory() => {
  'enabled': true,
  'title': 'A-Z List',
  'icon': 'sort_by_alpha',
  'patternKey': 'directory',
  'letterPatternKey': 'letterSearch',
  'mode': 'letter',
  'layout': 'text',
  'cacheTtlHours': 6,
};

void main() {
  group('DirectoryConfigDto', () {
    test('parses all fields with defaults for absent ones', () {
      final dto = DirectoryConfigDto.fromJson(const {
        'patternKey': 'directory',
      });
      expect(dto.enabled, isTrue);
      expect(dto.title, '');
      expect(dto.icon, isNull);
      expect(dto.patternKey, 'directory');
      expect(dto.letterPatternKey, isNull);
      expect(dto.mode, 'azIndex');
      expect(dto.layout, 'text');
      expect(dto.cacheTtlHours, 24);
      expect(dto.letters, isNull);
    });

    test('isValid requires enabled + non-blank patternKey', () {
      expect(
        DirectoryConfigDto.fromJson(const {'patternKey': 'directory'}).isValid,
        isTrue,
      );
      expect(
        DirectoryConfigDto.fromJson(const {
          'enabled': false,
          'patternKey': 'directory',
        }).isValid,
        isFalse,
      );
      expect(
        DirectoryConfigDto.fromJson(const {'patternKey': '  '}).isValid,
        isFalse,
      );
    });

    test('effectiveMode/effectiveLayout fall back on unknown values', () {
      const dto = DirectoryConfigDto(
        patternKey: 'directory',
        mode: 'sideways',
        layout: 'masonry',
      );
      expect(dto.effectiveMode, 'azIndex');
      expect(dto.effectiveLayout, 'text');
      expect(
        const DirectoryConfigDto(
          patternKey: 'd',
          mode: 'paginated',
          layout: 'card',
        ).effectiveMode,
        'paginated',
      );
    });

    test('effectiveLetters defaults to # + A-Z, honors custom lists', () {
      const dto = DirectoryConfigDto(patternKey: 'directory');
      expect(dto.effectiveLetters.first, '#');
      expect(dto.effectiveLetters, hasLength(27));
      expect(dto.effectiveLetters.last, 'Z');

      const custom = DirectoryConfigDto(
        patternKey: 'directory',
        letters: ['A', 'S'],
      );
      expect(custom.effectiveLetters, ['A', 'S']);
    });

    test('UiConfig round-trips directory', () {
      final ui = UiConfig.fromJson({
        'displayName': 'Anichin',
        'iconPath': 'icon.png',
        'directory': _letterDirectory(),
      });
      expect(ui.directory, isNotNull);
      expect(ui.directory!.mode, 'letter');
      expect(ui.directory!.letterPatternKey, 'letterSearch');
      final back = UiConfig.fromJson(ui.toJson());
      expect(back.directory!.title, 'A-Z List');
    });

    test('FeatureConfig defaults directory to false', () {
      expect(FeatureConfig.fromJson(const {}).directory, isFalse);
      expect(
        FeatureConfig.fromJson(const {'directory': true}).directory,
        isTrue,
      );
    });
  });

  group('SourceVideoProfileResolver.directoryFor', () {
    late RemoteConfigService configService;
    late SourceVideoProfileResolver resolver;

    setUp(() {
      configService = RemoteConfigService(
        dio: Dio(),
        logger: Logger(level: Level.off),
      );
      resolver = SourceVideoProfileResolver(remoteConfigService: configService);
    });

    test('returns null when ui.directory is absent', () {
      configService.registerSourceConfig('anichin', _rawConfig());
      expect(resolver.directoryFor('anichin'), isNull);
    });

    test('returns null when disabled or patternKey blank', () {
      configService.registerSourceConfig(
        'anichin',
        _rawConfig(directory: {..._letterDirectory(), 'enabled': false}),
      );
      expect(resolver.directoryFor('anichin'), isNull);

      configService.registerSourceConfig(
        'anichin',
        _rawConfig(directory: {..._letterDirectory(), 'patternKey': ''}),
      );
      expect(resolver.directoryFor('anichin'), isNull);
    });

    test('maps letter mode fields into a DirectorySpec', () {
      configService.registerSourceConfig(
        'anichin',
        _rawConfig(directory: _letterDirectory()),
      );
      final spec = resolver.directoryFor('ANICHIN');
      expect(spec, isNotNull);
      expect(spec!.sourceId, 'anichin');
      expect(spec.title, 'A-Z List');
      expect(spec.icon, 'sort_by_alpha');
      expect(spec.patternKey, 'directory');
      expect(spec.letterPatternKey, 'letterSearch');
      expect(spec.mode, 'letter');
      expect(spec.layout, 'text');
      expect(spec.cacheTtlHours, 6);
      expect(spec.isLetterMode, isTrue);
      expect(spec.isPaginatedMode, isFalse);
    });

    test('unknown source and blank id return null', () {
      expect(resolver.directoryFor('nope'), isNull);
      expect(resolver.directoryFor('  '), isNull);
    });
  });
}
