import 'package:kuron_core/kuron_core.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/constants/design_tokens.dart';
import '../../../../core/constants/text_style_const.dart';
import '../../../../core/services/favorite_cover_store.dart';
import '../../../../l10n/app_localizations.dart';
import '../../../widgets/highlighted_text_widget.dart';
import 'favorite_cover_stage.dart';

/// Shared card shell: flat surface, 1px hairline border (primary 2px
/// when selected), InkWell clipped to the card radius.
Widget _cardShell({
  required BuildContext context,
  required bool isSelected,
  required VoidCallback onTap,
  required VoidCallback onLongPress,
  required Widget child,
}) {
  final cs = Theme.of(context).colorScheme;
  final radius = BorderRadius.circular(DesignTokens.radiusXl);
  return Container(
    decoration: BoxDecoration(
      borderRadius: radius,
      border: Border.all(
        color: isSelected ? cs.primary : cs.outlineVariant,
        width: isSelected ? 2 : 1,
      ),
    ),
    child: Material(
      color: cs.surfaceContainer,
      borderRadius: radius,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        borderRadius: radius,
        splashColor: cs.primary.withValues(alpha: 0.1),
        highlightColor: cs.surfaceContainerHighest,
        child: child,
      ),
    ),
  );
}

Widget _sourcePill(BuildContext context, String sourceId, Color sourceColor) {
  // Darken the source color under the white label so pill text stays
  // AA-legible over bright artwork in both themes.
  final pillColor = Color.alphaBlend(
    Colors.black.withValues(alpha: 0.65),
    sourceColor,
  );
  return DecoratedBox(
    decoration: BoxDecoration(
      color: pillColor,
      borderRadius: BorderRadius.circular(DesignTokens.radiusSm),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: DesignTokens.spaceXs,
        vertical: DesignTokens.spaceXs,
      ),
      child: Text(
        sourceId.toUpperCase(),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyleConst.overline.copyWith(color: Colors.white),
      ),
    ),
  );
}

/// Folder / remove actions. Material [IconButton]s keep the >=48dp
/// tap target and localized tooltip; hidden while selecting so a
/// stray tap cannot unfavorite mid-batch.
Widget _cardActionRow(
  BuildContext context, {
  required String sourceId,
  required Color sourceColor,
  required bool showActions,
  required VoidCallback onFolderTap,
  required VoidCallback onRemoveTap,
}) {
  final cs = Theme.of(context).colorScheme;
  final l10n = AppLocalizations.of(context)!;
  // M3 IconButton renders 40dp; enforce the >=48dp tap target.
  final buttonStyle = IconButton.styleFrom(
    minimumSize: const Size(DesignTokens.space3xl, DesignTokens.space3xl),
  );
  return Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      // Flexible so a long source id ellipsizes inside the pill
      // instead of overflowing narrow grid cells; the 48dp action
      // buttons always keep their full tap target.
      Flexible(
        child: Align(
          alignment: Alignment.centerLeft,
          child: _sourcePill(context, sourceId, sourceColor),
        ),
      ),
      if (showActions) ...[
        IconButton(
          icon: const Icon(Icons.folder_special_outlined),
          color: Colors.white,
          style: buttonStyle,
          tooltip: l10n.collections,
          onPressed: onFolderTap,
        ),
        IconButton(
          icon: const Icon(Icons.favorite),
          color: cs.error,
          style: buttonStyle,
          tooltip: l10n.removeFavorite,
          onPressed: onRemoveTap,
        ),
      ],
    ],
  );
}

Widget _selectionBadge(BuildContext context, bool isSelected) {
  final cs = Theme.of(context).colorScheme;
  return Positioned(
    top: DesignTokens.spaceSm,
    right: DesignTokens.spaceSm,
    child: Container(
      decoration: BoxDecoration(
        color: isSelected ? cs.primary : cs.surface.withValues(alpha: 0.8),
        shape: BoxShape.circle,
      ),
      child: Icon(
        isSelected ? Icons.check_circle : Icons.circle_outlined,
        color: isSelected ? cs.onPrimary : cs.onSurfaceVariant,
        size: DesignTokens.spaceXl,
      ),
    ),
  );
}

/// V1 Ambient Poster grid card: uncropped cover over a downscaled
/// ambient backdrop with a dark bottom scrim (legible in both themes).
class FavoriteAmbientGridCard extends StatelessWidget {
  const FavoriteAmbientGridCard({
    super.key,
    required this.contentId,
    required this.sourceId,
    required this.title,
    required this.coverUrl,
    required this.searchQuery,
    required this.blurThumbnails,
    required this.isSelected,
    required this.isSelectionMode,
    required this.sourceColor,
    required this.onTap,
    required this.onLongPress,
    required this.onFolderTap,
    required this.onRemoveTap,
    this.coverStore,
    this.registry,
  });

  final String contentId;
  final String? sourceId;
  final String title;
  final String coverUrl;
  final String searchQuery;
  final bool blurThumbnails;
  final bool isSelected;
  final bool isSelectionMode;
  final Color sourceColor;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final VoidCallback onFolderTap;
  final VoidCallback onRemoveTap;
  final FavoriteCoverStore? coverStore;
  final ContentSourceRegistry? registry;

