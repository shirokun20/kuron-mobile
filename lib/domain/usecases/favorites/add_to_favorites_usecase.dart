import 'dart:async';

import '../base_usecase.dart';
import '../../entities/entities.dart';
import '../../repositories/repositories.dart';
import '../../../core/services/favorite_cover_store.dart';

// Use case for adding content to favorites
class AddToFavoritesUseCase extends UseCase<void, AddToFavoritesParams> {
  AddToFavoritesUseCase(this._userDataRepository, {this._favoriteCoverStore});

  final UserDataRepository _userDataRepository;
  final FavoriteCoverStore? _favoriteCoverStore;

  @override
  Future<void> call(AddToFavoritesParams params) async {
    try {
      // Validate parameters
      if (params.content.id.isEmpty) {
        throw const ValidationException('Content ID cannot be empty');
      }

      // Check if already in favorites (optional)
      if (params.checkDuplicate) {
        final isAlreadyFavorite = await _userDataRepository.isFavorite(
          params.content.id,
          sourceId: params.content.sourceId,
        );

        if (isAlreadyFavorite) {
          if (params.throwIfDuplicate) {
            throw const ValidationException('Content is already in favorites');
          } else {
            // Silently return if already favorited and not throwing
            return;
          }
        }
      }

      // Add to favorites with full metadata
      await _userDataRepository.addToFavorites(
        id: params.content.id,
        sourceId: params.content.sourceId,
        coverUrl: params.content.coverUrl,
        title: params.content.title,
        mediaKind: params.mediaKind,
      );

      // Best-effort durable cover (Item #229): fire-and-forget so the
      // toggle never blocks on the network. Hooked here (not in the
      // repository) so bulk backup restore/import, which bypass this
      // use case, never stampede concurrent downloads.
      final store = _favoriteCoverStore;
      if (store != null) {
        // Async closure: containment holds even if the store throws
        // synchronously or completes with an error — neither may
        // escape into the add-to-favorites flow.
        unawaited(() async {
          try {
            await store.saveCover(
              sourceId: params.content.sourceId,
              contentId: params.content.id,
              coverUrl: params.content.coverUrl,
            );
          } catch (_) {}
        }());
      }

      // Best-effort tag seeding for the recommendation engine (same
      // recover-on-next-save rationale as AddToHistoryUseCase).
      try {
        await _userDataRepository.saveContentTags(
          ContentTag.seedsFromContent(
            content: params.content,
            contentId: params.content.id,
            sourceId: params.content.sourceId,
            origin: 'favorite',
          ),
        );
      } catch (_) {
        // Intentionally ignored — see comment above.
      }
    } on UseCaseException {
      rethrow;
    } catch (e) {
      throw CacheException('Failed to add to favorites: ${e.toString()}');
    }
  }
}

// Parameters for AddToFavoritesUseCase (simplified)
class AddToFavoritesParams extends UseCaseParams {
  const AddToFavoritesParams({
    required this.content,
    this.checkDuplicate = true,
    this.throwIfDuplicate = false,
    this.mediaKind,
  });

  final Content content;
  final bool checkDuplicate;
  final bool throwIfDuplicate;

  /// Explicit media scope recorded to `favorites.media_kind`
  /// ('reading' / 'video'). Null = unknown (classified on read).
  final String? mediaKind;

  @override
  List<Object?> get props => [
    content,
    checkDuplicate,
    throwIfDuplicate,
    mediaKind,
  ];

  AddToFavoritesParams copyWith({
    Content? content,
    bool? checkDuplicate,
    bool? throwIfDuplicate,
    String? mediaKind,
  }) {
    return AddToFavoritesParams(
      content: content ?? this.content,
      checkDuplicate: checkDuplicate ?? this.checkDuplicate,
      throwIfDuplicate: throwIfDuplicate ?? this.throwIfDuplicate,
      mediaKind: mediaKind ?? this.mediaKind,
    );
  }

  // Create params for content
  factory AddToFavoritesParams.create(Content content, {String? mediaKind}) {
    return AddToFavoritesParams(content: content, mediaKind: mediaKind);
  }

  // Create params with duplicate check disabled
  factory AddToFavoritesParams.force(Content content) {
    return AddToFavoritesParams(content: content, checkDuplicate: false);
  }
}
