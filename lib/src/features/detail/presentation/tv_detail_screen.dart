import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/config/app_config.dart';
import '../../../core/haptics/app_haptics.dart';
import '../../../core/network/dio_client.dart';
import '../../../core/theme/glass.dart';
import '../../../core/widgets/common.dart';
import '../../../data/download/download_manager.dart';
import '../../../data/download/viduki_links.dart';
import '../../../data/local/local_database.dart';
import '../../../data/remote/tmdb_models.dart';
import '../../../data/remote/tmdb_repository.dart';
import '../../../data/recommendations/recommendation_repository.dart';
import 'widgets/detail_shared.dart';
import 'widgets/captcha_download_sheet.dart';
import 'widgets/links_sheet.dart';
import '../../../core/widgets/library_buttons.dart';

class TvDetailScreen extends ConsumerStatefulWidget {
  const TvDetailScreen({super.key, required this.id});
  final int id;

  @override
  ConsumerState<TvDetailScreen> createState() => _TvDetailState();
}

class _TvDetailState extends ConsumerState<TvDetailScreen> {
  int _tab = 0;
  bool _expandedOverview = false;
  int _seasonIndex = 0;

  @override
  Widget build(BuildContext context) {
    final details = ref.watch(tvDetailsProvider(widget.id));
    return details.when(
      data: (j) => _buildBody(j),
      loading: () => Scaffold(appBar: AppBar(), body: const LoadingView()),
      error: (e, _) => Scaffold(
        appBar: AppBar(),
        body: ErrorView(
          message:
              'Unable to load content. Check your connection and try again.',
          onRetry: () => ref.invalidate(tvDetailsProvider(widget.id)),
        ),
      ),
    );
  }

