import 'dart:async';

import 'package:logger/logger.dart';

import '../../../../domain/entities/global_search_models.dart';
import '../../../../domain/repositories/global_search_repository.dart';
import '../../../../domain/usecases/search/global_search_usecase.dart';
import '../../../cubits/base/base_cubit.dart';
import 'global_search_state.dart';

/// Manages progressive, wave-based global search across installed sources.
///
/// Anti-leak & race guarantees:
/// - `400ms` debounce timer cancelled on every query change and in [close].
/// - Monotonic [_generation] counter drops stale events immediately.
/// - Cancels active [StreamSubscription] and [GlobalSearchHandle] before
///   starting a new query/filter search or closing.
/// - Every `emit` is guarded by `if (isClosed) return;`.
class GlobalSearchCubit extends BaseCubit<GlobalSearchState> {
  GlobalSearchCubit({
    required GlobalSearchUseCase globalSearchUseCase,
    Logger? logger,
    this.debounceDuration = const Duration(milliseconds: 400),
    this.waveSize = GlobalSearchRepository.defaultWaveSize,
  }) : _useCase = globalSearchUseCase,
       super(
         initialState: GlobalSearchState(waveSize: waveSize.clamp(1, 15)),
         logger: logger ?? Logger(),
       );

  final GlobalSearchUseCase _useCase;
  final Duration debounceDuration;
  final int waveSize;

  Timer? _debounceTimer;
  StreamSubscription<GlobalSourceResult>? _subscription;
  GlobalSearchHandle? _activeHandle;
  int _generation = 0;

  final Map<String, GlobalSourceResult> _resultsById =
      <String, GlobalSourceResult>{};

  void onQueryChanged(String query) {
    _debounceTimer?.cancel();
    if (isClosed) return;

    final trimmed = query.trim();
    if (trimmed == state.query && state.hasSearched && state.isSearching) {
      return;
    }

    if (trimmed.isEmpty) {
      _cancelActiveSearch();
      _resultsById.clear();
      _safeEmit(
        state.copyWith(
          query: '',
          activeQuery: '',
          isSearching: false,
          hasSearched: false,
          results: const [],
          skippedResults: const [],
          totalEligibleCount: 0,
          completedCount: 0,
          remainingSourcesCount: 0,
          skippedDisabledCount: 0,
        ),
      );
      return;
    }

    _safeEmit(state.copyWith(query: query));
    _debounceTimer = Timer(debounceDuration, () {
      if (isClosed) return;
      _startSearch(trimmed, state.filter);
    });
  }

  /// Submits [query] immediately without waiting for debounce.
  void submitQuery(String query) {
    _debounceTimer?.cancel();
    if (isClosed) return;

    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      onQueryChanged('');
      return;
    }
    _startSearch(trimmed, state.filter);
  }

  void setMode(GlobalSearchMode mode) {
    if (state.filter.mode == mode || isClosed) return;
    _updateFilter(state.filter.copyWith(mode: mode));
  }

  void setSafety(GlobalSearchSafety safety) {
    if (state.filter.safety == safety || isClosed) return;
    _updateFilter(state.filter.copyWith(safety: safety));
  }

  void setIncludeBypass(bool includeBypass) {
    if (state.filter.includeBypass == includeBypass || isClosed) return;
    _updateFilter(state.filter.copyWith(includeBypass: includeBypass));
  }

  void setPreferredLanguage(String? language) {
    if (state.filter.preferredLanguage == language || isClosed) return;
    _updateFilter(state.filter.copyWith(preferredLanguage: language));
  }

  void _updateFilter(GlobalSearchFilter nextFilter) {
    _debounceTimer?.cancel();
    _safeEmit(state.copyWith(filter: nextFilter));
    final trimmed = state.query.trim();
    if (trimmed.isNotEmpty) {
      _startSearch(trimmed, nextFilter);
    }
  }

  void retry() {
    final trimmed = state.query.trim();
    if (trimmed.isEmpty || isClosed) return;
    _debounceTimer?.cancel();
    _startSearch(trimmed, state.filter);
  }

  /// Dispatches the next wave of sources on the active handle without
  /// re-searching wave 1.
  void loadNextWave() {
    final handle = _activeHandle;
    if (handle == null || isClosed || state.isSearching) return;
    if (state.query.trim() != state.activeQuery) return;
    final started = handle.loadNextWave();
    if (!started) return;
    _safeEmit(
      state.copyWith(
        isSearching: true,
        remainingSourcesCount: handle.remainingCount,
      ),
    );
  }

  void _startSearch(String query, GlobalSearchFilter filter) {
    _cancelActiveSearch();
    final generation = ++_generation;
    _resultsById.clear();

    final handle = _useCase(query: query, filter: filter, waveSize: waveSize);
    _activeHandle = handle;

    _safeEmit(
      state.copyWith(
        query: query,
        activeQuery: query,
        filter: filter,
        isSearching: handle.isRunning,
        hasSearched: true,
        results: const [],
        skippedResults: handle.skippedResults,
        totalEligibleCount: handle.totalEligibleCount,
        completedCount: 0,
        remainingSourcesCount: handle.remainingCount,
        skippedDisabledCount: handle.skippedDisabledCount,
        waveSize: handle.waveSize,
      ),
    );

    if (handle.totalEligibleCount == 0) {
      _safeEmit(state.copyWith(isSearching: false));
      return;
    }

    _subscription = handle.stream.listen(
      (result) {
        if (isClosed || generation != _generation) return;
        _resultsById[result.sourceId] = result;
        final values = List<GlobalSourceResult>.unmodifiable(
          _resultsById.values,
        );
        final completed = values
            .where((r) => r.status != GlobalSourceStatus.loading)
            .length;
        final isWaveActive =
            completed < handle.dispatchedCount && handle.isRunning;
        _safeEmit(
          state.copyWith(
            results: values,
            completedCount: completed,
            remainingSourcesCount: handle.remainingCount,
            isSearching: isWaveActive,
          ),
        );
      },
      onError: (Object error, StackTrace stack) {
        if (isClosed || generation != _generation) return;
        logWarning('Global search stream error: $error');
        _safeEmit(
          state.copyWith(
            isSearching: handle.isRunning,
            remainingSourcesCount: handle.remainingCount,
          ),
        );
      },
      onDone: () {
        if (isClosed || generation != _generation) return;
        _safeEmit(
          state.copyWith(
            isSearching: false,
            remainingSourcesCount: handle.remainingCount,
          ),
        );
      },
      cancelOnError: false,
    );
  }

  void _cancelActiveSearch() {
    _generation++;
    final sub = _subscription;
    _subscription = null;
    if (sub != null) {
      unawaited(sub.cancel());
    }
    final handle = _activeHandle;
    _activeHandle = null;
    handle?.cancel();
  }

  void _safeEmit(GlobalSearchState nextState) {
    if (isClosed) return;
    emit(nextState);
  }

  @override
  Future<void> close() async {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _cancelActiveSearch();
    await super.close();
  }
}
