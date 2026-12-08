import 'dart:ui';

import 'package:material_ui/material_ui.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/core/constants/design_tokens.dart';
import 'package:nhasixapp/core/di/service_locator.dart';
import 'package:kuron_core/kuron_core.dart';

import '../../../../core/constants/text_style_const.dart';
import '../../../../domain/entities/watch_progress.dart';
import '../../../widgets/progressive_image_widget.dart';

/// Row for one watched series (latest episode) in the Watching tab.
class WatchHistoryItemWidget extends StatelessWidget {
  const WatchHistoryItemWidget({
    super.key,
    required this.progress,
    required this.onTap,
    this.onRemove,
    this.showRemoveButton = true,
    this.blurThumbnails = false,
    this.isBlurred = false,
  });

  final WatchProgress progress;
  final VoidCallback onTap;
  final VoidCallback? onRemove;
  final bool showRemoveButton;
  final bool blurThumbnails;
  final bool isBlurred;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      elevation: DesignTokens.elevationMd,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(DesignTokens.radiusLg),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              _buildThumbnail(context),
              const SizedBox(width: 16),
              Expanded(child: _buildContentInfo(context)),
              if (showRemoveButton && onRemove != null) _buildActions(context),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildThumbnail(BuildContext context) {
    final coverUrl = progress.coverUrl;
    final thumbnailContent = coverUrl != null && coverUrl.isNotEmpty
        ? ProgressiveImageWidget(
            networkUrl: coverUrl,
            width: 80,
            height: 120,
            fit: BoxFit.cover,
            borderRadius: BorderRadius.circular(DesignTokens.radiusMd),
            httpHeaders: getIt<ContentSourceRegistry>()
                .getSource(progress.sourceId)
                ?.getImageDownloadHeaders(imageUrl: coverUrl),
          )
        : Container(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: Icon(
              Icons.image_not_supported,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
              size: 32,
            ),
          );

    Widget image = thumbnailContent;
    if (blurThumbnails) {
      image = ImageFiltered(
        imageFilter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
        child: image,
      );
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(DesignTokens.radiusMd),
      child: SizedBox(
        width: 80,
        height: 120,
        child: Stack(
          fit: StackFit.expand,
          children: [
            image,
            if (isBlurred) _buildBlacklistedThumbnailOverlay(context),
          ],
        ),
      ),
    );
  }

  Widget _buildBlacklistedThumbnailOverlay(BuildContext context) {
    final theme = Theme.of(context);
    return Positioned.fill(
      child: ClipRect(
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
          child: Container(
            color: Colors.black.withValues(alpha: 0.62),
            alignment: Alignment.center,
            child: Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: theme.colorScheme.errorContainer.withValues(alpha: 0.9),
                borderRadius: BorderRadius.circular(DesignTokens.radiusFull),
                border: Border.all(
                  color: theme.colorScheme.error.withValues(alpha: 0.35),
                ),
              ),
              child: Icon(
                Icons.visibility_off,
                color: theme.colorScheme.onErrorContainer,
                size: 20,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildContentInfo(BuildContext context) {
    final loc = AppLocalizations.of(context)!;
    final episodeLabel = progress.chapterTitle ?? progress.chapterId;
    final position = _formatPosition(progress.positionMs);
    final durationMs = progress.durationMs;
    final durationText = durationMs != null && durationMs > 0
        ? loc.watchProgressTime(position, _formatPosition(durationMs))
        : position;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          (progress.title?.isNotEmpty ?? false)
              ? progress.title!
              : progress.contentId,
          style: TextStyleConst.titleSmall,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: 4),
        Text(
          loc.resumeEpisodeAt(episodeLabel, durationText),
          style: TextStyleConst.caption.copyWith(
            color: Theme.of(context).colorScheme.primary,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: 4),
        Text(
          _formatDateTime(progress.lastViewed),
          style: TextStyleConst.caption.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant
                .withValues(alpha: 0.8),
          ),
        ),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(DesignTokens.radiusFull),
          child: LinearProgressIndicator(
            value: progress.progressRatio > 0 ? progress.progressRatio : null,
            minHeight: 4,
          ),
        ),
      ],
    );
  }

  Widget _buildActions(BuildContext context) {
    return Column(
      children: [
        IconButton(
          onPressed: onTap,
          icon: const Icon(Icons.play_arrow),
          color: Theme.of(context).colorScheme.primary,
          tooltip: AppLocalizations.of(context)!.watchNow,
        ),
        IconButton(
          onPressed: onRemove,
          icon: const Icon(Icons.delete_outline),
          color: Theme.of(context).colorScheme.onSurfaceVariant,
          tooltip: AppLocalizations.of(context)!.remove,
        ),
      ],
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

  static String _formatDateTime(DateTime dateTime) {
    final day = dateTime.day.toString().padLeft(2, '0');
    final month = dateTime.month.toString().padLeft(2, '0');
    final year = dateTime.year.toString();
    final hour = dateTime.hour.toString().padLeft(2, '0');
    final minute = dateTime.minute.toString().padLeft(2, '0');
    return '$day/$month/$year $hour:$minute';
  }
}
