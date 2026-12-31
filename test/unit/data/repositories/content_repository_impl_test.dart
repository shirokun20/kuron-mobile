import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart' as core;
import 'package:logger/logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/core/di/service_locator.dart' show getIt;
import 'package:nhasixapp/data/datasources/remote/exceptions.dart';
import 'package:nhasixapp/data/datasources/remote/remote_data_source.dart';
import 'package:nhasixapp/data/models/content_model.dart';
import 'package:nhasixapp/data/repositories/content_repository_impl.dart';
import 'package:nhasixapp/domain/entities/entities.dart';
import 'package:nhasixapp/domain/value_objects/value_objects.dart';
import 'package:nhasixapp/core/services/cache/cache_manager.dart'
    as multi_cache;
import 'package:nhasixapp/core/services/detail_cache_service.dart';
import 'package:nhasixapp/core/services/request_deduplication_service.dart';

class MockRemoteConfigService extends Mock implements RemoteConfigService {}

class MockRemoteDataSource extends Mock implements RemoteDataSource {}

class MockDetailCacheService extends Mock implements DetailCacheService {}

class MockContentCacheManager extends Mock
    implements multi_cache.CacheManager<Map<String, dynamic>> {}

class MockTagCacheManager extends Mock
    implements multi_cache.CacheManager<List<Tag>> {}

class MockContentSource extends Mock implements core.ContentSource {}

