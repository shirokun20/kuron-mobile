import 'dart:async';

import '../base_usecase.dart';
import '../../value_objects/value_objects.dart';
import '../../repositories/repositories.dart';
import '../../../core/services/favorite_cover_store.dart';

// Use case for removing content from favorites
class RemoveFromFavoritesUseCase
    extends UseCase<void, RemoveFromFavoritesParams> {
  RemoveFromFavoritesUseCase(
    this._userDataRepository, {
    this._favoriteCoverStore,
  });

  final UserDataRepository _userDataRepository;
  final FavoriteCoverStore? _favoriteCoverStore;

  @override
  Future<void> call(RemoveFromFavoritesParams params) async {
    try {
      // Validate parameters
      if (!params.contentId.isValid) {
        throw ValidationException(
          'Invalid content ID: ${params.contentId.value}',
        );
      }

      // Check if content is in favorites (optional)
      if (params.checkExists) {
        final isFavorite = await _userDataRepository.isFavorite(
          params.contentId.value,
          sourceId: params.sourceId,
        );

        if (!isFavorite) {
          if (params.throwIfNotExists) {
            throw const NotFoundException('Content is not in favorites');
          } else {
            // Silently return if not in favorites and not throwing
            return;
          }
        }
      }

      // Legacy null-source delete removes every row with this id, so
      // collect matching source_ids BEFORE the delete; otherwise the
      // hashed cover files would be orphaned (Item #229).
      final store = _favoriteCoverStore;
      final orphanSourceIds = <String>{};
      if (store != null && params.sourceId == null) {
        try {
          final rows = await _userDataRepository.getAllFavoritesForExport();
          for (final row in rows) {
            if (row['id']?.toString() == params.contentId.value) {
              final sid = row['source_id']?.toString();
              if (sid != null && sid.isNotEmpty) orphanSourceIds.add(sid);
            }
          }
        } catch (_) {
          // Best-effort cleanup; the DB delete below is authoritative.
        }
      }

      // Remove from favorites (simplified)
      await _userDataRepository.removeFromFavorites(
        params.contentId.value,
        sourceId: params.sourceId,
      );

      // Best-effort cover cleanup (Item #229). Favorite and watchlist
      // share the same `(id, source_id)` row, so a deleted row leaves
      // no other referrer for this cover file.
      if (store != null) {
        // Async closures: sync/async store failures stay contained.
        Future<void> deleteQuietly(String sid) async {
          try {
            await store.deleteCover(sid, params.contentId.value);
          } catch (_) {}
        }

        if (params.sourceId != null) {
          unawaited(deleteQuietly(params.sourceId!));
        } else {
          for (final sid in orphanSourceIds) {
            unawaited(deleteQuietly(sid));
          }
        }
      }
    } on UseCaseException {
      rethrow;
    } catch (e) {
      throw CacheException('Failed to remove from favorites: ${e.toString()}');
    }
  }
}

// Parameters for RemoveFromFavoritesUseCase (simplified)
class RemoveFromFavoritesParams extends UseCaseParams {
  const RemoveFromFavoritesParams({
    required this.contentId,
    this.sourceId,
    this.checkExists = true,
    this.throwIfNotExists = false,
  });

  final ContentId contentId;
  final String? sourceId;
  final bool checkExists;
  final bool throwIfNotExists;

  @override
  List<Object?> get props => [
    contentId,
    sourceId,
    checkExists,
    throwIfNotExists,
  ];

  RemoveFromFavoritesParams copyWith({
    ContentId? contentId,
    String? sourceId,
    bool? checkExists,
    bool? throwIfNotExists,
  }) {
    return RemoveFromFavoritesParams(
      contentId: contentId ?? this.contentId,
      sourceId: sourceId ?? this.sourceId,
      checkExists: checkExists ?? this.checkExists,
      throwIfNotExists: throwIfNotExists ?? this.throwIfNotExists,
    );
  }

  // Create params from string ID
  factory RemoveFromFavoritesParams.fromString(
    String contentId, {
    String? sourceId,
    bool checkExists = true,
    bool throwIfNotExists = false,
  }) {
    return RemoveFromFavoritesParams(
      contentId: ContentId.fromString(contentId),
      sourceId: sourceId,
      checkExists: checkExists,
      throwIfNotExists: throwIfNotExists,
    );
  }

  // Create params from int ID
  factory RemoveFromFavoritesParams.fromInt(
    int contentId, {
    String? sourceId,
    bool checkExists = true,
    bool throwIfNotExists = false,
  }) {
    return RemoveFromFavoritesParams(
      contentId: ContentId.fromInt(contentId),
      sourceId: sourceId,
      checkExists: checkExists,
      throwIfNotExists: throwIfNotExists,
    );
  }

  // Create params with existence check disabled
  factory RemoveFromFavoritesParams.force(ContentId contentId) {
    return RemoveFromFavoritesParams(contentId: contentId, checkExists: false);
  }
}
