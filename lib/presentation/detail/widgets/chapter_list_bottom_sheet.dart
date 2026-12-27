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
    this.initialScanGroup,
    this.allChapters,
    this.availableLanguageKeys,
  });

  final Content content;
  final DetailCubit detailCubit;
  final String? initialScanGroup;
  final List<Chapter>? allChapters;
  final List<String>? availableLanguageKeys;

  @override
  State<ChapterListBottomSheet> createState() => _ChapterListBottomSheetState();
}

class _ChapterListBottomSheetState extends State<ChapterListBottomSheet> {
  static const int _loadMoreConcurrency = 2;

  late final List<Chapter> _chapters;
  bool _isLoadingMore = false;
  final Map<String, String> _loadMoreErrorsByLanguage = {};
  final Set<String> _fullyLoadedLanguages = {};
  final Map<String, int> _nextPageByLanguage = {};
  final Map<String, bool> _groupExpandedOverrides = {};

  @override
  void initState() {
    super.initState();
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
      labelForKey: _languageLabel,
    );
    final hasMultipleLanes = chapterLanguages.hasMultipleLanes;
    final showLanguageBadges = hasMultipleLanes;
    final groups = ChapterGroupPresenter.groupByNumber(chapters);
    final loadedCount = chapters.length;
    final loadedLaneByKey = {
      for (final lane in chapterLanguages.lanes) lane.key: lane,
    };
    final advertisedKeys = _advertisedLanguageKeys();
    final paginationLanes = <ChapterLanguageLane>[
      ...chapterLanguages.lanes,
      for (final key in advertisedKeys)
        if (!loadedLaneByKey.containsKey(key))
          ChapterLanguageLane(
            key: key,
            label: _languageLabel(key),
            chapters: const [],
          ),
    ];
    final eligibleLoadMoreLanes = [
      for (final lane in paginationLanes)
        if (_canLoadMore(lane.key)) lane,
    ];
    final singleLane = chapterLanguages.lanes.length == 1
        ? chapterLanguages.lanes.first
        : null;
    final unloadedAdvertisedCount = advertisedKeys
        .where(
          (key) =>
              !loadedLaneByKey.containsKey(key) &&
              !_fullyLoadedLanguages.contains(key) &&
              !widget.detailCubit.isChapterLaneFullyLoaded(
                sourceId: widget.content.sourceId,
                languageKey: key,
                scanGroup: widget.initialScanGroup,
              ),
        )
        .length;
    final totalKnownLanguages =
        chapterLanguages.lanes.length + unloadedAdvertisedCount;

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
                              if (hasMultipleLanes &&
                                  unloadedAdvertisedCount > 0) ...[
                                const SizedBox(height: 2),
                                Text(
                                  l10n.partialLanguagesLoaded(
                                    chapterLanguages.lanes.length,
                                    totalKnownLanguages,
                                    loadedCount,
                                  ),
                                  style: TextStyleConst.bodySmall.copyWith(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant,
                                    fontWeight: FontWeight.w500,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ] else if (hasMultipleLanes) ...[
                                const SizedBox(height: 2),
                                Text(
                                  l10n.allLanguagesLoaded(loadedCount),
                                  style: TextStyleConst.bodySmall.copyWith(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant,
                                    fontWeight: FontWeight.w500,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ] else if (singleLane != null &&
                                  unloadedAdvertisedCount > 0) ...[
                                const SizedBox(height: 2),
                                Text(
                                  l10n.singleLanguageLoadedMoreAvailable(
                                    singleLane.label,
                                    unloadedAdvertisedCount,
                                  ),
                                  style: TextStyleConst.bodySmall.copyWith(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant,
                                    fontWeight: FontWeight.w500,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ] else if (singleLane != null) ...[
                                const SizedBox(height: 2),
                                Text(
                                  l10n.singleLanguageLoaded(
                                    singleLane.label,
                                    loadedCount,
                                  ),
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
                            formatLanguageLabel: _languageLabel,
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
                          if (showLanguageBadges && langCode != null) langCode,
                          if (isExternal && externalHost.isNotEmpty)
                            AppLocalizations.of(context)!
                                .externalChapterBadge(externalHost),
                          ?uploader,
                        ];
                        final hasScanGroup = uploader != null;
                        final hasInlineLang =
                            showLanguageBadges && langCode != null;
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
                                          if (isRaw) ...[
                                            const ChapterRawBadge(),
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
                                                      : hasInlineLang
                                                      ? Icons.language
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
                  if (eligibleLoadMoreLanes.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _buildUnifiedLoadMoreButton(
                            context,
                            lanes: eligibleLoadMoreLanes,
                            l10n: l10n,
                          ),
                          if (_loadMoreErrorsByLanguage.isNotEmpty) ...[
                            const SizedBox(height: 6),
                            Text(
                              l10n.loadMoreFailedLanguages(
                                _loadMoreErrorsByLanguage.values.join(', '),
                              ),
                              style: TextStyleConst.bodySmall.copyWith(
                                color: Theme.of(context).colorScheme.error,
                              ),
                              textAlign: TextAlign.center,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ],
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

  Widget _buildUnifiedLoadMoreButton(
    BuildContext context, {
    required List<ChapterLanguageLane> lanes,
    required AppLocalizations l10n,
  }) {
    final failedCount = _loadMoreErrorsByLanguage.length;
    final label = _isLoadingMore
        ? l10n.loading
        : failedCount > 0
        ? (failedCount == 1
              ? l10n.retryLanguage(_loadMoreErrorsByLanguage.values.first)
              : l10n.retryLanguagesCount(failedCount))
        : (lanes.length == 1
              ? l10n.loadMoreChapters(lanes.first.label)
              : l10n.loadMoreLanguagesCount(lanes.length));

    final targetLanes = failedCount > 0
        ? [
            for (final lane in lanes)
              if (_loadMoreErrorsByLanguage.containsKey(lane.key)) lane,
          ]
        : lanes;

    return FilledButton.tonalIcon(
      onPressed: _isLoadingMore
          ? null
          : () => _loadMoreAllEligibleLanes(
              targetLanes.isNotEmpty ? targetLanes : lanes,
            ),
      icon: _isLoadingMore
          ? const SizedBox(
              width: 16,
              height: DesignTokens.spaceLg,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Icon(failedCount > 0 ? Icons.refresh : Icons.expand_more),
      label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
    );
  }

  List<String> _advertisedLanguageKeys() {
    final explicit = widget.availableLanguageKeys;
    final rawKeys = (explicit != null && explicit.isNotEmpty)
        ? explicit
        : widget.content.tags
              .where(
                (t) =>
                    t.type == '__mangafire_chapter_language' ||
                    t.type == 'available_language',
              )
              .map((t) => t.name);
    final normalized =
        rawKeys
            .map(ChapterLanguagePresenter.normalize)
            .where((key) => key.isNotEmpty && key != unknownChapterLanguageKey)
            .toSet()
            .toList()
          ..sort();
    return normalized;
  }

  bool _canLoadMore(String? key) {
    if (key == null || _fullyLoadedLanguages.contains(key)) return false;
    if (widget.detailCubit.isChapterLaneFullyLoaded(
      sourceId: widget.content.sourceId,
      languageKey: key,
      scanGroup: widget.initialScanGroup,
    )) {
      return false;
    }
    // Only MangaFire paginates volumes (30/page); other sources return all at once.
    if (widget.initialScanGroup == 'Volume' &&
        widget.content.sourceId != 'mangafire') {
      return false;
    }
    return widget.content.sourceId == 'mangadex' ||
        widget.content.sourceId == 'mangafire';
  }

  Future<void> _loadMoreAllEligibleLanes(
    List<ChapterLanguageLane> lanes,
  ) async {
    if (_isLoadingMore || lanes.isEmpty) return;
    setState(() {
      _isLoadingMore = true;
      for (final lane in lanes) {
        _loadMoreErrorsByLanguage.remove(lane.key);
      }
    });

    final snapshot = List<Chapter>.unmodifiable(_chapters);
    final seenIds = _chapters.map((c) => c.id).toSet();
    final newlyLoaded = <Chapter>[];
    final completedKeys = <String>[];
    var nextIndex = 0;

    Future<void> worker() async {
      while (mounted && nextIndex < lanes.length) {
        final lane = lanes[nextIndex++];
        try {
          final result = await widget.detailCubit
              .loadMoreChaptersForBottomSheet(
                contentId: widget.content.id,
                sourceId: widget.content.sourceId,
                languageKey: lane.key,
                currentChapters: snapshot,
                scanGroup: widget.initialScanGroup,
                page: _nextPageByLanguage[lane.key],
              );
          if (!mounted) return;
          _nextPageByLanguage[lane.key] = result.nextPage;
          if (result.isFullyLoaded) {
            completedKeys.add(lane.key);
          }
          for (final chapter in result.newChapters) {
            if (seenIds.add(chapter.id)) {
              newlyLoaded.add(chapter);
            }
          }
        } catch (_) {
          if (mounted) {
            _loadMoreErrorsByLanguage[lane.key] = _languageLabel(lane.key);
          }
        }
      }
    }

    try {
      final workerCount = lanes.length < _loadMoreConcurrency
          ? lanes.length
          : _loadMoreConcurrency;
      await Future.wait([for (var i = 0; i < workerCount; i++) worker()]);
      if (!mounted) return;
      if (newlyLoaded.isNotEmpty) {
        setState(() {
          _chapters.addAll(newlyLoaded);
        });
        widget.detailCubit.setAllChapters(
          _chapters,
          sourceId: widget.content.sourceId,
          scanGroup: widget.initialScanGroup,
        );
      }
      // Mark lanes complete only after rows are committed on a mounted sheet.
      for (final key in completedKeys) {
        _fullyLoadedLanguages.add(key);
        widget.detailCubit.markChapterLaneFullyLoaded(
          sourceId: widget.content.sourceId,
          languageKey: key,
          scanGroup: widget.initialScanGroup,
        );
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
