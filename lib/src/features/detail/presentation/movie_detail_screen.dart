import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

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

class MovieDetailScreen extends ConsumerWidget {
  const MovieDetailScreen({super.key, required this.id});
  final int id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final details = ref.watch(movieDetailsProvider(id));
    return details.when(
      data: (j) => _MovieBody(json: j, id: id),
      loading: () => Scaffold(appBar: AppBar(), body: const LoadingView()),
      error: (e, _) => Scaffold(
        appBar: AppBar(),
        body: ErrorView(
          message:
              'Unable to load content. Check your connection and try again.',
          onRetry: () => ref.invalidate(movieDetailsProvider(id)),
        ),
      ),
    );
  }
}

class _MovieBody extends ConsumerStatefulWidget {
  const _MovieBody({required this.json, required this.id});
  final Map<String, dynamic> json;
  final int id;

  @override
  ConsumerState<_MovieBody> createState() => _MovieBodyState();
}

class _MovieBodyState extends ConsumerState<_MovieBody> {
  int _tab = 0;
  bool _expandedOverview = false;

  Map<String, dynamic> get json => widget.json;
  int get id => widget.id;

  /// Download flow: premium links sheet — rows stream in via
  /// [VidukiLinks.linksStream] with stage statuses + mediainfo.
  Future<void> _downloadMovie(String title) async {
    await AppHaptics.medium();
    if (!mounted) return;
    final poster = json['poster_path'] as String?;
    final stream = VidukiLinks(ref.read(dioProvider))
        .linksStream(tmdbId: id, mediaType: 'movie');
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
                tmdbId: id,
                mediaType: 'movie',
                posterPath: poster,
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
  }

