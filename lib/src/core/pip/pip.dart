import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Android Picture-in-Picture bridge for the players. PiP keeps the
/// whole activity (and therefore the video surface) inside the system
/// PiP window; the app only asks the system to enter PiP and tracks
/// whether it is currently active.
class Pip {
  Pip._();

  static const MethodChannel _ch =
      MethodChannel('stream.movies.unloaded/pip');

  /// True while the activity is in PiP (system window visible).
  static final ValueNotifier<bool> inPip = ValueNotifier<bool>(false);

  static bool _initialized = false;

  static Future<void> _ensure() async {
    if (_initialized) return;
    _initialized = true;
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'onPipChanged') {
        inPip.value = call.arguments == true;
      }
      return null;
    });
  }

  /// Whether the current device supports PiP at all.
  static Future<bool> isSupported() async {
    try {
      await _ensure();
      return await _ch.invokeMethod<bool>('isSupported') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Puts the app into PiP. [width]/[height] describe the video's
  /// aspect ratio (defaults to 16:9).
  static Future<bool> enter({double width = 16, double height = 9}) async {
    try {
      await _ensure();
      final ok = await _ch.invokeMethod<bool>(
        'enter',
        <String, Object>{'width': width, 'height': height},
      );
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  /// A player wants PiP on leave (it has a video that is actually
  /// playing). Combined with the route + user-setting gates below.
  static bool _desired = false;

  /// The screen on top is a video player. Settings, sheets, dialogs and
  /// every other route must never turn into a PiP window.
  static bool _onPlayerRoute = false;

  /// User preference (Settings → Picture-in-picture).
  static bool allowed = true;

  /// Routes whose top-level screen is a player. Both GoRoute names and
  /// paths are accepted — the settings name varies with router version.
  static const Set<String> playerRoutes = {
    'player',
    'live-player',
    'local-player',
    '/player',
    '/live-player',
    '/local-player',
  };

  /// True when leaving the app will drop into PiP. Players use this to
  /// skip their background-pause path: the PiP window takes over the
  /// playback, so pausing on the same lifecycle event would freeze it.
  static bool get willAutoEnter => _desired && _onPlayerRoute && allowed;

  /// Players call this whenever playback starts/stops. The native flag
  /// is only raised when the player is also the visible route, so a
  /// paused video, an open subtitle sheet or a Settings screen never
  /// enters PiP.
  static Future<void> setAutoEnter(bool enabled) {
    _desired = enabled;
    return _applyAutoEnter();
  }

  /// Router observer: re-evaluate the gate on every navigation. Modal
  /// sheets/dialogs have no route name, so they close the gate too.
  static Future<void> routeChanged(String? name) {
    _onPlayerRoute = playerRoutes.contains(name);
    return _applyAutoEnter();
  }

  /// Settings toggle: hard off must also drop the native flag.
  static Future<void> setAllowed(bool enabled) {
    allowed = enabled;
    return _applyAutoEnter();
  }

  static Future<void> _applyAutoEnter() async {
    final enabled = _desired && _onPlayerRoute && allowed;
    try {
      await _ensure();
      await _ch.invokeMethod<void>(
        'setAutoEnter',
        <String, Object>{'enabled': enabled},
      );
    } catch (_) {}
  }
}
