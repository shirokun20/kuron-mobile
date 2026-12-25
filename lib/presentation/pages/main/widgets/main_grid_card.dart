import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nhasixapp/core/constants/colors_const.dart' show AppColors;
import 'package:nhasixapp/core/constants/design_tokens.dart';
import 'package:nhasixapp/core/constants/text_style_const.dart';
import 'package:nhasixapp/core/di/service_locator.dart';
import 'package:nhasixapp/core/services/language_service.dart';
import 'package:nhasixapp/core/utils/relative_time_utils.dart';
import 'package:nhasixapp/domain/entities/download_status.dart';
import 'package:nhasixapp/domain/value_objects/source_video_layout.dart';
import 'package:nhasixapp/presentation/downloads/state/download_bloc.dart';
import 'package:nhasixapp/presentation/widgets/ambient_cover_stage.dart';
import 'package:nhasixapp/presentation/widgets/animated_status_border_frame.dart';
import 'package:nhasixapp/presentation/widgets/content_list_widget.dart'
    show ContentDownloadCache, ContentReadCache;

// V1 Ambient Zero-Crop grid card (Item #232): contained foreground
// over a downscaled ambient backdrop, footer band below the stage
// (0dp overlap by construction at any text scale).
class MainGridCard extends StatefulWidget {
  const MainGridCard({
    super.key,
    required this.content,
    required this.onTap,
    this.blurThumbnails = false,
    this.isBlacklisted = false,
    this.videoLayout = SourceVideoLayout.none,
    this.contentSourceRegistry,
  });

  final Content content;
  final VoidCallback onTap;
  final bool blurThumbnails;
  final bool isBlacklisted;
  final SourceVideoLayout videoLayout;
  final ContentSourceRegistry? contentSourceRegistry;

  @override
  State<MainGridCard> createState() => _MainGridCardState();
}

class _MainGridCardState extends State<MainGridCard> {
  late Future<List<bool>> _statusFutures;
  ContentSourceRegistry? _registry;
  LanguageService? _languageService;
  Map<String, String>? _imageHeaders;

  Content get content => widget.content;

  String get _effectiveCoverUrl => content.coverUrl.isNotEmpty
      ? content.coverUrl
      : (content.imageUrls.isNotEmpty ? content.imageUrls.first : '');

  void _resolveHeaders() {
    _registry =
        widget.contentSourceRegistry ??
        (getIt.isRegistered<ContentSourceRegistry>()
            ? getIt<ContentSourceRegistry>()
            : null);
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

  Future<List<bool>> _resolveStatusFutures() {
    final isVideo = widget.videoLayout.isVideo;
    return Future.wait([
      ContentDownloadCache.isDownloaded(
        content.id,
        sourceId: content.sourceId,
        allowFilesystemFallback: false,
        context: context,
      ),
      if (isVideo)
        Future<bool>.value(false)
      else
        ContentReadCache.readProgress(content)
            .then((progress) => progress != null && progress > 0),
    ]);
  }

  @override
  void initState() {
    super.initState();
    _resolveHeaders();
    _statusFutures = _resolveStatusFutures();
  }

  @override
  void didUpdateWidget(MainGridCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.content.id != widget.content.id ||
        oldWidget.content.sourceId != widget.content.sourceId ||
        oldWidget.content.coverUrl != widget.content.coverUrl ||
        oldWidget.content.imageUrls != widget.content.imageUrls ||
        oldWidget.contentSourceRegistry != widget.contentSourceRegistry) {
      _resolveHeaders();
    }
    if (oldWidget.content.id != widget.content.id ||
        oldWidget.content.sourceId != widget.content.sourceId ||
        oldWidget.videoLayout != widget.videoLayout) {
      _statusFutures = _resolveStatusFutures();
    }
  }

