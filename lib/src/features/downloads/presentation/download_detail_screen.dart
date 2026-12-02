import 'dart:async';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/config/app_config.dart';
import '../../../core/haptics/app_haptics.dart';
import '../../../core/media/media_probe.dart';
import '../../../core/theme/glass.dart';
import '../../../data/download/download_manager.dart';
import '../../../data/local/local_database.dart';

const _accent = Glass.accent;

/// Portrait shell for a finished download — the offline counterpart of
/// the streaming player page: art card, title block, watchlist / like /
/// delete tiles and a "More Like This" rail fed strictly from the
/// downloaded shelf (never the online catalogue).
///
/// Playback itself stays in [LocalFilePlayerScreen]: the immersive
/// player is unchanged, only the page that leads to it is.
class DownloadDetailScreen extends ConsumerStatefulWidget {
  const DownloadDetailScreen({super.key, required this.filePath});
  final String filePath;

  @override
  ConsumerState<DownloadDetailScreen> createState() =>
      _DownloadDetailScreenState();
}

class _DownloadDetailScreenState extends ConsumerState<DownloadDetailScreen> {
  bool? _inWatchlist;
  bool? _favorite;
  bool _deleting = false;
  ProbedMedia? _probe;
  int _probeToken = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_loadLists());
    unawaited(_loadProbe());
  }

  @override
  void didUpdateWidget(covariant DownloadDetailScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.filePath != widget.filePath) {
      _probe = null;
      unawaited(_loadProbe());
    }
  }

  Future<void> _loadProbe() async {
    final token = ++_probeToken;
    final media = await MediaProbe.probe(widget.filePath);
    if (!mounted || token != _probeToken) return;
    setState(() => _probe = media);
  }

  DlItem? _itemOf(DownloadManager manager) {
    for (final i in manager.items.values) {
      if (i.filePath == widget.filePath) return i;
    }
    return null;
  }

  Future<void> _loadLists() async {
    final item = _itemOf(ref.read(downloadManagerProvider));
    final id = item?.tmdbId ?? 0;
    final type = item?.mediaType ?? '';
    if (id <= 0 || type.isEmpty) return;
    try {
      final db = await ref.read(localDbProvider.future);
      final watch = await db.isInWatchlist(id, type);
      final fav = await db.isFavorite(id, type);
      if (!mounted) return;
      setState(() {
        _inWatchlist = watch;
        _favorite = fav;
      });
    } catch (_) {}
  }

  Future<void> _toggleWatchlist(DlItem item) async {
    final id = item.tmdbId;
    final type = item.mediaType;
    if (id == null || id <= 0 || type == null || type.isEmpty) {
      _toast('No catalogue entry for this file');
      return;
    }
    AppHaptics.selection();
    final was = _inWatchlist ?? false;
    setState(() => _inWatchlist = !was);
    try {
      final db = await ref.read(localDbProvider.future);
      await db.toggleWatchlist(id, type, item.title, item.posterPath);
      _toast(was ? 'Removed from watchlist' : 'Added to watchlist');
    } catch (_) {
      if (mounted) setState(() => _inWatchlist = was);
    }
  }

  Future<void> _toggleFavorite(DlItem item) async {
    final id = item.tmdbId;
    final type = item.mediaType;
    if (id == null || id <= 0 || type == null || type.isEmpty) {
      _toast('No catalogue entry for this file');
      return;
    }
    AppHaptics.selection();
    final was = _favorite ?? false;
    setState(() => _favorite = !was);
    try {
      final db = await ref.read(localDbProvider.future);
      await db.toggleFavorite(id, type, item.title, item.posterPath);
      _toast(was ? 'Removed from favorites' : 'Added to favorites');
    } catch (_) {
      if (mounted) setState(() => _favorite = was);
    }
  }

  Future<void> _delete(DlItem item) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Glass.surface,
        title: const Text('Delete download?'),
        content: Text(
          '"${item.title}" will be removed from this device.',
          style: const TextStyle(color: Glass.inkDim, fontSize: 13.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Keep'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFE5484D),
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _deleting = true);
    await ref.read(downloadManagerProvider).remove(item.id, true);
    if (!mounted) return;
    _back();
  }

  void _back() {
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/downloads');
    }
  }

  void _openPlayer(DlItem item) {
    AppHaptics.selection();
    context.push(
      '/local-player?filePath=${Uri.encodeComponent(item.filePath)}',
    );
  }

  void _openDetail(DlItem item) {
    if (item.filePath == widget.filePath) return;
    AppHaptics.selection();
    context.pushReplacement(
      '/download-details?filePath=${Uri.encodeComponent(item.filePath)}',
    );
  }

  void _toast(String message) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.clearSnackBars();
    messenger?.showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
        backgroundColor: Glass.surfaceSoft,
        duration: const Duration(seconds: 2),
        margin: const EdgeInsets.fromLTRB(24, 0, 24, 24),
      ),
    );
  }

  // ---------------------------------------------------------------
  // Labels
  // ---------------------------------------------------------------

  String _typeLabel(DlItem item) {
    if (item.mediaType == 'tv') {
      if (item.season != null && item.episode != null) {
        return 'S${item.season} E${item.episode}';
      }
      if (item.season != null) return 'Season ${item.season}';
      return 'Series';
    }
    return 'Movie';
  }

  String? _quality(DlItem item) {
    if (item.filePath != widget.filePath) return null;
    final q = _probe?.quality;
    return q == null || q.isEmpty ? null : q;
  }

  int _sizeBytes(DlItem item) {
    final total = item.totalBytes ?? 0;
    if (total > 0) return total;
    try {
      final f = File(item.filePath);
      return f.existsSync() ? f.lengthSync() : 0;
    } catch (_) {
      return 0;
    }
  }

  String _metaLine(DlItem item) {
    final parts = <String>[];
    parts.add(_typeLabel(item));
    final q = _quality(item);
    if (q != null) parts.add(q);
    if (item.filePath == widget.filePath) {
      final codec = _probe?.videoCodec;
      if (codec != null && codec.isNotEmpty) parts.add(codec);
    }
    final bytes = _sizeBytes(item);
    if (bytes > 0) parts.add(_fmtBytes(bytes));
    return parts.join('  ·  ');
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

  bool get _canUseCatalogue {
    final item = _itemOf(ref.read(downloadManagerProvider));
    final id = item?.tmdbId ?? 0;
    return id > 0 && (item?.mediaType ?? '').isNotEmpty;
  }

  // ---------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final manager = ref.watch(downloadManagerProvider);
    final item = _itemOf(manager);
    if (item == null) return _missing();

    // Shelf: finished files only, newest first, current one excluded.
    final shelf =
        manager.items.values
            .where(
              (i) =>
                  i.status == DlStatus.done &&
                  i.filePath.isNotEmpty &&
                  i.id != item.id,
            )
            .toList()
          ..sort(
            (a, b) => (b.completedAt ?? DateTime(2000)).compareTo(
              a.completedAt ?? DateTime(2000),
            ),
          );

    return Scaffold(
      backgroundColor: Glass.bgMid,
      extendBodyBehindAppBar: true,
      appBar: _appBar(item),
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Glass.bgMid, Glass.bgTop, Glass.bgBottom],
          ),
        ),
        child: SafeArea(
          top: false,
          child: ListView(
            padding: const EdgeInsets.only(bottom: 12),
            children: [
              SizedBox(
                height: kToolbarHeight + MediaQuery.paddingOf(context).top + 8,
              ),
              _hero(item),
              _actionRow(item),
              if (_probe != null) _technicalSection(_probe!),
              _shelfSection(shelf),
            ],
          ),
        ),
      ),
    );
  }

  PreferredSizeWidget _appBar(DlItem item) {
    final inList = _inWatchlist ?? false;
    final fav = _favorite ?? false;
    final canLink = _canUseCatalogue;
    return AppBar(
      backgroundColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      leading: IconButton(
        tooltip: 'Back',
        icon: const Icon(Icons.arrow_back_rounded),
        onPressed: _back,
      ),
      titleSpacing: 0,
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            item.title.trim().isEmpty ? item.filename : item.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 16,
              color: Glass.ink,
            ),
          ),
          Text(
            _metaLine(item),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Glass.inkFaint, fontSize: 12),
          ),
        ],
      ),
      actions: [
        IconButton(
          tooltip: inList ? 'Remove from watchlist' : 'Add to watchlist',
          icon: Icon(
            inList ? Icons.bookmark_added_rounded : Icons.bookmark_add_outlined,
            color: inList ? _accent : Glass.ink,
          ),
          onPressed: canLink ? () => _toggleWatchlist(item) : null,
        ),
        IconButton(
          tooltip: fav ? 'Remove from favorites' : 'Add to favorites',
          icon: Icon(
            fav ? Icons.favorite : Icons.favorite_border,
            color: fav ? const Color(0xFFE5484D) : Glass.ink,
          ),
          onPressed: canLink ? () => _toggleFavorite(item) : null,
        ),
        IconButton(
          tooltip: 'Delete download',
          icon: const Icon(Icons.delete_outline_rounded),
          onPressed: () => _delete(item),
        ),
      ],
    );
  }

  /// Art card: poster fill, "Downloaded" badge, play + expand.
  Widget _hero(DlItem item) {
    // The poster path doubles as a backdrop path — the w780 variant
    // reads far better across a 16:9 card than the w500 poster.
    final poster = AppConfig.backdropUrl(item.posterPath);
    final q = _quality(item);
    final bytes = _sizeBytes(item);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
      child: AspectRatio(
        aspectRatio: 16 / 9,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(19),
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (poster.isNotEmpty)
                  CachedNetworkImage(
                    imageUrl: poster,
                    fit: BoxFit.cover,
                    alignment: Alignment.topCenter,
                    placeholder: (_, _) => _artFallback(),
                    errorWidget: (_, _, _) => _artFallback(),
                  )
                else
                  _artFallback(),
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color(0x33000000), Color(0xB8000000)],
                    ),
                  ),
                ),
                Center(
                  child: Material(
                    color: _accent,
                    shape: const CircleBorder(),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () => _openPlayer(item),
                      child: const SizedBox(
                        width: 66,
                        height: 66,
                        child: Icon(
                          Icons.play_arrow_rounded,
                          color: Color(0xFF06211C),
                          size: 40,
                        ),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  top: 8,
                  right: 8,
                  child: _CardIcon(
                    icon: Icons.open_in_full_rounded,
                    tooltip: 'Play fullscreen',
                    onTap: () => _openPlayer(item),
                  ),
                ),
                Positioned(
                  left: 12,
                  right: 12,
                  bottom: 10,
                  child: Row(
                    children: [
                      _pill('DOWNLOADED', _accent),
                      if (q != null) ...[
                        const SizedBox(width: 6),
                        _pill(q.toUpperCase(), Colors.white),
                      ],
                      if (bytes > 0) ...[
                        const SizedBox(width: 6),
                        _pill(_fmtBytes(bytes).toUpperCase(), Colors.white),
                      ],
                      const Spacer(),
                      const Icon(
                        Icons.hd_rounded,
                        color: Colors.white54,
                        size: 20,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _artFallback() {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF1B2028), Color(0xFF0C0E12)],
        ),
      ),
      child: const Center(
        child: Icon(
          Icons.movie_creation_outlined,
          color: Colors.white24,
          size: 56,
        ),
      ),
    );
  }

  Widget _pill(String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 9.5,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.6,
        ),
      ),
    );
  }

  Widget _actionRow(DlItem item) {
    final inList = _inWatchlist ?? false;
    final fav = _favorite ?? false;
    final canLink = _canUseCatalogue;
    Widget tile({
      required IconData icon,
      required String label,
      required bool active,
      required VoidCallback? onTap,
      Color activeColor = _accent,
    }) {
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
                    ? activeColor.withValues(alpha: 0.12)
                    : Glass.surface,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: active
                      ? activeColor.withValues(alpha: 0.45)
                      : Glass.hairline,
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    icon,
                    color: onTap == null
                        ? Glass.inkFaint
                        : active
                        ? Glass.accentBright
                        : Glass.inkDim,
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
            onTap: canLink ? () => _toggleWatchlist(item) : null,
          ),
          const SizedBox(width: 8),
          tile(
            icon: fav ? Icons.favorite : Icons.favorite_border,
            label: 'Like',
            active: fav,
            onTap: canLink ? () => _toggleFavorite(item) : null,
            activeColor: const Color(0xFFE5484D),
          ),
          const SizedBox(width: 8),
          tile(
            icon: Icons.delete_outline_rounded,
            label: 'Delete',
            active: false,
            onTap: () => _delete(item),
          ),
        ],
      ),
    );
  }

  /// File facts read by FFprobe, not parsed from the release name.
  Widget _technicalSection(ProbedMedia media) {
    final chips = <Widget>[
      if (media.resolution.isNotEmpty) _tag(media.resolution, Colors.white),
      if (media.videoCodecFull.isNotEmpty)
        _tag(media.videoCodecFull, Colors.white),
      if (media.fps.isNotEmpty) _tag('${media.fps} fps', Colors.white70),
      if (media.hdr.isNotEmpty) _tag(media.hdr, Colors.white70),
      if (media.audioCodec.isNotEmpty)
        _tag(
          [
            media.audioCodec,
            if (media.channels.isNotEmpty) media.channels,
          ].join(' '),
          Colors.white,
        ),
      if (media.audioLanguages.isNotEmpty)
        _tag(media.audioLanguages, Colors.white70),
      if (media.subtitles != 'None')
        _tag('Subs: ${media.subtitles}', Colors.white70),
      if (media.container.isNotEmpty) _tag(media.container, Colors.white70),
      if (media.duration.isNotEmpty) _tag(media.duration, Colors.white70),
      if (media.bitrate.isNotEmpty) _tag(media.bitrate, Colors.white70),
    ];
    if (chips.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      child: Glass.panel(
        radius: 16,
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.analytics_outlined, color: _accent, size: 17),
                const SizedBox(width: 7),
                const Text(
                  'File details',
                  style: TextStyle(
                    color: Glass.ink,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const Spacer(),
                const Text(
                  'FFprobe',
                  style: TextStyle(color: Glass.inkFaint, fontSize: 10.5),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(spacing: 6, runSpacing: 6, children: chips),
          ],
        ),
      ),
    );
  }

  Widget _shelfSection(List<DlItem> items) {
    if (items.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 18, 12, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 4,
                height: 22,
                decoration: BoxDecoration(
                  color: _accent,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'More Like This',
                  style: Theme.of(context).textTheme.titleLarge
                      ?.copyWith(color: Glass.ink, fontWeight: FontWeight.w700),
                ),
              ),
              TextButton(
                onPressed: () => context.go('/downloads'),
                child: const Text(
                  'See All ›',
                  style: TextStyle(color: _accent),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          for (final i in items.take(12)) _shelfCard(i),
        ],
      ),
    );
  }

  Widget _shelfCard(DlItem item) {
    final poster = AppConfig.posterUrl(item.posterPath);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () => _openDetail(item),
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.05),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: SizedBox(
                    width: 84,
                    height: 126,
                    child: poster.isEmpty
                        ? _artFallback()
                        : CachedNetworkImage(
                            imageUrl: poster,
                            fit: BoxFit.cover,
                            placeholder: (_, _) => _artFallback(),
                            errorWidget: (_, _, _) => _artFallback(),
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
                        item.title.trim().isEmpty ? item.filename : item.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Glass.ink,
                          fontWeight: FontWeight.w700,
                          fontSize: 15,
                          height: 1.25,
                        ),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        _metaLine(item),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white60,
                          fontSize: 12,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          _tag('Downloaded', _accent),
                          if (item.mediaType == 'tv')
                            _tag(_typeLabel(item), Colors.white70),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const SizedBox(height: 4),
                    Material(
                      color: _accent.withValues(alpha: 0.14),
                      shape: const CircleBorder(),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: () => _openPlayer(item),
                        child: const SizedBox(
                          width: 44,
                          height: 44,
                          child: Icon(
                            Icons.play_arrow_rounded,
                            color: _accent,
                            size: 28,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    const Icon(
                      Icons.chevron_right_rounded,
                      color: Colors.white38,
                      size: 20,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _tag(String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _missing() {
    return Scaffold(
      backgroundColor: Glass.bgMid,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: _back,
        ),
        title: const Text('Downloads', style: TextStyle(fontSize: 16)),
      ),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.folder_off_outlined,
                color: Colors.white38,
                size: 48,
              ),
              const SizedBox(height: 12),
              Text(
                _deleting
                    ? 'Removing…'
                    : 'This download is no longer on this device.',
                textAlign: TextAlign.center,
                style: const TextStyle(color: Glass.inkDim),
              ),
              const SizedBox(height: 16),
              OutlinedButton(
                onPressed: () => context.go('/downloads'),
                child: const Text('Back to Downloads'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CardIcon extends StatelessWidget {
  const _CardIcon({required this.icon, required this.onTap, this.tooltip});
  final IconData icon;
  final VoidCallback onTap;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final button = GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(7),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.6),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Icon(icon, color: Colors.white, size: 17),
      ),
    );
    if (tooltip == null) return button;
    return Tooltip(message: tooltip!, child: button);
  }
}
