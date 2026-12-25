import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nhasixapp/core/constants/colors_const.dart'
    show AppColors, KuronColors;
import 'package:nhasixapp/core/constants/design_tokens.dart';
import 'package:nhasixapp/core/constants/text_style_const.dart';
import 'package:nhasixapp/core/di/service_locator.dart';
import 'package:nhasixapp/core/services/language_service.dart';
import 'package:nhasixapp/core/utils/relative_time_utils.dart';
import 'package:nhasixapp/domain/entities/download_status.dart';
import 'package:nhasixapp/presentation/downloads/state/download_bloc.dart';
import 'package:nhasixapp/presentation/widgets/ambient_cover_stage.dart';
import 'package:nhasixapp/presentation/widgets/animated_status_border_frame.dart';
import 'package:nhasixapp/presentation/widgets/content_list_widget.dart'
    show ContentDownloadCache, ContentReadCache;

// L1 Ambient Hero Shelf (Item #232): contained foreground stage on
// the left over a downscaled ambient backdrop + horizontal scrim,
// title/metadata/actions-free info on the right. Height is
// content-driven (no fixed 160dp).
class MainFeaturedCard extends StatefulWidget {
  const MainFeaturedCard({
    super.key,
    required this.content,
    required this.onTap,
    this.blurThumbnails = false,
    this.isBlacklisted = false,
  });

  final Content content;
  final VoidCallback onTap;
  final bool blurThumbnails;
  final bool isBlacklisted;

  @override
  State<MainFeaturedCard> createState() => _MainFeaturedCardState();
}

class _MainFeaturedCardState extends State<MainFeaturedCard> {
  late Future<bool> _downloadedFuture;
  late Future<bool> _readProgressFuture;
  ContentSourceRegistry? _registry;
  LanguageService? _languageService;
  Map<String, String>? _imageHeaders;

  Content get content => widget.content;

  String get _effectiveCoverUrl => content.coverUrl.isNotEmpty
      ? content.coverUrl
      : (content.imageUrls.isNotEmpty ? content.imageUrls.first : '');

  void _resolveDeps() {
    _registry = getIt.isRegistered<ContentSourceRegistry>()
        ? getIt<ContentSourceRegistry>()
        : null;
    _languageService = getIt.isRegistered<LanguageService>()
        ? getIt<LanguageService>()
        : null;
    final url = _effectiveCoverUrl;
    _imageHeaders = url.isEmpty
        ? null
        : _registry
              ?.getSource(content.sourceId)
              ?.getImageDownloadHeaders(imageUrl: url);
  }

  void _resolveFutures() {
    _downloadedFuture = ContentDownloadCache.isDownloaded(
      content.id,
      sourceId: content.sourceId,
      allowFilesystemFallback: false,
      context: context,
    );
    _readProgressFuture = ContentReadCache.readProgress(content)
        .then((progress) => progress != null && progress > 0);
  }

  @override
  void initState() {
    super.initState();
    _resolveDeps();
    _resolveFutures();
  }

