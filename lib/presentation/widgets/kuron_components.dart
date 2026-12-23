import 'package:material_ui/material_ui.dart';

import 'package:nhasixapp/core/constants/text_style_const.dart';
import 'package:nhasixapp/presentation/widgets/kuron_fx.dart';
import 'package:nhasixapp/presentation/widgets/kuron_slider_fling.dart';
import 'package:nhasixapp/presentation/widgets/kuron_squash.dart';

export 'package:nhasixapp/presentation/widgets/kuron_checkbox.dart';
export 'package:nhasixapp/presentation/widgets/kuron_fx.dart';
export 'package:nhasixapp/presentation/widgets/kuron_fx_scope.dart';
export 'package:nhasixapp/presentation/widgets/kuron_sakuga_progress.dart';
export 'package:nhasixapp/presentation/widgets/kuron_slider_fling.dart';
export 'package:nhasixapp/presentation/widgets/kuron_squash.dart';
export 'package:nhasixapp/presentation/widgets/kuron_toast.dart';

/// Thin primary/secondary button with press squash and an anchored
/// `JEDER!` burst on tap. Inside a reader scope (or with [isReader]) the
/// burst is suppressed by the shared gate; the tap still fires.
class KuronButton extends StatefulWidget {
  const KuronButton({
    super.key,
    required this.child,
    required this.onPressed,
    this.primary = true,
    this.fireFx = true,
    this.isReader = false,
    this.style,
  });

  final Widget child;
  final VoidCallback? onPressed;
  final bool primary;

  /// Set false for wordless confirms.
  final bool fireFx;
  final bool isReader;
  final ButtonStyle? style;

  @override
  State<KuronButton> createState() => _KuronButtonState();
}

class _KuronButtonState extends State<KuronButton> {
  final GlobalKey _anchorKey = GlobalKey();

  void _handlePressed() {
    if (widget.fireFx) {
      final anchorContext = _anchorKey.currentContext;
      final rect = anchorContext == null
          ? null
          : KuronFx.targetRectOf(anchorContext);
      if (rect != null) {
        KuronFx.triggerOn(
          context,
          rect: rect,
          kind: KuronFxKind.favorite,
          isReader: widget.isReader,
        );
      }
    }
    widget.onPressed?.call();
  }

  @override
  Widget build(BuildContext context) {
    final button = widget.primary
        ? FilledButton(
            style: widget.style,
            onPressed: widget.onPressed == null ? null : _handlePressed,
            child: widget.child,
          )
        : OutlinedButton(
            style: widget.style,
            onPressed: widget.onPressed == null ? null : _handlePressed,
            child: widget.child,
          );
    return KuronSquash(
      enabled: widget.onPressed != null,
      isReader: widget.isReader,
      child: KeyedSubtree(key: _anchorKey, child: button),
    );
  }
}

/// Bare switch with the wordless toggle beat anchored on the thumb track.
/// Respects the reader scope / `isReader` via the shared gate.
class KuronSwitch extends StatefulWidget {
  const KuronSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    this.isReader = false,
    this.activeThumbColor,
    this.activeTrackColor,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final bool isReader;
  final Color? activeThumbColor;
  final Color? activeTrackColor;

  @override
  State<KuronSwitch> createState() => _KuronSwitchState();
}

class _KuronSwitchState extends State<KuronSwitch> {
  final GlobalKey _switchKey = GlobalKey();

  void _handleChanged(bool next) {
    final switchContext = _switchKey.currentContext;
    final rect = switchContext == null
        ? null
        : KuronFx.targetRectOf(switchContext);
    if (rect != null) {
      KuronFx.triggerOn(
        switchContext!,
        rect: rect,
        kind: next ? KuronFxKind.toggleOn : KuronFxKind.toggleOff,
        isReader: widget.isReader,
      );
    }
    widget.onChanged?.call(next);
  }

  @override
  Widget build(BuildContext context) => Switch(
    key: _switchKey,
    value: widget.value,
    onChanged: widget.onChanged == null ? null : _handleChanged,
    activeThumbColor: widget.activeThumbColor,
    activeTrackColor: widget.activeTrackColor,
  );
}

/// List-tile switch (title/subtitle + trailing [KuronSwitch]); tapping the
/// row toggles through the same anchored path as the switch itself.
class KuronSwitchTile extends StatefulWidget {
  const KuronSwitchTile({
    super.key,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
    this.enabled = true,
    this.isReader = false,
  });

  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;
  final bool enabled;
  final bool isReader;

  @override
  State<KuronSwitchTile> createState() => _KuronSwitchTileState();
}

class _KuronSwitchTileState extends State<KuronSwitchTile> {
  final GlobalKey _switchKey = GlobalKey();

  void _handleChanged(bool next) {
    // Anchor on the Switch itself (trailing), not the full-width row.
    // Row taps route here too (the switch's own handler stays silent
    // because the row owns the toggle when tapped through the tile).
    final switchContext = _switchKey.currentContext;
    final rect = switchContext == null
        ? null
        : KuronFx.targetRectOf(switchContext);
    if (rect != null && switchContext != null) {
      KuronFx.triggerOn(
        switchContext,
        rect: rect,
        kind: next ? KuronFxKind.toggleOn : KuronFxKind.toggleOff,
        isReader: widget.isReader,
      );
    }
    widget.onChanged(next);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      title: Text(
        widget.title,
        style: TextStyleConst.bodyLarge.copyWith(
          fontWeight: FontWeight.w600,
          color: widget.enabled
              ? theme.colorScheme.onSurface
              : theme.disabledColor,
        ),
      ),
      subtitle: Text(
        widget.subtitle,
        style: TextStyleConst.bodySmall.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
      onTap: widget.enabled ? () => _handleChanged(!widget.value) : null,
      trailing: Switch(
        key: _switchKey,
        value: widget.value,
        activeThumbColor: theme.colorScheme.primary,
        onChanged: widget.enabled ? _handleChanged : null,
      ),
    );
  }
}

/// Thin [Slider] wrapper with the `CAIR!` fast-release beat
/// ([KuronSliderEffects]). Reader scope / [isReader] hard-off via the gate.
class KuronSlider extends StatelessWidget {
  const KuronSlider({
    super.key,
    required this.value,
    required this.onChanged,
    this.min = 0,
    this.max = 1,
    this.divisions,
    this.label,
    this.onChangeEnd,
    this.activeColor,
    this.thumbSize = 20,
    this.isReader = false,
  });

  final double value;
  final ValueChanged<double>? onChanged;
  final double min;
  final double max;
  final int? divisions;
  final String? label;
  final ValueChanged<double>? onChangeEnd;
  final Color? activeColor;
  final double thumbSize;
  final bool isReader;

  @override
  Widget build(BuildContext context) {
    final reader = isReader || KuronFxScope.isReaderOf(context, listen: false);
    final slider = Slider(
      value: value,
      min: min,
      max: max,
      divisions: divisions,
      label: label,
      activeColor: activeColor,
      onChanged: onChanged,
      onChangeEnd: onChangeEnd,
    );
    // A disabled slider (onChanged == null) or a zero-range one
    // (max <= min) must stay completely silent: no drag trail, no CAIR!.
    if (onChanged == null || max <= min) return slider;
    return slider.withKuronSliderFx(isReader: reader, thumbSize: thumbSize);
  }
}
