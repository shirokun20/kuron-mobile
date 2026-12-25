import 'package:material_ui/material_ui.dart';
import 'package:get_it/get_it.dart';
import 'package:kuron_core/kuron_core.dart';

import '../../core/constants/text_style_const.dart';
import '../../core/config/remote_config_service.dart';
import '../../domain/entities/entities.dart';
import '../../l10n/app_localizations.dart';
import '../../core/services/pdf_conversion_service.dart';
import '../../core/services/video_download_coordinator.dart';

import 'package:nhasixapp/core/constants/design_tokens.dart';

import 'kuron_checkbox.dart';
import 'progressive_image_widget.dart';

/// No DesignTokens rung exists for a 3dp progress track; the one
/// sanctioned literal (taste #9 justified constant).
const double _kProgressBarHeight = 3;

/// Flat L1 card shell: 1px outlineVariant border (2px primary when
/// selected), ink clipped to the card radius, elevation 0.
Widget _cardShell({
  required BuildContext context,
  required bool isSelected,
  required VoidCallback? onTap,
  required Widget child,
}) {
  final cs = Theme.of(context).colorScheme;
  final radius = BorderRadius.circular(DesignTokens.radiusXl);
  return Container(
    decoration: BoxDecoration(
      borderRadius: radius,
      border: Border.all(
        color: isSelected ? cs.primary : cs.outlineVariant,
        width: isSelected ? 2 : 1,
      ),
    ),
    child: Material(
      color: cs.surfaceContainer,
      borderRadius: radius,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        borderRadius: radius,
        splashColor: cs.primary.withValues(alpha: 0.1),
        highlightColor: cs.surfaceContainerHighest,
        child: child,
      ),
    ),
  );
}

Widget _coverPlaceholder(ColorScheme cs) {
  return Container(
    color: cs.surfaceContainerHighest,
    child: Center(
      child: Icon(
        Icons.image_not_supported,
        color: cs.onSurfaceVariant,
        size: DesignTokens.space2xl,
      ),
    ),
  );
}

// Widget for displaying individual download item with progress and actions
class DownloadItemWidget extends StatelessWidget {
  const DownloadItemWidget({
    super.key,
    required this.download,
    this.onTap,
    this.onAction,
    this.isSelectionMode = false,
    this.isSelected = false,
    this.isVideoItem = false,
  });

  final DownloadStatus download;
  final VoidCallback? onTap;
  final Function(String action)? onAction;
  final bool isSelectionMode;
  final bool isSelected;
  final bool isVideoItem;

