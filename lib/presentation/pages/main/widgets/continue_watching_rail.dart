import 'dart:ui';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nhasixapp/core/constants/design_tokens.dart';
import 'package:nhasixapp/domain/entities/watch_progress.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/cubits/watch_history/watch_history_cubit.dart';
import 'package:nhasixapp/presentation/cubits/watch_history/watch_history_state.dart';
import 'package:nhasixapp/presentation/widgets/progressive_image_widget.dart';

/// Horizontal rail of in-progress video series for the active source.
///
/// Collapses to [SizedBox.shrink] when empty, errored, or when the cubit's
/// loaded [WatchHistoryState.activeSourceId] does not match [activeSourceId].
class ContinueWatchingRail extends StatelessWidget {
  const ContinueWatchingRail({
    super.key,
    required this.activeSourceId,
    required this.watchHistoryCubit,
    required this.onResumeTap,
    required this.onSeeAllTap,
    this.blurThumbnails = false,
    this.contentSourceRegistry,
  });

  final String activeSourceId;
  final WatchHistoryCubit watchHistoryCubit;
  final ValueChanged<WatchProgress> onResumeTap;
  final VoidCallback onSeeAllTap;
  final bool blurThumbnails;
  final ContentSourceRegistry? contentSourceRegistry;

  static String formatDurationMs(int ms) {
    final totalSeconds = (ms / 1000).floor().clamp(0, 86400 * 99);
    final hours = totalSeconds ~/ 3600;
    final minutes = (totalSeconds % 3600) ~/ 60;
    final seconds = totalSeconds % 60;
    final mm = minutes.toString().padLeft(2, '0');
    final ss = seconds.toString().padLeft(2, '0');
    if (hours > 0) return '$hours:$mm:$ss';
    return '$mm:$ss';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);

    return BlocBuilder<WatchHistoryCubit, WatchHistoryState>(
      bloc: watchHistoryCubit,
      builder: (context, state) {
        if (state.activeSourceId != activeSourceId ||
            !state.inProgressSeriesOnly ||
            state.errorMessage != null ||
            state.items.isEmpty) {
          return const SizedBox.shrink();
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                DesignTokens.spaceLg,
                DesignTokens.spaceSm,
                DesignTokens.spaceSm,
                DesignTokens.spaceSm,
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text(
                      l10n.continueWatching,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  TextButton(onPressed: onSeeAllTap, child: Text(l10n.viewAll)),
                ],
              ),
            ),
            SizedBox(
              height: 186,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(
                  horizontal: DesignTokens.spaceLg,
                ),
                itemCount: state.items.length,
                separatorBuilder: (_, _) =>
                    const SizedBox(width: DesignTokens.spaceMd),
                itemBuilder: (context, index) {
                  final progress = state.items[index];
                  return _ContinueWatchingCard(
                    key: ValueKey(
                      'cw-${progress.sourceId}-${progress.contentId}-${progress.chapterId}',
                    ),
                    progress: progress,
                    blurThumbnails: blurThumbnails,
                    contentSourceRegistry: contentSourceRegistry,
                    onTap: () => onResumeTap(progress),
                  );
                },
              ),
            ),
            const SizedBox(height: DesignTokens.spaceMd),
          ],
        );
      },
    );
  }
}

class _ContinueWatchingCard extends StatelessWidget {
  const _ContinueWatchingCard({
    super.key,
    required this.progress,
    required this.blurThumbnails,
    required this.contentSourceRegistry,
    required this.onTap,
  });

  final WatchProgress progress;
  final bool blurThumbnails;
  final ContentSourceRegistry? contentSourceRegistry;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final title = (progress.title != null && progress.title!.trim().isNotEmpty)
        ? progress.title!
        : progress.contentId;
    final episodeLabel =
        (progress.chapterTitle != null &&
            progress.chapterTitle!.trim().isNotEmpty)
        ? progress.chapterTitle!
        : progress.chapterId;
    final timeLabel = ContinueWatchingRail.formatDurationMs(
      progress.positionMs,
    );
    final hasPositiveDuration =
        progress.durationMs != null && progress.durationMs! > 0;
    final fraction = hasPositiveDuration
        ? (progress.positionMs / progress.durationMs!).clamp(0.0, 1.0)
        : null;

    final coverUrl = progress.coverUrl;
    Widget thumb = (coverUrl != null && coverUrl.isNotEmpty)
        ? ProgressiveImageWidget(
            networkUrl: coverUrl,
            fit: BoxFit.cover,
            httpHeaders: contentSourceRegistry
                ?.getSource(progress.sourceId)
                ?.getImageDownloadHeaders(imageUrl: coverUrl),
            errorWidget: _placeholder(theme),
          )
        : _placeholder(theme);

    if (blurThumbnails) {
      thumb = ImageFiltered(
        imageFilter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
        child: thumb,
      );
    }

    return Semantics(
      button: true,
      label: '$title, $episodeLabel, $timeLabel',
      child: SizedBox(
        width: 212,
        child: Material(
          color: theme.colorScheme.surfaceContainerLow,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(DesignTokens.radiusLg),
            side: BorderSide(
              color: theme.colorScheme.outlineVariant.withValues(alpha: 0.45),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AspectRatio(
                  aspectRatio: 16 / 9,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      thumb,
                      Center(
                        child: Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.62),
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.8),
                              width: 1.5,
                            ),
                          ),
                          child: const Icon(
                            Icons.play_arrow_rounded,
                            color: Colors.white,
                            size: 22,
                          ),
                        ),
                      ),
                      Positioned(
                        right: DesignTokens.spaceSm,
                        bottom: DesignTokens.spaceSm,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.72),
                            borderRadius: BorderRadius.circular(
                              DesignTokens.radiusSm,
                            ),
                          ),
                          child: Text(
                            timeLabel,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: Colors.white,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                if (fraction != null)
                  LinearProgressIndicator(
                    value: fraction,
                    minHeight: 3,
                    backgroundColor: theme.colorScheme.surfaceContainerHighest,
                  ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: DesignTokens.spaceMd,
                      vertical: DesignTokens.spaceSm,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          title,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '$episodeLabel • $timeLabel',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _placeholder(ThemeData theme) {
    return Container(
      color: theme.colorScheme.surfaceContainerHighest,
      child: Center(
        child: Icon(
          Icons.play_circle_outline_rounded,
          size: 32,
          color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.6),
        ),
      ),
    );
  }
}
