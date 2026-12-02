import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

import '../../../core/theme/glass.dart';
import '../../../data/streaming/streaming_source.dart';

/// Pure ad/tracker/popup networks. Checked before the allowlist —
/// these never load, even when referenced by an embed page.
const _deniedHosts = {
  'doubleclick.net',
  'googleadservices.com',
  'googlesyndication.com',
  'google-analytics.com',
  'googletagmanager.com',
  'popads.net',
  'popcash.net',
  'propellerads.com',
  'exoclick.com',
  'adsterra.com',
  'juicyads.com',
  'trafficjunky.net',
  'hilltopads.net',
  'adcash.com',
  'clickadu.com',
};

/// Hosts allowed to load inside the player. Everything else
/// (popups, redirect chains, ad networks) is blocked at the
/// navigation layer before it renders.
const _allowedHosts = {
  'cinesrc.st',
  'www.cinesrc.st',
  'vidsrc.sh',
  'www.vidsrc.sh',
  'viduki.net',
  'www.viduki.net',
  'api.viduki.net',
  'vidfast.vc',
  'www.vidfast.vc',
  'vidsrc.cc',
  'vidsrc.xyz',
  'vidsrc.to',
  'vidsrc.me',
  'www.vidsrc.me',
  'vidsrc.net',
  // VidSrc upstream chain (sub-frames + HLS/CDN shards). Blocking
  // these breaks every VidSrc mirror with a silent black screen.
  'vsembed.ru',
  'cloudorchestranova.com',
  'vidplay.online',
  'vidplay.site',
  'filemoon.sx',
  'voe.sx',
  'streamtape.com',
  'dood.watch',
  'mixdrop.co',
  'upstreamcdn.co',
  // Viduki backend players (video lives in these cross-origin
  // frames — our JS can never reach the <video> inside).
  'play.xpass.top',
  'www.youtube.com',
  'youtube.com',
  'youtu.be',
  'www.youtube-nocookie.com',
  'googlevideo.com',
};

bool _hostAllowed(String? host) {
  if (host == null || host.isEmpty) return false;
  final h = host.toLowerCase();
  // Denylist first: pure ad/tracker/pop networks can never load,
  // even as sub-resources of an allowed embed host.
  for (final d in _deniedHosts) {
    if (h == d || h.endsWith('.$d')) return false;
  }
  if (_allowedHosts.contains(h)) return true;
  if (h.endsWith('.googlevideo.com')) return true;
  // CDN shards per mirror — allow their subdomains.
  // (Unknown shards surface in logcat [nav-census]; add them
  // here if a title ever plays audio but no picture.)
  for (final d in [
    'vidsrc.sh',
    'vidsrc.me',
    'vsembed.ru',
    'cloudorchestranova.com',
    'vidplay.online',
    'filemoon.sx',
    'voe.sx',
    'play.xpass.top',
  ]) {
    if (h.endsWith('.$d')) return true;
  }
  return false;
}

/// Server profile — each embed family drives playback differently.
/// Probed once per load from the stream host; the controller fans
/// every command out across all paths the profile supports.
enum ServerProfile {
  /// CineSrc: documented postMessage command API
  /// (play/pause/seek/setVolume/setMuted/setPlaybackRate).
  cinesrc,

  /// Viduki / VidSrc mirrors: Vidstack/nested-iframe players.
  /// No command API — drive the <video> element directly,
  /// hunting through shadow roots and same-origin sub-frames.
  viduki,
}

ServerProfile _profileFor(Uri url) {
  final h = url.host.toLowerCase();
  if (h.contains('cinesrc')) return ServerProfile.cinesrc;
  // Viduki, VidSrc mirrors (cc/to/me/net), vidfast: one profile.
  return ServerProfile.viduki;
}

/// Controller driving the embed's <video> element from Flutter UI.
/// All commands run as JS against the loaded embed page.
///
/// Note: VidSrc embeds also post documented PLAYER_EVENTs
/// (playing/paused/completed + progress/duration) to the parent
/// window. The bridge forwards trusted ones on the fallback channel;
/// the player screen turns `completed` into exact auto-advance and
/// `playing` ticks into progress persistence.
class EmbedController {
  EmbedController(this._web, this.profile);
  final WebViewController _web;
  final ServerProfile profile;

  Future<void> _run(String js) async {
    try {
      await _web.runJavaScript(js);
    } catch (_) {}
  }

