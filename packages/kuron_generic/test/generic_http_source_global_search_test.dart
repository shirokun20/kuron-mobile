import 'package:dio/dio.dart';
import 'package:test/test.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:logger/logger.dart';

void main() {
  group('GenericHttpSource.participatesInGlobalSearch', () {
    GenericHttpSource buildSource(Map<String, dynamic> features) {
      return GenericHttpSource(
        rawConfig: <String, dynamic>{
          'source': 'test_source',
          'baseUrl': 'https://example.com',
          'features': features,
          'scraper': <String, dynamic>{
            'endpoints': <String, dynamic>{'list': '/list'},
          },
        },
        dio: Dio(),
        logger: Logger(level: Level.off),
      );
    }

    test('returns false when features.search is explicitly false', () {
      final source = buildSource(<String, dynamic>{'search': false});
      expect(source.participatesInGlobalSearch, isFalse);
    });

    test('returns true when features.search is true or omitted', () {
      expect(
        buildSource(<String, dynamic>{'search': true})
            .participatesInGlobalSearch,
        isTrue,
      );
      expect(
        buildSource(<String, dynamic>{}).participatesInGlobalSearch,
        isTrue,
      );
    });
  });
}
