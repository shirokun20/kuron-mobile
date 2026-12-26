import '../../entities/global_search_models.dart';
import '../../repositories/global_search_repository.dart';

/// Executes a bounded, wave-based global search across installed sources.
class GlobalSearchUseCase {
  GlobalSearchUseCase({required this._repository});

  final GlobalSearchRepository _repository;

  GlobalSearchHandle call({
    required String query,
    GlobalSearchFilter filter = const GlobalSearchFilter(),
    int waveSize = GlobalSearchRepository.defaultWaveSize,
  }) {
    final trimmed = query.trim();
    return _repository.search(
      query: trimmed,
      filter: filter,
      waveSize: waveSize,
    );
  }

  void clearCache() => _repository.clearCache();
}
