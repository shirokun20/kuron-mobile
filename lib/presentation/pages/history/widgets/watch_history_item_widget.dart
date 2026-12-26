import 'package:material_ui/material_ui.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';

import '../../../../domain/entities/watch_progress.dart';
import 'history_card_shell.dart';

/// Watching history row built on [UnifiedHistoryCard] so Reading & Watching
/// share identical padding, progress bar height, relative time, and actions.
class WatchHistoryItemWidget extends StatelessWidget {
  const WatchHistoryItemWidget({
    super.key,
    required this.progress,
    required this.onTap,
    this.onRemove,
    this.onOpenDetail,
    this.httpHeaders,
    this.sourceLabel,
    this.showRemoveButton = true,
    this.blurThumbnails = false,
    this.isBlurred = false,
    this.now,
  });

  final WatchProgress progress;
  final VoidCallback onTap;
  final VoidCallback? onRemove;
  final VoidCallback? onOpenDetail;
  final Map<String, String>? httpHeaders;
  final String? sourceLabel;
  final bool showRemoveButton;
  final bool blurThumbnails;
  final bool isBlurred;
  final DateTime? now;

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context)!;
    final episodeLabel = progress.chapterTitle ?? progress.chapterId;
    final position = _formatPosition(progress.positionMs);
    final durationMs = progress.durationMs;
    final timeText = durationMs != null && durationMs > 0
        ? loc.watchProgressTime(position, _formatPosition(durationMs))
        : position;
    final completed = progress.progressRatio >= 0.99;

    return UnifiedHistoryCard(
      title: (progress.title?.isNotEmpty ?? false)
          ? progress.title!
          : progress.contentId,
      sourceLabel: sourceLabel ?? progress.sourceId,
      metaText: loc.resumeEpisodeAt(episodeLabel, timeText),
      relativeTime: formatHistoryRelativeTime(
        context,
        progress.lastViewed,
        now: now,
      ),
      progressRatio: progress.progressRatio,
      isCompleted: completed,
      coverUrl: progress.coverUrl,
      httpHeaders: httpHeaders,
      isLandscapeThumb: true,
      blurThumbnails: blurThumbnails,
      isBlurred: isBlurred,
      onTap: onTap,
      resumeTooltip: loc.watchNow,
      onRemove: showRemoveButton ? onRemove : null,
      onOpenDetail: onOpenDetail,
    );
  }

  static String _formatPosition(int ms) {
    final totalSeconds = (ms / 1000).floor();
    final hours = totalSeconds ~/ 3600;
    final minutes = (totalSeconds % 3600) ~/ 60;
    final seconds = totalSeconds % 60;
    final mm = minutes.toString().padLeft(2, '0');
    final ss = seconds.toString().padLeft(2, '0');
    if (hours > 0) return '$hours:$mm:$ss';
    return '$minutes:$ss';
  }
}
