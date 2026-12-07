import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_special/src/hanime/hanime_adapter.dart';
import 'package:kuron_special/src/hanime/hanime_catalog.dart';
import 'package:kuron_special/src/hanime/hanime_source_factory.dart';
import 'package:logger/logger.dart';

void main() {
  group('HanimeAdapter', () {
    late Dio dio;
    late DioAdapter mock;
    late HanimeAdapter adapter;

    const config = <String, dynamic>{
      'source': 'hanime',
      'baseUrl': 'https://hanime.tv',
    };

    Map<String, dynamic> record(
      int i, {
      String? name,
      String? brand,
      List<String>? tags,
      String? searchTitles,
      String? description,
    }) {
      final brandName =
          brand ??
          (i % 3 == 0 ? 'Studio A' : (i % 3 == 1 ? 'Studio B' : 'Studio C'));
      final tagList =
          tags ?? ['tag-common', if (i.isEven) 'vanilla' else 'ntr'];
      return {
        'id': 1000 + i,
        'slug': 'slug-$i',
        'name': name ?? 'Test title $i',
        'search_titles': searchTitles ?? 'Test title $i alt',
        'description': description ?? 'Description for title $i',
        'cover_url': 'https://cdn.example.com/cover-$i.jpg',
        'poster_url': 'https://cdn.example.com/poster-$i.jpg',
        'brand': brandName,
        'brand_id': (i % 3) + 1,
        'tags': tagList,
        'created_at': 1700000000 + i,
        'favorites': 100 + i,
      };
    }

    String catalogBody(List<Map<String, dynamic>> records) => jsonEncode({
      'data': records,
      'ads': {
        'slot-1': {'href': 'https://ads.example.com/junk'},
      },
    });

    int requestCount = 0;

    void mockCatalog(String body, {String? etag}) {
      mock.onGet(
        HanimeCatalogCache.catalogUrl,
        (server) => server.reply(
          200,
          (RequestOptions options) {
            requestCount++;
            return body;
          },
          headers: {
            'content-type': ['text/plain'],
            if (etag != null) 'etag': [etag],
          },
        ),
      );
    }

    List<Map<String, dynamic>> thirtyRecords() {
      final records = List.generate(30, (i) => record(i));
      records[0] = record(0, name: 'Midnight Bride special');
      records[3] = record(3, searchTitles: 'kyou wa yubiwa special');
      records[4] = record(4, description: 'a story about rings and vows');
      records[5] = record(5, tags: ['tag-common', 'vanilla', 'unique-tag-xyz']);
      return records;
    }

    setUp(() {
      dio = Dio();
      mock = DioAdapter(dio: dio);
      adapter = HanimeAdapter(dio: dio, logger: Logger());
      requestCount = 0;
    });

    test('decodes records and maps slug/name/cover/brand/tags', () async {
      mockCatalog(catalogBody(thirtyRecords()));

      final result = await adapter.search(
        const SearchFilter(query: 'midnight', page: 1),
        config,
      );

      expect(result.items.length, 1);
      final content = result.items.first;
      expect(content.id, 'slug-0');
      expect(content.sourceId, 'hanime');
      expect(content.title, 'Midnight Bride special');
      expect(content.coverUrl, 'https://cdn.example.com/cover-0.jpg');
      expect(content.groups, ['Studio A']);
      expect(
        content.tags.map((t) => t.name),
        containsAll(['tag-common', 'vanilla']),
      );
      expect(content.sourceUrl, 'https://hanime.tv/videos/hentai/slug-0');
      expect(content.url, 'https://hanime.tv/videos/hentai/slug-0');
      expect(result.totalItems, 1);
      expect(result.hasNextPage, isFalse);
    });

    test('strips ad slots and matches search_titles/description', () async {
      mockCatalog(catalogBody(thirtyRecords()));

      final byAltTitle = await adapter.search(
        const SearchFilter(query: 'yubiwa', page: 1),
        config,
      );
      expect(byAltTitle.items.map((c) => c.id), ['slug-3']);

      final byDescription = await adapter.search(
        const SearchFilter(query: 'RINGS', page: 1),
        config,
      );
      expect(byDescription.items.map((c) => c.id), ['slug-4']);

      // Ads envelope never leaks into results.
      final all = await adapter.search(const SearchFilter(page: 1), config);
      expect(all.totalItems, 30);
    });

    test('filters by brand include and exclude', () async {
      mockCatalog(catalogBody(thirtyRecords()));

      final included = await adapter.search(
        SearchFilter(
          page: 1,
          includeTags: const [
            FilterItem(id: 1, name: 'Studio A', type: 'brand'),
          ],
        ),
        config,
      );
      expect(included.totalItems, 10);

      final excluded = await adapter.search(
        SearchFilter(
          page: 1,
          excludeTags: const [
            FilterItem(id: 1, name: 'Studio A', type: 'brand'),
          ],
        ),
        config,
      );
      expect(excluded.totalItems, 20);

      final brandAndTag = await adapter.search(
        SearchFilter(
          page: 1,
          includeTags: const [
            FilterItem(id: 1, name: 'Studio A', type: 'brand'),
            FilterItem(id: 2, name: 'vanilla', type: 'tag'),
          ],
        ),
        config,
      );
      expect(brandAndTag.totalItems, 5);
    });

    test('filters by include/exclude tags', () async {
      mockCatalog(catalogBody(thirtyRecords()));

      final vanilla = await adapter.search(
        SearchFilter(
          page: 1,
          includeTags: const [FilterItem(id: 1, name: 'vanilla', type: 'tag')],
        ),
        config,
      );
      // 15 even-indexed records plus record 5 (tags overridden in fixture).
      expect(vanilla.totalItems, 16);

      final unique = await adapter.search(
        SearchFilter(
          page: 1,
          includeTags: const [
            FilterItem(id: 1, name: 'unique-tag-xyz', type: 'tag'),
          ],
        ),
        config,
      );
      expect(unique.items.map((c) => c.id), ['slug-5']);

      final noNtr = await adapter.search(
        SearchFilter(
          page: 1,
          excludeTags: const [FilterItem(id: 1, name: 'ntr', type: 'tag')],
        ),
        config,
      );
      // All odd-indexed records except record 5 carry ntr in the fixture.
      expect(noNtr.totalItems, 16);

      final contradictory = await adapter.search(
        SearchFilter(
          page: 1,
          includeTags: const [FilterItem(id: 1, name: 'vanilla', type: 'tag')],
          excludeTags: const [
            FilterItem(id: 2, name: 'tag-common', type: 'tag'),
          ],
        ),
        config,
      );
      expect(contradictory.totalItems, 0);
      expect(contradictory.hasNextPage, isFalse);
    });

    test('paginates 24 items per page newest-first', () async {
      mockCatalog(catalogBody(thirtyRecords()));

      final page1 = await adapter.search(const SearchFilter(page: 1), config);
      expect(page1.items.length, 24);
      expect(page1.hasNextPage, isTrue);
      expect(page1.totalPages, 2);
      expect(page1.totalItems, 30);
      expect(page1.items.first.id, 'slug-29');

      final page2 = await adapter.search(const SearchFilter(page: 2), config);
      expect(page2.items.length, 6);
      expect(page2.hasNextPage, isFalse);
      expect(page2.totalPages, 2);
      expect(page2.totalItems, 30);
    });

    test('reuses cached catalog within TTL', () async {
      mockCatalog(catalogBody(thirtyRecords()));

      await adapter.search(const SearchFilter(page: 1), config);
      await adapter.search(const SearchFilter(page: 2), config);
      await adapter.fetchDetail('slug-1', config);

      expect(requestCount, 1);
    });

    test('sends If-None-Match and honors 304', () async {
      const etag = '"v1-test"';
      mockCatalog(catalogBody(thirtyRecords()), etag: etag);
      mock.onGet(
        HanimeCatalogCache.catalogUrl,
        (server) => server.reply(
          304,
          'null',
          headers: const {
            'content-type': ['text/plain'],
          },
        ),
        headers: const {'If-None-Match': etag},
      );

      final first = await adapter.search(const SearchFilter(page: 1), config);
      expect(requestCount, 1);

      adapter.catalog.invalidate();
      final second = await adapter.search(const SearchFilter(page: 1), config);

      // 304 served from snapshot: no second body fetch, same items.
      expect(requestCount, 1);
      expect(second.items.map((c) => c.id), first.items.map((c) => c.id));
    });

    test('detail and chapter images return canonical episode URL', () async {
      mockCatalog(catalogBody(thirtyRecords()));

      final detail = await adapter.fetchDetail('slug-5', config);
      expect(detail.content.id, 'slug-5');
      expect(detail.content.title, 'Test title 5');
      expect(detail.imageUrls, isEmpty);

      final chapterImages = await adapter.fetchChapterImages('slug-5', config);
      expect(chapterImages, isNotNull);
      expect(chapterImages!.videoUrls, [
        'https://hanime.tv/videos/hentai/slug-5',
      ]);
      expect(chapterImages.videoReferer, 'https://hanime.tv/');
      expect(chapterImages.images, isEmpty);

      // Full episode URLs normalize to the same canonical target.
      final fromUrl = await adapter.fetchChapterImages(
        'https://hanime.tv/videos/hentai/slug-5',
        config,
      );
      expect(fromUrl!.videoUrls, ['https://hanime.tv/videos/hentai/slug-5']);

      final chapters = await adapter.fetchChapters('slug-5', config);
      expect(chapters.length, 1);
      expect(chapters.first.id, 'slug-5');
      expect(chapters.first.url, 'https://hanime.tv/videos/hentai/slug-5');
    });

    test('unknown slug detail throws, empty chapter id is null', () async {
      mockCatalog(catalogBody(thirtyRecords()));

      expect(
        () => adapter.fetchDetail('no-such-slug', config),
        throwsA(isA<FormatException>()),
      );
      expect(await adapter.fetchChapterImages('', config), isNull);
      final related = await adapter.fetchRelated('slug-1', config);
      expect(related.length, 12);
      expect(related.any((c) => c.id == 'slug-1'), isFalse);
      expect(await adapter.fetchRelated('no-such-slug', config), isEmpty);
      expect(await adapter.fetchComments('slug-1', config), isEmpty);
    });

    test('unwraps DynamicFormSearchUI raw:q=...&sort=... queries', () async {
      mockCatalog(catalogBody(thirtyRecords()));

      final result = await adapter.search(
        const SearchFilter(query: 'raw:q=Title+2&sort=popular'),
        config,
      );

      expect(result.items.map((c) => c.id), contains('slug-2'));
    });

    test('factory creates hanime source backed by adapter', () async {
      mockCatalog(catalogBody(thirtyRecords()));
      final source = HanimeSourceFactory(
        dio: dio,
        logger: Logger(),
      ).create(Map<String, dynamic>.from(config));

      expect(source.id, 'hanime');

      final list = await source.getList(page: 1);
      expect(list.contents.length, 24);
      expect(list.hasNext, isTrue);
    });

    test(
      'playbackExtractor populates labeled HLS videoSources with fallback',
      () async {
        final adapterWithExtractor = HanimeAdapter.withCatalog(
          catalog: adapter.catalog,
          logger: Logger(),
          playbackExtractor:
              ({
                required String episodeUrl,
                required String slug,
                Map<String, dynamic>? rawConfig,
                CancelToken? cancelToken,
              }) async {
                return const [
                  VideoStreamSource(
                    id: 'hanime-720p',
                    label: '720p',
                    url: 'https://hanime.tv/hls/123/opaque720',
                    kind: VideoStreamKind.hls,
                    mimeType: 'application/x-mpegURL',
                    qualityHeight: 720,
                    referer: 'https://hanime.tv/',
                  ),
                  VideoStreamSource(
                    id: 'hanime-480p',
                    label: '480p',
                    url: 'https://hanime.tv/hls/123/opaque480',
                    kind: VideoStreamKind.hls,
                    mimeType: 'application/x-mpegURL',
                    qualityHeight: 480,
                    referer: 'https://hanime.tv/',
                  ),
                ];
              },
        );

        final chapter = await adapterWithExtractor.fetchChapterImages(
          'slug-5',
          config,
        );
        expect(chapter, isNotNull);
        expect(chapter!.videoSources, hasLength(2));
        expect(chapter.videoSources[0].label, '720p');
        expect(chapter.videoSources[1].label, '480p');
        expect(
          chapter.fallbackPageUrl,
          'https://hanime.tv/videos/hentai/slug-5',
        );
        expect(chapter.videoUrls, [
          'https://hanime.tv/hls/123/opaque720',
          'https://hanime.tv/hls/123/opaque480',
        ]);
      },
    );

    test(
      'playbackExtractor error falls back to canonical episode URL',
      () async {
        final adapterWithFailingExtractor = HanimeAdapter.withCatalog(
          catalog: adapter.catalog,
          logger: Logger(),
          playbackExtractor:
              ({
                required String episodeUrl,
                required String slug,
                Map<String, dynamic>? rawConfig,
                CancelToken? cancelToken,
              }) async {
                throw Exception('WebView timed out');
              },
        );

        final chapter = await adapterWithFailingExtractor.fetchChapterImages(
          'slug-5',
          config,
        );
        expect(chapter, isNotNull);
        expect(chapter!.videoSources, isEmpty);
        expect(
          chapter.fallbackPageUrl,
          'https://hanime.tv/videos/hentai/slug-5',
        );
        expect(chapter.videoUrls, ['https://hanime.tv/videos/hentai/slug-5']);
      },
    );

    test(
      'content-by-tag queries match tag/group without requiring title hit',
      () async {
        mockCatalog(catalogBody(thirtyRecords()));

        final byTagPrefix = await adapter.search(
          const SearchFilter(query: 'tag:vanilla', page: 1),
          config,
        );
        expect(byTagPrefix.totalItems, 16);

        final byGroupPrefix = await adapter.search(
          const SearchFilter(query: 'group:Studio A', page: 1),
          config,
        );
        expect(byGroupPrefix.totalItems, 10);

        final byDuplicateQueryAndTag = await adapter.search(
          SearchFilter(
            query: 'vanilla',
            page: 1,
            includeTags: const [
              FilterItem(id: 1, name: 'vanilla', type: 'tag'),
            ],
          ),
          config,
        );
        expect(byDuplicateQueryAndTag.totalItems, 16);
      },
    );
  });
}
