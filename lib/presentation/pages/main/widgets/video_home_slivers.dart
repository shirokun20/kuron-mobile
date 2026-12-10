import 'dart:ui';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:kuron_core/kuron_core.dart' hide SortOption;
import 'package:material_ui/material_ui.dart';
import 'package:nhasixapp/core/config/config_models.dart';
import 'package:nhasixapp/core/constants/design_tokens.dart';
import 'package:nhasixapp/core/constants/text_style_const.dart';
import 'package:nhasixapp/core/utils/app_animations.dart';
import 'package:nhasixapp/core/utils/responsive_grid_delegate.dart';
import 'package:nhasixapp/domain/entities/entities.dart';
import 'package:nhasixapp/domain/value_objects/source_video_layout.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/cubits/video_home_rails/video_home_rails_cubit.dart'
    show VideoHomeRailsCubit;
import 'package:nhasixapp/presentation/cubits/video_home_rails/video_home_rails_state.dart';
import 'package:nhasixapp/presentation/cubits/watch_history/watch_history_cubit.dart';
import 'package:nhasixapp/presentation/pages/main/widgets/continue_watching_rail.dart';
import 'package:nhasixapp/presentation/pages/main/widgets/main_grid_card.dart';
import 'package:nhasixapp/presentation/widgets/progressive_image_widget.dart';

/// Sliver composition for video-profile single-source online home browsing.
///
/// Renders:
/// 1. Quick filters (strictly mapped from supported source capabilities)
/// 2. Watch Spotlight (first item passing blur/blacklist policy, deduped from grid)
/// 3. Continue Watching rail (in-progress series for [sourceId])
/// 4. Adaptive lazy [SliverGrid] using [MainGridCard] video variant
class VideoHomeSlivers extends StatelessWidget {
  const VideoHomeSlivers({
    super.key,
    required this.sourceId,
    required this.videoLayout,
    required this.contents,
    required this.currentSortOption,
    required this.isBlacklisted,
    required this.onContentTap,
    required this.onWatchNowTap,
    required this.onSortChanged,
    required this.onNavigateToSearch,
    required this.onResumeTap,
    required this.onSeeAllWatchingTap,
    required this.watchHistoryCubit,
    this.sortingConfig,
    this.hasSearchFilterSupport = false,
    this.blurThumbnails = false,
    this.contentSourceRegistry,
    this.onTagTap,
    this.railsCubit,
    this.onSeeAllRail,
    this.showFilterButton = false,
    this.activeFilterCount = 0,
    this.onOpenFilterSheet,
  });

  final String sourceId;
  final SourceVideoLayout videoLayout;
  final List<Content> contents;
  final SortOption currentSortOption;
  final SortingConfig? sortingConfig;
  final bool hasSearchFilterSupport;
  final bool blurThumbnails;
  final bool Function(Content content) isBlacklisted;
  final ValueChanged<Content> onContentTap;
  final ValueChanged<Content> onWatchNowTap;
  final ValueChanged<SortOption> onSortChanged;
  final VoidCallback onNavigateToSearch;
  final ValueChanged<WatchProgress> onResumeTap;
  final VoidCallback onSeeAllWatchingTap;
  final WatchHistoryCubit watchHistoryCubit;
  final ContentSourceRegistry? contentSourceRegistry;
  final ValueChanged<String>? onTagTap;
  final VideoHomeRailsCubit? railsCubit;
  final ValueChanged<VideoRailSpec>? onSeeAllRail;
  final bool showFilterButton;
  final int activeFilterCount;
  final VoidCallback? onOpenFilterSheet;

  List<String> _extractTopTags({int limit = 6}) {
    if (onTagTap == null || contents.isEmpty) return const [];
    final counts = <String, int>{};
    final display = <String, String>{};
    for (final item in contents) {
      for (final tag in item.tags) {
        final name = tag.name.trim();
        if (name.isEmpty) continue;
        final key = name.toLowerCase();
        counts[key] = (counts[key] ?? 0) + 1;
        display.putIfAbsent(key, () => name);
      }
    }
    final sorted = counts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return sorted
        .take(limit)
        .map((e) => display[e.key]!)
        .toList(growable: false);
  }

  static String _formatTagDisplayLabel(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return trimmed;
    const upperAcronyms = {'hd', '3d', '2d', '4k', 'ova', 'ona', 'jav', 'vr'};
    final words = trimmed.split(RegExp(r'[-_\s]+')).where((w) => w.isNotEmpty);
    return words
        .map((w) {
          final lower = w.toLowerCase();
          if (upperAcronyms.contains(lower)) return lower.toUpperCase();
          return '${lower[0].toUpperCase()}${lower.substring(1)}';
        })
        .join(' ');
  }

