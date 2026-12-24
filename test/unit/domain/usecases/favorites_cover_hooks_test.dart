import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/core/services/favorite_cover_store.dart';
import 'package:nhasixapp/domain/repositories/repositories.dart';
import 'package:nhasixapp/domain/usecases/favorites/add_to_favorites_usecase.dart';
import 'package:nhasixapp/domain/usecases/favorites/remove_from_favorites_usecase.dart';

class _MockUserDataRepository extends Mock implements UserDataRepository {}

class _MockFavoriteCoverStore extends Mock implements FavoriteCoverStore {}

Content _content() => Content(
  id: '42',
  sourceId: 'src',
  title: 'Title',
  coverUrl: 'https://cdn.example/cover.jpg',
  tags: const [],
  artists: const [],
  characters: const [],
  parodies: const [],
  groups: const [],
  language: 'en',
  pageCount: 1,
  imageUrls: const [],
  uploadDate: DateTime(2026),
);

void main() {
  group('Item #229 cover hooks', () {
    late _MockUserDataRepository repo;
    late _MockFavoriteCoverStore store;

    setUp(() {
      repo = _MockUserDataRepository();
      store = _MockFavoriteCoverStore();
      when(
        () => store.saveCover(
          sourceId: any(named: 'sourceId'),
          contentId: any(named: 'contentId'),
          coverUrl: any(named: 'coverUrl'),
        ),
      ).thenAnswer((_) async => true);
      when(() => store.deleteCover(any(), any())).thenAnswer((_) async {});
    });

    void stubAdd({required bool isFavorite}) {
      when(() => repo.isFavorite(any(), sourceId: any(named: 'sourceId')))
          .thenAnswer((_) async => isFavorite);
      when(
        () => repo.addToFavorites(
          id: any(named: 'id'),
          sourceId: any(named: 'sourceId'),
          coverUrl: any(named: 'coverUrl'),
          title: any(named: 'title'),
          mediaKind: any(named: 'mediaKind'),
        ),
      ).thenAnswer((_) async {});
      when(() => repo.saveContentTags(any())).thenAnswer((_) async {});
    }

    test('AddToFavoritesUseCase triggers saveCover (best-effort)', () async {
      stubAdd(isFavorite: false);
      final useCase = AddToFavoritesUseCase(repo, favoriteCoverStore: store);

      await useCase(AddToFavoritesParams(content: _content()));
      await Future<void>.delayed(Duration.zero);

      verify(
        () => store.saveCover(
          sourceId: 'src',
          contentId: '42',
          coverUrl: 'https://cdn.example/cover.jpg',
        ),
      ).called(1);
    });

    test('duplicate early-return does not trigger saveCover', () async {
      stubAdd(isFavorite: true);
      final useCase = AddToFavoritesUseCase(repo, favoriteCoverStore: store);

      await useCase(AddToFavoritesParams(content: _content()));
      await Future<void>.delayed(Duration.zero);

      verifyNever(
        () => store.saveCover(
          sourceId: any(named: 'sourceId'),
          contentId: any(named: 'contentId'),
          coverUrl: any(named: 'coverUrl'),
        ),
      );
    });

    void stubRemove() {
      when(() => repo.isFavorite(any(), sourceId: any(named: 'sourceId')))
          .thenAnswer((_) async => true);
    }

    test('AddToFavoritesUseCase contains sync store throw', () async {
      stubAdd(isFavorite: false);
      when(
        () => store.saveCover(
          sourceId: any(named: 'sourceId'),
          contentId: any(named: 'contentId'),
          coverUrl: any(named: 'coverUrl'),
        ),
      ).thenThrow(StateError('sync boom'));
      final useCase = AddToFavoritesUseCase(repo, favoriteCoverStore: store);

      // Must complete normally despite the store throwing synchronously.
      await useCase(AddToFavoritesParams(content: _content()));
      verify(
        () => repo.addToFavorites(
          id: any(named: 'id'),
          sourceId: any(named: 'sourceId'),
          coverUrl: any(named: 'coverUrl'),
          title: any(named: 'title'),
          mediaKind: any(named: 'mediaKind'),
        ),
      ).called(1);
    });

    test('AddToFavoritesUseCase contains async store error', () async {
      stubAdd(isFavorite: false);
      when(
        () => store.saveCover(
          sourceId: any(named: 'sourceId'),
          contentId: any(named: 'contentId'),
          coverUrl: any(named: 'coverUrl'),
        ),
      ).thenAnswer((_) async => throw StateError('async boom'));
      final useCase = AddToFavoritesUseCase(repo, favoriteCoverStore: store);

      await useCase(AddToFavoritesParams(content: _content()));
      await Future<void>.delayed(Duration.zero);
      verify(
        () => store.saveCover(
          sourceId: 'src',
          contentId: '42',
          coverUrl: 'https://cdn.example/cover.jpg',
        ),
      ).called(1);
    });

    test(
      'RemoveFromFavoritesUseCase with sourceId triggers deleteCover',
      () async {
        stubRemove();
        when(
          () =>
              repo.removeFromFavorites(any(), sourceId: any(named: 'sourceId')),
        ).thenAnswer((_) async {});
        final useCase = RemoveFromFavoritesUseCase(
          repo,
          favoriteCoverStore: store,
        );

        await useCase(
          RemoveFromFavoritesParams.fromString('42', sourceId: 'src'),
        );
        await Future<void>.delayed(Duration.zero);

        verify(() => store.deleteCover('src', '42')).called(1);
      },
    );

    test(
      'null-sourceId remove queries matching source_ids BEFORE delete',
      () async {
        stubRemove();
        final events = <String>[];
        when(() => repo.getAllFavoritesForExport()).thenAnswer((_) async {
          events.add('query');
          return <Map<String, dynamic>>[
            <String, dynamic>{'id': '42', 'source_id': 's1'},
            <String, dynamic>{'id': '42', 'source_id': 's2'},
            <String, dynamic>{'id': '99', 'source_id': 's1'},
            <String, dynamic>{'id': '42', 'source_id': ''},
          ];
        });
        when(
          () =>
              repo.removeFromFavorites(any(), sourceId: any(named: 'sourceId')),
        ).thenAnswer((_) async {
          events.add('remove');
        });
        final useCase = RemoveFromFavoritesUseCase(
          repo,
          favoriteCoverStore: store,
        );

        await useCase(RemoveFromFavoritesParams.fromString('42'));
        await Future<void>.delayed(Duration.zero);

        expect(events, <String>['query', 'remove']);
        verify(() => store.deleteCover('s1', '42')).called(1);
        verify(() => store.deleteCover('s2', '42')).called(1);
        verifyNever(() => store.deleteCover('s1', '99'));
      },
    );

    test(
      'null-sourceId remove still deletes when export query fails',
      () async {
        stubRemove();
        when(() => repo.getAllFavoritesForExport())
            .thenThrow(StateError('db down'));
        when(
          () =>
              repo.removeFromFavorites(any(), sourceId: any(named: 'sourceId')),
        ).thenAnswer((_) async {});
        final useCase = RemoveFromFavoritesUseCase(
          repo,
          favoriteCoverStore: store,
        );

        await useCase(RemoveFromFavoritesParams.fromString('42'));
        await Future<void>.delayed(Duration.zero);

        verify(() => repo.removeFromFavorites('42', sourceId: null)).called(1);
        verifyNever(() => store.deleteCover(any(), any()));
      },
    );
  });
}