  /// Waits (up to ~12s) for a playable element to exist before
  /// running a command. Embeds hydrate late — firing play/seek at
  /// onPageFinished hits zero videos on every server.
  Future<bool> _waitReady() async {
    for (var i = 0; i < 24; i++) {
      try {
        final r = await _web.runJavaScriptReturningResult(
          'try { (function(){ var v = $_videoJs; if (v) return "v"; var mp = document.querySelector("media-player"); if (mp) return "mp"; return ""; })(); } catch (e) { ""; }',
        );
        final s = r.toString().replaceAll('"', '').trim();
        if (s == 'v' || s == 'mp') return true;
      } catch (_) {}
      await Future.delayed(const Duration(milliseconds: 500));
    }
    return false;
  }

  /// Deep video finder: top document, shadow roots, same-origin
  /// sub-frames. Returns the first playable <video> found.
  /// Cross-origin nested frames are unreachable by design — the
  /// profile's command path covers those instead.
  static const _videoJs = '''
    (function() {
      function scan(root) {
        try {
          var vids = root.querySelectorAll
            ? root.querySelectorAll('video') : [];
          for (var i = 0; i < vids.length; i++) {
            try {
              if (vids[i] && vids[i].readyState >= 0) return vids[i];
            } catch (e) {}
          }
          var all = root.querySelectorAll
            ? root.querySelectorAll('*') : [];
          for (var j = 0; j < all.length; j++) {
            try {
              if (all[j].shadowRoot) {
                var v = scan(all[j].shadowRoot);
                if (v) return v;
              }
            } catch (e) {}
          }
        } catch (e) {}
        return null;
      }
      var v = scan(document);
      if (!v) {
        try {
          var frs = document.querySelectorAll('iframe');
          for (var k = 0; k < frs.length; k++) {
            try {
              if (frs[k].contentDocument) {
                v = scan(frs[k].contentDocument);
                if (v) return v;
              }
            } catch (e) {}
          }
        } catch (e) {}
      }
      return v;
    })()
  ''';

  /// CineSrc documented command path: post the command to the
  /// embed frame so its own player handles it natively.
  static String _cinesrc(String command, String argsJs) =>
      '''
    try {
      var msg = { type: 'cinesrc:command', command: '$command',
        args: $argsJs };
      window.postMessage(msg, '*');
      var frs = document.querySelectorAll('iframe');
      for (var i = 0; i < frs.length; i++) {
        try { frs[i].contentWindow.postMessage(msg, '*'); }
        catch (e) {}
      }
    } catch (e) {}
  ''';

  /// Vidstack commander: VidSrc/Viduki mirrors render a
  /// `media-player` custom element (sometimes nested). Its JS API
  /// drives playback even when the raw <video> sits in a shadow
  /// root our query misses. Every command fans out to ALL of:
  /// media-player elements, plain <video> tags, then no-ops.
  static String _all(String actionJs) =>
      '''
    try {
      (function() {
        var did = false;
        function eachMedia(fn) {
          try {
            var els = document.querySelectorAll(
              'media-player, media-player-video, video');
            for (var i = 0; i < els.length; i++) {
              try { fn(els[i]); } catch (e) {}
            }
          } catch (e) {}
          try {
            var all = document.querySelectorAll('*');
            for (var j = 0; j < all.length; j++) {
              try {
                if (all[j].shadowRoot) {
                  var sv = all[j].shadowRoot.querySelectorAll(
                    'media-player, media-player-video, video');
                  for (var k = 0; k < sv.length; k++) {
                    try { fn(sv[k]); } catch (e) {}
                  }
                }
              } catch (e) {}
            }
          } catch (e) {}
          try {
            var frs = document.querySelectorAll('iframe');
            for (var f = 0; f < frs.length; f++) {
              try {
                var doc = frs[f].contentDocument;
                if (!doc) continue;
                var iv = doc.querySelectorAll(
                  'media-player, media-player-video, video');
                for (var m = 0; m < iv.length; m++) {
                  try { fn(iv[m]); } catch (e) {}
                }
              } catch (e) {}
            }
          } catch (e) {}
        }
        eachMedia(function(el) {
          try {
            if (el.tagName && el.tagName.toLowerCase() === 'video') {
              $actionJs;
              did = true;
            } else if (el.play && el.pause) {
              $actionJs;
              did = true;
            }
          } catch (e) {}
        });
        return did;
      })();
    } catch (e) {}
  ''';

  Future<void> play() async {
    if (!await _waitReady()) return;
    if (profile == ServerProfile.cinesrc) {
      await _run(_cinesrc('play', '[]'));
    }
    await _run(
      _all('if (el.paused === undefined || el.paused) { el.play(); }'),
    );
    await _run('try { var v = $_videoJs; if (v) v.play(); } catch (e) {}');
  }

  Future<void> pause() async {
    if (!await _waitReady()) return;
    if (profile == ServerProfile.cinesrc) {
      await _run(_cinesrc('pause', '[]'));
    }
    await _run(
      _all('if (el.paused === undefined || !el.paused) { el.pause(); }'),
    );
    await _run('try { var v = $_videoJs; if (v) v.pause(); } catch (e) {}');
  }

