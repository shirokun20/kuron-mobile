import 'package:kuron_core/kuron_core.dart' show Chapter, Content;
import 'package:material_ui/material_ui.dart';
import 'package:nhasixapp/core/constants/design_tokens.dart';
import 'package:nhasixapp/core/constants/text_style_const.dart';
import 'package:nhasixapp/domain/entities/history.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/utils/chapter_group_presenter.dart';
import 'package:nhasixapp/presentation/widgets/download_button_widget.dart';

/// Compact uppercase language pill (e.g. `EN`, `ID`, `ES-LA`).
class ChapterLanguageBadge extends StatelessWidget {
  const ChapterLanguageBadge({
    super.key,
    required this.code,
    this.compact = false,
  });

  final String code;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 5 : 6,
        vertical: compact ? 1 : 2,
      ),
      decoration: BoxDecoration(
        color: colorScheme.primaryContainer,
        borderRadius: BorderRadius.circular(DesignTokens.radiusSm),
        border: Border.all(color: colorScheme.primary.withValues(alpha: 0.28)),
      ),
      child: Text(
        code,
        style: TextStyleConst.labelSmall.copyWith(
          color: colorScheme.onPrimaryContainer,
          fontWeight: FontWeight.w700,
          fontSize: compact ? 10 : 11,
          letterSpacing: 0.2,
          height: 1.2,
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }
}

/// Subtle `RAW` pill shown only when metadata/title genuinely indicates RAW.
class ChapterRawBadge extends StatelessWidget {
  const ChapterRawBadge({super.key});

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: colorScheme.tertiaryContainer,
        borderRadius: BorderRadius.circular(DesignTokens.radiusSm),
        border: Border.all(color: colorScheme.tertiary.withValues(alpha: 0.4)),
      ),
      child: Text(
        'RAW',
        style: TextStyleConst.labelSmall.copyWith(
          color: colorScheme.onTertiaryContainer,
          fontWeight: FontWeight.w700,
          fontSize: 10,
          letterSpacing: 0.3,
          height: 1.2,
        ),
        maxLines: 1,
      ),
    );
  }
}

/// Collapsible multi-variant chapter group card shared between
/// `DetailChapterSection` and `ChapterListBottomSheet`.
class ChapterGroupedCard extends StatelessWidget {
  const ChapterGroupedCard({
    super.key,
    required this.group,
    required this.parentContent,
    required this.chapterHistory,
    required this.isExpanded,
    required this.onToggleExpanded,
    required this.onChapterTap,
    required this.canDownload,
    required this.formatLanguageLabel,
    required this.fallbackDisplayIndex,
    this.showProgressText = true,
    this.margin = const EdgeInsets.only(bottom: 10),
  });

  final ChapterGroup group;
  final Content parentContent;
  final Map<String, History> chapterHistory;
  final bool isExpanded;
  final VoidCallback onToggleExpanded;
  final ValueChanged<Chapter> onChapterTap;
  final bool canDownload;
  final String Function(String languageKey) formatLanguageLabel;
  final int fallbackDisplayIndex;
  final bool showProgressText;
  final EdgeInsetsGeometry margin;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final hasAnyRead = group.variants.any(
      (c) => chapterHistory.containsKey(c.id),
    );
    final allCompleted =
        hasAnyRead &&
        group.variants.every((c) => chapterHistory[c.id]?.isCompleted ?? false);
    const maxSummaryCodes = 4;
    final visibleCodes = group.languageCodes.take(maxSummaryCodes).toList();
    final extraCodeCount = group.languageCodes.length - visibleCodes.length;
    final codesSummary = visibleCodes.isEmpty
        ? null
        : extraCodeCount > 0
        ? '${visibleCodes.join(' • ')} +$extraCodeCount'
        : visibleCodes.join(' • ');
    final badgeText = group.numberLabel ?? '$fallbackDisplayIndex';
    final languageGroups = isExpanded
        ? ChapterGroupPresenter.groupVariantsByLanguage(group.variants)
        : const <ChapterLanguageVariantGroup>[];

