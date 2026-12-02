import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/config/app_config.dart';
import '../../../core/haptics/app_haptics.dart';
import '../../../core/theme/glass.dart';
import '../../../core/widgets/common.dart';
import '../../../core/widgets/library_buttons.dart';
import '../../../data/local/local_database.dart';
import '../../../data/recommendations/recommendation_repository.dart';

final _watchlistProvider =
    FutureProvider<List<Map<String, Object?>>>((ref) async {
  ref.watch(recoTickProvider);
  final db = await ref.watch(localDbProvider.future);
  return db.watchlist();
});

class WatchlistScreen extends ConsumerStatefulWidget {
  const WatchlistScreen({super.key});
  @override
  ConsumerState<WatchlistScreen> createState() => _WatchlistState();
}

class _WatchlistState extends ConsumerState<WatchlistScreen> {
  bool _editing = false;

  @override
  Widget build(BuildContext context) {
    // Re-query whenever any WatchlistButton mutates.
    ref.listen(watchlistVersionProvider, (_, _) {
      ref.invalidate(_watchlistProvider);
    });
    final v = ref.watch(_watchlistProvider);
    return Scaffold(
      backgroundColor: Glass.bgBottom,
      appBar: AppBar(
        title: const Text('Watchlist',
            style: TextStyle(fontWeight: FontWeight.w800, letterSpacing: -0.2)),
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        actions: [
          TextButton(
            onPressed: () => setState(() => _editing = !_editing),
            child: Text(_editing ? 'Done' : 'Edit',
                style: TextStyle(
                    color: _editing ? Glass.accent : Glass.inkDim,
                    fontWeight: FontWeight.w700)),
          ),
        ],
      ),
      body: Container(
        decoration: Glass.page,
        child: SafeArea(
          child: v.when(
        data: (rows) => rows.isEmpty
            ? LibraryEmptyView(
                icon: Icons.bookmark_border_rounded,
                text: 'Your watchlist is empty.\nSave titles to enjoy them later.')
            : ListView.separated(
                physics: const BouncingScrollPhysics(),
                scrollCacheExtent: ScrollCacheExtent.pixels(600),
                padding:
                    const EdgeInsets.fromLTRB(12, 8, 12, 24),
                itemCount: rows.length,
                separatorBuilder: (_, _) => const SizedBox(height: 10),
                itemBuilder: (_, i) {
                  final r = rows[i];
                  return FadeSlideIn(
                    delayMs: (i * 40).clamp(0, 300),
                    child: LibraryMediaCard(
                      title: (r['title'] ?? '') as String,
                      posterPath: r['poster_path'] as String?,
                      subtitle: (r['media_type'] ?? 'movie') as String,
                      editing: _editing,
                      onRemove: () async {
                        await AppHaptics.heavy();
                        final db =
                            await ref.read(localDbProvider.future);
                        await db.toggleWatchlist(
                          (r['tmdb_id'] as int?) ?? 0,
                          (r['media_type'] ?? 'movie') as String,
                          (r['title'] ?? '') as String,
                          r['poster_path'] as String?,
                        );
                        ref.invalidate(_watchlistProvider);
                        bumpRecoTick(ref);
                      },
                      onTap: () {
                        final id = r['tmdb_id'] as int;
                        final t = r['media_type'] as String;
                        context.push(t == 'tv' ? '/tv/$id' : '/movie/$id');
                      },
                      trailingBuilder: (_) => const Icon(
                        Icons.arrow_forward_ios_rounded,
                        size: 14,
                        color: Glass.inkFaint,
                      ),
                    ),
                  );
                },
              ),
        loading: () => ListView.separated(
          physics: const NeverScrollableScrollPhysics(),
          padding: const EdgeInsets.all(12),
          itemCount: 5,
          separatorBuilder: (_, _) => const SizedBox(height: 10),
          itemBuilder: (_, _) => const SkeletonBox(height: 96, radius: 16),
        ),
        error: (e, _) => ErrorView(
            message: 'Something went wrong loading your library.', onRetry: () => ref.invalidate(_watchlistProvider)),
          ),
        ),
      ),
    );
  }
}

/// Soft empty state used by the library screens.
class LibraryEmptyView extends StatelessWidget {
  const LibraryEmptyView({super.key, required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 68,
            height: 68,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: Glass.surface,
              border: Border.all(color: Glass.hairline),
            ),
            child: Icon(icon, size: 30, color: Glass.inkFaint),
          ),
          const SizedBox(height: 14),
          Text(
            text,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Glass.inkFaint, fontSize: 13, height: 1.5),
          ),
        ],
      ),
    );
  }
}

