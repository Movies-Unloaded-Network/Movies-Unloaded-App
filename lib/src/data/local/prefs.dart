import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/haptics/app_haptics.dart';

final sharedPrefsProvider = FutureProvider<SharedPreferences>((_) async {
  try {
    return await SharedPreferences.getInstance();
  } catch (e, st) {
    // Prefs are load-bearing (settings, autoplay, subtitle size…).
    // Never swallow this: log it so a plugin/platform break is visible
    // in logcat instead of silently hiding every switch in Settings.
    debugPrint('[prefs] getInstance failed: $e');
    debugPrint('$st');
    rethrow;
  }
});

/// Subtitle / CC size bounds (multiplier over the tuned base size).
const double defaultSubtitleScale = 1.0;
const double minSubtitleScale = 0.6;
const double maxSubtitleScale = 2.0;

/// Clamps a stored/typed value into the supported range.
double subtitleScaleOf(double v) {
  if (v.isNaN || v.isInfinite) return defaultSubtitleScale;
  return v.clamp(minSubtitleScale, maxSubtitleScale);
}

/// Playback + appearance prefs (DataStore equivalent).
class Prefs {
  Prefs(this._prefs);
  final SharedPreferences _prefs;

  static const _theme = 'theme_mode'; // system|light|dark
  static const _autoplay = 'autoplay';
  static const _autoNext = 'auto_next';
  static const _speed = 'default_speed';
  static const _pip = 'pip_enabled';
  static const _contentRegion = 'content_region'; // ISO code or 'auto'
  static const _lastServer = 'last_server'; // streaming source id
  static const _haptics = 'haptics_enabled'; // v1.1.0 haptic feedback toggle
  static const _subtitleScale = 'subtitle_scale'; // 0.6..2.0, 1.0 = default
  static const _backgroundPlay = 'background_play'; // audio when backgrounded
  static const _dlAutoDeleteDays = 'dl_auto_delete_days'; // 0 = off
  static const _dlAutoFreeSpace = 'dl_auto_free_space'; // low storage cleanup

  String themeMode() => _prefs.getString(_theme) ?? 'dark';
  Future<void> setThemeMode(String v) => _prefs.setString(_theme, v);

  bool autoplay() => _prefs.getBool(_autoplay) ?? true;
  bool autoNext() => _prefs.getBool(_autoNext) ?? true;
  double speed() => _prefs.getDouble(_speed) ?? 1.0;
  bool pip() => _prefs.getBool(_pip) ?? true;

  Future<void> setAutoplay(bool v) => _prefs.setBool(_autoplay, v);
  Future<void> setAutoNext(bool v) => _prefs.setBool(_autoNext, v);
  Future<void> setSpeed(double v) => _prefs.setDouble(_speed, v);
  Future<void> setPip(bool v) => _prefs.setBool(_pip, v);

  bool haptics() => _prefs.getBool(_haptics) ?? true;
  Future<void> setHaptics(bool v) => _prefs.setBool(_haptics, v);

  /// Subtitle / CC size multiplier. 1.0 = the tuned default; the
  /// picker clamps user input to [minSubtitleScale]..[maxSubtitleScale].
  double subtitleScale() => subtitleScaleOf(
      _prefs.getDouble(_subtitleScale) ?? defaultSubtitleScale);
  Future<void> setSubtitleScale(double v) =>
      _prefs.setDouble(_subtitleScale, v);

  /// Continue audio when the app is backgrounded or the screen locks.
  bool backgroundPlay() => _prefs.getBool(_backgroundPlay) ?? false;
  Future<void> setBackgroundPlay(bool v) =>
      _prefs.setBool(_backgroundPlay, v);

  /// Same value for widgets without a Riverpod ref (live player).
  static Future<bool> backgroundPlayFromStore() async {
    try {
      final sp = await SharedPreferences.getInstance();
      return sp.getBool(_backgroundPlay) ?? false;
    } catch (_) {
      return false;
    }
  }

  /// PiP preference for widgets without a Riverpod ref (live player).
  static Future<bool> pipFromStore() async {
    try {
      final sp = await SharedPreferences.getInstance();
      return sp.getBool(_pip) ?? true;
    } catch (_) {
      return true;
    }
  }

  /// Content region override for recommendations ('auto' = device).
  /// Changing this never touches history/favorites/watchlist.
  String contentRegion() => _prefs.getString(_contentRegion) ?? 'auto';
  Future<void> setContentRegion(String v) =>
      _prefs.setString(_contentRegion, v);

  /// Last-used streaming server id (sticky across titles). '' = unset.
  String lastServer() => _prefs.getString(_lastServer) ?? '';
  Future<void> setLastServer(String v) =>
      _prefs.setString(_lastServer, v);

  /// Auto-delete finished downloads after N days (0 = keep until
  /// deleted manually, 1..365 otherwise).
  int dlAutoDeleteDays() => _prefs.getInt(_dlAutoDeleteDays) ?? 0;
  Future<void> setDlAutoDeleteDays(int v) =>
      _prefs.setInt(_dlAutoDeleteDays, v);

  /// Same value for boot-time code (download manager rehydrate) which
  /// runs without a ProviderScope. 0 when unset or unavailable.
  static Future<int> dlAutoDeleteDaysFromStore() async {
    try {
      final sp = await SharedPreferences.getInstance();
      return sp.getInt(_dlAutoDeleteDays) ?? 0;
    } catch (_) {
      return 0;
    }
  }

  /// Delete oldest finished downloads when free storage runs low.
  bool dlAutoFreeSpace() => _prefs.getBool(_dlAutoFreeSpace) ?? false;
  Future<void> setDlAutoFreeSpace(bool v) =>
      _prefs.setBool(_dlAutoFreeSpace, v);

  /// Same value for boot-time code (see [dlAutoDeleteDaysFromStore]).
  static Future<bool> dlAutoFreeSpaceFromStore() async {
    try {
      final sp = await SharedPreferences.getInstance();
      return sp.getBool(_dlAutoFreeSpace) ?? false;
    } catch (_) {
      return false;
    }
  }
}

final prefsProvider = Provider<Prefs?>((ref) {
  final async = ref.watch(sharedPrefsProvider);
  return async.maybeWhen(data: (p) => Prefs(p), orElse: () => null);
});

final themeModeProvider = StateProvider<ThemeMode>((ref) {
  final prefs = ref.watch(prefsProvider);
  final raw = prefs?.themeMode() ?? 'dark';
  return switch (raw) {
    'light' => ThemeMode.light,
    'dark' => ThemeMode.dark,
    _ => ThemeMode.system,
  };
});

final hapticsEnabledProvider = StateProvider<bool>((ref) {
  final prefs = ref.watch(prefsProvider);
  return prefs?.haptics() ?? AppHaptics.enabled;
});

/// Live subtitle size multiplier — players watch this so a change in
/// the picker applies immediately without reopening the video.
final subtitleScaleProvider = StateProvider<double>((ref) {
  final prefs = ref.watch(prefsProvider);
  return prefs?.subtitleScale() ?? defaultSubtitleScale;
});
