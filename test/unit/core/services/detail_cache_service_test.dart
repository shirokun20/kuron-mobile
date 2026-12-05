import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:logger/logger.dart';
import 'package:nhasixapp/core/di/service_locator.dart' show getIt;
import 'package:nhasixapp/core/services/detail_cache_service.dart';
import 'package:nhasixapp/data/models/content_model.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUpAll(() {
    if (!getIt.isRegistered<Logger>()) {
      getIt.registerSingleton<Logger>(Logger(level: Level.off));
    }
  });

  tearDownAll(() {
    getIt.reset();
  });

  Content makeContent({
    required String id,
    required String sourceId,
    required String title,
  }) {
    return Content(
      id: id,
      sourceId: sourceId,
      title: title,
      coverUrl: 'https://cdn.example.com/$sourceId/$id/cover.jpg',
      tags: const [],
      artists: const [],
      characters: const [],
      parodies: const [],
      groups: const [],
      language: 'en',
      pageCount: 10,
      imageUrls: ['https://cdn.example.com/$sourceId/$id/1.jpg'],
      uploadDate: DateTime(2026, 1, 1),
    );
  }

  late DetailCacheService service;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    service = DetailCacheService();
  });

  group('DetailCacheService scoped isolation', () {
    test(
      'separates cached details for same contentId across sources',
      () async {
        await service.cacheDetail(
          makeContent(id: '123', sourceId: 'A', title: 'Title A'),
        );
        await service.cacheDetail(
          makeContent(id: '123', sourceId: 'B', title: 'Title B'),
        );

        final cachedA = await service.getCachedDetail('123', sourceId: 'A');
        final cachedB = await service.getCachedDetail('123', sourceId: 'B');

        expect(cachedA?.sourceId, 'A');
        expect(cachedA?.title, 'Title A');
        expect(cachedB?.sourceId, 'B');
        expect(cachedB?.title, 'Title B');
      },
    );

    test(
      'handles delimiters in sourceId and contentId without collision',
      () async {
        await service.cacheDetail(
          makeContent(id: 'b:c', sourceId: 'a', title: 'First'),
        );
        await service.cacheDetail(
          makeContent(id: 'c', sourceId: 'a:b', title: 'Second'),
        );

        final first = await service.getCachedDetail('b:c', sourceId: 'a');
        final second = await service.getCachedDetail('c', sourceId: 'a:b');

        expect(first?.title, 'First');
        expect(second?.title, 'Second');
      },
    );
  });

  group('DetailCacheService legacy compatibility', () {
    Map<String, dynamic> legacyContentMap({
      required String id,
      required String sourceId,
      required String title,
    }) {
      return ContentModel.fromEntity(
        makeContent(id: id, sourceId: sourceId, title: title),
      ).toJson()..['tags'] = <dynamic>[];
    }

    test('reuses legacy entry when raw JSON explicitly proves matching source and id', () async {
      SharedPreferences.setMockInitialValues({
        'detail_cache_123': json.encode({
          'content': legacyContentMap(
            id: '123',
            sourceId: 'A',
            title: 'Legacy A',
          ),
          'cachedAt': DateTime.now().toIso8601String(),
          'contentId': '123',
        }),
        'detail_cache_metadata': json.encode(['123']),
      });

      final cached = await service.getCachedDetail('123', sourceId: 'A');

      expect(cached, isNotNull);
      expect(cached!.sourceId, 'A');
      expect(cached.title, 'Legacy A');
    });

    test('rejects legacy entry from foreign source', () async {
      SharedPreferences.setMockInitialValues({
        'detail_cache_123': json.encode({
          'content': legacyContentMap(
            id: '123',
            sourceId: 'B',
            title: 'Legacy B',
          ),
          'cachedAt': DateTime.now().toIso8601String(),
          'contentId': '123',
        }),
      });

      final cached = await service.getCachedDetail('123', sourceId: 'A');
      expect(cached, isNull);
    });

    test(
      'rejects legacy entry with absent source_id even when requesting nhentai',
      () async {
        final mapWithoutSource = legacyContentMap(
          id: '123',
          sourceId: 'nhentai',
          title: 'Legacy Without Source',
        )..remove('source_id');

        SharedPreferences.setMockInitialValues({
          'detail_cache_123': json.encode({
            'content': mapWithoutSource,
            'cachedAt': DateTime.now().toIso8601String(),
            'contentId': '123',
          }),
        });

        final cached = await service.getCachedDetail(
          '123',
          sourceId: 'nhentai',
        );
        expect(cached, isNull);
      },
    );

    test('rejects expired or incomplete legacy entry', () async {
      SharedPreferences.setMockInitialValues({
        'detail_cache_123': json.encode({
          'content': legacyContentMap(
            id: '123',
            sourceId: 'A',
            title: 'Expired A',
          ),
          'cachedAt': DateTime.now()
              .subtract(const Duration(hours: 25))
              .toIso8601String(),
          'contentId': '123',
        }),
        'detail_cache_456': '{not-valid-json',
        'detail_cache_metadata': json.encode(['123', '456']),
      });

      expect(await service.getCachedDetail('123', sourceId: 'A'), isNull);
      expect(await service.getCachedDetail('456', sourceId: 'A'), isNull);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('detail_cache_123'), isNull);
    });
  });

  group('DetailCacheService cleanup and clearAllCache', () {
    test(
      'evicts oldest entries beyond 50 across legacy and scoped formats',
      () async {
        SharedPreferences.setMockInitialValues({
          'detail_cache_legacy-0': json.encode({
            'content': {
              'id': 'legacy-0',
              'source_id': 'A',
              'title': 'Legacy 0',
              'cover_url': 'https://cdn.example.com/0.jpg',
              'tags': [],
              'artists': [],
              'characters': [],
              'parodies': [],
              'groups': [],
              'language': 'en',
              'page_count': 1,
              'image_urls': ['https://cdn.example.com/0/1.jpg'],
              'upload_date': DateTime(2026, 1, 1).toIso8601String(),
            },
            'cachedAt': DateTime.now().toIso8601String(),
            'contentId': 'legacy-0',
          }),
          'detail_cache_metadata': json.encode(['legacy-0']),
        });

        for (var i = 0; i < 50; i++) {
          await service.cacheDetail(
            makeContent(id: 'id-$i', sourceId: 'A', title: 'Title $i'),
          );
        }

        expect(
          await service.getCachedDetail('legacy-0', sourceId: 'A'),
          isNull,
        );
        expect(
          await service.getCachedDetail('id-49', sourceId: 'A'),
          isNotNull,
        );
      },
    );

    test('clearAllCache removes both legacy and scoped entries', () async {
      SharedPreferences.setMockInitialValues({
        'detail_cache_legacy-1': json.encode({
          'content': {
            'id': 'legacy-1',
            'source_id': 'A',
            'title': 'Legacy 1',
            'cover_url': 'https://cdn.example.com/1.jpg',
            'tags': [],
            'artists': [],
            'characters': [],
            'parodies': [],
            'groups': [],
            'language': 'en',
            'page_count': 1,
            'image_urls': ['https://cdn.example.com/1/1.jpg'],
            'upload_date': DateTime(2026, 1, 1).toIso8601String(),
          },
          'cachedAt': DateTime.now().toIso8601String(),
          'contentId': 'legacy-1',
        }),
        'detail_cache_metadata': json.encode(['legacy-1']),
      });
      await service.cacheDetail(
        makeContent(id: '123', sourceId: 'A', title: 'Scoped A'),
      );

      await service.clearAllCache();

      expect(await service.getCachedDetail('legacy-1', sourceId: 'A'), isNull);
      expect(await service.getCachedDetail('123', sourceId: 'A'), isNull);
      final stats = await service.getCacheStats();
      expect(stats['totalEntries'], 0);
    });
  });
}
