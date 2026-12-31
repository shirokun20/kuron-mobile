import 'package:kuron_core/kuron_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nhasixapp/core/constants/colors_const.dart';
import 'package:nhasixapp/core/constants/design_tokens.dart';
import 'package:nhasixapp/core/constants/text_style_const.dart';
import 'package:nhasixapp/core/utils/app_animations.dart';
import 'package:nhasixapp/domain/entities/watch_progress.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/detail/state/detail_video_state.dart';
import 'package:nhasixapp/presentation/detail/widgets/detail_info_sections.dart';
import 'package:nhasixapp/presentation/reader/reader_video_chapter.dart';
import 'package:nhasixapp/presentation/widgets/kuro_mascot.dart';
import 'package:nhasixapp/presentation/widgets/progressive_image_widget.dart';

/// One creator name inside a [VideoCreatorRowData]. A null [onTap] means
/// the active source config has no route for this creator role: the UI
/// renders a muted dashed info pill that never dispatches a tap.
class VideoCreatorEntry {
  const VideoCreatorEntry({required this.type, required this.name, this.onTap});

  final String type;
  final String name;
  final VoidCallback? onTap;
}

/// A labeled creator role group (author / artist / studio / uploader)
/// rendered as inline pills (Varian A) above the primary action bar.
class VideoCreatorRowData {
  const VideoCreatorRowData({
    required this.type,
    required this.label,
    required this.entries,
  });

  final String type;
  final String label;
  final List<VideoCreatorEntry> entries;
}

/// Video-focused detail presentation for streaming sources (`poster` / `tube`).
///
/// Reuses the `'content-cover-$contentId'` Hero tag so transitions from Home,
/// Search, Favorites, and History land smoothly without a Hero swap.
class VideoDetailView extends StatelessWidget {
  const VideoDetailView({
    super.key,
    required this.scrollController,
    required this.isOfflineMode,
    required this.content,
    required this.headerImageUrl,
    required this.videoState,
    required this.onBack,
    required this.onGoOnline,
    required this.appBarActions,
    required this.onPlayCta,
    required this.onEpisodeTap,
    required this.onInspectEpisodeServers,
    required this.onToggleEpisodeSort,
    required this.onSelectServerIndex,
    required this.canDownload,
    this.creatorRows = const <VideoCreatorRowData>[],
    this.imageHeaders,
    this.blurOverlay,
    this.blacklistBanner,
    this.isChaptersLoading = false,
    this.chaptersError,
    this.onRetryChapters,
    this.onOpenInBrowser,
    this.onSaveDirectVideo,
    this.onCancelVideoSave,
    this.isSavingVideo = false,
    this.savingProgress,
    this.tagsSection,
    this.relatedSection,
    this.commentsSection,
  });

  final ScrollController scrollController;
  final bool isOfflineMode;
  final Content content;
  final String headerImageUrl;
  final DetailVideoState videoState;
  final Map<String, String>? imageHeaders;
  final Widget? blurOverlay;
  final Widget? blacklistBanner;
  final VoidCallback onBack;
  final VoidCallback onGoOnline;
  final List<Widget> appBarActions;
  final ValueChanged<VideoPrimaryCta> onPlayCta;
  final ValueChanged<Chapter> onEpisodeTap;
  final ValueChanged<Chapter> onInspectEpisodeServers;
  final VoidCallback onToggleEpisodeSort;
  final ValueChanged<int> onSelectServerIndex;
  final bool canDownload;

