import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:sensors_plus/sensors_plus.dart';

/// App-wide shake detection: two accelerometer spikes inside a short
/// window trigger [onShake], then it stays quiet for a cooldown so the
/// report sheet cannot stack or re-fire while the user types.
class ShakeDetector extends StatefulWidget {
  const ShakeDetector({super.key, required this.onShake, required this.child});

  final VoidCallback onShake;
  final Widget child;

  @override
  State<ShakeDetector> createState() => _ShakeDetectorState();
}

/// The trigger rules, split out from the widget so they can be unit
/// tested without a sensor stream. Feed [onSample] accelerometer
/// magnitudes: it returns true once two spikes land inside [window],
/// then stays quiet for [cooldown].
class ShakeRules {
  ShakeRules({
    this.spike = 14.0,
    this.window = const Duration(milliseconds: 600),
    this.cooldown = const Duration(seconds: 5),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  /// m/s² with gravity removed; a real shake spikes well past this.
  final double spike;
  final Duration window;
  final Duration cooldown;
  final DateTime Function() _clock;

  DateTime? _lastSpike;
  DateTime? _lastFire;

  bool onSample(double magnitude) {
    if (magnitude < spike) return false;
    final now = _clock();
    final previous = _lastSpike;
    _lastSpike = now;
    if (previous == null || now.difference(previous) > window) return false;
    final lastFire = _lastFire;
    if (lastFire != null && now.difference(lastFire) < cooldown) return false;
    _lastFire = now;
    _lastSpike = null;
    return true;
  }
}

class _ShakeDetectorState extends State<ShakeDetector> {
  final _rules = ShakeRules();

  StreamSubscription<UserAccelerometerEvent>? _sub;

  @override
  void initState() {
    super.initState();
    try {
      _sub = userAccelerometerEventStream(
        samplingPeriod: SensorInterval.gameInterval,
      ).listen(_onEvent, onError: (Object _) {});
    } catch (_) {
      // No accelerometer (desktop/tests) — shake reporting is a no-op.
    }
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    super.dispose();
  }

  void _onEvent(UserAccelerometerEvent e) {
    final magnitude = math.sqrt(e.x * e.x + e.y * e.y + e.z * e.z);
    if (_rules.onSample(magnitude)) widget.onShake();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