  Future<void> togglePlay() async {
    if (!await _waitReady()) return;
    if (profile == ServerProfile.cinesrc) {
      // CineSrc has no toggle — probe state, then fire play/pause.
      final paused = await isPaused();
      if (paused == true) {
        await play();
      } else if (paused == false) {
        await pause();
      } else {
        await _run('''
          try {
            var v = $_videoJs;
            if (v) { if (v.paused) { v.play(); } else { v.pause(); } }
          } catch (e) {}
        ''');
      }
      return;
    }
    await _run(
      _all(
        'if (el.paused === undefined) { el.play(); } else if (el.paused) { el.play(); } else { el.pause(); }',
      ),
    );
    await _run('''
      try {
        var v = $_videoJs;
        if (v) { if (v.paused) { v.play(); } else { v.pause(); } }
      } catch (e) {}
    ''');
  }

  Future<void> seekBy(int seconds) async {
    if (!await _waitReady()) return;
    if (profile == ServerProfile.cinesrc) {
      // CineSrc seek takes an absolute time — read current first.
      final t = await currentTime();
      if (t != null) {
        final target = (t + seconds).clamp(0, 1e7).toInt();
        await _run(_cinesrc('seek', '[$target]'));
        return;
      }
    }
    await _run(
      _all(
        'try { if (el.currentTime !== undefined) { el.currentTime = Math.max(0, (el.currentTime || 0) + ($seconds)); } } catch (e) {}',
      ),
    );
    await _run('''
      try {
        var v = $_videoJs;
        if (v) {
          v.currentTime = Math.max(0, (v.currentTime || 0) + ($seconds));
        }
      } catch (e) {}
    ''');
  }

  Future<void> setSpeed(double rate) async {
    if (profile == ServerProfile.cinesrc) {
      await _run(_cinesrc('setPlaybackRate', '[$rate]'));
    }
    await _run(
      _all(
        'try { if (el.playbackRate !== undefined) { el.playbackRate = ($rate); } } catch (e) {}',
      ),
    );
    await _run('''
      try {
        var v = $_videoJs;
        if (v) { v.playbackRate = ($rate); }
      } catch (e) {}
    ''');
  }

  Future<void> setMuted(bool muted) async {
    if (profile == ServerProfile.cinesrc) {
      await _run(_cinesrc('setMuted', '[${muted ? 'true' : 'false'}]'));
    }
    await _run(
      _all(
        'try { if (el.muted !== undefined) { el.muted = (${muted ? 'true' : 'false'}); } } catch (e) {}',
      ),
    );
    await _run('''
      try {
        var v = $_videoJs;
        if (v) { v.muted = (${muted ? 'true' : 'false'}); }
      } catch (e) {}
    ''');
  }

  /// Probed state — drives the play/pause icon and CineSrc toggle.
  /// Null when no video element is reachable (nested cross-origin).
  Future<bool?> isPaused() async {
    try {
      final r = await _web.runJavaScriptReturningResult(
        'try { var v = $_videoJs; v ? v.paused : null; } catch (e) { null; }',
      );
      final s = r.toString().trim().toLowerCase();
      if (s == 'true' || s == '"true"') return true;
      if (s == 'false' || s == '"false"') return false;
    } catch (_) {}
    return null;
  }

  /// Audio/subtitle tracks probed from the reachable <video>.
  /// Cross-origin nested frames can't be enumerated — those fall
  /// back to the server's own settings cog (kept visible below).
  Future<List<Map<String, String>>> audioTracks() async {
    try {
      final r = await _web.runJavaScriptReturningResult('''
        (function() {
          try {
            var v = $_videoJs;
            if (!v || !v.audioTracks) return JSON.stringify([]);
            var out = [];
            for (var i = 0; i < v.audioTracks.length; i++) {
              var t = v.audioTracks[i];
              out.push({ index: String(i),
                label: t.label || t.language || ('Track ' + (i + 1)),
                lang: t.language || '',
                enabled: t.enabled ? '1' : '0' });
            }
            return JSON.stringify(out);
          } catch (e) { return JSON.stringify([]); }
        })()
      ''');
      final s = r.toString();
      final start = s.indexOf('[');
      final end = s.lastIndexOf(']');
      if (start < 0 || end < 0) return [];
      final clean = s.substring(start, end + 1).replaceAll('\\"', '"');
      final decoded = jsonDecode(clean);
      if (decoded is! List) return [];
      return decoded
          .whereType<Map>()
          .map(
            (m) => {
              'index': '${m['index']}',
              'label': '${m['label']}',
              'lang': '${m['lang']}',
              'enabled': '${m['enabled']}',
            },
          )
          .toList();
    } catch (_) {}
    return [];
  }