  @override
  void didUpdateWidget(MainFeaturedCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.content.id != widget.content.id ||
        oldWidget.content.sourceId != widget.content.sourceId ||
        oldWidget.content.coverUrl != widget.content.coverUrl ||
        oldWidget.content.imageUrls != widget.content.imageUrls) {
      _resolveDeps();
    }
    if (oldWidget.content.id != widget.content.id ||
        oldWidget.content.sourceId != widget.content.sourceId) {
      _resolveFutures();
    }
  }

  Widget _badge({
    required IconData icon,
    required String label,
    required Color background,
    required Color foreground,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: DesignTokens.spaceXs,
        vertical: DesignTokens.spaceXs,
      ),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(DesignTokens.radiusSm),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            icon,
            size: DesignTokens.spaceSm + DesignTokens.spaceXs,
            color: foreground,
          ),
          const SizedBox(width: DesignTokens.spaceXs),
          Flexible(
            child: Text(
              label,
              style: TextStyleConst.labelSmall.copyWith(color: foreground),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<DownloadBloc, DownloadBlocState>(
      buildWhen: (previous, current) {
        if (previous.runtimeType != current.runtimeType) return true;
        DownloadStatus? entryOf(DownloadBlocState s) {
          if (s is! DownloadLoaded) return null;
          for (final d in s.downloads) {
            if (d.contentId == content.id) return d;
          }
          return null;
        }

        return entryOf(previous) != entryOf(current);
      },
      builder: (context, _) {
        return FutureBuilder<bool>(
          future: _downloadedFuture,
          builder: (context, snapshot) {
            final isDownloaded = snapshot.data ?? false;
            return FutureBuilder<bool>(
              future: _readProgressFuture,
              builder: (context, readSnapshot) {
                final isRead = readSnapshot.data ?? false;
                final theme = Theme.of(context);
                final cs = theme.colorScheme;
                final kuronColors = theme.extension<KuronColors>();
                const downloadBorderColor = AppColors.brandCoral;
                final runningBorderColor = cs.onSurface.withValues(alpha: 0.1);
                final readGoldColor =
                    kuronColors?.readGold ?? AppColors.readGold;
                final hasAnimatedBorder = isRead || isDownloaded;
                final borderColors = isRead && isDownloaded
                    ? <Color>[
                        downloadBorderColor,
                        readGoldColor,
                        downloadBorderColor,
                        runningBorderColor,
                      ]
                    : isRead
                    ? <Color>[readGoldColor]
                    : <Color>[downloadBorderColor];
                final shadowColor = isRead && isDownloaded
                    ? readGoldColor.withValues(alpha: 0.18)
                    : isRead
                    ? readGoldColor.withValues(alpha: 0.25)
                    : downloadBorderColor.withValues(alpha: 0.25);
                final radius = BorderRadius.circular(DesignTokens.radiusXl);
                final timeLabel = RelativeTimeUtils.format(
                  content.uploadDate,
                  context,
                );
                // 128dp stage (was 96): the contained portrait cover
                // reads at hero size instead of a postage stamp.
                const stageWidth =
                    DesignTokens.space3xl * 2 + DesignTokens.space2xl;
                final lang = content.language.toLowerCase().trim();
                final hasLang = lang.isNotEmpty && lang != 'unknown';
                final emoji = hasLang
                    ? _languageService?.flagEmoji(lang)
                    : null;
                final langLabel = hasLang
                    ? (_languageService?.displayName(lang) ?? lang)
                    : content.language;

                final innerCard = Container(
                  decoration: BoxDecoration(
                    borderRadius: radius,
                    border: Border.all(
                      color: hasAnimatedBorder
                          ? Colors.transparent
                          : cs.outlineVariant,
                      width: hasAnimatedBorder ? 0 : 1,
                    ),
                  ),
                  child: Material(
                    color: cs.surfaceContainer,
                    borderRadius: radius,
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: widget.onTap,
                      borderRadius: radius,
                      splashColor: cs.primary.withValues(alpha: 0.1),
                      highlightColor: cs.surfaceContainerHighest,
                      child: AmbientCoverStage(
                        coverUrl: _effectiveCoverUrl,
                        httpHeaders: _imageHeaders,
                        blurThumbnails:
                            widget.blurThumbnails || widget.isBlacklisted,
                        heroTag: 'content-cover-${content.id}',
                        builder: (context, ambient, foreground) => Stack(
                          children: [
                            Positioned.fill(child: ambient),
                            Positioned.fill(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: Alignment.centerLeft,
                                    end: Alignment.centerRight,
                                    stops: const [0, 0.45, 0.75, 1],
                                    colors: [
                                      Colors.black.withValues(alpha: 0.65),
                                      Colors.black.withValues(alpha: 0.88),
                                      Colors.black.withValues(alpha: 0.96),
                                      Colors.black.withValues(alpha: 0.98),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            ConstrainedBox(
                              constraints: const BoxConstraints(
                                minHeight: DesignTokens.space3xl * 2,
                              ),
                              child: IntrinsicHeight(
                                child: Row(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    SizedBox(
                                      width: stageWidth,
                                      child: AspectRatio(
                                        aspectRatio: 2 / 3,
                                        child: Padding(
                                          padding: const EdgeInsets.all(
                                            DesignTokens.spaceSm,
                                          ),
                                          child: Center(child: foreground),
                                        ),
                                      ),
                                    ),
                                    Expanded(
                                      child: Padding(
                                        padding: const EdgeInsets.all(
                                          DesignTokens.spaceMd,
                                        ),
                                        child: Column(
                                          mainAxisSize: MainAxisSize.min,
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              content.getDisplayTitle(),
                                              style: TextStyleConst.contentTitle
                                                  .copyWith(
                                                    color: Colors.white,
                                                  ),
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                            if (content.subTitle != null &&
                                                content
                                                    .subTitle!
                                                    .isNotEmpty) ...[
                                              const SizedBox(
                                                height: DesignTokens.spaceXs,
                                              ),
                                              Text(
                                                content.subTitle!,
                                                style: TextStyleConst.bodySmall
                                                    .copyWith(
                                                      color: Colors.white
                                                          .withValues(
                                                            alpha: 0.7,
                                                          ),
                                                    ),
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ],
                                            if (content.artists.isNotEmpty) ...[
                                              const SizedBox(
                                                height: DesignTokens.spaceXs,
                                              ),
                                              Row(
                                                children: [
                                                  Icon(
                                                    Icons.brush_rounded,
                                                    size: DesignTokens.spaceLg,
                                                    color: Colors.white
                                                        .withValues(
                                                          alpha: 0.85,
                                                        ),
                                                  ),
                                                  const SizedBox(
                                                    width: DesignTokens.spaceXs,
                                                  ),
                                                  Expanded(
                                                    child: Text(
                                                      content.artists
                                                          .take(2)
                                                          .join(', '),
                                                      style: TextStyleConst
                                                          .bodySmall
                                                          .copyWith(
                                                            color: Colors.white
                                                                .withValues(
                                                                  alpha: 0.85,
                                                                ),
                                                          ),
                                                      maxLines: 1,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ],
                                            if (content.tags.isNotEmpty) ...[
                                              const SizedBox(
                                                height: DesignTokens.spaceSm,
                                              ),
                                              Wrap(
                                                spacing: DesignTokens.spaceXs,
                                                runSpacing:
                                                    DesignTokens.spaceXs,
                                                children: content.tags
                                                    .take(3)
                                                    .map(
                                                      (tag) => DecoratedBox(
                                                        decoration: BoxDecoration(
                                                          color: Colors.black
                                                              .withValues(
                                                                alpha: 0.55,
                                                              ),
                                                          borderRadius:
                                                              BorderRadius.circular(
                                                                DesignTokens
                                                                    .radiusSm,
                                                              ),
                                                        ),
                                                        child: Padding(
                                                          padding:
                                                              const EdgeInsets.symmetric(
                                                                horizontal:
                                                                    DesignTokens
                                                                        .spaceXs,
                                                                vertical:
                                                                    DesignTokens
                                                                        .spaceXs,
                                                              ),
                                                          child: Text(
                                                            tag.name,
                                                            style: TextStyleConst
                                                                .labelSmall
                                                                .copyWith(
                                                                  color: Colors
                                                                      .white,
                                                                ),
                                                          ),
                                                        ),
                                                      ),
                                                    )
                                                    .toList(),
                                              ),
                                            ],
                                            if (timeLabel != null) ...[
                                              const SizedBox(
                                                height: DesignTokens.spaceXs,
                                              ),
                                              Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  Icon(
                                                    Icons.schedule,
                                                    size: DesignTokens.spaceMd,
                                                    color: Colors.white
                                                        .withValues(alpha: 0.7),
                                                  ),
                                                  const SizedBox(
                                                    width: DesignTokens.spaceXs,
                                                  ),
                                                  Flexible(
                                                    child: Text(
                                                      timeLabel,
                                                      style: TextStyleConst
                                                          .caption
                                                          .copyWith(
                                                            color: Colors.white
                                                                .withValues(
                                                                  alpha: 0.7,
                                                                ),
                                                          ),
                                                      maxLines: 1,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ],
                                            const SizedBox(
                                              height: DesignTokens.spaceXs,
                                            ),
                                            Text(
                                              '${emoji ?? (hasLang ? lang.substring(0, lang.length >= 2 ? 2 : lang.length).toUpperCase() : '--')} $langLabel',
                                              style: TextStyleConst.caption
                                                  .copyWith(
                                                    color: Colors.white
                                                        .withValues(alpha: 0.7),
                                                  ),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            if (content.pageCount > 0)
                              Positioned(
                                bottom: DesignTokens.spaceSm,
                                left: DesignTokens.spaceSm,
                                child: _badge(
                                  icon: Icons.photo_library_outlined,
                                  label: '${content.pageCount}',
                                  background: Colors.black.withValues(
                                    alpha: 0.7,
                                  ),
                                  foreground: Colors.white,
                                ),
                              ),
                            // Status badges stack vertically on the
                            // foreground stage (top-left): side-by-side
                            // they overlap at stage width, and over the
                            // info column READ would paint over the title.
                            if (isDownloaded || isRead)
                              Positioned(
                                top: DesignTokens.spaceSm,
                                left: DesignTokens.spaceSm,
                                width: stageWidth - DesignTokens.spaceSm * 2,
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    // Capped at stage width minus both
                                    // insets: at large text scales the
                                    // label ellipsizes instead of
                                    // crossing into the title column.
                                    if (isDownloaded)
                                      ConstrainedBox(
                                        constraints: BoxConstraints(
                                          maxWidth:
                                              stageWidth -
                                              DesignTokens.spaceSm * 2,
                                        ),
                                        child: _badge(
                                          icon: Icons.offline_bolt,
                                          label: 'OFFLINE',
                                          background: Color.alphaBlend(
                                            Colors.black.withValues(
                                              alpha: 0.35,
                                            ),
                                            cs.tertiary,
                                          ),
                                          foreground: Colors.white,
                                        ),
                                      ),
                                    if (isDownloaded && isRead)
                                      const SizedBox(
                                        height: DesignTokens.spaceXs,
                                      ),
                                    if (isRead)
                                      ConstrainedBox(
                                        constraints: BoxConstraints(
                                          maxWidth:
                                              stageWidth -
                                              DesignTokens.spaceSm * 2,
                                        ),
                                        child: _badge(
                                          icon: Icons.menu_book_rounded,
                                          label: 'READ',
                                          background: readGoldColor.withValues(
                                            alpha: 0.88,
                                          ),
                                          foreground: Colors.black,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            if (widget.isBlacklisted)
                              Positioned(
                                left: 0,
                                top: 0,
                                bottom: 0,
                                width: stageWidth,
                                child: Container(
                                  color: Colors.black.withValues(alpha: 0.64),
                                  alignment: Alignment.center,
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: DesignTokens.spaceMd,
                                        vertical: DesignTokens.spaceSm,
                                      ),
                                      decoration: BoxDecoration(
                                        color: cs.errorContainer.withValues(
                                          alpha: 0.92,
                                        ),
                                        borderRadius: BorderRadius.circular(
                                          DesignTokens.radiusFull,
                                        ),
                                        border: Border.all(
                                          color: cs.error.withValues(
                                            alpha: 0.35,
                                          ),
                                        ),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            Icons.visibility_off_rounded,
                                            size: DesignTokens.spaceLg,
                                            color: cs.error,
                                          ),
                                          const SizedBox(
                                            width: DesignTokens.spaceXs,
                                          ),
                                          Text(
                                            'BLACKLISTED',
                                            style: TextStyleConst.labelSmall
                                                .copyWith(
                                                  color: cs.onErrorContainer,
                                                ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );

                if (!hasAnimatedBorder) return innerCard;
                return RepaintBoundary(
                  child: AnimatedStatusBorderFrame(
                    colors: borderColors,
                    borderRadius: radius,
                    strokeWidth: 1.2,
                    shadowColor: shadowColor,
                    child: innerCard,
                  ),
                );
              },
            );
          },
        );
      },
    );
  }
}
