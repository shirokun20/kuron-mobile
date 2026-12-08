import '../../entities/watch_progress.dart';
import '../../repositories/user_data_repository.dart';
import '../base_usecase.dart';

/// Persists a single episode watch progress snapshot.
class SaveWatchProgressUseCase extends UseCase<void, WatchProgress> {
  SaveWatchProgressUseCase(this._userDataRepository);

  final UserDataRepository _userDataRepository;

  @override
  Future<void> call(WatchProgress params) =>
      _userDataRepository.saveWatchProgress(params);
}

class GetWatchProgressParams {
  const GetWatchProgressParams({
    required this.sourceId,
    required this.contentId,
    required this.chapterId,
  });

  final String sourceId;
  final String contentId;
  final String chapterId;
}

/// Loads saved watch progress for a specific `(sourceId, contentId, chapterId)`.
class GetWatchProgressUseCase
    extends UseCase<WatchProgress?, GetWatchProgressParams> {
  GetWatchProgressUseCase(this._userDataRepository);

  final UserDataRepository _userDataRepository;

  @override
  Future<WatchProgress?> call(GetWatchProgressParams params) =>
      _userDataRepository.getWatchProgress(
        params.sourceId,
        params.contentId,
        params.chapterId,
      );
}

class GetWatchEpisodesParams {
  const GetWatchEpisodesParams({
    required this.sourceId,
    required this.contentId,
  });

  final String sourceId;
  final String contentId;
}

/// Loads all saved episode progress rows for a `(sourceId, contentId)` series.
class GetWatchEpisodesUseCase
    extends UseCase<List<WatchProgress>, GetWatchEpisodesParams> {
  GetWatchEpisodesUseCase(this._userDataRepository);

  final UserDataRepository _userDataRepository;

  @override
  Future<List<WatchProgress>> call(GetWatchEpisodesParams params) =>
      _userDataRepository.getWatchEpisodes(params.sourceId, params.contentId);
}

class GetWatchHistoryParams {
  const GetWatchHistoryParams({
    this.sourceId,
    this.inProgressSeriesOnly = false,
    this.page = 1,
    this.limit = 50,
  });

  final String? sourceId;
  final bool inProgressSeriesOnly;
  final int page;
  final int limit;
}

/// Loads paginated watch history (one latest episode per series).
class GetWatchHistoryUseCase
    extends UseCase<List<WatchProgress>, GetWatchHistoryParams> {
  GetWatchHistoryUseCase(this._userDataRepository);

  final UserDataRepository _userDataRepository;

  @override
  Future<List<WatchProgress>> call(GetWatchHistoryParams params) =>
      _userDataRepository.getWatchHistory(
        sourceId: params.sourceId,
        inProgressSeriesOnly: params.inProgressSeriesOnly,
        page: params.page,
        limit: params.limit,
      );
}

class RemoveWatchHistoryParams {
  const RemoveWatchHistoryParams({
    required this.sourceId,
    required this.contentId,
  });

  final String sourceId;
  final String contentId;
}

/// Removes all watch progress rows for `(sourceId, contentId)`.
class RemoveWatchHistoryUseCase
    extends UseCase<void, RemoveWatchHistoryParams> {
  RemoveWatchHistoryUseCase(this._userDataRepository);

  final UserDataRepository _userDataRepository;

  @override
  Future<void> call(RemoveWatchHistoryParams params) =>
      _userDataRepository.removeWatchHistory(params.sourceId, params.contentId);
}

/// Clears all video watch history rows (Watching scope only).
class ClearWatchHistoryUseCase extends UseCase<void, NoParams> {
  ClearWatchHistoryUseCase(this._userDataRepository);

  final UserDataRepository _userDataRepository;

  @override
  Future<void> call(NoParams params) => _userDataRepository.clearWatchHistory();
}