  static double _responsiveRailCardWidth(
    BuildContext context,
    SourceVideoLayout layout,
  ) {
    final viewportWidth = MediaQuery.sizeOf(context).width;
    if (viewportWidth >= 600) {
      return layout == SourceVideoLayout.tube ? 240.0 : 156.0;
    }
    if (layout == SourceVideoLayout.tube) {
      return (viewportWidth * 0.74).clamp(220.0, 320.0);
    }
    return ((viewportWidth - DesignTokens.spaceLg - DesignTokens.spaceMd * 2) /
            2.4)
        .clamp(124.0, 172.0);
  }

  List<({String tag, List<Content> items})> _extractTagRails(
    List<Content> pool, {
    Set<String> excludeIds = const <String>{},
    int maxRails = 2,
    int minItemsPerRail = 4,
  }) {
    if (pool.isEmpty) return const [];
    final buckets = <String, List<Content>>{};
    final display = <String, String>{};
    for (final item in pool) {
      if (excludeIds.contains(item.id)) continue;
      final seenInItem = <String>{};
      for (final tag in item.tags) {
        final name = tag.name.trim();
        if (name.isEmpty) continue;
        final key = name.toLowerCase();
        if (!seenInItem.add(key)) continue;
        display.putIfAbsent(key, () => name);
        buckets.putIfAbsent(key, () => <Content>[]).add(item);
      }
    }
    final candidates =
        buckets.entries.where((e) => e.value.length >= minItemsPerRail).toList()
          ..sort((a, b) => b.value.length.compareTo(a.value.length));
    return candidates
        .take(maxRails)
        .map(
          (e) => (
            tag: display[e.key]!,
            items: e.value.take(10).toList(growable: false),
          ),
        )
        .toList(growable: false);
  }

  Content? _pickSpotlight() {
    if (contents.isEmpty) return null;
    for (final item in contents) {
      if (!isBlacklisted(item)) {
        return item;
      }
    }
    return contents.first;
  }

