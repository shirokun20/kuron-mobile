import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/data/datasources/local/local_data_source.dart';
import 'package:nhasixapp/data/repositories/user_data_repository_impl.dart';
import 'package:nhasixapp/domain/entities/favorite_collection.dart';
import 'package:nhasixapp/domain/value_objects/favorite_media_filter.dart';

class MockLocalDataSource extends Mock implements LocalDataSource {}

void main() {
  setUpAll(() {
    registerFallbackValue(<String>{});
  });
  late UserDataRepositoryImpl repository;
  late MockLocalDataSource mockLocalDataSource;

  setUp(() {
    mockLocalDataSource = MockLocalDataSource();
    repository = UserDataRepositoryImpl(localDataSource: mockLocalDataSource);
  });

  group('UserDataRepositoryImpl favorite collections', () {
    final tCollection = FavoriteCollection(
      id: 'collection_1',
      name: 'Favorites 1',
      createdAt: DateTime(2026, 4, 12),
      updatedAt: DateTime(2026, 4, 12),
      itemCount: 3,
    );

    test('getFavorites passes collectionId to localDataSource', () async {
      when(
        () => mockLocalDataSource.getFavorites(
          page: 1,
          limit: 20,
          collectionId: 'collection_1',
          uncategorizedOnly: false,
        ),
      ).thenAnswer(
        (_) async => [
          {
            'id': '123',
            'source_id': 'nhentai',
            'title': 'Test',
            'cover_url': 'https://example.com/cover.jpg',
          },
        ],
      );

      final result = await repository.getFavorites(
        collectionId: 'collection_1',
      );

      verify(
        () => mockLocalDataSource.getFavorites(
          page: 1,
          limit: 20,
          collectionId: 'collection_1',
          uncategorizedOnly: false,
        ),
      ).called(1);
      expect(result, hasLength(1));
    });

    test('createFavoriteCollection delegates to localDataSource', () async {
      when(
        () => mockLocalDataSource.createFavoriteCollection(
          name: 'Favorites 1',
          collectionId: any(named: 'collectionId'),
        ),
      ).thenAnswer((_) async => tCollection);

      final result = await repository.createFavoriteCollection(
        name: 'Favorites 1',
      );

      verify(
        () => mockLocalDataSource.createFavoriteCollection(
          name: 'Favorites 1',
          collectionId: any(named: 'collectionId'),
        ),
      ).called(1);
      expect(result, tCollection);
    });

    test('setFavoriteCollectionIds delegates to localDataSource', () async {
      when(
        () => mockLocalDataSource.setFavoriteCollectionIds(
          favoriteId: '123',
          sourceId: 'nhentai',
          collectionIds: ['collection_1', 'collection_2'],
        ),
      ).thenAnswer((_) async {});

      await repository.setFavoriteCollectionIds(
        favoriteId: '123',
        sourceId: 'nhentai',
        collectionIds: const ['collection_1', 'collection_2'],
      );

      verify(
        () => mockLocalDataSource.setFavoriteCollectionIds(
          favoriteId: '123',
          sourceId: 'nhentai',
          collectionIds: ['collection_1', 'collection_2'],
        ),
      ).called(1);
    });

    test('removeFromFavorites passes sourceId to localDataSource', () async {
      when(
        () =>
            mockLocalDataSource.removeFromFavorites('123', sourceId: 'nhentai'),
      ).thenAnswer((_) async {});

      await repository.removeFromFavorites('123', sourceId: 'nhentai');

      verify(
        () =>
            mockLocalDataSource.removeFromFavorites('123', sourceId: 'nhentai'),
      ).called(1);
    });

    test(
      'getFavorites forwards mediaFilter with resolved video sources',
      () async {
        when(() => mockLocalDataSource.getNullMediaKindSourceIds())
            .thenAnswer((_) async => {'lk21', 'nhentai'});
        when(
          () => mockLocalDataSource.getFavorites(
            page: 1,
            limit: 20,
            collectionId: null,
            uncategorizedOnly: false,
            mediaFilter: FavoriteMediaFilter.video,
            videoSourceIds: any(named: 'videoSourceIds'),
          ),
        ).thenAnswer((_) async => []);

        await repository.getFavorites(mediaFilter: FavoriteMediaFilter.video);

        final videoIds =
            verify(
                  () => mockLocalDataSource.getFavorites(
                    page: 1,
                    limit: 20,
                    collectionId: null,
                    uncategorizedOnly: false,
                    mediaFilter: FavoriteMediaFilter.video,
                    videoSourceIds: captureAny(named: 'videoSourceIds'),
                  ),
                ).captured.single
                as Set<String>;
        // Legacy fallback classifies lk21 as video without a resolver.
        expect(videoIds, contains('lk21'));
        expect(videoIds, isNot(contains('nhentai')));
      },
    );

    test(
      'getFavoritesCount forwards scoped filter to localDataSource',
      () async {
        when(() => mockLocalDataSource.getNullMediaKindSourceIds())
            .thenAnswer((_) async => <String>{});
        when(
          () => mockLocalDataSource.getFavoritesCount(
            collectionId: 'collection_1',
            uncategorizedOnly: false,
            mediaFilter: FavoriteMediaFilter.reading,
            videoSourceIds: any(named: 'videoSourceIds'),
          ),
        ).thenAnswer((_) async => 2);

        final count = await repository.getFavoritesCount(
          collectionId: 'collection_1',
          mediaFilter: FavoriteMediaFilter.reading,
        );

        expect(count, 2);
        verify(
          () => mockLocalDataSource.getFavoritesCount(
            collectionId: 'collection_1',
            uncategorizedOnly: false,
            mediaFilter: FavoriteMediaFilter.reading,
            videoSourceIds: <String>{},
          ),
        ).called(1);
      },
    );

    test('unscoped queries skip the null-kind source lookup', () async {
      when(
        () => mockLocalDataSource.getFavorites(
          page: 1,
          limit: 20,
          collectionId: null,
          uncategorizedOnly: false,
        ),
      ).thenAnswer((_) async => []);

      await repository.getFavorites();

      verifyNever(() => mockLocalDataSource.getNullMediaKindSourceIds());
    });

    test('addToFavorites records explicit mediaKind', () async {
      when(
        () => mockLocalDataSource.addToFavorites(
          id: '1',
          sourceId: 'lk21',
          coverUrl: 'https://example.com/v.jpg',
          title: 'Video One',
          mediaKind: 'video',
        ),
      ).thenAnswer((_) async {});

      await repository.addToFavorites(
        id: '1',
        sourceId: 'lk21',
        coverUrl: 'https://example.com/v.jpg',
        title: 'Video One',
        mediaKind: 'video',
      );

      verify(
        () => mockLocalDataSource.addToFavorites(
          id: '1',
          sourceId: 'lk21',
          coverUrl: 'https://example.com/v.jpg',
          title: 'Video One',
          mediaKind: 'video',
        ),
      ).called(1);
    });

    test('getFavoriteCollections forwards mediaFilter', () async {
      when(() => mockLocalDataSource.getNullMediaKindSourceIds())
          .thenAnswer((_) async => <String>{});
      when(
        () => mockLocalDataSource.getFavoriteCollections(
          mediaFilter: FavoriteMediaFilter.video,
          videoSourceIds: any(named: 'videoSourceIds'),
        ),
      ).thenAnswer((_) async => []);

      await repository.getFavoriteCollections(
        mediaFilter: FavoriteMediaFilter.video,
      );

      verify(
        () => mockLocalDataSource.getFavoriteCollections(
          mediaFilter: FavoriteMediaFilter.video,
          videoSourceIds: <String>{},
        ),
      ).called(1);
    });
  });
}
