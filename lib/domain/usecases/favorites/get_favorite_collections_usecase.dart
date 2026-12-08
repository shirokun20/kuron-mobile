import '../../entities/favorite_collection.dart';
import '../../repositories/user_data_repository.dart';
import '../../value_objects/favorite_media_filter.dart';

// Use case for getting all favorite collections
class GetFavoriteCollectionsUseCase {
  GetFavoriteCollectionsUseCase(this._repository);

  final UserDataRepository _repository;

  Future<List<FavoriteCollection>> call([FavoriteMediaFilter? mediaFilter]) {
    return _repository.getFavoriteCollections(mediaFilter: mediaFilter);
  }
}