  SortOption? _resolvePopularSortOption() {
    final config = sortingConfig;
    if (config == null) return null;
    for (final option in config.options) {
      final v = option.value.toLowerCase();
      final a = option.apiValue.toLowerCase();
      if (v == 'popular' || a == 'popular') return SortOption.popular;
      if (v == 'popular-week' || a == 'popular-week') {
        return SortOption.popularWeek;
      }
      if (v == 'popular-today' || a == 'popular-today') {
        return SortOption.popularToday;
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final spotlight = _pickSpotlight();
    final afterSpotlight = spotlight == null
        ? contents
        : contents.where((c) => c.id != spotlight.id).toList(growable: false);
    final showFeaturedRail = afterSpotlight.length >= 14;
    final featuredRailItems = showFeaturedRail
        ? afterSpotlight.take(8).toList(growable: false)
        : const <Content>[];
    final featuredIds = featuredRailItems.map((c) => c.id).toSet();
    final tagRails = showFeaturedRail
        ? _extractTagRails(afterSpotlight, excludeIds: featuredIds)
        : const <({String tag, List<Content> items})>[];
    final isPopularSort =
        currentSortOption == SortOption.popular ||
        currentSortOption == SortOption.popularWeek ||
        currentSortOption == SortOption.popularToday;
    final featuredRailTitle = isPopularSort ? l10n.popular : l10n.sortNewest;
    final gridContents = showFeaturedRail
        ? afterSpotlight.skip(8).toList(growable: false)
        : afterSpotlight;
    final topTags = _extractTopTags();
    final popularSort = _resolvePopularSortOption();
    final isWide =
        MediaQuery.sizeOf(context).width >
        ResponsiveGridDelegate.wideBreakpoint;
    final cardAspectRatio = videoLayout == SourceVideoLayout.tube
        ? 16 / 9
        : 2 / 3;

    return SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: _VideoQuickFilters(
            currentSortOption: currentSortOption,
            popularSortOption: popularSort,
            hasSearchFilterSupport: hasSearchFilterSupport,
            topTags: topTags,
            onSortChanged: onSortChanged,
            onNavigateToSearch: onNavigateToSearch,
            onTagTap: onTagTap,
            showFilterButton: showFilterButton,
            activeFilterCount: activeFilterCount,
            onOpenFilterSheet: onOpenFilterSheet,
          ),
        ),
        if (spotlight != null)
          SliverToBoxAdapter(
            child: _WatchSpotlightCard(
              content: spotlight,
              videoLayout: videoLayout,
              blurThumbnails: blurThumbnails,
              isBlacklisted: isBlacklisted(spotlight),
              contentSourceRegistry: contentSourceRegistry,
              onWatchNowTap: () => onWatchNowTap(spotlight),
              onDetailsTap: () => onContentTap(spotlight),
            ),
          ),
        SliverToBoxAdapter(
          child: ContinueWatchingRail(
            activeSourceId: sourceId,
            watchHistoryCubit: watchHistoryCubit,
            onResumeTap: onResumeTap,
            onSeeAllTap: onSeeAllWatchingTap,
            blurThumbnails: blurThumbnails,
            contentSourceRegistry: contentSourceRegistry,
          ),
        ),
        if (railsCubit != null)
          _VideoRails(
            railsCubit: railsCubit!,
            videoLayout: videoLayout,
            cardAspectRatio: cardAspectRatio,
            blurThumbnails: blurThumbnails,
            isBlacklisted: isBlacklisted,
            contentSourceRegistry: contentSourceRegistry,
            onContentTap: onContentTap,
            onSeeAllRail: onSeeAllRail,
            onRetryRail: (railId) => railsCubit!.retryRail(railId),
          ),
        if (showFeaturedRail)
          SliverToBoxAdapter(
            child: _FeaturedVideoRail(
              title: featuredRailTitle,
              items: featuredRailItems,
              videoLayout: videoLayout,
              cardAspectRatio: cardAspectRatio,
              blurThumbnails: blurThumbnails,
              isBlacklisted: isBlacklisted,
              contentSourceRegistry: contentSourceRegistry,
              onContentTap: onContentTap,
            ),
          ),
        for (final rail in tagRails)
          SliverToBoxAdapter(
            child: _FeaturedVideoRail(
              title: _formatTagDisplayLabel(rail.tag),
              items: rail.items,
              videoLayout: videoLayout,
              cardAspectRatio: cardAspectRatio,
              blurThumbnails: blurThumbnails,
              isBlacklisted: isBlacklisted,
              contentSourceRegistry: contentSourceRegistry,
              onContentTap: onContentTap,
              onSeeAllTap: onTagTap != null ? () => onTagTap!(rail.tag) : null,
            ),
          ),
        if (showFeaturedRail && gridContents.isNotEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                DesignTokens.spaceLg,
                DesignTokens.spaceSm,
                DesignTokens.spaceLg,
                DesignTokens.spaceXs,
              ),
              child: Text(
                l10n.sortNewest,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        if (gridContents.isNotEmpty)
          SliverLayoutBuilder(
            builder: (context, constraints) {
              const double gap = 12.0;
              const double horizontalPadding = 16.0;
              final double availableWidth =
                  constraints.crossAxisExtent - (horizontalPadding * 2);
              final int columns = ResponsiveGridDelegate.getVideoColumnCount(
                availableWidth: availableWidth,
                layout: videoLayout,
                isWide: isWide,
                gap: gap,
              );
              return SliverPadding(
                padding: const EdgeInsets.symmetric(
                  horizontal: horizontalPadding,
                  vertical: DesignTokens.spaceSm,
                ),
                sliver: SliverGrid(
                  delegate: SliverChildBuilderDelegate((context, index) {
                    final item = gridContents[index];
                    return MainGridCard(
                      key: ValueKey('video-card-${item.sourceId}-${item.id}'),
                      content: item,
                      videoLayout: videoLayout,
                      onTap: () => onContentTap(item),
                      blurThumbnails: blurThumbnails,
                      isBlacklisted: isBlacklisted(item),
                      contentSourceRegistry: contentSourceRegistry,
                    );
                  }, childCount: gridContents.length),
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columns,
                    crossAxisSpacing: gap,
                    mainAxisSpacing: gap,
                    childAspectRatio: cardAspectRatio,
                  ),
                ),
              );
            },
          ),
      ],
    );
  }
}

class _VideoQuickFilters extends StatelessWidget {
  const _VideoQuickFilters({
    required this.currentSortOption,
    required this.popularSortOption,
    required this.hasSearchFilterSupport,
    required this.topTags,
    required this.onSortChanged,
    required this.onNavigateToSearch,
    this.onTagTap,
    this.showFilterButton = false,
    this.activeFilterCount = 0,
    this.onOpenFilterSheet,
  });

  final SortOption currentSortOption;
  final SortOption? popularSortOption;
  final bool hasSearchFilterSupport;
  final List<String> topTags;
  final ValueChanged<SortOption> onSortChanged;
  final VoidCallback onNavigateToSearch;
  final ValueChanged<String>? onTagTap;
  final bool showFilterButton;
  final int activeFilterCount;
  final VoidCallback? onOpenFilterSheet;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final hasExtraOptions =
        popularSortOption != null ||
        hasSearchFilterSupport ||
        showFilterButton ||
        topTags.isNotEmpty;

