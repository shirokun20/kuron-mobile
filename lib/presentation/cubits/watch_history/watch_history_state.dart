import 'package:freezed_annotation/freezed_annotation.dart';

import '../../../domain/entities/watch_progress.dart';
import '../base/base_cubit.dart';

part 'watch_history_state.freezed.dart';

/// State for [WatchHistoryCubit] (Task 5/6: Continue Watching rail + History
/// Watching tab share one app-wide owner).
@freezed
abstract class WatchHistoryState
    with _$WatchHistoryState
    implements BaseCubitState {
  const WatchHistoryState._();

  const factory WatchHistoryState({
    @Default(false) bool isLoading,
    @Default(<WatchProgress>[]) List<WatchProgress> items,
    @Default(true) bool hasReachedMax,
    @Default(1) int currentPage,
    @Default(false) bool isLoadingMore,
    String? errorMessage,
    String? activeSourceId,
    @Default(false) bool inProgressSeriesOnly,
    @Default(50) int limit,
  }) = _WatchHistoryState;

  @override
  List<Object?> get props => [
    isLoading,
    items,
    hasReachedMax,
    currentPage,
    isLoadingMore,
    errorMessage,
    activeSourceId,
    inProgressSeriesOnly,
    limit,
  ];

  @override
  bool? get stringify => true;
}
