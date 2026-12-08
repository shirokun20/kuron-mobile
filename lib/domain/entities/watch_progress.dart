import 'package:freezed_annotation/freezed_annotation.dart';

part 'watch_progress.freezed.dart';

/// Watch progress for a single video episode/chapter.
///
/// Identity is `(sourceId, contentId, chapterId)` where [contentId] is the
/// series/parent title and [chapterId] is the stable resolver chapter ID
/// (never a transient stream server ID).
@freezed
abstract class WatchProgress with _$WatchProgress {
  const WatchProgress._();

  const factory WatchProgress({
    required String sourceId,
    required String contentId,
    required String chapterId,
    String? chapterTitle,
    String? title,
    String? coverUrl,
    @Default(0) int positionMs,
    int? durationMs,
    required DateTime lastViewed,
    @Default(false) bool isCompleted,
  }) = _WatchProgress;

  /// Whether this episode has non-zero progress and is not yet completed.
  bool get isInProgress => positionMs > 0 && !isCompleted;

  /// Normalized playback progress in `[0.0, 1.0]`, or `0.0` if duration is unknown.
  double get progressRatio {
    final duration = durationMs;
    if (duration == null || duration <= 0) return 0.0;
    return (positionMs / duration).clamp(0.0, 1.0);
  }
}