/// Horizontal media card (watchlist/history rows): poster thumb,
/// title, subtitle, optional progress + trailing controls.
class LibraryMediaCard extends StatelessWidget {
  const LibraryMediaCard({
    super.key,
    required this.title,
    required this.posterPath,
    required this.subtitle,
    required this.onTap,
    this.progress,
    this.progressLabel,
    this.editing = false,
    this.onRemove,
    this.trailingBuilder,
  });
  final String title;
  final String? posterPath;
  final String subtitle;
  final VoidCallback onTap;
  final double? progress;
  final String? progressLabel;
  final bool editing;
  final VoidCallback? onRemove;
  final WidgetBuilder? trailingBuilder;

  @override
  Widget build(BuildContext context) {
    final r = progress ?? 0.0;
    return Material(
      color: Glass.surface,
      borderRadius: BorderRadius.circular(18),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: Glass.hairline),
      ),
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: SizedBox(
                  width: 62,
                  height: 86,
                  child: posterPath == null || posterPath!.isEmpty
                      ? Container(
                          color: Glass.surfaceSoft,
                          child: const Icon(Icons.movie,
                              color: Glass.inkFaint),
                        )
                      : CachedNetworkImage(
                          imageUrl: AppConfig.posterUrl(posterPath),
                          fit: BoxFit.cover,
                          errorWidget: (_, _, _) => const ColoredBox(
                            color: Glass.surfaceSoft,
                            child: Icon(Icons.movie, color: Glass.inkFaint),
                          ),
                        ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            color: Glass.ink,
                            fontSize: 14.5,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.1)),
                    const SizedBox(height: 4),
                    Text(subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            color: Glass.inkFaint, fontSize: 12)),
                    if (progress != null) ...[
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(2),
                              child: LinearProgressIndicator(
                                value: (r).clamp(0.0, 1.0),
                                minHeight: 4,
                                backgroundColor: Colors.white12,
                                color: Glass.accent,
                              ),
                            ),
                          ),
                          if (progressLabel != null) ...[
                            const SizedBox(width: 8),
                            Text(progressLabel!,
                                style: const TextStyle(
                                    color: Glass.accentBright,
                                    fontWeight: FontWeight.w700,
                                    fontSize: 10.5)),
                          ],
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              if (editing && onRemove != null)
                IconButton(
                  tooltip: 'Remove',
                  icon: const Icon(Icons.delete_outline_rounded,
                      color: Colors.redAccent),
                  onPressed: onRemove,
                )
              else if (trailingBuilder != null)
                trailingBuilder!(context),
            ],
          ),
        ),
      ),
    );
  }
}

final _historyProvider =
    FutureProvider<List<Map<String, Object?>>>((ref) async {
  // Live refresh: any watch/favorite/watchlist change rebuilds this.
  ref.watch(recoTickProvider);
  final db = await ref.watch(localDbProvider.future);
  return db.history();
});

final _historyProgressProvider =
    FutureProvider<Map<String, double>>((ref) async {
  ref.watch(recoTickProvider);
  final db = await ref.watch(localDbProvider.future);
  final rows = await db.continueWatching();
  final out = <String, double>{};
  for (final r in rows) {
    final pos = (r['position_ms'] as int?) ?? 0;
    final dur = (r['duration_ms'] as int?) ?? 0;
    if (dur <= 0) continue;
    final id = r['tmdb_id'];
    final type = r['media_type'];
    final s = r['season'];
    final e = r['episode'];
    out['$id|$type|$s|$e'] =
        (pos / dur).clamp(0.0, 1.0).toDouble();
  }
  return out;
});

