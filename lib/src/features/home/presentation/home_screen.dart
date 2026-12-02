import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/config/app_config.dart';
import '../../../core/haptics/app_haptics.dart';
import '../../../core/location/region_service.dart';
import '../../../core/theme/glass.dart';
import '../../../core/widgets/common.dart';
import '../../../data/local/local_database.dart';
import '../../../data/remote/tmdb_models.dart';
import '../../../data/remote/tmdb_repository.dart';
import '../../../data/recommendations/recommendation_engine.dart';
import '../../../data/recommendations/recommendation_repository.dart';
import 'see_all_screen.dart';

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  String? _gpsRegion;

  @override
  void initState() {
    super.initState();
    // GPS upgrade: coarse country fix sharpens the region silently.
    // Memoized per session and shared with the recommendation engine.
    Future.microtask(() async {
      final code = await memoGpsRegion();
      if (mounted && code != _gpsRegion) {
        setState(() => _gpsRegion = code);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!AppConfig.hasTmdbKey) {
      return const _MissingKeyView();
    }
    final localeRegion = ref.watch(regionProvider).valueOrNull ?? 'US';
    // Settings override wins; otherwise GPS fix, otherwise locale.
    final override = ref.watch(contentRegionProvider);
    final region = override == 'auto' ? (_gpsRegion ?? localeRegion) : override;
    final country = regionDisplayName(region);
    final trending = ref.watch(trendingRegionalProvider(region));
    final popular = ref.watch(popularMoviesRegionalProvider(region));
    final tv = ref.watch(popularTvRegionalProvider(region));
    final top = ref.watch(topRatedRegionalProvider(region));
    final progress = ref.watch(_continueWatchingProvider);
    final lazyRegional = ref.watch(lazyRegionalProvider(region));
    final reco = ref.watch(recoSectionsProvider);
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;

    return Container(
      decoration: Glass.page,
      child: RefreshIndicator(
        color: Glass.accent,
        onRefresh: () async {
          await AppHaptics.light();
          ref.invalidate(trendingRegionalProvider(region));
          ref.invalidate(popularMoviesRegionalProvider(region));
          ref.invalidate(popularTvRegionalProvider(region));
          ref.invalidate(topRatedRegionalProvider(region));
        },
        child: CustomScrollView(
          physics: const BouncingScrollPhysics(),
          scrollCacheExtent: ScrollCacheExtent.pixels(800),
          slivers: [
            SliverAppBar(
              floating: true,
              snap: false,
              pinned: false,
              backgroundColor: Glass.bgBottom.withValues(alpha: 0.85),
              title: RichText(
                text: const TextSpan(
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 2,
                  ),
                  children: [
                    TextSpan(
                      text: 'MOVIES ',
                      style: TextStyle(color: Glass.ink),
                    ),
                    TextSpan(
                      text: 'UNLOADED',
                      style: TextStyle(color: Glass.brand),
                    ),
                  ],
                ),
              ),
              actions: [
                IconButton(
                  tooltip: 'Live TV',
                  icon: const Icon(Icons.live_tv_rounded, color: Glass.ink),
                  onPressed: () {
                    AppHaptics.selection();
                    context.go('/live-tv');
                  },
                ),
                IconButton(
                  tooltip: 'Search',
                  icon: const Icon(Icons.search, color: Glass.ink),
                  onPressed: () {
                    AppHaptics.selection();
                    context.go('/search');
                  },
                ),
                IconButton(
                  tooltip: 'Profile',
                  icon: const Icon(Icons.person_outline, color: Glass.ink),
                  onPressed: () {
                    AppHaptics.selection();
                    context.go('/profile');
                  },
                ),
              ],
            ),
            // Hero carousel: top trending, auto-rotating.
            trending.when(
              data: (items) {
                // The hero must follow the same rule as every other
                // home row: no unreleased titles.
                final released = items.where((m) => m.isReleased).toList();
                if (released.isEmpty) {
                  return const SliverToBoxAdapter(child: SizedBox.shrink());
                }
                return SliverToBoxAdapter(
                  child: FadeSlideIn(
                    child: _HeroCarousel(items: released.take(5).toList()),
                  ),
                );
              },
              loading: () => const SliverToBoxAdapter(
                child: BackdropSkeleton(height: 300, radius: 20),
              ),
              error: (_, _) => SliverToBoxAdapter(
                child: ErrorView(
                  message: 'Unable to load content. Check your connection and try again.',
                  onRetry: () =>
                      ref.invalidate(trendingRegionalProvider(region)),
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: progress.when(
                data: (rows) {
                  if (rows.isEmpty) return const SizedBox.shrink();
                  return _ContinueRow(rows: rows.take(10).toList());
                },
                loading: () => const SizedBox.shrink(),
                error: (_, _) => const SizedBox.shrink(),
              ),
            ),
            // Personalized rows (local-first engine; hidden when thin).
            ...reco.when(
              data: (s) => [
                if (s.forYou.length >= 4)
                  SliverToBoxAdapter(
                    child: _RecoRow(
                      title: 'Recommended for You',
                      caption: RecoWeights.label,
                      items: s.forYou,
                    ),
                  ),
                for (final g in s.becauseGroups)
                  if (g.items.length >= 3)
                    SliverToBoxAdapter(
                      child: _RecoRow(
                        title: 'Because you watched ${g.seedTitle}',
                        caption: SimilarityWeights.label,
                        items: g.items,
                      ),
                    ),
                for (final g in s.likedGroups)
                  if (g.items.length >= 3)
                    SliverToBoxAdapter(
                      child: _RecoRow(
                        title: 'Because you liked ${g.seedTitle}',
                        caption: SimilarityWeights.label,
                        items: g.items,
                      ),
                    ),
                if (s.newIn.length >= 4)
                  SliverToBoxAdapter(
                    child: _RecoRow(
                      title: 'New in $country',
                      items: _unscored(s.newIn),
                    ),
                  ),
                if (s.hiddenGems.length >= 4)
                  SliverToBoxAdapter(
                    child: _RecoRow(
                      title: 'Hidden Gems',
                      items: _unscored(s.hiddenGems),
                    ),
                  ),
              ],
              loading: () => const <Widget>[],
              error: (_, _) => const <Widget>[],
            ),
            SliverToBoxAdapter(
              child: _RowFromAsync(
                title: 'Trending in $country',
                value: trending,
              ),
            ),
            SliverToBoxAdapter(
              child: lazyRegional.when(
                data: (paged) {
                  final released = paged.items
                      .where((m) => m.isReleased)
                      .toList();
                  if (released.isEmpty) {
                    return const SizedBox.shrink();
                  }
                  return LazyRow(
                    title: 'Near You • $region',
                    hasMore: paged.hasMore,
                    onSeeAll: () =>
                        pushSeeAll(context, 'Near You • $region', released),
                    loadMore: () => ref
                        .read(lazyRegionalProvider(region).notifier)
                        .loadMore(),
                    children: released
                        .map(
                          (m) => PosterCard(
                            title: m.title,
                            posterPath: m.posterPath,
                            subtitle: _yearLabel(m),
                            onTap: () => context.push(
                              m.mediaType == 'tv'
                                  ? '/tv/${m.id}'
                                  : '/movie/${m.id}',
                            ),
                          ),
                        )
                        .toList(),
                  );
                },
                loading: () => const RowSkeleton(heading: false),
                error: (_, _) => const SizedBox.shrink(),
              ),
            ),
            SliverToBoxAdapter(
              child: _RowFromAsync(
                title: 'Popular Movies in $country',
                value: popular,
              ),
            ),
            SliverToBoxAdapter(
              child: _RowFromAsync(
                title: 'Popular TV Shows in $country',
                value: tv,
              ),
            ),
            SliverToBoxAdapter(
              child: _RowFromAsync(title: 'Top Rated in $country', value: top),
            ),
            // Clear the floating nav pill + system gesture area.
            SliverToBoxAdapter(child: SizedBox(height: bottomInset + 96)),
          ],
        ),
      ),
    );
  }
}

String _yearLabel(MediaItem m) {
  final y = (m.releaseDate ?? '').split('-').first;
  return y.isEmpty ? '' : y;
}

/// "~35m left" from the remaining watch window; falls back to a
/// "resume" hint when duration is unknown.
String? _remainingLabel(int positionMs, int durationMs) {
  if (durationMs <= 0) return null;
  final rem = (durationMs - positionMs).clamp(0, durationMs);
  if (rem < 60000) return null;
  final mins = (rem / 60000).round();
  if (mins >= 120) return '~${(mins / 60).round()}h left';
  return '~${mins}m left';
}

// ---------------------------------------------------------------------------
// Hero carousel
// ---------------------------------------------------------------------------

class _HeroCarousel extends StatefulWidget {
  const _HeroCarousel({required this.items});
  final List<MediaItem> items;

  @override
  State<_HeroCarousel> createState() => _HeroCarouselState();
}

class _HeroCarouselState extends State<_HeroCarousel> {
  late final PageController _ctrl;
  Timer? _timer;
  int _index = 0;

  @override
  void initState() {
    super.initState();
    _ctrl = PageController(viewportFraction: 0.94);
    _armTimer();
  }

  /// Auto-advance every 6s; user swipes reset the clock.
  void _armTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 6), (_) {
      if (!mounted || !_ctrl.hasClients) return;
      if (MediaQuery.disableAnimationsOf(context)) return;
      final next = (_index + 1) % widget.items.length;
      _ctrl.animateToPage(
        next,
        duration: const Duration(milliseconds: 500),
        curve: Curves.easeOutCubic,
      );
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final h = MediaQuery.sizeOf(context).height;
    final heroHeight = (h * 0.46).clamp(280.0, 420.0);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: heroHeight,
          child: PageView.builder(
            controller: _ctrl,
            itemCount: widget.items.length,
            onPageChanged: (i) {
              setState(() => _index = i);
              _armTimer();
            },
            itemBuilder: (_, i) => _HeroBanner(item: widget.items[i]),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: List.generate(
            widget.items.length,
            (i) => AnimatedContainer(
              duration: const Duration(milliseconds: 250),
              curve: Curves.easeOutCubic,
              margin: const EdgeInsets.only(right: 6),
              width: i == _index ? 18 : 6,
              height: 5,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(3),
                color: i == _index ? Glass.accent : Colors.white24,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _HeroBanner extends StatelessWidget {
  const _HeroBanner({required this.item});
  final MediaItem item;

  @override
  Widget build(BuildContext context) {
    final year = (item.releaseDate ?? '').split('-').first;
    final type = item.mediaType == 'tv' ? 'TV Show' : 'Movie';
    final genres = [
      for (final g in item.genreIds.take(2))
        if (tmdbGenreName(g).isNotEmpty) tmdbGenreName(g),
    ];
    final heroHeight = (MediaQuery.sizeOf(context).height * 0.46).clamp(
      280.0,
      420.0,
    );

    return GestureDetector(
      onTap: () {
        AppHaptics.tap();
        context.push(
          item.mediaType == 'tv' ? '/tv/${item.id}' : '/movie/${item.id}',
        );
      },
      child: Container(
        height: heroHeight,
        margin: const EdgeInsets.symmetric(horizontal: 5),
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          color: Glass.surface,
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.45),
              blurRadius: 18,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (item.backdropPath != null)
              CachedNetworkImage(
                imageUrl: AppConfig.backdropUrl(item.backdropPath),
                fit: BoxFit.cover,
                errorWidget: (_, _, _) => Container(
                  color: Glass.surface,
                  child: const Icon(
                    Icons.movie_creation_outlined,
                    size: 42,
                    color: Glass.inkFaint,
                  ),
                ),
                placeholder: (_, _) => const ColoredBox(color: Glass.surface),
              )
            else
              Align(
                alignment: Alignment.topRight,
                child: SizedBox(
                  width: 150,
                  child: CachedNetworkImage(
                    imageUrl: AppConfig.posterUrl(item.posterPath),
                    fit: BoxFit.cover,
                    errorWidget: (_, _, _) => const SizedBox.shrink(),
                    placeholder: (_, _) => const SizedBox.shrink(),
                  ),
                ),
              ),
            // Legibility scrims: top for status area, bottom fade into
            // the charcoal canvas, plus a left vignette for text.
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  stops: const [0.0, 0.42, 0.72, 1.0],
                  colors: [
                    Colors.black.withValues(alpha: 0.45),
                    Colors.transparent,
                    Colors.black.withValues(alpha: 0.55),
                    Glass.bgBottom,
                  ],
                ),
              ),
            ),
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.centerLeft,
                  end: Alignment.centerRight,
                  colors: [
                    Colors.black.withValues(alpha: 0.45),
                    Colors.transparent,
                  ],
                ),
              ),
            ),
            Align(
              alignment: Alignment.bottomLeft,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(18, 32, 18, 18),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(
                          Icons.star_rounded,
                          size: 14,
                          color: Glass.accentBright,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          item.voteAverage.toStringAsFixed(1),
                          style: const TextStyle(
                            color: Glass.accentBright,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        if (year.isNotEmpty) ...[
                          const SizedBox(width: 8),
                          _Dot(),
                          const SizedBox(width: 8),
                          Text(
                            year,
                            style: const TextStyle(
                              color: Glass.inkDim,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                        const SizedBox(width: 8),
                        _Dot(),
                        const SizedBox(width: 8),
                        Text(
                          type,
                          style: const TextStyle(
                            color: Glass.inkDim,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        for (final g in genres) ...[
                          const SizedBox(width: 8),
                          _Dot(),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              g,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Glass.inkFaint,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      item.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Glass.ink,
                        fontWeight: FontWeight.w800,
                        fontSize: 24,
                        height: 1.15,
                        letterSpacing: -0.3,
                      ),
                    ),
                    if (item.overview.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        item.overview,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Glass.inkDim,
                          fontSize: 12.5,
                          height: 1.35,
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: Glass.accent,
                            foregroundColor: Glass.onAccent,
                            padding: const EdgeInsets.symmetric(
                              vertical: 9,
                              horizontal: 18,
                            ),
                            minimumSize: const Size(0, 40),
                          ),
                          onPressed: () {
                            AppHaptics.medium();
                            context.push(
                              item.mediaType == 'tv'
                                  ? '/tv/${item.id}'
                                  : '/movie/${item.id}',
                            );
                          },
                          icon: Icon(
                            Icons.play_arrow_rounded,
                            size: 20,
                            color: Glass.onAccent,
                          ),
                          label: const Text(
                            'Watch Now',
                            style: TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 13.5,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Material(
                          color: Colors.white.withValues(alpha: 0.12),
                          shape: const StadiumBorder(),
                          child: InkWell(
                            customBorder: const StadiumBorder(),
                            onTap: () {
                              AppHaptics.tap();
                              context.push(
                                item.mediaType == 'tv'
                                    ? '/tv/${item.id}'
                                    : '/movie/${item.id}',
                              );
                            },
                            child: const Padding(
                              padding: EdgeInsets.symmetric(
                                vertical: 10,
                                horizontal: 14,
                              ),
                              child: Icon(
                                Icons.info_outline_rounded,
                                size: 20,
                                color: Glass.ink,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Dot extends StatelessWidget {
  const _Dot();
  @override
  Widget build(BuildContext context) => Container(
    width: 3,
    height: 3,
    decoration: const BoxDecoration(
      shape: BoxShape.circle,
      color: Glass.inkFaint,
    ),
  );
}

// ---------------------------------------------------------------------------
// Continue Watching
// ---------------------------------------------------------------------------

/// Cinematic continue-watching strip fed by the local watch history.
/// Tapping resumes straight through the existing player flow.
class _ContinueRow extends StatelessWidget {
  const _ContinueRow({required this.rows});
  final List<Map<String, Object?>> rows;

  @override
  Widget build(BuildContext context) {
    return SectionRow(
      title: 'Continue Watching',
      children: [
        for (final r in rows)
          _ContinueCard(row: r, onTap: () => _openResume(context, r)),
      ],
    );
  }

  void _openResume(BuildContext ctx, Map<String, Object?> r) {
    final id = (r['tmdb_id'] as int?) ?? 0;
    final type = (r['media_type'] ?? 'movie') as String;
    final s = r['season'] as int?;
    final e = r['episode'] as int?;
    var route = '/player?tmdbId=$id&type=$type';
    if (type == 'tv') {
      if (s != null && s > 0) route += '&season=$s';
      if (e != null && e > 0) route += '&episode=$e';
    }
    ctx.push(route);
  }
}

class _ContinueCard extends StatelessWidget {
  const _ContinueCard({required this.row, required this.onTap});
  final Map<String, Object?> row;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final title = (row['title'] ?? '') as String;
    final season = row['season'] as int?;
    final episode = row['episode'] as int?;
    final epLabel = (season != null && season > 0)
        ? 'S$season${episode != null ? ' E$episode' : ''}'
        : '';
    final poster = (row['poster_path'] as String?) ?? '';
    final hasPoster = poster.isNotEmpty;
    final pos = (row['position_ms'] as int?) ?? 0;
    final dur = (row['duration_ms'] as int?) ?? 0;
    final p = dur > 0 ? (pos / dur).clamp(0.0, 1.0) : 0.0;
    final remaining = _remainingLabel(pos, dur);

    return GestureDetector(
      onTap: onTap,
      child: SizedBox(
        width: 120,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: AspectRatio(
                    aspectRatio: 2 / 3,
                    child: hasPoster
                        ? CachedNetworkImage(
                            imageUrl: AppConfig.posterUrl(poster),
                            fit: BoxFit.cover,
                            placeholder: (_, _) =>
                                const ColoredBox(color: Glass.surface),
                            errorWidget: (_, _, _) => const ColoredBox(
                              color: Glass.surface,
                              child: Icon(Icons.movie, color: Glass.inkFaint),
                            ),
                          )
                        : const ColoredBox(
                            color: Glass.surface,
                            child: Icon(Icons.movie, color: Glass.inkFaint),
                          ),
                  ),
                ),
                // Center play affordance.
                Positioned.fill(
                  child: Align(
                    alignment: Alignment.center,
                    child: Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: Colors.black.withValues(alpha: 0.55),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.4),
                        ),
                      ),
                      child: const Icon(
                        Icons.play_arrow_rounded,
                        color: Glass.ink,
                        size: 22,
                      ),
                    ),
                  ),
                ),
                // Progress rail pinned at the bottom.
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: ClipRRect(
                    borderRadius: const BorderRadius.only(
                      bottomLeft: Radius.circular(14),
                      bottomRight: Radius.circular(14),
                    ),
                    child: LinearProgressIndicator(
                      value: p,
                      minHeight: 4,
                      backgroundColor: Colors.black.withValues(alpha: 0.55),
                      valueColor: const AlwaysStoppedAnimation<Color>(
                        Glass.accent,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Glass.ink,
                fontWeight: FontWeight.w700,
                fontSize: 12.5,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              [
                if (epLabel.isNotEmpty) epLabel,
                if (remaining != null) remaining else 'Resume',
              ].where((s) => s.isNotEmpty).join(' • '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Glass.accentBright,
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Editorial rows carry no taste score: wrap as unscored so _RecoRow
/// renders them badge-free like before.
List<RecoScoredItem> _unscored(List<MediaItem> items) => [
  for (final m in items) RecoScoredItem(item: m, score: -1, why: ''),
];

/// Recommendation row: same PosterCard/SectionRow styling as every
/// other home row, fed by the local-first engine. Each card shows its
/// 0–100 match badge + the top contributing signals in the subtitle,
/// and the header carries the weightage blend caption.
class _RecoRow extends StatelessWidget {
  const _RecoRow({required this.title, required this.items, this.caption});
  final String title;
  final List<RecoScoredItem> items;
  final String? caption;

  @override
  Widget build(BuildContext context) {
    // Never show unreleased titles (dated in the future). Empty or
    // missing dates pass as already out — same rule as every row.
    final items = this.items.where((s) => s.item.isReleased).toList();
    if (items.isEmpty) return const SizedBox.shrink();
    return SectionRow(
      title: title,
      caption: caption,
      onSeeAll: () =>
          pushSeeAll(context, title, [for (final s in items) s.item]),
      children: items.take(15).map((s) {
        final m = s.item;
        final pct = s.score.clamp(0.0, 100.0).round();
        final why = s.why.isEmpty ? '' : ' • ${s.why}';
        return PosterCard(
          title: m.title,
          posterPath: m.posterPath,
          subtitle: '★ ${m.voteAverage.toStringAsFixed(1)}$why',
          // Editorial rows (no taste score) pass score -1 → no badge.
          badge: s.score < 0 ? null : '$pct%',
          onTap: () => context.push(
            m.mediaType == 'tv' ? '/tv/${m.id}' : '/movie/${m.id}',
          ),
        );
      }).toList(),
    );
  }
}

class _RowFromAsync extends StatelessWidget {
  const _RowFromAsync({required this.title, required this.value});
  final String title;
  final AsyncValue<List<MediaItem>> value;

  @override
  Widget build(BuildContext context) {
    return value.when(
      data: (items) {
        // Home feed never shows unreleased titles.
        final released = items.where((m) => m.isReleased).toList();
        if (released.isEmpty) return const SizedBox.shrink();
        return SectionRow(
          title: title,
          onSeeAll: () => pushSeeAll(context, title, released),
          children: released
              .take(15)
              .map(
                (m) => PosterCard(
                  title: m.title,
                  posterPath: m.posterPath,
                  subtitle: [
                    _yearLabel(m),
                    if (m.voteAverage > 0)
                      '★ ${m.voteAverage.toStringAsFixed(1)}',
                  ].where((s) => s.isNotEmpty).join('  •  '),
                  onTap: () => context.push(
                    m.mediaType == 'tv' ? '/tv/${m.id}' : '/movie/${m.id}',
                  ),
                ),
              )
              .toList(),
        );
      },
      loading: () => const RowSkeleton(),
      error: (_, _) => const SizedBox.shrink(),
    );
  }
}

bool _isTmdbPlaceholder(String title, int tmdbId) {
  final t = title.trim();
  if (t.isEmpty) return true;
  if (t == '$tmdbId') return true;
  return RegExp(r'^tmdb\s*#?\s*\d+\b', caseSensitive: false).hasMatch(t);
}

final _continueWatchingProvider = FutureProvider<List<Map<String, Object?>>>((
  ref,
) async {
  // Live refresh: progress saved by the player bumps the tick.
  ref.watch(recoTickProvider);
  final db = await ref.watch(localDbProvider.future);
  final rows = await db.continueWatching();

  // Legacy rows were written before the player knew the real title, so
  // they contain `TMDB <id>` and a null poster. Resolve those from the
  // same cached TMDB detail payload the detail pages use, then persist
  // the repair so the bad rows never come back.
  Future<Map<String, Object?>> repair(Map<String, Object?> row) async {
    final id = (row['tmdb_id'] as int?) ?? 0;
    final type = (row['media_type'] ?? 'movie').toString();
    var title = (row['title'] ?? '').toString().trim();
    var poster = (row['poster_path'] as String?)?.trim() ?? '';
    final badTitle = _isTmdbPlaceholder(title, id);
    final badPoster = poster.isEmpty;
    if (id <= 0 || (!badTitle && !badPoster)) return row;

    try {
      final details =
          await (type == 'tv'
                  ? ref.read(tvDetailsProvider(id).future)
                  : ref.read(movieDetailsProvider(id).future))
              .timeout(const Duration(seconds: 6));
      final realTitle = (details['title'] ?? details['name'] ?? '')
          .toString()
          .trim();
      final realPoster = (details['poster_path'] ?? '').toString().trim();
      if (realTitle.isNotEmpty) title = realTitle;
      if (realPoster.isNotEmpty) poster = realPoster;
      if (realTitle.isNotEmpty || realPoster.isNotEmpty) {
        await db.updateProgressMetadata(
          tmdbId: id,
          mediaType: type,
          season: row['season'] as int?,
          episode: row['episode'] as int?,
          title: title,
          poster: poster,
        );
      }
    } catch (e) {
      debugPrint('[home] metadata repair failed for $type/$id: $e');
    }

    final fixed = Map<String, Object?>.from(row);
    fixed['title'] = _isTmdbPlaceholder(title, id)
        ? (type == 'tv' ? 'TV Show' : 'Movie')
        : title;
    if (poster.isNotEmpty) fixed['poster_path'] = poster;
    return fixed;
  }

  return Future.wait(rows.map(repair));
});

class _MissingKeyView extends StatelessWidget {
  const _MissingKeyView();
  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: Glass.page,
      child: ListView(
        physics: const BouncingScrollPhysics(),
        scrollCacheExtent: ScrollCacheExtent.pixels(600),
        padding: const EdgeInsets.all(24),
        children: [
          FadeSlideIn(
            child: Glass.panel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'TMDB key missing',
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Run with --dart-define=TMDB_API_KEY=YOUR_KEY to enable browsing. '
                    'Library, history and settings work offline.',
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
