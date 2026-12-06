import 'package:nhasixapp/core/config/config_models.dart';
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:test/test.dart';

void main() {
  group('SourceConfig with SearchConfig', () {
    test(
      'preserves search form and adapter settings through normalization',
      () {
        final normalized =
            RemoteConfigService.normalizeSourceConfigForCompatibility({
              'source': 'comix',
              'version': '1.0.0',
              'searchForm': {
                'urlPattern': 'search',
                'params': {
                  'query': {'type': 'text', 'queryParam': 'keyword'},
                  'sort': {
                    'type': 'select',
                    'queryParam': 'sort',
                    'options': [
                      {'name': 'Relevance', 'value': 'relevance:desc'},
                      {
                        'name': 'Latest Update',
                        'value': 'chapter_updated_at:desc',
                      },
                    ],
                  },
                },
              },
              'adapterConfig': {'endpoint': '/browse'},
            });
        final config = SourceConfig.fromJson(normalized);

        expect(config.source, 'comix');
        expect(config.searchForm?.params['query']?.queryParam, 'keyword');
        final sort = config.searchForm?.params['sort'];
        expect(sort?.type, 'select');
        expect(sort?.options?.map((option) => option.value), [
          'relevance:desc',
          'chapter_updated_at:desc',
        ]);
        expect(normalized['adapterConfig'], {'endpoint': '/browse'});
      },
    );

    test(
      'parses searchConfig without endpoint without throwing type cast error',
      () {
        final json = {
          'source': 'test_source',
          'version': '1.0.0',
          'searchConfig': {'queryParam': 'q'},
        };

        final config = SourceConfig.fromJson(json);
        expect(config.searchConfig?.endpoint, '');
        expect(config.searchConfig?.queryParam, 'q');
      },
    );
  });
}
