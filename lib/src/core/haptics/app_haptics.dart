import 'package:flutter/services.dart';

/// Central haptic-feedback helper for v1.1.0.
///
/// All UI haptics go through here so behavior stays consistent and
/// respects the user toggle in Settings (see [enabled]).
///
/// - [tap] / [selection] — light navigation taps (poster open, tab
///   switch, bottom-nav branch change, see-all). Uses lightImpact
///   because selectionClick is near-imperceptible on Xiaomi.
/// - [light] — pull-to-refresh, retry, clear-search, toggles.
/// - [medium] — primary actions (Watch/Play, add to watchlist).
/// - [success] — completed add (watchlist/favorite on).
/// - [warning] — remove / off-toggle. Uses mediumImpact so the
///   remove-confirm is felt on Xiaomi.
/// - [heavy] — destructive (swipe-delete, clear history/library).
/// - [error] — failures.
///
/// Every method is fail-soft: web / devices without a vibrator just
/// no-op instead of throwing.
abstract final class AppHaptics {
  /// Mirrors the Settings toggle. Defaults ON; synced from
  /// SharedPreferences on boot and on every toggle change.
  static bool enabled = true;

  static Future<void> _run(
    Future<void> Function() fn,
  ) async {
    if (!enabled) return;
    try {
      await fn();
    } catch (_) {
      // No vibrator / web — silently ignore.
    }
  }

  /// Light tap for opening posters / detail navigation.
  static Future<void> tap() => _run(HapticFeedback.lightImpact);

  /// Tab switches, bottom-nav, chips, see-all, toggles like PiP.
  static Future<void> selection() => _run(HapticFeedback.lightImpact);

  /// Pull-to-refresh, retry, clear-search, lock button.
  static Future<void> light() => _run(HapticFeedback.lightImpact);

  /// Primary CTA: Watch / Play Now / episode play.
  static Future<void> medium() => _run(HapticFeedback.mediumImpact);

  /// Added to watchlist / favorited.
  static Future<void> success() => _run(HapticFeedback.mediumImpact);

  /// Removed from watchlist / unfavorited.
  static Future<void> warning() => _run(HapticFeedback.mediumImpact);

  /// Destructive: swipe-delete, clear history/library/searches.
  static Future<void> heavy() => _run(HapticFeedback.heavyImpact);

  /// Failures (stream unavailable, import failed, etc).
  static Future<void> error() =>
      _run(HapticFeedback.vibrate);
}
