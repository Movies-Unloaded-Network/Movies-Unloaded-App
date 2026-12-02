import 'dart:async';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

/// Premium cinematic design system for Movies Unloaded.
///
/// One import: charcoal gradient canvases, mint accents, matte-glass
/// panels. [Glass.brand] keeps the OTT-red wordmark recognizable while
/// every interactive highlight shifts to the mint/teal family.
class Glass {
  Glass._();

  // ---- Charcoal canvas -----------------------------------------------------
  static const bgTop = Color(0xFF0C0E12);
  static const bgMid = Color(0xFF12151B);
  static const bgBottom = Color(0xFF08090C);

  /// Elevated surface (cards, panels) — soft charcoal, faint blue cast.
  static const surface = Color(0xFF171B21);
  static const surfaceSoft = Color(0xFF1E232B);

  // ---- Accent family (mint / teal) ----------------------------------------
  /// Primary interactive accent — mint teal.
  static const accent = Color(0xFF2FDAB5);
  static const accentDark = Color(0xFF1B9E84);

  /// Bright mint for glows, gradients and focused text.
  static const accentBright = Color(0xFF7CEFD6);

  /// Pressed / deep teal tint.
  static const accentDeep = Color(0xFF15806E);

  /// Text color of material that sits on top of [accent].
  static const onAccent = Color(0xFF06231C);

  // ---- Brand (kept for identity) ------------------------------------------
  static const brand = Color(0xFFE50914);
  static const brandDark = Color(0xFFB00610);

  // ---- Neutrals ------------------------------------------------------------
  static const ink = Colors.white;
  static const inkDim = Color(0xB3FFFFFF); // 70%
  static const inkFaint = Color(0x66FFFFFF); // 40%
  static const hairlineW = 0.10; // white hairline alpha

  static const pageGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    stops: [0.0, 0.5, 1.0],
    colors: [bgTop, bgMid, bgBottom],
  );

  /// Cinematic page scaffold background.
  static BoxDecoration get page => const BoxDecoration(gradient: pageGradient);

  static Color get hairline => Colors.white.withValues(alpha: hairlineW);

  /// Matte-glass panel — soft charcoal, hairline edge barely visible,
  /// deep ambient shadow. Material sits INSIDE the decorated container
  /// so ListTile ink paints above the background instead of under it.
  static Widget panel({
    required Widget child,
    double radius = 16,
    EdgeInsetsGeometry padding = const EdgeInsets.all(16),
    double opacity = 1.0,
  }) {
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: surface.withValues(alpha: opacity),
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: hairline),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.35),
            blurRadius: 14,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Material(
        type: MaterialType.transparency,
        borderRadius: BorderRadius.circular(radius),
        child: child,
      ),
    );
  }

  /// Frosted backdrop for floating app bars.
  static Widget appBarBlur() => ClipRect(
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
          child: Container(
              color: const Color(0xD9060709)),
        ),
      );

  /// Frosted backdrop behind the floating nav pill.
  static Widget navBlur() => ClipRect(
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
          child: Container(
              color: const Color(0xCC10131A)),
        ),
      );
}

/// Page wrapper: gradient + safe area + optional padding.
class GlassPage extends StatelessWidget {
  const GlassPage({super.key, required this.child, this.padding});
  final Widget child;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: Glass.page,
      child: SafeArea(
        child: padding == null
            ? child
            : Padding(padding: padding!, child: child),
      ),
    );
  }
}

/// Fade+slide entrance for lists and cards.
class FadeSlideIn extends StatefulWidget {
  const FadeSlideIn(
      {super.key, required this.child, this.delayMs = 0, this.dy = 24});
  final Widget child;
  final int delayMs;
  final double dy;

  @override
  State<FadeSlideIn> createState() => _FadeSlideInState();
}

class _FadeSlideInState extends State<FadeSlideIn>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c;
  late final Animation<double> _opacity;
  late final Animation<Offset> _offset;

  @override
  void initState() {
    super.initState();
    _c = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 450),
    );
    _opacity = CurvedAnimation(parent: _c, curve: Curves.easeOutCubic);
    _offset = Tween(begin: Offset(0, widget.dy / 100), end: Offset.zero)
        .animate(CurvedAnimation(parent: _c, curve: Curves.easeOutCubic));
    Future.delayed(Duration(milliseconds: widget.delayMs), () {
      if (mounted) _c.forward();
    });
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _opacity,
      child: SlideTransition(position: _offset, child: widget.child),
    );
  }
}

/// Shimmer sweep used by skeleton loaders. One animated gradient that
/// cycles slowly; snaps to a static box when animations are disabled.
class Shimmer extends StatefulWidget {
  const Shimmer({super.key, required this.child});
  final Widget child;

  @override
  State<Shimmer> createState() => _ShimmerState();
}

class _ShimmerState extends State<Shimmer> with SingleTickerProviderStateMixin {
  late final AnimationController _c;
  Timer? _cap;

  @override
  void initState() {
    super.initState();
    _c = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    );
    _c.repeat(min: 0, max: _c.upperBound);
    _cap = Timer(const Duration(seconds: 10), () {
      if (mounted) _c.stop();
    });
  }

  @override
  void dispose() {
    _cap?.cancel();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      child: widget.child,
      builder: (context, child) {
        final t = _c.value;
        final dx = -2 + 4 * t;
        return ShaderMask(
          blendMode: BlendMode.srcATop,
          shaderCallback: (bounds) => LinearGradient(
            begin: Alignment(dx - 1, 0),
            end: Alignment(dx + 1, 0),
            stops: const [0, 0.5, 1],
            colors: [
              Colors.white.withValues(alpha: 0),
              Colors.white.withValues(alpha: 0.08),
              Colors.white.withValues(alpha: 0),
            ],
          ).createShader(
            bounds,
            textDirection: Directionality.maybeOf(context) ??
                TextDirection.ltr,
          ),
          child: child,
        );
      },
    );
  }
}