  /// Inline creator pills (Varian A) rendered above the primary action
  /// bar, directly under the meta chips. Empty renders nothing. Each
  /// entry's `onTap` is null when the active source config cannot route
  /// that creator role, which renders as a non-tappable dashed pill.
  final List<VideoCreatorRowData> creatorRows;
  final bool isChaptersLoading;
  final String? chaptersError;
  final VoidCallback? onRetryChapters;
  final VoidCallback? onOpenInBrowser;
  final ValueChanged<VideoStreamSource>? onSaveDirectVideo;
  final VoidCallback? onCancelVideoSave;
  final bool isSavingVideo;
  final double? savingProgress;
  final Widget? tagsSection;
  final Widget? relatedSection;
  final Widget? commentsSection;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;
    final chapters = content.chapters ?? const <Chapter>[];
    final effectiveCtaChapters = chapters.isNotEmpty
        ? chapters
        : (!isChaptersLoading && chaptersError == null
              ? [
                  Chapter(
                    id: content.id,
                    title: content.title,
                    url: content.url ?? '',
                  ),
                ]
              : const <Chapter>[]);
    final cta = resolveVideoPrimaryCta(
      chapters: effectiveCtaChapters,
      watchEpisodes: videoState.watchEpisodes,
    );
    final displayedEpisodes = sortVideoEpisodes(
      chapters,
      ascending: videoState.episodesAscending,
    );
    final progressByChapter = videoState.progressByChapterId;
    final selectedSources =
        videoState.selectedChapterData?.effectiveVideoSources ??
        const <VideoStreamSource>[];
    final selectedStream =
        selectedSources.isNotEmpty &&
            videoState.selectedServerIndex >= 0 &&
            videoState.selectedServerIndex < selectedSources.length
        ? selectedSources[videoState.selectedServerIndex]
        : (selectedSources.isNotEmpty ? selectedSources.first : null);
    final canSaveDirect =
        canDownload &&
        selectedStream != null &&
        canSaveVideoSource(selectedStream) &&
        onSaveDirectVideo != null;