    if (!hasExtraOptions) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(
          DesignTokens.spaceLg,
          DesignTokens.spaceMd,
          DesignTokens.spaceLg,
          DesignTokens.spaceSm,
        ),
        child: Text(
          l10n.sortNewest,
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        DesignTokens.spaceLg,
        DesignTokens.spaceMd,
        DesignTokens.spaceLg,
        DesignTokens.spaceSm,
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            ChoiceChip(
              label: Text(l10n.sortNewest),
              selected: currentSortOption == SortOption.newest,
              onSelected: (_) => onSortChanged(SortOption.newest),
            ),
            if (popularSortOption != null) ...[
              const SizedBox(width: DesignTokens.spaceSm),
              ChoiceChip(
                label: Text(l10n.popular),
                selected: currentSortOption == popularSortOption,
                onSelected: (_) => onSortChanged(popularSortOption!),
              ),
            ],
            for (final tag in topTags) ...[
              const SizedBox(width: DesignTokens.spaceSm),
              ActionChip(
                label: Text(VideoHomeSlivers._formatTagDisplayLabel(tag)),
                onPressed: onTagTap != null ? () => onTagTap!(tag) : null,
              ),
            ],
            if (showFilterButton) ...[
              const SizedBox(width: DesignTokens.spaceSm),
              ActionChip(
                avatar: const Icon(Icons.filter_list_rounded, size: 16),
                label: Text(
                  activeFilterCount == 0
                      ? l10n.videoFilterTitle
                      : '${l10n.videoFilterTitle} ($activeFilterCount)',
                ),
                onPressed: onOpenFilterSheet,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _WatchSpotlightCard extends StatelessWidget {
  const _WatchSpotlightCard({
    required this.content,
    required this.videoLayout,
    required this.blurThumbnails,
    required this.isBlacklisted,
    required this.contentSourceRegistry,
    required this.onWatchNowTap,
    required this.onDetailsTap,
  });

  final Content content;
  final SourceVideoLayout videoLayout;
  final bool blurThumbnails;
  final bool isBlacklisted;
  final ContentSourceRegistry? contentSourceRegistry;
  final VoidCallback onWatchNowTap;
  final VoidCallback onDetailsTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final coverUrl = content.coverUrl.isNotEmpty
        ? content.coverUrl
        : (content.imageUrls.isNotEmpty ? content.imageUrls.first : '');

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        DesignTokens.spaceLg,
        DesignTokens.spaceSm,
        DesignTokens.spaceLg,
        DesignTokens.spaceMd,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final showPosterPreview = constraints.maxWidth >= 768;
          final shouldBlur = blurThumbnails || isBlacklisted;

          if (!showPosterPreview && videoLayout == SourceVideoLayout.poster) {
            return Container(
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(DesignTokens.radiusXl),
                border: Border.all(
                  color: theme.colorScheme.outlineVariant.withValues(
                    alpha: 0.45,
                  ),
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: Stack(
                children: [
                  if (coverUrl.isNotEmpty)
                    Positioned.fill(
                      child: Opacity(
                        opacity: 0.30,
                        child: ImageFiltered(
                          imageFilter: ImageFilter.blur(
                            sigmaX: 20,
                            sigmaY: 20,
                          ),
                          child: ProgressiveImageWidget(
                            networkUrl: coverUrl,
                            fit: BoxFit.cover,
                            httpHeaders: contentSourceRegistry
                                ?.getSource(content.sourceId)
                                ?.getImageDownloadHeaders(imageUrl: coverUrl),
                            errorWidget: const SizedBox.shrink(),
                          ),
                        ),
                      ),
                    ),
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [
                            theme.colorScheme.surfaceContainerLow.withValues(
                              alpha: 0.85,
                            ),
                            theme.colorScheme.surfaceContainerLow.withValues(
                              alpha: 0.96,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.all(DesignTokens.spaceMd),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (coverUrl.isNotEmpty) ...[
                          ClipRRect(
                            borderRadius: BorderRadius.circular(
                              DesignTokens.radiusMd,
                            ),
                            child: SizedBox(
                              width: 104,
                              height: 156,
                              child: shouldBlur
                                  ? ImageFiltered(
                                      imageFilter: ImageFilter.blur(
                                        sigmaX: 20,
                                        sigmaY: 20,
                                      ),
                                      child: ProgressiveImageWidget(
                                        networkUrl: coverUrl,
                                        fit: BoxFit.cover,
                                        httpHeaders: contentSourceRegistry
                                            ?.getSource(content.sourceId)
                                            ?.getImageDownloadHeaders(
                                              imageUrl: coverUrl,
                                            ),
                                        errorWidget: const SizedBox.shrink(),
                                      ),
                                    )
                                  : ProgressiveImageWidget(
                                      networkUrl: coverUrl,
                                      fit: BoxFit.cover,
                                      httpHeaders: contentSourceRegistry
                                          ?.getSource(content.sourceId)
                                          ?.getImageDownloadHeaders(
                                            imageUrl: coverUrl,
                                          ),
                                      errorWidget: const SizedBox.shrink(),
                                    ),
                            ),
                          ),
                          const SizedBox(width: DesignTokens.spaceMd),
                        ],
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                content.getDisplayTitle(),
                                style: theme.textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w800,
                                ),
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                              ),
                              if (content.subTitle != null &&
                                  content.subTitle!.trim().isNotEmpty) ...[
                                const SizedBox(height: DesignTokens.spaceXs),
                                Text(
                                  content.subTitle!,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ],
                              const SizedBox(height: DesignTokens.spaceMd),
                              FilledButton.icon(
                                onPressed: onWatchNowTap,
                                style: FilledButton.styleFrom(
                                  minimumSize: const Size(double.infinity, 44),
                                ),
                                icon: const Icon(Icons.play_arrow_rounded),
                                label: Text(l10n.watchNow),
                              ),
                              const SizedBox(height: DesignTokens.spaceXs),
                              OutlinedButton(
                                onPressed: onDetailsTap,
                                style: OutlinedButton.styleFrom(
                                  minimumSize: const Size(double.infinity, 40),
                                ),
                                child: Text(l10n.details),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            );
          }

          if (!showPosterPreview) {
            return Container(
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(DesignTokens.radiusXl),
                border: Border.all(
                  color: theme.colorScheme.outlineVariant.withValues(
                    alpha: 0.45,
                  ),
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (coverUrl.isNotEmpty)
                    AspectRatio(
                      aspectRatio: 16 / 9,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          shouldBlur
                              ? ImageFiltered(
                                  imageFilter: ImageFilter.blur(
                                    sigmaX: 24,
                                    sigmaY: 24,
                                  ),
                                  child: ProgressiveImageWidget(
                                    networkUrl: coverUrl,
                                    fit: BoxFit.cover,
                                    httpHeaders: contentSourceRegistry
                                        ?.getSource(content.sourceId)
                                        ?.getImageDownloadHeaders(
                                          imageUrl: coverUrl,
                                        ),
                                    errorWidget: const SizedBox.shrink(),
                                  ),
                                )
                              : ProgressiveImageWidget(
                                  networkUrl: coverUrl,
                                  fit: BoxFit.cover,
                                  httpHeaders: contentSourceRegistry
                                      ?.getSource(content.sourceId)
                                      ?.getImageDownloadHeaders(
                                        imageUrl: coverUrl,
                                      ),
                                  errorWidget: const SizedBox.shrink(),
                                ),
                          Positioned.fill(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [
                                    Colors.transparent,
                                    theme.colorScheme.surfaceContainerLow
                                        .withValues(alpha: 0.92),
                                  ],
                                  stops: const [0.48, 1.0],
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      DesignTokens.spaceMd,
                      DesignTokens.spaceSm,
                      DesignTokens.spaceMd,
                      DesignTokens.spaceMd,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          content.getDisplayTitle(),
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w800,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        if (content.subTitle != null &&
                            content.subTitle!.trim().isNotEmpty) ...[
                          const SizedBox(height: DesignTokens.spaceXs),
                          Text(
                            content.subTitle!,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                        const SizedBox(height: DesignTokens.spaceMd),
                        Row(
                          children: [
                            Expanded(
                              child: FilledButton.icon(
                                onPressed: onWatchNowTap,
                                style: FilledButton.styleFrom(
                                  minimumSize: const Size(0, 48),
                                ),
                                icon: const Icon(Icons.play_arrow_rounded),
                                label: Text(l10n.watchNow),
                              ),
                            ),
                            const SizedBox(width: DesignTokens.spaceSm),
                            OutlinedButton(
                              onPressed: onDetailsTap,
                              style: OutlinedButton.styleFrom(
                                minimumSize: const Size(0, 48),
                              ),
                              child: Text(l10n.details),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            );
          }

          final sourceLabel =
              (contentSourceRegistry?.getSource(content.sourceId)?.displayName ??
                      content.sourceId)
                  .trim();
          final previewTags = content.tags
              .map((t) => t.name.trim())
              .where((name) => name.isNotEmpty)
              .take(3)
              .toList();
          final shouldBlurBg = blurThumbnails || isBlacklisted;

          return Container(
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(DesignTokens.radiusXl),
              border: Border.all(
                color: theme.colorScheme.outlineVariant.withValues(alpha: 0.45),
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onDetailsTap,
              child: Stack(
                children: [
                  if (coverUrl.isNotEmpty)
                    Positioned(
                      right: 0,
                      top: 0,
                      bottom: 0,
                      width: constraints.maxWidth * 0.62,
                      child: Opacity(
                        opacity: 0.65,
                        child: shouldBlurBg
                            ? ImageFiltered(
                                imageFilter: ImageFilter.blur(
                                  sigmaX: 24,
                                  sigmaY: 24,
                                ),
                                child: ProgressiveImageWidget(
                                  networkUrl: coverUrl,
                                  fit: BoxFit.cover,
                                  httpHeaders: contentSourceRegistry
                                      ?.getSource(content.sourceId)
                                      ?.getImageDownloadHeaders(
                                        imageUrl: coverUrl,
                                      ),
                                  errorWidget: const SizedBox.shrink(),
                                ),
                              )
                            : ProgressiveImageWidget(
                                networkUrl: coverUrl,
                                fit: BoxFit.cover,
                                httpHeaders: contentSourceRegistry
                                    ?.getSource(content.sourceId)
                                    ?.getImageDownloadHeaders(
                                      imageUrl: coverUrl,
                                    ),
                                errorWidget: const SizedBox.shrink(),
                              ),
                      ),
                    ),
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.centerLeft,
                          end: Alignment.centerRight,
                          stops: const [0.0, 0.38, 0.72, 1.0],
                          colors: [
                            theme.colorScheme.surfaceContainerLow,
                            theme.colorScheme.surfaceContainerLow.withValues(
                              alpha: 0.96,
                            ),
                            theme.colorScheme.surfaceContainerLow.withValues(
                              alpha: 0.68,
                            ),
                            theme.colorScheme.surfaceContainerLow.withValues(
                              alpha: 0.42,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: DesignTokens.spaceLg,
                      vertical: DesignTokens.spaceMd + 4,
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 520),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Wrap(
                                  spacing: DesignTokens.spaceXs,
                                  runSpacing: DesignTokens.spaceXs,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    if (sourceLabel.isNotEmpty)
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                          vertical: 4,
                                        ),
                                        decoration: BoxDecoration(
                                          color: theme
                                              .colorScheme
                                              .primaryContainer
                                              .withValues(alpha: 0.85),
                                          borderRadius: BorderRadius.circular(
                                            DesignTokens.radiusFull,
                                          ),
                                        ),
                                        child: Text(
                                          sourceLabel,
                                          style: theme.textTheme.labelSmall
                                              ?.copyWith(
                                                color: theme
                                                    .colorScheme
                                                    .onPrimaryContainer,
                                                fontWeight: FontWeight.w700,
                                              ),
                                        ),
                                      ),
                                    for (final tag in previewTags)
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 4,
                                        ),
                                        decoration: BoxDecoration(
                                          color: theme
                                              .colorScheme
                                              .surfaceContainerHighest
                                              .withValues(alpha: 0.7),
                                          borderRadius: BorderRadius.circular(
                                            DesignTokens.radiusFull,
                                          ),
                                        ),
                                        child: Text(
                                          tag,
                                          style: theme.textTheme.labelSmall
                                              ?.copyWith(
                                                color: theme
                                                    .colorScheme
                                                    .onSurfaceVariant,
                                              ),
                                        ),
                                      ),
                                  ],
                                ),
                                const SizedBox(height: DesignTokens.spaceSm),
                                Text(
                                  content.getDisplayTitle(),
                                  style: theme.textTheme.headlineSmall?.copyWith(
                                    fontWeight: FontWeight.w800,
                                    height: 1.18,
                                  ),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                if (content.subTitle != null &&
                                    content.subTitle!.trim().isNotEmpty) ...[
                                  const SizedBox(height: DesignTokens.spaceXs),
                                  Text(
                                    content.subTitle!,
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      color: theme.colorScheme.onSurfaceVariant,
                                    ),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ],
                                const SizedBox(height: DesignTokens.spaceMd),
                                Wrap(
                                  spacing: DesignTokens.spaceSm,
                                  runSpacing: DesignTokens.spaceSm,
                                  children: [
                                    FilledButton.icon(
                                      onPressed: onWatchNowTap,
                                      style: FilledButton.styleFrom(
                                        minimumSize: const Size(0, 42),
                                      ),
                                      icon: const Icon(
                                        Icons.play_arrow_rounded,
                                      ),
                                      label: Text(l10n.watchNow),
                                    ),
                                    OutlinedButton(
                                      onPressed: onDetailsTap,
                                      style: OutlinedButton.styleFrom(
                                        minimumSize: const Size(0, 42),
                                        backgroundColor: theme
                                            .colorScheme
                                            .surfaceContainerLow
                                            .withValues(alpha: 0.55),
                                      ),
                                      child: Text(l10n.details),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                        if (showPosterPreview) ...[
                          const SizedBox(width: DesignTokens.spaceLg),
                          Container(
                            key: const ValueKey('spotlight-preview-poster'),
                            width: 118,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(
                                DesignTokens.radiusLg,
                              ),
                              border: Border.all(
                                color: theme.colorScheme.outlineVariant
                                    .withValues(alpha: 0.6),
                              ),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.35),
                                  blurRadius: 16,
                                  offset: const Offset(0, 6),
                                ),
                              ],
                            ),
                            child: AspectRatio(
                              aspectRatio: 2 / 3,
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(
                                  DesignTokens.radiusLg,
                                ),
                                child: _buildPoster(theme, coverUrl),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildPoster(ThemeData theme, String coverUrl) {
    Widget image = coverUrl.isNotEmpty
        ? ProgressiveImageWidget(
            networkUrl: coverUrl,
            fit: BoxFit.cover,
            httpHeaders: contentSourceRegistry
                ?.getSource(content.sourceId)
                ?.getImageDownloadHeaders(imageUrl: coverUrl),
            errorWidget: Container(
              color: theme.colorScheme.surfaceContainerHighest,
              child: const Icon(Icons.movie_outlined),
            ),
          )
        : Container(
            color: theme.colorScheme.surfaceContainerHighest,
            child: const Icon(Icons.movie_outlined),
          );

    if (blurThumbnails || isBlacklisted) {
      image = ImageFiltered(
        imageFilter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
        child: image,
      );
    }

    return AppHeroHelper.createImageHero(
      tag: 'content-cover-${content.id}',
      image: image,
    );
  }
}

class _FeaturedVideoRail extends StatelessWidget {
  const _FeaturedVideoRail({
    required this.title,
    required this.items,
    required this.videoLayout,
    required this.cardAspectRatio,
    required this.blurThumbnails,
    required this.isBlacklisted,
    required this.contentSourceRegistry,
    required this.onContentTap,
    this.onSeeAllTap,
  });

  final String title;
  final List<Content> items;
  final SourceVideoLayout videoLayout;
  final double cardAspectRatio;
  final bool blurThumbnails;
  final bool Function(Content content) isBlacklisted;
  final ContentSourceRegistry? contentSourceRegistry;
  final ValueChanged<Content> onContentTap;
  final VoidCallback? onSeeAllTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final cardWidth = VideoHomeSlivers._responsiveRailCardWidth(
      context,
      videoLayout,
    );
    final railHeight = cardWidth / cardAspectRatio;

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
                  title,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (onSeeAllTap != null)
                TextButton(onPressed: onSeeAllTap, child: Text(l10n.viewAll)),
            ],
          ),
        ),
        SizedBox(
          height: railHeight,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(
              horizontal: DesignTokens.spaceLg,
            ),
            itemCount: items.length,
            separatorBuilder: (_, _) =>
                const SizedBox(width: DesignTokens.spaceMd),
            itemBuilder: (context, index) {
              final item = items[index];
              return SizedBox(
                width: cardWidth,
                child: MainGridCard(
                  key: ValueKey('featured-rail-${item.sourceId}-${item.id}'),
                  content: item,
                  videoLayout: videoLayout,
                  onTap: () => onContentTap(item),
                  blurThumbnails: blurThumbnails,
                  isBlacklisted: isBlacklisted(item),
                  contentSourceRegistry: contentSourceRegistry,
                ),
              );
            },
          ),
        ),
        const SizedBox(height: DesignTokens.spaceMd),
      ],
    );
  }
}

/// Curated video rails driven by [VideoHomeRailsCubit] (verified
/// `ui.homeRails` routes only — never synthesized).
///
/// * Loading shell: skeleton carousels while rails resolve.
/// * Loaded rails render as Netflix-style carousels with blur & blacklist
///   guards preserved on every card.
/// * Empty rails are omitted; failed rails are omitted from the carousels
///   and surfaced as inline retry strips instead of failing the home.
/// * "See All" appears ONLY when `rail.spec.paginated == true`.
class _VideoRails extends StatelessWidget {
  const _VideoRails({
    required this.railsCubit,
    required this.videoLayout,
    required this.cardAspectRatio,
    required this.blurThumbnails,
    required this.isBlacklisted,
    required this.onContentTap,
    this.contentSourceRegistry,
    this.onSeeAllRail,
    this.onRetryRail,
  });

  final VideoHomeRailsCubit railsCubit;
  final SourceVideoLayout videoLayout;
  final double cardAspectRatio;
  final bool blurThumbnails;
  final bool Function(Content content) isBlacklisted;
  final ValueChanged<Content> onContentTap;
  final ContentSourceRegistry? contentSourceRegistry;
  final ValueChanged<VideoRailSpec>? onSeeAllRail;
  final ValueChanged<String>? onRetryRail;

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<VideoHomeRailsCubit, VideoHomeRailsState>(
      bloc: railsCubit,
      builder: (context, state) {
        final entries = state.rails.values.toList(growable: false);
        final failed = entries
            .where((entry) => entry.status == VideoRailStatus.error)
            .toList(growable: false);
        final sections = state.sections
            .where((section) => section.contents.isNotEmpty)
            .toList(growable: false);
        if (state.isLoading && sections.isEmpty && failed.isEmpty) {
          return SliverToBoxAdapter(
            child: _RailsSkeleton(
              videoLayout: videoLayout,
              cardAspectRatio: cardAspectRatio,
            ),
          );
        }
        if (sections.isEmpty && failed.isEmpty) {
          return const SliverToBoxAdapter(child: SizedBox.shrink());
        }
        return SliverMainAxisGroup(
          slivers: [
            for (final section in sections)
              SliverToBoxAdapter(
                child: _VideoRailCarousel(
                  section: section,
                  videoLayout: videoLayout,
                  cardAspectRatio: cardAspectRatio,
                  blurThumbnails: blurThumbnails,
                  isBlacklisted: isBlacklisted,
                  contentSourceRegistry: contentSourceRegistry,
                  onContentTap: onContentTap,
                  onSeeAllTap: section.spec.paginated && onSeeAllRail != null
                      ? () => onSeeAllRail!(section.spec)
                      : null,
                ),
              ),
            for (final entry in failed)
              SliverToBoxAdapter(
                child: _RailErrorStrip(
                  title: entry.spec.title,
                  onRetry: onRetryRail == null
                      ? null
                      : () => onRetryRail!(entry.spec.id),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// Loading shell for the curated rails: title shimmer + card placeholders.
class _RailsSkeleton extends StatelessWidget {
  const _RailsSkeleton({
    required this.videoLayout,
    required this.cardAspectRatio,
  });

  final SourceVideoLayout videoLayout;
  final double cardAspectRatio;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final placeholder = colorScheme.surfaceContainerHighest.withValues(
      alpha: 0.6,
    );
    final cardWidth = VideoHomeSlivers._responsiveRailCardWidth(
      context,
      videoLayout,
    );
    final railHeight = cardWidth / cardAspectRatio;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var rail = 0; rail < 2; rail++) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(
              DesignTokens.spaceLg,
              DesignTokens.spaceMd,
              DesignTokens.spaceLg,
              DesignTokens.spaceSm,
            ),
            child: Container(
              width: 160,
              height: 18,
              decoration: BoxDecoration(
                color: placeholder,
                borderRadius: BorderRadius.circular(9),
              ),
            ),
          ),
          SizedBox(
            height: railHeight,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(
                horizontal: DesignTokens.spaceLg,
              ),
              itemCount: 5,
              separatorBuilder: (_, _) =>
                  const SizedBox(width: DesignTokens.spaceMd),
              itemBuilder: (context, _) => Container(
                width: cardWidth,
                decoration: BoxDecoration(
                  color: placeholder,
                  borderRadius: BorderRadius.circular(DesignTokens.radiusMd),
                ),
              ),
            ),
          ),
          const SizedBox(height: DesignTokens.spaceMd),
        ],
      ],
    );
  }
}

/// Inline retry strip for one failed rail: the rail is omitted from the
/// carousels, the home keeps working, and retry touches only this rail.
class _RailErrorStrip extends StatelessWidget {
  const _RailErrorStrip({required this.title, this.onRetry});

  final String title;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        DesignTokens.spaceLg,
        DesignTokens.spaceSm,
        DesignTokens.spaceLg,
        DesignTokens.spaceSm,
      ),
      child: Row(
        children: [
          Icon(
            Icons.warning_amber_rounded,
            size: 18,
            color: theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyleConst.bodyMedium.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          if (onRetry != null)
            TextButton(onPressed: onRetry, child: Text(l10n.retry)),
        ],
      ),
    );
  }
}

/// One curated rail carousel with blur & blacklist guards on every card.
/// "See All" renders ONLY for paginated rails (preview-only rails omit it).
class _VideoRailCarousel extends StatelessWidget {
  const _VideoRailCarousel({
    required this.section,
    required this.videoLayout,
    required this.cardAspectRatio,
    required this.blurThumbnails,
    required this.isBlacklisted,
    required this.onContentTap,
    this.contentSourceRegistry,
    this.onSeeAllTap,
  });

  final VideoRailSection section;
  final SourceVideoLayout videoLayout;
  final double cardAspectRatio;
  final bool blurThumbnails;
  final bool Function(Content content) isBlacklisted;
  final ValueChanged<Content> onContentTap;
  final ContentSourceRegistry? contentSourceRegistry;
  final VoidCallback? onSeeAllTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final cardWidth = VideoHomeSlivers._responsiveRailCardWidth(
      context,
      videoLayout,
    );
    final railHeight = cardWidth / cardAspectRatio;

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
                  section.spec.title,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (onSeeAllTap != null)
                TextButton(
                  onPressed: onSeeAllTap,
                  child: Text(l10n.videoSeeAll),
                ),
            ],
          ),
        ),
        SizedBox(
          height: railHeight,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(
              horizontal: DesignTokens.spaceLg,
            ),
            itemCount: section.contents.length,
            separatorBuilder: (_, _) =>
                const SizedBox(width: DesignTokens.spaceMd),
            itemBuilder: (context, index) {
              final item = section.contents[index];
              return SizedBox(
                width: cardWidth,
                child: MainGridCard(
                  key: ValueKey('video-rail-${section.spec.id}-${item.id}'),
                  content: item,
                  videoLayout: videoLayout,
                  onTap: () => onContentTap(item),
                  blurThumbnails: blurThumbnails,
                  isBlacklisted: isBlacklisted(item),
                  contentSourceRegistry: contentSourceRegistry,
                ),
              );
            },
          ),
        ),
        const SizedBox(height: DesignTokens.spaceMd),
      ],
    );
  }
}
