import 'package:material_ui/material_ui.dart';
import 'package:nhasixapp/core/constants/design_tokens.dart';
import 'package:nhasixapp/core/constants/text_style_const.dart';

/// Segment descriptor for [KuronSegmentedToggle].
class KuronSegmentItem<T> {
  const KuronSegmentItem({
    required this.value,
    required this.label,
    this.icon,
    this.key,
  });

  final T value;
  final String label;
  final IconData? icon;
  final Key? key;
}

/// Shared 2-tab (or N-tab) segmented toggle matching Kuron's warm editorial
/// theme (`radius 14`, `padding 4`, soft `colorScheme.primary` active tint).
///
/// Overflow-safe down to 320dp widths via [Expanded] + ellipsized labels.
class KuronSegmentedToggle<T> extends StatelessWidget {
  const KuronSegmentedToggle({
    super.key,
    required this.items,
    required this.selected,
    required this.onSelected,
    this.margin,
  });

  final List<KuronSegmentItem<T>> items;
  final T selected;
  final ValueChanged<T> onSelected;
  final EdgeInsetsGeometry? margin;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = cs.brightness == Brightness.dark;
    final activeBg = cs.primary.withValues(alpha: isDark ? 0.18 : 0.14);
    final activeBorder = cs.primary.withValues(alpha: isDark ? 0.35 : 0.32);

    return Padding(
      padding: margin ?? EdgeInsets.zero,
      child: Container(
        padding: const EdgeInsets.all(DesignTokens.spaceXs),
        decoration: BoxDecoration(
          color: cs.surfaceContainer,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: cs.outlineVariant),
        ),
        child: Row(
          children: [
            for (var i = 0; i < items.length; i++) ...[
              if (i > 0) const SizedBox(width: DesignTokens.spaceXs),
              Expanded(
                child: _SegmentButton<T>(
                  item: items[i],
                  isActive: items[i].value == selected,
                  activeBg: activeBg,
                  activeBorder: activeBorder,
                  activeFg: cs.primary,
                  inactiveFg: cs.onSurfaceVariant,
                  onTap: () => onSelected(items[i].value),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _SegmentButton<T> extends StatelessWidget {
  const _SegmentButton({
    required this.item,
    required this.isActive,
    required this.activeBg,
    required this.activeBorder,
    required this.activeFg,
    required this.inactiveFg,
    required this.onTap,
  });

  final KuronSegmentItem<T> item;
  final bool isActive;
  final Color activeBg;
  final Color activeBorder;
  final Color activeFg;
  final Color inactiveFg;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final fg = isActive ? activeFg : inactiveFg;
    return Semantics(
      button: true,
      selected: isActive,
      label: item.label,
      onTap: onTap,
      child: ExcludeSemantics(
        child: Material(
          color: isActive ? activeBg : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            key: item.key,
            onTap: onTap,
            borderRadius: BorderRadius.circular(10),
            splashColor: activeFg.withValues(alpha: 0.14),
            highlightColor: activeFg.withValues(alpha: 0.08),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              padding: const EdgeInsets.symmetric(
                horizontal: DesignTokens.spaceSm,
                vertical: DesignTokens.spaceSm,
              ),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                border: isActive ? Border.all(color: activeBorder) : null,
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (item.icon != null) ...[
                    Icon(item.icon, size: 15, color: fg),
                    const SizedBox(width: 6),
                  ],
                  Flexible(
                    child: Text(
                      item.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: TextStyleConst.labelSmall.copyWith(
                        color: fg,
                        fontWeight: isActive
                            ? FontWeight.w700
                            : FontWeight.w600,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
