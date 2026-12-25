import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/core/utils/source_url_resolver.dart';

class MockRemoteConfigService extends Mock implements RemoteConfigService {}

void main() {
  group('SourceUrlResolver', () {
    late MockRemoteConfigService remoteConfigService;

    setUp(() {
      remoteConfigService = MockRemoteConfigService();
    });

    test('buildContentUrl supports endpoint object path schema', () {
      when(() => remoteConfigService.getRawConfig('komikcast')).thenReturn({
        'source': 'komikcast',
        'api': {
          'url': 'https://be.komikcast.cc',
          'endpoints': {
            'detail': {'path': '/series/{id}'},
          },
        },
      });

      final url = SourceUrlResolver.buildContentUrl(
        remoteConfigService: remoteConfigService,
        sourceId: 'komikcast',
        contentId: 'atm-ojisan-isekai-de-mote-ki-ga-tomaranai/17',
      );

      expect(
        url,
        'https://be.komikcast.cc/series/atm-ojisan-isekai-de-mote-ki-ga-tomaranai/17',
      );
    });

    test('buildContentUrl prefers ui.openInBrowserUrl for Copy Link', () {
      when(() => remoteConfigService.getRawConfig('iwara')).thenReturn({
        'source': 'iwara',
        'baseUrl': 'https://api.iwara.tv',
        'api': {'url': 'https://api.iwara.tv'},
        'ui': {'openInBrowserUrl': 'https://www.iwara.tv/'},
        'scraper': {
          'urlPatterns': {'detail': '/video/{contentId}'},
        },
      });

      final url = SourceUrlResolver.buildContentUrl(
        remoteConfigService: remoteConfigService,
        sourceId: 'iwara',
        contentId: 'abc123',
      );

      expect(url, 'https://www.iwara.tv/video/abc123');
    });

    test('buildContentUrl falls back to top-level openInBrowserUrl when ui is absent', () {
      when(() => remoteConfigService.getRawConfig('iwara')).thenReturn({
        'source': 'iwara',
        'baseUrl': 'https://api.iwara.tv',
        'api': {'url': 'https://api.iwara.tv'},
        'openInBrowserUrl': 'https://www.iwara.tv/',
        'scraper': {
          'urlPatterns': {'detail': '/video/{contentId}'},
        },
      });

      final url = SourceUrlResolver.buildContentUrl(
        remoteConfigService: remoteConfigService,
        sourceId: 'iwara',
        contentId: 'abc123',
      );

      expect(url, 'https://www.iwara.tv/video/abc123');
    });

    test(
      'buildContentUrl strips api. host when openInBrowserUrl is absent',
      () {
        when(() => remoteConfigService.getRawConfig('iwara')).thenReturn({
          'source': 'iwara',
          'baseUrl': 'https://api.iwara.tv',
          'api': {'url': 'https://api.iwara.tv'},
          'scraper': {
            'urlPatterns': {'detail': '/video/{contentId}'},
          },
        });

        final url = SourceUrlResolver.buildContentUrl(
          remoteConfigService: remoteConfigService,
          sourceId: 'iwara',
          contentId: 'abc123',
        );

        expect(url, 'https://iwara.tv/video/abc123');
      },
    );

    test(
      'buildContentUrl keeps non-api hosts untouched without openInBrowserUrl',
      () {
        when(() => remoteConfigService.getRawConfig('komikcast')).thenReturn({
          'source': 'komikcast',
          'api': {
            'url': 'https://be.komikcast.cc',
            'endpoints': {
              'detail': {'path': '/series/{id}'},
            },
          },
        });

        final url = SourceUrlResolver.buildContentUrl(
          remoteConfigService: remoteConfigService,
          sourceId: 'komikcast',
          contentId: 'some-slug',
        );

        expect(url, 'https://be.komikcast.cc/series/some-slug');
      },
    );

    test('resolveBaseUrl stays on the api host for API requests', () {
      when(() => remoteConfigService.getRawConfig('iwara')).thenReturn({
        'source': 'iwara',
        'baseUrl': 'https://api.iwara.tv',
        'api': {'url': 'https://api.iwara.tv'},
        'ui': {'openInBrowserUrl': 'https://www.iwara.tv/'},
      });

      final baseUrl = SourceUrlResolver.resolveBaseUrl(
        remoteConfigService: remoteConfigService,
        sourceId: 'iwara',
      );

      expect(baseUrl, 'https://api.iwara.tv');
    });

    test('resolveBaseUrl prioritizes api.url over baseUrl', () {
      when(() => remoteConfigService.getRawConfig('komikcast')).thenReturn({
        'source': 'komikcast',
        'baseUrl': 'https://v2.komikcast.fit',
        'api': {'url': 'https://be.komikcast.cc'},
      });

      final baseUrl = SourceUrlResolver.resolveBaseUrl(
        remoteConfigService: remoteConfigService,
        sourceId: 'komikcast',
      );

      expect(baseUrl, 'https://be.komikcast.cc');
    });

    test('buildContentUrl maps iwara video id to public www.iwara.tv', () {
      when(() => remoteConfigService.getRawConfig('iwara')).thenReturn({
        'source': 'iwara',
        'baseUrl': 'https://api.iwara.tv',
        'ui': {'openInBrowserUrl': 'https://www.iwara.tv/'},
        'api': {
          'endpoints': {
            'detail': '/{id0}/{id1}',
            'contentUrl': '/{contentId}',
            'images': '/{id0}/{id1}',
          },
        },
      });

      final url = SourceUrlResolver.buildContentUrl(
        remoteConfigService: remoteConfigService,
        sourceId: 'iwara',
        contentId: 'video/abc123',
      );

      expect(url, 'https://www.iwara.tv/video/abc123');
      expect(url.contains('api.iwara.tv'), isFalse);
      expect(url.contains('{'), isFalse);
    });

    test('buildContentUrl maps iwaraai video id to public www.iwara.ai', () {
      when(() => remoteConfigService.getRawConfig('iwaraai')).thenReturn({
        'source': 'iwaraai',
        'baseUrl': 'https://api.iwara.tv',
        'ui': {'openInBrowserUrl': 'https://www.iwara.ai/'},
        'api': {
          'endpoints': {
            'detail': '/{id0}/{id1}',
            'contentUrl': '/{contentId}',
            'images': '/{id0}/{id1}',
          },
        },
      });

      final url = SourceUrlResolver.buildContentUrl(
        remoteConfigService: remoteConfigService,
        sourceId: 'iwaraai',
        contentId: 'video/abc123',
      );

      expect(url, 'https://www.iwara.ai/video/abc123');
      expect(url.contains('api.iwara.tv'), isFalse);
      expect(url.contains('{'), isFalse);
    });

    test('buildContentUrl maps iwara image id to public www.iwara.tv', () {
      when(() => remoteConfigService.getRawConfig('iwara')).thenReturn({
        'source': 'iwara',
        'baseUrl': 'https://api.iwara.tv',
        'ui': {'openInBrowserUrl': 'https://www.iwara.tv/'},
        'api': {
          'endpoints': {
            'detail': '/{id0}/{id1}',
            'contentUrl': '/{contentId}',
            'images': '/{id0}/{id1}',
          },
        },
      });

      final url = SourceUrlResolver.buildContentUrl(
        remoteConfigService: remoteConfigService,
        sourceId: 'iwara',
        contentId: 'image/abc123',
      );

      expect(url, 'https://www.iwara.tv/image/abc123');
      expect(url.contains('api.iwara.tv'), isFalse);
      expect(url.contains('{'), isFalse);
    });

    test('buildContentUrl maps iwaraai image id to public www.iwara.ai', () {
      when(() => remoteConfigService.getRawConfig('iwaraai')).thenReturn({
        'source': 'iwaraai',
        'baseUrl': 'https://api.iwara.tv',
        'ui': {'openInBrowserUrl': 'https://www.iwara.ai/'},
        'api': {
          'endpoints': {
            'detail': '/{id0}/{id1}',
            'contentUrl': '/{contentId}',
            'images': '/{id0}/{id1}',
          },
        },
      });

      final url = SourceUrlResolver.buildContentUrl(
        remoteConfigService: remoteConfigService,
        sourceId: 'iwaraai',
        contentId: 'image/abc123',
      );

      expect(url, 'https://www.iwara.ai/image/abc123');
      expect(url.contains('api.iwara.tv'), isFalse);
      expect(url.contains('{'), isFalse);
    });

    test('resolveBaseUrl stays on shared api host for iwaraai', () {
      when(() => remoteConfigService.getRawConfig('iwaraai')).thenReturn({
        'source': 'iwaraai',
        'baseUrl': 'https://api.iwara.tv',
        'ui': {'openInBrowserUrl': 'https://www.iwara.ai/'},
      });

      final baseUrl = SourceUrlResolver.resolveBaseUrl(
        remoteConfigService: remoteConfigService,
        sourceId: 'iwaraai',
      );

      expect(baseUrl, 'https://api.iwara.tv');
    });

    // Item 233: web base ending in a locale segment (`.../en`) joined with a
    // template that also starts with that segment must not duplicate it.
    group('localized base/template join', () {
      String build({
        required String? webBase,
        required String template,
        String contentId = 'some-slug',
        bool preferChapterPattern = false,
        String? apiUrl,
      }) {
        when(() => remoteConfigService.getRawConfig('fixture')).thenReturn({
          'source': 'fixture',
          'api': {'url': apiUrl ?? 'https://example.com'},
          if (webBase != null) 'ui': {'openInBrowserUrl': webBase},
          'scraper': {
            'urlPatterns': {
              if (preferChapterPattern)
                'chapter': template
              else
                'detail': template,
            },
          },
        });
        return SourceUrlResolver.buildContentUrl(
          remoteConfigService: remoteConfigService,
          sourceId: 'fixture',
          contentId: contentId,
          preferChapterPattern: preferChapterPattern,
        );
      }

      test('localized ui base + localized detail template appears once', () {
        expect(
          build(webBase: 'https://example.com/en', template: '/en/{id}'),
          'https://example.com/en/some-slug',
        );
      });

      test('localized fallback base (api.url path) + detail template', () {
        expect(
          build(
            webBase: null,
            apiUrl: 'https://example.com/en',
            template: '/en/{id}',
          ),
          'https://example.com/en/some-slug',
        );
      });

      test('origin ui base + localized detail template kept verbatim', () {
        expect(
          build(webBase: 'https://example.com', template: '/en/{id}'),
          'https://example.com/en/some-slug',
        );
      });

      test('placeholder-first template is never stripped', () {
        expect(
          build(
            webBase: 'https://example.com/en',
            template: '/{id}',
            contentId: 'en',
          ),
          'https://example.com/en/en',
        );
      });

      test('no-overlap template kept verbatim under localized base', () {
        expect(
          build(webBase: 'https://example.com/en', template: '/video/{id}'),
          'https://example.com/en/video/some-slug',
        );
      });

      test('base subpath and query/fragment suffix preserved', () {
        expect(
          build(
            webBase: 'https://example.com/mirror/en',
            template: '/en/{id}?ref=home#top',
          ),
          'https://example.com/mirror/en/some-slug?ref=home#top',
        );
      });

      test('multi-segment overlap stripped once', () {
        expect(
          build(
            webBase: 'https://example.com/mirror/en',
            template: '/mirror/en/{id}',
          ),
          'https://example.com/mirror/en/some-slug',
        );
      });

      test('intentional repeated segment beyond overlap preserved', () {
        expect(
          build(webBase: 'https://example.com/en', template: '/en/en/{id}'),
          'https://example.com/en/en/some-slug',
        );
      });

      test('absolute template override bypasses base join', () {
        expect(
          build(
            webBase: 'https://example.com/en',
            template: 'https://static.example.net/en/{id}',
          ),
          'https://static.example.net/en/some-slug',
        );
      });

      test('chapter pattern joins localized base once', () {
        expect(
          build(
            webBase: 'https://example.com/en',
            template: '/en/{id}/chapter-1',
            preferChapterPattern: true,
          ),
          'https://example.com/en/some-slug/chapter-1',
        );
      });
    });
  });
}
