import 'package:flutter/services.dart';

/// Small bridge for the immersive live-TV player.
///
/// Brightness is applied to the activity window (no WRITE_SETTINGS
/// permission needed) and volume is applied to the device's music
/// stream. Both previous values are captured on [enter] and restored by
/// [restore], so leaving the player returns the phone to its normal
/// state instead of leaving the screen dimmed or the media volume
/// changed.
class AvControl {
  AvControl._();

  static const MethodChannel _channel = MethodChannel(
    'stream.movies.unloaded/av',
  );
  static bool _active = false;

  /// Captures the current system volume/brightness and returns them as
  /// 0..1 values so the first gesture starts from the real level.
  static Future<({double volume, double brightness})> enter() async {
    _active = true;
    try {
      final state = await _channel.invokeMapMethod<String, dynamic>('enter');
      final volume = ((state?['volume'] as num?)?.toDouble() ?? 1)
          .clamp(0.0, 1.0)
          .toDouble();
      final brightness = ((state?['brightness'] as num?)?.toDouble() ?? 1)
          .clamp(0.0, 1.0)
          .toDouble();
      return (volume: volume, brightness: brightness);
    } catch (_) {
      return (volume: 1.0, brightness: 1.0);
    }
  }

  /// Reads the current system music volume and brightness while the
  /// player is open. Used to keep the HUD in sync when the user changes
  /// either with hardware keys or Quick Settings.
  static Future<({double volume, double brightness})?> readState() async {
    if (!_active) return null;
    try {
      final state = await _channel.invokeMapMethod<String, dynamic>('state');
      final volume = (state?['volume'] as num?)?.toDouble();
      final brightness = (state?['brightness'] as num?)?.toDouble();
      if (volume == null || brightness == null) return null;
      return (
        volume: volume.clamp(0.0, 1.0).toDouble(),
        brightness: brightness.clamp(0.0, 1.0).toDouble(),
      );
    } catch (_) {
      return null;
    }
  }

  static Future<void> setBrightness(double value) async {
    if (!_active) return;
    try {
      await _channel.invokeMethod<void>(
        'setBrightness',
        value.clamp(0.01, 1.0),
      );
    } catch (_) {}
  }

  static Future<void> setVolume(double value) async {
    if (!_active) return;
    try {
      await _channel.invokeMethod<void>('setVolume', value.clamp(0.0, 1.0));
    } catch (_) {}
  }

  /// Puts the window brightness and music-stream volume back exactly as
  /// they were when [enter] was called.
  static Future<void> restore() async {
    if (!_active) return;
    _active = false;
    try {
      await _channel.invokeMethod<void>('restore');
    } catch (_) {}
  }
}
