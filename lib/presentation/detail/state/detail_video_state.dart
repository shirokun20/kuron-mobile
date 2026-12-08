import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:kuron_core/kuron_core.dart';

import '../../../domain/entities/watch_progress.dart';
import '../../../domain/value_objects/source_video_layout.dart';

part 'detail_video_state.freezed.dart';

/// Freezed video-specific presentation state held on [DetailLoaded].
@freezed
abstract class DetailVideoState with _$DetailVideoState {
  const DetailVideoState._();

  const factory DetailVideoState({
    @Default(SourceVideoLayout.none) SourceVideoLayout videoLayout,
    @Default(<WatchProgress>[]) List<WatchProgress> watchEpisodes,
    @Default(true) bool episodesAscending,
    String? selectedEpisodeId,
    ChapterData? selectedChapterData,
    @Default(false) bool isResolvingEpisode,
    String? episodeResolveError,
    @Default(0) int selectedServerIndex,
  }) = _DetailVideoState;

  /// Lookup map keyed by episode/chapter ID.
  Map<String, WatchProgress> get progressByChapterId => {
    for (final progress in watchEpisodes) progress.chapterId: progress,
  };
}

enum VideoCtaMode { watchNow, resume, nextEpisode, playAgain }

class VideoPrimaryCta {
  const VideoPrimaryCta({
    required this.mode,
    required this.chapter,
    required this.positionMs,
    required this.startOver,
    this.missingHistoryEpisode = false,
  });

  final VideoCtaMode mode;
  final Chapter chapter;
  final int positionMs;
  final bool startOver;
  final bool missingHistoryEpisode;
}

/// Returns [canonical] episodes ordered ascending (`true`) or descending (`false`)
/// for display without mutating canonical adapter order.
List<Chapter> sortVideoEpisodes(
  List<Chapter> canonical, {
  required bool ascending,
}) {
  return ascending ? List<Chapter>.of(canonical) : canonical.reversed.toList();
}

/// Resolves the primary CTA for a video detail screen from canonical [chapters]
/// and saved [watchEpisodes].
VideoPrimaryCta? resolveVideoPrimaryCta({
  required List<Chapter> chapters,
  required List<WatchProgress> watchEpisodes,
}) {
  if (chapters.isEmpty) {
    return null;
  }

  if (watchEpisodes.isEmpty) {
    return VideoPrimaryCta(
      mode: VideoCtaMode.watchNow,
      chapter: chapters.first,
      positionMs: 0,
      startOver: false,
    );
  }

  final sortedProgress = List<WatchProgress>.of(watchEpisodes)
    ..sort((a, b) => b.lastViewed.compareTo(a.lastViewed));
  final latest = sortedProgress.first;

  final matchedIndex = chapters.indexWhere(
    (chapter) => chapter.id == latest.chapterId,
  );
  if (matchedIndex == -1) {
    return VideoPrimaryCta(
      mode: VideoCtaMode.watchNow,
      chapter: chapters.first,
      positionMs: 0,
      startOver: false,
      missingHistoryEpisode: true,
    );
  }

  final matchedChapter = chapters[matchedIndex];
  if (!latest.isCompleted && latest.positionMs > 0) {
    return VideoPrimaryCta(
      mode: VideoCtaMode.resume,
      chapter: matchedChapter,
      positionMs: latest.positionMs,
      startOver: false,
    );
  }

  if (latest.isCompleted) {
    if (matchedIndex + 1 < chapters.length) {
      return VideoPrimaryCta(
        mode: VideoCtaMode.nextEpisode,
        chapter: chapters[matchedIndex + 1],
        positionMs: 0,
        startOver: false,
      );
    }
    return VideoPrimaryCta(
      mode: VideoCtaMode.playAgain,
      chapter: matchedChapter,
      positionMs: 0,
      startOver: true,
    );
  }

  return VideoPrimaryCta(
    mode: VideoCtaMode.watchNow,
    chapter: matchedChapter,
    positionMs: 0,
    startOver: false,
  );
}

/// Formats milliseconds as `mm:ss` or `h:mm:ss` for video CTA and episode chips.
String formatWatchDuration(int durationMs) {
  if (durationMs <= 0) return '0:00';
  final totalSeconds = durationMs ~/ 1000;
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  final mm = minutes.toString().padLeft(hours > 0 ? 2 : 1, '0');
  final ss = seconds.toString().padLeft(2, '0');
  if (hours > 0) {
    return '$hours:$mm:$ss';
  }
  return '$mm:$ss';
}