  Future<void> selectAudioTrack(int index) => _run('''
    try {
      var v = $_videoJs;
      if (v && v.audioTracks) {
        for (var i = 0; i < v.audioTracks.length; i++) {
          v.audioTracks[i].enabled = (i === ($index));
        }
      }
    } catch (e) {}
  ''');

  Future<void> setSubtitles(bool on) => _run('''
    try {
      var v = $_videoJs;
      if (v && v.textTracks) {
        for (var i = 0; i < v.textTracks.length; i++) {
          try { v.textTracks[i].mode = ($on ? 'showing' : 'disabled'); }
          catch (e) {}
        }
      }
    } catch (e) {}
  ''');

  /// Capability probe: is there a drivable player element?
  /// CineSrc always qualifies (postMessage command API). Viduki
  /// qualifies only when a <video>/media-player is reachable —
  /// otherwise the app bar is dead weight and gets hidden.
  Future<bool> canControl() async {
    if (profile == ServerProfile.cinesrc) return true;
    try {
      final r = await _web.runJavaScriptReturningResult(
        'try { (function(){ var v = $_videoJs; if (v) return "v"; var mp = document.querySelector("media-player"); if (mp) return "mp"; return ""; })(); } catch (e) { ""; }',
      );
      final s = r.toString().replaceAll('"', '').trim();
      return s == 'v' || s == 'mp';
    } catch (_) {}
    return false;
  }

  Future<double?> currentTime() async {
    try {
      final r = await _web.runJavaScriptReturningResult(
        'try { var v = $_videoJs; v ? v.currentTime : null; } catch (e) { null; }',
      );
      return double.tryParse(r.toString().replaceAll('"', ''));
    } catch (_) {}
    return null;
  }

  Future<double?> duration() async {
    try {
      final r = await _web.runJavaScriptReturningResult(
        'try { var v = $_videoJs; v && isFinite(v.duration) ? v.duration : null; } catch (e) { null; }',
      );
      return double.tryParse(r.toString().replaceAll('"', ''));
    } catch (_) {}
    return null;
  }

  Future<void> seekTo(double seconds) async {
    if (profile == ServerProfile.cinesrc) {
      await _run(_cinesrc('seek', '[${seconds.toInt()}]'));
      return;
    }
    await _run('''
      try {
        var v = $_videoJs;
        if (v) { v.currentTime = Math.max(0, ($seconds)); }
      } catch (e) {}
    ''');
  }

  Future<void> enterFullscreen() => _run('''
    try {
      var v = $_videoJs;
      var el = v || document.documentElement;
      if (el.requestFullscreen) { el.requestFullscreen(); }
      else if (el.webkitRequestFullscreen) { el.webkitRequestFullscreen(); }
    } catch (e) {}
  ''');
}

/// Native-only WebView embed player (Android/iOS/desktop).
/// Kept in its own file so the web build never imports webview_flutter.
Widget buildNativePlayer({
  Key? key,
  required BuildContext context,
  required WidgetRef ref,
  required int tmdbId,
  required String mediaType,
  required int? season,
  required int? episode,
  required List<PlayableStream> streams,
  required int sourceIndex,
  required ValueChanged<int> onSelectSource,
  required VoidCallback onFallback,
  required ValueChanged<EmbedController> onController,
  VoidCallback? onCompleted,
  void Function(double positionSec, double durationSec)? onProgress,
  /// The embed's own fullscreen button was pressed (true) or released
  /// (false). The host screen owns orientation + system UI.
  ValueChanged<bool>? onEmbedFullscreen,
  double subtitleScale = 1.0,
}) {
  return _NativeEmbedView(
    key: key,
    streams: streams,
    sourceIndex: sourceIndex,
    onSelectSource: onSelectSource,
    onFallback: onFallback,
    onController: onController,
    onCompleted: onCompleted,
    onProgress: onProgress,
    onEmbedFullscreen: onEmbedFullscreen,
    subtitleScale: subtitleScale,
  );
}

class _NativeEmbedView extends StatefulWidget {
  const _NativeEmbedView({
    super.key,
    required this.streams,
    required this.sourceIndex,
    required this.onSelectSource,
    required this.onFallback,
    required this.onController,
    this.onCompleted,
    this.onProgress,
    this.onEmbedFullscreen,
    this.subtitleScale = 1.0,
  });

  final List<PlayableStream> streams;
  final int sourceIndex;
  final ValueChanged<int> onSelectSource;
  final VoidCallback onFallback;
  final ValueChanged<EmbedController> onController;
  final VoidCallback? onCompleted;
  final void Function(double positionSec, double durationSec)? onProgress;

