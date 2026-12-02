import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../../../core/network/connectivity.dart';

/// Brand splash: full-bleed cinematic artwork (shared with the
/// native launch window, so cold start has zero visual pop),
/// live loading bar on top, then auto-routes to /home — or straight
/// to /downloads when the device has no network, since browsing is
/// useless offline but saved files are not.
class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  /// Started immediately so the probe overlaps the splash animation;
  /// by the time the bar fills we only wait for a straggler.
  late final Future<bool> _online;

  @override
  void initState() {
    super.initState();
    _online = internetProbe();
    // Re-assert full-bleed in case the OS restored bars after cold start.
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2800),
    );
    _ctrl.addStatusListener((s) {
      if (s == AnimationStatus.completed) _finish();
    });
    _ctrl.forward();
  }

  Future<void> _finish() async {
    final online = await _online;
    if (!mounted) return;
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    // Offline: skip the empty shelf and land on something playable.
    context.go(online ? '/home' : '/downloads');
  }

  @override
  void dispose() {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // No fade/scale: the art is already at full brightness in the
    // native launch window — any blend reads as a dimming overlay.
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          Image.asset(
            'assets/images/splash_bg.jpg',
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => const ColoredBox(color: Colors.black),
          ),
          // Single animated loading bar. splash_bg art has a static bar
          // + text baked into the artwork here — the opaque backdrop
          // covers both so only this live bar is visible (no double).
          Align(
            alignment: const Alignment(0, 0.47),
            child: Container(
              color: Colors.black,
              padding: const EdgeInsets.only(
                left: 12,
                right: 12,
                top: 8,
                bottom: 56,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: MediaQuery.sizeOf(context).width * 0.32,
                    child: AnimatedBuilder(
                      animation: _ctrl,
                      builder: (context, _) => ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: _ctrl.value,
                          minHeight: 14,
                          backgroundColor: Colors.white.withValues(alpha: 0.14),
                          valueColor: const AlwaysStoppedAnimation(
                            Color(0xFFFF9435),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    'Loading...',
                    style: TextStyle(
                      color: Colors.white38,
                      fontSize: 11,
                      letterSpacing: 4,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