void main() {
  setUpAll(() {
    // RequestDeduplicationService resolves Logger via GetIt
    // (commit 5f34d29a moved Logger to DI without updating tests).
    getIt.registerSingleton<Logger>(Logger(level: Level.off));
    registerFallbackValue(const core.SearchFilter());
    registerFallbackValue(
      Content(
        id: 'fallback',
        sourceId: 'fallback',
        title: 'Fallback',
        coverUrl: '',
        tags: const [],
        artists: const [],
        characters: const [],
        parodies: const [],
        groups: const [],
        language: 'en',
        pageCount: 0,
        imageUrls: const [],
        uploadDate: DateTime(2026),
      ),
    );
    registerFallbackValue(core.SortOption.newest);
  });

  tearDownAll(() {
    getIt.reset();
  });

  late core.ContentSourceRegistry registry;
  late MockRemoteConfigService remoteConfigService;
  late MockRemoteDataSource remoteDataSource;
  late MockDetailCacheService detailCacheService;
  late MockContentCacheManager contentCacheManager;
  late MockTagCacheManager tagCacheManager;
  late MockContentSource source;
  late ContentRepositoryImpl repository;

  const sourceId = 'komiktap';
  const contentId = 'you-wont-break-me';

  final staleCachedContent = Content(
    id: contentId,
    sourceId: sourceId,
    title: "You Won't Break Me",
    coverUrl: 'https://cdn.example.com/cover.jpg',
    tags: const [],
    artists: const [],
    characters: const [],
    parodies: const [],
    groups: const [],
    language: 'id',
    pageCount: 18,
    imageUrls: const ['https://cdn.example.com/cover.jpg'],
    uploadDate: DateTime(2026, 5, 19),
    chapters: null,
  );

  final freshContent = Content(
    id: contentId,
    sourceId: sourceId,
    title: "You Won't Break Me",
    coverUrl: 'https://cdn.example.com/cover.jpg',
    tags: const [],
    artists: const [],
    characters: const [],
    parodies: const [],
    groups: const [],
    language: 'id',
    pageCount: 2,
    imageUrls: const [],
    uploadDate: DateTime(2026, 5, 19),
    chapters: [
      const core.Chapter(
        id: 'you-wont-break-me-chapter-37',
        title: 'Chapter 37',
        url: 'https://komiktap.info/you-wont-break-me-chapter-37/',
      ),
      const core.Chapter(
        id: 'you-wont-break-me-chapter-36',
        title: 'Chapter 36',
        url: 'https://komiktap.info/you-wont-break-me-chapter-36/',
      ),
    ],
  );

  final staleEmptyChapterContent = staleCachedContent.copyWith(
    chapters: const <core.Chapter>[],
  );

  setUp(() {
    registry = core.ContentSourceRegistry();
    remoteConfigService = MockRemoteConfigService();
    remoteDataSource = MockRemoteDataSource();
    detailCacheService = MockDetailCacheService();
    contentCacheManager = MockContentCacheManager();
    tagCacheManager = MockTagCacheManager();
    source = MockContentSource();

    when(() => source.id).thenReturn(sourceId);
    when(() => source.displayName).thenReturn('KomikTap');
    registry.register(source);

    when(() => remoteConfigService.isFeatureEnabled(any(), any()))
        .thenReturn(false);

    when(() => contentCacheManager.get(any())).thenAnswer((_) async => null);
    when(() => contentCacheManager.set(any(), any(), ttl: any(named: 'ttl')))
        .thenAnswer((_) async {});
    when(() => detailCacheService.cacheDetail(freshContent))
        .thenAnswer((_) async {});

    repository = ContentRepositoryImpl(
      contentSourceRegistry: registry,
      remoteConfigService: remoteConfigService,
      remoteDataSource: remoteDataSource,
      detailCacheService: detailCacheService,
      requestDeduplicationService: RequestDeduplicationService(),
      contentCacheManager: contentCacheManager,
      tagCacheManager: tagCacheManager,
    );
  });

  test('getContentDetail bypasses stale chapter cache when chapter feature is enabled', () async {
    when(() => remoteConfigService.isFeatureEnabled(sourceId, any()))
        .thenReturn(true);

    when(
      () => detailCacheService.getCachedDetail(
        contentId,
        sourceId: any(named: 'sourceId'),
      ),
    ).thenAnswer((_) async => staleCachedContent);
    when(() => source.getDetail(contentId, onCancel: any(named: 'onCancel')))
        .thenAnswer((_) async => freshContent);

    final result = await repository.getContentDetail(
      ContentId.fromString(contentId),
    );

    expect(result.chapters, isNotNull);
    expect(result.chapters, hasLength(2));
    expect(result.chapters!.first.id, 'you-wont-break-me-chapter-37');
    verify(() => source.getDetail(contentId, onCancel: any(named: 'onCancel')))
        .called(1);
    verify(
      () => detailCacheService.getCachedDetail(contentId, sourceId: sourceId),
    ).called(1);
  });

  test(
    'getContentDetail bypasses empty chapter cache for chapter sources',
    () async {
      const shiroSourceId = 'shirodoujin';
      final shiroSource = MockContentSource();
      final freshShiroContent = freshContent.copyWith(sourceId: shiroSourceId);
      final staleShiroContent = staleEmptyChapterContent.copyWith(
        sourceId: shiroSourceId,
      );

      when(() => shiroSource.id).thenReturn(shiroSourceId);
      when(() => shiroSource.displayName).thenReturn('ShiroDoujin');
      when(() => remoteConfigService.isFeatureEnabled(shiroSourceId, any()))
          .thenReturn(true);
      when(
        () =>
            shiroSource.getDetail(contentId, onCancel: any(named: 'onCancel')),
      ).thenAnswer((_) async => freshShiroContent);
      when(() => detailCacheService.cacheDetail(freshShiroContent))
          .thenAnswer((_) async {});
      when(
        () => detailCacheService.getCachedDetail(
          contentId,
          sourceId: any(named: 'sourceId'),
        ),
      ).thenAnswer((_) async => staleShiroContent);
      registry.register(shiroSource);

      final result = await repository.getContentDetail(
        ContentId.fromString(contentId),
        sourceId: shiroSourceId,
      );

      expect(result.chapters, isNotEmpty);
      verify(
        () =>
            shiroSource.getDetail(contentId, onCancel: any(named: 'onCancel')),
      ).called(1);
    },
  );

  test(
    'getContentDetail bypasses invalid memory-cache title and refreshes',
    () async {
      const shiroSourceId = 'shirodoujin';
      final shiroSource = MockContentSource();
      final staleMemoryMap = {
        ...ContentModel.fromEntity(
          staleEmptyChapterContent.copyWith(
            sourceId: shiroSourceId,
            title: 'Unknown',
          ),
        ).toJson(),
      };
      final freshShiroContent = freshContent.copyWith(
        sourceId: shiroSourceId,
        title: 'My Body is Atop Her Tongue Bahasa Indonesia',
      );

      when(() => shiroSource.id).thenReturn(shiroSourceId);
      when(() => shiroSource.displayName).thenReturn('ShiroDoujin');
      when(() => remoteConfigService.isFeatureEnabled(shiroSourceId, any()))
          .thenReturn(true);
      when(() => contentCacheManager.get('detail:$shiroSourceId:$contentId'))
          .thenAnswer((_) async => staleMemoryMap);
      when(
        () => detailCacheService.getCachedDetail(
          contentId,
          sourceId: any(named: 'sourceId'),
        ),
      ).thenAnswer((_) async => null);
      when(
        () =>
            shiroSource.getDetail(contentId, onCancel: any(named: 'onCancel')),
      ).thenAnswer((_) async => freshShiroContent);
      when(() => detailCacheService.cacheDetail(freshShiroContent))
          .thenAnswer((_) async {});
      registry.register(shiroSource);

      final result = await repository.getContentDetail(
        ContentId.fromString(contentId),
        sourceId: shiroSourceId,
      );

      expect(result.title, 'My Body is Atop Her Tongue Bahasa Indonesia');
      verify(
        () =>
            shiroSource.getDetail(contentId, onCancel: any(named: 'onCancel')),
      ).called(1);
    },
  );

  test('getContentDetail bypasses stale nicomanga cache when tags only mirror language', () async {
    const nicomangaSourceId = 'nicomanga';
    final nicomangaSource = MockContentSource();
    final staleNicomangaContent = Content(
      id: contentId,
      sourceId: nicomangaSourceId,
      title: 'Nicomanga Cached Detail',
      coverUrl: 'https://cdn.example.com/cover.jpg',
      tags: const [Tag(id: 0, name: 'japanese', type: 'tag', count: 0)],
      artists: const [],
      characters: const [],
      parodies: const [],
      groups: const [],
      language: 'japanese',
      pageCount: 10,
      imageUrls: const ['https://cdn.example.com/cover.jpg'],
      uploadDate: DateTime(2026, 5, 27),
      chapters: const [
        core.Chapter(
          id: 'nicomanga-chapter-1',
          title: 'Chapter 1',
          url: 'https://nicomanga.com/read-1.html',
        ),
      ],
    );
    final refreshedNicomangaContent = staleNicomangaContent.copyWith(
      tags: const [
        Tag(id: 0, name: 'Comedy', type: 'tag', count: 0),
        Tag(id: 0, name: 'Fantasy', type: 'tag', count: 0),
      ],
    );

    when(() => nicomangaSource.id).thenReturn(nicomangaSourceId);
    when(() => nicomangaSource.displayName).thenReturn('Nicomanga');
    when(
      () => nicomangaSource.getDetail(
        contentId,
        onCancel: any(named: 'onCancel'),
      ),
    ).thenAnswer((_) async => refreshedNicomangaContent);
    when(() => detailCacheService.cacheDetail(refreshedNicomangaContent))
        .thenAnswer((_) async {});
    registry.register(nicomangaSource);

    when(
      () => detailCacheService.getCachedDetail(
        contentId,
        sourceId: any(named: 'sourceId'),
      ),
    ).thenAnswer((_) async => staleNicomangaContent);

    final result = await repository.getContentDetail(
      ContentId.fromString(contentId),
      sourceId: nicomangaSourceId,
    );

    expect(
      result.tags.map((tag) => tag.name),
      containsAll(['Comedy', 'Fantasy']),
    );
    verify(
      () => nicomangaSource.getDetail(
        contentId,
        onCancel: any(named: 'onCancel'),
      ),
    ).called(1);
    verify(
      () => detailCacheService.getCachedDetail(
        contentId,
        sourceId: nicomangaSourceId,
      ),
    ).called(1);
  });

  group('source isolation and Home vs Detail cache namespace', () {
    test('concurrent requests for A/123, B/123, and second A/123 isolate by source', () async {
      final sourceA = MockContentSource();
      final sourceB = MockContentSource();
      when(() => sourceA.id).thenReturn('A');
      when(() => sourceA.displayName).thenReturn('Source A');
      when(() => sourceB.id).thenReturn('B');
      when(() => sourceB.displayName).thenReturn('Source B');
      registry.register(sourceA);
      registry.register(sourceB);

      final completerA = Completer<Content>();
      final completerB = Completer<Content>();
      final contentA = freshContent.copyWith(
        id: '123',
        sourceId: 'A',
        title: 'Content A',
        imageUrls: const ['https://cdn.example.com/a/1.jpg'],
      );
      final contentB = freshContent.copyWith(
        id: '123',
        sourceId: 'B',
        title: 'Content B',
        imageUrls: const ['https://cdn.example.com/b/1.jpg'],
      );

      when(() => sourceA.getDetail('123', onCancel: any(named: 'onCancel')))
          .thenAnswer((_) => completerA.future);
      when(() => sourceB.getDetail('123', onCancel: any(named: 'onCancel')))
          .thenAnswer((_) => completerB.future);
      when(
        () => detailCacheService.getCachedDetail(
          '123',
          sourceId: any(named: 'sourceId'),
        ),
      ).thenAnswer((_) async => null);
      when(() => detailCacheService.cacheDetail(any()))
          .thenAnswer((_) async {});

      final futureA1 = repository.getContentDetail(
        ContentId.fromString('123'),
        sourceId: 'A',
      );
      final futureB = repository.getContentDetail(
        ContentId.fromString('123'),
        sourceId: 'B',
      );
      final futureA2 = repository.getContentDetail(
        ContentId.fromString('123'),
        sourceId: 'A',
      );

      completerA.complete(contentA);
      completerB.complete(contentB);

      final results = await Future.wait([futureA1, futureB, futureA2]);
      expect(results[0].sourceId, 'A');
      expect(results[0].title, 'Content A');
      expect(results[1].sourceId, 'B');
      expect(results[1].title, 'Content B');
      expect(results[2].sourceId, 'A');
      expect(results[2].title, 'Content A');

      verify(() => sourceA.getDetail('123', onCancel: any(named: 'onCancel')))
          .called(1);
      verify(() => sourceB.getDetail('123', onCancel: any(named: 'onCancel')))
          .called(1);
    });

    test('Home summary cannot populate the Detail cache', () async {
      final sourceA = MockContentSource();
      when(() => sourceA.id).thenReturn('A');
      when(() => sourceA.displayName).thenReturn('Source A');
      registry.register(sourceA);
      registry.switchSource('A');

      final homeCard = Content(
        id: '123',
        sourceId: 'A',
        title: 'Home Card 123',
        coverUrl: 'https://cdn.example.com/a/cover.jpg',
        tags: const [],
        artists: const [],
        characters: const [],
        parodies: const [],
        groups: const [],
        language: 'en',
        pageCount: 1,
        imageUrls: const ['https://cdn.example.com/a/1.jpg'],
        uploadDate: DateTime(2026),
      );
      final fullDetail = homeCard.copyWith(
        title: 'Full Detail 123',
        pageCount: 25,
        chapters: const [
          core.Chapter(id: 'ch-1', title: 'Chapter 1', url: '/ch-1'),
        ],
      );

      final memoryCache = <String, Map<String, dynamic>>{};
      when(() => contentCacheManager.get(any())).thenAnswer(
        (invocation) async =>
            memoryCache[invocation.positionalArguments.first as String],
      );
      when(() => contentCacheManager.set(any(), any(), ttl: any(named: 'ttl')))
          .thenAnswer((invocation) async {
            memoryCache[invocation.positionalArguments[0] as String] =
                invocation.positionalArguments[1] as Map<String, dynamic>;
          });
      when(
        () => detailCacheService.getCachedDetail(
          '123',
          sourceId: any(named: 'sourceId'),
        ),
      ).thenAnswer((_) async => null);
      when(() => detailCacheService.cacheDetail(any()))
          .thenAnswer((_) async {});
      when(
        () => sourceA.getList(
          page: any(named: 'page'),
          sort: any(named: 'sort'),
          onCancel: any(named: 'onCancel'),
        ),
      ).thenAnswer(
        (_) async => core.ContentListResult(
          contents: [homeCard],
          currentPage: 1,
          totalPages: 1,
          totalCount: 1,
          hasNext: false,
        ),
      );
      when(() => sourceA.getDetail('123', onCancel: any(named: 'onCancel')))
          .thenAnswer((_) async => fullDetail);

      await repository.getContentList();
      final detailResult = await repository.getContentDetail(
        ContentId.fromString('123'),
        sourceId: 'A',
      );

      expect(detailResult.title, 'Full Detail 123');
      expect(detailResult.pageCount, 25);
      verify(() => sourceA.getDetail('123', onCancel: any(named: 'onCancel')))
          .called(1);
    });

    test('cache isolates same contentId across sources A and B', () async {
      final sourceA = MockContentSource();
      final sourceB = MockContentSource();
      when(() => sourceA.id).thenReturn('A');
      when(() => sourceA.displayName).thenReturn('Source A');
      when(() => sourceB.id).thenReturn('B');
      when(() => sourceB.displayName).thenReturn('Source B');
      registry.register(sourceA);
      registry.register(sourceB);

      final detailA = freshContent.copyWith(
        id: '123',
        sourceId: 'A',
        title: 'Detail A',
        imageUrls: const ['https://cdn.example.com/a/1.jpg'],
      );
      final detailB = freshContent.copyWith(
        id: '123',
        sourceId: 'B',
        title: 'Detail B',
        imageUrls: const ['https://cdn.example.com/b/1.jpg'],
      );

      final memoryCache = <String, Map<String, dynamic>>{};
      when(() => contentCacheManager.get(any())).thenAnswer(
        (invocation) async =>
            memoryCache[invocation.positionalArguments.first as String],
      );
      when(() => contentCacheManager.set(any(), any(), ttl: any(named: 'ttl')))
          .thenAnswer((invocation) async {
            memoryCache[invocation.positionalArguments[0] as String] =
                invocation.positionalArguments[1] as Map<String, dynamic>;
          });
      when(
        () => detailCacheService.getCachedDetail(
          '123',
          sourceId: any(named: 'sourceId'),
        ),
      ).thenAnswer((_) async => null);
      when(() => detailCacheService.cacheDetail(any()))
          .thenAnswer((_) async {});
      when(() => sourceA.getDetail('123', onCancel: any(named: 'onCancel')))
          .thenAnswer((_) async => detailA);
      when(() => sourceB.getDetail('123', onCancel: any(named: 'onCancel')))
          .thenAnswer((_) async => detailB);

      final firstA = await repository.getContentDetail(
        ContentId.fromString('123'),
        sourceId: 'A',
      );
      final firstB = await repository.getContentDetail(
        ContentId.fromString('123'),
        sourceId: 'B',
      );
      final secondA = await repository.getContentDetail(
        ContentId.fromString('123'),
        sourceId: 'A',
      );

      expect(firstA.title, 'Detail A');
      expect(firstB.title, 'Detail B');
      expect(secondA.title, 'Detail A');
      verify(() => sourceA.getDetail('123', onCancel: any(named: 'onCancel')))
          .called(1);
      verify(() => sourceB.getDetail('123', onCancel: any(named: 'onCancel')))
          .called(1);
    });

    test(
      'searchContent dispatches to explicitSourceId, not active source',
      () async {
        final sourceA = MockContentSource();
        final sourceB = MockContentSource();
        when(() => sourceA.id).thenReturn('A');
        when(() => sourceA.displayName).thenReturn('Source A');
        when(() => sourceB.id).thenReturn('B');
        when(() => sourceB.displayName).thenReturn('Source B');
        registry.register(sourceA);
        registry.register(sourceB);
        registry.switchSource('B');
        // Distinguishable configs: A's genre rewrite tags items as
        // 'categoryx', B's as 'genre'. Explicit dispatch must read A's.
        when(() => remoteConfigService.getRawConfig('A')).thenReturn({
          'navigation': {
            'genreQueryPrefix': 'genre:',
            'genreTagType': 'categoryx',
          },
        });
        when(() => remoteConfigService.getRawConfig('B')).thenReturn({
          'navigation': {'genreQueryPrefix': 'genre:', 'genreTagType': 'genre'},
        });

        for (final s in [sourceA, sourceB]) {
          when(() => s.search(any(), onCancel: any(named: 'onCancel')))
              .thenAnswer(
                (_) async => const core.ContentListResult(
                  contents: [],
                  currentPage: 1,
                  totalPages: 1,
                  totalCount: 0,
                ),
              );
        }

        await repository.searchContent(
          const SearchFilter(query: 'genre:action', explicitSourceId: 'A'),
        );
        // Single verify (mocktail consumes verified invocations): capture
        // doubles as the called-once assertion via length below.
        final captured = verify(
          () => sourceA.search(captureAny(), onCancel: any(named: 'onCancel')),
        ).captured;
        expect(captured, hasLength(1));
        verifyNever(
          () => sourceB.search(any(), onCancel: any(named: 'onCancel')),
        );
        final coreFilter = captured.single as core.SearchFilter;
        expect(coreFilter.includeTags, hasLength(1));
        expect(coreFilter.includeTags.single.type, 'categoryx');
        expect(coreFilter.includeTags.single.name, 'action');
        verify(() => remoteConfigService.getRawConfig('A'))
            .called(greaterThan(0));
        verifyNever(() => remoteConfigService.getRawConfig('B'));
      },
    );

    test('searchContent without explicitSourceId uses active source', () async {
      final sourceA = MockContentSource();
      final sourceB = MockContentSource();
      when(() => sourceA.id).thenReturn('A');
      when(() => sourceA.displayName).thenReturn('Source A');
      when(() => sourceB.id).thenReturn('B');
      when(() => sourceB.displayName).thenReturn('Source B');
      registry.register(sourceA);
      registry.register(sourceB);
      registry.switchSource('B');
      when(() => remoteConfigService.getRawConfig(any())).thenReturn(null);

      for (final s in [sourceA, sourceB]) {
        when(() => s.search(any(), onCancel: any(named: 'onCancel')))
            .thenAnswer(
              (_) async => const core.ContentListResult(
                contents: [],
                currentPage: 1,
                totalPages: 1,
                totalCount: 0,
              ),
            );
      }

      await repository.searchContent(const SearchFilter(query: 'alice'));
      verify(() => sourceB.search(any(), onCancel: any(named: 'onCancel')))
          .called(1);
      verifyNever(
        () => sourceA.search(any(), onCancel: any(named: 'onCancel')),
      );
    });

    test(
      'unavailable explicit sourceId follows error path without fallback',
      () async {
        await expectLater(
          () => repository.getContentDetail(
            ContentId.fromString(contentId),
            sourceId: 'missing-source',
          ),
          throwsA(isA<NetworkException>()),
        );
        verifyNever(
          () => source.getDetail(any(), onCancel: any(named: 'onCancel')),
        );
      },
    );
  });
}
