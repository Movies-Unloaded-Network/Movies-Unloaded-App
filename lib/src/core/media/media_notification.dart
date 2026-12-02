import 'dart:async';

import 'package:flutter/services.dart';

/// Bridge to the Android foreground media service.
///
/// While a downloaded title plays, this keeps a playback notification
/// (play/pause, previous, next, close) plus a MediaSession for the lock
/// screen and headset buttons. Button presses are forwarded to whoever
/// registered [onAction]; the player pushes state back with [show] /
/// [update].
class MediaNotification {
  MediaNotification._();

  static const MethodChannel _ch =
      MethodChannel('stream.movies.unloaded/media');

  static bool _wired = false;

  /// Receives `play`, `pause`, `next`, `previous`, `seekBack`, `seekFwd`,
  /// `stop` and `seek:<ms>` from the notification / lock screen.
  static void Function(String action)? onAction;

  static void _ensure() {
    if (_wired) return;
    _wired = true;
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'onMediaAction') {
        final a = call.arguments;
        if (a is String && a.isNotEmpty) onAction?.call(a);
      }
      return null;
    });
  }

  static Map<String, Object?> _args({
    required String title,
    required String subtitle,
    required bool playing,
    required bool canNext,
    required bool canPrev,
    required Duration position,
    required Duration duration,
    String art = '',
    bool canSeek = true,
  }) =>
      <String, Object?>{
        'title': title,
        'subtitle': subtitle,
        'playing': playing,
        'canNext': canNext,
        'canPrev': canPrev,
        'position': position.inMilliseconds,
        'duration': duration.inMilliseconds,
        'art': art,
        'canSeek': canSeek,
      };

  /// Starts (or re-shows) the notification and foreground service.
  static Future<void> show({
    required String title,
    String subtitle = '',
    required bool playing,
    bool canNext = false,
    bool canPrev = false,
    Duration position = Duration.zero,
    Duration duration = Duration.zero,
    String art = '',
    bool canSeek = true,
  }) async {
    _ensure();
    try {
      await _ch.invokeMethod<void>(
        'show',
        _args(
          title: title,
          subtitle: subtitle,
          playing: playing,
          canNext: canNext,
          canPrev: canPrev,
          position: position,
          duration: duration,
          art: art,
          canSeek: canSeek,
        ),
      );
    } catch (_) {}
  }

  /// Updates metadata / play state / action availability in place.
  static Future<void> update({
    required String title,
    String subtitle = '',
    required bool playing,
    bool canNext = false,
    bool canPrev = false,
    Duration position = Duration.zero,
    Duration duration = Duration.zero,
    String art = '',
    bool canSeek = true,
  }) async {
    _ensure();
    try {
      await _ch.invokeMethod<void>(
        'update',
        _args(
          title: title,
          subtitle: subtitle,
          playing: playing,
          canNext: canNext,
          canPrev: canPrev,
          position: position,
          duration: duration,
          art: art,
          canSeek: canSeek,
        ),
      );
    } catch (_) {}
  }

  /// Removes the notification and tears the service down.
  static Future<void> hide() async {
    try {
      await _ch.invokeMethod<void>('hide');
    } catch (_) {}
  }
}