  /// Whether the embed page itself is in fullscreen.
  final ValueChanged<bool>? onEmbedFullscreen;

  /// User's subtitle/CC size multiplier (1.0 = default).
  final double subtitleScale;

  @override
  State<_NativeEmbedView> createState() => _NativeEmbedViewState();
}

class _NativeEmbedViewState extends State<_NativeEmbedView> {
  WebViewController? _web;
  int _loadedIndex = -1;
  String? _loadedUrl;
  String? _pageError;
  bool _exhausted = false;

  /// Route showing the WebView's native fullscreen surface.
  PageRoute<void>? _fsRoute;
  NavigatorState? _fsNav;

  /// True while the page owns fullscreen (its own player button).
  bool _fsOpen = false;

  /// Hand-back to the WebView, supplied by webview_flutter when the page
  /// asked for fullscreen. Must be called exactly once per request.
  VoidCallback? _fsHandBack;

  @override
  void initState() {
    super.initState();
    _load(widget.sourceIndex);
  }

  @override
  void didUpdateWidget(covariant _NativeEmbedView old) {
    super.didUpdateWidget(old);
    // Reload on server switch AND on URL change at the same index
    // (e.g. Auto Play Next toggle rewrites the autonext query param).
    if (widget.sourceIndex != _loadedIndex || _currentUrl() != _loadedUrl) {
      _load(widget.sourceIndex);
    } else if (widget.subtitleScale != old.subtitleScale) {
      // Settings changed while playing: restyle the live page.
      _applySubtitleScale();
    }
  }

  @override
  void dispose() {
    // Screen torn down mid-fullscreen: drop the surface and let the
    // host restore its own orientation instead of staying sideways.
    _hideEmbedFullscreen();
    _fsHandBack = null;
    super.dispose();
  }

  /// Subtitle / CC size for the embed page. Web players render cues in
  /// several ways depending on the JS library, so every known hook is
  /// targeted: native `::cue`, Video.js, JW Player, Plyr and Shaka.
  Future<void> _applySubtitleScale() async {
    final scale = widget.subtitleScale.clamp(0.6, 2.0);
    final px = (18 * scale).round();
    final pct = (scale * 100).round();
    final css = 'video::cue{font-size:${px}px !important;'
        'line-height:1.35 !important;'
        'background-color:rgba(0,0,0,.55) !important;}'
        '.vjs-text-track-display .vjs-text-track-cue>div,'
        '.vjs-text-track-display .vjs-text-track-cue>span'
        '{font-size:${px}px !important;}'
        '.jw-text-track-cue,.jw-text-track-display'
        '{font-size:${px}px !important;}'
        '.plyr__captions,.plyr__captions span'
        '{font-size:${px}px !important;}'
        '.shaka-text-container span,'
        '.shaka-text-container div'
        '{font-size:$pct% !important;}';
    try {
      await _web?.runJavaScript('''
        (function() {
          try {
            var id = '__subCueSize';
            var el = document.getElementById(id);
            if (!el) {
              el = document.createElement('style');
              el.id = id;
              document.head.appendChild(el);
            }
            el.innerHTML = ${_jsString(css)};
          } catch (e) {}
        })();
      ''');
    } catch (_) {}
  }

  static String _jsString(String s) {
    final escaped = s
        .replaceAll('\\', '\\\\')
        .replaceAll("'", "\\'")
        .replaceAll('\n', '\\n');
    return "'$escaped'";
  }

  String? _currentUrl() {
    if (widget.streams.isEmpty) return null;
    final i = widget.sourceIndex.clamp(0, widget.streams.length - 1);
    return widget.streams[i].url.toString();
  }

  /// The embed's own fullscreen button (JW Player, Plyr, Video.js, the
  /// native <video> controls) asks the WebView for a custom fullscreen
  /// view. Left alone, webview_flutter pushes that surface on a plain
  /// route — which inherits the app's portrait lock, so "fullscreen"
  /// meant a portrait video. Take the callback over and host the
  /// surface ourselves; the screen rotates to landscape in the same
  /// gesture, before the video is laid out.
  void _wireInlineFullscreen(WebViewController controller) {
    final platform = controller.platform;
    if (platform is! AndroidWebViewController) return;
    unawaited(
      platform.setCustomWidgetCallbacks(
        onShowCustomWidget: _showEmbedFullscreen,
        onHideCustomWidget: _hideEmbedFullscreen,
      ),
    );
  }