  /// One metadata line: neutral prefix (source · size · pages) plus a
  /// state tail colored by [_getStatusColor].
  ({String prefix, String tail}) _metadataParts(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final prefix = <String>[
      download.sourceId ?? SourceType.nhentai.id,
      if (download.fileSize > 0) download.formattedFileSize,
      if (download.totalPages > 0) _buildPagesText(context, download),
    ].join(' · ');
    final tail = <String>[];
    switch (download.state) {
      case DownloadState.downloading:
        if (download.speed > 0) tail.add(download.formattedSpeed);
        final eta = download.estimatedTimeRemaining;
        if (eta != null) tail.add(l10n.downloadEtaLabel(_formatDuration(eta)));
      case DownloadState.paused:
        tail.add(download.statusText);
      case DownloadState.queued:
        tail.add(l10n.queued);
      case DownloadState.completed:
        tail.add(l10n.completed);
      case DownloadState.failed:
        tail.add(l10n.failed);
      case DownloadState.cancelled:
        // No l10n key exists for cancelled (Part B pins zero new keys);
        // the entity statusText is the same English word.
        tail.add(download.statusText);
    }
    return (prefix: prefix, tail: tail.join(' · '));
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;
    final coverUrl = (download.coverUrl ?? '').trim();
    final hasCover = coverUrl.isNotEmpty;
    final showBar =
        download.state == DownloadState.downloading ||
        download.state == DownloadState.paused ||
        download.state == DownloadState.queued;
    final showPercent =
        download.state == DownloadState.downloading ||
        download.state == DownloadState.paused;
    final actionConstraints = BoxConstraints(
      minWidth: DesignTokens.space3xl,
      minHeight: DesignTokens.space3xl,
    );

    return Padding(
      padding: const EdgeInsets.only(bottom: DesignTokens.spaceSm),
      child: _cardShell(
        context: context,
        isSelected: isSelected,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: DesignTokens.spaceMd,
            vertical: DesignTokens.spaceSm,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              if (isSelectionMode) ...[
                KuronCheckbox(
                  value: isSelected,
                  onChanged: (_) => onTap?.call(),
                  activeColor: cs.primary,
                ),
                const SizedBox(width: DesignTokens.spaceSm),
              ],
              ClipRRect(
                borderRadius: BorderRadius.circular(DesignTokens.radiusMd),
                child: SizedBox(
                  // Landscape video thumb 96x54 (16:9); portrait cover
                  // 64x84. Cover-fit fills the box (no floating contain
                  // stamp in a tall void) and the shorter box keeps
                  // completed cards compact.
                  width: isVideoItem
                      ? DesignTokens.space3xl * 2
                      : DesignTokens.space3xl + DesignTokens.spaceLg,
                  height: isVideoItem
                      ? DesignTokens.space3xl * 2 * 9 / 16
                      : DesignTokens.space3xl * 2 - DesignTokens.spaceMd,
                  child: hasCover
                      ? ProgressiveImageWidget(
                          networkUrl: coverUrl,
                          width: isVideoItem
                              ? DesignTokens.space3xl * 2
                              : DesignTokens.space3xl + DesignTokens.spaceLg,
                          height: isVideoItem
                              ? DesignTokens.space3xl * 2 * 9 / 16
                              : DesignTokens.space3xl * 2 -
                                    DesignTokens.spaceMd,
                          fit: BoxFit.cover,
                          borderRadius: BorderRadius.circular(
                            DesignTokens.radiusMd,
                          ),
                          placeholder: _coverPlaceholder(cs),
                          errorWidget: _coverPlaceholder(cs),
                        )
                      : _coverPlaceholder(cs),
                ),
              ),
              const SizedBox(width: DesignTokens.spaceMd),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      download.title ?? download.contentId,
                      style: TextStyleConst.contentTitle.copyWith(
                        color: cs.onSurface,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: DesignTokens.spaceXs),
                    Builder(
                      builder: (context) {
                        final parts = _metadataParts(context);
                        return Row(
                          children: [
                            Flexible(
                              child: Text(
                                parts.prefix,
                                // onSurface, not onSurfaceVariant
                                // (4.26:1 on light surface, below AA).
                                style: TextStyleConst.bodySmall.copyWith(
                                  color: cs.onSurface,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            if (parts.tail.isNotEmpty) ...[
                              Text(
                                ' · ',
                                style: TextStyleConst.bodySmall.copyWith(
                                  color: cs.onSurface,
                                ),
                                maxLines: 1,
                              ),
                              Flexible(
                                child: Text(
                                  parts.tail,
                                  style: TextStyleConst.bodySmall.copyWith(
                                    color: _getStatusColor(context),
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ],
                        );
                      },
                    ),
                    if (showBar) ...[
                      const SizedBox(height: DesignTokens.spaceSm),
                      Row(
                        children: [
                          Expanded(
                            child: LinearProgressIndicator(
                              value: download.progress,
                              minHeight: _kProgressBarHeight,
                              backgroundColor: cs.onSurface.withValues(
                                alpha: 0.1,
                              ),
                              valueColor: AlwaysStoppedAnimation<Color>(
                                _getProgressColor(context),
                              ),
                            ),
                          ),
                          if (showPercent) ...[
                            const SizedBox(width: DesignTokens.spaceSm),
                            Text(
                              '${download.progressPercentage > 100 ? 100 : download.progressPercentage}%',
                              style: TextStyleConst.bodySmall.copyWith(
                                color: cs.onSurface,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ],
                    if (download.state == DownloadState.failed &&
                        download.error != null) ...[
                      const SizedBox(height: DesignTokens.spaceXs),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            Icons.error_outline,
                            size: DesignTokens.spaceLg,
                            color: _getStatusColor(context),
                          ),
                          const SizedBox(width: DesignTokens.spaceXs),
                          Expanded(
                            child: Text(
                              download.error!,
                              style: TextStyleConst.bodySmall.copyWith(
                                color: _getStatusColor(context),
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              if (!isSelectionMode)
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (download.state == DownloadState.downloading)
                      IconButton(
                        onPressed: onAction == null
                            ? null
                            : () => onAction!('pause'),
                        icon: const Icon(Icons.pause),
                        iconSize: DesignTokens.spaceXl,
                        constraints: actionConstraints,
                        tooltip: l10n.pause,
                      ),
                    if (download.state == DownloadState.paused)
                      IconButton(
                        onPressed: onAction == null
                            ? null
                            : () => onAction!('start'),
                        icon: const Icon(Icons.play_arrow),
                        iconSize: DesignTokens.spaceXl,
                        constraints: actionConstraints,
                        tooltip: l10n.resume,
                      ),
                    IconButton(
                      onPressed: () => _showMoreActions(context),
                      icon: const Icon(Icons.more_vert),
                      iconSize: DesignTokens.spaceXl,
                      constraints: actionConstraints,
                      tooltip: l10n.downloadActions,
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }

  void _showMoreActions(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    showModalBottomSheet(
      context: context,
      backgroundColor: colorScheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(DesignTokens.radiusXl),
        ),
      ),
      builder: (context) => Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Handle bar
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: colorScheme.onSurface.withValues(alpha: 0.3),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(height: DesignTokens.spaceLg),

            // Title
            Text(
              AppLocalizations.of(context)!.downloadActions,
              style: TextStyleConst.titleMedium.copyWith(
                color: colorScheme.onSurface,
              ),
            ),
            const SizedBox(height: DesignTokens.spaceLg),

            // Actions
            if (download.canPause)
              _buildActionTile(
                context,
                icon: Icons.pause,
                title:
                    AppLocalizations.of(context)?.downloadActionPause ??
                    AppLocalizations.of(context)!.pause,
                action: 'pause',
              ),

            if (download.canResume)
              _buildActionTile(
                context,
                icon: Icons.play_arrow,
                title:
                    AppLocalizations.of(context)?.downloadActionResume ??
                    AppLocalizations.of(context)!.resume,
                action: 'start',
              ),

            if (download.canCancel)
              _buildActionTile(
                context,
                icon: Icons.cancel,
                title:
                    AppLocalizations.of(context)?.downloadActionCancel ??
                    AppLocalizations.of(context)!.cancel,
                action: 'cancel',
                isDestructive: true,
              ),

            if (download.canRetry)
              _buildActionTile(
                context,
                icon: Icons.refresh,
                title:
                    AppLocalizations.of(context)?.downloadActionRetry ??
                    AppLocalizations.of(context)!.retry,
                action: 'retry',
              ),

            // Add PDF conversion option for completed downloads
            // This allows users to convert downloaded images to PDF
            if (download.state == DownloadState.completed)
              _buildPdfActionTileIfEnabled(context),

            _buildActionTile(
              context,
              icon: Icons.info_outline,
              title:
                  AppLocalizations.of(context)?.downloadActionDetails ??
                  AppLocalizations.of(context)!.details,
              action: 'details',
            ),

            _buildActionTile(
              context,
              icon: Icons.delete_outline,
              title:
                  AppLocalizations.of(context)?.downloadActionRemove ??
                  AppLocalizations.of(context)!.remove,
              action: 'remove',
              isDestructive: true,
            ),

            const SizedBox(height: DesignTokens.spaceLg),
          ],
        ),
      ),
    );
  }

  Widget _buildActionTile(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String action,
    bool isDestructive = false,
  }) {
    final colorScheme = Theme.of(context).colorScheme;

    return ListTile(
      leading: Icon(
        icon,
        color: isDestructive ? colorScheme.error : colorScheme.onSurface,
      ),
      title: Text(
        title,
        style: TextStyleConst.bodyMedium.copyWith(
          color: isDestructive ? colorScheme.error : colorScheme.onSurface,
        ),
      ),
      onTap: () {
        Navigator.of(context).pop();
        onAction?.call(action);
      },
    );
  }

  Widget _buildPdfActionTileIfEnabled(BuildContext context) {
    if (isVideoItem || isVideoDownloadEntry(download)) {
      return const SizedBox.shrink();
    }
    try {
      final remoteConfig = GetIt.I<RemoteConfigService>();
      // Use sourceId from download, fallback to 'nhentai' if null
      final source = download.sourceId ?? SourceType.nhentai.id;

      final isEnabled = remoteConfig.isFeatureEnabled(
        source,
        (f) => f.generatePdf,
      );

      if (!isEnabled) {
        return const SizedBox.shrink();
      }

      // Check if PDF already exists using FutureBuilder
      return FutureBuilder<bool>(
        future: GetIt.I<PdfConversionService>().isPdfExistForContent(
          download.contentId,
          sourceId: source,
        ),
        builder: (context, snapshot) {
          final pdfExists = snapshot.data ?? false;

          if (pdfExists) {
            return _buildActionTile(
              context,
              icon: Icons.picture_as_pdf,
              title: AppLocalizations.of(context)!.openPdf,
              action: 'open_pdf', // New action for opening PDF
            );
          }

          return _buildActionTile(
            context,
            icon: Icons.picture_as_pdf,
            title:
                AppLocalizations.of(context)?.downloadActionConvertToPdf ??
                AppLocalizations.of(context)!.convertToPdf,
            action: 'convert_pdf',
          );
        },
      );
    } catch (e) {
      // If config service not found or error, default to hidden for safety
      return const SizedBox.shrink();
    }
  }

  /// State roles (primary/secondary/tertiary/error) sit at 2.3–4.0:1
  /// on the card surface in one or both themes; blend each toward the
  /// theme's black/white pole until text clears AA (≥4.5:1).
  Color _aaStatusColor(BuildContext context, Color color) {
    final cs = Theme.of(context).colorScheme;
    return cs.brightness == Brightness.light
        ? Color.alphaBlend(Colors.black.withValues(alpha: 0.35), color)
        : Color.alphaBlend(Colors.white.withValues(alpha: 0.25), color);
  }

  Color _getStatusColor(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    switch (download.state) {
      case DownloadState.queued:
        return colorScheme.onSurface;
      case DownloadState.downloading:
        // If progress is 100%, show success color even if state hasn't updated yet
        if (download.progressPercentage >= 100) {
          return _aaStatusColor(context, colorScheme.tertiary);
        }
        return _aaStatusColor(context, colorScheme.primary);
      case DownloadState.paused:
        return _aaStatusColor(context, colorScheme.secondary);
      case DownloadState.completed:
        return _aaStatusColor(context, colorScheme.tertiary);
      case DownloadState.failed:
        return _aaStatusColor(context, colorScheme.error);
      case DownloadState.cancelled:
        return colorScheme.onSurface;
    }
  }

  Color _getProgressColor(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    switch (download.state) {
      case DownloadState.downloading:
        // If progress is 100%, show success color even if state hasn't updated yet
        if (download.progressPercentage >= 100) {
          return colorScheme.tertiary;
        }
        return colorScheme.primary;
      case DownloadState.paused:
        return colorScheme.secondary;
      case DownloadState.completed:
        return colorScheme.tertiary;
      case DownloadState.failed:
        return colorScheme.error;
      default:
        return colorScheme.onSurface.withValues(alpha: 0.3);
    }
  }

  String _formatDuration(Duration duration) {
    final hours = duration.inHours;
    final minutes = duration.inMinutes.remainder(60);
    final seconds = duration.inSeconds.remainder(60);

    if (hours > 0) {
      return '${hours}h ${minutes}m';
    } else if (minutes > 0) {
      return '${minutes}m ${seconds}s';
    } else {
      return '${seconds}s';
    }
  }

  String _buildPagesText(BuildContext context, DownloadStatus download) {
    if (download.isRangeDownload) {
      // For range downloads, show: "X/Y (Pages A-B of C)"
      return AppLocalizations.of(context)?.downloadPagesRangeFormat(
            download.downloadedPages,
            download.pagesToDownload,
            download.startPage ?? 1,
            download.endPage ?? download.totalPages,
            download.totalPages,
          ) ??
          '${download.downloadedPages}/${download.pagesToDownload} (Pages ${download.startPage ?? 1}-${download.endPage ?? download.totalPages} of ${download.totalPages})';
    } else {
      // For full downloads, show: "X/Y"
      return AppLocalizations.of(context)?.downloadPagesFormat(
            download.downloadedPages,
            download.totalPages,
          ) ??
          '${download.downloadedPages}/${download.totalPages}';
    }
  }
}
