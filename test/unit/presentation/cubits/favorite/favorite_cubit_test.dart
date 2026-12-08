import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:logger/logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/domain/entities/favorite_collection.dart';
import 'package:nhasixapp/domain/repositories/user_data_repository.dart';
import 'package:nhasixapp/domain/usecases/favorites/add_to_favorites_usecase.dart';
import 'package:nhasixapp/domain/usecases/favorites/get_favorites_usecase.dart';
import 'package:nhasixapp/domain/usecases/favorites/remove_from_favorites_usecase.dart';
import 'package:nhasixapp/domain/usecases/favorites/get_favorite_collections_usecase.dart';
import 'package:nhasixapp/domain/usecases/favorites/create_favorite_collection_usecase.dart';
import 'package:nhasixapp/domain/usecases/favorites/rename_favorite_collection_usecase.dart';
import 'package:nhasixapp/domain/usecases/favorites/delete_favorite_collection_usecase.dart';
import 'package:nhasixapp/domain/usecases/favorites/add_to_favorite_collection_usecase.dart';
import 'package:nhasixapp/domain/usecases/favorites/add_batch_to_favorite_collections_usecase.dart';
import 'package:nhasixapp/domain/usecases/favorites/remove_batch_from_favorite_collection_usecase.dart';
import 'package:nhasixapp/domain/value_objects/favorite_media_filter.dart';
import 'package:nhasixapp/presentation/cubits/favorite/favorite_cubit.dart';

class MockAddToFavoritesUseCase extends Mock implements AddToFavoritesUseCase {}

class MockGetFavoritesUseCase extends Mock implements GetFavoritesUseCase {}

class MockRemoveFromFavoritesUseCase extends Mock
    implements RemoveFromFavoritesUseCase {}

class MockGetFavoriteCollectionsUseCase extends Mock
    implements GetFavoriteCollectionsUseCase {}

class MockCreateFavoriteCollectionUseCase extends Mock
    implements CreateFavoriteCollectionUseCase {}

class MockRenameFavoriteCollectionUseCase extends Mock
    implements RenameFavoriteCollectionUseCase {}

class MockDeleteFavoriteCollectionUseCase extends Mock
    implements DeleteFavoriteCollectionUseCase {}

class MockAddToFavoriteCollectionUseCase extends Mock
    implements AddToFavoriteCollectionUseCase {}

class MockAddBatchToFavoriteCollectionsUseCase extends Mock
    implements AddBatchToFavoriteCollectionsUseCase {}

class MockRemoveBatchFromFavoriteCollectionUseCase extends Mock
    implements RemoveBatchFromFavoriteCollectionUseCase {}

class MockUserDataRepository extends Mock implements UserDataRepository {}

class MockLogger extends Mock implements Logger {}