  void _showEmbedFullscreen(Widget view, VoidCallback onCustomWidgetHidden) {
    if (!mounted || _fsOpen) {
      // A second request while one is live: refuse it instead of
      // stacking surfaces (the page shows a black frame otherwise).
      onCustomWidgetHidden();
      return;
    }
    _fsOpen = true;
    _fsHandBack = onCustomWidgetHidden;
    widget.onEmbedFullscreen?.call(true);
    final nav = Navigator.of(context, rootNavigator: true);
    final route = PageRouteBuilder<void>(
      opaque: true,
      barrierColor: Colors.black,
      transitionDuration: const Duration(milliseconds: 160),
      reverseTransitionDuration: const Duration(milliseconds: 140),
      pageBuilder: (_, _, _) => ColoredBox(
        color: Colors.black,
        child: view,
      ),
      transitionsBuilder: (_, anim, _, child) =>
          FadeTransition(opacity: anim, child: child),
    );
    _fsRoute = route;
    _fsNav = nav;
    unawaited(
      nav.push(route).then((_) {
        // Popped by the system back button/gesture rather than by the
        // page: tell the WebView to leave fullscreen (which also fires
        // onHideCustomWidget) and give the screen back to the player.
        if (!_fsOpen) return;
        _teardownEmbedFullscreen();
        _fsHandBack?.call();
        _fsHandBack = null;
      }),
    );
  }

  /// Page left fullscreen on its own (its exit button, or the video
  /// ended). Remove our route without handing back again.
  void _hideEmbedFullscreen() {
    if (!_fsOpen) return;
    _teardownEmbedFullscreen();
  }

  void _teardownEmbedFullscreen() {
    _fsOpen = false;
    final nav = _fsNav;
    final route = _fsRoute;
    _fsNav = null;
    _fsRoute = null;
    widget.onEmbedFullscreen?.call(false);
    if (nav != null && route != null && route.isActive) {
      try {
        nav.removeRoute(route);
      } catch (_) {}
    }
  }