    return Column(
      children: [
        if (isOfflineMode)
          _OfflineBanner(
            colorScheme: colorScheme,
            l10n: l10n,
            onGoOnline: onGoOnline,
          ),
        Expanded(
          child: CustomScrollView(
            controller: scrollController,
            slivers: [
              _VideoHeroAppBar(
                contentId: content.id,
                headerImageUrl: headerImageUrl,
                imageHeaders: imageHeaders,
                blurOverlay: blurOverlay,
                onBack: onBack,
                appBarActions: appBarActions,
              ),
              SliverLayoutBuilder(
                builder: (context, constraints) {
                  final extra = (constraints.crossAxisExtent - 720) / 2;
                  final horizontal = extra > 16 ? extra : 16.0;
                  return SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      horizontal,
                      DesignTokens.spaceLg,
                      horizontal,
                      DesignTokens.space2xl,
                    ),
                    sliver: SliverList(
                      delegate: SliverChildListDelegate([
                        DetailTitleSection(content: content),
                        const SizedBox(height: DesignTokens.spaceSm),
                        _VideoMetadataChips(
                          content: content,
                          watchEpisodes: videoState.watchEpisodes,
                          selectedEpisodeId: videoState.selectedEpisodeId,
                        ),
                        if (creatorRows.isNotEmpty) ...[
                          const SizedBox(height: DesignTokens.spaceMd),
                          _CreatorPillsBlock(rows: creatorRows),
                        ],
                        if (blacklistBanner != null) ...[
                          const SizedBox(height: DesignTokens.spaceMd),
                          blacklistBanner!,
                        ],
                        const SizedBox(height: DesignTokens.spaceLg),
                        if (cta?.missingHistoryEpisode == true) ...[
                          _MissingHistoryNotice(colorScheme: colorScheme),
                          const SizedBox(height: DesignTokens.spaceMd),
                        ],
                        _VideoPrimaryActionBar(
                          cta: cta,
                          isChaptersLoading: isChaptersLoading,
                          chaptersError: chaptersError,
                          canSaveDirect: canSaveDirect,
                          selectedStream: selectedStream,
                          isSavingVideo: isSavingVideo,
                          savingProgress: savingProgress,
                          onPlayCta: onPlayCta,
                          onRetryChapters: onRetryChapters,
                          onOpenInBrowser: onOpenInBrowser,
                          onSaveDirectVideo: onSaveDirectVideo,
                          onCancelVideoSave: onCancelVideoSave,
                        ),
                        if (videoState.isResolvingEpisode) ...[
                          const SizedBox(height: DesignTokens.spaceMd),
                          LinearProgressIndicator(
                            borderRadius: BorderRadius.circular(
                              DesignTokens.radiusFull,
                            ),
                          ),
                        ],
                        if (videoState.episodeResolveError != null) ...[
                          const SizedBox(height: DesignTokens.spaceMd),
                          _EpisodeResolveErrorCard(
                            message: videoState.episodeResolveError!,
                            onOpenInBrowser: onOpenInBrowser,
                          ),
                        ],
                        if (selectedSources.length > 1) ...[
                          const SizedBox(height: DesignTokens.spaceLg),
                          _ServerQualityPicker(
                            sources: selectedSources,
                            selectedIndex: videoState.selectedServerIndex,
                            onSelected: onSelectServerIndex,
                          ),
                        ],
                        if ((content.subTitle ?? '').trim().isNotEmpty) ...[
                          const SizedBox(height: DesignTokens.spaceLg),
                          DetailSynopsisSection(text: content.subTitle!.trim()),
                        ],
                        if (displayedEpisodes.isNotEmpty) ...[
                          const SizedBox(height: DesignTokens.spaceXl),
                          _EpisodeSelectorSection(
                            episodes: displayedEpisodes,
                            episodesAscending: videoState.episodesAscending,
                            selectedEpisodeId: videoState.selectedEpisodeId,
                            progressByChapter: progressByChapter,
                            onToggleSort: onToggleEpisodeSort,
                            onEpisodeTap: onEpisodeTap,
                            onInspectServers: onInspectEpisodeServers,
                          ),
                        ],
                        if (tagsSection != null) ...[
                          const SizedBox(height: DesignTokens.spaceXl),
                          tagsSection!,
                        ],
                        if (relatedSection != null) ...[
                          const SizedBox(height: DesignTokens.spaceXl),
                          relatedSection!,
                        ],
                        if (commentsSection != null) ...[
                          const SizedBox(height: DesignTokens.spaceXl),
                          commentsSection!,
                        ],
                      ]),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Video loading shell preserving the `'content-cover-$contentId'` Hero tag
/// during `DetailLoading`.
class VideoDetailLoadingView extends StatelessWidget {
  const VideoDetailLoadingView({
    super.key,
    required this.scrollController,
    required this.isOfflineMode,
    required this.contentId,
    required this.headerImageUrl,
    required this.onBack,
    required this.onGoOnline,
    required this.appBarActions,
    this.imageHeaders,
    this.blurOverlay,
  });

  final ScrollController scrollController;
  final bool isOfflineMode;
  final String contentId;
  final String headerImageUrl;
  final Map<String, String>? imageHeaders;
  final Widget? blurOverlay;
  final VoidCallback onBack;
  final VoidCallback onGoOnline;
  final List<Widget> appBarActions;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;

    Widget shimmerBar(double height, double width) => Container(
      height: height,
      width: width,
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(DesignTokens.radiusMd),
      ),
    );

    return Column(
      children: [
        if (isOfflineMode)
          _OfflineBanner(
            colorScheme: colorScheme,
            l10n: l10n,
            onGoOnline: onGoOnline,
          ),
        Expanded(
          child: CustomScrollView(
            controller: scrollController,
            slivers: [
              _VideoHeroAppBar(
                contentId: contentId,
                headerImageUrl: headerImageUrl,
                imageHeaders: imageHeaders,
                blurOverlay: blurOverlay,
                onBack: onBack,
                appBarActions: appBarActions,
              ),
              SliverPadding(
                padding: const EdgeInsets.all(DesignTokens.spaceLg),
                sliver: SliverList(
                  delegate: SliverChildListDelegate([
                    shimmerBar(28, 240),
                    const SizedBox(height: DesignTokens.spaceMd),
                    shimmerBar(18, 160),
                    const SizedBox(height: DesignTokens.spaceLg),
                    shimmerBar(48, double.infinity),
                    const SizedBox(height: DesignTokens.spaceLg),
                    shimmerBar(56, double.infinity),
                    const SizedBox(height: DesignTokens.spaceSm),
                    shimmerBar(56, double.infinity),
                  ]),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _OfflineBanner extends StatelessWidget {
  const _OfflineBanner({
    required this.colorScheme,
    required this.l10n,
    required this.onGoOnline,
  });

  final ColorScheme colorScheme;
  final AppLocalizations l10n;
  final VoidCallback onGoOnline;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      color: colorScheme.secondaryContainer,
      child: Row(
        children: [
          Icon(
            Icons.wifi_off,
            color: colorScheme.onSecondaryContainer,
            size: 16,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              l10n.youAreOffline,
              style: TextStyleConst.bodySmall.copyWith(
                color: colorScheme.onSecondaryContainer,
              ),
            ),
          ),
          TextButton(
            onPressed: onGoOnline,
            child: Text(
              l10n.goOnline,
              style: TextStyleConst.labelMedium.copyWith(
                color: colorScheme.onSecondaryContainer,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _VideoHeroAppBar extends StatelessWidget {
  const _VideoHeroAppBar({
    required this.contentId,
    required this.headerImageUrl,
    required this.onBack,
    required this.appBarActions,
    this.imageHeaders,
    this.blurOverlay,
  });

  final String contentId;
  final String headerImageUrl;
  final Map<String, String>? imageHeaders;
  final Widget? blurOverlay;
  final VoidCallback onBack;
  final List<Widget> appBarActions;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return SliverAppBar(
      expandedHeight: 196,
      pinned: true,
      backgroundColor: colorScheme.surface,
      leading: IconButton(
        icon: Icon(Icons.arrow_back, color: colorScheme.onSurface),
        onPressed: onBack,
      ),
      actions: appBarActions,
      flexibleSpace: FlexibleSpaceBar(
        background: Stack(
          fit: StackFit.expand,
          children: [
            AppHeroHelper.createImageHero(
              tag: 'content-cover-$contentId',
              image: ProgressiveImageWidget(
                networkUrl: headerImageUrl,
                contentId: contentId,
                isThumbnail: false,
                width: double.infinity,
                height: double.infinity,
                fit: BoxFit.cover,
                memCacheWidth: 800,
                memCacheHeight: 1200,
                httpHeaders: imageHeaders,
                placeholder: const KuroThumbPlaceholder(),
                errorWidget: Container(
                  color: colorScheme.surfaceContainer,
                  child: Center(
                    child: Icon(
                      Icons.movie_outlined,
                      size: 64,
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ),
            ?blurOverlay,
            Container(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.black.withValues(alpha: 0.25),
                    Colors.transparent,
                    colorScheme.surface.withValues(alpha: 0.72),
                    colorScheme.surface,
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _VideoMetadataChips extends StatelessWidget {
  const _VideoMetadataChips({
    required this.content,
    required this.watchEpisodes,
    required this.selectedEpisodeId,
  });

  final Content content;
  final List<WatchProgress> watchEpisodes;
  final String? selectedEpisodeId;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final chips = <Widget>[];

    Widget buildChip(IconData icon, String label) {
      return Container(
        padding: const EdgeInsets.symmetric(
          horizontal: DesignTokens.spaceMd,
          vertical: DesignTokens.spaceXs + 2,
        ),
        decoration: BoxDecoration(
          color: colorScheme.surfaceContainer,
          borderRadius: BorderRadius.circular(DesignTokens.radiusFull),
          border: Border.all(color: colorScheme.outlineVariant),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: colorScheme.onSurfaceVariant),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyleConst.labelSmall.copyWith(
                color: colorScheme.onSurface,
              ),
            ),
          ],
        ),
      );
    }

    final l10n = AppLocalizations.of(context)!;
    final source = content.sourceId.trim();
    if (source.isNotEmpty) {
      chips.add(buildChip(Icons.dns_rounded, source));
    }

    final status = content.status.name.trim();
    if (status.isNotEmpty && status.toLowerCase() != 'unknown') {
      chips.add(buildChip(Icons.info_outline_rounded, status));
    }

    // Duration: config-mapped content runtime first, then the selected
    // episode's watch-progress snapshot.
    final durationMs = _resolveChipDurationMs(
      watchEpisodes: watchEpisodes,
      selectedEpisodeId: selectedEpisodeId,
    );
    final durationLabel =
        formatContentDuration(content.duration) ??
        (durationMs != null && durationMs > 0
            ? formatWatchDuration(durationMs)
            : null);
    if (durationLabel != null) {
      chips.add(buildChip(Icons.schedule_rounded, durationLabel));
    }

    // Upload date (yyyy-MM-dd), mirroring the manga metadata guard:
    // epoch placeholders and far-future dates are unknown, not shown.
    final upload = content.uploadDate;
    final now = DateTime.now();
    if (upload.year > 1971 &&
        !upload.isAfter(now.add(const Duration(days: 1)))) {
      final mm = upload.month.toString().padLeft(2, '0');
      final dd = upload.day.toString().padLeft(2, '0');
      chips.add(
        buildChip(Icons.calendar_today_rounded, '${upload.year}-$mm-$dd'),
      );
    }

    final episodeCount = (content.chapters?.length ?? 0) > 0
        ? content.chapters!.length
        : (content.totalChapters ?? 0);
    if (episodeCount > 0) {
      chips.add(
        buildChip(
          Icons.play_circle_outline_rounded,
          l10n.episodesCount(episodeCount),
        ),
      );
    }

    if (chips.isEmpty) return const SizedBox.shrink();
    return Wrap(
      spacing: DesignTokens.spaceSm,
      runSpacing: DesignTokens.spaceSm,
      children: chips,
    );
  }
}

/// Positive duration snapshot for the chips row, preferring the selected
/// episode. Null when no snapshot carries a positive duration.
int? _resolveChipDurationMs({
  required List<WatchProgress> watchEpisodes,
  required String? selectedEpisodeId,
}) {
  if (selectedEpisodeId != null) {
    for (final wp in watchEpisodes) {
      if (wp.chapterId == selectedEpisodeId && (wp.durationMs ?? 0) > 0) {
        return wp.durationMs;
      }
    }
  }
  for (final wp in watchEpisodes) {
    if ((wp.durationMs ?? 0) > 0) return wp.durationMs;
  }
  return null;
}

/// Inline creator pills (Varian A): one pill per creator entry in a
/// compact [Wrap] directly under the meta chips. Each pill carries a
/// role micro-label plus the creator name; routed entries are tappable
/// with a trailing chevron, unrouted entries (`onTap == null`) are
/// dashed muted pills with no tap surface.
class _CreatorPillsBlock extends StatelessWidget {
  const _CreatorPillsBlock({required this.rows});

  final List<VideoCreatorRowData> rows;

  @override
  Widget build(BuildContext context) {
    if (rows.isEmpty) return const SizedBox.shrink();
    return Wrap(
      spacing: DesignTokens.spaceSm,
      runSpacing: DesignTokens.spaceSm,
      children: [
        for (final row in rows)
          for (final entry in row.entries)
            _CreatorPill(entry: entry, roleLabel: row.label),
      ],
    );
  }
}

class _CreatorPill extends StatelessWidget {
  const _CreatorPill({required this.entry, required this.roleLabel});

  final VideoCreatorEntry entry;
  final String roleLabel;

  /// Note themes are strict monochrome: their [KuronColors.readGold]
  /// is an achromatic grey, unlike the saturated gold of every other
  /// theme. Detected here so hardcoded brand hues (Uploader green)
  /// never leak into Note mode.
  bool _isNoteTheme(BuildContext context) {
    final gold = Theme.of(context).extension<KuronColors>()?.readGold;
    return gold != null && gold.r == gold.g && gold.g == gold.b;
  }

  /// Role accent (Varian A): Author gold, Artist coral accent, Studio
  /// subtle warm tertiary, Uploader soft muted green. In Note themes
  /// the Uploader accent collapses to neutral `onSurfaceVariant`.
  Color _roleAccent(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    if (_isNoteTheme(context) &&
        (entry.type.toLowerCase() == 'uploader' ||
            entry.type.toLowerCase() == 'author')) {
      return colorScheme.onSurfaceVariant;
    }
    return switch (entry.type.toLowerCase()) {
      'author' =>
        Theme.of(context).extension<KuronColors>()?.readGold ??
            AppColors.readGold,
      'artist' => colorScheme.primary,
      'studio' => colorScheme.tertiary,
      'uploader' => AppColors.success,
      _ => colorScheme.onSurfaceVariant,
    };
  }

  /// Readable routed role-label color. The raw accents (light gold /
  /// success green / coral) sit at ~2-3.5:1 on the light cream pill
  /// fill, so light themes use darkened variants (≥4.8:1 on
  /// `lightCard`); dark Studio tertiary is lifted to warm secondary;
  /// Note themes collapse to `onSurface` (strict monochrome, ≥4.5:1).
  Color _roleLabelColor(BuildContext context, Color accent) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    if (_isNoteTheme(context)) return colorScheme.onSurface;
    if (theme.colorScheme.brightness == Brightness.light) {
      return switch (entry.type.toLowerCase()) {
        'author' => const Color(0xFF86640F),
        'artist' => const Color(0xFFA84A43),
        'studio' => const Color(0xFF95553A),
        'uploader' => const Color(0xFF3E6B4C),
        _ => accent,
      };
    }
    if (entry.type.toLowerCase() == 'studio') return AppColors.warm;
    return accent;
  }

  /// Readable text color for unrouted (dashed, inert) pills. Full
  /// `onSurfaceVariant` reads ~4.3:1 in light themes, so light blends
  /// it toward `onSurface`; Note collapses to `onSurface`.
  Color _unroutedTextColor(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    if (_isNoteTheme(context)) return colorScheme.onSurface;
    if (colorScheme.brightness == Brightness.light) {
      return Color.lerp(
        colorScheme.onSurfaceVariant,
        colorScheme.onSurface,
        0.4,
      )!;
    }
    return colorScheme.onSurfaceVariant;
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final routed = entry.onTap != null;
    final accent = _roleAccent(context);
    final key = ValueKey('video-creator-${entry.type}-${entry.name}');
    final label = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          roleLabel.toUpperCase(),
          style: TextStyleConst.labelSmall.copyWith(
            fontSize: 10,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.4,
            color: routed
                ? _roleLabelColor(context, accent)
                : _unroutedTextColor(context),
          ),
          maxLines: 1,
        ),
        const SizedBox(width: DesignTokens.spaceXs + 1),
        Flexible(
          child: Text(
            entry.name,
            style: TextStyleConst.labelSmall.copyWith(
              fontWeight: FontWeight.w600,
              color: routed
                  ? colorScheme.onSurface
                  : _unroutedTextColor(context),
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (routed) ...[
          const SizedBox(width: DesignTokens.spaceXs),
          Icon(
            Icons.chevron_right_rounded,
            size: 14,
            color: colorScheme.onSurfaceVariant,
          ),
        ],
      ],
    );
    final padding = const EdgeInsets.symmetric(
      horizontal: DesignTokens.spaceMd,
      vertical: DesignTokens.spaceXs + 2,
    );
    if (routed) {
      return Material(
        key: key,
        color: Colors.transparent,
        child: InkWell(
          onTap: entry.onTap,
          borderRadius: BorderRadius.circular(DesignTokens.radiusFull),
          child: Container(
            padding: padding,
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainer,
              borderRadius: BorderRadius.circular(DesignTokens.radiusFull),
              border: Border.all(color: accent.withValues(alpha: 0.45)),
            ),
            child: label,
          ),
        ),
      );
    }
    return CustomPaint(
      key: key,
      foregroundPainter: _DashedRoundedBorderPainter(
        color: colorScheme.outline.withValues(alpha: 0.55),
      ),
      child: Container(
        padding: padding,
        decoration: BoxDecoration(
          color: colorScheme.surfaceContainer.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(DesignTokens.radiusFull),
        ),
        child: label,
      ),
    );
  }
}

/// Dashed rounded-rect stroke for non-tappable creator pills. The dash
/// walk is bounded by the path length (6px dash + 4px gap steps).
class _DashedRoundedBorderPainter extends CustomPainter {
  _DashedRoundedBorderPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    final path = Path()
      ..addRRect(
        RRect.fromRectAndRadius(
          rect.inflate(0.5),
          Radius.circular(size.height / 2),
        ),
      );
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    for (final metric in path.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        final segmentLength = (metric.length - distance).clamp(0.0, 6.0);
        canvas.drawPath(
          metric.extractPath(distance, distance + segmentLength),
          paint,
        );
        distance += 10;
      }
    }
  }

  @override
  bool shouldRepaint(_DashedRoundedBorderPainter oldDelegate) =>
      oldDelegate.color != color;
}

class _MissingHistoryNotice extends StatelessWidget {
  const _MissingHistoryNotice({required this.colorScheme});

  final ColorScheme colorScheme;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(DesignTokens.spaceMd),
      decoration: BoxDecoration(
        color: colorScheme.secondaryContainer.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(DesignTokens.radiusLg),
        border: Border.all(color: colorScheme.outlineVariant),
      ),
      child: Row(
        children: [
          Icon(
            Icons.history_toggle_off_rounded,
            size: 18,
            color: colorScheme.onSecondaryContainer,
          ),
          const SizedBox(width: DesignTokens.spaceSm),
          Expanded(
            child: Text(
              'Previously watched episode is no longer in this list. Pick an available episode below.',
              style: TextStyleConst.bodySmall.copyWith(
                color: colorScheme.onSecondaryContainer,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _VideoPrimaryActionBar extends StatelessWidget {
  const _VideoPrimaryActionBar({
    required this.cta,
    required this.isChaptersLoading,
    required this.chaptersError,
    required this.canSaveDirect,
    required this.selectedStream,
    required this.isSavingVideo,
    required this.savingProgress,
    required this.onPlayCta,
    this.onRetryChapters,
    this.onOpenInBrowser,
    this.onSaveDirectVideo,
    this.onCancelVideoSave,
  });

  final VideoPrimaryCta? cta;
  final bool isChaptersLoading;
  final String? chaptersError;
  final bool canSaveDirect;
  final VideoStreamSource? selectedStream;
  final bool isSavingVideo;
  final double? savingProgress;
  final ValueChanged<VideoPrimaryCta> onPlayCta;
  final VoidCallback? onRetryChapters;
  final VoidCallback? onOpenInBrowser;
  final ValueChanged<VideoStreamSource>? onSaveDirectVideo;
  final VoidCallback? onCancelVideoSave;

  String _ctaLabel(VideoPrimaryCta target) {
    switch (target.mode) {
      case VideoCtaMode.resume:
        return 'Resume ${target.chapter.title} · ${formatWatchDuration(target.positionMs)}';
      case VideoCtaMode.nextEpisode:
        return 'Next: ${target.chapter.title}';
      case VideoCtaMode.playAgain:
        return 'Play Again';
      case VideoCtaMode.watchNow:
        return 'Watch Now';
    }
  }

  IconData _ctaIcon(VideoPrimaryCta target) {
    switch (target.mode) {
      case VideoCtaMode.resume:
        return Icons.play_arrow_rounded;
      case VideoCtaMode.nextEpisode:
        return Icons.skip_next_rounded;
      case VideoCtaMode.playAgain:
        return Icons.replay_rounded;
      case VideoCtaMode.watchNow:
        return Icons.play_arrow_rounded;
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;
    final activeCta = cta;

    if (activeCta == null) {
      if (isChaptersLoading) {
        return const SizedBox(
          height: 48,
          child: Center(child: LinearProgressIndicator()),
        );
      }
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(DesignTokens.spaceMd),
        decoration: BoxDecoration(
          color: colorScheme.surfaceContainer,
          borderRadius: BorderRadius.circular(DesignTokens.radiusLg),
          border: Border.all(color: colorScheme.outlineVariant),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              chaptersError ?? l10n.noChaptersFound,
              style: TextStyleConst.bodyMedium.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: DesignTokens.spaceSm),
            Wrap(
              spacing: DesignTokens.spaceSm,
              children: [
                if (onRetryChapters != null)
                  OutlinedButton.icon(
                    onPressed: onRetryChapters,
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: Text(l10n.retry),
                  ),
                if (onOpenInBrowser != null)
                  OutlinedButton.icon(
                    onPressed: onOpenInBrowser,
                    icon: const Icon(Icons.open_in_browser_rounded, size: 18),
                    label: Text(l10n.openInBrowser),
                  ),
              ],
            ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: FilledButton.icon(
                onPressed: () => onPlayCta(activeCta),
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(DesignTokens.radiusLg),
                  ),
                ),
                icon: Icon(_ctaIcon(activeCta)),
                label: Text(
                  _ctaLabel(activeCta),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
            if (canSaveDirect && selectedStream != null) ...[
              const SizedBox(width: DesignTokens.spaceSm),
              OutlinedButton.icon(
                onPressed: isSavingVideo
                    ? onCancelVideoSave
                    : () => onSaveDirectVideo?.call(selectedStream!),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 48),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(DesignTokens.radiusLg),
                  ),
                ),
                icon: isSavingVideo
                    ? SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          value: savingProgress,
                        ),
                      )
                    : const Icon(Icons.download_rounded, size: 20),
                label: Text(
                  onCancelVideoSave == null ? l10n.download : l10n.cancel,
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }
}

class _EpisodeResolveErrorCard extends StatelessWidget {
  const _EpisodeResolveErrorCard({required this.message, this.onOpenInBrowser});

  final String message;
  final VoidCallback? onOpenInBrowser;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(DesignTokens.spaceMd),
      decoration: BoxDecoration(
        color: colorScheme.errorContainer.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(DesignTokens.radiusLg),
        border: Border.all(color: colorScheme.error.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded, color: colorScheme.error, size: 20),
          const SizedBox(width: DesignTokens.spaceSm),
          Expanded(
            child: Text(
              message,
              style: TextStyleConst.bodySmall.copyWith(
                color: colorScheme.onErrorContainer,
              ),
            ),
          ),
          if (onOpenInBrowser != null)
            TextButton(
              onPressed: onOpenInBrowser,
              child: Text(l10n.openInBrowser),
            ),
        ],
      ),
    );
  }
}

class _ServerQualityPicker extends StatelessWidget {
  const _ServerQualityPicker({
    required this.sources,
    required this.selectedIndex,
    required this.onSelected,
  });

  final List<VideoStreamSource> sources;
  final int selectedIndex;
  final ValueChanged<int> onSelected;

  String _labelForSource(VideoStreamSource source) {
    final label = source.label.trim();
    if (label.isNotEmpty) return label;
    return source.id;
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l10n.readerVideoSources,
          style: TextStyleConst.labelLarge.copyWith(
            color: colorScheme.onSurface,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: DesignTokens.spaceSm),
        Wrap(
          spacing: DesignTokens.spaceSm,
          runSpacing: DesignTokens.spaceSm,
          children: [
            for (var i = 0; i < sources.length; i++)
              ChoiceChip(
                selected: i == selectedIndex,
                label: Text(_labelForSource(sources[i])),
                onSelected: (_) => onSelected(i),
              ),
          ],
        ),
      ],
    );
  }
}

class _EpisodeSelectorSection extends StatelessWidget {
  const _EpisodeSelectorSection({
    required this.episodes,
    required this.episodesAscending,
    required this.selectedEpisodeId,
    required this.progressByChapter,
    required this.onToggleSort,
    required this.onEpisodeTap,
    required this.onInspectServers,
  });

  final List<Chapter> episodes;
  final bool episodesAscending;
  final String? selectedEpisodeId;
  final Map<String, WatchProgress> progressByChapter;
  final VoidCallback onToggleSort;
  final ValueChanged<Chapter> onEpisodeTap;
  final ValueChanged<Chapter> onInspectServers;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Episodes (${episodes.length})',
                style: TextStyleConst.headingSmall.copyWith(
                  color: colorScheme.onSurface,
                ),
              ),
            ),
            TextButton.icon(
              onPressed: onToggleSort,
              icon: const Icon(Icons.swap_vert_rounded, size: 18),
              label: Text(episodesAscending ? 'Asc' : 'Desc'),
            ),
          ],
        ),
        const SizedBox(height: DesignTokens.spaceSm),
        ListView.separated(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: episodes.length,
          separatorBuilder: (_, _) =>
              const SizedBox(height: DesignTokens.spaceSm),
          itemBuilder: (context, index) {
            final episode = episodes[index];
            final progress = progressByChapter[episode.id];
            final isSelected = episode.id == selectedEpisodeId;
            final hasDuration =
                progress?.durationMs != null && progress!.durationMs! > 0;

            return Material(
              color: isSelected
                  ? colorScheme.primaryContainer.withValues(alpha: 0.35)
                  : colorScheme.surfaceContainer,
              borderRadius: BorderRadius.circular(DesignTokens.radiusLg),
              child: InkWell(
                borderRadius: BorderRadius.circular(DesignTokens.radiusLg),
                onTap: () => onEpisodeTap(episode),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: DesignTokens.spaceMd,
                    vertical: DesignTokens.spaceMd,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(DesignTokens.radiusLg),
                    border: Border.all(
                      color: isSelected
                          ? colorScheme.primary.withValues(alpha: 0.6)
                          : colorScheme.outlineVariant,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            progress?.isCompleted == true
                                ? Icons.check_circle_rounded
                                : Icons.play_circle_outline_rounded,
                            size: 20,
                            color: progress?.isCompleted == true
                                ? colorScheme.primary
                                : colorScheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: DesignTokens.spaceMd),
                          Expanded(
                            child: Text(
                              episode.title,
                              style: TextStyleConst.bodyMedium.copyWith(
                                color: colorScheme.onSurface,
                                fontWeight: isSelected
                                    ? FontWeight.w600
                                    : FontWeight.w500,
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (progress != null && progress.positionMs > 0) ...[
                            const SizedBox(width: DesignTokens.spaceSm),
                            Text(
                              formatWatchDuration(progress.positionMs),
                              style: TextStyleConst.labelSmall.copyWith(
                                color: colorScheme.primary,
                              ),
                            ),
                          ],
                          IconButton(
                            tooltip: 'Select server / quality',
                            icon: Icon(
                              Icons.tune_rounded,
                              size: 18,
                              color: colorScheme.onSurfaceVariant,
                            ),
                            onPressed: () => onInspectServers(episode),
                          ),
                        ],
                      ),
                      if (progress != null &&
                          hasDuration &&
                          !progress.isCompleted &&
                          progress.positionMs > 0) ...[
                        const SizedBox(height: DesignTokens.spaceSm),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(
                            DesignTokens.radiusFull,
                          ),
                          child: LinearProgressIndicator(
                            value: progress.progressRatio,
                            minHeight: 3,
                            backgroundColor:
                                colorScheme.surfaceContainerHighest,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}
