import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_special/src/hanime/hanime_adapter.dart';
import 'package:kuron_special/src/hanime/hanime_catalog.dart';
import 'package:kuron_special/src/hanime/hanime_duration.dart';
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
      String? slug,
      String? name,
      String? brand,
      List<String>? tags,
      String? searchTitles,
      String? description,
      Object? createdAt,
      Object? releasedAt,
      Object? releasedAtUnix,
      Object? createdAtUnix,
    }) {
      final brandName =
          brand ??
          (i % 3 == 0 ? 'Studio A' : (i % 3 == 1 ? 'Studio B' : 'Studio C'));
      final tagList =
          tags ?? ['tag-common', if (i.isEven) 'vanilla' else 'ntr'];
      return {
        'id': 1000 + i,
        'slug': slug ?? 'slug-$i',
        'name': name ?? 'Test title $i',
        'search_titles': searchTitles ?? 'Test title $i alt',
        'description': description ?? 'Description for title $i',
        'cover_url': 'https://cdn.example.com/cover-$i.jpg',
        'poster_url': 'https://cdn.example.com/poster-$i.jpg',
        'brand': brandName,
        'brand_id': (i % 3) + 1,
        'tags': tagList,
        'created_at': createdAt ?? 1700000000 + i,
        'released_at': ?releasedAt,
        'released_at_unix': ?releasedAtUnix,
        'created_at_unix': ?createdAtUnix,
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
      expect(content.groups, isEmpty);
      final studioTags = content.tags.where((t) => t.type == 'studio').toList();
      expect(studioTags.map((t) => t.name), ['Studio A']);
      expect(
        content.tags.map((t) => t.name),
        containsAll(['tag-common', 'vanilla']),
      );
      expect(
        content.tags.where((t) => t.type == 'tag').map((t) => t.name),
        isNot(contains('Studio A')),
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

      // Fixture slugs slug-2/-5/-8/... share stem + brand (Studio C),
      // so they group as one franchise sorted by episode number.
      final chapters = await adapter.fetchChapters('slug-5', config);
      expect(chapters.map((c) => c.id), [
        'slug-2',
        'slug-5',
        'slug-8',
        'slug-11',
        'slug-14',
        'slug-17',
        'slug-20',
        'slug-23',
        'slug-26',
        'slug-29',
      ]);
      expect(chapters[1].url, 'https://hanime.tv/videos/hentai/slug-5');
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

    test('strips html description into subTitle', () async {
      mockCatalog(
        catalogBody([
          record(
            0,
            description:
                '<p>Hello &amp; <b>world</b></p>\r\n'
                '<p>Second&nbsp;line &#65; &lt;tag&gt;</p>',
          ),
          record(1, description: '<p>  </p>'),
        ]),
      );

      final result = await adapter.search(const SearchFilter(page: 1), config);
      final byId = {for (final c in result.items) c.id: c};
      expect(byId['slug-0']!.subTitle, 'Hello & world Second line A <tag>');
      expect(byId['slug-1']!.subTitle, isNull);
    });

    test('studio: prefix and studio typed tags filter by brand', () async {
      mockCatalog(catalogBody(thirtyRecords()));

      final byPrefix = await adapter.search(
        const SearchFilter(query: 'studio:Studio B', page: 1),
        config,
      );
      expect(byPrefix.totalItems, 10);
      expect(
        byPrefix.items.every(
          (c) => c.tags.any((t) => t.type == 'studio' && t.name == 'Studio B'),
        ),
        isTrue,
      );

      final byTypedTag = await adapter.search(
        SearchFilter(
          page: 1,
          includeTags: const [
            FilterItem(id: 1, name: 'Studio A', type: 'studio'),
          ],
        ),
        config,
      );
      expect(byTypedTag.totalItems, 10);
    });

    test('unix timestamps win over ISO strings for uploadDate', () async {
      mockCatalog(
        catalogBody([
          record(
            0,
            releasedAtUnix: 1700000000,
            createdAtUnix: 1800000000,
            createdAt: '2020-01-01T00:00:00.000Z',
          ),
          record(
            1,
            createdAtUnix: 1800000000,
            createdAt: '2020-01-01T00:00:00.000Z',
          ),
          record(
            2,
            createdAt: '2014-05-06T12:56:09.000Z',
            releasedAt: '2014-04-25T00:00:05.000Z',
          ),
        ]),
      );

      final result = await adapter.search(const SearchFilter(page: 1), config);
      final byId = {for (final c in result.items) c.id: c};
      DateTime epoch(int s) =>
          DateTime.fromMillisecondsSinceEpoch(s * 1000, isUtc: true);
      expect(byId['slug-0']!.uploadDate, epoch(1700000000));
      expect(byId['slug-1']!.uploadDate, epoch(1800000000));
      expect(
        byId['slug-2']!.uploadDate,
        DateTime.parse('2014-04-25T00:00:05.000Z').toUtc(),
      );
    });

    test(
      'franchise chapters group by stem+brand and sort numerically',
      () async {
        mockCatalog(
          catalogBody([
            record(0, slug: 'franchise-10', brand: 'Studio A'),
            record(1, slug: 'franchise-2', brand: 'Studio A'),
            record(2, slug: 'franchise', brand: 'Studio A'),
            record(3, slug: 'franchise-3', brand: 'Studio B'),
            record(4, slug: 'franchise-extra-1', brand: 'Studio A'),
            record(5, slug: 'unrelated-1', brand: 'Studio A'),
          ]),
        );

        final chapters = await adapter.fetchChapters('franchise-2', config);
        expect(chapters.map((c) => c.id), [
          'franchise',
          'franchise-2',
          'franchise-10',
        ]);

        // No same-brand siblings: single episode, as before.
        final single = await adapter.fetchChapters('unrelated-1', config);
        expect(single.map((c) => c.id), ['unrelated-1']);
      },
    );

    test('year and id suffixes never group as episodes', () async {
      mockCatalog(
        catalogBody([
          record(0, slug: 'show-2024', brand: 'Studio A'),
          record(1, slug: 'show-2025', brand: 'Studio A'),
          record(2, slug: 'futabu-1-6439', brand: 'Studio A'),
          record(3, slug: 'futabu-2-6439', brand: 'Studio A'),
        ]),
      );

      expect(
        (await adapter.fetchChapters('show-2024', config)).map((c) => c.id),
        ['show-2024'],
      );
      expect(
        (await adapter.fetchChapters('futabu-1-6439', config)).map((c) => c.id),
        ['futabu-1-6439'],
      );
    });

    test('duration parser reads ISO, colon, and MIN badge shapes', () {
      expect(
        parseHanimeDurationSeconds('{"duration":"PT29M50S"}'),
        29 * 60 + 50,
      );
      expect(parseHanimeDurationSeconds('{"duration":"PT1H2M3S"}'), 3723);
      expect(parseHanimeDurationSeconds('{"duration":"PT45S"}'), 45);
      expect(parseHanimeDurationSeconds('{"duration":"12:40"}'), 760);
      expect(parseHanimeDurationSeconds('{"duration":"1:02:15"}'), 3735);
      expect(parseHanimeDurationSeconds('<div>30 MIN</div>'), 1800);
      expect(parseHanimeDurationSeconds('no duration here'), isNull);
      expect(parseHanimeDurationSeconds('{"duration":"PT"}'), isNull);
      expect(parseHanimeDurationSeconds('{"duration":"PT200H"}'), isNull);
      expect(parseHanimeDurationSeconds('{"duration":"PT0S"}'), isNull);
      // A bare PT earlier in the page must not shadow a later duration.
      expect(parseHanimeDurationSeconds('PT junk PT29M50S'), 1790);
    });

    test(
      'duration cache propagates cancel and never negative-caches it',
      () async {
        var fetches = 0;
        final cache = HanimeDurationCache(
          fetcher: (slug, {CancelToken? cancelToken}) async {
            fetches++;
            throw DioException(
              requestOptions: RequestOptions(path: slug),
              type: DioExceptionType.cancel,
            );
          },
        );

        await expectLater(
          cache.durationSeconds('aaaa'),
          throwsA(
            isA<DioException>().having(
              (e) => e.type,
              'type',
              DioExceptionType.cancel,
            ),
          ),
        );
        // Not cached: a retry hits the fetcher again.
        await expectLater(
          cache.durationSeconds('aaaa'),
          throwsA(isA<DioException>()),
        );
        expect(fetches, 2);
      },
    );

    test('duration cache single-flights concurrent lookups', () async {
      var fetches = 0;
      final gate = Completer<void>();
      final cache = HanimeDurationCache(
        fetcher: (slug, {CancelToken? cancelToken}) async {
          fetches++;
          await gate.future;
          return 754;
        },
      );

      final first = cache.durationSeconds('aaaa');
      final second = cache.durationSeconds('aaaa');
      gate.complete();
      expect(await first, 754);
      expect(await second, 754);
      expect(fetches, 1);
    });

    test('duration cache bounds: TTL, negative cache, LRU eviction', () async {
      var fetches = 0;
      final cache = HanimeDurationCache(
        maxEntries: 2,
        fetcher: (slug, {CancelToken? cancelToken}) async {
          fetches++;
          return slug == 'missing' ? null : slug.length * 60;
        },
      );

      expect(await cache.durationSeconds('aaaa'), 240);
      expect(await cache.durationSeconds('aaaa'), 240);
      expect(fetches, 1);

      // Negative result is cached briefly, not retried per open.
      expect(await cache.durationSeconds('missing'), isNull);
      expect(await cache.durationSeconds('missing'), isNull);
      expect(fetches, 2);

      // Third distinct slug evicts the least-recently-used entry.
      expect(await cache.durationSeconds('bb'), 120);
      expect(fetches, 3);
      expect(await cache.durationSeconds('aaaa'), 240);
      expect(fetches, 4);
    });

    test('duration cache expires entries past TTL', () async {
      var fetches = 0;
      final cache = HanimeDurationCache(
        ttl: Duration.zero,
        fetcher: (slug, {CancelToken? cancelToken}) async {
          fetches++;
          return 60;
        },
      );

      await cache.durationSeconds('aaaa');
      await cache.durationSeconds('aaaa');
      expect(fetches, 2);
    });

    test('fetchDetail enriches duration and stays fail-soft', () async {
      mockCatalog(catalogBody(thirtyRecords()));

      var fetches = 0;
      final adapterWithDuration = HanimeAdapter.withCatalog(
        catalog: adapter.catalog,
        logger: Logger(),
        durationCache: HanimeDurationCache(
          fetcher: (slug, {CancelToken? cancelToken}) async {
            fetches++;
            return 754;
          },
        ),
      );
      final detail = await adapterWithDuration.fetchDetail('slug-5', config);
      expect(detail.content.duration, '12:34');
      await adapterWithDuration.fetchDetail('slug-5', config);
      expect(fetches, 1);

      final adapterWithFailure = HanimeAdapter.withCatalog(
        catalog: adapter.catalog,
        logger: Logger(),
        durationCache: HanimeDurationCache(
          fetcher: (slug, {CancelToken? cancelToken}) async {
            throw Exception('cloudflare');
          },
        ),
      );
      final failed = await adapterWithFailure.fetchDetail('slug-5', config);
      expect(failed.content.id, 'slug-5');
      expect(failed.content.duration, isNull);
    });
  });
}
