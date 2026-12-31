import 'dart:async';

import 'package:flutter/foundation.dart' show mapEquals;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_special/kuron_special.dart' show WebViewSessionAdapter;
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/core/constants/design_tokens.dart';
import 'package:nhasixapp/core/constants/text_style_const.dart';
import 'package:nhasixapp/core/utils/responsive_grid_delegate.dart';
import 'package:nhasixapp/core/utils/source_config_display_utils.dart';
import 'package:nhasixapp/core/utils/source_shelf_badges.dart';
import 'package:nhasixapp/domain/value_objects/watch_role.dart';
import 'package:nhasixapp/presentation/cubits/combined_home/combined_home_cubit.dart';
import 'package:nhasixapp/presentation/cubits/combined_home/combined_home_state.dart';
import 'package:nhasixapp/presentation/cubits/settings/settings_cubit.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/widgets/ambient_cover_stage.dart';
import 'package:nhasixapp/presentation/widgets/kuron_card_tap_fx.dart';
import 'package:nhasixapp/presentation/widgets/shimmer_loading_widgets.dart';

// Home "Semua" combined grid: renders the [CombinedHomeCubit] feed
// in a responsive grid layout with cover, title, source id, and content type.
class CombinedHomeList extends StatelessWidget {
  const CombinedHomeList({
    super.key,
    this.onContentTap,
    this.remoteConfigService,
    this.sourceRegistry,
  });

  /// Tap passthrough (MainScreen navigates to the detail screen).
  final void Function(Content content)? onContentTap;