  void _load(int i) {
    // A server switch during fullscreen would leave a dead surface.
    _hideEmbedFullscreen();
    _fsHandBack?.call();
    _fsHandBack = null;
    final controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.black)
      ..addJavaScriptChannel(
        'VidukiFallback',
        onMessageReceived: (msg) {
          final m = msg.message;
          if (m == 'completed') {
            widget.onCompleted?.call();
          } else if (m.startsWith('progress:')) {
            final parts = m.split(':');
            final pos = parts.length > 1 ? double.tryParse(parts[1]) : null;
            final dur = parts.length > 2 ? double.tryParse(parts[2]) : null;
            if (pos != null && dur != null) {
              widget.onProgress?.call(pos, dur);
            }
          } else {
            _onFallback();
          }
        },
      )
      ..setNavigationDelegate(
        NavigationDelegate(
          // Adblock: only embed + CDN hosts load. Popups, redirect
          // chains and ad networks are killed before they render.
          onNavigationRequest: (req) {
            final uri = Uri.tryParse(req.url);
            if (uri == null) return NavigationDecision.prevent;
            // Ad census: every navigation attempt is logged with its
            // decision so the denylist is built from observed hosts,
            // not guesses. Grep logcat for [nav-census].
            final startHost =
                widget.streams[_loadedIndex < 0 ? i : _loadedIndex].url.host;
            final ok = uri.host == startHost || _hostAllowed(uri.host);
            debugPrint('[nav-census] host=${uri.host} allowed=$ok');
            if (ok) return NavigationDecision.navigate;
            return NavigationDecision.prevent;
          },
          // Visible errors: dead mirrors surface as a readable
          // message + auto-advance instead of a black screen.
          // Sub-frame/ad failures are ignored — only the main
          // frame failing means the server is truly dead.
          onWebResourceError: (err) {
            if (err.isForMainFrame ?? true) {
              _onError('${err.errorCode}: ${err.description}');
            }
          },
          onPageFinished: (_) {
            _injectBridge();
            _applySubtitleScale();
            _census();
          },
        ),
      )
      ..loadRequest(widget.streams[i].url);
    _wireInlineFullscreen(controller);
    widget.onController(
      EmbedController(controller, _profileFor(widget.streams[i].url)),
    );
    setState(() {
      _web = controller;
      _loadedIndex = i;
      _loadedUrl = widget.streams[i].url.toString();
      _pageError = null;
      _exhausted = false;
    });
  }

  /// Bridge + adblock hardening.
  /// CineSrc profile: strict tap gate + hidden web chrome — the
  /// app bar owns playback via the postMessage command API.
  /// Viduki profile: the video lives in a cross-origin backend
  /// frame (e.g. play.xpass.top) our JS can never touch, so taps
  /// pass through to the server's own player — which carries its
  /// working controls, language, upscale and audio menus.
  Future<void> _injectBridge() async {
    final cinesrc =
        _profileFor(widget.streams[widget.sourceIndex].url) ==
        ServerProfile.cinesrc;
    try {
      await _web?.runJavaScript('''
        (function() {
          var __CINESRC__ = ${cinesrc ? 'true' : 'false'};
          if (window.__embedBridgeInstalled === __CINESRC__) return;
          window.__embedBridgeInstalled = __CINESRC__;
          window.addEventListener("message", function(event) {
            try {
              var d = event.data || {};
              if (event.origin === "https://www.viduki.net" &&
                  d.type === "viduki:all-servers-failed") {
                VidukiFallback.postMessage("fallback:" + JSON.stringify(d.media || {}));
              }
              // VidSrc documented player events. Forwarded only when
              // this top page IS the VidSrc embed, so ad frames can
              // never spoof playback state.
              if (d && d.type === "PLAYER_EVENT" && d.data) {
                var host = "";
                try { host = window.location.host || ""; } catch (e) {}
                if (host === "vidsrc.sh" || host === "www.vidsrc.sh" ||
                    host === "vidsrc.me" || host === "www.vidsrc.me") {
                  var st = d.data.player_status;
                  if (st === "completed") {
                    try { VidukiFallback.postMessage("completed"); }
                    catch (e) {}
                  } else if (st === "playing") {
                    try {
                      var p = Number(d.data.player_progress);
                      var du = Number(d.data.player_duration);
                      if (isFinite(p) && isFinite(du) && du > 0) {
                        VidukiFallback.postMessage("progress:" + p + ":" + du);
                      }
                    } catch (e) {}
                  }
                }
              }
            } catch (e) {}
          });
          // Kill popups: taps that call window.open go nowhere.
          // (Both profiles — popups are never legitimate.)
          try {
            window.open = function() { return null; };
          } catch (e) {}
          try {
            // New tabs via anchor targets: force same-view (nav guard
            // then allows or blocks by host).
            setInterval(function() {
              try {
                var as = document.querySelectorAll('a[target]');
                for (var ai = 0; ai < as.length; ai++) {
                  try { as[ai].removeAttribute('target'); }
                  catch (e) {}
                }
              } catch (e) {}
            }, 1000);
          } catch (e) {}
          try {
            // Notification permission prompts are ad vectors.
            if (window.Notification) {
              try {
                window.Notification.requestPermission =
                  function() { return Promise.resolve('denied'); };
              } catch (e) {}
            }
          } catch (e) {}
          if (!__CINESRC__) {
            // Viduki profile: hide the server's own control chrome
            // too (it redirects to ads on tap), but let taps pass —
            // the video lives in a cross-origin frame whose controls
            // only respond to direct taps. The app bar stays primary;
            // the server UI is a fallback, not the driver.
            try {
              var s2 = document.createElement('style');
              s2.id = '__hideWebChrome';
              s2.innerHTML =
                'video::-webkit-media-controls, ' +
                'video::-webkit-media-controls-enclosure, ' +
                'video::-webkit-media-controls-panel ' +
                '{ display: none !important; }' +
                '.vjs-control-bar, .jw-controlbar, ' +
                '[class*="control-bar"] ' +
                '{ display: none !important; }';
              document.head.appendChild(s2);
            } catch (e) {}
            return;
          }
          // Web player owns all transport: no tap gate, no hidden
          // chrome. Only popups (window.open) and off-host
          // navigations are blocked; rotate dialogs auto-close.
          // Strip clickjack overlays every 2s.
          try {
            setInterval(function() {
              try {
                var els = document.querySelectorAll(
                  'a[target="_blank"], div[style*="position: fixed"][style*="z-index"]'
                );
                for (var k = 0; k < els.length; k++) {
                  var el = els[k];
                  // Keep the video element itself.
                  if (el.tagName === 'VIDEO' || el.querySelector('video')) continue;
                  var r = el.getBoundingClientRect ? el.getBoundingClientRect() : null;
                  if (r && r.width > window.innerWidth * 0.7 &&
                      r.height > window.innerHeight * 0.7) {
                    el.remove();
                  }
                }
              } catch (e) {}
            }, 2000);
          } catch (e) {}
          // Web player owns all transport: no tap gate, no hidden
          // chrome. MutationObserver + interval kill rotate dialogs
          // the instant they mount: close clicked, Escape sent,
          // node removed.
          try {
            var killPops = function() {
                try {
                  var pops = document.querySelectorAll(
                    'dialog, dialog[open], [role="dialog"], ' +
                    '[role="alertdialog"], .modal, [class*="modal"], ' +
                    '.popup, [class*="popup"]');
                  for (var p = 0; p < pops.length; p++) {
                    try {
                      var el = pops[p];
                      if (el.tagName === 'VIDEO' ||
                          el.querySelector('video')) continue;
                      var btn = el.querySelector(
                        'button, [role="button"], .close, ' +
                        '[class*="close"], [aria-label="Close"]');
                      if (btn && btn.click) { try { btn.click(); } catch (e) {} }
                      try {
                        el.dispatchEvent(new KeyboardEvent('keydown',
                          { key: 'Escape', bubbles: true }));
                      } catch (e) {}
                      if (el.close) { try { el.close(); } catch (e) {} }
                      else { el.remove(); }
                    } catch (e) {}
                  }
                } catch (e) {}
              };
              if (!document.getElementById('__nativeControlsOnly')) {
                document.head.appendChild(style);
              }
              killPops();
              try {
                var obs = new MutationObserver(function() { killPops(); });
                obs.observe(document.documentElement,
                  { childList: true, subtree: true });
              } catch (e) {}
              // Interval catches dialogs the observer misses.
              try { setInterval(killPops, 500); } catch (e) {}
            } catch (e) {}
          } catch (e) {}
        })();
      ''');
    } catch (_) {}
  }

  /// Element census: logs what the embed actually rendered —
  /// video/media-player/iframe counts plus frame hosts — as
  /// console.log (visible in logcat). Tailor selectors from data.
  /// Repeats at 1s/4s/9s because embeds hydrate late (census at
  /// onPageFinished sees zero videos on every server).
  Future<void> _census() async {
    for (final delay in [1, 4, 9]) {
      try {
        await Future.delayed(Duration(seconds: delay));
        await _web?.runJavaScript('''
          (function() {
            try {
              var vids = document.querySelectorAll('video').length;
              var mp = document.querySelectorAll('media-player').length;
              var frs = document.querySelectorAll('iframe');
              var hosts = [];
              for (var i = 0; i < frs.length; i++) {
                try {
                  var u = new URL(frs[i].src || '');
                  hosts.push(u.host);
                } catch (e) { hosts.push('?'); }
              }
              console.log('[embed-census t=${delay}s] url=' + location.href +
                ' videos=' + vids + ' mediaPlayers=' + mp +
                ' iframes=' + frs.length + ' hosts=' + hosts.join(','));
            } catch (e) {}
          })();
        ''');
      } catch (_) {}
    }
  }

  void _onError(String message) {
    if (!mounted) return;
    // One error per source: sub-resource failures re-fire the
    // callback and would otherwise loop fallback forever.
    if (_pageError != null) return;
    setState(() => _pageError = message);
    // Brief readable beat, then cascade to the next server.
    Future.delayed(const Duration(milliseconds: 1200), () {
      if (mounted) _onFallback();
    });
  }

  void _onFallback() {
    if (!mounted) return;
    if (widget.sourceIndex + 1 < widget.streams.length) {
      widget.onFallback();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Switched to ${widget.streams[widget.sourceIndex + 1].label}',
            ),
          ),
        );
      }
    } else if (mounted) {
      // Terminal: every server failed. Readable card with retry
      // instead of a stuck black screen.
      setState(() {
        _exhausted = true;
        _pageError = null;
      });
    }
  }

  void _retryFromFirst() {
    setState(() {
      _exhausted = false;
      _pageError = null;
    });
    widget.onSelectSource(0);
  }

  @override
  Widget build(BuildContext context) {
    if (_web == null) {
      return const Center(
        child: CircularProgressIndicator(color: Colors.white70),
      );
    }
    // Keyed by stream: rotation rebuilds reuse the same WebView
    // instead of reloading the embed (which stalls playback).
    return Stack(
      children: [
        WebViewWidget(
          key: ValueKey('webview-${widget.streams[widget.sourceIndex].url}'),
          controller: _web!,
        ),
        // Readable error over the video — never a silent black
        // screen. Auto-advances; doubles as the failure signal.
        if (_pageError != null && !_exhausted)
          Positioned.fill(
            child: Container(
              color: Colors.black.withValues(alpha: 0.85),
              padding: const EdgeInsets.all(24),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.cloud_off,
                      color: Colors.white70,
                      size: 40,
                    ),
                    const SizedBox(height: 10),
                    const Text(
                      'Server hiccup — switching…',
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      _pageError!,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white54,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        // Terminal: all servers failed. White-on-black card with
        // retry — never stuck on black.
        if (_exhausted)
          Positioned.fill(
            child: Container(
              color: Glass.bgBottom,
              padding: const EdgeInsets.all(24),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.cloud_off,
                      color: Colors.white70,
                      size: 48,
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'All servers failed for this title.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                        fontSize: 16,
                      ),
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      'Check your connection and try again.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.white54, fontSize: 13),
                    ),
                    const SizedBox(height: 16),
                    FilledButton.tonal(
                      onPressed: _retryFromFirst,
                      child: const Text('Try again'),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}
