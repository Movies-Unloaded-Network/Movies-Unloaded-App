import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../../core/config/app_config.dart';
import '../../../core/haptics/app_haptics.dart';
import '../../../core/media/media_notification.dart';
import '../../../core/media/media_probe.dart';
import '../../../core/pip/pip.dart';
import '../../../core/theme/glass.dart';
import '../../../core/widgets/subtitle_size_sheet.dart';
import '../../../data/download/download_manager.dart';
import '../../../data/download/viduki_links.dart';
import '../../../data/local/prefs.dart';

const _accent = Glass.accent;
const _panelColor = Color(0xF21A1A20);
const _panelHi = Color(0xFF26262E);
const _stroke = Color(0x1FFFFFFF);

enum _Fit { contain, cover, fill }

enum _GestureBar { none, brightness, volume }

enum _Panel {
  none,
  more,
  playlist,
  audio,
  subs,
  quality,
  speed,
  sleep,
  settings,
  chapters,
}

class LocalFilePlayerScreen extends ConsumerStatefulWidget {
  const LocalFilePlayerScreen({super.key, required this.filePath});
  final String filePath;

  @override
  ConsumerState<LocalFilePlayerScreen> createState() =>
      _LocalFilePlayerScreenState();
}

class _LocalFilePlayerScreenState extends ConsumerState<LocalFilePlayerScreen>
    with WidgetsBindingObserver {
  _MkvController? _video;
  String? _error;

  DlItem? _item;
  List<DlItem> _playlist = const [];
  int _playlistIndex = -1;
  String _path = '';
  ProbedMedia? _probe;
  int _probeToken = 0;

  bool _controlsVisible = true;
  bool _locked = false;
  bool _dragging = false;
  Duration _dragPos = Duration.zero;
  Timer? _hideTimer;
  Timer? _tick;
  bool _completed = false;

  double _volume = 1;
  double _dim = 0;
  double _speed = 1;
  _Fit _fit = _Fit.contain;

  _Panel _panel = _Panel.none;
  bool _autoNext = true;
  Duration? _sleepAfter;
  DateTime? _sleepUntil;
  Timer? _sleepTimer;
  _GestureBar _gestureBar = _GestureBar.none;
  bool _gestureHudVisible = false;
  double _gestureStartValue = 1;
  double _gestureTotalDy = 0;
  Timer? _gestureHudTimer;

  List<AudioTrack> _audioTracks = const [];
  List<SubtitleTrack> _subTracks = const [];
  AudioTrack? _audioSel;
  SubtitleTrack? _subSel;
  SubtitleTrack? _extTrack;
  String? _extSubName;
  Duration _subsOffset = Duration.zero;

  bool _fastActive = false;
  double _fastSpeed = 1;
  double _fastOriginX = 0;

  bool? _pipAuto;

  // Playback notification (background audio controls).
  bool _notifShown = false;
  bool _notifPlaying = false;
  int _notifPosMs = 0;
  String _notifTitle = '';

  double? _doubleTapDx;
  int _seekFxDir = 0;
  int _seekFxSeconds = 0;
  bool _seekFxOn = false;
  Timer? _seekFxTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Pip.inPip.addListener(_onPipModeChanged);
    _path = widget.filePath;
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    // Open in portrait full-screen by default. The top-bar fullscreen
    // button switches to landscape on demand, so the player never
    // surprises the user by rotating the moment Play is tapped.
    SystemChrome.setPreferredOrientations(const [DeviceOrientation.portraitUp]);
    _load(_path, first: true);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Background play: audio keeps running unless the user turned it
    // off, in which case leaving the app stops the file immediately
    // instead of bleeding audio from the player service.
    if (state == AppLifecycleState.paused) {
      // PiP takes over on leave; pausing here would freeze the window.
      if (Pip.inPip.value || Pip.willAutoEnter) return;
      final keep = ref.read(prefsProvider)?.backgroundPlay() ?? false;
      if (!keep) {
        try {
          _video?.player.pause();
        } catch (_) {}
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    Pip.inPip.removeListener(_onPipModeChanged);
    _hideMediaNotification();
    _hideTimer?.cancel();
    _tick?.cancel();
    _sleepTimer?.cancel();
    _seekFxTimer?.cancel();
    _gestureHudTimer?.cancel();
    try {
      _video?.removeListener(_onValue);
      _video?.dispose();
    } catch (_) {}
    unawaited(Pip.setAutoEnter(false));
    SystemChrome.setPreferredOrientations(const [DeviceOrientation.portraitUp]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  Future<void> _load(String path, {bool first = false}) async {
    final old = _video;
    _tick?.cancel();
    if (!first) {
      try {
        old?.removeListener(_onValue);
        await old?.dispose();
      } catch (_) {}
    }
    setState(() {
      _video = null;
      _error = null;
      _completed = false;
      _dragging = false;
      _probe = null;
    });
    _path = path;
    unawaited(_loadProbe(path));

    final mgr = ref.read(downloadManagerProvider);
    DlItem? item;
    for (final i in mgr.items.values) {
      if (i.filePath == path) {
        item = i;
        break;
      }
    }
    final done =
        mgr.items.values
            .where((i) => i.status == DlStatus.done && i.filePath.isNotEmpty)
            .toList()
          ..sort(
            (a, b) => (a.completedAt ?? DateTime(2000)).compareTo(
              b.completedAt ?? DateTime(2000),
            ),
          );
    if (mounted) {
      setState(() {
        _item = item;
        _playlist = done;
        _playlistIndex = done.indexWhere((i) => i.filePath == path);
      });
    }

    try {
      final file = File(path);
      if (!await file.exists()) {
        throw Exception('File not found — it may have been deleted.');
      }
      final v = _MkvController(path);
      v.onTracks = _onTracks;
      v.onTrack = _onTrackSel;
      await v.initialize(volume: _volume, rate: _speed);
      v.addListener(_onValue);
      if (!mounted) {
        await v.dispose();
        return;
      }
      setState(() {
        _video = v;
        _audioTracks = const [];
        _subTracks = const [];
        _audioSel = null;
        _subSel = null;
        _extTrack = null;
        _extSubName = null;
        _subsOffset = Duration.zero;
      });
      // The backend delivers the track list while initialize() is still
      // running — i.e. before _video exists — and does not re-emit it.
      // Seed from the player snapshot so the audio/subtitle panels are
      // not stuck on the empty state.
      try {
        _onTracks(v.player.state.tracks);
        _onTrackSel(v.player.state.track);
      } catch (_) {}
      await v.play();
      _tick = Timer.periodic(const Duration(milliseconds: 300), (_) {
        if (mounted && _video != null && !_dragging) setState(() {});
      });
      _armHide();
    } catch (e) {
      if (mounted) {
        setState(() => _error = '$e'.replaceFirst('Exception: ', ''));
      }
    }
  }

  Future<void> _loadProbe(String path) async {
    final token = ++_probeToken;
    final media = await MediaProbe.probe(path);
    if (!mounted || token != _probeToken || _path != path) return;
    setState(() => _probe = media);
  }

  void _onTracks(Tracks t) {
    if (!mounted) return;
    setState(() {
      _audioTracks = t.audio
          .where((a) => a.id != 'auto' && a.id != 'no')
          .toList();
      _subTracks = t.subtitle
          .where((s) => s.id != 'auto' && s.id != 'no')
          .toList();
    });
  }

  void _onTrackSel(Track t) {
    if (!mounted) return;
    setState(() {
      final a = t.audio;
      if (a.id == 'auto' || a.id == 'no') {
        if (_audioSel == null && _audioTracks.isNotEmpty) {
          _audioSel = _audioTracks.first;
        }
      } else {
        _audioSel = a;
      }
      final s = t.subtitle;
      if (s.id == 'no') {
        _subSel = null;
      } else if (s.id != 'auto') {
        _subSel = s;
      }
    });
  }

  void _onValue() {
    final v = _video;
    if (v == null || !mounted) return;
    final value = v.value;
    _syncPipAuto(value.isPlaying);
    _syncMediaNotification();
    if (value.isInitialized &&
        value.duration > Duration.zero &&
        !_completed &&
        value.position >= value.duration - const Duration(milliseconds: 250) &&
        !value.isPlaying) {
      _completed = true;
      _handleCompleted();
    }
  }

  /// PiP auto-enter follows playback: leaving the app while a video is
  /// running drops into the small window automatically.
  void _syncPipAuto(bool playing) {
    final pref = ref.read(prefsProvider)?.pip() ?? true;
    final on = playing && !_completed && pref;
    if (_pipAuto == on) return;
    _pipAuto = on;
    unawaited(Pip.setAutoEnter(on));
  }

  /// PiP must show the video only — panels, chrome and the lock are
  /// dropped the moment the window opens (and never come back until the
  /// user taps after returning).
  void _onPipModeChanged() {
    if (!mounted) return;
    if (Pip.inPip.value) {
      _hideTimer?.cancel();
      _seekFxTimer?.cancel();
      _gestureHudTimer?.cancel();
      setState(() {
        _panel = _Panel.none;
        _controlsVisible = false;
        _locked = false;
        _fastActive = false;
        _seekFxOn = false;
        _gestureHudVisible = false;
        _gestureBar = _GestureBar.none;
      });
    } else {
      setState(() {});
    }
  }

  void _enterPip() {
    AppHaptics.light();
    final ar = _video?.value.aspectRatio ?? (16 / 9);
    unawaited(Pip.enter(width: ar, height: 1));
    _armHide();
  }

  Future<void> _toggleOrientation() async {
    final landscape =
        MediaQuery.of(context).orientation == Orientation.landscape;
    if (landscape) {
      await SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.portraitUp,
      ]);
    } else {
      await SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    }
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }

  // ---------------------------------------------------------------
  // Playback notification (foreground service + MediaSession).
  // ---------------------------------------------------------------

  String get _mediaTitle {
    final t = _item?.title ?? '';
    if (t.isNotEmpty) return t;
    return _path.split(RegExp(r'[\\/]')).last;
  }

  String get _mediaSubtitle {
    final item = _item;
    if (item == null) return '';
    if (item.season != null && item.episode != null) {
      return 'S${item.season} E${item.episode}';
    }
    if (item.mediaType == 'tv') return 'Series';
    return 'Downloaded';
  }

  bool get _canPlayNext =>
      _playlistIndex >= 0 && _playlistIndex < _playlist.length - 1;

  bool get _canPlayPrev => _playlistIndex > 0;

  /// Pushes title/play state/controls to the notification. Throttled to
  /// state changes and ~5 s of progress so the player isn't spamming
  /// NotificationManager on every position tick.
  void _syncMediaNotification() {
    final v = _video;
    if (v == null || !v.value.isInitialized) return;
    final val = v.value;
    final title = _mediaTitle;
    final sub = _mediaSubtitle;
    final pos = val.position;
    final dur = val.duration;

    if (!_notifShown) {
      // Only post once playback is actually running: the "close" action
      // pauses first, and a paused first frame must not resurrect the card.
      if (!val.isPlaying) return;
      _notifShown = true;
      _notifPlaying = val.isPlaying;
      _notifPosMs = pos.inMilliseconds;
      _notifTitle = title;
      MediaNotification.onAction = _onMediaAction;
      unawaited(
        MediaNotification.show(
          title: title,
          subtitle: sub,
          playing: val.isPlaying,
          canNext: _canPlayNext,
          canPrev: _canPlayPrev,
          position: pos,
          duration: dur,
          art: AppConfig.posterUrl(_item?.posterPath),
        ),
      );
      return;
    }

    final changed =
        val.isPlaying != _notifPlaying ||
        title != _notifTitle ||
        (pos.inMilliseconds - _notifPosMs).abs() > 5000;
    if (!changed) return;
    _notifPlaying = val.isPlaying;
    _notifPosMs = pos.inMilliseconds;
    _notifTitle = title;
    unawaited(
      MediaNotification.update(
        title: title,
        subtitle: sub,
        playing: val.isPlaying,
        canNext: _canPlayNext,
        canPrev: _canPlayPrev,
        position: pos,
        duration: dur,
        art: AppConfig.posterUrl(_item?.posterPath),
      ),
    );
  }

  void _onMediaAction(String action) {
    if (!mounted) return;
    final v = _video;
    if (action == 'stop') {
      if (v != null) unawaited(v.player.pause());
      _hideMediaNotification();
      // Closing from the notification ends the session, matching the X
      // button's intent: leave the player and drop background audio.
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        final nav = Navigator.of(context);
        if (nav.canPop()) nav.maybePop();
      }
      return;
    }
    if (v == null) return;
    switch (action) {
      case 'play':
        unawaited(v.player.play());
      case 'pause':
        unawaited(v.player.pause());
      case 'next':
        if (_canPlayNext) _openItem(_playlist[_playlistIndex + 1]);
      case 'previous':
        if (_canPlayPrev) _openItem(_playlist[_playlistIndex - 1]);
      case 'seekBack':
        unawaited(_seekBy(-10));
      case 'seekFwd':
        unawaited(_seekBy(10));
      default:
        if (action.startsWith('seek:')) {
          final ms = int.tryParse(action.substring(5));
          if (ms != null) {
            unawaited(v.player.seek(Duration(milliseconds: ms)));
          }
        }
    }
  }

  void _hideMediaNotification() {
    if (_notifShown) {
      _notifShown = false;
      if (MediaNotification.onAction == _onMediaAction) {
        MediaNotification.onAction = null;
      }
      unawaited(MediaNotification.hide());
    }
  }

  Future<void> _handleCompleted() async {
    if (!mounted) return;
    if (_autoNext &&
        _playlistIndex >= 0 &&
        _playlistIndex < _playlist.length - 1) {
      _openItem(_playlist[_playlistIndex + 1]);
      return;
    }
    setState(() {
      _controlsVisible = true;
      _completed = true;
    });
    _hideTimer?.cancel();
  }

  void _openItem(DlItem item) {
    if (item.filePath == _path) return;
    AppHaptics.selection();
    setState(() => _panel = _Panel.none);
    _load(item.filePath);
  }

  void _armHide() {
    _hideTimer?.cancel();
    if (_locked || !_controlsVisible) return;
    _hideTimer = Timer(const Duration(milliseconds: 2200), () {
      if (!mounted) return;
      if (_locked || _dragging || _panel != _Panel.none) return;
      final v = _video;
      if (v != null && v.value.isPlaying) {
        setState(() => _controlsVisible = false);
      }
    });
  }

  void _showControls() {
    if (_locked) return;
    if (!_controlsVisible) setState(() => _controlsVisible = true);
    _armHide();
  }

  void _toggleControls() {
    if (_locked) return;
    setState(() => _controlsVisible = !_controlsVisible);
    if (_controlsVisible) _armHide();
  }

  // VLC-style edge gestures: vertical drag on the left half adjusts the
  // brightness, on the right half the volume. The bar itself is a
  // transient HUD — it is not part of the persistent control chrome.
  void _onVerticalDragStart(DragStartDetails d) {
    if (_locked) return;
    final w = MediaQuery.of(context).size.width;
    final volume = d.localPosition.dx >= w / 2;
    _gestureHudTimer?.cancel();
    setState(() {
      _gestureBar = volume ? _GestureBar.volume : _GestureBar.brightness;
      _gestureHudVisible = true;
      _gestureStartValue = volume ? _volume : 1 - _dim;
      _gestureTotalDy = 0;
    });
  }

  void _onVerticalDragUpdate(DragUpdateDetails d) {
    if (_locked || _gestureBar == _GestureBar.none) return;
    final h = MediaQuery.of(context).size.height;
    _gestureTotalDy += d.delta.dy;
    // Up increases. A 65% screen-height swipe spans the full range.
    final value = (_gestureStartValue - _gestureTotalDy / (h * 0.65)).clamp(
      0.0,
      1.0,
    );
    if (_gestureBar == _GestureBar.volume) {
      if ((value - _volume).abs() < 0.001) return;
      setState(() => _volume = value);
      final v = _video;
      if (v != null) unawaited(v.setVolume(value));
    } else {
      final dim = (1 - value).clamp(0.0, 0.85);
      if ((dim - _dim).abs() < 0.001) return;
      setState(() => _dim = dim);
    }
  }

  void _onVerticalDragEnd(DragEndDetails _) => _finishVerticalDrag();

  void _onVerticalDragCancel() => _finishVerticalDrag();

  void _finishVerticalDrag() {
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

  Future<void> _togglePlay() async {
    final v = _video;
    if (v == null) return;
    if (_completed && v.value.position >= v.value.duration) {
      await v.seekTo(Duration.zero);
      setState(() => _completed = false);
    }
    if (v.value.isPlaying) {
      await v.pause();
      setState(() => _controlsVisible = true);
      _hideTimer?.cancel();
    } else {
      await v.play();
      _armHide();
    }
    await AppHaptics.selection();
  }

  Future<void> _seekBy(int seconds) async {
    final v = _video;
    if (v == null) return;
    final target = v.value.position + Duration(seconds: seconds);
    final clamped = target < Duration.zero
        ? Duration.zero
        : target > v.value.duration
        ? v.value.duration
        : target;
    await v.seekTo(clamped);
    setState(() => _completed = false);
    _showControls();
    await AppHaptics.light();
  }

  void _handleDoubleTap() {
    if (_locked) return;
    final w = MediaQuery.of(context).size.width;
    final x = _doubleTapDx ?? w / 2;
    final frac = x / w;
    if (frac < 0.36) {
      unawaited(_doubleTapSeek(-10, -1));
    } else if (frac > 0.64) {
      unawaited(_doubleTapSeek(10, 1));
    } else {
      unawaited(_togglePlay());
    }
  }

  Future<void> _doubleTapSeek(int seconds, int dir) async {
    final v = _video;
    if (v == null) return;
    final target = v.value.position + Duration(seconds: seconds);
    final clamped = target < Duration.zero
        ? Duration.zero
        : target > v.value.duration
        ? v.value.duration
        : target;
    if (_seekFxOn && _seekFxDir == dir) {
      _seekFxSeconds += 10;
    } else {
      _seekFxDir = dir;
      _seekFxSeconds = 10;
    }
    if (mounted) setState(() => _seekFxOn = true);
    _seekFxTimer?.cancel();
    _seekFxTimer = Timer(const Duration(milliseconds: 800), () {
      if (mounted) setState(() => _seekFxOn = false);
    });
    await v.seekTo(clamped);
    setState(() => _completed = false);
    _armHide();
    await AppHaptics.light();
  }

  Future<void> _seekTo(Duration d) async {
    final v = _video;
    if (v == null) return;
    final clamped = d < Duration.zero
        ? Duration.zero
        : d > v.value.duration
        ? v.value.duration
        : d;
    await v.seekTo(clamped);
    if (mounted) setState(() => _completed = false);
  }

  void _setPanel(_Panel p) {
    AppHaptics.light();
    setState(() {
      _panel = _panel == p ? _Panel.none : p;
      _controlsVisible = true;
    });
    _hideTimer?.cancel();
    if (_panel == _Panel.none) _armHide();
  }

  void _toast(String message) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.clearSnackBars();
    messenger?.showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
        backgroundColor: _panelHi,
        duration: const Duration(seconds: 2),
        margin: const EdgeInsets.fromLTRB(24, 0, 24, 88),
      ),
    );
  }

  Future<void> _cycleFit() async {
    setState(() {
      _fit = _Fit.values[(_fit.index + 1) % _Fit.values.length];
    });
    _showControls();
    _toast('Aspect: ${_fit.name}');
    await AppHaptics.light();
  }

  void _setSleep(Duration? d) {
    _sleepTimer?.cancel();
    setState(() {
      _sleepAfter = d;
      _sleepUntil = d == null ? null : DateTime.now().add(d);
      _panel = _Panel.none;
    });
    _showControls();
    if (d == null) {
      _toast('Sleep timer off');
      return;
    }
    _toast('Sleep timer ${_sleepLabel(d)}');
    _sleepTimer = Timer(d, () async {
      _sleepTimer = null;
      if (!mounted) return;
      await _video?.pause();
      setState(() {
        _sleepAfter = null;
        _sleepUntil = null;
        _controlsVisible = true;
      });
    });
  }

  String _sleepLabel(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes % 60;
    if (h > 0) return '${h}h ${m}m';
    return '${m}m';
  }

  Future<void> _setSpeed(double s) async {
    setState(() {
      _speed = s;
      _panel = _Panel.none;
    });
    await _video?.setPlaybackSpeed(s);
    _showControls();
    await AppHaptics.selection();
  }

  void _toggleLock() {
    AppHaptics.medium();
    setState(() {
      _locked = !_locked;
      if (_locked) {
        _controlsVisible = false;
        _panel = _Panel.none;
        _gestureHudVisible = false;
        _gestureBar = _GestureBar.none;
        _hideTimer?.cancel();
        _gestureHudTimer?.cancel();
      } else {
        _controlsVisible = true;
        _armHide();
      }
    });
  }

  void _playNext() {
    if (_playlistIndex >= 0 && _playlistIndex < _playlist.length - 1) {
      _openItem(_playlist[_playlistIndex + 1]);
    } else {
      _toast('No next video in your downloads');
    }
  }

  void _beginFastForward(double x) {
    final v = _video;
    if (v == null) return;
    _fastActive = true;
    _fastOriginX = x;
    _fastSpeed = 2;
    setState(() {});
    unawaited(v.setPlaybackSpeed(2));
    AppHaptics.light();
  }

  void _updateFastForward(double x) {
    if (!_fastActive) return;
    final v = _video;
    if (v == null) return;
    final dist = (x - _fastOriginX).abs();
    final speed = (1 + dist / 70).clamp(1.0, 6.0);
    final rounded = (speed * 2).roundToDouble() / 2;
    if (rounded != _fastSpeed) {
      setState(() => _fastSpeed = rounded);
      unawaited(v.setPlaybackSpeed(rounded));
    }
  }

  void _endFastForward() {
    if (!_fastActive) return;
    final v = _video;
    _fastActive = false;
    setState(() {});
    unawaited(v?.setPlaybackSpeed(_speed));
  }

  Future<void> _selectAudio(AudioTrack t) async {
    final v = _video;
    if (v == null) return;
    AppHaptics.selection();
    try {
      await v.player.setAudioTrack(t);
      if (mounted) setState(() => _audioSel = t);
    } catch (_) {
      _toast('Could not switch audio track');
    }
  }

  Future<void> _selectSub(SubtitleTrack? t) async {
    final v = _video;
    if (v == null) return;
    AppHaptics.selection();
    try {
      await v.player.setSubtitleTrack(t ?? SubtitleTrack.no());
      _setNativeSubVisibility(t != null);
      if (!mounted) return;
      setState(() {
        _subSel = t;
        if (t == null && _subsOffset != Duration.zero) {
          _subsOffset = Duration.zero;
          _applySubDelay();
        }
      });
    } catch (_) {
      _toast('Could not switch subtitles');
    }
  }

  Future<void> _pickSubtitle() async {
    try {
      final res = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['srt', 'vtt', 'ass', 'ssa', 'txt'],
      );
      final path = res?.files.single.path;
      if (path == null) return;
      final name = res!.files.single.name;
      final v = _video;
      if (v == null) return;
      final track = SubtitleTrack.uri(Uri.file(path).toString(), title: name);
      await v.player.setSubtitleTrack(track);
      _setNativeSubVisibility(true);
      if (!mounted) return;
      setState(() {
        _extTrack = track;
        _extSubName = name;
        _subSel = track;
        _panel = _Panel.subs;
      });
      _applySubDelay();
      _toast('Subtitle loaded');
    } catch (e) {
      _toast('Could not read that subtitle file');
    }
  }

  void _applySubDelay() {
    final v = _video;
    if (v == null) return;
    final sec = _subsOffset.inMilliseconds / 1000.0;
    try {
      unawaited(
        (v.player.platform as dynamic).setProperty(
          'sub-delay',
          sec.toStringAsFixed(3),
        ),
      );
    } catch (_) {}
  }

  /// The Flutter subtitle view depends on the backend surfacing decoded
  /// lines, which does not happen for embedded MKV tracks on Android.
  /// Paint them natively instead: mpv renders the selected track into
  /// the video texture while it is visible.
  void _setNativeSubVisibility(bool visible) {
    final v = _video;
    if (v == null) return;
    try {
      unawaited(
        (v.player.platform as dynamic).setProperty(
          'sub-visibility',
          visible ? 'yes' : 'no',
        ),
      );
    } catch (_) {}
  }

  void _nudgeSubs(int ms) {
    setState(() => _subsOffset += Duration(milliseconds: ms));
    _applySubDelay();
    AppHaptics.light();
  }

  void _resetSubsOffset() {
    AppHaptics.selection();
    setState(() => _subsOffset = Duration.zero);
    _applySubDelay();
  }

  String _trackLabel(String? title, String? language, int i, String fallback) {
    final t = title?.trim() ?? '';
    final l = language?.trim() ?? '';
    if (t.isNotEmpty && l.isNotEmpty && t.toLowerCase() != l.toLowerCase()) {
      return '$t · $l';
    }
    if (t.isNotEmpty) return t;
    if (l.isNotEmpty) return l.length <= 3 ? l.toUpperCase() : l;
    return '$fallback ${i + 1}';
  }

  MediaInfo get _info => _probe?.toMediaInfo() ?? const MediaInfo();

  String _shortCodec(String codec) {
    final c = codec.toLowerCase();
    if (c.contains('x265') || c.contains('hevc') || c.contains('265')) {
      return 'x265';
    }
    if (c.contains('x264') || c.contains('264') || c.contains('avc')) {
      return 'x264';
    }
    if (c.contains('av1')) return 'AV1';
    if (c.contains('vp9')) return 'VP9';
    return codec;
  }

  String _fileSizeLabel() {
    final bytes =
        _item?.totalBytes ??
        (File(_path).existsSync() ? File(_path).statSync().size : 0);
    return _fmtBytes(bytes);
  }

  static String _fmtBytes(int bytes) {
    const kb = 1024;
    const mb = kb * 1024;
    const gb = mb * 1024;
    if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(2)} GB';
    if (bytes >= mb) return '${(bytes / mb).toStringAsFixed(1)} MB';
    if (bytes >= kb) return '${(bytes / kb).toStringAsFixed(0)} KB';
    return '$bytes B';
  }

  static String _fmtClock(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes % 60;
    final s = d.inSeconds % 60;
    String two(int n) => n.toString().padLeft(2, '0');
    if (h > 0) return '$h:${two(m)}:${two(s)}';
    return '${two(m)}:${two(s)}';
  }

  String get _title {
    final t = _item?.title.trim();
    if (t != null && t.isNotEmpty) return t;
    final name = _path.split(RegExp(r'[\\/]')).last;
    final dot = name.lastIndexOf('.');
    return dot > 0 ? name.substring(0, dot) : name;
  }

  String get _metaLine {
    final info = _info;
    final parts = <String>[
      if (info.res.isNotEmpty) info.res,
      if (info.codec.isNotEmpty) _shortCodec(info.codec),
      _fileSizeLabel(),
    ];
    return parts.join('  ·  ');
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) return _errorScreen();
    final v = _video;
    if (v == null || !v.value.isInitialized) {
      return const Scaffold(
        backgroundColor: Colors.black,
        body: Center(child: CircularProgressIndicator(color: _accent)),
      );
    }
    final inPip = Pip.inPip.value;
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          _surface(v),
          IgnorePointer(
            child: Container(
              color: Colors.black.withValues(alpha: inPip ? 0 : _dim),
            ),
          ),
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _toggleControls,
              onDoubleTapDown: (d) => _doubleTapDx = d.localPosition.dx,
              onDoubleTap: _handleDoubleTap,
              onLongPressStart: (d) {
                if (_locked) return;
                _beginFastForward(d.localPosition.dx);
              },
              onLongPressMoveUpdate: (d) =>
                  _updateFastForward(d.localPosition.dx),
              onLongPressEnd: (_) => _endFastForward(),
              onLongPressCancel: _endFastForward,
              onVerticalDragStart: _onVerticalDragStart,
              onVerticalDragUpdate: _onVerticalDragUpdate,
              onVerticalDragEnd: _onVerticalDragEnd,
              onVerticalDragCancel: _onVerticalDragCancel,
              child: const SizedBox.expand(),
            ),
          ),
          if (_seekFxOn && !inPip)
            Positioned.fill(
              child: IgnorePointer(
                child: Align(
                  alignment: _seekFxDir < 0
                      ? const Alignment(-0.7, 0)
                      : const Alignment(0.7, 0),
                  child: TweenAnimationBuilder<double>(
                    key: ValueKey('seekfx$_seekFxDir$_seekFxSeconds'),
                    tween: Tween(begin: 0.72, end: 1.0),
                    duration: const Duration(milliseconds: 160),
                    curve: Curves.easeOutBack,
                    builder: (context, scale, child) =>
                        Transform.scale(scale: scale, child: child),
                    child: Container(
                      width: 132,
                      height: 132,
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.42),
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white24),
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            _seekFxDir < 0
                                ? Icons.fast_rewind_rounded
                                : Icons.fast_forward_rounded,
                            color: Colors.white,
                            size: 30,
                          ),
                          const SizedBox(height: 6),
                          Text(
                            '${_seekFxDir < 0 ? '-' : '+'}${_seekFxSeconds}s',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            _fmtClock(_video?.value.position ?? Duration.zero),
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          if (_fastActive && !inPip)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: Center(
                child: Container(
                  margin: EdgeInsets.only(
                    top: MediaQuery.of(context).padding.top + 74,
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.6),
                    borderRadius: BorderRadius.circular(22),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.fast_forward_rounded,
                        color: Colors.white,
                        size: 16,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '${_fastSpeed.toStringAsFixed(1)}x',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          if (_gestureHudVisible && !inPip) _gestureHud(),
          if (_locked && !inPip)
            _lockedLayer()
          else ...[
            Positioned.fill(
              child: AnimatedOpacity(
                opacity: _controlsVisible && !inPip ? 1 : 0,
                duration: const Duration(milliseconds: 180),
                child: IgnorePointer(
                  ignoring: !_controlsVisible || inPip,
                  child: _overlay(),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _errorScreen() {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        title: Text(
          _path.split(RegExp(r'[\\/]')).last,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
        ),
      ),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.broken_image_rounded,
                color: Colors.white38,
                size: 48,
              ),
              const SizedBox(height: 12),
              Text(
                _error ?? '',
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white70),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _surface(_MkvController v) {
    final ar = v.value.aspectRatio <= 0 ? 16 / 9 : v.value.aspectRatio;
    final video = Video(
      controller: v.video,
      controls: NoVideoControls,
      // Background play is owned by this screen (Settings toggle); the
      // widget's own auto-pause would otherwise stop audio on Home.
      pauseUponEnteringBackgroundMode: false,
      fit: switch (_fit) {
        _Fit.contain => BoxFit.contain,
        _Fit.cover => BoxFit.cover,
        _Fit.fill => BoxFit.fill,
      },
      subtitleViewConfiguration: SubtitleViewConfiguration(
        style: TextStyle(
          color: Colors.white,
          fontSize: kSubtitleBaseSize * ref.watch(subtitleScaleProvider),
          height: 1.3,
          fontWeight: FontWeight.w600,
          shadows: [Shadow(blurRadius: 4, color: Colors.black87)],
        ),
        textAlign: TextAlign.center,
        padding: EdgeInsets.fromLTRB(24, 16, 24, 72),
      ),
    );
    switch (_fit) {
      case _Fit.contain:
        return Center(
          child: AspectRatio(aspectRatio: ar, child: video),
        );
      case _Fit.cover:
        return ClipRect(child: SizedBox.expand(child: video));
      case _Fit.fill:
        return SizedBox.expand(child: video);
    }
  }

  Widget _lockedLayer() {
    return Positioned.fill(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          setState(() => _controlsVisible = true);
          _toast('Locked — long-press the lock to unlock');
          _hideLockedHint();
        },
        onLongPress: _toggleLock,
        child: AnimatedOpacity(
          opacity: _controlsVisible ? 1 : 0.0,
          duration: const Duration(milliseconds: 180),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.only(left: 20),
              child: Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.45),
                  shape: BoxShape.circle,
                  border: Border.all(color: _stroke),
                ),
                child: const Icon(
                  Icons.lock_rounded,
                  color: Colors.white,
                  size: 20,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _hideLockedHint() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _controlsVisible = false);
    });
  }

  Widget _overlay() {
    final v = _video!;
    return Stack(
      children: [
        _topBar(),
        Center(child: _centerControls(v)),
        Align(
          alignment: Alignment.bottomCenter,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [if (_panel != _Panel.none) _panelArea(), _bottomBar(v)],
          ),
        ),
      ],
    );
  }

  Widget _topBar() {
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: Container(
        padding: EdgeInsets.fromLTRB(
          8,
          MediaQuery.of(context).padding.top + 6,
          10,
          18,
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
              onPressed: () {
                if (_locked) return;
                Navigator.of(context).maybePop();
              },
              icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    _metaLine,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white60,
                      fontSize: 11.5,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            _circleBtn(
              icon: Icons.closed_caption_rounded,
              onTap: () => _setPanel(_Panel.subs),
            ),
            const SizedBox(width: 8),
            _speedChip(),
            const SizedBox(width: 8),
            _circleBtn(
              icon: MediaQuery.of(context).orientation == Orientation.landscape
                  ? Icons.fullscreen_exit_rounded
                  : Icons.fullscreen_rounded,
              onTap: _toggleOrientation,
              size: 32,
            ),
            const SizedBox(width: 6),
            _circleBtn(
              icon: Icons.picture_in_picture_alt_rounded,
              onTap: _enterPip,
            ),
            const SizedBox(width: 8),
            _circleBtn(
              icon: Icons.more_vert_rounded,
              onTap: () => _setPanel(_Panel.more),
            ),
          ],
        ),
      ),
    );
  }

  Widget _speedChip() {
    return GestureDetector(
      onTap: () => _setPanel(_Panel.speed),
      child: Container(
        height: 34,
        padding: const EdgeInsets.symmetric(horizontal: 11),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.35),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: _stroke),
        ),
        child: Center(
          child: Text(
            '${_speed == _speed.roundToDouble() ? _speed.toStringAsFixed(1) : _speed}x',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
    );
  }

  Widget _circleBtn({
    required IconData icon,
    required VoidCallback onTap,
    double size = 36,
  }) {
    return GestureDetector(
      onTap: () {
        AppHaptics.light();
        onTap();
      },
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.35),
          borderRadius: BorderRadius.circular(size / 3),
          border: Border.all(color: _stroke),
        ),
        child: Icon(icon, color: Colors.white, size: size * 0.52),
      ),
    );
  }

  Widget _centerControls(_MkvController v) {
    final playing = v.value.isPlaying;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _roundAction(icon: Icons.replay_10_rounded, onTap: () => _seekBy(-10)),
        const SizedBox(width: 28),
        GestureDetector(
          onTap: _togglePlay,
          child: Container(
            width: 74,
            height: 74,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: Colors.black.withValues(alpha: 0.42),
              border: Border.all(color: _accent, width: 2),
            ),
            child: Icon(
              playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
              color: Colors.white,
              size: 38,
            ),
          ),
        ),
        const SizedBox(width: 28),
        _roundAction(icon: Icons.forward_10_rounded, onTap: () => _seekBy(10)),
      ],
    );
  }

  Widget _roundAction({required IconData icon, required VoidCallback onTap}) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 52,
        height: 52,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: Colors.black.withValues(alpha: 0.35),
          border: Border.all(color: _stroke),
        ),
        child: Icon(icon, color: Colors.white, size: 26),
      ),
    );
  }

  Widget _gestureHud() {
    final brightness = _gestureBar == _GestureBar.brightness;
    final value = (brightness ? 1 - _dim : _volume).clamp(0.0, 1.0).toDouble();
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
          padding: const EdgeInsets.symmetric(horizontal: 18),
          child: Container(
            width: 54,
            padding: const EdgeInsets.symmetric(vertical: 12),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.58),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: _stroke),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, color: Colors.white, size: 18),
                const SizedBox(height: 10),
                SizedBox(
                  width: 26,
                  height: 152,
                  child: CustomPaint(painter: _BarPainter(value: value)),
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
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _bottomBar(_MkvController v) {
    final total = v.value.duration;
    final pos = _dragging ? _dragPos : v.value.position;
    return Container(
      padding: EdgeInsets.fromLTRB(
        20,
        30,
        20,
        MediaQuery.of(context).padding.bottom + 12,
      ),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x00000000), Color(0xE6000000)],
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Text(
                _fmtClock(pos),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(child: _seekBar(v, pos, total)),
              const SizedBox(width: 12),
              Text(
                _fmtClock(total),
                style: const TextStyle(
                  color: Colors.white70,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              _action(
                icon: Icons.lock_outline_rounded,
                label: 'Lock',
                onTap: _toggleLock,
              ),
              _action(
                icon: Icons.aspect_ratio_rounded,
                label: 'Aspect',
                onTap: _cycleFit,
              ),
              _action(
                icon: Icons.skip_next_rounded,
                label: 'Next',
                onTap: _playNext,
              ),
              const Spacer(),
              _action(
                icon: Icons.playlist_play_rounded,
                label: 'Playlist',
                active: _panel == _Panel.playlist,
                onTap: () => _setPanel(_Panel.playlist),
              ),
              _action(
                icon: Icons.video_library_outlined,
                label: 'Chapters',
                active: _panel == _Panel.chapters,
                onTap: () => _setPanel(_Panel.chapters),
              ),
              _action(
                icon: Icons.more_horiz_rounded,
                label: 'More',
                active: _panel == _Panel.more,
                onTap: () => _setPanel(_Panel.more),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _action({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    bool active = false,
  }) {
    final color = active ? _accent : Colors.white;
    return Expanded(
      child: InkResponse(
        onTap: () {
          AppHaptics.light();
          _showControls();
          onTap();
        },
        radius: 28,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, color: color, size: 22),
              const SizedBox(height: 5),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: color,
                  fontSize: 11,
                  fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _seekBar(_MkvController v, Duration pos, Duration total) {
    return LayoutBuilder(
      builder: (context, box) {
        final width = box.maxWidth;
        final ms = total.inMilliseconds <= 0 ? 1 : total.inMilliseconds;
        final frac = (pos.inMilliseconds / ms).clamp(0.0, 1.0).toDouble();

        void seekAt(double dx) {
          final f = (dx / width).clamp(0.0, 1.0);
          final target = Duration(milliseconds: (f * ms).round());
          setState(() => _dragPos = target);
          _seekTo(target);
        }

        final bufferedEnd = v.value.bufferedEnd;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onHorizontalDragStart: (d) {
            setState(() {
              _dragging = true;
              _dragPos = pos;
            });
            _hideTimer?.cancel();
            seekAt(d.localPosition.dx);
          },
          onHorizontalDragUpdate: (d) => seekAt(d.localPosition.dx),
          onHorizontalDragEnd: (_) {
            setState(() => _dragging = false);
            _armHide();
          },
          onTapDown: (d) => seekAt(d.localPosition.dx),
          onTapUp: (_) => _armHide(),
          child: SizedBox(
            height: 26,
            child: Stack(
              alignment: Alignment.centerLeft,
              children: [
                Container(
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.18),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                if (bufferedEnd > Duration.zero && total.inMilliseconds > 0)
                  Container(
                    width:
                        width *
                        (bufferedEnd.inMilliseconds / ms).clamp(0.0, 1.0),
                    height: 4,
                    color: Colors.white.withValues(alpha: 0.28),
                  ),
                Container(
                  width: width * frac,
                  height: 4,
                  decoration: BoxDecoration(
                    color: _accent,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                Positioned(
                  left: (width * frac - 8).clamp(0.0, width - 16),
                  child: Container(
                    width: 16,
                    height: 16,
                    decoration: BoxDecoration(
                      color: Colors.white,
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(
                          color: _accent.withValues(alpha: 0.5),
                          blurRadius: 8,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _panelArea() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 300, maxWidth: 520),
        child: Container(
          decoration: BoxDecoration(
            color: _panelColor,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: _stroke),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 10, 8, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        _panelTitle,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    IconButton(
                      onPressed: () => _setPanel(_Panel.none),
                      icon: const Icon(
                        Icons.close_rounded,
                        color: Colors.white54,
                        size: 18,
                      ),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 10),
                  child: _panelBody(),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String get _panelTitle {
    switch (_panel) {
      case _Panel.more:
        return 'Player';
      case _Panel.playlist:
        return 'Playlist / Next videos';
      case _Panel.audio:
        return 'Audio track';
      case _Panel.subs:
        return 'Subtitles';
      case _Panel.quality:
        return 'Video quality';
      case _Panel.speed:
        return 'Playback speed';
      case _Panel.sleep:
        return 'Sleep timer';
      case _Panel.settings:
        return 'Player settings';
      case _Panel.chapters:
        return 'Chapters';
      case _Panel.none:
        return '';
    }
  }

  Widget _panelBody() {
    switch (_panel) {
      case _Panel.playlist:
        return _playlistBody();
      case _Panel.audio:
        return _audioBody();
      case _Panel.subs:
        return _subsBody();
      case _Panel.quality:
        return _qualityBody();
      case _Panel.speed:
        return _speedBody();
      case _Panel.sleep:
        return _sleepBody();
      case _Panel.settings:
        return _settingsBody();
      case _Panel.chapters:
        return const Padding(
          padding: EdgeInsets.fromLTRB(10, 6, 10, 14),
          child: Text(
            'No chapters were found in this file.',
            style: TextStyle(color: Colors.white54, fontSize: 12.5),
          ),
        );
      case _Panel.more:
        return _moreBody();
      case _Panel.none:
        return const SizedBox.shrink();
    }
  }

  Widget _moreBody() {
    return Column(
      children: [
        _switchRow(
          icon: Icons.lock_outline_rounded,
          label: 'Lock screen',
          value: _locked,
          onChanged: (_) => _toggleLock(),
        ),
        _menuRow(
          icon: Icons.bedtime_outlined,
          label: 'Sleep timer',
          trailing: _sleepUntil == null ? 'Off' : _sleepLabel(_sleepAfter!),
          onTap: () => _setPanel(_Panel.sleep),
        ),
        _menuRow(
          icon: Icons.speed_rounded,
          label: 'Playback speed',
          trailing: '${_speed}x',
          onTap: () => _setPanel(_Panel.speed),
        ),
        _menuRow(
          icon: Icons.graphic_eq_rounded,
          label: 'Audio track',
          trailing: _audioTrailing,
          onTap: () => _setPanel(_Panel.audio),
        ),
        _menuRow(
          icon: Icons.subtitles_outlined,
          label: 'Subtitles',
          trailing: _subsTrailing,
          onTap: () => _setPanel(_Panel.subs),
        ),
        _menuRow(
          icon: Icons.sync_rounded,
          label: 'Subtitle sync',
          trailing: _subSel == null ? '—' : _subsOffsetLabel,
          onTap: () => _setPanel(_Panel.subs),
        ),
        _menuRow(
          icon: Icons.hearing_rounded,
          label: 'Audio sync',
          trailing: 'n/a',
          onTap: () => _toast(
            'Audio delay is handled by the device decoder for downloaded files.',
          ),
        ),
        _menuRow(
          icon: Icons.high_quality_outlined,
          label: 'Video settings',
          trailing: _info.res.isEmpty ? 'Original' : _info.res,
          onTap: () => _setPanel(_Panel.quality),
        ),
        _menuRow(
          icon: Icons.settings_outlined,
          label: 'Player settings',
          onTap: () => _setPanel(_Panel.settings),
        ),
      ],
    );
  }

  Widget _switchRow({
    required IconData icon,
    required String label,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 4, 10, 4),
      child: Row(
        children: [
          Icon(icon, color: Colors.white70, size: 18),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              label,
              style: const TextStyle(color: Colors.white, fontSize: 13),
            ),
          ),
          Switch(value: value, onChanged: onChanged, activeThumbColor: _accent),
        ],
      ),
    );
  }

  Widget _menuRow({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    String? trailing,
  }) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 12, 10, 12),
        child: Row(
          children: [
            Icon(icon, color: Colors.white70, size: 18),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                label,
                style: const TextStyle(color: Colors.white, fontSize: 13),
              ),
            ),
            if (trailing != null)
              Text(
                trailing,
                style: const TextStyle(color: Colors.white54, fontSize: 12),
              ),
            const SizedBox(width: 6),
            if (trailing == null)
              const Icon(
                Icons.chevron_right_rounded,
                color: Colors.white38,
                size: 18,
              ),
          ],
        ),
      ),
    );
  }

  Widget _playlistBody() {
    if (_playlist.isEmpty) {
      return const Padding(
        padding: EdgeInsets.fromLTRB(10, 6, 10, 14),
        child: Text(
          'No other downloads.',
          style: TextStyle(color: Colors.white54, fontSize: 12.5),
        ),
      );
    }
    return Column(children: [for (final it in _playlist) _playlistTile(it)]);
  }

  Widget _playlistTile(DlItem it) {
    final current = it.filePath == _path;
    final quality = current ? (_probe?.quality ?? '') : '';
    final meta = [
      if (quality.isNotEmpty) quality,
      _fmtBytes(it.totalBytes ?? 0),
    ].join('  ·  ');
    return InkWell(
      onTap: () => _openItem(it),
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: current
              ? _accent.withValues(alpha: 0.12)
              : Colors.white.withValues(alpha: 0.03),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: current ? _accent.withValues(alpha: 0.5) : _stroke,
          ),
        ),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: SizedBox(
                width: 66,
                height: 40,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Container(color: Colors.black26),
                    if (it.posterPath != null && it.posterPath!.isNotEmpty)
                      Image.network(
                        AppConfig.posterUrl(it.posterPath),
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => const SizedBox.shrink(),
                      ),
                    Center(
                      child: Icon(
                        current
                            ? Icons.equalizer_rounded
                            : Icons.play_arrow_rounded,
                        color: Colors.white,
                        size: 18,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    it.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 12.5,
                      fontWeight: current ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    meta,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white54, fontSize: 11),
                  ),
                ],
              ),
            ),
            const Icon(
              Icons.more_vert_rounded,
              color: Colors.white38,
              size: 18,
            ),
          ],
        ),
      ),
    );
  }

  Widget _audioBody() {
    if (_audioTracks.isEmpty) {
      return Column(
        children: [
          _checkRow(
            icon: Icons.graphic_eq_rounded,
            label: 'Default audio',
            checked: true,
            onTap: () {},
          ),
        ],
      );
    }
    final selId = _audioSel?.id;
    return Column(
      children: [
        for (var i = 0; i < _audioTracks.length; i++)
          _checkRow(
            icon: Icons.graphic_eq_rounded,
            label: _trackLabel(
              _audioTracks[i].title,
              _audioTracks[i].language,
              i,
              'Audio',
            ),
            checked: _audioTracks[i].id == selId,
            onTap: () => _selectAudio(_audioTracks[i]),
          ),
      ],
    );
  }

  Widget _subsBody() {
    final selId = _subSel?.id;
    final extId = _extTrack?.id;
    final extSelected = selId != null && extId != null && selId == extId;
    return Column(
      children: [
        _checkRow(
          icon: Icons.block_rounded,
          label: 'Off',
          checked: selId == null,
          onTap: () => _selectSub(null),
        ),
        for (var i = 0; i < _subTracks.length; i++)
          _checkRow(
            icon: Icons.closed_caption_rounded,
            label: _trackLabel(
              _subTracks[i].title,
              _subTracks[i].language,
              i,
              'Sub',
            ),
            checked: _subTracks[i].id == selId,
            onTap: () => _selectSub(_subTracks[i]),
          ),
        if (_extSubName != null)
          _checkRow(
            icon: Icons.subtitles_outlined,
            label: _extSubName!,
            checked: extSelected,
            onTap: () => _selectSub(_extTrack),
          ),
        _menuRow(
          icon: Icons.folder_open_rounded,
          label: 'Load your own subtitle',
          trailing: 'SRT / VTT',
          onTap: _pickSubtitle,
        ),
        _menuRow(
          icon: Icons.format_size_rounded,
          label: 'Subtitle size',
          trailing: '${(ref.watch(subtitleScaleProvider) * 100).round()}%',
          onTap: () {
            AppHaptics.light();
            showSubtitleSizeSheet(context, ref);
          },
        ),
        if (_subSel != null) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
            child: Row(
              children: [
                const Icon(Icons.sync_rounded, color: Colors.white70, size: 18),
                const SizedBox(width: 12),
                const Expanded(
                  child: Text(
                    'Subtitle sync',
                    style: TextStyle(color: Colors.white, fontSize: 13),
                  ),
                ),
                Text(
                  _subsOffsetLabel,
                  style: const TextStyle(
                    color: _accent,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
            child: Row(
              children: [
                _smallBtn('-1s', () => _nudgeSubs(-1000)),
                const SizedBox(width: 8),
                _smallBtn('-0.5s', () => _nudgeSubs(-500)),
                const SizedBox(width: 8),
                _smallBtn('Reset', _resetSubsOffset),
                const SizedBox(width: 8),
                _smallBtn('+0.5s', () => _nudgeSubs(500)),
                const SizedBox(width: 8),
                _smallBtn('+1s', () => _nudgeSubs(1000)),
              ],
            ),
          ),
        ],
        _menuRow(
          icon: Icons.hearing_rounded,
          label: 'Audio sync',
          trailing: 'n/a',
          onTap: () => _toast(
            'Audio delay is handled by the device decoder for downloaded files.',
          ),
        ),
      ],
    );
  }

  String get _audioTrailing {
    final t = _audioSel;
    if (t == null) {
      return _info.languages.isEmpty ? 'Default' : _info.languages;
    }
    return _trackLabel(t.title, t.language, 0, 'Audio');
  }

  String get _subsTrailing {
    final t = _subSel;
    if (t == null) return 'Off';
    if (_extSubName != null && t.id == _extTrack?.id) return _extSubName!;
    final title = t.title?.trim() ?? '';
    if (title.isNotEmpty) return title;
    final lang = t.language?.trim() ?? '';
    if (lang.isNotEmpty) return lang;
    return 'On';
  }

  String get _subsOffsetLabel {
    final ms = _subsOffset.inMilliseconds;
    final sign = ms >= 0 ? '+' : '-';
    final abs = ms.abs();
    final s = abs / 1000.0;
    return '$sign${s.toStringAsFixed(abs % 1000 == 0 ? 0 : 1)}s';
  }

  Widget _smallBtn(String label, VoidCallback onTap) {
    return Expanded(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          height: 32,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: _stroke),
          ),
          child: Text(
            label,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }

  Widget _qualityBody() {
    final info = _info;
    final label = [
      if (info.res.isNotEmpty) info.res,
      if (info.codec.isNotEmpty) _shortCodec(info.codec),
      if (info.bitDepth.isNotEmpty) info.bitDepth,
    ].join('  ·  ');
    return Column(
      children: [
        _checkRow(
          icon: Icons.high_quality_rounded,
          label: label.isEmpty ? 'Original file' : label,
          trailing: _fileSizeLabel(),
          checked: true,
          onTap: () => _toast('Only the downloaded file is available offline.'),
        ),
        if (info.hdr.isNotEmpty)
          _checkRow(
            icon: Icons.hdr_on_rounded,
            label: info.hdr,
            onTap: () => _toast('HDR is handled by the device decoder.'),
          ),
      ],
    );
  }

  Widget _speedBody() {
    const speeds = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0];
    return Column(
      children: [
        for (final s in speeds)
          _checkRow(
            icon: Icons.speed_rounded,
            label: '${s}x',
            checked: (_speed - s).abs() < 0.001,
            onTap: () => _setSpeed(s),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 2),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(
                    Icons.tune_rounded,
                    color: Colors.white70,
                    size: 18,
                  ),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Text(
                      'Custom speed',
                      style: TextStyle(color: Colors.white, fontSize: 13),
                    ),
                  ),
                  Text(
                    '${_speed.toStringAsFixed(2)}x',
                    style: const TextStyle(
                      color: _accent,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
              SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 3,
                  thumbShape: const RoundSliderThumbShape(
                    enabledThumbRadius: 8,
                  ),
                  overlayShape: const RoundSliderOverlayShape(
                    overlayRadius: 16,
                  ),
                ),
                child: Slider(
                  value: _speed.clamp(0.25, 4.0),
                  min: 0.25,
                  max: 4.0,
                  divisions: 75,
                  activeColor: _accent,
                  inactiveColor: Colors.white24,
                  label: '${_speed.toStringAsFixed(2)}x',
                  onChanged: (v) async {
                    setState(() => _speed = v);
                    await _video?.setPlaybackSpeed(v);
                  },
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _sleepBody() {
    const options = <String, Duration?>{
      'Off': null,
      '5 minutes': Duration(minutes: 5),
      '15 minutes': Duration(minutes: 15),
      '30 minutes': Duration(minutes: 30),
      '1 hour': Duration(hours: 1),
    };
    return Column(
      children: [
        for (final e in options.entries)
          _checkRow(
            icon: Icons.bedtime_outlined,
            label: e.key,
            checked: _sleepAfter == e.value,
            onTap: () => _setSleep(e.value),
          ),
      ],
    );
  }

  Widget _settingsBody() {
    return Column(
      children: [
        _switchRow(
          icon: Icons.skip_next_rounded,
          label: 'Auto-play next video',
          value: _autoNext,
          onChanged: (v) {
            AppHaptics.selection();
            setState(() => _autoNext = v);
          },
        ),
        _switchRow(
          icon: Icons.brightness_6_outlined,
          label: 'Dim screen',
          value: _dim > 0.01,
          onChanged: (v) {
            AppHaptics.selection();
            setState(() => _dim = v ? 0.35 : 0);
          },
        ),
      ],
    );
  }

  Widget _checkRow({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    bool checked = false,
    String? trailing,
  }) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 11, 10, 11),
        child: Row(
          children: [
            Icon(icon, color: checked ? _accent : Colors.white70, size: 18),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: checked ? _accent : Colors.white,
                  fontSize: 13,
                  fontWeight: checked ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ),
            if (trailing != null)
              Text(
                trailing,
                style: const TextStyle(color: Colors.white54, fontSize: 12),
              ),
            if (checked) ...[
              const SizedBox(width: 8),
              const Icon(Icons.check_rounded, color: _accent, size: 18),
            ],
          ],
        ),
      ),
    );
  }
}

class _MkvValue {
  bool isInitialized = false;
  Duration position = Duration.zero;
  Duration duration = Duration.zero;
  Duration bufferedEnd = Duration.zero;
  bool isPlaying = false;
  double aspectRatio = 16 / 9;
}

class _MkvController {
  _MkvController(this.path);

  final String path;
  final _MkvValue value = _MkvValue();
  final List<VoidCallback> _listeners = [];
  final List<StreamSubscription<dynamic>> _subs = [];

  late final Player player;
  late final VideoController video;

  void Function(Tracks tracks)? onTracks;
  void Function(Track track)? onTrack;

  Future<void> initialize({double volume = 1, double rate = 1}) async {
    player = Player();
    video = VideoController(player);
    _subs.add(
      player.stream.position.listen((p) {
        value.position = p;
        _notify();
      }),
    );
    _subs.add(
      player.stream.playing.listen((p) {
        value.isPlaying = p;
        _notify();
      }),
    );
    _subs.add(
      player.stream.videoParams.listen((vp) {
        final w = vp.w ?? 0;
        final h = vp.h ?? 0;
        if (w > 0 && h > 0) {
          value.aspectRatio = w / h;
          _notify();
        }
      }),
    );
    _subs.add(
      player.stream.duration.listen((d) {
        if (d > Duration.zero && d != value.duration) {
          value.duration = d;
          _notify();
        }
      }),
    );
    _subs.add(
      player.stream.buffer.listen((b) {
        value.bufferedEnd = b;
        _notify();
      }),
    );
    _subs.add(
      player.stream.tracks.listen((t) {
        onTracks?.call(t);
        _notify();
      }),
    );
    _subs.add(player.stream.track.listen((t) => onTrack?.call(t)));
    await player.setVolume((volume.clamp(0.0, 1.0)) * 100);
    await player.setRate(rate);
    await player.open(Media(Uri.file(path).toString()), play: false);
    try {
      await player.stream.duration
          .firstWhere((d) => d > Duration.zero)
          .timeout(const Duration(seconds: 8));
    } catch (_) {}
    if (value.duration == Duration.zero) {
      try {
        value.duration = player.state.duration;
      } catch (_) {}
    }
    value.isInitialized = true;
    _notify();
  }

  Future<void> play() async {
    await player.play();
  }

  Future<void> pause() async {
    await player.pause();
  }

  Future<void> seekTo(Duration position) async {
    value.position = position;
    _notify();
    await player.seek(position);
  }

  Future<void> setVolume(double volume) async {
    await player.setVolume((volume.clamp(0.0, 1.0)) * 100);
  }

  Future<void> setPlaybackSpeed(double speed) async {
    await player.setRate(speed);
  }

  Future<void> dispose() async {
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    _subs.clear();
    _listeners.clear();
    try {
      await player.dispose();
    } catch (_) {}
  }

  void addListener(VoidCallback listener) {
    if (!_listeners.contains(listener)) _listeners.add(listener);
  }

  void removeListener(VoidCallback listener) {
    _listeners.remove(listener);
  }

  void _notify() {
    for (final l in List<VoidCallback>.of(_listeners)) {
      l();
    }
  }
}

class _BarPainter extends CustomPainter {
  const _BarPainter({required this.value});
  final double value;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, 0);
    final track = Paint()
      ..color = Colors.white.withValues(alpha: 0.22)
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(center, Offset(center.dx, size.height), track);
    final active = Paint()
      ..color = _accent
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    final filled = size.height * value.clamp(0.0, 1.0);
    canvas.drawLine(
      Offset(center.dx, size.height),
      Offset(center.dx, size.height - filled),
      active,
    );
    final thumbY = size.height - filled;
    canvas.drawCircle(
      Offset(center.dx, thumbY),
      6,
      Paint()..color = Colors.white,
    );
  }

  @override
  bool shouldRepaint(covariant _BarPainter old) => old.value != value;
}
