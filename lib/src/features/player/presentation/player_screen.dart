import 'package:cached_network_image/cached_network_image.dart';
import 'package:chewie/chewie.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:video_player/video_player.dart';
import 'package:youtube_player_flutter/youtube_player_flutter.dart';

import 'dart:async';

import '../../../core/config/app_config.dart';
import '../../../core/haptics/app_haptics.dart';
import '../../../core/network/dio_client.dart';
import '../../../core/pip/pip.dart';
import '../../../core/theme/glass.dart';
import '../../../data/download/download_manager.dart';
import '../../../data/download/viduki_links.dart';
import '../../../data/local/local_database.dart';
import '../../../data/local/prefs.dart';
import '../../../data/recommendations/recommendation_repository.dart';
import '../../../data/remote/tmdb_models.dart';
import '../../../data/remote/tmdb_repository.dart';
import '../../../data/streaming/streaming_source.dart';
import '../../detail/presentation/widgets/captcha_download_sheet.dart';
import '../../detail/presentation/widgets/links_sheet.dart';

import 'player_screen_native.dart'
    as native
    show buildNativePlayer, EmbedController;
import 'player_screen_web.dart'
    if (dart.library.io) 'player_screen_web_stub.dart'
    show WebEmbedView;

/// Embed player — glassmorphism edition.
/// - Resolves [streamingSources] (CineSrc + Viduki 1-4).
/// - Native: WebView. Web: inline <iframe> via HtmlElementView.
/// - Viduki auto-fallback advances to the next API on total failure.

class PlayerScreen extends ConsumerStatefulWidget {
  const PlayerScreen({
    super.key,
    required this.tmdbId,
    required this.mediaType,
    this.season,
    this.episode,
    this.youtubeId,
    this.serverId,
    this.initialTitle,
    this.initialPoster,
  });

  final int tmdbId;
  final String mediaType;
  final int? season;
  final int? episode;
  final String? youtubeId;

  /// Optional title/poster handed over by the screen that opened the
  /// player. Seeds the app bar immediately, before the TMDB lookup (or
  /// cached fallback) completes.
  final String? initialTitle;
  final String? initialPoster;

  /// Streaming source id to start on (from history resume). Falls back
  /// to the sticky last-used server, then Server 1.
  final String? serverId;

  @override
  ConsumerState<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends ConsumerState<PlayerScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  VideoPlayerController? _video;
  ChewieController? _chewie;
  YoutubePlayerController? _yt;
  List<PlayableStream> _streams = [];
  int _sourceIndex = 0;