  Widget _buildBody(Map<String, dynamic> j) {
    final id = widget.id;
    final title = (j['name'] ?? '') as String;
    final poster = j['poster_path'] as String?;
    final backdrop = j['backdrop_path'] as String?;
    final overview = (j['overview'] ?? '') as String;
    final rating = ((j['vote_average'] ?? 0) as num).toDouble();
    final year = ((j['first_air_date'] ?? '') as String).split('-').first;
    final seasons = (j['seasons'] as List?) ?? [];
    final realSeasons = seasons
        .where((s) => ((s as Map)['season_number'] as num).toInt() > 0)
        .toList();
    final seasonCount = realSeasons.length;
    final epCount = realSeasons.isNotEmpty
        ? (realSeasons.first['episode_count'] ?? 0)
        : 0;
    final genres = ((j['genres'] as List?) ?? [])
        .map((e) => (e as Map)['name'] as String)
        .take(4)
        .toList();
    final cast = ((j['credits']?['cast'] as List?) ?? []).take(12).toList();
    final recommendations = ((j['recommendations']?['results'] as List?) ?? [])
        .take(20)
        .map(
          (e) => MediaItem.fromJson({
            ...(e as Map<String, dynamic>),
            'media_type': 'tv',
          }),
        )
        .where((m) => m.isReleased)
        .take(10)
        .toList();
    final similar = ((j['similar']?['results'] as List?) ?? [])
        .take(20)
        .map(
          (e) => MediaItem.fromJson({
            ...(e as Map<String, dynamic>),
            'media_type': 'tv',
          }),
        )
        .where((m) => m.isReleased)
        .take(10)
        .toList();
    final recs = recommendations.isNotEmpty ? recommendations : similar;
    // Engine re-rank: TMDB pool ordered by content similarity to this
    // show blended with the local taste profile.
    final ranked = ref
        .watch(moreLikeThisProvider((type: 'tv', id: id)))
        .valueOrNull;
    final moreLike = (ranked != null && ranked.isNotEmpty) ? ranked : recs;
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;

    // Keep the season selection inside bounds when the payload swaps.
    if (_seasonIndex >= seasonCount) _seasonIndex = 0;

    return Scaffold(
      backgroundColor: Glass.bgBottom,
      body: Container(
        decoration: Glass.page,
        child: CustomScrollView(
          physics: const BouncingScrollPhysics(),
          scrollCacheExtent: ScrollCacheExtent.pixels(600),
          slivers: [
            // Backdrop hero with overlay buttons.
            SliverAppBar(
              expandedHeight: 320,
              pinned: true,
              backgroundColor: Colors.transparent,
              surfaceTintColor: Colors.transparent,
              leading: Padding(
                padding: const EdgeInsets.all(8),
                child: DetailCircleBtn(
                  icon: Icons.arrow_back,
                  onTap: () => context.pop(),
                ),
              ),
              flexibleSpace: FlexibleSpaceBar(
                background: DetailBackdrop(backdrop: backdrop),
              ),
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Poster + title block.
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        DetailPosterBox(posterPath: poster),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                title,
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Glass.ink,
                                  fontSize: 23,
                                  height: 1.15,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: -0.3,
                                ),
                              ),
                              const SizedBox(height: 10),
                              Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                children: [
                                  RatingChip(rating: rating),
                                  if (year.isNotEmpty) MetaChip(text: year),
                                  if (seasonCount > 0)
                                    MetaChip(
                                      text:
                                          '$seasonCount Season${seasonCount == 1 ? '' : 's'}',
                                    ),
                                  if (epCount > 0)
                                    MetaChip(text: '$epCount Episodes'),
                                ],
                              ),
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                children: genres
                                    .map((g) => GenrePill(label: g))
                                    .toList(),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    // Expandable overview.
                    GestureDetector(
                      onTap: () {
                        AppHaptics.selection();
                        setState(() => _expandedOverview = !_expandedOverview);
                      },
                      child: RichText(
                        maxLines: _expandedOverview ? null : 3,
                        overflow: _expandedOverview
                            ? TextOverflow.visible
                            : TextOverflow.ellipsis,
                        text: TextSpan(
                          style: const TextStyle(
                            color: Glass.inkDim,
                            fontSize: 13.5,
                            height: 1.55,
                          ),
                          children: [
                            TextSpan(text: overview),
                            if (overview.length > 120)
                              TextSpan(
                                text: _expandedOverview
                                    ? '\nShow less'
                                    : '… Read more',
                                style: const TextStyle(
                                  color: Glass.accent,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 18),
                    // Watch + watchlist + fav row.
                    Row(
                      children: [
                        Expanded(
                          child: WatchButton(
                            label: seasonCount > 0 ? 'Watch' : 'Watch S1 E1',
                            onTap: () => context.push(
                              '/player?tmdbId=$id&type=tv',
                              extra: {'title': title, 'poster': ?poster},
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: WatchlistGhostButton(
                            onTap: () async {
                              final messenger = ScaffoldMessenger.of(context);
                              await AppHaptics.medium();
                              final db = await ref.read(localDbProvider.future);
                              await db.toggleWatchlist(id, 'tv', title, poster);
                              bumpRecoTick(ref);
                              await AppHaptics.success();
                              messenger.showSnackBar(
                                const SnackBar(
                                  content: Text('Watchlist updated.'),
                                ),
                              );
                            },
                          ),
                        ),
                        const SizedBox(width: 8),
                        FavButton(
                          id: id,
                          type: 'tv',
                          title: title,
                          poster: poster,
                        ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    // Tabs.
                    Row(
                      children: [
                        DetailTab(
                          label: 'Episodes',
                          selected: _tab == 0,
                          onTap: () {
                            AppHaptics.selection();
                            setState(() => _tab = 0);
                          },
                        ),
                        DetailTab(
                          label: 'Details',
                          selected: _tab == 1,
                          onTap: () {
                            AppHaptics.selection();
                            setState(() => _tab = 1);
                          },
                        ),
                        DetailTab(
                          label: 'Cast',
                          selected: _tab == 2,
                          onTap: () {
                            AppHaptics.selection();
                            setState(() => _tab = 2);
                          },
                        ),
                        DetailTab(
                          label: 'Similar',
                          selected: _tab == 3,
                          onTap: () {
                            AppHaptics.selection();
                            setState(() => _tab = 3);
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    if (_tab == 0) ...[
                      if (realSeasons.isEmpty)
                        _QuietHint('No seasons listed for this show.'),
                      // Season selector chips.
                      if (realSeasons.isNotEmpty) ...[
                        SizedBox(
                          height: 40,
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            physics: const BouncingScrollPhysics(),
                            padding: const EdgeInsets.symmetric(horizontal: 2),
                            itemCount: realSeasons.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(width: 8),
                            itemBuilder: (_, i) {
                              final sn =
                                  (realSeasons[i]['season_number'] as num)
                                      .toInt();
                              final selected = i == _seasonIndex;
                              return GestureDetector(
                                onTap: () {
                                  AppHaptics.selection();
                                  setState(() => _seasonIndex = i);
                                },
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 220),
                                  curve: Curves.easeOutCubic,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 15,
                                  ),
                                  alignment: Alignment.center,
                                  decoration: BoxDecoration(
                                    color: selected
                                        ? Glass.accent.withValues(alpha: 0.18)
                                        : Glass.surface,
                                    borderRadius: BorderRadius.circular(20),
                                    border: Border.all(
                                      color: selected
                                          ? Glass.accent.withValues(alpha: 0.5)
                                          : Glass.hairline,
                                    ),
                                  ),
                                  child: Text(
                                    'Season $sn',
                                    style: TextStyle(
                                      color: selected
                                          ? Glass.accentBright
                                          : Glass.inkDim,
                                      fontWeight: selected
                                          ? FontWeight.w800
                                          : FontWeight.w600,
                                      fontSize: 12.5,
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                        const SizedBox(height: 12),
                        _SeasonEpisodes(
                          tvId: id,
                          title: title,
                          season:
                              (realSeasons[_seasonIndex]['season_number']
                                      as num)
                                  .toInt(),
                        ),
                      ],
                    ],
                    if (_tab == 1)
                      Glass.panel(
                        radius: 18,
                        padding: const EdgeInsets.all(18),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            DetailRow(
                              label: 'Status',
                              value: (j['status'] ?? '—') as String,
                            ),
                            DetailRow(
                              label: 'Language',
                              value: ((j['original_language'] ?? '') as String)
                                  .toUpperCase(),
                            ),
                            DetailRow(
                              label: 'Genres',
                              value: genres.isEmpty ? '—' : genres.join(', '),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              overview,
                              style: const TextStyle(
                                color: Glass.inkDim,
                                fontSize: 13,
                                height: 1.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                    if (_tab == 2) CastGrid(cast: cast),
                    if (_tab == 3)
                      moreLike.isEmpty
                          ? _QuietHint('No recommendations for this show yet.')
                          : GridView.builder(
                              shrinkWrap: true,
                              physics: const NeverScrollableScrollPhysics(),
                              scrollCacheExtent: ScrollCacheExtent.pixels(600),
                              padding: const EdgeInsets.only(top: 2),
                              gridDelegate:
                                  const SliverGridDelegateWithFixedCrossAxisCount(
                                    crossAxisCount: 3,
                                    childAspectRatio: 0.50,
                                    crossAxisSpacing: 12,
                                    mainAxisSpacing: 12,
                                  ),
                              itemCount: moreLike.length,
                              itemBuilder: (_, i) {
                                final m = moreLike[i];
                                return PosterCard(
                                  title: m.title,
                                  posterPath: m.posterPath,
                                  onTap: () => context.push('/tv/${m.id}'),
                                );
                              },
                            ),
                  ],
                ),
              ),
            ),
            SliverToBoxAdapter(child: SizedBox(height: bottomInset + 56)),
          ],
        ),
      ),
    );
  }
}

class _QuietHint extends StatelessWidget {
  const _QuietHint(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 18),
      child: Center(
        child: Text(
          text,
          textAlign: TextAlign.center,
          style: const TextStyle(color: Glass.inkFaint, fontSize: 13),
        ),
      ),
    );
  }
}

/// Episodes of the selected season. The season picker header inside the
/// panel switches which season's episodes stream in from the provider.
class _SeasonEpisodes extends ConsumerWidget {
  const _SeasonEpisodes({
    required this.tvId,
    required this.title,
    required this.season,
  });
  final int tvId;
  final String title;
  final int season;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final v = ref.watch(seasonDetailsProvider((tvId: tvId, season: season)));
    return v.when(
      data: (j) {
        final eps = ((j['episodes'] as List?) ?? [])
            .map((e) => EpisodeItem.fromJson(e as Map<String, dynamic>))
            .toList();
        if (eps.isEmpty) {
          return const _QuietHint('No episodes listed yet.');
        }
        return Column(
          children: [
            for (final e in eps)
              _EpisodeRow(
                tvId: tvId,
                showTitle: title,
                season: season,
                episode: e,
              ),
          ],
        );
      },
      loading: () => const Padding(
        padding: EdgeInsets.symmetric(vertical: 16),
        child: Column(
          children: [
            SkeletonBox(height: 62, radius: 12),
            SizedBox(height: 10),
            SkeletonBox(height: 62, radius: 12),
            SizedBox(height: 10),
            SkeletonBox(height: 62, radius: 12),
          ],
        ),
      ),
      error: (_, _) => Padding(
        padding: const EdgeInsets.all(16),
        child: Text(
          'Could not load episodes.',
          style: TextStyle(color: Glass.inkFaint),
        ),
      ),
    );
  }
}

class _EpisodeRow extends ConsumerWidget {
  const _EpisodeRow({
    required this.tvId,
    required this.showTitle,
    required this.season,
    required this.episode,
  });
  final int tvId;
  final String showTitle;
  final int season;
  final EpisodeItem episode;

  /// Episode download flow: premium links sheet — rows stream in via
  /// [VidukiLinks.linksStream] with stage statuses + mediainfo.
  Future<void> _download(BuildContext context, WidgetRef ref) async {
    final title = '$showTitle S${season}E${episode.episodeNumber}';
    await AppHaptics.medium();
    if (!context.mounted) return;
    final poster =
        ref.read(tvDetailsProvider(tvId)).valueOrNull?['poster_path']
            as String?;
    final stream = VidukiLinks(ref.read(dioProvider)).linksStream(
      tmdbId: tvId,
      mediaType: 'tv',
      season: season,
      episode: episode.episodeNumber,
    );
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
                tmdbId: tvId,
                mediaType: 'tv',
                season: season,
                episode: episode.episodeNumber,
                posterPath: poster,
              );
          if (!sheetCtx.mounted) return;
          Navigator.of(sheetCtx).pop();
          if (!context.mounted) return;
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
          if (!context.mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('$e'.replaceFirst('Exception: ', ''))),
          );
        }
      },
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: Glass.surface,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: Glass.hairline),
        ),
        child: InkWell(
          onTap: () {
            AppHaptics.medium();
            context.push(
              '/player?tmdbId=$tvId&type=tv&season=$season&episode=${episode.episodeNumber}',
            );
          },
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Row(
              children: [
                Stack(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: SizedBox(
                        width: 104,
                        height: 62,
                        child: episode.stillPath == null
                            ? Container(
                                color: Glass.surfaceSoft,
                                child: const Icon(
                                  Icons.tv,
                                  color: Glass.inkFaint,
                                ),
                              )
                            : CachedNetworkImage(
                                imageUrl: AppConfig.posterUrl(
                                  episode.stillPath,
                                ),
                                width: 104,
                                height: 62,
                                fit: BoxFit.cover,
                                errorWidget: (_, _, _) => const ColoredBox(
                                  color: Glass.surfaceSoft,
                                  child: Icon(Icons.tv, color: Glass.inkFaint),
                                ),
                              ),
                      ),
                    ),
                    Positioned(
                      left: 0,
                      bottom: 0,
                      right: 0,
                      top: 0,
                      child: Container(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(10),
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              Colors.transparent,
                              Colors.black.withValues(alpha: 0.35),
                            ],
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      left: 6,
                      bottom: 5,
                      child: Text(
                        'E${episode.episodeNumber}',
                        style: const TextStyle(
                          color: Glass.accentBright,
                          fontSize: 10,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.4,
                        ),
                      ),
                    ),
                    if (episode.runtime != null && episode.runtime! > 0)
                      Positioned(
                        right: 5,
                        bottom: 4,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.65),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            '${episode.runtime}m',
                            style: const TextStyle(
                              color: Glass.inkDim,
                              fontSize: 9.5,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        episode.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Glass.ink,
                          fontWeight: FontWeight.w700,
                          fontSize: 13.5,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        episode.overview.isEmpty
                            ? 'Play this episode with the in-app player.'
                            : episode.overview,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Glass.inkFaint,
                          fontSize: 11.5,
                          height: 1.3,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: DetailCircleBtn(
                    icon: Icons.download_outlined,
                    tooltip: 'Download',
                    size: 34,
                    iconSize: 17,
                    dim: true,
                    onTap: () => _download(context, ref),
                  ),
                ),
                SizedBox(
                  width: 34,
                  height: 34,
                  child: Material(
                    shape: const CircleBorder(),
                    color: Glass.accent,
                    clipBehavior: Clip.antiAlias,
                    child: IconButton(
                      tooltip: 'Play episode',
                      padding: EdgeInsets.zero,
                      icon: Icon(
                        Icons.play_arrow_rounded,
                        color: Glass.onAccent,
                        size: 20,
                      ),
                      onPressed: () {
                        AppHaptics.medium();
                        context.push(
                          '/player?tmdbId=$tvId&type=tv&season=$season&episode=${episode.episodeNumber}',
                        );
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
