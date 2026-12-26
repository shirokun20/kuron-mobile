import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:nhasixapp/core/constants/colors_const.dart';
import 'package:nhasixapp/presentation/utils/kuron_motion_policy.dart';

/// Lightweight card tap wrapper that layers:
/// 1. A visible clipped [InkWell] ripple **on top** of cover artwork.
/// 2. A subtle wordless Sakuga micro-burst (1 expanding ring + 8 radial sparks
///    + gentle press scale) anchored strictly to the tap point inside the
///    card bounds when `Efek Visual` is enabled and reduced motion is off.
///
/// Zero global overlays, zero timers, zero word stickers, auto-disposed.
class KuronCardTapFx extends StatefulWidget {
  const KuronCardTapFx({
    super.key,
    required this.borderRadius,
    required this.child,
    this.onTap,
  });

  final BorderRadius borderRadius;
  final Widget child;
  final VoidCallback? onTap;

  @override
  State<KuronCardTapFx> createState() => _KuronCardTapFxState();
}

class _KuronCardTapFxState extends State<KuronCardTapFx>
    with SingleTickerProviderStateMixin {
  static const Duration _burstDuration = Duration(milliseconds: 360);
  static const int _sparkCount = 8;

  late final AnimationController _burstController;
  Offset? _tapOrigin;
  bool _isPressed = false;
  bool _fxEnabled = false;

  @override
  void initState() {
    super.initState();
    _burstController = AnimationController(
      vsync: this,
      duration: _burstDuration,
    )..addStatusListener(_handleStatus);
  }

  void _handleStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && mounted) {
      setState(() => _tapOrigin = null);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final enabled =
        KuronMotionPolicy.effectiveMode(context) != KuronFxMode.quiet;
    if (_fxEnabled != enabled) {
      _fxEnabled = enabled;
      if (!enabled) {
        _isPressed = false;
        _tapOrigin = null;
        if (_burstController.isAnimating) {
          _burstController.stop();
        }
        _burstController.reset();
      }
    }
  }

  @override
  void dispose() {
    _burstController.removeStatusListener(_handleStatus);
    _burstController.dispose();
    super.dispose();
  }

  bool _readFxEnabled() =>
      KuronMotionPolicy.effectiveMode(context, listen: false) !=
      KuronFxMode.quiet;

  void _onTapDown(TapDownDetails details) {
    if (!mounted || widget.onTap == null) return;
    if (!_readFxEnabled()) return;
    setState(() {
      _isPressed = true;
      _tapOrigin = details.localPosition;
    });
  }

  void _onTapCancel() {
    if (!mounted) return;
    if (!_isPressed && _tapOrigin == null) return;
    setState(() {
      _isPressed = false;
      _tapOrigin = null;
    });
  }

  void _onTapUp(TapUpDetails details) {
    if (!mounted || widget.onTap == null) return;
    if (!_readFxEnabled()) {
      if (_isPressed) setState(() => _isPressed = false);
      return;
    }
    setState(() {
      _isPressed = false;
      _tapOrigin = details.localPosition;
    });
    _burstController.forward(from: 0);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final hasBurst = _fxEnabled && _tapOrigin != null;
    final radius = widget.borderRadius;

    final stack = Stack(
      fit: StackFit.passthrough,
      children: [
        widget.child,
        if (widget.onTap != null)
          Positioned.fill(
            child: ClipRRect(
              borderRadius: radius,
              child: Material(
                type: MaterialType.transparency,
                child: InkWell(
                  key: const Key('kuronCardInkWell'),
                  onTap: widget.onTap,
                  onTapDown: _onTapDown,
                  onTapUp: _onTapUp,
                  onTapCancel: _onTapCancel,
                  borderRadius: radius,
                  splashColor: cs.primary.withValues(alpha: 0.24),
                  highlightColor: cs.primary.withValues(alpha: 0.08),
                ),
              ),
            ),
          ),
        if (hasBurst)
          Positioned.fill(
            child: ClipRRect(
              borderRadius: radius,
              child: IgnorePointer(
                child: RepaintBoundary(
                  child: AnimatedBuilder(
                    animation: _burstController,
                    builder: (context, _) => CustomPaint(
                      key: const Key('kuronCardSakugaBurst'),
                      painter: _SakugaMicroBurstPainter(
                        origin: _tapOrigin!,
                        progress: _burstController.value,
                        primaryColor: cs.primary,
                        secondaryColor: AppColors.readGold,
                        sparkCount: _sparkCount,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );

    if (!_fxEnabled) return stack;

    return AnimatedScale(
      scale: _isPressed ? 0.968 : 1.0,
      duration: const Duration(milliseconds: 120),
      curve: Curves.easeOutCubic,
      child: stack,
    );
  }
}

class _SakugaMicroBurstPainter extends CustomPainter {
  const _SakugaMicroBurstPainter({
    required this.origin,
    required this.progress,
    required this.primaryColor,
    required this.secondaryColor,
    required this.sparkCount,
  });

  final Offset origin;
  final double progress;
  final Color primaryColor;
  final Color secondaryColor;
  final int sparkCount;

  @override
  void paint(Canvas canvas, Size size) {
    final t = Curves.easeOutCubic.transform(progress.clamp(0.0, 1.0));
    final fade = (1.0 - t).clamp(0.0, 1.0);
    if (fade <= 0.01) return;

    // 1. Small expanding impact ring anchored at tap point.
    final ringRadius = 6.0 + 34.0 * t;
    final ringPaint = Paint()
      ..color = primaryColor.withValues(alpha: 0.85 * fade)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0 + 1.2 * (1.0 - t);
    canvas.drawCircle(origin, ringRadius, ringPaint);

    // 2. Delicate radial sparks (wordless, bounded to card).
    final sparkPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 2.0 * (0.5 + 0.5 * fade);

    for (var i = 0; i < sparkCount; i++) {
      final angle = (2 * math.pi / sparkCount) * i + (i.isEven ? 0.0 : 0.14);
      final dir = Offset(math.cos(angle), math.sin(angle));
      final maxDist = i.isEven ? 34.0 : 26.0;
      final startDist = 6.0 + maxDist * 0.55 * t;
      final length = 10.0 * (1.0 - 0.65 * t);
      sparkPaint.color = (i.isEven ? primaryColor : secondaryColor).withValues(
        alpha: 0.9 * fade,
      );
      canvas.drawLine(
        origin + dir * startDist,
        origin + dir * (startDist + length),
        sparkPaint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _SakugaMicroBurstPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.origin != origin ||
      oldDelegate.primaryColor != primaryColor ||
      oldDelegate.secondaryColor != secondaryColor;
}
