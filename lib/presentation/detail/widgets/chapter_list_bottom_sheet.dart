import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/core/constants/text_style_const.dart';
import 'package:nhasixapp/presentation/detail/state/detail_cubit.dart';
import 'package:nhasixapp/presentation/detail/widgets/chapter_group_widgets.dart';
import 'package:nhasixapp/presentation/utils/chapter_group_presenter.dart';
import 'package:nhasixapp/presentation/utils/chapter_language_presenter.dart';
import 'package:nhasixapp/presentation/widgets/download_button_widget.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:nhasixapp/core/constants/design_tokens.dart';
import 'package:nhasixapp/domain/entities/history.dart';

class ChapterListBottomSheet extends StatefulWidget {
  const ChapterListBottomSheet({
    super.key,
    required this.content,
    required this.detailCubit,
    this.initialLanguageKey,
    this.initialScanGroup,
    this.allChapters,
  });

  final Content content;
  final DetailCubit detailCubit;
  final String? initialLanguageKey;
  final String? initialScanGroup;
  final List<Chapter>? allChapters;

  @override
  State<ChapterListBottomSheet> createState() => _ChapterListBottomSheetState();
}

class _ChapterListBottomSheetState extends State<ChapterListBottomSheet> {
  late final List<Chapter> _chapters;
  String? _selectedLanguageKey;
  bool _showAllLanguages = false;
  bool _isLoadingMore = false;
  final Map<String, String> _loadMoreErrorsByLanguage = {};
  final Set<String> _fullyLoadedLanguages = {};
  final Map<String, int> _nextPageByLanguage = {};
  final Map<String, bool> _groupExpandedOverrides = {};

