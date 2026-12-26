import 'dart:ui';

import 'package:material_ui/material_ui.dart';
import 'package:kuron_core/kuron_core.dart' show normalizeWhitespace;
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/core/constants/design_tokens.dart';
import 'package:nhasixapp/core/constants/text_style_const.dart';
import 'package:nhasixapp/core/di/service_locator.dart';
import 'package:nhasixapp/domain/entities/entities.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/detail/widgets/chapter_group_widgets.dart';
import 'package:nhasixapp/presentation/utils/chapter_group_presenter.dart';
import 'package:nhasixapp/presentation/utils/chapter_language_presenter.dart';
import 'package:nhasixapp/presentation/widgets/download_button_widget.dart';
import 'package:nhasixapp/domain/services/ehentai_download_strategy.dart';
import 'package:nhasixapp/presentation/widgets/progressive_image_widget.dart';
import 'package:nhasixapp/presentation/widgets/kuro_mascot.dart';

class DetailTitleSection extends StatelessWidget {
  const DetailTitleSection({super.key, required this.content});

  final Content content;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          normalizeWhitespace(content.title),
          style: TextStyleConst.headingLarge.copyWith(
            color: colorScheme.onSurface,
            height: 1.3,
          ),
        ),
        if (content.englishTitle != null &&
            content.englishTitle != content.title) ...[
          const SizedBox(height: 8),
          Text(
            normalizeWhitespace(content.englishTitle!),
            style: TextStyleConst.bodyLarge.copyWith(
              color: colorScheme.onSurfaceVariant,
              fontStyle: FontStyle.italic,
            ),
          ),
        ],
        if (content.japaneseTitle != null &&
            content.japaneseTitle != content.title) ...[
          const SizedBox(height: 4),
          Text(
            normalizeWhitespace(content.japaneseTitle!),
            style: TextStyleConst.bodyMedium.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }
}

