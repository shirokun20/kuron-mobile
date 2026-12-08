import 'dart:ui';

import 'package:kuron_core/kuron_core.dart' hide SortOption;
import 'package:material_ui/material_ui.dart';
import 'package:nhasixapp/core/config/config_models.dart';
import 'package:nhasixapp/core/constants/design_tokens.dart';
import 'package:nhasixapp/core/utils/app_animations.dart';
import 'package:nhasixapp/core/utils/responsive_grid_delegate.dart';
import 'package:nhasixapp/domain/entities/entities.dart';
import 'package:nhasixapp/domain/value_objects/source_video_layout.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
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
    final spotlight = _pickSpotlight();
    final gridContents = spotlight == null
        ? contents
        : contents.where((c) => c.id != spotlight.id).toList(growable: false);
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
            onSortChanged: onSortChanged,
            onNavigateToSearch: onNavigateToSearch,
          ),
        ),
        if (spotlight != null)
          SliverToBoxAdapter(
            child: _WatchSpotlightCard(
              content: spotlight,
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
    required this.onSortChanged,
    required this.onNavigateToSearch,
  });

  final SortOption currentSortOption;
  final SortOption? popularSortOption;
  final bool hasSearchFilterSupport;
  final ValueChanged<SortOption> onSortChanged;
  final VoidCallback onNavigateToSearch;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final hasExtraOptions = popularSortOption != null || hasSearchFilterSupport;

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
            if (hasSearchFilterSupport) ...[
              const SizedBox(width: DesignTokens.spaceSm),
              ActionChip(
                avatar: const Icon(Icons.tune_rounded, size: 16),
                label: Text(l10n.tags),
                onPressed: onNavigateToSearch,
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
    required this.blurThumbnails,
    required this.isBlacklisted,
    required this.contentSourceRegistry,
    required this.onWatchNowTap,
    required this.onDetailsTap,
  });

  final Content content;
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

          return Container(
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(DesignTokens.radiusXl),
              border: Border.all(
                color: theme.colorScheme.outlineVariant.withValues(alpha: 0.5),
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: Stack(
              children: [
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.centerLeft,
                        end: Alignment.centerRight,
                        colors: [
                          theme.colorScheme.surface,
                          theme.colorScheme.surfaceContainerHighest.withValues(
                            alpha: 0.65,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(DesignTokens.spaceLg),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              content.getDisplayTitle(),
                              style: theme.textTheme.titleLarge?.copyWith(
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
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                                maxLines: 1,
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
                                  icon: const Icon(Icons.play_arrow_rounded),
                                  label: Text(l10n.watchNow),
                                ),
                                OutlinedButton(
                                  onPressed: onDetailsTap,
                                  child: Text(l10n.details),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      if (showPosterPreview) ...[
                        const SizedBox(width: DesignTokens.spaceLg),
                        SizedBox(
                          key: const ValueKey('spotlight-preview-poster'),
                          width: 112,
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
