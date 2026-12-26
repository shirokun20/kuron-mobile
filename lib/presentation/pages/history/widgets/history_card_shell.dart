import 'dart:ui';

import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nhasixapp/core/constants/colors_const.dart';
import 'package:nhasixapp/core/constants/design_tokens.dart';
import 'package:nhasixapp/core/constants/text_style_const.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/utils/kuron_motion_policy.dart';
import 'package:nhasixapp/presentation/widgets/progressive_image_widget.dart';

/// Grouped section produced by [groupHistoryByDate].
class HistoryDateGroup<T> {
  const HistoryDateGroup({required this.label, required this.items});

  final String label;
  final List<T> items;
}

/// Consistent compact relative time formatter shared by Reading & Watching
/// history cards (`4s ago`, `12m ago`, `2h ago`, `1d ago`).
String formatHistoryRelativeTime(
  BuildContext context,
  DateTime timestamp, {
  DateTime? now,
}) {
  final l10n = AppLocalizations.of(context)!;
  final current = now ?? DateTime.now();
  final diff = current.difference(timestamp);

  if (diff.inSeconds < 0) return l10n.justNow;
  if (diff.inDays > 0) return l10n.daysAgoShort(diff.inDays);
  if (diff.inHours > 0) return l10n.hoursAgoShort(diff.inHours);
  if (diff.inMinutes > 0) return l10n.minutesAgoShort(diff.inMinutes);
  return l10n.secondsAgoShort(diff.inSeconds.clamp(1, 59));
}

/// Groups history rows by calendar day (`Today`, `Yesterday`, or `MMM d, y`).
List<HistoryDateGroup<T>> groupHistoryByDate<T>(
  BuildContext context,
  List<T> items,
  DateTime Function(T item) dateOf, {
  DateTime? now,
}) {
  if (items.isEmpty) return const [];
  final l10n = AppLocalizations.of(context)!;
  final current = now ?? DateTime.now();
  final todayStart = DateTime(current.year, current.month, current.day);
  // Calendar arithmetic avoids DST drift that Duration(days: 1) can trigger.
  final yesterdayStart = DateTime(current.year, current.month, current.day - 1);
  final localeName = l10n.localeName;
  final dateFormatter = DateFormat.yMMMd(localeName);

  final grouped = <String, List<T>>{};
  for (final item in items) {
    final d = dateOf(item);
    final day = DateTime(d.year, d.month, d.day);
    final label = day == todayStart
        ? l10n.today
        : day == yesterdayStart
        ? l10n.yesterday
        : dateFormatter.format(day);
    grouped.putIfAbsent(label, () => <T>[]).add(item);
  }
  return grouped.entries
      .map((e) => HistoryDateGroup<T>(label: e.key, items: e.value))
      .toList(growable: false);
}

/// Uppercase date group header with right-aligned item count badge.
class HistoryDateGroupHeader extends StatelessWidget {
  const HistoryDateGroupHeader({
    super.key,
    required this.label,
    required this.count,
  });

  final String label;
  final int count;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final style = TextStyleConst.labelSmall.copyWith(
      fontSize: 10.5,
      fontWeight: FontWeight.w800,
      letterSpacing: 0.7,
      color: cs.onSurfaceVariant,
    );

    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 12, 2, 7),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label.toUpperCase(),
              style: style,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Text('$count', style: style),
        ],
      ),
    );
  }
}

/// Unified flat+bordered card anatomy shared by Reading and Watching history.
class UnifiedHistoryCard extends StatelessWidget {
  const UnifiedHistoryCard({
    super.key,
    required this.title,
    required this.metaText,
    required this.relativeTime,
    required this.progressRatio,
    required this.isCompleted,
    required this.onTap,
    required this.resumeTooltip,
    this.sourceLabel,
    this.coverUrl,
    this.httpHeaders,
    this.isLandscapeThumb = false,
    this.blurThumbnails = false,
    this.isBlurred = false,
    this.onRemove,
    this.onOpenDetail,
  });