  @override
  Widget build(BuildContext context) {
    final title = (json['title'] ?? '') as String;
    final poster = json['poster_path'] as String?;
    final backdrop = json['backdrop_path'] as String?;
    final overview = (json['overview'] ?? '') as String;
    final rating = ((json['vote_average'] ?? 0) as num).toDouble();
    final runtime = json['runtime'];
    final runtimeTxt = runtime == null ? '' : runtimeLabelMd(runtime as int);
    final year = ((json['release_date'] ?? '') as String).split('-').first;
    final genres = ((json['genres'] as List?) ?? [])
        .map((e) => (e as Map)['name'] as String)
        .take(4)
        .toList();
    String money(num? v) {
      if (v == null || v <= 0) return '—';
      if (v >= 1e9) return '\$${(v / 1e9).toStringAsFixed(1)}B';
      if (v >= 1e6) return '\$${(v / 1e6).toStringAsFixed(1)}M';
      return '\$$v';
    }

    final cast = ((json['credits']?['cast'] as List?) ?? []).take(12).toList();
    final recommendations =
        ((json['recommendations']?['results'] as List?) ?? [])
            .take(20)
            .map(
              (e) => MediaItem.fromJson({
                ...(e as Map<String, dynamic>),
                'media_type': 'movie',
              }),
            )
            .where((m) => m.isReleased)
            .take(10)
            .toList();
    final similar = ((json['similar']?['results'] as List?) ?? [])
        .take(20)
        .map(
          (e) => MediaItem.fromJson({
            ...(e as Map<String, dynamic>),
            'media_type': 'movie',
          }),
        )
        .where((m) => m.isReleased)
        .take(10)
        .toList();
    final recs = recommendations.isNotEmpty ? recommendations : similar;
    // Engine re-rank: TMDB pool ordered by content similarity to this
    // title blended with the local taste profile. Falls back to the
    // raw TMDB order while the engine loads or comes up empty.
    final ranked = ref
        .watch(moreLikeThisProvider((type: 'movie', id: id)))
        .valueOrNull;
    final moreLike = (ranked != null && ranked.isNotEmpty) ? ranked : recs;
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;

    return Scaffold(
      backgroundColor: Glass.bgBottom,
      body: Container(
        decoration: Glass.page,
        child: CustomScrollView(
          physics: const BouncingScrollPhysics(),
          scrollCacheExtent: ScrollCacheExtent.pixels(600),
          slivers: [
            // Cinematic backdrop hero with floating glass controls.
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
                    // Poster + headline block.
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
                                  if (runtimeTxt.isNotEmpty)
                                    MetaChip(text: runtimeTxt),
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
                    // Action row: Watch (mint), Watchlist (ghost),
                    // heart + download.
                    Row(
                      children: [
                        Expanded(
                          child: WatchButton(
                            onTap: () => context.push(
                              '/player?tmdbId=$id&type=movie',
                              extra: {'title': title, 'poster': ?poster},
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: WatchlistGhostButton(
                            onTap: () async {
                              await AppHaptics.medium();
                              final db = await ref.read(localDbProvider.future);
                              await db.toggleWatchlist(
                                id,
                                'movie',
                                title,
                                poster,
                              );
                              bumpRecoTick(ref);
                              await AppHaptics.success();
                              if (!context.mounted) return;
                              ScaffoldMessenger.of(context).showSnackBar(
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
                          type: 'movie',
                          title: title,
                          poster: poster,
                        ),
                        const SizedBox(width: 4),
                        DetailCircleBtn(
                          icon: Icons.download_rounded,
                          tooltip: 'Download',
                          size: 40,
                          iconSize: 19,
                          dim: true,
                          onTap: () => _downloadMovie(title),
                        ),
                      ],
                    ),
                    const SizedBox(height: 20),
                    // Section tabs.
                    Row(
                      children: [
                        DetailTab(
                          label: 'Details',
                          selected: _tab == 0,
                          onTap: () {
                            AppHaptics.selection();
                            setState(() => _tab = 0);
                          },
                        ),
                        DetailTab(
                          label: 'Cast',
                          selected: _tab == 1,
                          onTap: () {
                            AppHaptics.selection();
                            setState(() => _tab = 1);
                          },
                        ),
                        DetailTab(
                          label: 'Similar',
                          selected: _tab == 2,
                          onTap: () {
                            AppHaptics.selection();
                            setState(() => _tab = 2);
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    if (_tab == 0)
                      Glass.panel(
                        radius: 18,
                        padding: const EdgeInsets.all(18),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            DetailRow(
                              label: 'Release',
                              value:
                                  ((json['release_date'] ?? '') as String)
                                      .isEmpty
                                  ? '—'
                                  : (json['release_date'] ?? '') as String,
                            ),
                            DetailRow(
                              label: 'Runtime',
                              value: runtimeTxt.isEmpty ? '—' : runtimeTxt,
                            ),
                            DetailRow(
                              label: 'Status',
                              value: (json['status'] ?? '—') as String,
                            ),
                            DetailRow(
                              label: 'Language',
                              value:
                                  ((json['original_language'] ?? '') as String)
                                      .toUpperCase(),
                            ),
                            DetailRow(
                              label: 'Genres',
                              value: genres.isEmpty ? '—' : genres.join(', '),
                            ),
                            DetailRow(
                              label: 'Votes',
                              value: '${json['vote_count'] ?? 0} (TMDB)',
                            ),
                            DetailRow(
                              label: 'Budget',
                              value: money(json['budget'] as num?),
                            ),
                            DetailRow(
                              label: 'Revenue',
                              value: money(json['revenue'] as num?),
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
                    if (_tab == 1) CastGrid(cast: cast),
                    if (_tab == 2)
                      moreLike.isEmpty
                          ? Center(
                              child: Padding(
                                padding: const EdgeInsets.all(24),
                                child: Text(
                                  'No recommendations for this title yet.',
                                  style: Theme.of(context).textTheme.bodyMedium
                                      ?.copyWith(color: Glass.inkFaint),
                                ),
                              ),
                            )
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
                                  onTap: () => context.push('/movie/${m.id}'),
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

/// Minutes → readable runtime without importing the models helper
/// twice under different names.
String runtimeLabelMd(int minutes) {
  if (minutes <= 0) return '';
  final h = minutes ~/ 60;
  final m = minutes % 60;
  return h > 0 ? '${h}h ${m}m' : '${m}m';
}
