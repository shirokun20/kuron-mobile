import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:nhasixapp/core/constants/design_tokens.dart';
import 'package:nhasixapp/core/constants/text_style_const.dart';
import 'package:nhasixapp/core/di/service_locator.dart';
import 'package:nhasixapp/core/utils/responsive_grid_delegate.dart';
import 'package:nhasixapp/presentation/cubits/combined_home/combined_home_cubit.dart';
import 'package:nhasixapp/presentation/cubits/combined_home/combined_home_state.dart';
import 'package:nhasixapp/presentation/cubits/settings/settings_cubit.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/widgets/ambient_cover_stage.dart';
import 'package:nhasixapp/presentation/widgets/shimmer_loading_widgets.dart';

// Home "Semua" combined grid: renders the [CombinedHomeCubit] feed
// in a responsive grid layout with cover, title, source id, and content type.
class CombinedHomeList extends StatelessWidget {
  const CombinedHomeList({super.key, this.onContentTap});

  /// Tap passthrough (MainScreen navigates to the detail screen).
  final void Function(Content content)? onContentTap;

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<CombinedHomeCubit, CombinedHomeState>(
      builder: (context, state) {
        switch (state.status) {
          case CombinedHomeStatus.initial:
          case CombinedHomeStatus.loading:
            if (state.contents.isEmpty) {
              return const GridShimmer(itemCount: 8);
            }
            return _buildGrid(context, state, overlayLoading: true);
          case CombinedHomeStatus.error:
            if (state.contents.isEmpty) {
              return _buildError(context, state);
            }
            return _buildGrid(context, state);
          case CombinedHomeStatus.loaded:
            if (state.contents.isEmpty) {
              return _buildEmpty(context);
            }
            return _buildGrid(context, state);
        }
      },
    );
  }

  int _getColumnCount(BuildContext context) {
    try {
      final settingsCubit = context.read<SettingsCubit>();
      return ResponsiveGridDelegate.getColumnCount(context, settingsCubit);
    } catch (_) {
      final isPortrait =
          MediaQuery.of(context).orientation == Orientation.portrait;
      return isPortrait ? 2 : 4;
    }
  }

  static Map<String, String>? _getImageHeaders(
    String sourceId,
    String imageUrl,
  ) {
    if (imageUrl.isEmpty) return null;
    if (!getIt.isRegistered<ContentSourceRegistry>()) return null;
    return getIt<ContentSourceRegistry>()
        .getSource(sourceId)
        ?.getImageDownloadHeaders(imageUrl: imageUrl);
  }

  Widget _buildGrid(
    BuildContext context,
    CombinedHomeState state, {
    bool overlayLoading = false,
  }) {
    final columns = _getColumnCount(context);
    final grid = ShimmerScope(
      child: RefreshIndicator(
        onRefresh: () => context.read<CombinedHomeCubit>().refresh(),
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            if (state.isFallback && !overlayLoading)
              SliverToBoxAdapter(child: _buildFallbackBanner(context, state)),
            SliverPadding(
              padding: const EdgeInsets.symmetric(
                horizontal: DesignTokens.spaceMd,
                vertical: DesignTokens.spaceSm,
              ),
              sliver: SliverGrid(
                delegate: SliverChildBuilderDelegate((context, index) {
                  final content = state.contents[index];
                  final effectiveCoverUrl = content.coverUrl.isNotEmpty
                      ? content.coverUrl
                      : (content.imageUrls.isNotEmpty
                            ? content.imageUrls.first
                            : '');
                  return CombinedHomeGridCard(
                    content: content,
                    onTap: onContentTap == null
                        ? null
                        : () => onContentTap!(content),
                    httpHeaders: _getImageHeaders(
                      content.sourceId,
                      effectiveCoverUrl,
                    ),
                  );
                }, childCount: state.contents.length),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: columns,
                  childAspectRatio: 0.68,
                  crossAxisSpacing: DesignTokens.spaceSm,
                  mainAxisSpacing: DesignTokens.spaceSm,
                ),
              ),
            ),
            const SliverToBoxAdapter(
              child: SizedBox(height: DesignTokens.spaceLg),
            ),
          ],
        ),
      ),
    );

    if (!overlayLoading) return grid;
    return Stack(
      children: [
        Opacity(opacity: 0.4, child: grid),
        const Center(child: CircularProgressIndicator()),
      ],
    );
  }

  Widget _buildFallbackBanner(BuildContext context, CombinedHomeState state) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;
    final label = state.fallbackSourceId == null
        ? l10n.combinedHomeFallbackInitial
        : l10n.combinedHomeFallbackSource(state.fallbackSourceId!);
    return Container(
      margin: const EdgeInsets.fromLTRB(
        DesignTokens.spaceMd,
        DesignTokens.spaceMd,
        DesignTokens.spaceMd,
        DesignTokens.spaceXs,
      ),
      padding: const EdgeInsets.symmetric(
        horizontal: DesignTokens.spaceMd,
        vertical: DesignTokens.spaceSm + DesignTokens.spaceXs,
      ),
      decoration: BoxDecoration(
        color: theme.colorScheme.primary.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(DesignTokens.radiusLg),
        border: Border.all(
          color: theme.colorScheme.primary.withValues(alpha: 0.2),
        ),
      ),
      child: Row(
        children: [
          Icon(
            Icons.auto_awesome_outlined,
            size: DesignTokens.spaceLg + DesignTokens.spaceXs,
            color: theme.colorScheme.primary,
          ),
          const SizedBox(width: DesignTokens.spaceSm),
          Expanded(
            child: Text(
              label,
              style: TextStyleConst.bodySmall.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildError(BuildContext context, CombinedHomeState state) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(DesignTokens.spaceXl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.cloud_off_outlined,
              size: DesignTokens.space3xl,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: DesignTokens.spaceMd),
            Text(
              l10n.combinedHomeLoadFailed,
              style: TextStyleConst.titleMedium.copyWith(
                color: theme.colorScheme.onSurface,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: DesignTokens.spaceLg),
            FilledButton(
              onPressed: () => context.read<CombinedHomeCubit>().refresh(),
              child: Text(l10n.combinedHomeRetry),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmpty(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(DesignTokens.spaceXl),
        child: Text(
          AppLocalizations.of(context)!.combinedHomeEmpty,
          style: TextStyleConst.bodyMedium.copyWith(color: cs.onSurfaceVariant),
          textAlign: TextAlign.center,
        ),
      ),
    );
  }
}

/// Grid card for combined home feed: displays cover image, title,
/// source ID badge, and content type badge.
class CombinedHomeGridCard extends StatelessWidget {
  const CombinedHomeGridCard({
    super.key,
    required this.content,
    this.onTap,
    this.httpHeaders,
  });

  final Content content;
  final VoidCallback? onTap;
  final Map<String, String>? httpHeaders;

  static String _typeLabel(AppLocalizations l10n, Content content) {
    String? byTag({required bool includeDoujin}) {
      for (final tag in content.tags) {
        final name = tag.name.toLowerCase();
        if (name == 'manhwa') return l10n.typeManhwa;
        if (name == 'manhua') return l10n.typeManhua;
        if (name == 'manga') return l10n.typeManga;
        if (includeDoujin && (name == 'doujinshi' || name == 'doujin')) {
          return l10n.typeDoujinshi;
        }
      }
      return null;
    }

    switch (content.contentType) {
      case ContentType.manga:
        return l10n.typeManga;
      case ContentType.manhwa:
        return l10n.typeManhwa;
      case ContentType.manhua:
        return l10n.typeManhua;
      case ContentType.artistCG:
        return l10n.typeArtistCg;
      case ContentType.gameCG:
        return l10n.typeGameCg;
      case ContentType.doujinshi:
        return byTag(includeDoujin: false) ?? l10n.typeDoujinshi;
      case ContentType.unknown:
        return byTag(includeDoujin: true) ?? l10n.typeManga;
    }
  }

  Widget _pill(
    String label, {
    required Color background,
    required Color foreground,
    bool bordered = false,
  }) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(DesignTokens.radiusSm),
        border: bordered
            ? Border.all(color: Colors.white.withValues(alpha: 0.15))
            : null,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: DesignTokens.spaceXs,
          vertical: DesignTokens.spaceXs,
        ),
        child: Text(
          label,
          style: TextStyleConst.labelSmall.copyWith(color: foreground),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;
    final coverUrl = content.coverUrl.isNotEmpty
        ? content.coverUrl
        : (content.imageUrls.isNotEmpty ? content.imageUrls.first : '');
    final typeLabel = _typeLabel(l10n, content);
    final radius = BorderRadius.circular(DesignTokens.radiusXl);

    final placeholder = Container(
      color: cs.surfaceContainerHighest,
      child: Center(
        child: Icon(
          Icons.image_outlined,
          size: DesignTokens.space2xl,
          color: cs.onSurfaceVariant.withValues(alpha: 0.4),
        ),
      ),
    );
    final errorWidget = Container(
      color: cs.surfaceContainerHighest,
      child: Center(
        child: Icon(
          Icons.image_not_supported_outlined,
          size: DesignTokens.space2xl,
          color: cs.onSurfaceVariant.withValues(alpha: 0.5),
        ),
      ),
    );

    return Container(
      decoration: BoxDecoration(
        borderRadius: radius,
        border: Border.all(color: cs.outlineVariant),
      ),
      child: Material(
        color: cs.surfaceContainer,
        elevation: DesignTokens.elevationNone,
        borderRadius: radius,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          borderRadius: radius,
          splashColor: cs.primary.withValues(alpha: 0.1),
          highlightColor: cs.surfaceContainerHighest,
          child: AmbientCoverStage(
            coverUrl: coverUrl,
            httpHeaders: httpHeaders,
            blurThumbnails: false,
            placeholder: placeholder,
            errorWidget: errorWidget,
            builder: (context, ambient, foreground) => Stack(
              fit: StackFit.expand,
              children: [
                Positioned.fill(child: ambient),
                Column(
                  children: [
                    Expanded(
                      key: const Key('combinedForegroundStage'),
                      child: Padding(
                        padding: const EdgeInsets.all(DesignTokens.spaceSm),
                        child: Center(child: foreground),
                      ),
                    ),
                    DecoratedBox(
                      key: const Key('combinedFooter'),
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Colors.black.withValues(alpha: 0.65),
                            Colors.black.withValues(alpha: 0.90),
                            Colors.black.withValues(alpha: 0.97),
                          ],
                        ),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(
                          DesignTokens.spaceSm,
                          DesignTokens.spaceSm,
                          DesignTokens.spaceXs,
                          DesignTokens.spaceXs,
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              content.getDisplayTitle(),
                              style: TextStyleConst.label.copyWith(
                                color: Colors.white,
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            if (content.subTitle != null &&
                                content.subTitle!.isNotEmpty) ...[
                              const SizedBox(height: DesignTokens.spaceXs),
                              Text(
                                content.subTitle!,
                                style: TextStyleConst.caption.copyWith(
                                  color: Colors.white.withValues(alpha: 0.7),
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                            const SizedBox(height: DesignTokens.spaceXs),
                            Wrap(
                              spacing: DesignTokens.spaceXs,
                              runSpacing: DesignTokens.spaceXs,
                              children: [
                                _pill(
                                  content.sourceId,
                                  background: Colors.black.withValues(
                                    alpha: 0.85,
                                  ),
                                  foreground: Colors.white,
                                  bordered: true,
                                ),
                                _pill(
                                  typeLabel,
                                  // Primary darkened toward black so
                                  // white text clears AA over bright
                                  // artwork in both themes (Favorites
                                  // _sourcePill precedent).
                                  background: Color.alphaBlend(
                                    Colors.black.withValues(alpha: 0.55),
                                    cs.primary,
                                  ),
                                  foreground: Colors.white,
                                ),
                              ],
                            ),
                          ],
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
  }
}