class HistoryScreen extends ConsumerWidget {
  const HistoryScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final v = ref.watch(_historyProvider);
    final prog = ref.watch(_historyProgressProvider);
    return Scaffold(
      backgroundColor: Glass.bgBottom,
      appBar: AppBar(
        title: const Text('History',
            style: TextStyle(fontWeight: FontWeight.w800, letterSpacing: -0.2)),
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        actions: [
          TextButton(
            onPressed: () async {
              await AppHaptics.heavy();
              final db = await ref.read(localDbProvider.future);
              await db.clearHistory();
              ref.invalidate(_historyProvider);
            },
            child: const Text('Clear all',
                style: TextStyle(
                    color: Glass.accent, fontWeight: FontWeight.w700)),
          ),
        ],
      ),
      body: Container(
        decoration: Glass.page,
        child: SafeArea(
          child: v.when(
        data: (rows) => rows.isEmpty
            ? const LibraryEmptyView(
                icon: Icons.history_rounded,
                text: 'No watch history yet.\nTitles you play land here.')
            : ListView.separated(
                physics: const BouncingScrollPhysics(),
                scrollCacheExtent: ScrollCacheExtent.pixels(600),
                padding:
                    const EdgeInsets.fromLTRB(12, 8, 12, 24),
                itemCount: rows.length,
                separatorBuilder: (_, _) => const SizedBox(height: 10),
                itemBuilder: (_, i) {
                  final r = rows[i];
                  final s = r['season'] as int?;
                  final e = r['episode'] as int?;
                  final sub = (s != null && e != null && s > 0)
                      ? 'S$s E$e'
                      : (r['media_type'] as String);
                  return Dismissible(
                    key: ValueKey(r['id']),
                    direction: DismissDirection.endToStart,
                    background: Container(
                      decoration: BoxDecoration(
                        color: Colors.red.withValues(alpha: 0.6),
                        borderRadius: BorderRadius.circular(18),
                      ),
                      alignment: Alignment.centerRight,
                      padding: const EdgeInsets.only(right: 20),
                      child: const Icon(Icons.delete,
                          color: Colors.white),
                    ),
                    onDismissed: (_) async {
                      await AppHaptics.heavy();
                      final db = await ref.read(localDbProvider.future);
                      await db.removeHistory((r['id'] as int?) ?? -1);
                      ref.invalidate(_historyProvider);
                    },
                    child: FadeSlideIn(
                      delayMs: (i * 40).clamp(0, 300),
                      child: Builder(builder: (ctx) {
                        final key =
                            '${r['tmdb_id']}|${r['media_type']}|${r['season']}|${r['episode']}';
                        final p = prog.valueOrNull?[key];
                        return LibraryMediaCard(
                          title: (r['title'] ?? '') as String,
                          posterPath:
                              r['poster_path'] as String?,
                          subtitle: sub,
                          progress: p,
                          progressLabel: p == null
                              ? null
                              : '${(p * 100).toInt()}%',
                          onTap: () {
                            final id = r['tmdb_id'] as int;
                            final t =
                                r['media_type'] as String;
                            // Resume straight into playback on the same
                            // server this title last played on (falls
                            // back to the sticky last-used server).
                            final s = r['season'] as int?;
                            final e = r['episode'] as int?;
                            final sv = r['server'] as String?;
                            var route =
                                '/player?tmdbId=$id&type=$t';
                            if (s != null && s > 0) {
                              route += '&season=$s';
                            }
                            if (e != null && e > 0) {
                              route += '&episode=$e';
                            }
                            if (sv != null && sv.isNotEmpty) {
                              route += '&server=$sv';
                            }
                            context.push(route);
                          },
                          trailingBuilder: (_) => const Icon(
                            Icons.play_arrow_rounded,
                            size: 20,
                            color: Glass.accent,
                          ),
                        );
                      }),
                    ),
                  );
                },
              ),
        loading: () => ListView.separated(
          physics: const NeverScrollableScrollPhysics(),
          padding: const EdgeInsets.all(12),
          itemCount: 5,
          separatorBuilder: (_, _) => const SizedBox(height: 10),
          itemBuilder: (_, _) => const SkeletonBox(height: 96, radius: 16),
        ),
        error: (e, _) => ErrorView(
            message: 'Something went wrong loading your library.', onRetry: () => ref.invalidate(_historyProvider)),
          ),
        ),
      ),
    );
  }
}

final _favoritesProvider =
    FutureProvider<List<Map<String, Object?>>>((ref) async {
  ref.watch(recoTickProvider);
  final db = await ref.watch(localDbProvider.future);
  return db.favorites();
});

class FavoritesScreen extends ConsumerWidget {
  const FavoritesScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final v = ref.watch(_favoritesProvider);
    return Scaffold(
      backgroundColor: Glass.bgBottom,
      appBar: AppBar(
        title: const Text('Favorites',
            style: TextStyle(fontWeight: FontWeight.w800, letterSpacing: -0.2)),
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
      ),
      body: Container(
        decoration: Glass.page,
        child: SafeArea(
          child: v.when(
        data: (rows) => rows.isEmpty
            ? const LibraryEmptyView(
                icon: Icons.favorite_border_rounded,
                text: 'No favorites yet.\nTap the heart on any title to love it.')
            : GridView.builder(
                physics: const BouncingScrollPhysics(),
                scrollCacheExtent: ScrollCacheExtent.pixels(600),
                padding: const EdgeInsets.all(14),
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    childAspectRatio: 0.50,
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 12),
                itemCount: rows.length,
                itemBuilder: (_, i) {
                  final r = rows[i];
                  return FadeSlideIn(
                    delayMs: (i * 40).clamp(0, 300),
                    child: PosterCard(
                      title: (r['title'] ?? '') as String,
                      posterPath: r['poster_path'] as String?,
                      onTap: () {
                        final id = r['tmdb_id'] as int;
                        final t = r['media_type'] as String;
                        context.push(t == 'tv' ? '/tv/$id' : '/movie/$id');
                      },
                    ),
                  );
                },
              ),
        loading: () => GridView.builder(
          physics: const NeverScrollableScrollPhysics(),
          padding: const EdgeInsets.all(14),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 3,
              childAspectRatio: 0.50,
              crossAxisSpacing: 12,
              mainAxisSpacing: 12),
          itemCount: 9,
          itemBuilder: (_, _) => const PosterSkeleton(),
        ),
        error: (e, _) => ErrorView(
            message: 'Something went wrong loading your library.', onRetry: () => ref.invalidate(_favoritesProvider)),
          ),
        ),
      ),
    );
  }
}