  /// Source id per resolved stream (parallel to [_streams]).
  List<String> _streamSourceIds = [];
  bool _loadingStreams = true;
  // Series launched without season/episode (detail Play button,
  // search, deep links): ask first instead of silently playing S1E1.
  bool _needsPick = false;
  String? _streamError;
  bool _locked = false;
  bool _fullscreen = false;
  native.EmbedController? _embed;
  double _position = 0;
  double? _duration;
  Timer? _pollTimer;
  // History lands once per screen instance. dispose + onEnded
  // can both fire _persistProgress — without this the same
  // title stacks duplicate rows in one session.
  bool _historySaved = false;
  // Fires once per screen instance: the poll saw a confident end-of-
  // video reading and auto-advanced (or decided there is no next).
  bool _autoAdvanced = false;
  // Title generation: bumped on every title swap so stale async
  // lookups (fetch started for title A, finishing while title B plays)
  // can never schedule or navigate Up Next for the wrong show.
  int _titleGen = 0;
  // Schedule-based Up Next (works on every server, even ones the app
  // can't clock-read): overlay state + countdown to the next episode.
  Timer? _upNextTimer;
  bool _showUpNext = false;
  int _upNextCountdown = 0;
  int? _upNextSeason;
  int? _upNextEpisode;
  String _upNextTitle = '';
  // Show-level episode runtime fallback (minutes) for the scheduler.
  int? _fallbackRuntimeMin;
  // Cached native view per source: branch swaps (portrait body vs
  // fullscreen stack) and rotations reuse the SAME WebView instead
  // of reloading the embed from zero. GlobalKey keeps the Element
  // (and its WebView state) alive across parent changes.
  final Map<String, GlobalKey> _nativeKeys = {};
  late final AnimationController _fade;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _title = widget.initialTitle?.trim() ?? '';
    _showName = _title;
    _poster = widget.initialPoster;
    _fade = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 350),
    );
    _loadTitle();
    _refreshLibraryState();
    _applyInitialServer();
    // Whole player is immersive: hide status bar + nav buttons for the
    // entire player screen, not just fullscreen video mode. Sticky so
    // an edge swipe reveals bars transiently without leaving them stuck.
    try {
      unawaited(
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky),
      );
    } catch (_) {}
    // Leaving the app from the player goes straight to the PiP window
    // instead of killing the stream. The route gate in [Pip] keeps
    // settings/sheets/dialogs out of that window.
    Pip.inPip.addListener(_onPipModeChanged);
    if (ref.read(prefsProvider)?.pip() ?? true) {
      unawaited(Pip.setAutoEnter(true));
    }
    if (widget.youtubeId != null && widget.youtubeId!.isNotEmpty && !kIsWeb) {
      _yt = YoutubePlayerController(
        initialVideoId: widget.youtubeId!,
        flags: const YoutubePlayerFlags(autoPlay: true, enableCaption: true),
      );
      _loadingStreams = false;
      _fade.forward();
    } else if (widget.mediaType == 'tv' &&
        (widget.season == null || widget.episode == null)) {
      // Ask season + episode first (see _maybePromptSeasonEpisode).
      _needsPick = true;
      _loadingStreams = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        // ignore: discarded_futures
        _maybePromptSeasonEpisode();
      });
    } else {
      _resolveStreams();
    }
  }

  String _title = '';
  String _showName = '';
  String? _poster;
  String _metaLine = '';
  bool? _inWatchlist;
  bool? _isFav;

  /// TMDB similar/recommendations from the title details — renders the
  /// More Like This row instantly; the ranked engine list swaps in
  /// when its (slower) enrichment finishes.
  List<MediaItem> _instantRecs = [];

  @override
  void didUpdateWidget(covariant PlayerScreen old) {
    super.didUpdateWidget(old);
    // Same route, new title (e.g. tapping a recommendation swaps the
    // query params while the widget type stays put): without this the
    // old state — old streams, old title — survives and the new title
    // never plays. Reset everything and load fresh.
    if (old.tmdbId != widget.tmdbId ||
        old.mediaType != widget.mediaType ||
        old.season != widget.season ||
        old.episode != widget.episode ||
        old.youtubeId != widget.youtubeId ||
        old.serverId != widget.serverId) {
      _resetForNewTitle();
    }
  }

  /// Full state reset for a swapped-in title. Mirrors initState.
  void _resetForNewTitle() {
    if (_fullscreen) _exitFullscreen();
    _titleGen++;
    _pollTimer?.cancel();
    _pollTimer = null;
    _upNextTimer?.cancel();
    _upNextTimer = null;
    _video?.dispose();
    _video = null;
    _chewie?.dispose();
    _chewie = null;
    _yt?.dispose();
    _yt = null;
    _embed = null;
    _nativeKeys.clear();
    setState(() {
      _streams = [];
      _streamSourceIds = [];
      _sourceIndex = 0;
      _loadingStreams = true;
      _streamError = null;
      _title = widget.initialTitle?.trim() ?? '';
      _showName = _title;
      _poster = widget.initialPoster;
      _metaLine = '';
      _historySaved = false;
      _autoAdvanced = false;
      _showUpNext = false;
      _upNextCountdown = 0;
      _upNextSeason = null;
      _upNextEpisode = null;
      _upNextTitle = '';
      _fallbackRuntimeMin = null;
      _needsPick = false;
      _inWatchlist = null;
      _isFav = null;
      _instantRecs = [];
      _fullscreen = false;
      _locked = false;
    });
    _loadTitle();
    _refreshLibraryState();
    _applyInitialServer();
    if (widget.youtubeId != null && widget.youtubeId!.isNotEmpty && !kIsWeb) {
      _yt = YoutubePlayerController(
        initialVideoId: widget.youtubeId!,
        flags: const YoutubePlayerFlags(autoPlay: true, enableCaption: true),
      );
      setState(() => _loadingStreams = false);
      _fade.forward();
    } else {
      _resolveStreams();
    }
  }

  Future<void> _refreshLibraryState() async {
    try {
      final db = await ref.read(localDbProvider.future);
      final w = await db.isInWatchlist(widget.tmdbId, widget.mediaType);
      final f = await db.isFavorite(widget.tmdbId, widget.mediaType);
      if (mounted) {
        setState(() {
          _inWatchlist = w;
          _isFav = f;
        });
      }
    } catch (_) {}
  }

  Future<void> _toggleWatchlistLocal() async {
    AppHaptics.medium();
    final wasIn = _inWatchlist ?? false;
    try {
      final db = await ref.read(localDbProvider.future);
      await db.toggleWatchlist(
        widget.tmdbId,
        widget.mediaType,
        _title.isNotEmpty ? _title : 'TMDB ${widget.tmdbId}',
        _poster,
      );
      bumpRecoTick(ref);
      if (wasIn) {
        AppHaptics.warning();
      } else {
        AppHaptics.success();
      }
      if (mounted) {
        setState(() => _inWatchlist = !(_inWatchlist ?? false));
      }
    } catch (_) {}
  }

  Future<void> _toggleFavLocal() async {
    AppHaptics.light();
    final wasFav = _isFav ?? false;
    try {
      final db = await ref.read(localDbProvider.future);
      await db.toggleFavorite(
        widget.tmdbId,
        widget.mediaType,
        _title.isNotEmpty ? _title : 'TMDB ${widget.tmdbId}',
        _poster,
      );
      bumpRecoTick(ref);
      if (wasFav) {
        AppHaptics.warning();
      } else {
        AppHaptics.success();
      }
      if (mounted) {
        setState(() => _isFav = !(_isFav ?? false));
      }
    } catch (_) {}
  }

  /// Real TMDB title so the header reads like a native player,
  /// never a TMDB id or embed reference.
  ///
  /// Reads through the same persistent-cache provider as the detail
  /// screens. This is important for two reasons:
  ///  * the detail page already fetched this payload, so opening the
  ///    player is an instant cache hit instead of a second TMDB request;
  ///  * when TMDB is rate-limited/offline, the provider still serves the
  ///    stale cached payload, so the header and the "More Like This"
  ///    fallback row are populated instead of staying on "Loading…".
  Future<void> _loadTitle() async {
    try {
      final j = widget.mediaType == 'tv'
          ? await ref.read(tvDetailsProvider(widget.tmdbId).future)
          : await ref.read(movieDetailsProvider(widget.tmdbId).future);
      if (!mounted) return;
      setState(() {
        final t = (j['title'] ?? j['name'] ?? '') as String;
        var full = t;
        if (widget.mediaType == 'tv' &&
            widget.season != null &&
            widget.episode != null) {
          full = '$t • S${widget.season} E${widget.episode}';
        }
        _title = full;
        _showName = t;
        _poster = j['poster_path'] as String?;
        // Header meta: "2025 • Movie • 2h 38m".
        final date =
            ((j['release_date'] ?? j['first_air_date'] ?? '') as String);
        final year = date.split('-').firstOrNull ?? '';
        final typeLabel = widget.mediaType == 'tv' ? 'TV Show' : 'Movie';
        int? mins;
        if (widget.mediaType == 'tv') {
          final runtimes = j['episode_run_time'] as List?;
          mins = (runtimes != null && runtimes.isNotEmpty)
              ? (runtimes.first as num?)?.toInt()
              : null;
        } else {
          mins = (j['runtime'] as num?)?.toInt();
        }
        final parts = [
          if (year.isNotEmpty) year,
          typeLabel,
          if (runtimeLabel(mins).isNotEmpty) runtimeLabel(mins),
        ];
        _metaLine = parts.join(' • ');
        _fallbackRuntimeMin = mins;
        // Instant recommendations: TMDB's own pool from this same
        // payload — no extra fetch, no waiting on engine enrichment.
        final recPool = ((j['recommendations']?['results'] as List?) ?? []);
        final simPool = ((j['similar']?['results'] as List?) ?? []);
        final pool = recPool.isNotEmpty ? recPool : simPool;
        final instant = <MediaItem>[];
        for (final e in pool.take(20)) {
          try {
            final m = MediaItem.fromJson({
              ...(e as Map<String, dynamic>),
              'media_type': widget.mediaType,
            });
            if (m.isReleased) instant.add(m);
          } catch (_) {}
        }
        _instantRecs = instant.take(12).toList();
      });
      // Eager history entry: the title counts as visited even if the
      // stream never connects or dispose runs in a torn-down context.
      _recordHistoryOnce();
    } catch (e) {
      debugPrint('[player] title load failed: $e');
      // Never leave the app bar on “Loading…” forever when TMDB is
      // unreachable and there is no cached payload either.
      if (!mounted || _title.isNotEmpty) return;
      setState(() {
        _title = widget.season != null
            ? 'S${widget.season} E${widget.episode ?? 1}'
            : (widget.mediaType == 'tv' ? 'TV Show' : 'Movie');
        _metaLine = widget.mediaType == 'tv' ? 'TV Show' : 'Movie';
      });
    }
  }

  /// Single-flight history write. Resets its guard on failure so a
  /// later call (e.g. dispose) retries instead of silently dropping.
  Future<void> _recordHistoryOnce() async {
    if (_historySaved || widget.tmdbId <= 0 || !mounted) return;
    _historySaved = true;
    try {
      final db = await ref.read(localDbProvider.future);
      await db.addHistory(
        tmdbId: widget.tmdbId,
        mediaType: widget.mediaType,
        title: _title.isNotEmpty ? _title : 'TMDB ${widget.tmdbId}',
        poster: _poster,
        season: widget.season,
        episode: widget.episode,
        server: _currentSourceId,
      );
      try {
        bumpRecoTick(ref);
      } catch (_) {}
    } catch (e) {
      _historySaved = false;
      debugPrint('[player] history write failed: $e');
    }
  }

  /// Position poll: reads the embed <video> clock every second.
  /// Every 30s the progress snapshot is persisted (history +
  /// continue-watching), so kills/backgrounding never lose it.
  void _startPolling() {
    _pollTimer?.cancel();
    var ticks = 0;
    _pollTimer = Timer.periodic(const Duration(seconds: 1), (_) async {
      if (!mounted || _embed == null) return;
      try {
        final pos = await _embed!.currentTime();
        final dur = await _embed!.duration();
        if (!mounted) return;
        if (pos != null) _position = pos;
        if (dur != null && dur.isFinite) _duration = dur;
        // End-of-video watch: the only in-app end signal for
        // cross-origin embeds. No-ops unless every guard passes.
        // ignore: discarded_futures
        if (!_autoAdvanced) _maybeAutoAdvance();
        if (++ticks % 30 == 0) {
          // Periodic save: progress only. History lands once on
          // dispose — otherwise every poll piles a duplicate row.
          try {
            final db = await ref.read(localDbProvider.future);
            final pos = (_position * 1000).toInt();
            final dur = ((_duration ?? 0) * 1000).toInt();
            if (pos > 5000) {
              await db.saveProgress(
                tmdbId: widget.tmdbId,
                mediaType: widget.mediaType,
                title: _title.isNotEmpty ? _title : 'TMDB ${widget.tmdbId}',
                poster: _poster,
                season: widget.season,
                episode: widget.episode,
                positionMs: pos,
                durationMs: dur,
              );
            }
          } catch (_) {}
        }
      } catch (_) {}
    });
  }

  /// In-app auto play next for TV: when the embed clock sits at the end
  /// (and the Auto Play Next pref is on), route to the next episode.
  /// Guards (duration > 2min, position > 30s, < 2s remaining) keep
  /// mid-roll/adclock wobbles from false-triggering. Movies have no
  /// next episode — progress just persists at the end.
  Future<void> _maybeAutoAdvance() async {
    if (_autoAdvanced || !mounted) return;
    if (widget.mediaType != 'tv') return;
    final s = widget.season;
    final e = widget.episode;
    if (s == null || e == null) return;
    bool enabled = true;
    try {
      enabled = ref.read(prefsProvider)?.autoNext() ?? true;
    } catch (_) {}
    if (!enabled) return;
    final dur = _duration;
    if (dur == null || !dur.isFinite || dur < 120) return;
    if (_position < 30 || (dur - _position) > 2.0) return;
    _autoAdvanced = true;
    _cancelUpNext();
    final gen = _titleGen;
    final next = await _fetchNextEpisode();
    if (!mounted || gen != _titleGen) return;
    if (next == null) {
      await _persistProgress();
      return;
    }
    if (!mounted) return;
    context.pushReplacement(
      '/player?tmdbId=${widget.tmdbId}&type=tv'
      '&season=${next.season}'
      '&episode=${next.episode}',
    );
  }

  /// Shared navigation for timer / Play-now / manual next-episode
  /// paths. Single-flight per screen instance via [_autoAdvanced].
  void _goToEpisode(int season, int episode) {
    if (!mounted || _autoAdvanced) return;
    _autoAdvanced = true;
    _cancelUpNext();
    context.pushReplacement(
      '/player?tmdbId=${widget.tmdbId}&type=tv'
      '&season=$season'
      '&episode=$episode',
    );
  }

  /// Next-episode resolution against TMDB season data: E+1 in this
  /// season, else S+1 E1 on finales, else null (series finale).
  /// Also returns this episode's runtime for the Up-Next scheduler.
  Future<({int season, int episode, String title, int runtimeMin})?>
  _fetchNextEpisode() async {
    final s = widget.season;
    final e = widget.episode;
    if (s == null || e == null) return null;
    try {
      final api = ref.read(tmdbApiProvider);
      final seasonJson = await api.seasonDetails(widget.tmdbId, s);
      if (!mounted) return null;
      final byNum = <int, Map<String, dynamic>>{};
      for (final ep in (seasonJson['episodes'] as List?) ?? []) {
        final m = ep as Map<String, dynamic>;
        final n = m['episode_number'];
        if (n is num) byNum[n.toInt()] = m;
      }
      var runtimeMin = 0;
      final r = byNum[e]?['runtime'];
      if (r is num) runtimeMin = r.toInt();
      if (runtimeMin <= 0) runtimeMin = _fallbackRuntimeMin ?? 0;
      if (byNum.containsKey(e + 1)) {
        final m = byNum[e + 1]!;
        return (
          season: s,
          episode: e + 1,
          title: '${m['name'] ?? 'Episode ${e + 1}'}',
          runtimeMin: runtimeMin,
        );
      }
      try {
        final nextJson = await api.seasonDetails(widget.tmdbId, s + 1);
        if (!mounted) return null;
        final nextEps = (nextJson['episodes'] as List?) ?? [];
        if (nextEps.isNotEmpty) {
          final m = nextEps.first as Map<String, dynamic>;
          var firstEp = 1;
          final n = m['episode_number'];
          if (n is num) firstEp = n.toInt();
          return (
            season: s + 1,
            episode: firstEp,
            title: '${m['name'] ?? 'Episode $firstEp'}',
            runtimeMin: runtimeMin,
          );
        }
      } catch (_) {}
    } catch (_) {}
    return null;
  }

  /// Schedule-based Up Next for embeds the app can't clock-read
  /// (Viduki cross-origin frames → position/duration stay null, so the
  /// poll watch never fires). Shows a cancellable overlay ~30s before
  /// the TMDB-runtime-based estimate, then advances on countdown end.
  Future<void> _planAutoNext() async {
    if (_upNextTimer != null || _autoAdvanced || _showUpNext || !mounted) {
      return;
    }
    if (widget.mediaType != 'tv' ||
        widget.season == null ||
        widget.episode == null) {
      return;
    }
    bool enabled = true;
    try {
      enabled = ref.read(prefsProvider)?.autoNext() ?? true;
    } catch (_) {}
    if (!enabled) return;
    final gen = _titleGen;
    final next = await _fetchNextEpisode();
    if (!mounted ||
        gen != _titleGen ||
        next == null ||
        _upNextTimer != null ||
        _autoAdvanced ||
        _showUpNext) {
      return;
    }
    var runtimeSec = next.runtimeMin * 60;
    if (runtimeSec < 180) runtimeSec = 42 * 60;
    // Overlay ~30s before the estimated end (min 60s in, so short
    // clips still schedule). Pauses/seeks shift real playback off
    // this estimate — the overlay is cancellable for exactly that.
    var delaySec = runtimeSec - 30;
    if (delaySec < 60) delaySec = 60;
    _upNextSeason = next.season;
    _upNextEpisode = next.episode;
    _upNextTitle = next.title;
    _upNextTimer = Timer(Duration(seconds: delaySec), () {
      _upNextTimer = null;
      if (!mounted || _autoAdvanced) return;
      setState(() {
        _showUpNext = true;
        _upNextCountdown = 30;
      });
      _upNextTimer = Timer.periodic(const Duration(seconds: 1), (t) {
        if (!mounted || _autoAdvanced) {
          t.cancel();
          _upNextTimer = null;
          return;
        }
        if (_upNextCountdown <= 1) {
          t.cancel();
          _upNextTimer = null;
          _goToEpisode(_upNextSeason!, _upNextEpisode!);
          return;
        }
        if (mounted) setState(() => _upNextCountdown--);
      });
    });
  }

  /// Manual Next (action-row tile): same resolution, snackbar when
  /// already on the latest episode.
  Future<void> _playNextManual() async {
    AppHaptics.medium();
    if (_autoAdvanced || !mounted) return;
    if (widget.mediaType != 'tv' ||
        widget.season == null ||
        widget.episode == null) {
      return;
    }
    final gen = _titleGen;
    final next = await _fetchNextEpisode();
    if (!mounted || gen != _titleGen) return;
    if (next == null) {
      _autoAdvanced = true;
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("You're on the latest episode.")),
        );
      }
      return;
    }
    _goToEpisode(next.season, next.episode);
  }

  /// Trusted end signal from embeds with a player-event API (VidSrc.sh
  /// PLAYER_EVENT/completed). Exact — unlike the runtime estimate — so
  /// it wins whenever it arrives: cancel the scheduler, resolve next.
  Future<void> _onEmbedCompleted() async {
    if (_autoAdvanced || !mounted) return;
    if (widget.mediaType != 'tv' ||
        widget.season == null ||
        widget.episode == null) {
      // Movies: a completed event just seals progress.
      await _persistProgress();
      return;
    }
    bool enabled = true;
    try {
      enabled = ref.read(prefsProvider)?.autoNext() ?? true;
    } catch (_) {}
    if (!enabled || !mounted) return;
    _autoAdvanced = true;
    _cancelUpNext();
    final next = await _fetchNextEpisode();
    if (!mounted) return;
    if (next == null) {
      await _persistProgress();
      return;
    }
    if (!mounted) return;
    context.pushReplacement(
      '/player?tmdbId=${widget.tmdbId}&type=tv'
      '&season=${next.season}'
      '&episode=${next.episode}',
    );
  }

  void _cancelUpNext() {
    _upNextTimer?.cancel();
    _upNextTimer = null;
    if (mounted && _showUpNext) setState(() => _showUpNext = false);
  }

  /// Series launched without season/episode: two-step bottom sheet
  /// (season → episode), then swaps the player to the pick. Dismissing
  /// either step falls back to S1E1 — today's behavior, unchanged.
  Future<void> _maybePromptSeasonEpisode() async {
    if (!mounted || widget.mediaType != 'tv') return;
    if (widget.season != null && widget.episode != null) {
      if (mounted) setState(() => _needsPick = false);
      return;
    }
    try {
      final api = ref.read(tmdbApiProvider);
      final j = await api.tvDetails(widget.tmdbId);
      if (!mounted) return;
      final seasons = ((j['seasons'] as List?) ?? [])
          .where(
            (s) => (((s as Map)['season_number'] as num?)?.toInt() ?? 0) > 0,
          )
          .toList();
      if (seasons.isEmpty) {
        _fallbackFirstEpisode();
        return;
      }
      final pickedSeason = await showModalBottomSheet<int>(
        context: context,
        backgroundColor: Glass.surface,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        builder: (ctx) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Padding(
                padding: EdgeInsets.all(16),
                child: Text(
                  'Choose season',
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w700,
                    fontSize: 16,
                  ),
                ),
              ),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: seasons.length,
                  itemBuilder: (_, i) {
                    final s = seasons[i] as Map;
                    final n = ((s['season_number'] as num?)?.toInt() ?? 0);
                    return ListTile(
                      leading: ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: SizedBox(
                          width: 44,
                          height: 66,
                          child: s['poster_path'] == null
                              ? Container(
                                  color: Colors.white10,
                                  child: const Icon(
                                    Icons.tv,
                                    color: Colors.white54,
                                  ),
                                )
                              : CachedNetworkImage(
                                  imageUrl: AppConfig.posterUrl(
                                    s['poster_path'] as String?,
                                  ),
                                  fit: BoxFit.cover,
                                  errorWidget: (_, _, _) =>
                                      const Icon(Icons.broken_image),
                                ),
                        ),
                      ),
                      title: Text(
                        (s['name'] ?? 'Season $n') as String,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      subtitle: Text(
                        '${s['episode_count'] ?? '?'} episodes',
                        style: const TextStyle(
                          color: Colors.white54,
                          fontSize: 12,
                        ),
                      ),
                      trailing: const Icon(
                        Icons.chevron_right,
                        color: Colors.white38,
                      ),
                      onTap: () => Navigator.of(ctx).pop(n),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      );
      if (!mounted) return;
      if (pickedSeason == null) {
        _fallbackFirstEpisode();
        return;
      }
      final sj = await api.seasonDetails(widget.tmdbId, pickedSeason);
      if (!mounted) return;
      final eps = ((sj['episodes'] as List?) ?? [])
          .map((e) => EpisodeItem.fromJson(e as Map<String, dynamic>))
          .toList();
      if (eps.isEmpty) {
        _fallbackFirstEpisode();
        return;
      }
      final pickedEp = await showModalBottomSheet<int>(
        context: context,
        backgroundColor: Glass.surface,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        builder: (ctx) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  'Season $pickedSeason • Choose episode',
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w700,
                    fontSize: 16,
                  ),
                ),
              ),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: eps.length,
                  itemBuilder: (_, i) {
                    final e = eps[i];
                    return ListTile(
                      leading: ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: SizedBox(
                          width: 72,
                          height: 40,
                          child: e.stillPath == null || e.stillPath!.isEmpty
                              ? Container(
                                  color: Colors.white10,
                                  child: const Icon(
                                    Icons.tv,
                                    color: Colors.white54,
                                    size: 20,
                                  ),
                                )
                              : CachedNetworkImage(
                                  imageUrl: AppConfig.backdropUrl(e.stillPath),
                                  fit: BoxFit.cover,
                                  errorWidget: (_, _, _) =>
                                      const Icon(Icons.broken_image),
                                ),
                        ),
                      ),
                      title: Text(
                        'E${e.episodeNumber} • ${e.name}',
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      trailing: const Icon(
                        Icons.play_circle_outline,
                        color: Glass.accent,
                      ),
                      onTap: () => Navigator.of(ctx).pop(e.episodeNumber),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      );
      if (!mounted) return;
      final e = pickedEp ?? eps.first.episodeNumber;
      context.pushReplacement(
        '/player?tmdbId=${widget.tmdbId}&type=tv'
        '&season=$pickedSeason&episode=$e',
      );
    } catch (_) {
      _fallbackFirstEpisode();
    }
  }

  void _fallbackFirstEpisode() {
    if (!mounted) return;
    context.pushReplacement(
      '/player?tmdbId=${widget.tmdbId}&type=tv&season=1&episode=1',
    );
  }

  /// Start on the requested server (history resume), else the sticky
  /// last-used server, else Server 1. The streams list follows the
  /// registry order, so an index switch never reloads anything.
  void _applyInitialServer() {
    final direct = _indexOfServer(widget.serverId);
    if (direct >= 0) {
      _sourceIndex = direct;
      _persistLastServer();
      return;
    }
    Future.microtask(() {
      if (!mounted) return;
      String last = '';
      try {
        last = ref.read(prefsProvider)?.lastServer() ?? '';
      } catch (_) {}
      final i = _indexOfServer(last.isEmpty ? null : last);
      if (i >= 0 && i != _sourceIndex && mounted) {
        setState(() => _sourceIndex = i);
      }
    });
  }

  int _indexOfServer(String? id) {
    if (id == null || id.isEmpty) return -1;
    return streamingSources.indexWhere((s) => s.id == id);
  }

  /// Central server switch: updates the picture, remembers the
  /// choice on-device for the next title, and refreshes the stored
  /// server on this title's history row so resume uses the server
  /// actually watched.
  void _selectSource(int i) {
    AppHaptics.selection();
    if (_streams.isEmpty) return;
    final idx = i.clamp(0, _streams.length - 1);
    if (mounted) setState(() => _sourceIndex = idx);
    _persistLastServer();
    _syncHistoryServer();
  }

  /// Push the current server onto the history row (fire-and-forget).
  Future<void> _syncHistoryServer() async {
    if (widget.tmdbId <= 0) return;
    try {
      final db = await ref.read(localDbProvider.future);
      await db.updateHistoryServer(
        tmdbId: widget.tmdbId,
        mediaType: widget.mediaType,
        season: widget.season,
        episode: widget.episode,
        server: _currentSourceId,
      );
    } catch (_) {}
  }

  String get _currentSourceId {
    if (_streamSourceIds.isNotEmpty && _sourceIndex < _streamSourceIds.length) {
      return _streamSourceIds[_sourceIndex];
    }
    final i = _sourceIndex.clamp(0, streamingSources.length - 1);
    return streamingSources[i].id;
  }

  Future<void> _persistLastServer() async {
    try {
      await ref.read(prefsProvider)?.setLastServer(_currentSourceId);
    } catch (_) {}
  }

  Future<void> _resolveStreams() async {
    setState(() {
      _loadingStreams = true;
      _streamError = null;
    });
    _fade.reset();
    // The Auto Play Next switch lives in prefs — feed it into every
    // resolve so toggling actually changes the embed URL (CineSrc
    // autonext flag) instead of re-resolving identical streams.
    bool autoNext = true;
    try {
      autoNext = ref.read(prefsProvider)?.autoNext() ?? true;
    } catch (_) {}
    final out = <PlayableStream>[];
    final ids = <String>[];
    for (final src in streamingSources) {
      try {
        final resolved = await src.resolve(
          tmdbId: widget.tmdbId,
          mediaType: widget.mediaType,
          season: widget.season,
          episode: widget.episode,
          autoNext: autoNext,
        );
        for (var k = 0; k < resolved.length; k++) {
          out.add(resolved[k]);
          ids.add(src.id);
        }
      } catch (_) {}
    }
    if (!mounted) return;
    // Align the sticky/requested server against what actually
    // resolved (a failed source would otherwise shift indices).
    var want = widget.serverId ?? '';
    if (want.isEmpty) {
      try {
        want = ref.read(prefsProvider)?.lastServer() ?? '';
      } catch (_) {}
    }
    setState(() {
      _streams = out;
      _streamSourceIds = ids;
      if (_sourceIndex >= out.length) _sourceIndex = 0;
      final at = want.isEmpty ? -1 : ids.indexOf(want);
      if (at >= 0) _sourceIndex = at;
      _loadingStreams = false;
      if (out.isEmpty) {
        _streamError = 'unavailable';
      }
    });
    _startPolling();
    // Schedule-based Up Next for unreadable embeds; no-op unless this
    // is a TV episode with auto-next on. Cancels when the pref is off.
    if (autoNext) {
      // ignore: discarded_futures
      _planAutoNext();
    } else {
      _cancelUpNext();
    }
    _fade.forward();
    // No auto-fullscreen: the user turns the phone when they want
    // landscape. Portrait keeps the natural 16:9 frame.
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Background play: audio from the embed keeps running when the
    // user leaves the app, unless the toggle is off — then the stream
    // is paused so it can't bleed from a hidden WebView.
    if (state == AppLifecycleState.paused) {
      // The PiP window must keep playing even with background play
      // off — backgrounding is what put it there.
      if (Pip.inPip.value || Pip.willAutoEnter) return;
      final keep = ref.read(prefsProvider)?.backgroundPlay() ?? false;
      if (!keep) {
        final embed = _embed;
        if (embed != null) {
          try {
            unawaited(embed.pause());
          } catch (_) {}
        }
      }
    }
  }

  /// PiP shows the video only: the lock and all chrome are dropped when
  /// the window opens, and the previous layout is restored on return.
  bool _pipWasFullscreen = false;

  void _onPipModeChanged() {
    if (!mounted) return;
    if (Pip.inPip.value) {
      _pipWasFullscreen = _fullscreen;
      setState(() {
        _locked = false;
        _fullscreen = true;
      });
    } else {
      setState(() => _fullscreen = _pipWasFullscreen);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    Pip.inPip.removeListener(_onPipModeChanged);
    // Leaving the player: always restore system UI + orientation, even
    // if we were never in fullscreen (_exitFullscreen early-returns
    // otherwise). dispose is sync so futures are fire-and-forget.
    try {
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    } catch (_) {}
    try {
      unawaited(
        SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]),
      );
    } catch (_) {}
    // ignore: discarded_futures
    _persistProgress();
    // ignore: discarded_futures
    _exitFullscreen();
    // _exitFullscreen restores to player-immersive (sticky); exiting the
    // screen itself must end at edgeToEdge, so restore again last — this
    // future queues after _exitFullscreen's and wins. Covers PopScope pop
    // since pop disposes this State.
    try {
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    } catch (_) {}
    try {
      unawaited(
        SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]),
      );
    } catch (_) {}
    _pollTimer?.cancel();
    _upNextTimer?.cancel();
    _upNextTimer = null;
    unawaited(Pip.setAutoEnter(false));
    _fade.dispose();
    _video?.dispose();
    _chewie?.dispose();
    _yt?.dispose();
    super.dispose();
  }

  Future<void> _persistProgress() async {
    try {
      final db = await ref.read(localDbProvider.future);
      int pos = 0, dur = 0;
      if (_video != null && _video!.value.isInitialized) {
        pos = _video!.value.position.inMilliseconds;
        dur = _video!.value.duration.inMilliseconds;
      } else {
        // Embed path: poll-tracked clock (seconds → ms).
        pos = (_position * 1000).toInt();
        dur = ((_duration ?? 0) * 1000).toInt();
      }
      final title = _title.isNotEmpty ? _title : 'TMDB ${widget.tmdbId}';
      if (pos > 5000) {
        await db.saveProgress(
          tmdbId: widget.tmdbId,
          mediaType: widget.mediaType,
          title: title,
          poster: _poster,
          season: widget.season,
          episode: widget.episode,
          positionMs: pos,
          durationMs: dur,
        );
      }
      // History (visited titles) + taste-profile tick live in one
      // guarded helper so failures log instead of vanishing.
      await _recordHistoryOnce();
      // Record the server actually playing, not just the one
      // selected when the title loaded.
      await _syncHistoryServer();
      // Watch activity feeds the on-device taste profile.
      try {
        bumpRecoTick(ref);
      } catch (_) {}
    } catch (e) {
      debugPrint('[player] persist failed: $e');
    }
  }

  void _onWebFallback() {
    if (!mounted || _streams.isEmpty) return;
    if (_sourceIndex + 1 < _streams.length) {
      _selectSource(_sourceIndex + 1);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Switched to ${_streams[_sourceIndex].label}')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = _title.isNotEmpty
        ? _title
        : (widget.season != null
              ? 'S${widget.season} E${widget.episode}'
              : 'Loading…');
    final subtitle = _metaLine.isNotEmpty
        ? _metaLine
        : (widget.season != null
              ? 'S${widget.season} E${widget.episode}'
              : widget.mediaType.toUpperCase());
    final fav = _isFav ?? false;
    return PopScope(
      // Fullscreen consumes the back button: first press drops back
      // to portrait, only the next press leaves the player.
      canPop: !_fullscreen,
      onPopInvokedWithResult: (didPop, _) async {
        if (!didPop && _fullscreen) await _exitFullscreen();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        extendBody: true,
        extendBodyBehindAppBar: _fullscreen,
        appBar: (_locked || _fullscreen)
            ? null
            : AppBar(
                backgroundColor: Glass.surface.withValues(alpha: 0.9),
                elevation: 0,
                leading: IconButton(
                  tooltip: 'Back',
                  icon: const Icon(Icons.arrow_back),
                  onPressed: () => Navigator.of(context).maybePop(),
                ),
                title: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 16,
                      ),
                    ),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Glass.inkFaint,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
                actions: [
                  IconButton(
                    tooltip: 'Picture in picture',
                    icon: const Icon(Icons.picture_in_picture_alt_rounded),
                    onPressed: _enterPip,
                  ),
                  IconButton(
                    tooltip: fav ? 'Remove from favorites' : 'Add to favorites',
                    icon: Icon(
                      fav ? Icons.favorite : Icons.favorite_border,
                      color: fav ? Colors.red : Glass.ink,
                    ),
                    onPressed: _toggleFavLocal,
                  ),
                  IconButton(
                    icon: Icon(_locked ? Icons.lock : Icons.lock_open),
                    onPressed: () {
                      AppHaptics.selection();
                      setState(() => _locked = !_locked);
                    },
                  ),
                ],
              ),
        body: _fullscreen
            // True fullscreen: video fills everything; web player
            // owns transport, single exit button overlays the corner.
            ? Stack(
                children: [
                  Positioned.fill(
                    child: Container(
                      color: Colors.black,
                      child: _buildPlayer(bare: true),
                    ),
                  ),
                  if (!Pip.inPip.value)
                    Positioned(
                      top: 12,
                      right: 12,
                      child: Row(
                        children: [
                          Material(
                            color: Colors.black54,
                            shape: const CircleBorder(),
                            child: IconButton(
                              icon: const Icon(
                                Icons.picture_in_picture_alt_rounded,
                                color: Colors.white,
                              ),
                              tooltip: 'Picture in picture',
                              onPressed: _enterPip,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Material(
                            color: Colors.black54,
                            shape: const CircleBorder(),
                            child: IconButton(
                              icon: const Icon(
                                Icons.fullscreen_exit,
                                color: Colors.white,
                              ),
                              tooltip: 'Exit fullscreen',
                              onPressed: _toggleFullscreen,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              )
            : Container(
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [Glass.bgMid, Glass.bgTop, Glass.bgBottom],
                  ),
                ),
                child: SafeArea(
                  child: Stack(
                    children: [
                      SingleChildScrollView(
                        child: Column(
                          children: [
                            // Video card: web player owns all transport.
                            // Constrained height so short viewports
                            // (Chrome 720p, landscape phones) never overflow.
                            ConstrainedBox(
                              constraints: BoxConstraints(
                                maxHeight:
                                    MediaQuery.sizeOf(context).height * 0.52,
                              ),
                              child: _VideoCard(
                                child: FadeTransition(
                                  opacity: _fade,
                                  child: SlideTransition(
                                    position: _fade.drive(
                                      Tween(
                                        begin: const Offset(0, 0.03),
                                        end: Offset.zero,
                                      ),
                                    ),
                                    child: _buildPlayer(),
                                  ),
                                ),
                              ),
                            ),
                            _buildGlassSourceBar(),
                            _buildActionRow(),
                            // 1st rail: Up Next (same show). 2nd rail below:
                            // recommendations.
                            if (widget.mediaType == 'tv' &&
                                widget.season != null)
                              _NextUpSection(
                                tmdbId: widget.tmdbId,
                                season: widget.season!,
                                episode: widget.episode,
                              ),
                            // Recommendations for what's playing now.
                            _PlayingNowRecs(
                              mediaType: widget.mediaType,
                              tmdbId: widget.tmdbId,
                              fallback: _instantRecs,
                            ),
                          ],
                        ),
                      ),
                      // Schedule-based Up Next banner (all servers).
                      if (_showUpNext) _buildUpNextOverlay(),
                    ],
                  ),
                ),
              ),
      ),
    );
  }

  /// Netflix-style Up Next banner: next-episode title, live countdown,
  /// Play-now and Cancel. Overlays the scroll content near the bottom
  /// and never touches the video card.
  Widget _buildUpNextOverlay() {
    final s = _upNextSeason;
    final e = _upNextEpisode;
    return Positioned(
      left: 12,
      right: 12,
      bottom: 12,
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Glass.surface.withValues(alpha: 0.97),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: Glass.accent.withValues(alpha: 0.5)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.5),
              blurRadius: 24,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Text(
                  'Up Next',
                  style: TextStyle(
                    color: Glass.accentBright,
                    fontWeight: FontWeight.w800,
                    fontSize: 13,
                    letterSpacing: 1.2,
                  ),
                ),
                const Spacer(),
                Text(
                  'in $_upNextCountdown s',
                  style: const TextStyle(color: Glass.inkFaint, fontSize: 12),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              s != null && e != null ? 'S$s E$e • $_upNextTitle' : _upNextTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Glass.ink,
                fontWeight: FontWeight.w700,
                fontSize: 15,
              ),
            ),
            const SizedBox(height: 10),
            LinearProgressIndicator(
              value: (30 - _upNextCountdown).clamp(0, 30) / 30,
              minHeight: 4,
              borderRadius: BorderRadius.circular(2),
              backgroundColor: Colors.white.withValues(alpha: 0.12),
              valueColor: const AlwaysStoppedAnimation(Glass.accent),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: Glass.accent,
                      foregroundColor: Glass.onAccent,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    onPressed: s == null || e == null
                        ? null
                        : () {
                            AppHaptics.medium();
                            _goToEpisode(s, e);
                          },
                    child: const Text(
                      'Play now',
                      style: TextStyle(fontWeight: FontWeight.w800),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Glass.inkDim,
                      side: const BorderSide(color: Colors.white24),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    onPressed: () {
                      AppHaptics.light();
                      _autoAdvanced = true;
                      _cancelUpNext();
                    },
                    child: const Text('Cancel'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPlayer({bool bare = false}) {
    if (_yt != null) {
      final yt = YoutubePlayer(
        controller: _yt!,
        showVideoProgressIndicator: true,
        onEnded: (_) {
          _persistProgress();
          // ignore: discarded_futures
          _maybeAutoAdvance();
        },
      );
      return bare ? yt : _glassFrame(yt);
    }
    if (_needsPick) {
      return Center(
        child: _GlassCard(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.live_tv, color: Colors.white54, size: 48),
              const SizedBox(height: 12),
              const Text(
                'Pick a season and episode to start.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white70),
              ),
              const SizedBox(height: 16),
              FilledButton.tonal(
                onPressed: () {
                  // ignore: discarded_futures
                  _maybePromptSeasonEpisode();
                },
                child: const Text('Choose episode'),
              ),
            ],
          ),
        ),
      );
    }
    if (_loadingStreams) {
      return const Center(child: _GlassLoader(label: 'Finding streams…'));
    }
    if (_streamError != null || _streams.isEmpty) {
      return Center(
        child: _GlassCard(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.cloud_off, color: Colors.white54, size: 48),
              const SizedBox(height: 12),
              const Text(
                'This title is unavailable right now.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white70),
              ),
              const SizedBox(height: 16),
              FilledButton.tonal(
                onPressed: () {
                  AppHaptics.light();
                  _resolveStreams();
                },
                child: const Text('Try again'),
              ),
            ],
          ),
        ),
      );
    }
    if (kIsWeb) {
      final current = _streams[_sourceIndex];
      final view = WebEmbedView(
        key: ValueKey(current.url.toString()),
        stream: current,
        onFallbackMessage: _onWebFallback,
        onCompleted: () {
          // ignore: discarded_futures
          _onEmbedCompleted();
        },
      );
      if (bare) return view;
      return _glassFrame(view);
    }
    if (bare) return _nativeViewFor(_sourceIndex);
    return _glassFrame(_nativeViewFor(_sourceIndex));
  }

  /// One persistent native view: same GlobalKey across portrait /
  /// fullscreen branch swaps and rotations, live sourceIndex prop
  /// so server switches actually reload. The Element (and WebView)
  /// survives parent changes; didUpdateWidget drives loads.
  Widget _nativeViewFor(int index) {
    final key = _nativeKeys.putIfAbsent('embed', () => GlobalKey());
    return native.buildNativePlayer(
      key: key,
      context: context,
      ref: ref,
      tmdbId: widget.tmdbId,
      mediaType: widget.mediaType,
      season: widget.season,
      episode: widget.episode,
      streams: _streams,
      sourceIndex: _sourceIndex,
      onSelectSource: (i) => _selectSource(i),
      onController: (c) {
        _embed = c;
        _startPolling();
      },
      onCompleted: () {
        // ignore: discarded_futures
        _onEmbedCompleted();
      },
      onProgress: (pos, dur) {
        // Real clock from event-capable embeds (VidSrc.sh): feeds
        // continue-watching persistence + the poll end-watch.
        _position = pos;
        _duration = dur;
      },
      onEmbedFullscreen: (on) {
        // The streaming site's own fullscreen button is the only way in
        // from portrait. Mark the app fullscreen too: when the site
        // drops its surface (a tap after the controls hide triggers an
        // ad handler), the app stays fullscreen instead of snapping to
        // portrait. Only the app's exit button / back leaves fullscreen.
        if (on && !_fullscreen) setState(() => _fullscreen = true);
        unawaited(_applyPlayerOrientation(landscape: on));
      },
      onFallback: () {
        if (_sourceIndex + 1 < _streams.length && mounted) {
          _selectSource(_sourceIndex + 1);
        }
      },
      subtitleScale: ref.watch(subtitleScaleProvider),
    );
  }

  /// Rounded frame around the video surface.
  Widget _glassFrame(Widget child) {
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.45),
              blurRadius: 24,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(19),
          child: Container(color: Colors.black, child: child),
        ),
      ),
    );
  }

  /// Server picker: "Servers" header with an Auto Play Next switch
  /// (persisted to prefs, applied by reloading the embed with the new
  /// autonext flag) plus mint-accented server cards — the app's
  /// stream-selection surface.
  Widget _buildGlassSourceBar() {
    if (_streams.isEmpty) return const SizedBox.shrink();
    final prefs = ref.watch(prefsProvider);
    final autoNext = prefs?.autoNext() ?? true;
    const fallbacks = ['HD • Fastest', 'Multi Quality', 'Language', 'Backup'];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
          child: Row(
            children: [
              Icon(Icons.dns_rounded, size: 18, color: Glass.accentBright),
              const SizedBox(width: 8),
              const Text(
                'Servers',
                style: TextStyle(
                  color: Glass.ink,
                  fontWeight: FontWeight.w800,
                  fontSize: 15,
                  letterSpacing: -0.2,
                ),
              ),
              Text(
                '  ${_streams.length}',
                style: const TextStyle(
                  color: Glass.inkFaint,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              const Text(
                'Auto Play Next',
                style: TextStyle(color: Glass.inkFaint, fontSize: 12),
              ),
              const SizedBox(width: 4),
              SizedBox(
                height: 30,
                child: FittedBox(
                  fit: BoxFit.fill,
                  child: Switch(
                    value: autoNext,
                    activeThumbColor: Glass.accent,
                    activeTrackColor: Glass.accent.withValues(alpha: 0.35),
                    onChanged: (v) async {
                      await prefs?.setAutoNext(v);
                      if (!mounted) return;
                      setState(() {});
                      if (v) {
                        // Switched on mid-play: schedule in-app Up Next from
                        // here — no reload, playback keeps its position.
                        // ignore: discarded_futures
                        _planAutoNext();
                      } else {
                        _cancelUpNext();
                        // Switched off: strip the embed-internal flag too so
                        // CineSrc can't advance behind the app's back.
                        // (Restarts the stream from zero.)
                        _resolveStreams();
                      }
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
        SizedBox(
          height: 78,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            padding: const EdgeInsets.symmetric(horizontal: 14),
            itemCount: _streams.length,
            separatorBuilder: (_, _) => const SizedBox(width: 10),
            itemBuilder: (_, i) {
              final selected = i == _sourceIndex;
              final parts = _streams[i].label.split('•');
              final name = parts.first.trim();
              var sub = parts.length > 1
                  ? parts.sublist(1).join('•').trim()
                  : '';
              if (sub.isEmpty && i < fallbacks.length) {
                sub = fallbacks[i];
              }
              return InkWell(
                borderRadius: BorderRadius.circular(16),
                onTap: () {
                  if (i == _sourceIndex) return;
                  _selectSource(i);
                },
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 250),
                  curve: Curves.easeOutCubic,
                  width: 150,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: selected
                        ? Glass.accent.withValues(alpha: 0.14)
                        : Glass.surface,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: selected
                          ? Glass.accent.withValues(alpha: 0.55)
                          : Glass.hairline,
                      width: selected ? 1.4 : 1,
                    ),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 30,
                        height: 30,
                        decoration: BoxDecoration(
                          color: selected
                              ? Glass.accent.withValues(alpha: 0.2)
                              : Colors.white.withValues(alpha: 0.06),
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          Icons.sensors_rounded,
                          color: selected ? Glass.accentBright : Glass.inkFaint,
                          size: 17,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Glass.ink,
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            Text(
                              sub,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: selected
                                    ? Glass.accentBright
                                    : Glass.inkFaint,
                                fontSize: 10,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (selected)
                        Container(
                          width: 24,
                          height: 24,
                          decoration: const BoxDecoration(
                            color: Glass.accent,
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            Icons.play_arrow_rounded,
                            color: Glass.onAccent,
                            size: 15,
                          ),
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  /// Download flow: same premium links sheet as the detail pages,
  /// resolving links for whatever is playing — the movie, or the
  /// current TV episode. Pauses the embed while the sheet is up.
  Future<void> _download() async {
    final isTv = widget.mediaType == 'tv';
    if (isTv && (widget.season == null || widget.episode == null)) return;
    // Do not block opening the sheet on haptics or the WebView pause:
    // pausing the embed can wait for its JS bridge and made the button
    // feel unresponsive for a second or more.
    unawaited(AppHaptics.medium());
    final base = _showName.isNotEmpty
        ? _showName
        : (_title.isNotEmpty ? _title : 'TMDB ${widget.tmdbId}');
    final title = isTv ? '$base S${widget.season}E${widget.episode}' : base;
    final stream = VidukiLinks(ref.read(dioProvider)).linksStream(
      tmdbId: widget.tmdbId,
      mediaType: widget.mediaType,
      season: isTv ? widget.season : null,
      episode: isTv ? widget.episode : null,
    );
    // Pause in the background and resume once it has actually paused, so
    // the links sheet appears on the very next frame.
    final pauseFuture = _embed?.pause() ?? Future<void>.value();
    await showLinksSheet(
      context: context,
      stream: stream,
      onDownload: (sheetCtx, link) async {
        await AppHaptics.light();
        if (!sheetCtx.mounted) return;
        final resolved = await verifyCaptchaLink(sheetCtx, link);
        if (resolved == null) return;
        try {
          await ref
              .read(downloadManagerProvider)
              .start(
                title: title,
                link: resolved,
                tmdbId: widget.tmdbId,
                mediaType: widget.mediaType,
                season: isTv ? widget.season : null,
                episode: isTv ? widget.episode : null,
                posterPath: _poster,
              );
          if (!sheetCtx.mounted) return;
          Navigator.of(sheetCtx).pop();
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Text('Download started'),
              action: SnackBarAction(
                label: 'VIEW',
                onPressed: () => context.push('/downloads'),
              ),
            ),
          );
        } catch (e) {
          if (!sheetCtx.mounted) return;
          Navigator.of(sheetCtx).pop();
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('$e'.replaceFirst('Exception: ', ''))),
          );
        }
      },
    );
    unawaited(pauseFuture.whenComplete(() => _embed?.play()));
  }

  /// Watchlist / Like tiles under the servers.
  Widget _buildActionRow() {
    final inList = _inWatchlist ?? false;
    final fav = _isFav ?? false;
    Widget tile({
      required IconData icon,
      required String label,
      required bool active,
      required VoidCallback onTap,
    }) {
      const tileAccent = Glass.accent;
      return Expanded(
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: onTap,
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 12),
              decoration: BoxDecoration(
                color: active
                    ? tileAccent.withValues(alpha: 0.12)
                    : Glass.surface,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: active
                      ? tileAccent.withValues(alpha: 0.45)
                      : Glass.hairline,
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    icon,
                    color: active ? Glass.accentBright : Glass.inkDim,
                    size: 22,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    label,
                    style: const TextStyle(
                      color: Glass.inkDim,
                      fontSize: 11,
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

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
      child: Row(
        children: [
          tile(
            icon: inList ? Icons.bookmark_added : Icons.bookmark_add_outlined,
            label: 'Watchlist',
            active: inList,
            onTap: _toggleWatchlistLocal,
          ),
          const SizedBox(width: 8),
          tile(
            icon: fav ? Icons.favorite : Icons.favorite_border,
            label: 'Like',
            active: fav,
            onTap: _toggleFavLocal,
          ),
          if (widget.youtubeId == null &&
              (widget.mediaType != 'tv' ||
                  (widget.season != null && widget.episode != null))) ...[
            const SizedBox(width: 8),
            tile(
              icon: Icons.download_rounded,
              label: 'Download',
              active: false,
              onTap: () {
                // ignore: discarded_futures
                _download();
              },
            ),
          ],
          if (widget.mediaType == 'tv' &&
              widget.season != null &&
              widget.episode != null) ...[
            const SizedBox(width: 8),
            tile(
              icon: Icons.skip_next,
              label: 'Next',
              active: false,
              onTap: () {
                // ignore: discarded_futures
                _playNextManual();
              },
            ),
          ],
        ],
      ),
    );
  }

  /// Fullscreen is video-scoped: landscape-only while active,
  /// forced portrait on exit. Position is snapshotted before the
  /// rotation and restored after, so turning never restarts the
  /// stream from zero.
  /// NOTE: the device orientation is left alone — rotating the OS
  /// destroys the WebView surface and reloads the embed from zero
  /// (unfixable, and cross-origin frames can't be seek-restored).
  /// Instead the whole fullscreen overlay rotates as a widget.
  Future<void> _toggleFullscreen() async {
    AppHaptics.selection();
    if (_fullscreen) {
      await _exitFullscreen();
    } else {
      setState(() => _fullscreen = true);
      // Real landscape: the manifest handles orientation|screenSize
      // config changes, and the GlobalKey'd WebView survives the
      // relayout, so playback continues through the turn.
      await SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      await Future.delayed(const Duration(milliseconds: 400));
      await _embed?.play();
    }
  }

  /// Landscape while [landscape], portrait otherwise. Keeps the app's
  /// own fullscreen state intact: leaving the site's fullscreen while
  /// this screen is still fullscreen must not snap back to portrait.
  Future<void> _applyPlayerOrientation({required bool landscape}) async {
    final want = landscape || _fullscreen;
    await SystemChrome.setPreferredOrientations(
      want
          ? [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]
          : [DeviceOrientation.portraitUp],
    );
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }

  Future<void> _exitFullscreen() async {
    if (!_fullscreen) return;
    if (mounted) setState(() => _fullscreen = false);
    // Back to player-immersive (NOT edgeToEdge): the whole player screen
    // stays immersive; only dispose() restores edgeToEdge.
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    await Future.delayed(const Duration(milliseconds: 400));
    await _embed?.play();
  }

  void _enterPip() {
    AppHaptics.light();
    final v = _video;
    final ar = (v != null && v.value.isInitialized && v.value.aspectRatio > 0)
        ? v.value.aspectRatio
        : 16 / 9;
    unawaited(Pip.enter(width: ar, height: 1));
  }
}

/// Up Next rail for the playing TV episode: the episodes still ahead
/// in this season, then next season's episodes. Tapping swaps the
/// player to it. Recommendations render as the second rail below.
class _NextUpSection extends ConsumerWidget {
  const _NextUpSection({
    required this.tmdbId,
    required this.season,
    required this.episode,
  });
  final int tmdbId;
  final int season;
  final int? episode;

  static List<EpisodeItem> _epsOf(AsyncValue<Map<String, dynamic>> v) =>
      v.maybeWhen(
        data: (json) => ((json['episodes'] as List?) ?? [])
            .map((e) => EpisodeItem.fromJson(e as Map<String, dynamic>))
            .toList(),
        orElse: () => [],
      );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cur = ref.watch(
      seasonDetailsProvider((tvId: tmdbId, season: season)),
    );
    final nxt = ref.watch(
      seasonDetailsProvider((tvId: tmdbId, season: season + 1)),
    );
    final remaining = _epsOf(cur)
        .where((e) => episode == null || e.episodeNumber > episode!)
        .toList();
    final nextSeason = _epsOf(nxt);
    if (remaining.isEmpty && nextSeason.isEmpty) {
      return const SizedBox.shrink();
    }
    void open(int s, int e) => context.pushReplacement(
      '/player?tmdbId=$tmdbId&type=tv&season=$s&episode=$e',
    );
    Widget header(String text) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
      child: Text(
        text,
        style: Theme.of(context).textTheme.titleLarge
            ?.copyWith(color: Colors.white, fontWeight: FontWeight.w700),
      ),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (remaining.isNotEmpty) ...[
            header('Up Next • Season $season'),
            for (final e in remaining)
              _NextTile(episode: e, onTap: () => open(season, e.episodeNumber)),
          ],
          if (nextSeason.isNotEmpty) ...[
            header('Season ${season + 1}'),
            for (final e in nextSeason)
              _NextTile(
                episode: e,
                onTap: () => open(season + 1, e.episodeNumber),
              ),
          ],
        ],
      ),
    );
  }
}

/// One upcoming-episode row: still, number + name, overview, play cue.
class _NextTile extends StatelessWidget {
  const _NextTile({required this.episode, required this.onTap});
  final EpisodeItem episode;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final e = episode;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.05),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
            ),
            child: Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: SizedBox(
                    width: 96,
                    height: 54,
                    child: e.stillPath == null || e.stillPath!.isEmpty
                        ? Container(
                            color: Colors.white.withValues(alpha: 0.07),
                            child: const Icon(Icons.tv, size: 24),
                          )
                        : CachedNetworkImage(
                            imageUrl: AppConfig.backdropUrl(e.stillPath),
                            fit: BoxFit.cover,
                            errorWidget: (_, _, _) =>
                                const Icon(Icons.broken_image),
                          ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'E${e.episodeNumber} • ${e.name}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                          fontSize: 14,
                        ),
                      ),
                      if (e.overview.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          e.overview,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white54,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const Icon(
                  Icons.play_circle_outline,
                  color: Glass.accent,
                  size: 28,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Recommendations for what's playing now: rich detail cards
/// (poster, rating, genres, overview, play button) driven by the
/// local engine — similarity to this title blended with taste.
/// Hidden while loading or when the engine has nothing to show.
class _PlayingNowRecs extends ConsumerWidget {
  const _PlayingNowRecs({
    required this.mediaType,
    required this.tmdbId,
    this.fallback = const [],
  });
  final String mediaType;
  final int tmdbId;

  /// Instant TMDB-order rows shown while the ranked engine list loads.
  final List<MediaItem> fallback;

  void _open(BuildContext context, MediaItem m) {
    context.pushReplacement('/player?tmdbId=${m.id}&type=${m.mediaType}');
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (tmdbId <= 0) return const SizedBox.shrink();
    // Ranked list swaps in when ready; fallback keeps the row alive
    // from the first frame so it never blinks out on navigation.
    final ranked = ref.watch(
      moreLikeThisProvider((type: mediaType, id: tmdbId)),
    );
    final items = ranked.valueOrNull;
    final list = ((items != null && items.isNotEmpty) ? items : fallback)
        .where((m) => m.isReleased)
        .toList();
    if (list.isEmpty) return const SizedBox.shrink();
    const barAccent = Glass.accent;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Row(
                  children: [
                    Container(
                      width: 4,
                      height: 22,
                      decoration: BoxDecoration(
                        color: barAccent,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      'More Like This',
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        color: Glass.ink,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
                TextButton(
                  onPressed: () => context.push('/search'),
                  child: const Text(
                    'See All ›',
                    style: TextStyle(color: barAccent),
                  ),
                ),
              ],
            ),
          ),
          ListView.separated(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: list.take(10).length,
            separatorBuilder: (_, _) => const SizedBox(height: 10),
            itemBuilder: (_, i) {
              final m = list[i];
              final year = (m.releaseDate ?? '').split('-').firstOrNull ?? '';
              final genres = m.genreIds
                  .map(tmdbGenreName)
                  .where((g) => g.isNotEmpty)
                  .take(3)
                  .toList();
              final lang = m.originalLanguage.isEmpty
                  ? ''
                  : tmdbLanguageName(m.originalLanguage);
              return Material(
                type: MaterialType.transparency,
                child: InkWell(
                  borderRadius: BorderRadius.circular(16),
                  onTap: () => _open(context, m),
                  child: Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.05),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.10),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(10),
                          child: SizedBox(
                            width: 84,
                            height: 126,
                            child: m.posterPath == null || m.posterPath!.isEmpty
                                ? Container(
                                    color: Colors.white.withValues(alpha: 0.07),
                                    child: const Icon(Icons.movie, size: 32),
                                  )
                                : CachedNetworkImage(
                                    imageUrl: AppConfig.posterUrl(m.posterPath),
                                    fit: BoxFit.cover,
                                    errorWidget: (_, _, _) =>
                                        const Icon(Icons.broken_image),
                                  ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                m.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 16,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                '★ ${m.voteAverage.toStringAsFixed(1)}'
                                '${year.isEmpty ? '' : '   $year'}'
                                '   ${m.mediaType == 'tv' ? 'TV Show' : 'Movie'}'
                                '${lang.isEmpty ? '' : '   $lang'}',
                                style: const TextStyle(
                                  color: Colors.white60,
                                  fontSize: 12,
                                ),
                              ),
                              if (genres.isNotEmpty) ...[
                                const SizedBox(height: 6),
                                Wrap(
                                  spacing: 6,
                                  children: [
                                    for (final g in genres)
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                          vertical: 4,
                                        ),
                                        decoration: BoxDecoration(
                                          color: Colors.white.withValues(
                                            alpha: 0.08,
                                          ),
                                          borderRadius: BorderRadius.circular(
                                            8,
                                          ),
                                        ),
                                        child: Text(
                                          g,
                                          style: const TextStyle(
                                            color: Colors.white70,
                                            fontSize: 11,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ],
                              if (m.overview.isNotEmpty) ...[
                                const SizedBox(height: 6),
                                Text(
                                  m.overview,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Colors.white54,
                                    fontSize: 12,
                                    height: 1.4,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const SizedBox(height: 4),
                            InkWell(
                              onTap: () => _open(context, m),
                              customBorder: const CircleBorder(),
                              child: Container(
                                width: 44,
                                height: 44,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: Glass.accent,
                                    width: 2,
                                  ),
                                ),
                                child: const Icon(
                                  Icons.play_arrow,
                                  color: Glass.accent,
                                  size: 24,
                                ),
                              ),
                            ),
                            const SizedBox(height: 8),
                            const Icon(
                              Icons.chevron_right,
                              color: Colors.white24,
                              size: 20,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

/// Mock video card: 16:9 frame, quality badge, settings/CC/
/// expand row, center play, scrub + prev/play/next/±10 transport.
/// Taps on the card toggle the page chrome; playback itself is
/// driven by the transport buttons (web taps stay dead).
class _VideoCard extends StatelessWidget {
  const _VideoCard({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(19),
          child: Container(
            color: Colors.black,
            child: AspectRatio(
              aspectRatio: 16 / 9,
              // No app-side fullscreen control: every web player
              // ships its own, and that surface is now hosted by the
              // app in landscape (see player_screen_native).
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

/// Frosted card wrapper.
class _GlassCard extends StatelessWidget {
  const _GlassCard({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Container(
        padding: const EdgeInsets.all(28),
        decoration: BoxDecoration(
          color: Glass.surface.withValues(alpha: 0.92),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
        ),
        child: child,
      ),
    );
  }
}

/// Animated glass loader with shimmer dot.
class _GlassLoader extends StatefulWidget {
  const _GlassLoader({required this.label});
  final String label;

  @override
  State<_GlassLoader> createState() => _GlassLoaderState();
}

class _GlassLoaderState extends State<_GlassLoader>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c;

  @override
  void initState() {
    super.initState();
    _c = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _GlassCard(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          FadeTransition(
            opacity: _c.drive(Tween(begin: 0.3, end: 1.0)),
            child: const Icon(
              Icons.movie_filter,
              color: Colors.white70,
              size: 44,
            ),
          ),
          const SizedBox(height: 12),
          Text(widget.label, style: const TextStyle(color: Colors.white70)),
          const SizedBox(height: 12),
          const SizedBox(
            width: 160,
            child: LinearProgressIndicator(
              backgroundColor: Colors.white10,
              color: Glass.accent,
            ),
          ),
        ],
      ),
    );
  }
}