  @override
  void initState() {
    super.initState();
    _selectedLanguageKey = widget.initialLanguageKey;
    _showAllLanguages = widget.initialLanguageKey == null;
    if (widget.allChapters != null) {
      _chapters = widget.initialScanGroup == 'Volume'
          ? [...widget.allChapters!]
          : [...widget.allChapters!.where((c) => c.scanGroup != 'Volume')];
    } else if (widget.initialScanGroup == 'Volume') {
      _chapters = [...?widget.content.chapters];
    } else {
      _chapters = [...?widget.content.chapters]
          .where((c) => c.scanGroup != 'Volume')
          .toList();
    }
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
    final l10n = AppLocalizations.of(context)!;
    final chapters = _chapters;
    final chapterLanguages = ChapterLanguagePresenter.build(
      chapters,
      selectedKey: _selectedLanguageKey,
      labelForKey: _languageLabel,
    );
    _selectedLanguageKey = chapterLanguages.selectedKey;
    final isAllMode = chapterLanguages.hasMultipleLanes && _showAllLanguages;
    final loadMoreLanguageKey = isAllMode
        ? null
        : (chapterLanguages.selectedKey ??
              (chapterLanguages.lanes.length == 1
                  ? chapterLanguages.lanes.first.key
                  : null));
    final canLoadMore = _canLoadMore(loadMoreLanguageKey);
    final visibleChapters = (chapterLanguages.hasMultipleLanes && !isAllMode)
        ? chapterLanguages.selectedChapters
        : chapters;
    final showLanguageBadges =
        isAllMode ||
        (!chapterLanguages.hasMultipleLanes &&
            chapterLanguages.lanes.length > 1);
    final groups = ChapterGroupPresenter.groupByNumber(visibleChapters);
    ChapterLanguageLane? selectedLane;
    for (final lane in chapterLanguages.lanes) {
      if (lane.key == loadMoreLanguageKey) {
        selectedLane = lane;
        break;
      }
    }
    final loadedCount = isAllMode
        ? chapters.length
        : (selectedLane?.chapters.length ?? chapters.length);

    return DraggableScrollableSheet(
      initialChildSize: 0.7,
      minChildSize: 0.5,
      maxChildSize: 0.95,
      expand: false,
      builder: (context, scrollController) {
        return BlocBuilder<DetailCubit, DetailState>(
          bloc: widget.detailCubit,
          builder: (context, state) {
            Map<String, History>? chapterHistory;
            if (state is DetailLoaded) {
              chapterHistory = state.chapterHistory;
            } else if (state is DetailReaderReady) {
              chapterHistory = state.chapterHistory;
            }

            return Container(
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surface,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(24),
                ),
              ),
              child: Column(
                children: [
                  // Handle bar
                  Center(
                    child: Container(
                      margin: const EdgeInsets.symmetric(vertical: 12),
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.outlineVariant,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),

                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                widget.initialScanGroup == 'Volume'
                                    ? 'Volumes'
                                    : l10n.chaptersTitle,
                                style: TextStyleConst.headingMedium.copyWith(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSurface,
                                  fontWeight: FontWeight.bold,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              if (isAllMode) ...[
                                const SizedBox(height: 2),
                                Text(
                                  'All languages • $loadedCount loaded',
                                  style: TextStyleConst.bodySmall.copyWith(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant,
                                    fontWeight: FontWeight.w500,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ] else if (selectedLane != null) ...[
                                const SizedBox(height: 2),
                                Text(
                                  '${selectedLane.label} • $loadedCount loaded',
                                  style: TextStyleConst.bodySmall.copyWith(
                                    color: Theme.of(context)
                                        .colorScheme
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
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: Theme.of(context)
                                .colorScheme
                                .primaryContainer
                                .withValues(alpha: 0.5),
                            borderRadius: BorderRadius.circular(
                              DesignTokens.radius2xl,
                            ),
                          ),
                          child: Text(
                            widget.initialScanGroup == 'Volume'
                                ? '$loadedCount volumes'
                                : l10n.chapterCount(loadedCount),
                            style: TextStyleConst.labelMedium.copyWith(
                              color: Theme.of(context)
                                  .colorScheme
                                  .onPrimaryContainer,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),

                  Divider(
                    height: 1,
                    color: Theme.of(context).colorScheme.outlineVariant
                        .withValues(alpha: 0.6),
                  ),

                  if (chapterLanguages.hasMultipleLanes)
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
                      color: Theme.of(context).colorScheme.surfaceContainer
                          .withValues(alpha: 0.7),
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            _buildAllLanguagesChip(
                              context,
                              totalCount: chapters.length,
                              selected: isAllMode,
                            ),
                            const SizedBox(width: 8),
                            for (final lane in chapterLanguages.lanes) ...[
                              _buildLanguageChip(
                                context,
                                lane: lane,
                                selected:
                                    !isAllMode &&
                                    lane.key == chapterLanguages.selectedKey,
                              ),
                              const SizedBox(width: 8),
                            ],
                          ],
                        ),
                      ),
                    ),

                  // List
                  Expanded(
                    child: ListView.builder(
                      controller: scrollController,
                      padding: const EdgeInsets.all(16),
                      itemCount: groups.length,
                      itemBuilder: (context, index) {
                        final group = groups[index];
                        final displayIndex = index + 1;
                        if (group.isMultiVariant) {
                          return ChapterGroupedCard(
                            group: group,
                            parentContent: widget.content,
                            chapterHistory: chapterHistory ?? const {},
                            isExpanded: _isGroupExpanded(group),
                            onToggleExpanded: () => _toggleGroup(group),
                            onChapterTap: (chapter) {
                              context.pop();
                              widget.detailCubit.openChapter(chapter);
                            },
                            canDownload: widget.detailCubit.isFeatureEnabled(
                              widget.content.sourceId,
                              (f) => f.download,
                            ),
                            showLanguageBadges: showLanguageBadges,
                            fallbackDisplayIndex: displayIndex,
                            showProgressText: false,
                            margin: const EdgeInsets.only(bottom: 12),
                          );
                        }

                        final chapter = group.variants.first;

                        // Check history and calculate progress
                        bool isRead = false;
                        bool isCompleted = false;
                        double progress = 0.0;
                        if (chapterHistory != null) {
                          final history = chapterHistory[chapter.id];
                          isRead = history != null;
                          isCompleted = history?.isCompleted ?? false;
                          if (history != null && history.totalPages > 0) {
                            progress = history.lastPage / history.totalPages;
                          }
                        }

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

                        // Create Content object for download widget (reusing from DetailScreen logic)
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
                        ];
                        final hasScanGroup = uploader != null;
                        final badgeText = group.numberLabel ?? '$displayIndex';
                        return AnimatedContainer(
                          duration: const Duration(milliseconds: 160),
                          margin: const EdgeInsets.only(bottom: 12),
                          decoration: BoxDecoration(
                            color: isRead
                                ? Theme.of(context)
                                      .colorScheme
                                      .surfaceContainerHighest
                                      .withValues(alpha: 0.5)
                                : Theme.of(context)
                                      .colorScheme
                                      .surfaceContainerLow,
                            borderRadius: BorderRadius.circular(
                              DesignTokens.radiusLg,
                            ),
                            border: Border.all(
                              color: isCompleted
                                  ? Theme.of(context).colorScheme.tertiary
                                  : isRead
                                  ? Theme.of(context).colorScheme.primary
                                  : Theme.of(context).colorScheme.outlineVariant
                                        .withValues(alpha: 0.5),
                              width: isRead ? 1.4 : 1,
                            ),
                          ),
                          child: Material(
                            color: Colors.transparent,
                            child: InkWell(
                              onTap: () {
                                context.pop();
                                widget.detailCubit.openChapter(chapter);
                              },
                              borderRadius: BorderRadius.circular(
                                DesignTokens.radiusXl,
                              ),
                              child: Padding(
                                padding: const EdgeInsets.all(12),
                                child: Row(
                                  children: [
                                    // Number Badge with progress indicator
                                    Stack(
                                      children: [
                                        Container(
                                          width: 46,
                                          height: 46,
                                          padding: const EdgeInsets.all(4),
                                          decoration: BoxDecoration(
                                            color: isCompleted
                                                ? Theme.of(context)
                                                      .colorScheme
                                                      .tertiaryContainer
                                                : Theme.of(context)
                                                      .colorScheme
                                                      .primaryContainer,
                                            borderRadius: BorderRadius.circular(
                                              DesignTokens.radiusMd,
                                            ),
                                          ),
                                          child: Center(
                                            child: isCompleted
                                                ? Icon(
                                                    Icons.check,
                                                    color: Theme.of(context)
                                                        .colorScheme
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
                                                          badgeText,
                                                          style: TextStyleConst
                                                              .titleMedium
                                                              .copyWith(
                                                                color: Theme.of(context)
                                                                    .colorScheme
                                                                    .onPrimaryContainer,
                                                                fontWeight:
                                                                    FontWeight
                                                                        .bold,
                                                              ),
                                                        ),
                                                      ),
                                                      // Progress ring for in-progress chapters
                                                      SizedBox(
                                                        width: 36,
                                                        height: 36,
                                                        child: CircularProgressIndicator(
                                                          value: progress,
                                                          strokeWidth: 2.5,
                                                          backgroundColor:
                                                              Theme.of(context)
                                                                  .colorScheme
                                                                  .onPrimaryContainer
                                                                  .withValues(
                                                                    alpha: 0.2,
                                                                  ),
                                                          valueColor:
                                                              AlwaysStoppedAnimation<
                                                                Color
                                                              >(
                                                                Theme.of(
                                                                      context,
                                                                    )
                                                                    .colorScheme
                                                                    .primary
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
                                                      badgeText,
                                                      style: TextStyleConst
                                                          .titleMedium
                                                          .copyWith(
                                                            color: Theme.of(context)
                                                                .colorScheme
                                                                .onPrimaryContainer,
                                                            fontWeight:
                                                                FontWeight.bold,
                                                          ),
                                                    ),
                                                  ),
                                          ),
                                        ),
                                        // Status dot indicator
                                        if (isRead)
                                          Positioned(
                                            right: -2,
                                            top: -2,
                                            child: Container(
                                              width: 12,
                                              height: 12,
                                              decoration: BoxDecoration(
                                                color: isCompleted
                                                    ? Theme.of(context)
                                                          .colorScheme
                                                          .tertiary
                                                    : Theme.of(context)
                                                          .colorScheme
                                                          .primary,
                                                shape: BoxShape.circle,
                                                border: Border.all(
                                                  color: Theme.of(context)
                                                      .colorScheme
                                                      .surface,
                                                  width: 2,
                                                ),
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                    const SizedBox(width: 16),

                                    // Info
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
                                                  fontWeight: FontWeight.w600,
                                                  color: isCompleted
                                                      ? Theme.of(context)
                                                            .colorScheme
                                                            .onSurfaceVariant
                                                      : Theme.of(context)
                                                            .colorScheme
                                                            .onSurface,
                                                ),
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                          if (subtitleParts.isNotEmpty) ...[
                                            const SizedBox(
                                              height: DesignTokens.spaceXs,
                                            ),
                                            Row(
                                              children: [
                                                Icon(
                                                  hasScanGroup
                                                      ? Icons.groups_2_outlined
                                                      : Icons.schedule,
                                                  size: 13,
                                                  color: Theme.of(context)
                                                      .colorScheme
                                                      .onSurfaceVariant,
                                                ),
                                                const SizedBox(width: 4),
                                                Expanded(
                                                  child: Text(
                                                    subtitleParts.join(' • '),
                                                    style: TextStyleConst
                                                        .bodySmall
                                                        .copyWith(
                                                          color: Theme.of(context)
                                                              .colorScheme
                                                              .onSurfaceVariant,
                                                        ),
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),

                                    // Actions
                                    Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        if (!isExternal &&
                                            widget.detailCubit.isFeatureEnabled(
                                              widget.content.sourceId,
                                              (f) => f.download,
                                            ))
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
                                        const SizedBox(width: 8),
                                        Icon(
                                          isExternal
                                              ? Icons.open_in_new
                                              : Icons.arrow_forward_ios,
                                          size: 16,
                                          color: Theme.of(context)
                                              .colorScheme
                                              .onSurfaceVariant,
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
                  ),
                  if (_chapters.isNotEmpty &&
                      _chapters.every((c) => c.isExternal))
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                      child: Text(
                        AppLocalizations.of(context)!.externalChapterHint,
                        style: TextStyleConst.bodySmall.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  if (canLoadMore)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                      child: SizedBox(
                        width: double.infinity,
                        child: FilledButton.tonalIcon(
                          onPressed: _isLoadingMore
                              ? null
                              : () => _loadMoreChapters(loadMoreLanguageKey!),
                          icon: _isLoadingMore
                              ? const SizedBox(
                                  width: 16,
                                  height: DesignTokens.spaceLg,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.expand_more),
                          label: Text(
                            _isLoadingMore
                                ? l10n.loading
                                : _loadMoreErrorsByLanguage[loadMoreLanguageKey!] ??
                                      l10n.loadMoreChapters(
                                        selectedLane?.label ??
                                            l10n.chaptersTitle,
                                      ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  bool _canLoadMore(String? key) {
    if (key == null || _fullyLoadedLanguages.contains(key)) return false;
    // Only MangaFire paginates volumes (30/page); other sources return all at once.
    if (widget.initialScanGroup == 'Volume' &&
        widget.content.sourceId != 'mangafire') {
      return false;
    }
    return widget.content.sourceId == 'mangadex' ||
        widget.content.sourceId == 'mangafire';
  }

  Widget _buildAllLanguagesChip(
    BuildContext context, {
    required int totalCount,
    required bool selected,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    return ChoiceChip(
      selected: selected,
      showCheckmark: false,
      avatar: selected ? const Icon(Icons.check, size: 16) : null,
      label: Text('All  $totalCount'),
      labelStyle: TextStyleConst.labelMedium.copyWith(
        color: selected
            ? colorScheme.onPrimaryContainer
            : colorScheme.onSurface,
        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
      ),
      selectedColor: colorScheme.primaryContainer,
      backgroundColor: colorScheme.surfaceContainerHighest.withValues(
        alpha: 0.6,
      ),
      side: BorderSide(
        color: selected
            ? colorScheme.primary.withValues(alpha: 0.55)
            : colorScheme.outlineVariant,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(DesignTokens.radiusMd),
      ),
      onSelected: (_) {
        setState(() {
          _showAllLanguages = true;
        });
      },
    );
  }

  Widget _buildLanguageChip(
    BuildContext context, {
    required ChapterLanguageLane lane,
    required bool selected,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    return ChoiceChip(
      selected: selected,
      showCheckmark: false,
      avatar: selected ? const Icon(Icons.check, size: 16) : null,
      label: Text('${lane.label}  ${lane.chapters.length}'),
      labelStyle: TextStyleConst.labelMedium.copyWith(
        color: selected
            ? colorScheme.onPrimaryContainer
            : colorScheme.onSurface,
        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
      ),
      selectedColor: colorScheme.primaryContainer,
      backgroundColor: colorScheme.surfaceContainerHighest.withValues(
        alpha: 0.6,
      ),
      side: BorderSide(
        color: selected
            ? colorScheme.primary.withValues(alpha: 0.55)
            : colorScheme.outlineVariant,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(DesignTokens.radiusMd),
      ),
      onSelected: (_) {
        setState(() {
          _showAllLanguages = false;
          _selectedLanguageKey = lane.key;
        });
      },
    );
  }

  Future<void> _loadMoreChapters(String languageKey) async {
    if (_isLoadingMore) return;
    setState(() {
      _isLoadingMore = true;
      _loadMoreErrorsByLanguage.remove(languageKey);
    });

    try {
      final result = await widget.detailCubit.loadMoreChaptersForBottomSheet(
        contentId: widget.content.id,
        sourceId: widget.content.sourceId,
        languageKey: languageKey,
        currentChapters: _chapters,
        scanGroup: widget.initialScanGroup,
        page: _nextPageByLanguage[languageKey],
      );

      if (!mounted) return;
      setState(() {
        _chapters.addAll(result.newChapters);
        _nextPageByLanguage[languageKey] = result.nextPage;
        if (result.isFullyLoaded) {
          _fullyLoadedLanguages.add(languageKey);
        }
      });
      widget.detailCubit.setAllChapters(
        _chapters,
        sourceId: widget.content.sourceId,
        language: languageKey,
        scanGroup: widget.initialScanGroup,
      );
    } catch (_) {
      if (mounted) {
        setState(() {
          _loadMoreErrorsByLanguage[languageKey] = 'Retry load more';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _isLoadingMore = false);
      }
    }
  }

  String _languageLabel(String code) {
    return widget.detailCubit.resolveLanguageLabel(
      code,
      defaultLabel: AppLocalizations.of(context)!.languageLabel,
    );
  }
}
