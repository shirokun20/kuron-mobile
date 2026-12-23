import 'package:dio/dio.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

void main() {
  // Hermetic inline config mirroring the real mangago webviewDom reader
  // shape (`chapter: /read-manga/{id}`, reader.mode webviewDom). The old
  // version read an absolute-path config from the dev machine and fell
  // back to `chapter: '{baseUrl}{id}'` in CI; GenericUrlBuilder.resolve
  // never substitutes `{baseUrl}`, so the built URL failed the webviewDom
  // origin guard and the extractor was never called (visited == 0).
  Map<String, dynamic> loadMangagoConfig() {
    return {
      'source': 'mangago',
      'baseUrl': 'https://www.mangago.me',
      'scraper': {
        'urlPatterns': {'chapter': '/read-manga/{id}'},
        'selectors': {
          'reader': {
            'mode': 'webviewDom',
            'images': {'selector': "img[id^='page']", 'attribute': 'src'},
            'pagination': {
              'next': 'a.next_page[href]',
              'last': '#dropdown-menu-page li:last-child a[href]',
              'pagePathSuffix': r'/pg-([0-9]+)/?$',
              'maxPages': 200,
            },
          },
        },
      },
    };
  }

  GenericScraperAdapter createAdapter({
    required Map<String, dynamic> rawConfig,
    required WebViewDomPageExtractor extractor,
  }) {
    final baseUrl = rawConfig['baseUrl'] as String? ?? 'https://www.mangago.me';
    final logger = Logger(level: Level.off);
    return GenericScraperAdapter(
      dio: Dio(BaseOptions(baseUrl: baseUrl)),
      urlBuilder: GenericUrlBuilder(baseUrl: baseUrl),
      parser: GenericHtmlParser(logger: logger),
      logger: logger,
      sourceId: 'mangago',
      webViewDomPageExtractor: extractor,
    );
  }

  test(
    'webviewDom extracts /pg-1/ through /pg-10/ in order with dedupe',
    () async {
      final config = loadMangagoConfig();
      final visited = <String>[];
      final adapter = createAdapter(
        rawConfig: config,
        extractor:
            ({
              required url,
              required imageSelector,
              required imageAttribute,
              nextSelector,
              lastSelector,
              headers,
              timeout = const Duration(seconds: 20),
              cancelToken,
            }) async {
              visited.add(url);
              final match = RegExp(r'/pg-([0-9]+)/?$').firstMatch(url);
              final page = int.parse(match!.group(1)!);
              return WebViewDomPageResult(
                resolvedUrl: url,
                images: [
                  'https://iweb.mangapicgallery.com/r/ch/p$page.jpg',
                  if (page == 2) 'https://iweb.mangapicgallery.com/r/ch/p1.jpg',
                ],
                lastHref: page == 1
                    ? '/read-manga/test_series/uu/br_chapter-1/pg-10/'
                    : null,
              );
            },
      );

      final data = await adapter.fetchChapterImages(
        '/read-manga/test_series/uu/br_chapter-1/pg-1/',
        config,
      );

      expect(visited.length, 10);
      expect(visited.first, endsWith('/pg-1/'));
      expect(visited.last, endsWith('/pg-10/'));
      expect(data, isNotNull);
      expect(data!.images.length, 10);
      expect(data.images.first, endsWith('/p1.jpg'));
      expect(data.images.last, endsWith('/p10.jpg'));
    },
  );

  test(
    'webviewDom enforces maxPages cap and rejects off-origin resolvedUrl',
    () async {
      final config = loadMangagoConfig();
      ((config['scraper'] as Map)['selectors']
              as Map)['reader']['pagination']['maxPages'] =
          3;

      final visited = <String>[];
      final adapter = createAdapter(
        rawConfig: config,
        extractor:
            ({
              required url,
              required imageSelector,
              required imageAttribute,
              nextSelector,
              lastSelector,
              headers,
              timeout = const Duration(seconds: 20),
              cancelToken,
            }) async {
              visited.add(url);
              if (url.endsWith('/pg-2/')) {
                return const WebViewDomPageResult(
                  resolvedUrl: 'https://evil.example.com/phish',
                  images: ['https://evil.example.com/bad.jpg'],
                );
              }
              return WebViewDomPageResult(
                resolvedUrl: url,
                images: [
                  'https://iweb.mangapicgallery.com/r/ch/${visited.length}.jpg',
                ],
                lastHref: '/read-manga/test_series/uu/br_chapter-1/pg-50/',
              );
            },
      );

      final data = await adapter.fetchChapterImages(
        '/read-manga/test_series/uu/br_chapter-1/pg-1/',
        config,
      );

      expect(visited.length, 3);
      expect(data!.images, hasLength(2));
      expect(data.images.any((u) => u.contains('evil.example.com')), isFalse);
    },
  );

  test('webviewDom respects CancelToken', () async {
    final config = loadMangagoConfig();
    final cancelToken = CancelToken()..cancel('user aborted');
    final adapter = createAdapter(
      rawConfig: config,
      extractor: ({
        required url,
        required imageSelector,
        required imageAttribute,
        nextSelector,
        lastSelector,
        headers,
        timeout = const Duration(seconds: 20),
        cancelToken,
      }) async => null,
    );

    await expectLater(
      () => adapter.fetchChapterImages(
        '/read-manga/test_series/uu/br_chapter-1/pg-1/',
        config,
        cancelToken: cancelToken,
      ),
      throwsA(isA<DioException>()),
    );
  });

  test('webviewDom returns null on empty DOM result before deadline', () async {
    final config = loadMangagoConfig();
    final adapter = createAdapter(
      rawConfig: config,
      extractor: ({
        required url,
        required imageSelector,
        required imageAttribute,
        nextSelector,
        lastSelector,
        headers,
        timeout = const Duration(seconds: 20),
        cancelToken,
      }) async => WebViewDomPageResult(resolvedUrl: url, images: const []),
    );

    final data = await adapter.fetchChapterImages(
      '/read-manga/test_series/uu/br_chapter-1/pg-1/',
      config,
    );
    expect(data, isNull);
  });

  test('webviewDom returns null on timeout/late result', () async {
    final config = loadMangagoConfig();
    final adapter = createAdapter(
      rawConfig: config,
      extractor: ({
        required url,
        required imageSelector,
        required imageAttribute,
        nextSelector,
        lastSelector,
        headers,
        timeout = const Duration(seconds: 20),
        cancelToken,
      }) async => null,
    );

    final data = await adapter.fetchChapterImages(
      '/read-manga/test_series/uu/br_chapter-1/pg-1/',
      config,
    );
    expect(data, isNull);
  });

  test(
    'webviewDom throws cancel DioException on explicit user cancel',
    () async {
      final config = loadMangagoConfig();
      final adapter = createAdapter(
        rawConfig: config,
        extractor: ({
          required url,
          required imageSelector,
          required imageAttribute,
          nextSelector,
          lastSelector,
          headers,
          timeout = const Duration(seconds: 20),
          cancelToken,
        }) async => const WebViewDomPageResult.cancelled(),
      );

      await expectLater(
        () => adapter.fetchChapterImages(
          '/read-manga/test_series/uu/br_chapter-1/pg-1/',
          config,
        ),
        throwsA(
          isA<DioException>().having(
            (e) => e.type,
            'type',
            DioExceptionType.cancel,
          ),
        ),
      );
    },
  );
}
