import 'package:material_ui/material_ui.dart';

import '../../../domain/entities/entities.dart';
import '../../core/constants/text_style_const.dart';
import '../../core/constants/design_tokens.dart';
import '../../l10n/app_localizations.dart';
import '../downloads/state/download_bloc.dart';

// Conditional single-line summary strip (Item #232 Part B): renders
// only what is actionable — active progress/speed, idle total size,
// tappable failed count — and vanishes when there is nothing to say.
class DownloadStatsWidget extends StatelessWidget {
  const DownloadStatsWidget({
    super.key,
    required this.state,
    this.onShowFailed,
  });

  final DownloadLoaded state;
  final VoidCallback? onShowFailed;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;

    if (state.downloads.isEmpty && !state.isProcessing) {
      return const SizedBox.shrink();
    }

    // onSurface (not onSurfaceVariant): variant is 4.26:1 on the
    // light surface — below AA for this text size.
    final segmentStyle = TextStyleConst.bodySmall.copyWith(color: cs.onSurface);
    final aaError = cs.brightness == Brightness.light
        ? Color.alphaBlend(Colors.black.withValues(alpha: 0.3), cs.error)
        : Color.alphaBlend(Colors.white.withValues(alpha: 0.25), cs.error);

    if (state.isProcessing) {
      return Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: DesignTokens.spaceLg,
          vertical: DesignTokens.spaceSm,
        ),
        child: Row(
          children: [
            SizedBox(
              width: DesignTokens.spaceLg,
              height: DesignTokens.spaceLg,
              child: CircularProgressIndicator(
                strokeWidth: DesignTokens.spaceXs / 2,
                valueColor: AlwaysStoppedAnimation<Color>(cs.primary),
              ),
            ),
            const SizedBox(width: DesignTokens.spaceSm),
            Flexible(
              child: Text(
                state is DownloadProcessing
                    ? (state as DownloadProcessing).operation
                    : l10n.processing,
                style: segmentStyle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      );
    }

    final activeDownloads = state.downloads
        .where((d) => d.state == DownloadState.downloading)
        .toList();
    final failedDownloads = state.downloads
        .where((d) => d.state == DownloadState.failed)
        .toList();
    final totalSpeed = activeDownloads.fold<double>(0, (s, d) => s + d.speed);
    final totalSize = state.downloads.fold<int>(0, (s, d) => s + d.fileSize);

    // Labels flex+ellipsis; values are intrinsic (never ellipsized)
    // so percent/speed stay readable in the mixed active+failed
    // state at 360dp + 1.5x.
    Widget label(String text) => Flexible(
      child: Text(
        text,
        style: segmentStyle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
    Widget value(String text) =>
        Text(text, style: segmentStyle, maxLines: 1, softWrap: false);
    Widget sep() => Text(' · ', style: segmentStyle, maxLines: 1);

    final children = <Widget>[];
    if (activeDownloads.isNotEmpty) {
      final pct = (_calcTotalProgress(activeDownloads) * 100).toInt();
      children.add(label(l10n.overallProgress));
      children.add(sep());
      children.add(value('$pct%'));
      children.add(sep());
      children.add(label('${l10n.speed}:'));
      children.add(sep());
      // Always shown while active, even at 0 B/s (stall honesty).
      children.add(value(_formatSpeed(totalSpeed)));
    } else {
      // No separator after the colon: "Download: · 289.1 MB" was a
      // real-device typo. A plain gap only.
      children.add(label('${l10n.download}:'));
      children.add(const SizedBox(width: DesignTokens.spaceXs));
      children.add(value(_formatSize(totalSize)));
    }

    if (failedDownloads.isNotEmpty) {
      final n = failedDownloads.length;
      final failedText = l10n.downloadsFailed(n, n == 1 ? '' : 's');
      final failedStyle = TextStyleConst.bodySmall.copyWith(color: aaError);
      children.add(Text(' · ', style: segmentStyle, maxLines: 1));
      if (onShowFailed != null) {
        children.add(
          Flexible(
            child: Tooltip(
              message: failedText,
              child: InkWell(
                onTap: onShowFailed,
                borderRadius: BorderRadius.circular(DesignTokens.radiusSm),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minHeight: DesignTokens.space3xl,
                  ),
                  child: Center(
                    child: Text(
                      failedText,
                      style: failedStyle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      } else {
        children.add(
          Flexible(
            child: Text(
              failedText,
              style: failedStyle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        );
      }
    }

    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: DesignTokens.spaceLg,
        vertical: DesignTokens.spaceSm,
      ),
      child: Row(children: children),
    );
  }

  double _calcTotalProgress(List<DownloadStatus> active) {
    if (active.isEmpty) return 0.0;
    final total = active.fold<int>(0, (s, d) => s + d.totalPages);
    final done = active.fold<int>(0, (s, d) => s + d.downloadedPages);
    return total == 0 ? 0.0 : done / total;
  }

  String _formatSpeed(double speed) {
    if (speed <= 0) return '0 B/s';
    const units = ['B/s', 'KB/s', 'MB/s', 'GB/s'];
    var v = speed;
    var i = 0;
    while (v >= 1024 && i < units.length - 1) {
      v /= 1024;
      i++;
    }
    return '${v.toStringAsFixed(1)} ${units[i]}';
  }

  String _formatSize(int bytes) {
    if (bytes == 0) return '0 B';
    const units = ['B', 'KB', 'MB', 'GB'];
    var v = bytes.toDouble();
    var i = 0;
    while (v >= 1024 && i < units.length - 1) {
      v /= 1024;
      i++;
    }
    return '${v.toStringAsFixed(1)} ${units[i]}';
  }
}
