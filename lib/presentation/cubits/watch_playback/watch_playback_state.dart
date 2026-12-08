import 'package:freezed_annotation/freezed_annotation.dart';

import '../../../domain/entities/watch_progress.dart';
import '../base/base_cubit.dart';

part 'watch_playback_state.freezed.dart';

@freezed
abstract class WatchPlaybackState
    with _$WatchPlaybackState
    implements BaseCubitState {
  const WatchPlaybackState._();

  const factory WatchPlaybackState({
    @Default(false) bool isLoading,
    @Default(false) bool isPlaying,
    String? activeSessionId,
    String? activeSourceId,
    String? activeContentId,
    String? activeChapterId,
    String? errorMessage,
    @Default(0) int progressRevision,
    WatchProgress? lastSavedProgress,
  }) = _WatchPlaybackState;

  @override
  List<Object?> get props => [
        isLoading,
        isPlaying,
        activeSessionId,
        activeSourceId,
        activeContentId,
        activeChapterId,
        errorMessage,
        progressRevision,
        lastSavedProgress,
      ];

  @override
  bool? get stringify => true;
}