void main() {
  late FavoriteCubit cubit;
  late MockAddToFavoritesUseCase mockAddToFavoritesUseCase;
  late MockGetFavoritesUseCase mockGetFavoritesUseCase;
  late MockRemoveFromFavoritesUseCase mockRemoveFromFavoritesUseCase;
  late MockGetFavoriteCollectionsUseCase mockGetFavoriteCollectionsUseCase;
  late MockCreateFavoriteCollectionUseCase mockCreateFavoriteCollectionUseCase;
  late MockRenameFavoriteCollectionUseCase mockRenameFavoriteCollectionUseCase;
  late MockDeleteFavoriteCollectionUseCase mockDeleteFavoriteCollectionUseCase;
  late MockAddToFavoriteCollectionUseCase mockAddToFavoriteCollectionUseCase;
  late MockAddBatchToFavoriteCollectionsUseCase
  mockAddBatchToFavoriteCollectionsUseCase;
  late MockRemoveBatchFromFavoriteCollectionUseCase
  mockRemoveBatchFromFavoriteCollectionUseCase;
  late MockUserDataRepository mockUserDataRepository;
  late MockLogger mockLogger;

  final tCollection = FavoriteCollection(
    id: 'collection_1',
    name: 'Favorites 1',
    createdAt: DateTime(2026, 4, 12),
    updatedAt: DateTime(2026, 4, 12),
    itemCount: 1,
  );

  final tContent = Content(
    id: '123',
    title: 'Test Title',
    coverUrl: 'https://example.com/cover.jpg',
    sourceId: 'nhentai',
    tags: [],
    artists: [],
    characters: [],
    parodies: [],
    groups: [],
    language: 'en',
    pageCount: 10,
    imageUrls: [],
    uploadDate: DateTime(2026, 4, 12),
    favorites: 0,
  );

  setUpAll(() {
    registerFallbackValue(AddToFavoritesParams.create(tContent));
    registerFallbackValue(const GetFavoritesParams(page: 1, limit: 20));
    registerFallbackValue(RemoveFromFavoritesParams.fromString('123'));
  });

  setUp(() {
    mockUserDataRepository = MockUserDataRepository();
    // Defaults for the strip counters fetched on every loadFavorites;
    // individual tests override the filtered count with exact stubs.
    when(() => mockUserDataRepository.getFavoritesCount())
        .thenAnswer((_) async => 0);
    when(() => mockUserDataRepository.getUncategorizedCount())
        .thenAnswer((_) async => 0);

    mockAddToFavoritesUseCase = MockAddToFavoritesUseCase();
    mockGetFavoritesUseCase = MockGetFavoritesUseCase();
    mockRemoveFromFavoritesUseCase = MockRemoveFromFavoritesUseCase();
    mockGetFavoriteCollectionsUseCase = MockGetFavoriteCollectionsUseCase();
    mockCreateFavoriteCollectionUseCase = MockCreateFavoriteCollectionUseCase();
    mockRenameFavoriteCollectionUseCase = MockRenameFavoriteCollectionUseCase();
    mockDeleteFavoriteCollectionUseCase = MockDeleteFavoriteCollectionUseCase();
    mockAddToFavoriteCollectionUseCase = MockAddToFavoriteCollectionUseCase();
    mockAddBatchToFavoriteCollectionsUseCase =
        MockAddBatchToFavoriteCollectionsUseCase();
    mockRemoveBatchFromFavoriteCollectionUseCase =
        MockRemoveBatchFromFavoriteCollectionUseCase();
    mockLogger = MockLogger();

    cubit = FavoriteCubit(
      addToFavoritesUseCase: mockAddToFavoritesUseCase,
      getFavoritesUseCase: mockGetFavoritesUseCase,
      removeFromFavoritesUseCase: mockRemoveFromFavoritesUseCase,
      getFavoriteCollectionsUseCase: mockGetFavoriteCollectionsUseCase,
      createFavoriteCollectionUseCase: mockCreateFavoriteCollectionUseCase,
      renameFavoriteCollectionUseCase: mockRenameFavoriteCollectionUseCase,
      deleteFavoriteCollectionUseCase: mockDeleteFavoriteCollectionUseCase,
      addToFavoriteCollectionUseCase: mockAddToFavoriteCollectionUseCase,
      addBatchToFavoriteCollectionsUseCase:
          mockAddBatchToFavoriteCollectionsUseCase,
      removeBatchFromFavoriteCollectionUseCase:
          mockRemoveBatchFromFavoriteCollectionUseCase,
      userDataRepository: mockUserDataRepository,
      logger: mockLogger,
    );
  });

  tearDown(() {
    cubit.close();
  });

  group('FavoriteCubit collections', () {
    test('initial state is FavoriteInitial', () {
      expect(cubit.state, isA<FavoriteInitial>());
    });

    blocTest<FavoriteCubit, FavoriteState>(
      'loadFavorites emits loaded state with collections and active collection',
      build: () {
        when(() => mockGetFavoriteCollectionsUseCase(any()))
            .thenAnswer((_) async => [tCollection]);
        when(() => mockGetFavoritesUseCase(any())).thenAnswer(
          (_) async => [
            {
              'id': '123',
              'source_id': 'nhentai',
              'title': 'Test Title',
              'cover_url': 'https://example.com/cover.jpg',
            },
          ],
        );
        when(
          () => mockUserDataRepository.getFavoritesCount(
            collectionId: 'collection_1',
          ),
        ).thenAnswer((_) async => 1);

        return cubit;
      },
      act: (cubit) =>
          cubit.loadFavorites(refresh: true, collectionId: 'collection_1'),
      expect: () => [
        isA<FavoriteLoading>(),
        isA<FavoriteLoaded>()
            .having((s) => s.collections.length, 'collections length', 1)
            .having((s) => s.favorites.length, 'favorites length', 1)
            .having(
              (s) => s.activeCollectionId,
              'activeCollectionId',
              'collection_1',
            )
            .having((s) => s.totalCount, 'totalCount', 1),
      ],
      verify: (_) {
        verify(() => mockGetFavoriteCollectionsUseCase(any())).called(1);
        verify(
          () => mockUserDataRepository.getFavoritesCount(
            collectionId: 'collection_1',
          ),
        ).called(1);
      },
    );

    blocTest<FavoriteCubit, FavoriteState>(
      'createCollection refreshes current list after repository succeeds',
      build: () {
        when(() => mockCreateFavoriteCollectionUseCase(any())).thenAnswer(
          (_) async => FavoriteCollection(
            id: 'collection_2',
            name: 'Favorites 2',
            createdAt: DateTime(2026, 4, 12),
            updatedAt: DateTime(2026, 4, 12),
          ),
        );
        when(() => mockGetFavoriteCollectionsUseCase(any())).thenAnswer(
          (_) async => [
            tCollection,
            FavoriteCollection(
              id: 'collection_2',
              name: 'Favorites 2',
              createdAt: DateTime(2026, 4, 12),
              updatedAt: DateTime(2026, 4, 12),
            ),
          ],
        );
        when(() => mockGetFavoritesUseCase(any())).thenAnswer((_) async => []);
        when(
          () => mockUserDataRepository.getFavoritesCount(
            collectionId: any(named: 'collectionId'),
          ),
        ).thenAnswer((_) async => 0);

        return cubit;
      },
      act: (cubit) async {
        await cubit.createCollection('Favorites 2');
      },
      expect: () => [
        isA<FavoriteLoading>(),
        isA<FavoriteLoaded>().having(
          (s) => s.collections.length,
          'collections length',
          2,
        ),
      ],
      verify: (_) {
        verify(() => mockCreateFavoriteCollectionUseCase(any())).called(1);
      },
    );

    blocTest<FavoriteCubit, FavoriteState>(
      'loadMoreFavorites deduplicates merged favorites by source and id',
      build: () {
        when(() => mockGetFavoriteCollectionsUseCase(any()))
            .thenAnswer((_) async => []);
        when(
          () => mockUserDataRepository.getFavoritesCount(
            collectionId: any(named: 'collectionId'),
          ),
        ).thenAnswer((_) async => 40);
        when(() => mockGetFavoritesUseCase(any()))
            .thenAnswer((invocation) async {
              final params =
                  invocation.positionalArguments.first as GetFavoritesParams;
              if (params.page == 1) {
                return List.generate(20, (index) {
                  return {
                    'id': '${123 + index}',
                    'source_id': 'nhentai',
                    'title': 'Title $index',
                    'cover_url': 'https://example.com/cover-$index.jpg',
                  };
                });
              }

              return [
                {
                  'id': '130',
                  'source_id': 'nhentai',
                  'title': 'Title 7',
                  'cover_url': 'https://example.com/cover-7.jpg',
                },
                {
                  'id': '200',
                  'source_id': 'nhentai',
                  'title': 'Third Title',
                  'cover_url': 'https://example.com/cover-3.jpg',
                },
              ];
            });

        return cubit;
      },
      act: (cubit) async {
        await cubit.loadFavorites(refresh: true);
        await cubit.loadMoreFavorites();
      },
      expect: () => [
        isA<FavoriteLoading>(),
        isA<FavoriteLoaded>().having(
          (s) => s.favorites.length,
          'favorites length after first page',
          20,
        ),
        isA<FavoriteLoaded>().having(
          (s) => s.isLoadingMore,
          'loading more flag',
          true,
        ),
        isA<FavoriteLoaded>()
            .having((s) => s.favorites.length, 'deduped favorites length', 21)
            .having((s) => s.favorites.last['id'], 'last favorite id', '200'),
      ],
    );

    blocTest<FavoriteCubit, FavoriteState>(
      'searchFavorites finds items outside currently loaded page',
      build: () {
        when(() => mockGetFavoriteCollectionsUseCase(any()))
            .thenAnswer((_) async => []);
        when(
          () => mockUserDataRepository.getFavoritesCount(
            collectionId: any(named: 'collectionId'),
          ),
        ).thenAnswer((_) async => 40);

        when(() => mockGetFavoritesUseCase(any()))
            .thenAnswer((invocation) async {
              final params =
                  invocation.positionalArguments.first as GetFavoritesParams;

              // Initial load page (20 items) does not include target text.
              if (params.limit == 20) {
                return [
                  {
                    'id': '1',
                    'source_id': 'nhentai',
                    'title': 'Alpha',
                    'cover_url': 'https://example.com/a.jpg',
                  },
                ];
              }

              // Search base load (full dataset) contains the target.
              return [
                {
                  'id': '1',
                  'source_id': 'nhentai',
                  'title': 'Alpha',
                  'cover_url': 'https://example.com/a.jpg',
                },
                {
                  'id': '2',
                  'source_id': 'nhentai',
                  'title': 'Target Match',
                  'cover_url': 'https://example.com/b.jpg',
                },
              ];
            });

        return cubit;
      },
      act: (cubit) async {
        await cubit.loadFavorites(refresh: true);
        await cubit.searchFavorites('target');
      },
      expect: () => [
        isA<FavoriteLoading>(),
        isA<FavoriteLoaded>().having(
          (s) => s.favorites.length,
          'initial loaded count',
          1,
        ),
        isA<FavoriteLoaded>()
            .having((s) => s.favorites.length, 'search result count', 1)
            .having((s) => s.favorites.first['id'], 'search result id', '2')
            .having((s) => s.searchQuery, 'search query', 'target')
            .having((s) => s.hasMore, 'has more during search', false),
      ],
    );

    blocTest<FavoriteCubit, FavoriteState>(
      'searchFavorites matches source_id',
      build: () {
        when(() => mockGetFavoriteCollectionsUseCase(any()))
            .thenAnswer((_) async => []);
        when(
          () => mockUserDataRepository.getFavoritesCount(
            collectionId: any(named: 'collectionId'),
          ),
        ).thenAnswer((_) async => 40);

        when(() => mockGetFavoritesUseCase(any()))
            .thenAnswer((invocation) async {
              final params =
                  invocation.positionalArguments.first as GetFavoritesParams;

              if (params.limit == 20) {
                return [
                  {
                    'id': '1',
                    'source_id': 'nhentai',
                    'title': 'Alpha',
                    'cover_url': 'https://example.com/a.jpg',
                  },
                ];
              }

              return [
                {
                  'id': '1',
                  'source_id': 'nhentai',
                  'title': 'Alpha',
                  'cover_url': 'https://example.com/a.jpg',
                },
                {
                  'id': '2',
                  'source_id': 'mangadex',
                  'title': 'Beta',
                  'cover_url': 'https://example.com/b.jpg',
                },
              ];
            });

        return cubit;
      },
      act: (cubit) async {
        await cubit.loadFavorites(refresh: true);
        await cubit.searchFavorites('mangadex');
      },
      expect: () => [
        isA<FavoriteLoading>(),
        isA<FavoriteLoaded>().having(
          (s) => s.favorites.length,
          'initial loaded count',
          1,
        ),
        isA<FavoriteLoaded>()
            .having((s) => s.favorites.length, 'search result count', 1)
            .having((s) => s.favorites.first['id'], 'search result id', '2')
            .having((s) => s.searchQuery, 'search query', 'mangadex'),
      ],
    );

    group('FavoriteCubit media scope (Bookmarks vs Watchlist)', () {
      blocTest<FavoriteCubit, FavoriteState>(
        'setMediaFilter reloads with video scope and records it in state',
        build: () {
          when(() => mockGetFavoriteCollectionsUseCase(any()))
              .thenAnswer((_) async => []);
          when(() => mockGetFavoritesUseCase(any()))
              .thenAnswer((_) async => []);
          when(
            () => mockUserDataRepository.getFavoritesCount(
              mediaFilter: FavoriteMediaFilter.video,
            ),
          ).thenAnswer((_) async => 0);
          when(
            () => mockUserDataRepository.getUncategorizedCount(
              mediaFilter: FavoriteMediaFilter.video,
            ),
          ).thenAnswer((_) async => 0);
          return cubit;
        },
        act: (cubit) => cubit.setMediaFilter(FavoriteMediaFilter.video),
        expect: () => [
          isA<FavoriteLoading>(),
          isA<FavoriteLoaded>().having(
            (s) => s.mediaFilter,
            'mediaFilter',
            FavoriteMediaFilter.video,
          ),
        ],
        verify: (_) {
          final params =
              verify(() => mockGetFavoritesUseCase(captureAny()))
                      .captured
                      .single
                  as GetFavoritesParams;
          expect(params.mediaFilter, FavoriteMediaFilter.video);
          verify(
            () => mockGetFavoriteCollectionsUseCase(FavoriteMediaFilter.video),
          ).called(1);
        },
      );

      blocTest<FavoriteCubit, FavoriteState>(
        'setMediaFilter with same scope does not reload',
        build: () {
          when(() => mockGetFavoriteCollectionsUseCase(any()))
              .thenAnswer((_) async => []);
          when(() => mockGetFavoritesUseCase(any()))
              .thenAnswer((_) async => []);
          when(
            () => mockUserDataRepository.getFavoritesCount(
              mediaFilter: any(named: 'mediaFilter'),
            ),
          ).thenAnswer((_) async => 0);
          when(
            () => mockUserDataRepository.getUncategorizedCount(
              mediaFilter: any(named: 'mediaFilter'),
            ),
          ).thenAnswer((_) async => 0);
          return cubit;
        },
        act: (cubit) async {
          await cubit.setMediaFilter(FavoriteMediaFilter.reading);
          await cubit.setMediaFilter(FavoriteMediaFilter.reading);
        },
        expect: () => [isA<FavoriteLoading>(), isA<FavoriteLoaded>()],
        verify: (_) {
          verify(() => mockGetFavoritesUseCase(any())).called(1);
        },
      );

      blocTest<FavoriteCubit, FavoriteState>(
        'searchFavorites stays inside the active media scope',
        build: () {
          when(() => mockGetFavoriteCollectionsUseCase(any()))
              .thenAnswer((_) async => []);
          when(
            () => mockUserDataRepository.getFavoritesCount(
              mediaFilter: any(named: 'mediaFilter'),
            ),
          ).thenAnswer((_) async => 1);
          when(() => mockGetFavoritesUseCase(any())).thenAnswer(
            (_) async => [
              {
                'id': 'v1',
                'source_id': 'lk21',
                'title': 'Scoped Video',
                'cover_url': 'https://example.com/v.jpg',
              },
            ],
          );
          return cubit;
        },
        act: (cubit) async {
          await cubit.setMediaFilter(FavoriteMediaFilter.video);
          await cubit.searchFavorites('scoped');
        },
        verify: (_) {
          final params =
              verify(() => mockGetFavoritesUseCase(captureAny())).captured.last
                  as GetFavoritesParams;
          expect(params.mediaFilter, FavoriteMediaFilter.video);
        },
      );

      test('addToFavorites without resolver records unknown kind', () async {
        when(() => mockAddToFavoritesUseCase(any())).thenAnswer((_) async {});
        await cubit.addToFavorites(tContent);
        final params =
            verify(() => mockAddToFavoritesUseCase(captureAny()))
                    .captured
                    .single
                as AddToFavoritesParams;
        expect(params.mediaKind, isNull);
      });
    });

    test('exportFavorites includes collections and memberships', () async {
      when(() => mockUserDataRepository.getAllFavoritesForExport()).thenAnswer(
        (_) async => [
          {
            'id': '123',
            'source_id': 'nhentai',
            'title': 'Test Title',
            'cover_url': 'https://example.com/cover.jpg',
          },
        ],
      );
      when(() => mockUserDataRepository.getFavoriteCollectionsForExport())
          .thenAnswer((_) async => [tCollection]);
      when(
        () =>
            mockUserDataRepository.getFavoriteCollectionMembershipsForExport(),
      ).thenAnswer(
        (_) async => [
          {
            'collection_id': 'collection_1',
            'favorite_id': '123',
            'source_id': 'nhentai',
          },
        ],
      );

      final result = await cubit.exportFavorites();

      expect(result['version'], '2.0');
      expect((result['favorites'] as List), hasLength(1));
      expect((result['collections'] as List), hasLength(1));
      expect((result['collection_items'] as List), hasLength(1));
    });
  });
}
