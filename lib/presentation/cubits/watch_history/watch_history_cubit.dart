// ignore_for_file: prefer_initializing_formals
import 'package:logger/logger.dart';

import '../../../domain/entities/watch_progress.dart';
import '../../../domain/usecases/base_usecase.dart';
import '../../../domain/usecases/history/watch_progress_usecases.dart';
import '../base/base_cubit.dart';
import 'watch_history_state.dart';

/// App-wide owner of the video watch-history list.
///
/// Shared by the Home Continue Watching rail (Task 5, scoped to the active
/// source with `inProgressSeriesOnly: true`) and the History Watching tab
/// (Task 6, global mode). Late responses from a superseded `load` (e.g. the
/// source changed mid-flight) are discarded via generation fencing.
class WatchHistoryCubit extends BaseCubit<WatchHistoryState> {
  WatchHistoryCubit({
    required GetWatchHistoryUseCase getWatchHistoryUseCase,
    required RemoveWatchHistoryUseCase removeWatchHistoryUseCase,
    required ClearWatchHistoryUseCase clearWatchHistoryUseCase,
    Logger? logger,
  }) : _getWatchHistoryUseCase = getWatchHistoryUseCase,
       _removeWatchHistoryUseCase = removeWatchHistoryUseCase,
       _clearWatchHistoryUseCase = clearWatchHistoryUseCase,
       super(
         initialState: const WatchHistoryState(),
         logger: logger ?? Logger(),
       );

  final GetWatchHistoryUseCase _getWatchHistoryUseCase;
  final RemoveWatchHistoryUseCase _removeWatchHistoryUseCase;
  final ClearWatchHistoryUseCase _clearWatchHistoryUseCase;

  /// Monotonic generation: incremented on every [load] so overlapping fetches
  /// resolve in favor of the latest requested scope.
  int _generation = 0;

  /// Loads page 1 for [sourceId] (`null` = all sources/global mode).
  ///
  /// A repeated call with identical scope is a no-op unless [force] is set,
  /// so tab switches and rebuilds do not refetch without reason.
  Future<void> load({
    String? sourceId,
    bool inProgressSeriesOnly = false,
    int limit = 50,
    bool force = false,
  }) async {
    final current = state;
    if (!force &&
        !current.isLoading &&
        current.activeSourceId == sourceId &&
        current.inProgressSeriesOnly == inProgressSeriesOnly &&
        current.limit == limit &&
        current.errorMessage == null &&
        current.items.isNotEmpty) {
      return;
    }
    final generation = ++_generation;
    emit(
      current.copyWith(
        isLoading: true,
        errorMessage: null,
        activeSourceId: sourceId,
        inProgressSeriesOnly: inProgressSeriesOnly,
        limit: limit,
        currentPage: 1,
        hasReachedMax: true,
        isLoadingMore: false,
      ),
    );

    try {
      final items = await _getWatchHistoryUseCase(
        GetWatchHistoryParams(
          sourceId: sourceId,
          inProgressSeriesOnly: inProgressSeriesOnly,
          page: 1,
          limit: limit,
        ),
      );
      if (generation != _generation || isClosed) return;
      emit(
        state.copyWith(
          isLoading: false,
          items: items,
          hasReachedMax: items.length < limit,
          currentPage: 1,
        ),
      );
      logInfo(
        'Loaded ${items.length} watch history items '
        '(source=${sourceId ?? 'all'})',
      );
    } catch (e, stackTrace) {
      if (generation != _generation || isClosed) return;
      handleError(e, stackTrace, 'load watch history');
      emit(state.copyWith(isLoading: false, errorMessage: e.toString()));
    }
  }

  /// Reloads the current scope (pull-to-refresh, resume, post-save refresh).
  Future<void> refresh() => load(
    sourceId: state.activeSourceId,
    inProgressSeriesOnly: state.inProgressSeriesOnly,
    limit: state.limit,
    force: true,
  );

  /// Loads the next page and appends it; no-op at the end or while loading.
  Future<void> loadMore() async {
    final current = state;
    if (current.isLoading ||
        current.isLoadingMore ||
        current.hasReachedMax ||
        current.errorMessage != null) {
      return;
    }
    final generation = _generation;
    emit(current.copyWith(isLoadingMore: true));
    try {
      final nextPage = current.currentPage + 1;
      final more = await _getWatchHistoryUseCase(
        GetWatchHistoryParams(
          sourceId: current.activeSourceId,
          inProgressSeriesOnly: current.inProgressSeriesOnly,
          page: nextPage,
          limit: current.limit,
        ),
      );
      if (generation != _generation || isClosed) return;
      final updated = <WatchProgress>[...current.items, ...more];
      emit(
        state.copyWith(
          isLoadingMore: false,
          items: updated,
          hasReachedMax: more.length < current.limit,
          currentPage: nextPage,
        ),
      );
    } catch (e, stackTrace) {
      if (generation != _generation || isClosed) return;
      handleError(e, stackTrace, 'load more watch history');
      emit(state.copyWith(isLoadingMore: false));
    }
  }

  /// Removes one series (all its episode rows) from the current list.
  Future<void> removeItem({
    required String sourceId,
    required String contentId,
  }) async {
    try {
      await _removeWatchHistoryUseCase(
        RemoveWatchHistoryParams(sourceId: sourceId, contentId: contentId),
      );
      if (isClosed) return;
      emit(
        state.copyWith(
          items: state.items
              .where(
                (item) =>
                    !(item.sourceId == sourceId && item.contentId == contentId),
              )
              .toList(growable: false),
        ),
      );
      logInfo('Removed watch history item $sourceId::$contentId');
    } catch (e, stackTrace) {
      handleError(e, stackTrace, 'remove watch history item');
      rethrow;
    }
  }

  /// Clears the whole watch-history table (Watching scope only; reading
  /// history is owned by [HistoryCubit]).
  Future<void> clear() async {
    try {
      emit(state.copyWith(isLoading: true));
      await _clearWatchHistoryUseCase(const NoParams());
      if (isClosed) return;
      emit(
        state.copyWith(
          isLoading: false,
          items: const <WatchProgress>[],
          hasReachedMax: true,
          currentPage: 1,
        ),
      );
      logInfo('Cleared watch history');
    } catch (e, stackTrace) {
      if (isClosed) return;
      handleError(e, stackTrace, 'clear watch history');
      emit(state.copyWith(isLoading: false, errorMessage: e.toString()));
    }
  }
}