  Widget _badge({
    required BuildContext context,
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
          Text(
            label,
            style: TextStyleConst.labelSmall.copyWith(color: foreground),
          ),
        ],
      ),
    );
  }

  Widget _blacklistedOverlay(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Positioned.fill(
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
              color: cs.errorContainer.withValues(alpha: 0.92),
              borderRadius: BorderRadius.circular(DesignTokens.radiusFull),
              border: Border.all(color: cs.error.withValues(alpha: 0.35)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.visibility_off_rounded,
                  size: DesignTokens.spaceLg,
                  color: cs.error,
                ),
                const SizedBox(width: DesignTokens.spaceXs),
                Text(
                  'BLACKLISTED',
                  style: TextStyleConst.labelSmall.copyWith(
                    color: cs.onErrorContainer,
                  ),
                ),
              ],
            ),
          ),
        ),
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
        return FutureBuilder<List<bool>>(
          future: _statusFutures,
          builder: (context, snapshot) {
            final results = snapshot.data;
            final isVideo = widget.videoLayout.isVideo;
            final cardAspectRatio = switch (widget.videoLayout) {
              SourceVideoLayout.poster => 2 / 3,
              SourceVideoLayout.tube => 16 / 9,
              SourceVideoLayout.none => 0.7,
            };
            final isDownloaded =
                results != null && results.length > 1 && results[0];
            final isRead =
                !isVideo && results != null && results.length > 1 && results[1];
            final theme = Theme.of(context);
            final cs = theme.colorScheme;
            const readGoldColor = AppColors.readGold;
            const downloadBorderColor = AppColors.success;
            final runningBorderColor = cs.onSurface.withValues(alpha: 0.1);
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
                ? readGoldColor.withValues(alpha: 0.4)
                : downloadBorderColor.withValues(alpha: 0.4);
            final radius = BorderRadius.circular(DesignTokens.radiusXl);
            final timeLabel = RelativeTimeUtils.format(
              content.uploadDate,
              context,
            );

            final innerCard = AspectRatio(
              aspectRatio: cardAspectRatio,
              child: Container(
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
                        fit: StackFit.expand,
                        children: [
                          Positioned.fill(child: ambient),
                          Column(
                            children: [
                              Expanded(
                                key: const Key('mainGridForegroundStage'),
                                child: Padding(
                                  padding: const EdgeInsets.all(
                                    DesignTokens.spaceSm,
                                  ),
                                  child: Center(child: foreground),
                                ),
                              ),
                              DecoratedBox(
                                key: const Key('mainGridFooter'),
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
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        content.getDisplayTitle(),
                                        style: TextStyleConst.label.copyWith(
                                          color: Colors.white,
                                        ),
                                        // Tube (16/9) cells are short:
                                        // one title line keeps the footer
                                        // inside the cell at 1.5x scale.
                                        maxLines:
                                            widget.videoLayout ==
                                                SourceVideoLayout.tube
                                            ? 1
                                            : 2,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      if (widget.videoLayout !=
                                              SourceVideoLayout.tube &&
                                          content.subTitle != null &&
                                          content.subTitle!.isNotEmpty) ...[
                                        const SizedBox(
                                          height: DesignTokens.spaceXs,
                                        ),
                                        Text(
                                          content.subTitle!,
                                          style: TextStyleConst.caption
                                              .copyWith(
                                                color: Colors.white.withValues(
                                                  alpha: 0.7,
                                                ),
                                              ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ],
                                      const SizedBox(
                                        height: DesignTokens.spaceXs,
                                      ),
                                      Row(
                                        children: [
                                          if (!isVideo &&
                                              content.pageCount > 1) ...[
                                            Icon(
                                              Icons.menu_book,
                                              size: DesignTokens.spaceMd,
                                              color: Colors.white.withValues(
                                                alpha: 0.7,
                                              ),
                                            ),
                                            const SizedBox(
                                              width: DesignTokens.spaceXs,
                                            ),
                                            Text(
                                              '${content.pageCount}',
                                              style: TextStyleConst.caption
                                                  .copyWith(
                                                    color: Colors.white
                                                        .withValues(alpha: 0.7),
                                                  ),
                                            ),
                                            const SizedBox(
                                              width: DesignTokens.spaceSm,
                                            ),
                                          ],
                                          if (content.language.isNotEmpty)
                                            _LanguageFlag(
                                              language: content.language,
                                              service: _languageService,
                                            ),
                                          if (timeLabel != null) ...[
                                            const SizedBox(
                                              width: DesignTokens.spaceSm,
                                            ),
                                            Icon(
                                              Icons.schedule,
                                              size: DesignTokens.spaceMd,
                                              color: Colors.white.withValues(
                                                alpha: 0.7,
                                              ),
                                            ),
                                            const SizedBox(
                                              width: DesignTokens.spaceXs,
                                            ),
                                            Flexible(
                                              child: Text(
                                                timeLabel,
                                                style: TextStyleConst.caption
                                                    .copyWith(
                                                      color: Colors.white
                                                          .withValues(
                                                            alpha: 0.7,
                                                          ),
                                                    ),
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                          if (widget.isBlacklisted)
                            _blacklistedOverlay(context),
                          if (isRead)
                            Positioned(
                              top: DesignTokens.spaceSm,
                              right: DesignTokens.spaceSm,
                              child: _badge(
                                context: context,
                                icon: Icons.menu_book_rounded,
                                label: 'READ',
                                background: readGoldColor.withValues(
                                  alpha: 0.88,
                                ),
                                foreground: Colors.black,
                              ),
                            ),
                          if (isDownloaded)
                            Positioned(
                              top: DesignTokens.spaceSm,
                              left: DesignTokens.spaceSm,
                              child: _badge(
                                context: context,
                                icon: Icons.offline_bolt,
                                label: 'OFFLINE',
                                background: Color.alphaBlend(
                                  Colors.black.withValues(alpha: 0.35),
                                  cs.tertiary,
                                ),
                                foreground: Colors.white,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );

            final card = !hasAnimatedBorder
                ? innerCard
                : AnimatedStatusBorderFrame(
                    colors: borderColors,
                    borderRadius: radius,
                    strokeWidth: 1.2,
                    shadowColor: shadowColor,
                    child: innerCard,
                  );
            return RepaintBoundary(child: card);
          },
        );
      },
    );
  }
}

// Language flag widget — emoji + display name on a black pill: white
// text clears AA (≥9:1 over white artwork) in both themes, unlike the
// primary/onPrimary pair (≤3.7:1). Service injected from card state.
class _LanguageFlag extends StatelessWidget {
  const _LanguageFlag({required this.language, required this.service});
  final String language;
  final LanguageService? service;

  @override
  Widget build(BuildContext context) {
    final lang = language.toLowerCase().trim();
    final emoji = service?.flagEmoji(lang);
    final label = service?.displayName(lang) ?? lang;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: DesignTokens.spaceXs,
        vertical: DesignTokens.spaceXs,
      ),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(DesignTokens.radiusSm),
        border: Border.all(color: Colors.white.withValues(alpha: 0.15)),
      ),
      child: Text(
        emoji != null ? '$emoji $label' : label,
        overflow: TextOverflow.ellipsis,
        style: TextStyleConst.caption.copyWith(color: Colors.white),
      ),
    );
  }
}