class DetailBlacklistBanner extends StatelessWidget {
  const DetailBlacklistBanner({super.key, required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colorScheme.errorContainer.withValues(alpha: 0.75),
        borderRadius: BorderRadius.circular(DesignTokens.radiusLg),
        border: Border.all(color: colorScheme.error.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.visibility_off_rounded,
            color: colorScheme.onErrorContainer,
            size: 18,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: TextStyleConst.bodySmall.copyWith(
                color: colorScheme.onErrorContainer,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class DetailBlacklistedCoverOverlay extends StatelessWidget {
  const DetailBlacklistedCoverOverlay({super.key, required this.compact});

  final bool compact;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Positioned.fill(
      child: ClipRect(
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
          child: Container(
            color: Colors.black.withValues(alpha: 0.62),
            alignment: Alignment.center,
            child: Container(
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 10 : 12,
                vertical: compact ? 6 : 8,
              ),
              decoration: BoxDecoration(
                color: colorScheme.errorContainer.withValues(alpha: 0.9),
                borderRadius: BorderRadius.circular(DesignTokens.radiusFull),
                border: Border.all(
                  color: colorScheme.error.withValues(alpha: 0.35),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.visibility_off_rounded,
                    size: compact ? 14 : 16,
                    color: colorScheme.error,
                  ),
                  if (!compact) ...[
                    const SizedBox(width: 6),
                    Text(
                      'BLACKLISTED',
                      style: TextStyleConst.labelSmall.copyWith(
                        color: colorScheme.onErrorContainer,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.3,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class DetailMetadataSection extends StatelessWidget {
  const DetailMetadataSection({
    super.key,
    required this.title,
    required this.items,
  });

  final String title;
  final List<DetailMetadataItem> items;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(DesignTokens.radiusXl),
        border: Border.all(color: colorScheme.outline),
        boxShadow: [
          BoxShadow(
            color: colorScheme.scrim.withValues(alpha: 0.1),
            blurRadius: 8,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.info_outline, color: colorScheme.primary, size: 20),
              const SizedBox(width: 8),
              Text(
                title,
                style: TextStyleConst.headingMedium.copyWith(
                  color: colorScheme.onSurface,
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          ...items.map(DetailMetadataRow.new),
        ],
      ),
    );
  }
}

class DetailMetadataLink {
  const DetailMetadataLink({
    required this.text,
    required this.onTap,
    required this.type,
    required this.resolveColor,
  });

  final String text;
  final VoidCallback onTap;
  final String type;
  final Color Function(String type) resolveColor;
}

class DetailMetadataItem {
  const DetailMetadataItem({
    required this.label,
    required this.value,
    this.icon,
    this.links,
  });

  final String label;
  final String value;
  final IconData? icon;

  /// When non-empty, the value renders as independently tappable names
  /// (e.g. multiple artists) instead of plain text.
  final List<DetailMetadataLink>? links;
}

class DetailMetadataRow extends StatelessWidget {
  const DetailMetadataRow(this.item, {super.key});

  final DetailMetadataItem item;

  @override
  Widget build(BuildContext context) {
    // The info rail is draggable (280-560dp). When the row gets too narrow
    // for the label + value side-by-side, stack them: label row on top,
    // value full-width below. LayoutBuilder keeps this automatic — the same
    // widget also adapts on very narrow phones.
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 240) {
          return _compactCard(context);
        }
        return _wideCard(context);
      },
    );
  }

  Widget _wideCard(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: _cardDecoration(colorScheme),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (item.icon != null) ...[
            Icon(item.icon, color: colorScheme.onSurfaceVariant, size: 18),
            const SizedBox(width: 12),
          ],
          SizedBox(
            width: 80,
            child: Text(
              item.label,
              style: TextStyleConst.labelMedium.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(width: 16),
          Expanded(child: _valueWidget(colorScheme)),
        ],
      ),
    );
  }

  Widget _compactCard(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: _cardDecoration(colorScheme),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (item.icon != null) ...[
                Icon(item.icon, color: colorScheme.onSurfaceVariant, size: 16),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Text(
                  item.label,
                  style: TextStyleConst.labelMedium.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          _valueWidget(colorScheme),
        ],
      ),
    );
  }

  BoxDecoration _cardDecoration(ColorScheme colorScheme) => BoxDecoration(
    color: colorScheme.surface,
    borderRadius: BorderRadius.circular(DesignTokens.radiusMd),
    border: Border.all(color: colorScheme.outline.withValues(alpha: 0.5)),
  );

  Widget _valueWidget(ColorScheme colorScheme) {
    if (item.links != null && item.links!.isNotEmpty) {
      return Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [for (final link in item.links!) _CreatorChip(link: link)],
      );
    }
    return Text(
      item.value,
      style: TextStyleConst.bodyLarge.copyWith(color: colorScheme.onSurface),
    );
  }
}

/// Creator chip — same construction as [DetailTagSection] chips: 1px
/// type-colored border, tinted fill, no underline. One visual language for
/// everything tappable on this screen.
class _CreatorChip extends StatelessWidget {
  const _CreatorChip({required this.link});

  final DetailMetadataLink link;

  @override
  Widget build(BuildContext context) {
    final color = link.resolveColor(link.type);
    return InkWell(
      onTap: link.onTap,
      borderRadius: BorderRadius.circular(DesignTokens.radiusXl),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(DesignTokens.radiusXl),
          border: Border.all(color: color.withValues(alpha: 0.8)),
        ),
        child: Text(
          link.text,
          style: TextStyleConst.bodyMedium.copyWith(color: color),
        ),
      ),
    );
  }
}

class DetailSynopsisSection extends StatelessWidget {
  const DetailSynopsisSection({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          AppLocalizations.of(context)!.descriptionLabel,
          style: TextStyleConst.headingSmall.copyWith(
            color: colorScheme.onSurface,
          ),
        ),
        const SizedBox(height: 12),
        Text(
          text,
          style: TextStyleConst.bodyMedium.copyWith(
            color: colorScheme.onSurfaceVariant,
            height: 1.5,
          ),
        ),
      ],
    );
  }
}

class DetailTagSection extends StatelessWidget {
  const DetailTagSection({
    super.key,
    required this.title,
    required this.tags,
    required this.resolveColor,
    required this.onTagTap,
    required this.formatCount,
  });

  final String title;
  final List<Tag> tags;
  final Color Function(String type) resolveColor;
  final void Function(Tag tag) onTagTap;
  final String Function(int count) formatCount;

  @override
  Widget build(BuildContext context) {
    if (tags.isEmpty) {
      return const SizedBox.shrink();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: TextStyleConst.headingSmall.copyWith(
            color: Theme.of(context).colorScheme.onSurface,
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: tags.map((tag) {
            final color = resolveColor(tag.type);
            return GestureDetector(
              onTap: () => onTagTap(tag),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(DesignTokens.radiusXl),
                  border: Border.all(color: color.withValues(alpha: 0.8)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      tag.name,
                      style: TextStyleConst.bodyMedium.copyWith(color: color),
                    ),
                    if (tag.count > 0) ...[
                      const SizedBox(width: 4),
                      Text(
                        formatCount(tag.count),
                        style: TextStyleConst.overline.copyWith(
                          color: color.withValues(alpha: 0.7),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            );
          }).toList(),
        ),
      ],
    );
  }
}

class DetailChapterSection extends StatefulWidget {
  const DetailChapterSection({
    super.key,
    required this.content,
    required this.chapterHistory,
    required this.onChapterTap,
    required this.onViewAll,
    required this.formatDate,
    required this.formatLanguageLabel,
    required this.canDownload,
    this.availableLanguageKeys,
    this.selectedLanguageKey,
    this.isLoadingSelectedLanguage = false,
    this.isVolumeMode = false,
    this.onLanguageSelected,
  });

  final Content content;
  final Map<String, History> chapterHistory;
  final ValueChanged<Chapter> onChapterTap;
  final ValueChanged<String?> onViewAll;
  final String Function(DateTime date) formatDate;
  final String Function(String languageCode) formatLanguageLabel;
  final bool canDownload;
  final List<String>? availableLanguageKeys;
  final String? selectedLanguageKey;
  final bool isLoadingSelectedLanguage;
  final bool isVolumeMode;
  final ValueChanged<String>? onLanguageSelected;

  @override
  State<DetailChapterSection> createState() => _DetailChapterSectionState();
}

class _DetailChapterSectionState extends State<DetailChapterSection> {
  String? _selectedLanguageKey;
  bool _showAllLanguages = false;
  final Map<String, bool> _groupExpandedOverrides = {};

  @override
  void didUpdateWidget(covariant DetailChapterSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.content.id != widget.content.id) {
      _groupExpandedOverrides.clear();
      _showAllLanguages = false;
    } else if (oldWidget.selectedLanguageKey != widget.selectedLanguageKey) {
      _showAllLanguages = false;
    }
  }

  void _selectAllLanguages() {
    setState(() => _showAllLanguages = true);
  }

  void _selectLanguage(String key) {
    setState(() {
      _showAllLanguages = false;
      _selectedLanguageKey = key;
    });
    widget.onLanguageSelected?.call(key);
  }

  bool _isGroupExpanded(ChapterGroup group) {
    final override = _groupExpandedOverrides[group.key];
    if (override != null) return override;
    return group.variants.length <= 5;
  }

  void _toggleGroup(ChapterGroup group) {
    setState(() {
      _groupExpandedOverrides[group.key] = !_isGroupExpanded(group);
    });
  }

  @override
  Widget build(BuildContext context) {
    final chapters = widget.content.chapters!;
    final l10n = AppLocalizations.of(context)!;
    final rawConfig = getIt<RemoteConfigService>().getRawConfig(
      widget.content.sourceId,
    );
    final supportsEhentaiGalleryDownload =
        EhentaiDownloadStrategyResolver.supports(
          widget.content,
          rawConfig: rawConfig,
        );
    final loadedPresentation = ChapterLanguagePresenter.build(
      chapters,
      selectedKey: _selectedLanguageKey,
      labelForKey: widget.formatLanguageLabel,
    );
    final loadedByKey = {
      for (final lane in loadedPresentation.lanes) lane.key: lane,
    };
    final availableLanguageKeys =
        (widget.availableLanguageKeys?.isNotEmpty ?? false)
        ? widget.availableLanguageKeys!
              .map(ChapterLanguagePresenter.normalize)
              .where((key) => key.isNotEmpty)
              .toSet()
              .toList()
        : loadedPresentation.lanes.map((lane) => lane.key).toList();
    availableLanguageKeys.sort((a, b) {
      if (a == unknownChapterLanguageKey) return 1;
      if (b == unknownChapterLanguageKey) return -1;
      return a.compareTo(b);
    });
    final preferredSelection =
        widget.selectedLanguageKey ?? _selectedLanguageKey;
    final normalizedSelection = preferredSelection == null
        ? null
        : ChapterLanguagePresenter.normalize(preferredSelection);
    final selectedLanguageKey =
        availableLanguageKeys.contains(normalizedSelection)
        ? normalizedSelection
        : (loadedPresentation.selectedKey != null &&
              availableLanguageKeys.contains(loadedPresentation.selectedKey))
        ? loadedPresentation.selectedKey
        : (availableLanguageKeys.contains('en')
              ? 'en'
              : availableLanguageKeys.firstOrNull);
    if (widget.selectedLanguageKey == null) {
      _selectedLanguageKey = selectedLanguageKey;
    }
    final hasMultipleLanguageOptions = availableLanguageKeys.length > 1;
    final isAllMode = hasMultipleLanguageOptions && _showAllLanguages;
    final selectedLane = selectedLanguageKey == null
        ? null
        : loadedByKey[selectedLanguageKey];
    final selectedChapters = selectedLane?.chapters ?? const <Chapter>[];
    final visibleChapters = (hasMultipleLanguageOptions && !isAllMode)
        ? selectedChapters
        : chapters;
    final showLanguageBadges =
        isAllMode ||
        (!hasMultipleLanguageOptions && loadedPresentation.hasMultipleLanes);
    final previewGroups = ChapterGroupPresenter.groupByNumber(visibleChapters)
        .take(5)
        .toList();
    final visibleChapterCount = visibleChapters.length;
    final viewAllLanguageKey = isAllMode
        ? null
        : (selectedLanguageKey ??
              (availableLanguageKeys.length == 1
                  ? availableLanguageKeys.first
                  : null));
    final colorScheme = Theme.of(context).colorScheme;
    final selectedLaneLabel = viewAllLanguageKey == null
        ? null
        : widget.formatLanguageLabel(viewAllLanguageKey);

    return Container(
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(DesignTokens.radiusXl),
        border: Border.all(
          color: colorScheme.outlineVariant.withValues(alpha: 0.65),
        ),
        boxShadow: [
          BoxShadow(
            color: colorScheme.shadow.withValues(alpha: 0.05),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(15),
              ),
            ),
            child: Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: colorScheme.primaryContainer,
                    borderRadius: BorderRadius.circular(DesignTokens.radiusLg),
                  ),
                  child: Icon(
                    Icons.menu_book,
                    color: colorScheme.primary,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.isVolumeMode ? 'Volumes' : l10n.chaptersTitle,
                        style: TextStyleConst.headingSmall.copyWith(
                          color: colorScheme.onSurface,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        isAllMode
                            ? 'All languages • ${chapters.length} loaded'
                            : widget.isLoadingSelectedLanguage &&
                                  selectedChapters.isEmpty
                            ? '${selectedLaneLabel ?? selectedLanguageKey ?? ''} • ${l10n.loading}'
                            : selectedLane == null
                            ? (hasMultipleLanguageOptions
                                  ? '${selectedLaneLabel ?? selectedLanguageKey} • 0 loaded'
                                  : widget.isVolumeMode
                                  ? '${chapters.length} volumes'
                                  : l10n.chapterCount(chapters.length))
                            : '${selectedLaneLabel ?? selectedLane.label} • ${selectedLane.chapters.length} loaded',
                        style: TextStyleConst.bodySmall.copyWith(
                          color: colorScheme.onSurfaceVariant,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
                Text(
                  '$visibleChapterCount',
                  style: TextStyleConst.labelLarge.copyWith(
                    color: colorScheme.primary,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
          ),
          if (widget.canDownload)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
              child: _buildGalleryDownloadPanel(
                context: context,
                chapters: chapters,
                supportsEhentaiGalleryDownload: supportsEhentaiGalleryDownload,
              ),
            ),
          if (hasMultipleLanguageOptions)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 2),
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    if (chapters.isNotEmpty) ...[
                      _buildAllLanguagesChip(
                        colorScheme: colorScheme,
                        selected: isAllMode,
                        loadedCount: chapters.length,
                      ),
                      const SizedBox(width: 8),
                    ],
                    for (final languageKey in availableLanguageKeys) ...[
                      _buildLanguageChip(
                        colorScheme: colorScheme,
                        languageKey: languageKey,
                        selectedLanguageKey: isAllMode
                            ? null
                            : selectedLanguageKey,
                        loadedCount:
                            loadedByKey[languageKey]?.chapters.length ?? 0,
                      ),
                      const SizedBox(width: 8),
                    ],
                  ],
                ),
              ),
            ),
          if (!isAllMode &&
              widget.isLoadingSelectedLanguage &&
              visibleChapterCount == 0)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: colorScheme.surface,
                  borderRadius: BorderRadius.circular(DesignTokens.radiusLg),
                  border: Border.all(
                    color: colorScheme.outlineVariant.withValues(alpha: 0.6),
                  ),
                ),
                child: Row(
                  children: [
                    SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.2,
                        color: colorScheme.primary,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        '${l10n.loading} ${selectedLaneLabel ?? l10n.chaptersTitle.toLowerCase()}',
                        style: TextStyleConst.bodyMedium.copyWith(
                          color: colorScheme.onSurfaceVariant,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            )
          else if (previewGroups.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: colorScheme.surface,
                  borderRadius: BorderRadius.circular(DesignTokens.radiusLg),
                  border: Border.all(
                    color: colorScheme.outlineVariant.withValues(alpha: 0.6),
                  ),
                ),
                child: Text(
                  widget.isVolumeMode
                      ? 'No volumes found.'
                      : l10n.noChaptersFound,
                  style: TextStyleConst.bodyMedium.copyWith(
                    color: colorScheme.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
              child: Column(
                children: [
                  for (var index = 0; index < previewGroups.length; index++)
                    Builder(
                      builder: (context) {
                        final group = previewGroups[index];
                        final displayIndex = index + 1;
                        if (group.isMultiVariant) {
                          return ChapterGroupedCard(
                            group: group,
                            parentContent: widget.content,
                            chapterHistory: widget.chapterHistory,
                            isExpanded: _isGroupExpanded(group),
                            onToggleExpanded: () => _toggleGroup(group),
                            onChapterTap: widget.onChapterTap,
                            canDownload: widget.canDownload,
                            showLanguageBadges: showLanguageBadges,
                            fallbackDisplayIndex: displayIndex,
                          );
                        }

                        final chapter = group.variants.first;
                        final isRead = widget.chapterHistory.containsKey(
                          chapter.id,
                        );
                        final isCompleted =
                            isRead &&
                            widget.chapterHistory[chapter.id]!.isCompleted;
                        final progress = isRead
                            ? widget.chapterHistory[chapter.id]!.lastPage /
                                  widget.chapterHistory[chapter.id]!.totalPages
                            : 0.0;
                        final displayTitle = ChapterGroupPresenter.displayTitle(
                          chapter,
                          fallbackLabel: group.label,
                        );
                        final langCode =
                            ChapterGroupPresenter.shortLanguageBadge(
                              chapter.language,
                            );
                        final isRaw = ChapterGroupPresenter.isRawChapter(
                          chapter,
                        );
                        final uploader =
                            ChapterGroupPresenter.meaningfulScanGroup(chapter);
                        final chapterContent = Content(
                          id: chapter.id,
                          title: '${widget.content.title} - $displayTitle',
                          coverUrl: widget.content.coverUrl,
                          uploadDate: chapter.uploadDate ?? DateTime.now(),
                          language: widget.content.language,
                          pageCount: 0,
                          imageUrls: const [],
                          sourceId: widget.content.sourceId,
                          url: chapter.url,
                          relatedContent: const [],
                          tags: widget.content.tags,
                          artists: widget.content.artists,
                          groups: widget.content.groups,
                          characters: widget.content.characters,
                          parodies: widget.content.parodies,
                          favorites: 0,
                        );

                        final isExternal = chapter.isExternal;
                        final externalHost = isExternal
                            ? (Uri.tryParse(chapter.externalUrl!.trim())
                                      ?.host ??
                                  '')
                            : '';
                        final subtitleParts = [
                          if (isExternal && externalHost.isNotEmpty)
                            AppLocalizations.of(context)!
                                .externalChapterBadge(externalHost),
                          ?uploader,
                          if (isRead)
                            isCompleted
                                ? l10n.chapterCompleted
                                : l10n.continueFromPage(
                                    widget.chapterHistory[chapter.id]!.lastPage,
                                  ),
                        ];

                        return AnimatedContainer(
                          duration: const Duration(milliseconds: 160),
                          margin: const EdgeInsets.only(bottom: 10),
                          decoration: BoxDecoration(
                            color: colorScheme.surface,
                            borderRadius: BorderRadius.circular(
                              DesignTokens.radiusLg,
                            ),
                            border: Border.all(
                              color: isCompleted
                                  ? colorScheme.tertiary
                                  : isRead
                                  ? colorScheme.primary.withValues(alpha: 0.55)
                                  : colorScheme.outlineVariant.withValues(
                                      alpha: 0.6,
                                    ),
                              width: isRead ? 1.4 : 1,
                            ),
                          ),
                          child: Material(
                            color: Colors.transparent,
                            child: InkWell(
                              onTap: () => widget.onChapterTap(chapter),
                              borderRadius: BorderRadius.circular(
                                DesignTokens.radiusLg,
                              ),
                              child: Padding(
                                padding: const EdgeInsets.all(12),
                                child: Row(
                                  children: [
                                    Stack(
                                      children: [
                                        Container(
                                          width: 48,
                                          height: 48,
                                          padding: const EdgeInsets.all(4),
                                          decoration: BoxDecoration(
                                            color: isCompleted
                                                ? colorScheme.tertiaryContainer
                                                : colorScheme.primaryContainer,
                                            borderRadius: BorderRadius.circular(
                                              DesignTokens.radiusMd,
                                            ),
                                          ),
                                          child: Center(
                                            child: isCompleted
                                                ? Icon(
                                                    Icons.check,
                                                    color: colorScheme
                                                        .onTertiaryContainer,
                                                    size: 24,
                                                  )
                                                : isRead
                                                ? Stack(
                                                    alignment: Alignment.center,
                                                    children: [
                                                      FittedBox(
                                                        fit: BoxFit.scaleDown,
                                                        child: Text(
                                                          group.numberLabel ??
                                                              '$displayIndex',
                                                          style: TextStyleConst
                                                              .headingSmall
                                                              .copyWith(
                                                                color: colorScheme
                                                                    .onPrimaryContainer,
                                                                fontWeight:
                                                                    FontWeight
                                                                        .bold,
                                                                fontSize: 18,
                                                              ),
                                                        ),
                                                      ),
                                                      SizedBox(
                                                        width: 40,
                                                        height: 40,
                                                        child: CircularProgressIndicator(
                                                          value: progress,
                                                          strokeWidth: 3,
                                                          backgroundColor:
                                                              Colors.white
                                                                  .withValues(
                                                                    alpha: 0.3,
                                                                  ),
                                                          valueColor:
                                                              AlwaysStoppedAnimation<
                                                                Color
                                                              >(
                                                                Colors.white
                                                                    .withValues(
                                                                      alpha:
                                                                          0.9,
                                                                    ),
                                                              ),
                                                        ),
                                                      ),
                                                    ],
                                                  )
                                                : FittedBox(
                                                    fit: BoxFit.scaleDown,
                                                    child: Text(
                                                      group.numberLabel ??
                                                          '$displayIndex',
                                                      style: TextStyleConst
                                                          .headingSmall
                                                          .copyWith(
                                                            color: colorScheme
                                                                .onPrimaryContainer,
                                                            fontWeight:
                                                                FontWeight.bold,
                                                          ),
                                                    ),
                                                  ),
                                          ),
                                        ),
                                        if (isRead)
                                          Positioned(
                                            right: 0,
                                            top: 0,
                                            child: Container(
                                              width: 14,
                                              height: 14,
                                              decoration: BoxDecoration(
                                                color: isCompleted
                                                    ? colorScheme.tertiary
                                                    : colorScheme.primary,
                                                shape: BoxShape.circle,
                                                border: Border.all(
                                                  color: colorScheme.surface,
                                                  width: 2,
                                                ),
                                              ),
                                              child: Icon(
                                                isCompleted
                                                    ? Icons.done
                                                    : Icons.play_arrow,
                                                size: 8,
                                                color: isCompleted
                                                    ? colorScheme.onTertiary
                                                    : colorScheme.onPrimary,
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          if ((showLanguageBadges &&
                                                  langCode != null) ||
                                              isRaw) ...[
                                            Wrap(
                                              spacing: 6,
                                              runSpacing: 4,
                                              crossAxisAlignment:
                                                  WrapCrossAlignment.center,
                                              children: [
                                                if (showLanguageBadges &&
                                                    langCode != null)
                                                  ChapterLanguageBadge(
                                                    code: langCode,
                                                    compact: true,
                                                  ),
                                                if (isRaw)
                                                  const ChapterRawBadge(),
                                              ],
                                            ),
                                            const SizedBox(height: 3),
                                          ],
                                          Text(
                                            displayTitle,
                                            style: TextStyleConst.bodyLarge
                                                .copyWith(
                                                  fontWeight: isRead
                                                      ? FontWeight.w700
                                                      : FontWeight.w600,
                                                  color: isCompleted
                                                      ? colorScheme.tertiary
                                                      : isRead
                                                      ? colorScheme.primary
                                                      : colorScheme.onSurface,
                                                ),
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                          if (subtitleParts.isNotEmpty) ...[
                                            const SizedBox(height: 4),
                                            Text(
                                              subtitleParts.join(' • '),
                                              style: TextStyleConst.bodySmall
                                                  .copyWith(
                                                    color: isRead
                                                        ? colorScheme.primary
                                                        : colorScheme
                                                              .onSurfaceVariant,
                                                    fontWeight: FontWeight.w500,
                                                  ),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                    Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        if (widget.canDownload &&
                                            !isExternal) ...[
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
                                        ],
                                        const SizedBox(width: 6),
                                        ConstrainedBox(
                                          constraints: const BoxConstraints(
                                            maxWidth: 112,
                                          ),
                                          child: FilledButton.tonalIcon(
                                            onPressed: () =>
                                                widget.onChapterTap(chapter),
                                            icon: Icon(
                                              isExternal
                                                  ? Icons.open_in_new
                                                  : isCompleted
                                                  ? Icons.replay
                                                  : Icons.menu_book_outlined,
                                              size: 16,
                                            ),
                                            label: Text(
                                              isCompleted
                                                  ? l10n.readAgain
                                                  : isRead
                                                  ? l10n.continueReading
                                                  : l10n.readChapter,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                            style: FilledButton.styleFrom(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 10,
                                                    vertical: 8,
                                                  ),
                                              minimumSize: const Size(0, 40),
                                              tapTargetSize:
                                                  MaterialTapTargetSize
                                                      .shrinkWrap,
                                              shape: RoundedRectangleBorder(
                                                borderRadius:
                                                    BorderRadius.circular(
                                                      DesignTokens.radiusLg,
                                                    ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                ],
              ),
            ),
          if (visibleChapterCount > 5 ||
              widget.content.sourceId == 'mangadex' ||
              widget.content.sourceId == 'mangafire')
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              child: SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: () => widget.onViewAll(viewAllLanguageKey),
                  icon: const Icon(Icons.list),
                  label: Text(l10n.viewAllChapters),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(
                        DesignTokens.radiusLg,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildAllLanguagesChip({
    required ColorScheme colorScheme,
    required bool selected,
    required int loadedCount,
  }) {
    return ChoiceChip(
      selected: selected,
      showCheckmark: false,
      avatar: selected ? const Icon(Icons.check, size: 16) : null,
      label: Text('All  $loadedCount'),
      selectedColor: colorScheme.primaryContainer,
      backgroundColor: colorScheme.surfaceContainerHighest,
      labelStyle: TextStyleConst.labelMedium.copyWith(
        color: selected
            ? colorScheme.onPrimaryContainer
            : colorScheme.onSurfaceVariant,
        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
      ),
      side: BorderSide(
        color: selected
            ? colorScheme.primary.withValues(alpha: 0.5)
            : colorScheme.outlineVariant,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(DesignTokens.radiusMd),
      ),
      onSelected: (_) => _selectAllLanguages(),
    );
  }

  Widget _buildLanguageChip({
    required ColorScheme colorScheme,
    required String languageKey,
    required String? selectedLanguageKey,
    required int loadedCount,
  }) {
    final selected = languageKey == selectedLanguageKey;
    final label = widget.formatLanguageLabel(languageKey);
    return ChoiceChip(
      selected: selected,
      showCheckmark: false,
      avatar: selected ? const Icon(Icons.check, size: 16) : null,
      label: Text(loadedCount > 0 ? '$label  $loadedCount' : label),
      selectedColor: colorScheme.primaryContainer,
      backgroundColor: colorScheme.surfaceContainerHighest,
      labelStyle: TextStyleConst.labelMedium.copyWith(
        color: selected
            ? colorScheme.onPrimaryContainer
            : colorScheme.onSurfaceVariant,
        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
      ),
      side: BorderSide(
        color: selected
            ? colorScheme.primary.withValues(alpha: 0.5)
            : colorScheme.outlineVariant,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(DesignTokens.radiusMd),
      ),
      onSelected: (_) => _selectLanguage(languageKey),
    );
  }

  Widget _buildGalleryDownloadPanel({
    required BuildContext context,
    required List<Chapter> chapters,
    required bool supportsEhentaiGalleryDownload,
  }) {
    final l10n = AppLocalizations.of(context)!;
    final colorScheme = Theme.of(context).colorScheme;

    final panel = Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: supportsEhentaiGalleryDownload
              ? [
                  colorScheme.primaryContainer.withValues(alpha: 0.28),
                  colorScheme.tertiaryContainer.withValues(alpha: 0.2),
                ]
              : [
                  colorScheme.surfaceContainerHighest.withValues(alpha: 0.72),
                  colorScheme.surfaceContainer.withValues(alpha: 0.96),
                ],
        ),
        borderRadius: BorderRadius.circular(DesignTokens.radiusLg),
        border: Border.all(
          color: supportsEhentaiGalleryDownload
              ? colorScheme.primary.withValues(alpha: 0.22)
              : colorScheme.outlineVariant.withValues(alpha: 0.8),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: supportsEhentaiGalleryDownload
                      ? colorScheme.primary.withValues(alpha: 0.14)
                      : colorScheme.surface.withValues(alpha: 0.85),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(
                  supportsEhentaiGalleryDownload
                      ? Icons.download_for_offline_rounded
                      : Icons.lock_outline_rounded,
                  color: supportsEhentaiGalleryDownload
                      ? colorScheme.primary
                      : colorScheme.onSurfaceVariant,
                  size: 20,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      supportsEhentaiGalleryDownload
                          ? l10n.download
                          : l10n.specialSeriesDownload,
                      style: TextStyleConst.labelLarge.copyWith(
                        color: colorScheme.onSurface,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      supportsEhentaiGalleryDownload
                          ? '${l10n.downloadAll} • ${l10n.downloadRange}'
                          : l10n.ehentaiOnly,
                      style: TextStyleConst.bodySmall.copyWith(
                        color: colorScheme.onSurfaceVariant,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: colorScheme.surface.withValues(alpha: 0.72),
                  borderRadius: BorderRadius.circular(DesignTokens.radiusFull),
                  border: Border.all(
                    color: colorScheme.outlineVariant.withValues(alpha: 0.6),
                  ),
                ),
                child: Text(
                  '${chapters.length} part',
                  style: TextStyleConst.labelSmall.copyWith(
                    color: colorScheme.onSurface,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (supportsEhentaiGalleryDownload)
            DownloadButtonWidget(
              content: widget.content,
              size: DownloadButtonSize.large,
              showText: true,
              showProgress: true,
            )
          else
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: () => _showUnsupportedGalleryDownloadAlert(context),
                icon: const Icon(Icons.info_outline_rounded),
                label: Text(l10n.showAvailability),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 12,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(DesignTokens.radiusLg),
                  ),
                ),
              ),
            ),
        ],
      ),
    );

    if (supportsEhentaiGalleryDownload) {
      return panel;
    }

    return InkWell(
      onTap: () => _showUnsupportedGalleryDownloadAlert(context),
      borderRadius: BorderRadius.circular(DesignTokens.radiusLg),
      child: panel,
    );
  }

  void _showUnsupportedGalleryDownloadAlert(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.ehentaiOnlyTitle),
        content: Text(l10n.ehentaiOnlyDesc),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(l10n.ok),
          ),
        ],
      ),
    );
  }
}

class DetailRelatedSection extends StatelessWidget {
  const DetailRelatedSection({
    super.key,
    required this.title,
    required this.items,
    required this.onTap,
    required this.shouldBlurCover,
    required this.resolveHeaders,
    this.cardAspectRatio,
  });

  final String title;
  final List<Content> items;
  final ValueChanged<Content> onTap;
  final bool Function(Content content) shouldBlurCover;
  final Map<String, String>? Function(Content content) resolveHeaders;

  /// Optional card cover aspect ratio (width / height). When `null`, preserves
  /// the default portrait 160x200 layout used by comic detail.
  final double? cardAspectRatio;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) {
      return const SizedBox.shrink();
    }

    final colorScheme = Theme.of(context).colorScheme;
    final hasAnyCover = items.any((item) => item.coverUrl.trim().isNotEmpty);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: TextStyleConst.headingSmall.copyWith(
            color: colorScheme.onSurface,
          ),
        ),
        const SizedBox(height: 12),
        if (!hasAnyCover)
          Column(
            children: [
              for (var index = 0; index < items.length; index++) ...[
                _buildCoverlessRelatedItem(context, items[index], colorScheme),
                if (index < items.length - 1) const SizedBox(height: 10),
              ],
            ],
          )
        else
          Builder(
            builder: (context) {
              final ratio = cardAspectRatio;
              final cardWidth = ratio == null
                  ? 160.0
                  : (ratio > 1.2 ? 220.0 : 148.0);
              final imageHeight = ratio == null ? 200.0 : (cardWidth / ratio);
              final listHeight = imageHeight + 80.0;
              return SizedBox(
                height: listHeight,
                child: ListView.builder(
                  scrollDirection: Axis.horizontal,
                  itemCount: items.length,
                  itemBuilder: (context, index) {
                    final relatedContent = items[index];
                    return Container(
                      width: cardWidth,
                      margin: const EdgeInsets.only(right: 12),
                      child: GestureDetector(
                        onTap: () => onTap(relatedContent),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Container(
                              height: imageHeight,
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(
                                  DesignTokens.radiusMd,
                                ),
                                color: colorScheme.surfaceContainer,
                              ),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(
                                  DesignTokens.radiusMd,
                                ),
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    ProgressiveImageWidget(
                                      networkUrl: relatedContent.coverUrl,
                                      contentId: relatedContent.id,
                                      isThumbnail: true,
                                      width: double.infinity,
                                      height: imageHeight,
                                      fit: BoxFit.cover,
                                      memCacheWidth: 320,
                                      memCacheHeight: 400,
                                      httpHeaders: resolveHeaders(
                                        relatedContent,
                                      ),
                                      placeholder: const KuroThumbPlaceholder(),
                                      errorWidget: Container(
                                        color: colorScheme.surfaceContainer,
                                        child: Center(
                                          child: Icon(
                                            Icons.broken_image,
                                            size: 32,
                                            color: colorScheme.onSurfaceVariant,
                                          ),
                                        ),
                                      ),
                                    ),
                                    if (shouldBlurCover(relatedContent))
                                      const DetailBlacklistedCoverOverlay(
                                        compact: true,
                                      ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              relatedContent.title,
                              style: TextStyleConst.bodyMedium.copyWith(
                                color: colorScheme.onSurface,
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 4),
                            if (relatedContent.artists.isNotEmpty)
                              Text(
                                relatedContent.artists.first,
                                style: TextStyleConst.overline.copyWith(
                                  color: colorScheme.onSurfaceVariant,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              );
            },
          ),
      ],
    );
  }

  Widget _buildCoverlessRelatedItem(
    BuildContext context,
    Content relatedContent,
    ColorScheme colorScheme,
  ) {
    return Material(
      color: colorScheme.surfaceContainer,
      borderRadius: BorderRadius.circular(DesignTokens.radiusLg),
      child: InkWell(
        onTap: () => onTap(relatedContent),
        borderRadius: BorderRadius.circular(DesignTokens.radiusLg),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: colorScheme.primaryContainer,
                  borderRadius: BorderRadius.circular(DesignTokens.radiusLg),
                ),
                child: Icon(
                  Icons.menu_book_rounded,
                  color: colorScheme.primary,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      relatedContent.title,
                      style: TextStyleConst.bodyMedium.copyWith(
                        color: colorScheme.onSurface,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (relatedContent.artists.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        relatedContent.artists.first,
                        style: TextStyleConst.bodySmall.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(
                Icons.chevron_right_rounded,
                color: colorScheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