  @override
  Widget build(BuildContext context) {
    return _cardShell(
      context: context,
      isSelected: isSelected,
      onTap: onTap,
      onLongPress: onLongPress,
      child: FavoriteCoverStage(
        contentId: contentId,
        sourceId: sourceId,
        coverUrl: coverUrl,
        blurThumbnails: blurThumbnails,
        coverStore: coverStore,
        registry: registry,
        foregroundFit: BoxFit.contain,
        builder: (context, ambient, foreground) => Stack(
          fit: StackFit.expand,
          children: [
            Positioned.fill(child: ambient),
            // Column layout: Expanded artwork stage above a footer
            // band that grows with text scale. The footer can never
            // overlap the foreground artwork (0dp overlap by
            // construction, even at 360dp + 1.5x text scale).
            Column(
              children: [
                Expanded(
                  key: const Key('favoriteGridForegroundStage'),
                  child: Padding(
                    padding: const EdgeInsets.all(DesignTokens.spaceSm),
                    child: Center(child: foreground),
                  ),
                ),
                DecoratedBox(
                  key: const Key('favoriteGridFooter'),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.black.withValues(alpha: 0.55),
                        Colors.black.withValues(alpha: 0.88),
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
                        HighlightedText(
                          text: title,
                          highlight: searchQuery,
                          style: TextStyleConst.label.copyWith(
                            color: Colors.white,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        _cardActionRow(
                          context,
                          sourceId: sourceId ?? '',
                          sourceColor: sourceColor,
                          showActions: !isSelectionMode,
                          onFolderTap: onFolderTap,
                          onRemoveTap: onRemoveTap,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            if (isSelectionMode) _selectionBadge(context, isSelected),
          ],
        ),
      ),
    );
  }
}

/// L1 Ambient Shelf list card: compact uncropped stage on the left,
/// title/subtitle/pill on the right, horizontal dark scrim.
class FavoriteAmbientListCard extends StatelessWidget {
  const FavoriteAmbientListCard({
    super.key,
    required this.contentId,
    required this.sourceId,
    required this.title,
    required this.subtitle,
    required this.coverUrl,
    required this.searchQuery,
    required this.blurThumbnails,
    required this.isSelected,
    required this.isSelectionMode,
    required this.sourceColor,
    required this.onTap,
    required this.onLongPress,
    required this.onFolderTap,
    required this.onRemoveTap,
    this.coverStore,
    this.registry,
  });

  final String contentId;
  final String? sourceId;
  final String title;
  final String subtitle;
  final String coverUrl;
  final String searchQuery;
  final bool blurThumbnails;
  final bool isSelected;
  final bool isSelectionMode;
  final Color sourceColor;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final VoidCallback onFolderTap;
  final VoidCallback onRemoveTap;
  final FavoriteCoverStore? coverStore;
  final ContentSourceRegistry? registry;

  @override
  Widget build(BuildContext context) {
    return _cardShell(
      context: context,
      isSelected: isSelected,
      onTap: onTap,
      onLongPress: onLongPress,
      child: FavoriteCoverStage(
        contentId: contentId,
        sourceId: sourceId,
        coverUrl: coverUrl,
        blurThumbnails: blurThumbnails,
        coverStore: coverStore,
        registry: registry,
        foregroundFit: BoxFit.contain,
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
                      Colors.black.withValues(alpha: 0.55),
                      Colors.black.withValues(alpha: 0.85),
                      Colors.black.withValues(alpha: 0.95),
                      Colors.black.withValues(alpha: 0.98),
                    ],
                  ),
                ),
              ),
            ),
            ConstrainedBox(
              // Scales safely at 1.5x text scale (min height, no cap).
              constraints: const BoxConstraints(
                minHeight:
                    DesignTokens.space3xl +
                    DesignTokens.spaceXl +
                    DesignTokens.spaceLg +
                    DesignTokens.spaceMd +
                    DesignTokens.spaceSm,
              ),
              // IntrinsicHeight bounds the row height by the tallest
              // child (right column at large text scales), so
              // CrossAxisAlignment.stretch is safe in ListView items.
              child: IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      width:
                          DesignTokens.space3xl +
                          DesignTokens.space2xl +
                          DesignTokens.spaceXs,
                      child: Padding(
                        padding: const EdgeInsets.all(DesignTokens.spaceXs),
                        child: foreground,
                      ),
                    ),
                    Expanded(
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
                            HighlightedText(
                              text: title,
                              highlight: searchQuery,
                              style: TextStyleConst.bodyMedium.copyWith(
                                color: Colors.white,
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: DesignTokens.spaceXs),
                            Text(
                              subtitle,
                              style: TextStyleConst.caption.copyWith(
                                color: Colors.white.withValues(alpha: 0.88),
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            _cardActionRow(
                              context,
                              sourceId: sourceId ?? '',
                              sourceColor: sourceColor,
                              showActions: !isSelectionMode,
                              onFolderTap: onFolderTap,
                              onRemoveTap: onRemoveTap,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (isSelectionMode) _selectionBadge(context, isSelected),
          ],
        ),
      ),
    );
  }
}