  /// Injected services (zero `getIt` lookups inside widgets).
  final RemoteConfigService? remoteConfigService;
  final ContentSourceRegistry? sourceRegistry;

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
    ContentSourceRegistry? registry,
    String sourceId,
    String imageUrl,
  ) {
    if (registry == null || imageUrl.isEmpty) return null;
    return registry
        .getSource(sourceId)
        ?.getImageDownloadHeaders(imageUrl: imageUrl);
  }

  static Map<String, SourceConfigDisplayInfo> _resolveSourceInfos(
    RemoteConfigService? remoteConfig,
    List<Content> contents,
  ) {
    if (contents.isEmpty || remoteConfig == null) {
      return const <String, SourceConfigDisplayInfo>{};
    }
    final infoById = <String, SourceConfigDisplayInfo>{};
    for (final content in contents) {
      final sourceId = content.sourceId;
      if (infoById.containsKey(sourceId)) continue;
      infoById[sourceId] = resolveSourceConfigDisplayInfo(
        remoteConfigService: remoteConfig,
        sourceId: sourceId,
      );
    }
    return infoById;
  }

  Widget _buildGrid(
    BuildContext context,
    CombinedHomeState state, {
    bool overlayLoading = false,
  }) {
    final columns = _getColumnCount(context);
    final sourceInfoById = _resolveSourceInfos(
      remoteConfigService,
      state.contents,
    );
    final registry = sourceRegistry;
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
                    sourceInfo: sourceInfoById[content.sourceId],
                    contentSourceRegistry: registry,
                    headersSeededStream:
                        WebViewSessionAdapter.onImageHeadersSeeded,
                    onTap: onContentTap == null
                        ? null
                        : () => onContentTap!(content),
                    httpHeaders: _getImageHeaders(
                      registry,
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
class CombinedHomeGridCard extends StatefulWidget {
  const CombinedHomeGridCard({
    super.key,
    required this.content,
    this.sourceInfo,
    this.onTap,
    this.httpHeaders,
    this.contentSourceRegistry,
    this.headersSeededStream,
  });

  final Content content;
  final SourceConfigDisplayInfo? sourceInfo;
  final VoidCallback? onTap;

  /// Caller snapshot, used only when no live resolution is possible.
  final Map<String, String>? httpHeaders;

  /// Live registry used to re-resolve bypass headers (CF cookie/UA)
  /// on every rebuild, mirroring `MainGridCard`.
  final ContentSourceRegistry? contentSourceRegistry;

  /// Fired when bypass header seeding completes; the card re-resolves
  /// and rebuilds itself even if its parent never does. Subscribed in
  /// State and cancelled on dispose (no listener leak).
  final Stream<void>? headersSeededStream;

  @override
  State<CombinedHomeGridCard> createState() => _CombinedHomeGridCardState();

  static String resolveContentTypeLabel(
    AppLocalizations l10n,
    Content content,
    SourceConfigDisplayInfo? sourceInfo,
  ) {
    final category = sourceInfo == null
        ? null
        : shelfCategoryFor(
            sourceId: content.sourceId,
            contentMode: sourceInfo.contentMode,
            watchRole: sourceInfo.watchRole,
            videoLayout: sourceInfo.videoLayout,
            contentType: sourceInfo.contentType,
          );
    if (sourceInfo != null &&
        (category == SourceShelfCategory.movie ||
            (sourceInfo.videoLayout?.isVideo ?? false))) {
      return sourceInfo.watchRole == WatchRole.anime
          ? l10n.typeAnime
          : l10n.typeVideo;
    }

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
        final tagLabel = byTag(includeDoujin: false);
        if (tagLabel != null) return tagLabel;
        final declaredType =
            sourceInfo?.contentType?.trim().toLowerCase() ?? '';
        if (declaredType.contains('doujin')) return l10n.typeDoujinshi;
        final hasExplicitSourceMeta =
            sourceInfo != null &&
            (sourceInfo.contentMode != null || sourceInfo.contentType != null);
        if (hasExplicitSourceMeta && category == SourceShelfCategory.komik) {
          return l10n.typeManga;
        }
        return l10n.typeDoujinshi;
      case ContentType.unknown:
        return byTag(includeDoujin: true) ?? l10n.typeManga;
    }
  }
}

class _CombinedHomeGridCardState extends State<CombinedHomeGridCard> {
  Map<String, String>? _resolvedHeaders;
  StreamSubscription<void>? _seedSubscription;

  void _subscribeSeeded() {
    final previous = _seedSubscription;
    if (previous != null) unawaited(previous.cancel());
    _seedSubscription = widget.headersSeededStream?.listen(
      (_) => _onHeadersSeeded(),
    );
  }

  void _onHeadersSeeded() {
    if (!mounted) return;
    final previous = _resolvedHeaders ?? widget.httpHeaders;
    _resolveHeaders();
    final next = _resolvedHeaders ?? widget.httpHeaders;
    if (!mapEquals(previous, next)) setState(() {});
  }

  @override
  void dispose() {
    final subscription = _seedSubscription;
    if (subscription != null) unawaited(subscription.cancel());
    super.dispose();
  }

  String get _coverUrl => widget.content.coverUrl.isNotEmpty
      ? widget.content.coverUrl
      : (widget.content.imageUrls.isNotEmpty
            ? widget.content.imageUrls.first
            : '');

  void _resolveHeaders() {
    final registry = widget.contentSourceRegistry;
    final url = _coverUrl;
    _resolvedHeaders = (registry == null || url.isEmpty)
        ? null
        : registry
              .getSource(widget.content.sourceId)
              ?.getImageDownloadHeaders(imageUrl: url);
  }

  @override
  void initState() {
    super.initState();
    _resolveHeaders();
    _subscribeSeeded();
  }

  @override
  void didUpdateWidget(CombinedHomeGridCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Cheap synchronous cache read — re-resolve on EVERY update like
    // MainGridCard. A card first built before CF/bypass seeding froze
    // headerless forever (global-search rails rarely rebuild), so its
    // cover kept failing 403. AmbientCoverStage already restarts on
    // header changes, so seeded clearance reaches recycled cards.
    // The seed subscription is the only listener held, cancelled in
    // dispose; resubscribe only when the stream instance changes.
    _resolveHeaders();
    if (!identical(oldWidget.headersSeededStream, widget.headersSeededStream)) {
      _subscribeSeeded();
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
    final content = widget.content;
    final cs = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;
    final coverUrl = _coverUrl;
    final typeLabel = CombinedHomeGridCard.resolveContentTypeLabel(
      l10n,
      content,
      widget.sourceInfo,
    );
    final effectiveHeaders = _resolvedHeaders ?? widget.httpHeaders;
    final radius = BorderRadius.circular(DesignTokens.radiusXl);
    final isVideo = widget.sourceInfo?.videoLayout?.isVideo ?? false;
    final durationLabel = isVideo
        ? formatContentDuration(content.duration)
        : null;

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
        child: KuronCardTapFx(
          onTap: widget.onTap,
          borderRadius: radius,
          child: AmbientCoverStage(
            coverUrl: coverUrl,
            httpHeaders: effectiveHeaders,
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
                                if (durationLabel != null)
                                  _pill(
                                    durationLabel,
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