  final String title;
  final String metaText;
  final String relativeTime;
  final double progressRatio;
  final bool isCompleted;
  final VoidCallback onTap;
  final String resumeTooltip;
  final String? sourceLabel;
  final String? coverUrl;
  final Map<String, String>? httpHeaders;
  final bool isLandscapeThumb;
  final bool blurThumbnails;
  final bool isBlurred;
  final VoidCallback? onRemove;
  final VoidCallback? onOpenDetail;

  static const double progressBarHeight = 3.5;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;
    final isDark = cs.brightness == Brightness.dark;
    final isNote = KuronMotionPolicy.isNoteTheme(context);
    final clampedProgress = isCompleted ? 1.0 : progressRatio.clamp(0.0, 1.0);
    final successFg = isNote
        ? cs.onSurface
        : isDark
        ? AppColors.success
        : Color.alphaBlend(
            Colors.black.withValues(alpha: 0.35),
            AppColors.success,
          );
    final successBg = isNote
        ? cs.surfaceContainerHighest
        : AppColors.success.withValues(alpha: isDark ? 0.16 : 0.14);
    final progressColor = isCompleted ? successFg : cs.primary;
    final radius = BorderRadius.circular(14);

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: cs.surfaceContainer,
        borderRadius: radius,
        border: Border.all(color: cs.outlineVariant),
      ),
      child: Material(
        type: MaterialType.transparency,
        borderRadius: radius,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          borderRadius: radius,
          splashColor: cs.primary.withValues(alpha: 0.12),
          highlightColor: cs.primary.withValues(alpha: 0.06),
          child: Padding(
            padding: const EdgeInsets.all(9),
            child: Row(
              children: [
                _buildThumbnail(context, cs),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        style: TextStyleConst.label.copyWith(
                          color: cs.onSurface,
                          fontWeight: FontWeight.w700,
                          fontSize: 12.5,
                          height: 1.28,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 5,
                        runSpacing: 3,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (sourceLabel != null &&
                              sourceLabel!.trim().isNotEmpty)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5,
                                vertical: 1.5,
                              ),
                              decoration: BoxDecoration(
                                color: cs.surfaceContainerHighest,
                                borderRadius: BorderRadius.circular(5),
                              ),
                              child: Text(
                                sourceLabel!.trim(),
                                style: TextStyleConst.caption.copyWith(
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w700,
                                  color: cs.onSurface,
                                ),
                              ),
                            ),
                          Text(
                            metaText,
                            style: TextStyleConst.caption.copyWith(
                              fontSize: 10.5,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                          if (isCompleted)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5,
                                vertical: 1.5,
                              ),
                              decoration: BoxDecoration(
                                color: successBg,
                                borderRadius: BorderRadius.circular(5),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.check_rounded,
                                    size: 10,
                                    color: successFg,
                                  ),
                                  const SizedBox(width: 2),
                                  Text(
                                    l10n.historyDone,
                                    style: TextStyleConst.caption.copyWith(
                                      fontSize: 9.5,
                                      fontWeight: FontWeight.w700,
                                      color: successFg,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          Text(
                            '· $relativeTime',
                            style: TextStyleConst.caption.copyWith(
                              fontSize: 10.5,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(
                          DesignTokens.radiusFull,
                        ),
                        child: SizedBox(
                          height: progressBarHeight,
                          child: LinearProgressIndicator(
                            key: const Key('historyProgressBar'),
                            value: clampedProgress,
                            minHeight: progressBarHeight,
                            backgroundColor: cs.surfaceContainerHighest,
                            valueColor: AlwaysStoppedAnimation<Color>(
                              progressColor,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                _buildActions(context, cs, l10n),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildThumbnail(BuildContext context, ColorScheme cs) {
    final width = isLandscapeThumb ? 82.0 : 56.0;
    final height = isLandscapeThumb ? 58.0 : 76.0;
    final hasCover = coverUrl != null && coverUrl!.trim().isNotEmpty;

    final placeholder = _MutedCoverPlaceholder(
      icon: isLandscapeThumb
          ? Icons.ondemand_video_outlined
          : Icons.menu_book_outlined,
      borderRadius: BorderRadius.circular(10),
    );

    Widget content = hasCover
        ? ProgressiveImageWidget(
            networkUrl: coverUrl!.trim(),
            width: width,
            height: height,
            fit: BoxFit.cover,
            borderRadius: BorderRadius.circular(10),
            httpHeaders: httpHeaders,
            placeholder: placeholder,
            errorWidget: placeholder,
          )
        : placeholder;

    if (blurThumbnails && hasCover) {
      content = ImageFiltered(
        imageFilter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
        child: content,
      );
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: SizedBox(
        width: width,
        height: height,
        child: Stack(
          fit: StackFit.expand,
          children: [
            content,
            if (isBlurred)
              Positioned.fill(
                child: ClipRect(
                  child: BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
                    child: Container(
                      color: Colors.black.withValues(alpha: 0.6),
                      alignment: Alignment.center,
                      child: Icon(
                        Icons.visibility_off_rounded,
                        size: 16,
                        color: cs.error,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildActions(
    BuildContext context,
    ColorScheme cs,
    AppLocalizations l10n,
  ) {
    final hasMenu = onRemove != null || onOpenDetail != null;
    final isDark = cs.brightness == Brightness.dark;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: 34,
          height: 34,
          child: Material(
            color: cs.primary.withValues(alpha: isDark ? 0.16 : 0.14),
            shape: const CircleBorder(),
            child: InkWell(
              key: const Key('historyResumeButton'),
              onTap: onTap,
              customBorder: const CircleBorder(),
              child: Tooltip(
                message: resumeTooltip,
                child: Icon(
                  isCompleted ? Icons.replay_rounded : Icons.play_arrow_rounded,
                  size: 18,
                  color: cs.primary,
                ),
              ),
            ),
          ),
        ),
        if (hasMenu) ...[
          const SizedBox(height: 2),
          SizedBox(
            width: 30,
            height: 24,
            child: PopupMenuButton<String>(
              key: const Key('historyMoreButton'),
              padding: EdgeInsets.zero,
              tooltip: MaterialLocalizations.of(context).showMenuTooltip,
              icon: Icon(
                Icons.more_vert_rounded,
                size: 16,
                color: cs.onSurfaceVariant,
              ),
              onSelected: (value) {
                if (value == 'detail') {
                  onOpenDetail?.call();
                } else if (value == 'delete') {
                  onRemove?.call();
                }
              },
              itemBuilder: (context) => [
                if (onOpenDetail != null)
                  PopupMenuItem<String>(
                    value: 'detail',
                    child: Row(
                      children: [
                        const Icon(Icons.open_in_new_rounded, size: 18),
                        const SizedBox(width: 8),
                        Text(l10n.details),
                      ],
                    ),
                  ),
                if (onRemove != null)
                  PopupMenuItem<String>(
                    value: 'delete',
                    child: Row(
                      children: [
                        Icon(
                          Icons.delete_outline_rounded,
                          size: 18,
                          color: cs.error,
                        ),
                        const SizedBox(width: 8),
                        Text(l10n.remove, style: TextStyle(color: cs.error)),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _MutedCoverPlaceholder extends StatelessWidget {
  const _MutedCoverPlaceholder({
    required this.icon,
    required this.borderRadius,
  });

  final IconData icon;
  final BorderRadius borderRadius;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return DecoratedBox(
      key: const Key('historyMutedPlaceholder'),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest,
        borderRadius: borderRadius,
        border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.7)),
      ),
      child: Center(
        child: Icon(
          icon,
          size: 18,
          color: cs.onSurfaceVariant.withValues(alpha: 0.7),
        ),
      ),
    );
  }
}
