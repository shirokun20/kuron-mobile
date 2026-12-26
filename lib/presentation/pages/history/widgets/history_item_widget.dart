import 'package:material_ui/material_ui.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';

import '../../../../domain/entities/entities.dart';
import 'history_card_shell.dart';

/// Reading history row built on [UnifiedHistoryCard] so Reading & Watching
/// share identical padding, progress bar height, relative time, and actions.
class HistoryItemWidget extends StatelessWidget {
  const HistoryItemWidget({
    super.key,
    required this.history,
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

  final History history;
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
    final l10n = AppLocalizations.of(context)!;
    final progressRatio = history.totalPages > 0
        ? (history.lastPage / history.totalPages).clamp(0.0, 1.0)
        : 0.0;
    final completed =
        history.isCompleted ||
        (history.totalPages > 0 && history.lastPage >= history.totalPages);

    return UnifiedHistoryCard(
      title: history.title ?? l10n.unknownTitle,
      sourceLabel: sourceLabel ?? history.sourceId,
      metaText: l10n.pageProgress(history.lastPage, history.totalPages),
      relativeTime: formatHistoryRelativeTime(
        context,
        history.lastViewed,
        now: now,
      ),
      progressRatio: progressRatio,
      isCompleted: completed,
      coverUrl: history.coverUrl,
      httpHeaders: httpHeaders,
      isLandscapeThumb: false,
      blurThumbnails: blurThumbnails,
      isBlurred: isBlurred,
      onTap: onTap,
      resumeTooltip: completed ? l10n.readAgain : l10n.continueReading,
      onRemove: showRemoveButton ? onRemove : null,
      onOpenDetail: onOpenDetail,
    );
  }
}