    return Container(
      margin: margin,
      decoration: BoxDecoration(
        color: colorScheme.surface,
        borderRadius: BorderRadius.circular(DesignTokens.radiusLg),
        border: Border.all(
          color: allCompleted
              ? colorScheme.tertiary
              : hasAnyRead
              ? colorScheme.primary.withValues(alpha: 0.55)
              : colorScheme.outlineVariant.withValues(alpha: 0.65),
          width: hasAnyRead ? 1.3 : 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            button: true,
            expanded: isExpanded,
            label: codesSummary == null
                ? '${group.label}, ${group.variants.length} variants'
                : '${group.label}, ${group.variants.length} variants, $codesSummary',
            child: Material(
              color: isExpanded
                  ? colorScheme.surfaceContainerHighest.withValues(alpha: 0.35)
                  : Colors.transparent,
              child: InkWell(
                onTap: onToggleExpanded,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      Container(
                        width: 44,
                        height: 44,
                        padding: const EdgeInsets.all(4),
                        decoration: BoxDecoration(
                          color: allCompleted
                              ? colorScheme.tertiaryContainer
                              : colorScheme.primaryContainer,
                          borderRadius: BorderRadius.circular(
                            DesignTokens.radiusMd,
                          ),
                        ),
                        child: Center(
                          child: allCompleted
                              ? Icon(
                                  Icons.check,
                                  color: colorScheme.onTertiaryContainer,
                                  size: 22,
                                )
                              : group.kind == ChapterGroupKind.volume &&
                                    group.numberLabel == null
                              ? Icon(
                                  Icons.auto_stories_outlined,
                                  color: colorScheme.onPrimaryContainer,
                                  size: 20,
                                )
                              : FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                    badgeText,
                                    style: TextStyleConst.titleMedium.copyWith(
                                      color: colorScheme.onPrimaryContainer,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              group.label,
                              style: TextStyleConst.bodyLarge.copyWith(
                                fontWeight: FontWeight.w700,
                                color: allCompleted
                                    ? colorScheme.tertiary
                                    : colorScheme.onSurface,
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: DesignTokens.spaceXs),
                            Wrap(
                              spacing: 6,
                              runSpacing: 2,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                if (codesSummary != null)
                                  Text(
                                    codesSummary,
                                    style: TextStyleConst.labelSmall.copyWith(
                                      color: colorScheme.primary,
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: 0.2,
                                    ),
                                  ),
                                Text(
                                  '${group.variants.length} variants',
                                  style: TextStyleConst.bodySmall.copyWith(
                                    color: colorScheme.onSurfaceVariant,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(
                        isExpanded ? Icons.expand_less : Icons.expand_more,
                        color: colorScheme.onSurfaceVariant,
                        size: 22,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (isExpanded) ...[
            Divider(
              height: 1,
              color: colorScheme.outlineVariant.withValues(alpha: 0.55),
            ),
            for (
              var groupIdx = 0;
              groupIdx < languageGroups.length;
              groupIdx++
            ) ...[
              if (groupIdx > 0)
                Divider(
                  height: 1,
                  color: colorScheme.outlineVariant.withValues(alpha: 0.5),
                ),
              _ChapterLanguageSubheader(
                languageGroup: languageGroups[groupIdx],
                label: formatLanguageLabel(
                  languageGroups[groupIdx].languageKey,
                ),
              ),
              for (
                var i = 0;
                i < languageGroups[groupIdx].variants.length;
                i++
              ) ...[
                if (i > 0)
                  Divider(
                    height: 1,
                    indent: 14,
                    endIndent: 14,
                    color: colorScheme.outlineVariant.withValues(alpha: 0.35),
                  ),
                _ChapterVariantSubRow(
                  chapter: languageGroups[groupIdx].variants[i],
                  groupLabel: group.label,
                  parentContent: parentContent,
                  history:
                      chapterHistory[languageGroups[groupIdx].variants[i].id],
                  onTap: () =>
                      onChapterTap(languageGroups[groupIdx].variants[i]),
                  canDownload: canDownload,
                  showProgressText: showProgressText,
                ),
              ],
            ],
          ],
        ],
      ),
    );
  }
}

class _ChapterLanguageSubheader extends StatelessWidget {
  const _ChapterLanguageSubheader({
    required this.languageGroup,
    required this.label,
  });

  final ChapterLanguageVariantGroup languageGroup;
  final String label;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final code = languageGroup.languageCode;
    final headerText = code != null && !label.toUpperCase().contains('($code)')
        ? '$label ($code) · ${languageGroup.variants.length}'
        : '$label · ${languageGroup.variants.length}';

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.45),
      child: Row(
        children: [
          Expanded(
            child: Text(
              headerText,
              style: TextStyleConst.labelSmall.copyWith(
                color: colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.2,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

class _ChapterVariantSubRow extends StatelessWidget {
  const _ChapterVariantSubRow({
    required this.chapter,
    required this.groupLabel,
    required this.parentContent,
    required this.history,
    required this.onTap,
    required this.canDownload,
    required this.showProgressText,
  });

  final Chapter chapter;
  final String groupLabel;
  final Content parentContent;
  final History? history;
  final VoidCallback onTap;
  final bool canDownload;
  final bool showProgressText;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;
    final isRead = history != null;
    final isCompleted = history?.isCompleted ?? false;
    final isExternal = chapter.isExternal;
    final externalHost = isExternal
        ? (Uri.tryParse(chapter.externalUrl!.trim())?.host ?? '')
        : '';
    final isRaw = ChapterGroupPresenter.isRawChapter(chapter);
    final uploader = ChapterGroupPresenter.meaningfulScanGroup(chapter);
    final title = ChapterGroupPresenter.displayTitle(
      chapter,
      fallbackLabel: groupLabel,
    );

    final subtitleParts = [
      if (isExternal && externalHost.isNotEmpty)
        l10n.externalChapterBadge(externalHost),
      ?uploader,
      if (showProgressText && isRead)
        isCompleted
            ? l10n.chapterCompleted
            : l10n.continueFromPage(history!.lastPage),
    ];

    final chapterContent = (canDownload && !isExternal)
        ? Content(
            id: chapter.id,
            title: '${parentContent.title} - $title',
            coverUrl: parentContent.coverUrl,
            uploadDate: chapter.uploadDate ?? DateTime.now(),
            language: parentContent.language,
            pageCount: 0,
            imageUrls: const [],
            sourceId: parentContent.sourceId,
            url: chapter.url,
            relatedContent: const [],
            tags: parentContent.tags,
            artists: parentContent.artists,
            groups: parentContent.groups,
            characters: parentContent.characters,
            parodies: parentContent.parodies,
            favorites: 0,
          )
        : null;

    final readStatusLabel = isCompleted
        ? l10n.chapterCompleted
        : isRead
        ? l10n.continueFromPage(history!.lastPage)
        : null;

    return Material(
      color: isRead
          ? colorScheme.surfaceContainerHighest.withValues(alpha: 0.3)
          : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
          child: Row(
            children: [
              // Compact read status indicator
              Semantics(
                label: readStatusLabel,
                child: SizedBox(
                  width: 18,
                  child: Center(
                    child: isCompleted
                        ? Icon(
                            Icons.check_circle,
                            size: 16,
                            color: colorScheme.tertiary,
                          )
                        : isRead
                        ? Container(
                            width: 9,
                            height: 9,
                            decoration: BoxDecoration(
                              color: colorScheme.primary,
                              shape: BoxShape.circle,
                            ),
                          )
                        : Container(
                            width: 7,
                            height: 7,
                            decoration: BoxDecoration(
                              color: colorScheme.outlineVariant,
                              shape: BoxShape.circle,
                            ),
                          ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (isRaw) ...[
                      const ChapterRawBadge(),
                      const SizedBox(height: 3),
                    ],
                    Text(
                      title,
                      style: TextStyleConst.bodyMedium.copyWith(
                        fontWeight: isRead ? FontWeight.w700 : FontWeight.w600,
                        color: isCompleted
                            ? colorScheme.onSurfaceVariant
                            : isRead
                            ? colorScheme.primary
                            : colorScheme.onSurface,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (subtitleParts.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          Icon(
                            uploader != null
                                ? Icons.groups_2_outlined
                                : Icons.schedule,
                            size: 12,
                            color: colorScheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(
                              subtitleParts.join(' • '),
                              style: TextStyleConst.bodySmall.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              if (chapterContent != null)
                SizedBox(
                  width: 48,
                  height: 48,
                  child: DownloadButtonWidget(
                    content: chapterContent,
                    size: DownloadButtonSize.small,
                    showText: false,
                    showProgress: true,
                  ),
                ),
              const SizedBox(width: 4),
              Icon(
                isExternal ? Icons.open_in_new : Icons.chevron_right_rounded,
                size: 18,
                color: colorScheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
