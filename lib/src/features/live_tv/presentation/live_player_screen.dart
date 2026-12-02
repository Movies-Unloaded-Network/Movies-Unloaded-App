import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../../core/haptics/app_haptics.dart';
import '../../../core/media/av_control.dart';
import '../../../core/media/media_notification.dart';
import '../../../core/pip/pip.dart';
import '../../../core/theme/glass.dart';
import '../../../data/live_tv/live_tv_repo.dart';
import '../../../data/local/prefs.dart';

const _accent = Glass.accent;

enum _GestureBar { none, brightness, volume }

/// Arguments for the live player route: the channel list (filtered view
/// the user tapped from) plus the starting index, so the up-next list
/// and prev/next zapping walk exactly what they were browsing.
class LivePlayerArgs {
  const LivePlayerArgs({
    required this.channels,
    required this.index,
    this.title,
  });

  final List<LiveChannel> channels;
  final int index;

  /// Country / category label the list came from, e.g. "India", "News".
  final String? title;
}

class LivePlayerScreen extends StatefulWidget {
  const LivePlayerScreen({super.key, required this.args});

  final LivePlayerArgs args;

  @override
  State<LivePlayerScreen> createState() => _LivePlayerScreenState();
}

class _LivePlayerScreenState extends State<LivePlayerScreen>
    with WidgetsBindingObserver {
  late final Player _player;
  late final VideoController _controller;
  final List<StreamSubscription<dynamic>> _subs = [];
  final ScrollController _panelScroll = ScrollController();

  late int _index;
  bool _buffering = true;
  bool _playing = false;
  String? _error;
  bool _controlsVisible = true;
  bool _panelOpen = false;
  bool _cardsOpen = false;
  bool _muted = false;
  bool _fill = false;

  /// User PiP preference, cached so the playback stream can gate on it.
  bool _pipPref = true;
  // Quality: Auto keeps the max available variant; manual pick locks a
  // height across sources and channels.
  bool _auto = true;
  int? _manualH;
  List<VideoTrack> _variants = const [];
  bool _qualityOpen = false;
  Timer? _hideTimer;
  Timer? _errorTimer;
  Timer? _stallTimer;
  Timer? _stallLoop;
  DateTime? _lastProgress;
  int _lastPosMs = 0;
  int _streamIdx = 0;
  double _dragDy = 0;

  // System AV: gestures adjust the actual window brightness and music
  // stream volume, exactly like the offline player. Both are restored on
  // exit by AvControl.restore().
  double _volume = 1;
  double _brightness = 1;
  _GestureBar _gestureBar = _GestureBar.none;
  bool _gestureHudVisible = false;
  double _gestureStartValue = 1;
  double _gestureTotalDy = 0;
  Timer? _gestureHudTimer;
  Timer? _avSyncTimer;
  bool _avSyncInFlight = false;

  double get _volumeLevel => _muted ? 0.0 : _volume;

  // Playback notification (background audio controls).
  bool _notifShown = false;
  bool _notifPlaying = false;
  String _notifTitle = '';

  List<LiveChannel> get _channels => widget.args.channels;
  LiveChannel get _channel => _channels[_index.clamp(0, _channels.length - 1)];

  String get _listTitle {
    final t = widget.args.title?.trim();
    return (t == null || t.isEmpty) ? 'More channels' : 'More in $t';
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Pip.inPip.addListener(_onPipModeChanged);
    unawaited(Prefs.pipFromStore().then((v) => _pipPref = v));
    _index = widget.args.index.clamp(0, widget.args.channels.length - 1);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    // Live TV plays fullscreen landscape — no portrait layout.
    SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    // 64 MiB demuxer cache (media_kit default is 32 MiB) — live streams
    // rode the 1s read-ahead default and stalled on every jitter.
    _player = Player(
      configuration: PlayerConfiguration(bufferSize: 64 * 1024 * 1024),
    );
    _controller = VideoController(_player);
    unawaited(_initSystemAv());
    _subs.add(
      _player.stream.buffering.listen((b) {
        if (!mounted) return;
        setState(() => _buffering = b);
        // Started buffering after the hide timer fired: re-arm so controls
        // still fade once playback actually begins.
        if (!b) _armHide();
      }),
    );
    _subs.add(
      _player.stream.playing.listen((p) {
        if (!mounted) return;
        setState(() => _playing = p);
        if (p) _armHide();
        unawaited(Pip.setAutoEnter(p && _pipPref));
        _syncMediaNotification();
      }),
    );
    _subs.add(
      _player.stream.position.listen((p) {
        final ms = p.inMilliseconds;
        if (ms <= _lastPosMs + 200) return;
        if (_lastPosMs == 0) _stallTimer?.cancel();
        _lastPosMs = ms;
        _lastProgress = DateTime.now();
        if (_error != null && mounted) {
          // Playback resumed on its own — drop the stale error card.
          setState(() => _error = null);
          _armHide();
        }
      }),
    );
    _subs.add(
      _player.stream.error.listen((e) {
        if (!mounted || e.isEmpty) return;
        _onStreamError();
      }),
    );
    _subs.add(
      _player.stream.tracks.listen((t) {
        if (!mounted) return;
        final next = _readVariants(t);
        final same =
            next.length == _variants.length && next.every(_variants.contains);
        if (same) return;
        setState(() => _variants = next);
        _applyQuality();
      }),
    );
    // Mid-play watchdog: mpv does not raise errors for an indefinite
    // buffering spiral — if the picture froze with the spinner up for
    // 15s+, this mirror is effectively dead. Move to the next source.
    _stallLoop = Timer.periodic(const Duration(seconds: 6), (_) {
      if (!mounted || _error != null || !_buffering) return;
      final last = _lastProgress;
      if (last == null) return;
      if (DateTime.now().difference(last) < const Duration(seconds: 15)) {
        return;
      }
      _onStreamFailed();
    });
    // Tune the engine BEFORE the first open so every option lands.
    unawaited(
      Future<void>(() async {
        await _configureEngine();
        _open(_index);
      }),
    );
  }

  Future<void> _initSystemAv() async {
    final state = await AvControl.enter();
    if (!mounted) return;
    setState(() {
      _volume = state.volume;
      _brightness = state.brightness;
      _muted = _volume <= 0.001;
    });
    // media_kit stays at unity; the device music stream is the only
    // volume stage, so hardware keys and the edge gesture agree.
    try {
      await _player.setVolume(100);
    } catch (_) {}
    _avSyncTimer?.cancel();
    _avSyncTimer = Timer.periodic(
      const Duration(milliseconds: 450),
      (_) => unawaited(_syncSystemAv()),
    );
  }

  /// Follows live system changes (hardware volume keys, Quick Settings
  /// brightness) so the first gesture always starts from the real level.
  /// Skipped while a gesture is driving the value, to avoid fighting it.
  Future<void> _syncSystemAv() async {
    if (!mounted || _avSyncInFlight || _gestureBar != _GestureBar.none) {
      return;
    }
    _avSyncInFlight = true;
    final state = await AvControl.readState();
    _avSyncInFlight = false;
    if (!mounted || state == null || _gestureBar != _GestureBar.none) return;
    final volume = state.volume;
    final brightness = state.brightness;
    final muted = volume <= 0.001;
    if ((volume - _volume).abs() < 0.001 &&
        (brightness - _brightness).abs() < 0.001 &&
        muted == _muted) {
      return;
    }
    setState(() {
      _volume = volume;
      _brightness = brightness;
      _muted = muted;
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_syncSystemAv());
      return;
    }
    // Background play: live audio keeps running when enabled, so the
    // channel behaves like a radio; otherwise it stops on leave.
    if (state != AppLifecycleState.paused) return;
    if (Pip.inPip.value || Pip.willAutoEnter) return;
    unawaited(
      Prefs.backgroundPlayFromStore().then((keep) {
        if (keep) return;
        try {
          unawaited(_player.pause());
        } catch (_) {}
      }),
    );
  }

  /// PiP shows the channel only: panel, cards and chrome are closed when
  /// the window opens.
  void _onPipModeChanged() {
    if (!mounted) return;
    if (Pip.inPip.value) {
      _hideTimer?.cancel();
      _gestureHudTimer?.cancel();
      setState(() {
        _panelOpen = false;
        _cardsOpen = false;
        _qualityOpen = false;
        _controlsVisible = false;
        _gestureHudVisible = false;
        _gestureBar = _GestureBar.none;
      });
    } else {
      setState(() {});
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    Pip.inPip.removeListener(_onPipModeChanged);
    _hideMediaNotification();
    _hideTimer?.cancel();
    _gestureHudTimer?.cancel();
    _avSyncTimer?.cancel();
    _errorTimer?.cancel();
    _stallTimer?.cancel();
    _stallLoop?.cancel();
    // Leave the phone exactly as it was: window brightness and the
    // music-stream volume go back to the values captured on open.
    unawaited(AvControl.restore());
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    try {
      _player.dispose();
    } catch (_) {}
    unawaited(Pip.setAutoEnter(false));
    SystemChrome.setPreferredOrientations(const [DeviceOrientation.portraitUp]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  Future<void> _open(int i) async {
    if (_channels.isEmpty) return;
    setState(() {
      _index = i.clamp(0, _channels.length - 1);
      _streamIdx = 0;
      _error = null;
      _buffering = true;
      _qualityOpen = false;
      _variants = const [];
    });
    // Retitle the notification immediately on a zap — the next stream
    // takes a moment to start and the old channel name would linger.
    _syncMediaNotification(force: true);
    await _play();
  }

  // ---------------------------------------------------------------
  // Playback notification (foreground service + MediaSession).
  // ---------------------------------------------------------------

  bool get _canZap => _channels.length > 1;

  /// Mirrors the live player into the media notification: channel name,
  /// group, logo and play state, with prev/next mapped to channel zapping.
  void _syncMediaNotification({bool force = false}) {
    if (!_notifShown) {
      // Wait for the first real frame of audio before posting, so a dead
      // channel doesn't flash an empty player in the shade.
      if (!_playing) return;
      _notifShown = true;
      _notifPlaying = true;
      _notifTitle = _channel.name;
      MediaNotification.onAction = _onMediaAction;
      unawaited(
        MediaNotification.show(
          title: _channel.name,
          subtitle: _channel.group ?? 'Live TV',
          playing: true,
          canNext: _canZap,
          canPrev: _canZap,
          // Live: no scrub bar — the card offers channel zap instead.
          canSeek: false,
          art: _channel.logo ?? '',
        ),
      );
      return;
    }
    if (!force && _playing == _notifPlaying && _channel.name == _notifTitle) {
      return;
    }
    _notifPlaying = _playing;
    _notifTitle = _channel.name;
    unawaited(
      MediaNotification.update(
        title: _channel.name,
        subtitle: _channel.group ?? 'Live TV',
        playing: _playing,
        canNext: _canZap,
        canPrev: _canZap,
        // Live: no scrub bar — the card offers channel zap instead.
        canSeek: false,
        art: _channel.logo ?? '',
      ),
    );
  }

  void _onMediaAction(String action) {
    if (!mounted) return;
    switch (action) {
      case 'play':
        unawaited(_player.play());
      case 'pause':
        unawaited(_player.pause());
      case 'next':
        _zap(1);
      case 'previous':
        _zap(-1);
      case 'stop':
        unawaited(_player.pause());
        _hideMediaNotification();
        if (WidgetsBinding.instance.lifecycleState ==
            AppLifecycleState.resumed) {
          final nav = Navigator.of(context);
          if (nav.canPop()) nav.maybePop();
        }
    }
  }

  void _hideMediaNotification() {
    if (!_notifShown) return;
    _notifShown = false;
    if (MediaNotification.onAction == _onMediaAction) {
      MediaNotification.onAction = null;
    }
    unawaited(MediaNotification.hide());
  }

  /// One-time libmpv tuning for live streams: a generous read-ahead so
  /// jitter never reaches the screen, HTTP reconnects so a transient
  /// segment failure doesn't kill the mirror, fail-fast network timeouts
  /// so dead mirrors hand over to the next source, and an initial cache
  /// fill before playback starts so the first seconds play cleanly.
  Future<void> _configureEngine() async {
    final platform = _player.platform;
    if (platform is! NativePlayer) return;
    Future<void> set(String key, String value) async {
      try {
        await platform.setProperty(key, value);
      } catch (_) {}
    }

    await set('demuxer-readahead-secs', '20');
    await set('cache-pause-initial', 'yes');
    await set('cache-pause-wait', '3');
    await set('network-timeout', '20');
    await set(
      'stream-lavf-o',
      'reconnect=1,reconnect_streamed=1,reconnect_delay_max=5',
    );
  }

  /// Opens the currently selected source of the current channel. The
  /// stall watchdog and error handler advance to the next source when
  /// this one turns out to be dead.
  Future<void> _play() async {
    final sources = _channel.streams;
    final src = sources[_streamIdx.clamp(0, sources.length - 1)];
    _errorTimer?.cancel();
    _stallTimer?.cancel();
    _lastProgress = null;
    _lastPosMs = 0;
    setState(() {
      _error = null;
      _buffering = true;
    });
    // A source that never produces a single position update is dead
    // even if it fails silently (no error event).
    _stallTimer = Timer(const Duration(seconds: 12), () {
      if (!mounted || _error != null || _lastPosMs > 0) return;
      _onStreamFailed();
    });
    try {
      await _player.open(Media(src.url, httpHeaders: src.httpHeaders));
    } catch (_) {
      if (mounted) _onStreamFailed();
      return;
    }
    _armHide();
  }

  /// The current source is dead — error, stall or failed open. iptv-org
  /// lists several URLs per channel, so advance to the next one instead
  /// of giving up. Only when every source is exhausted show the card.
  void _onStreamFailed() {
    if (!mounted || _error != null) return;
    if (_streamIdx + 1 < _channel.streams.length) {
      setState(() => _streamIdx++);
      // ignore: discarded_futures
      _play();
      return;
    }
    setState(() {
      _error = 'Stream unavailable — it may be offline or geo-blocked.';
    });
  }

  void _zap(int dir) {
    if (_channels.length < 2) return;
    AppHaptics.light();
    final next = (_index + dir) % _channels.length;
    _open(next < 0 ? _channels.length - 1 : next);
  }

  void _enterPip() {
    AppHaptics.light();
    unawaited(Pip.enter(width: 16, height: 9));
    _armHide();
  }

  /// media_kit reports every demuxer/decode hiccup on the error stream —
  /// including benign ones while the picture keeps playing. Only surface
  /// the error card when playback actually stalls: ignore errors while
  /// position is still advancing, and otherwise wait a grace window
  /// (live reconnects often recover by themselves).
  void _onStreamError() {
    final last = _lastProgress;
    if (last != null &&
        DateTime.now().difference(last) < const Duration(seconds: 2)) {
      return;
    }
    _errorTimer?.cancel();
    _errorTimer = Timer(const Duration(seconds: 3), () {
      if (!mounted || _error != null) return;
      final resumed = _lastProgress;
      if (resumed != null &&
          DateTime.now().difference(resumed) < const Duration(seconds: 3)) {
        return;
      }
      _onStreamFailed();
    });
  }

  void _armHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(milliseconds: 2200), () {
      if (mounted &&
          !_buffering &&
          _error == null &&
          !_panelOpen &&
          !_cardsOpen &&
          !_qualityOpen) {
        setState(() => _controlsVisible = false);
      }
    });
  }

  void _toggleControls() {
    if (_qualityOpen) {
      setState(() => _qualityOpen = false);
      _armHide();
      return;
    }
    if (_panelOpen) {
      setState(() => _panelOpen = false);
      _armHide();
      return;
    }
    if (_cardsOpen) {
      _closeCards();
      return;
    }
    setState(() => _controlsVisible = !_controlsVisible);
    if (_controlsVisible) _armHide();
  }

  /// Swipe-up channel picker: a grid of channel cards sliding up from the
  /// bottom, instead of zapping to the next channel on swipe up.
  void _openCards() {
    if (_cardsOpen) return;
    AppHaptics.selection();
    _hideTimer?.cancel();
    setState(() {
      _cardsOpen = true;
      _panelOpen = false;
      _controlsVisible = true;
    });
  }

  void _closeCards() {
    if (!_cardsOpen) return;
    setState(() => _cardsOpen = false);
    _armHide();
  }

  void _togglePanel() {
    AppHaptics.selection();
    setState(() {
      _panelOpen = !_panelOpen;
      _controlsVisible = true;
      if (_panelOpen) _cardsOpen = false;
    });
    if (_panelOpen) {
      _hideTimer?.cancel();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_panelScroll.hasClients) return;
        final target = ((_index - 2).clamp(0, _channels.length)) * 74.0;
        _panelScroll.jumpTo(
          target.clamp(0.0, _panelScroll.position.maxScrollExtent),
        );
      });
    } else {
      _armHide();
    }
  }

  Future<void> _togglePlay() async {
    AppHaptics.selection();
    if (_playing) {
      await _player.pause();
    } else {
      await _player.play();
    }
    _armHide();
  }

  Future<void> _toggleMute() async {
    AppHaptics.selection();
    if (_muted || _volume <= 0.001) {
      final target = _volume > 0.001 ? _volume : 1.0;
      setState(() {
        _volume = target;
        _muted = false;
      });
      await AvControl.setVolume(target);
    } else {
      setState(() => _muted = true);
      await AvControl.setVolume(0);
    }
    _armHide();
  }

  // VLC/offline-player-style vertical gestures, split 35/30/35: the left
  // 35% changes the real window brightness, the right 35% the device
  // music volume. The centre 30% is deliberately neutral for AV so a
  // thumb resting on the middle of the screen cannot dim or mute it;
  // an upward swipe there still opens the channel card grid.
  void _onVerticalDragStart(DragStartDetails d) {
    if (_panelOpen || _qualityOpen || _cardsOpen) return;
    _gestureHudTimer?.cancel();
    final size = MediaQuery.sizeOf(context);
    if (d.localPosition.dy >= size.height * 0.86) {
      setState(() {
        _gestureBar = _GestureBar.none;
        _gestureHudVisible = false;
      });
      _dragDy = 0;
      return;
    }
    final x = d.localPosition.dx / size.width;
    final brightness = x < 0.35;
    final volume = x > 0.65;
    if (!brightness && !volume) {
      setState(() {
        _gestureBar = _GestureBar.none;
        _gestureHudVisible = false;
      });
      _dragDy = 0;
      return;
    }
    setState(() {
      _gestureBar = volume ? _GestureBar.volume : _GestureBar.brightness;
      _gestureHudVisible = true;
      _gestureStartValue = volume ? _volumeLevel : _brightness;
      _gestureTotalDy = 0;
    });
  }

  void _onVerticalDragUpdate(DragUpdateDetails d) {
    if (_panelOpen || _qualityOpen || _cardsOpen) return;
    if (_gestureBar != _GestureBar.none) {
      final h = MediaQuery.sizeOf(context).height;
      _gestureTotalDy += d.delta.dy;
      // Up increases. A 65% screen-height swipe spans the full range.
      final value = (_gestureStartValue - _gestureTotalDy / (h * 0.65)).clamp(
        0.0,
        1.0,
      );
      if (_gestureBar == _GestureBar.volume) {
        if ((value - _volumeLevel).abs() < 0.001) return;
        setState(() {
          _volume = value;
          _muted = value <= 0.001;
        });
        unawaited(AvControl.setVolume(value));
      } else {
        if ((value - _brightness).abs() < 0.001) return;
        setState(() => _brightness = value);
        unawaited(AvControl.setBrightness(value));
      }
      return;
    }
    _dragDy += d.delta.dy;
  }

  void _onVerticalDragEnd(DragEndDetails d) {
    if (_gestureBar != _GestureBar.none) {
      _finishVerticalGesture();
      return;
    }
    if (_panelOpen || _qualityOpen || _cardsOpen) {
      _dragDy = 0;
      return;
    }
    final v = d.primaryVelocity ?? 0;
    final dy = _dragDy;
    _dragDy = 0;
    // Distance OR velocity: slow deliberate swipes should open the card
    // view too, not just fast flings.
    if (v < -250 || dy < -90) {
      _openCards();
    } else if (v > 250 || dy > 90) {
      _closeCards();
    }
  }

  void _onVerticalDragCancel() {
    _dragDy = 0;
    _finishVerticalGesture();
  }

  void _finishVerticalGesture() {
    if (_gestureBar == _GestureBar.none) return;
    _gestureHudTimer?.cancel();
    _gestureHudTimer = Timer(const Duration(milliseconds: 650), () {
      if (!mounted) return;
      setState(() {
        _gestureHudVisible = false;
        _gestureBar = _GestureBar.none;
      });
    });
  }

  /// Distinct video variants reported by the stream (HLS masters expose
  /// one video track per variant); pseudo auto/no tracks and tracks
  /// without a resolution are ignored, duplicates collapse to the
  /// highest-bitrate one, sorted best first.
  List<VideoTrack> _readVariants(Tracks tracks) {
    final byH = <int, VideoTrack>{};
    for (final v in tracks.video) {
      if (v.id == 'auto' || v.id == 'no') continue;
      final h = v.h ?? 0;
      if (h <= 0) continue;
      final prev = byH[h];
      if (prev == null || (v.bitrate ?? 0) > (prev.bitrate ?? 0)) {
        byH[h] = v;
      }
    }
    final out = byH.values.toList()
      ..sort((a, b) => (b.h ?? 0).compareTo(a.h ?? 0));
    return out;
  }

  Future<void> _applyQuality() async {
    if (!mounted || _variants.isEmpty) return;
    VideoTrack? want;
    if (_auto) {
      want = _variants.first;
    } else {
      final manual = _manualH;
      if (manual == null) return;
      for (final t in _variants) {
        if (t.h == manual) {
          want = t;
          break;
        }
      }
    }
    if (want == null) return;
    if (_player.state.track.video.id == want.id) return;
    try {
      await _player.setVideoTrack(want);
    } catch (_) {}
  }

  String get _qualityLabel {
    if (_auto) {
      final h = _variants.isEmpty ? null : _variants.first.h;
      return h == null ? 'Auto' : 'Auto ${h}p';
    }
    final manual = _manualH;
    return manual == null ? 'Auto' : '${manual}p';
  }

  void _toggleQuality() {
    AppHaptics.selection();
    setState(() {
      _qualityOpen = !_qualityOpen;
      _controlsVisible = true;
      if (_qualityOpen) {
        _panelOpen = false;
        _cardsOpen = false;
        _hideTimer?.cancel();
      }
    });
    if (!_qualityOpen) _armHide();
  }

  Future<void> _pickQuality(VideoTrack? track) async {
    AppHaptics.selection();
    setState(() {
      _qualityOpen = false;
      if (track == null) {
        _auto = true;
        _manualH = null;
      } else {
        _auto = false;
        _manualH = track.h;
      }
    });
    await _applyQuality();
    if (mounted) _armHide();
  }

  Widget _qualityPanel() {
    final cur = _player.state.track.video;
    final rows = <Widget>[
      _qualityRow(null, 'Auto (max)', _auto),
      for (final v in _variants)
        _qualityRow(v, '${v.h}p', !_auto && cur.id == v.id),
    ];
    return Material(
      color: const Color(0xF2101015),
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 224, maxHeight: 320),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Colors.white12),
        ),
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(14, 8, 14, 6),
                child: Text(
                  'Quality',
                  style: TextStyle(
                    color: Colors.white38,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.2,
                  ),
                ),
              ),
              ...rows,
            ],
          ),
        ),
      ),
    );
  }

  Widget _qualityRow(VideoTrack? track, String label, bool selected) {
    return InkWell(
      onTap: () => _pickQuality(track),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  color: selected ? _accent : Colors.white70,
                  fontSize: 12.5,
                  fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                ),
              ),
            ),
            if (selected)
              const Icon(Icons.check_rounded, color: _accent, size: 16),
          ],
        ),
      ),
    );
  }

  Widget _gestureHud() {
    final brightness = _gestureBar == _GestureBar.brightness;
    final value = (brightness ? _brightness : _volumeLevel).clamp(0.0, 1.0);
    final percent = (value * 100).round();
    final icon = brightness
        ? (value < 0.35
              ? Icons.brightness_low_rounded
              : Icons.brightness_6_rounded)
        : (value == 0
              ? Icons.volume_off_rounded
              : value < 0.5
              ? Icons.volume_down_rounded
              : Icons.volume_up_rounded);
    return IgnorePointer(
      child: Align(
        alignment: brightness ? Alignment.centerLeft : Alignment.centerRight,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 28),
          child: Container(
            width: 54,
            padding: const EdgeInsets.symmetric(vertical: 12),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.58),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: Colors.white12),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, color: Colors.white, size: 18),
                const SizedBox(height: 10),
                SizedBox(
                  width: 26,
                  height: 152,
                  child: CustomPaint(painter: _GestureBarPainter(value: value)),
                ),
                const SizedBox(height: 8),
                Text(
                  '$percent%',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  brightness ? 'Brightness' : 'Volume',
                  style: const TextStyle(
                    color: Colors.white54,
                    fontSize: 8.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_channels.isEmpty) {
      return const Scaffold(backgroundColor: Colors.black);
    }
    final panelWidth = (MediaQuery.of(context).size.width * 0.42)
        .clamp(320.0, 460.0)
        .toDouble();
    final sheetHeight = (MediaQuery.of(context).size.height * 0.78)
        .clamp(240.0, 560.0)
        .toDouble();
    final pad = MediaQuery.of(context).padding;
    final inPip = Pip.inPip.value;
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          Video(
            controller: _controller,
            controls: NoVideoControls,
            // Live audio is allowed to continue when the app is
            // backgrounded (Settings â†’ Background play owns that).
            pauseUponEnteringBackgroundMode: false,
            fit: _fill ? BoxFit.cover : BoxFit.contain,
          ),
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _toggleControls,
              onDoubleTap: () {
                if (!_panelOpen) _togglePlay();
              },
              onHorizontalDragEnd: (d) {
                if (_panelOpen || _qualityOpen) return;
                final v = d.primaryVelocity ?? 0;
                if (v < -250) {
                  _zap(1);
                } else if (v > 250) {
                  _zap(-1);
                }
              },
              onVerticalDragStart: _onVerticalDragStart,
              onVerticalDragUpdate: _onVerticalDragUpdate,
              onVerticalDragEnd: _onVerticalDragEnd,
              onVerticalDragCancel: _onVerticalDragCancel,
              child: const SizedBox.expand(),
            ),
          ),
          if (_buffering && _error == null && !inPip)
            const Center(child: CircularProgressIndicator(color: _accent)),
          if (_error != null) _errorLayer(),
          if (_gestureHudVisible && !inPip) _gestureHud(),
          if (!_panelOpen && !_cardsOpen)
            AnimatedOpacity(
              opacity: _controlsVisible && !inPip ? 1 : 0,
              duration: const Duration(milliseconds: 180),
              child: IgnorePointer(
                ignoring: !_controlsVisible || inPip,
                child: _overlay(),
              ),
            ),
          if (_qualityOpen &&
              _controlsVisible &&
              !_panelOpen &&
              !_cardsOpen &&
              !inPip)
            Align(
              alignment: Alignment.bottomLeft,
              child: Padding(
                padding: EdgeInsets.only(left: 16, bottom: pad.bottom + 96),
                child: _qualityPanel(),
              ),
            ),
          // Scrim behind the up-next panel.
          IgnorePointer(
            ignoring: !_panelOpen,
            child: AnimatedOpacity(
              opacity: _panelOpen ? 1 : 0,
              duration: const Duration(milliseconds: 200),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _togglePanel,
                child: Container(color: Colors.black.withValues(alpha: 0.35)),
              ),
            ),
          ),
          AnimatedPositioned(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            top: 0,
            bottom: 0,
            right: _panelOpen && !inPip ? 0 : -(panelWidth + 8),
            width: panelWidth,
            child: _panel(),
          ),
          // Card view: swiping up slides this channel grid over the player.
          IgnorePointer(
            ignoring: !_cardsOpen,
            child: AnimatedOpacity(
              opacity: _cardsOpen ? 1 : 0,
              duration: const Duration(milliseconds: 200),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _closeCards,
                child: Container(color: Colors.black.withValues(alpha: 0.45)),
              ),
            ),
          ),
          AnimatedPositioned(
            duration: const Duration(milliseconds: 240),
            curve: Curves.easeOutCubic,
            left: 0,
            right: 0,
            height: sheetHeight,
            bottom: _cardsOpen && !inPip ? 0 : -(sheetHeight + 24),
            child: _cardsView(),
          ),
        ],
      ),
    );
  }

  Widget _errorLayer() {
    return Center(
      child: Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: const Color(0xE61A1A20),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: Colors.white12),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.signal_wifi_off_rounded,
              color: Colors.white54,
              size: 36,
            ),
            const SizedBox(height: 10),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 320),
              child: Text(
                _error!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white70, fontSize: 13),
              ),
            ),
            const SizedBox(height: 14),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                FilledButton.icon(
                  style: FilledButton.styleFrom(backgroundColor: _accent),
                  onPressed: () => _open(_index),
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('Retry'),
                ),
                const SizedBox(width: 10),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.white,
                    side: const BorderSide(color: Colors.white24),
                  ),
                  onPressed: () => _zap(1),
                  icon: const Icon(Icons.skip_next_rounded, size: 18),
                  label: const Text('Next'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _overlay() {
    return Column(
      children: [
        _topBar(),
        const Spacer(),
        Center(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _roundBtn(
                Icons.skip_previous_rounded,
                () => _zap(-1),
                tooltip: 'Previous',
              ),
              const SizedBox(width: 22),
              _roundBtn(
                _playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                _togglePlay,
                big: true,
                tooltip: _playing ? 'Pause' : 'Play',
              ),
              const SizedBox(width: 22),
              _roundBtn(
                Icons.skip_next_rounded,
                () => _zap(1),
                tooltip: 'Next',
              ),
            ],
          ),
        ),
        const Spacer(),
        _bottomBar(),
      ],
    );
  }

  Widget _topBar() {
    final pad = MediaQuery.of(context).padding;
    return Container(
      padding: EdgeInsets.fromLTRB(
        pad.left + 8,
        pad.top + 6,
        pad.right + 8,
        14,
      ),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xCC000000), Color(0x00000000)],
        ),
      ),
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
            onPressed: () {
              AppHaptics.selection();
              if (context.canPop()) {
                context.pop();
              } else {
                Navigator.of(context).maybePop();
              }
            },
          ),
          const Icon(Icons.live_tv_rounded, color: _accent, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _channel.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if ((_channel.group ?? '').isNotEmpty ||
                    _channel.streams.length > 1)
                  Text(
                    [
                      if ((_channel.group ?? '').isNotEmpty)
                        _channel.group!.replaceAll(';', ' · '),
                      '${_index + 1}/${_channels.length}',
                      if (_channel.streams.length > 1)
                        'source ${_streamIdx + 1}/${_channel.streams.length}',
                    ].join('  ·  '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white54, fontSize: 11),
                  ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Channels',
            icon: const Icon(
              Icons.grid_view_rounded,
              color: Colors.white70,
              size: 20,
            ),
            onPressed: _openCards,
          ),
        ],
      ),
    );
  }

  Widget _bottomBar() {
    final pad = MediaQuery.of(context).padding;
    return Container(
      padding: EdgeInsets.fromLTRB(
        pad.left + 20,
        26,
        pad.right + 20,
        pad.bottom + 12,
      ),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x00000000), Color(0xCC000000)],
        ),
      ),
      child: Row(
        children: [
          _pillBtn(
            Icons.playlist_play_rounded,
            'Up next',
            _togglePanel,
            accent: true,
          ),
          const SizedBox(width: 10),
          _pillBtn(
            _muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
            _muted ? 'Unmute' : 'Mute',
            _toggleMute,
          ),
          const SizedBox(width: 10),
          _pillBtn(
            _fill ? Icons.fit_screen_rounded : Icons.aspect_ratio_rounded,
            _fill ? 'Fit' : 'Zoom',
            () {
              AppHaptics.selection();
              setState(() => _fill = !_fill);
              _armHide();
            },
          ),
          if (_variants.length > 1) ...[
            const SizedBox(width: 10),
            _pillBtn(
              Icons.hd_rounded,
              _qualityLabel,
              _toggleQuality,
              accent: _qualityOpen,
            ),
          ],
          const SizedBox(width: 10),
          _pillBtn(Icons.picture_in_picture_alt_rounded, 'PiP', _enterPip),
          const Spacer(),
          if (_buffering && _error == null)
            const Padding(
              padding: EdgeInsets.only(right: 12),
              child: SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(
                  color: Colors.white54,
                  strokeWidth: 2,
                ),
              ),
            ),
          _pillBtn(Icons.skip_previous_rounded, 'Prev', () => _zap(-1)),
          const SizedBox(width: 10),
          _pillBtn(Icons.skip_next_rounded, 'Next', () => _zap(1)),
        ],
      ),
    );
  }

  /// YouTube-style "up next" side panel: rounded logo thumbnails with
  /// the channel name and group, the playing one marked NOW PLAYING.
  Widget _panel() {
    return Container(
      decoration: const BoxDecoration(
        color: Color(0xF2101015),
        border: Border(left: BorderSide(color: Colors.white12)),
      ),
      child: Column(
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(
              14,
              MediaQuery.of(context).padding.top + 8,
              8,
              8,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _listTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      Text(
                        '${_channels.length} channels',
                        style: const TextStyle(
                          color: Colors.white38,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: const Icon(
                    Icons.close_rounded,
                    color: Colors.white54,
                    size: 20,
                  ),
                  onPressed: _togglePanel,
                ),
              ],
            ),
          ),
          const Divider(height: 1, color: Colors.white12),
          Expanded(
            child: ListView.builder(
              controller: _panelScroll,
              physics: const BouncingScrollPhysics(),
              padding: const EdgeInsets.symmetric(vertical: 6),
              itemCount: _channels.length,
              itemBuilder: (_, i) => _panelRow(i),
            ),
          ),
        ],
      ),
    );
  }

  Widget _panelRow(int i) {
    final ch = _channels[i];
    final current = i == _index;
    return InkWell(
      onTap: () {
        AppHaptics.selection();
        _open(i);
        _togglePanel();
      },
      child: Container(
        height: 74,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        color: current ? _accent.withValues(alpha: 0.10) : null,
        child: Row(
          children: [
            Container(
              width: 100,
              height: 56,
              decoration: BoxDecoration(
                color: const Color(0xFF1A1A20),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: current
                      ? _accent.withValues(alpha: 0.6)
                      : Colors.white10,
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: (ch.logo == null || ch.logo!.isEmpty)
                  ? const Icon(
                      Icons.tv_rounded,
                      color: Colors.white24,
                      size: 22,
                    )
                  : CachedNetworkImage(
                      imageUrl: ch.logo!,
                      fit: BoxFit.contain,
                      fadeInDuration: const Duration(milliseconds: 100),
                      errorWidget: (_, _, _) => const Icon(
                        Icons.tv_rounded,
                        color: Colors.white24,
                        size: 22,
                      ),
                    ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    ch.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: current ? Colors.white : Colors.white70,
                      fontSize: 12.5,
                      height: 1.2,
                      fontWeight: current ? FontWeight.w700 : FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    current
                        ? 'NOW PLAYING'
                        : (ch.group ?? '').replaceAll(';', ' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: current ? _accent : Colors.white38,
                      fontSize: 10.5,
                      fontWeight: current ? FontWeight.w800 : FontWeight.w500,
                      letterSpacing: current ? 0.6 : 0,
                    ),
                  ),
                ],
              ),
            ),
            if (current)
              const Icon(Icons.graphic_eq_rounded, color: _accent, size: 20)
            else
              const Icon(
                Icons.play_arrow_rounded,
                color: Colors.white24,
                size: 20,
              ),
          ],
        ),
      ),
    );
  }

  /// Swipe-up channel picker sheet: the whole list as a grid of cards,
  /// the playing one outlined in accent. Tap a card to switch channels,
  /// swipe the header down (or tap the scrim) to dismiss.
  Widget _cardsView() {
    return Container(
      decoration: const BoxDecoration(
        color: Color(0xF7101015),
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
        border: Border(top: BorderSide(color: Colors.white12)),
      ),
      child: Column(
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onVerticalDragEnd: (d) {
              if ((d.primaryVelocity ?? 0) > 200) _closeCards();
            },
            child: Column(
              children: [
                const SizedBox(height: 8),
                Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.white24,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 8, 6),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.grid_view_rounded,
                        color: _accent,
                        size: 18,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _listTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 14,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            Text(
                              '${_channels.length} channels · swipe down to close',
                              style: const TextStyle(
                                color: Colors.white38,
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        icon: const Icon(
                          Icons.close_rounded,
                          color: Colors.white54,
                          size: 20,
                        ),
                        onPressed: _closeCards,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1, color: Colors.white12),
          Expanded(
            child: GridView.builder(
              physics: const BouncingScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 16),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 6,
                mainAxisSpacing: 10,
                crossAxisSpacing: 10,
                childAspectRatio: 1.12,
              ),
              itemCount: _channels.length,
              itemBuilder: (_, i) => _card(i),
            ),
          ),
        ],
      ),
    );
  }

  Widget _card(int i) {
    final ch = _channels[i];
    final current = i == _index;
    final group = (ch.group ?? '').replaceAll(';', ' · ');
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () {
        AppHaptics.selection();
        _open(i);
        _closeCards();
      },
      child: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: current
              ? _accent.withValues(alpha: 0.12)
              : const Color(0xFF16161C),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: current ? _accent.withValues(alpha: 0.65) : Colors.white10,
          ),
        ),
        child: Column(
          children: [
            Expanded(
              child: Container(
                width: double.infinity,
                decoration: BoxDecoration(
                  color: const Color(0xFF1A1A20),
                  borderRadius: BorderRadius.circular(8),
                ),
                clipBehavior: Clip.antiAlias,
                child: (ch.logo == null || ch.logo!.isEmpty)
                    ? const Icon(
                        Icons.tv_rounded,
                        color: Colors.white24,
                        size: 20,
                      )
                    : CachedNetworkImage(
                        imageUrl: ch.logo!,
                        fit: BoxFit.contain,
                        fadeInDuration: const Duration(milliseconds: 100),
                        errorWidget: (_, _, _) => const Icon(
                          Icons.tv_rounded,
                          color: Colors.white24,
                          size: 20,
                        ),
                      ),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              ch.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: current ? Colors.white : Colors.white70,
                fontSize: 10.5,
                height: 1.15,
                fontWeight: current ? FontWeight.w700 : FontWeight.w600,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              current ? 'NOW PLAYING' : group,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: current ? _accent : Colors.white38,
                fontSize: 9.5,
                fontWeight: current ? FontWeight.w800 : FontWeight.w500,
                letterSpacing: current ? 0.5 : 0,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _roundBtn(
    IconData icon,
    VoidCallback onTap, {
    bool big = false,
    String? tooltip,
  }) {
    final size = big ? 74.0 : 56.0;
    return Tooltip(
      message: tooltip ?? '',
      child: InkWell(
        onTap: onTap,
        customBorder: const CircleBorder(),
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: big ? 0.5 : 0.4),
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white24),
          ),
          child: Icon(icon, color: Colors.white, size: big ? 38 : 28),
        ),
      ),
    );
  }

  Widget _pillBtn(
    IconData icon,
    String label,
    VoidCallback onTap, {
    bool accent = false,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(20),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: accent
              ? _accent.withValues(alpha: 0.22)
              : Colors.white.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: accent ? _accent.withValues(alpha: 0.5) : Colors.white12,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: Colors.white70, size: 16),
            const SizedBox(width: 6),
            Text(
              label,
              style: const TextStyle(
                color: Colors.white70,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _GestureBarPainter extends CustomPainter {
  const _GestureBarPainter({required this.value});

  final double value;

  @override
  void paint(Canvas canvas, Size size) {
    final x = size.width / 2;
    final background = Paint()
      ..color = Colors.white.withValues(alpha: 0.24)
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round;
    final foreground = Paint()
      ..color = _accent
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(Offset(x, 0), Offset(x, size.height), background);
    final level = value.clamp(0.0, 1.0);
    final y = size.height * (1 - level);
    canvas.drawLine(Offset(x, size.height), Offset(x, y), foreground);
  }

  @override
  bool shouldRepaint(covariant _GestureBarPainter oldDelegate) =>
      oldDelegate.value != value;
}
