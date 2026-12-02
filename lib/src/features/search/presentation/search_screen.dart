import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../core/config/app_config.dart';
import '../../../core/haptics/app_haptics.dart';
import '../../../core/network/dio_client.dart';
import '../../../core/theme/glass.dart';
import '../../../core/widgets/common.dart';
import '../../../data/local/local_database.dart';
import '../../../data/remote/tmdb_models.dart';
import '../../../data/remote/tmdb_repository.dart';

const _popularGenres = [
  'Action',
  'Drama',
  'Comedy',
  'Thriller',
  'Sci-Fi',
  'Horror',
  'Romance',
  'Animation',
];

final _queryProvider = StateProvider<String>((_) => '');

/// Plain client for the IMDb suggestion endpoint (no TMDB params).
final _imdbDio = Dio(
  BaseOptions(
    connectTimeout: const Duration(seconds: 10),
    receiveTimeout: const Duration(seconds: 10),
    headers: {'User-Agent': 'Mozilla/5.0'},
  ),
);

final _searchProvider =
    FutureProvider.family<List<MediaItem>, String>((ref, q) async {
  final query = q.trim();
  if (query.isEmpty || !AppConfig.hasTmdbKey) return [];
  final dio = ref.watch(dioProvider);
  final exact = await _tmdbSearch(dio, query);
  if (exact.isNotEmpty) return exact;
  return _typoSearch(dio, query);
});

Future<List<MediaItem>> _tmdbSearch(Dio dio, String query) async {
  final res = await dio.get(
    '/search/multi',
    queryParameters: {'query': query, 'include_adult': false},
  );
  return MediaItem.listFrom(res.data);
}

/// TMDB has no spell correction. When the exact query finds nothing, ask
/// IMDb's public suggestion endpoint for the intended titles and search
/// those on TMDB. Results are kept only when their words are close to
/// what the user typed, so a typo can't surface an unrelated title.
Future<List<MediaItem>> _typoSearch(Dio dio, String query) async {
  try {
    final suggestions = await _imdbSuggestions(query);
    final byKey = <String, MediaItem>{};
    for (final title in suggestions) {
      for (final item in await _tmdbSearch(dio, title)) {
        byKey['${item.mediaType}:${item.id}'] = item;
      }
    }
    final words = _queryWords(query);
    if (words.isEmpty) return [];
    final scored = <(int, double, MediaItem)>[];
    for (final item in byKey.values) {
      final score = _typoScore(words, item.title);
      if (score <= 3) scored.add((score, -item.popularity, item));
    }
    scored.sort((a, b) {
      final byScore = a.$1.compareTo(b.$1);
      return byScore != 0 ? byScore : a.$2.compareTo(b.$2);
    });
    return scored.map((e) => e.$3).toList();
  } catch (_) {
    return [];
  }
}

Future<List<String>> _imdbSuggestions(String query) async {
  final first = query.substring(0, 1).toLowerCase();
  final res = await _imdbDio.get<Map<String, dynamic>>(
    'https://v2.sg.media-imdb.com/suggestion/$first/'
    '${Uri.encodeComponent(query)}.json',
  );
  final list = res.data?['d'] as List? ?? const [];
  final out = <String>[];
  for (final entry in list.take(3)) {
    final title = ((entry as Map)['l'] as String? ?? '').trim();
    if (title.isEmpty || title.toLowerCase() == query.toLowerCase()) continue;
    out.add(title);
  }
  return out;
}

List<String> _queryWords(String text) => text
    .toLowerCase()
    .split(RegExp(r'[^a-z0-9]+'))
    .where((w) => w.length >= 3)
    .toList();

/// Total edit distance between each query word and its closest word in
/// the title. 0 is an exact match; small numbers are typos.
int _typoScore(List<String> queryWords, String title) {
  final titleWords = title
      .toLowerCase()
      .split(RegExp(r'[^a-z0-9]+'))
      .where((w) => w.isNotEmpty)
      .toList();
  if (titleWords.isEmpty) return 999;
  var total = 0;
  for (final q in queryWords) {
    var best = q.length;
    for (final t in titleWords) {
      final d = _levenshtein(q, t);
      if (d < best) best = d;
    }
    total += best;
  }
  return total;
}

int _levenshtein(String a, String b) {
  var prev = List<int>.generate(b.length + 1, (i) => i);
  for (var i = 1; i <= a.length; i++) {
    final cur = <int>[i];
    for (var j = 1; j <= b.length; j++) {
      final cost = a[i - 1] == b[j - 1] ? 0 : 1;
      final del = prev[j] + 1;
      final ins = cur[j - 1] + 1;
      final sub = prev[j - 1] + cost;
      cur.add(del < ins ? (del < sub ? del : sub) : (ins < sub ? ins : sub));
    }
    prev = cur;
  }
  return prev.last;
}

/// Records a search only when the user commits it (submit, tapping a
/// result, a recent term, or a genre) — live typing must not fill the
/// history with every prefix.
void _remember(WidgetRef ref, String query) {
  final q = query.trim();
  if (q.isEmpty) return;
  unawaited(
    ref
        .read(localDbProvider.future)
        .then((db) => db.saveSearch(q))
        .then((_) => ref.invalidate(_recentSearchesProvider)),
  );
}

final _recentSearchesProvider = FutureProvider<List<String>>((ref) async {
  final db = await ref.watch(localDbProvider.future);
  return db.recentSearches();
});

class SearchScreen extends ConsumerWidget {
  const SearchScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final q = ref.watch(_queryProvider);
    final results = ref.watch(_searchProvider(q));
    final recent = ref.watch(_recentSearchesProvider);

    return Scaffold(
      backgroundColor: Glass.bgBottom,
      appBar: AppBar(
        title: const Text('Search',
            style: TextStyle(fontWeight: FontWeight.w700)),
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
      ),
      body: Container(
        decoration: Glass.page,
        child: SafeArea(
          child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: SearchBar(
              hintText: 'Movies, series, actors, genres…',
              leading: const Icon(Icons.search),
              onChanged: (v) => ref.read(_queryProvider.notifier).state = v,
              onSubmitted: (v) => _remember(ref, v),
              trailing: [
                if (q.isNotEmpty)
                  IconButton(
                    tooltip: 'Clear search',
                    icon: const Icon(Icons.clear),
                    onPressed: () {
                      AppHaptics.light();
                      ref.read(_queryProvider.notifier).state = '';
                    },
                  ),
              ],
            ),
          ),
          if (q.isEmpty)
            Expanded(
              child: recent.when(
                data: (items) => ListView(
                  physics: const BouncingScrollPhysics(),
                  scrollCacheExtent: ScrollCacheExtent.pixels(600),
                  children: [
                    _SectionHeader(
                      title: 'Recent searches',
                      actionLabel: 'Clear all',
                      onAction: () async {
                        await AppHaptics.heavy();
                        final db =
                            await ref.read(localDbProvider.future);
                        await db.clearSearches();
                        ref.invalidate(_recentSearchesProvider);
                      },
                    ),
                    for (final s in items)
                      ListTile(
                        leading: const Icon(Icons.history,
                            color: Colors.white54),
                        title: Text(s),
                        trailing: const Icon(Icons.close,
                            color: Colors.white38, size: 18),
                        onTap: () {
                          AppHaptics.selection();
                          _remember(ref, s);
                          ref.read(_queryProvider.notifier).state = s;
                        },
                      ),
                    const _SectionHeader(
                        title: 'Popular searches'),
                    Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: _popularGenres
                            .map((g) => _GenreChip(
                                  label: g,
                                  onTap: () {
                                    AppHaptics.selection();
                                    _remember(ref, g);
                                    ref
                                        .read(_queryProvider.notifier)
                                        .state = g;
                                  },
                                ))
                            .toList(),
                      ),
                    ),
                    const SizedBox(height: 8),
                    _TrendingNow(ref: ref),
                    if (!AppConfig.hasTmdbKey)
                      const Padding(
                        padding: EdgeInsets.all(16),
                        child: Text(
                            'Add TMDB_API_KEY to enable online search. Recent searches are stored locally.'),
                      ),
                  ],
                ),
                loading: () => const LoadingView(),
                error: (e, _) => ErrorView(
                    message: 'Search unavailable. Check your connection and try again.',
                    onRetry: () =>
                        ref.invalidate(_recentSearchesProvider)),
              ),
            )
          else
            Expanded(
              child: results.when(
                data: (items) => items.isEmpty
                    ? Center(
                        child: Glass.panel(
                          child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Text("Can't find a title?"),
                            const SizedBox(height: 8),
                            OutlinedButton.icon(
                              icon: const Icon(Icons.send, size: 18),
                              onPressed: () async {
                                // Unavailable titles are requested in
                                // Telegram — opens the request chat with
                                // the searched title prefilled when the
                                // handle supports it.
                                final uri = Uri.parse(
                                  'https://t.me/Movies_Request_02',
                                );
                                try {
                                  await launchUrl(
                                    uri,
                                    mode: LaunchMode.externalApplication,
                                  );
                                } catch (_) {
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(
                                        content: Text(
                                          'Could not open Telegram.',
                                        ),
                                      ),
                                    );
                                  }
                                }
                              },
                              label: const Text('Request movie/series'),
                            ),
                          ],
                        ),
                        ),
                      )
                    : GridView.builder(
                        physics: const BouncingScrollPhysics(),
                        scrollCacheExtent: ScrollCacheExtent.pixels(600),
                        padding: const EdgeInsets.all(16),
                        gridDelegate:
                            const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 3,
                          childAspectRatio: 0.50,
                          crossAxisSpacing: 12,
                          mainAxisSpacing: 12,
                        ),
                        itemCount: items.length,
                        itemBuilder: (_, i) {
                          final m = items[i];
                          return FadeSlideIn(
                            delayMs: (i * 40).clamp(0, 300),
                            child: PosterCard(
                              title: m.title,
                              posterPath: m.posterPath,
                              onTap: () {
                                _remember(ref, q);
                                context.push(m.mediaType == 'tv'
                                    ? '/tv/${m.id}'
                                    : '/movie/${m.id}');
                              },
                            ),
                          );
                        },
                      ),
                loading: () => const LoadingView(),
                error: (e, _) {
                  final msg = e is DioException && e.type == DioExceptionType.connectionError
                      ? "You're offline.\nPreviously saved content is still available."
                      : 'Unable to load content.\n$e';
                  return ErrorView(
                      message: msg,
                      onRetry: () => ref.invalidate(_searchProvider(q)));
                },
              ),
            ),
        ],
          ),
        ),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader(
      {required this.title, this.actionLabel, this.onAction});
  final String title;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding:
          const EdgeInsets.fromLTRB(16, 12, 8, 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(title,
              style: Theme.of(context)
                  .textTheme
                  .titleSmall
                  ?.copyWith(fontWeight: FontWeight.w700)),
          if (actionLabel != null)
            TextButton(
              onPressed: onAction,
              child: Text(actionLabel!,
                  style: const TextStyle(
                      color: Glass.accent,
                      fontWeight: FontWeight.w700)),
            ),
        ],
      ),
    );
  }
}

class _GenreChip extends StatelessWidget {
  const _GenreChip({required this.label, required this.onTap});
  final String label;
  final VoidCallback onTap;

  static const _palette = [
    Color(0xFF2FDAB5),
    Color(0xFF38BDF8),
    Color(0xFF818CF8),
    Color(0xFF34D399),
    Color(0xFF22D3EE),
    Color(0xFF4ADE80),
    Color(0xFF60A5FA),
    Color(0xFF5EEAD4),
  ];

  @override
  Widget build(BuildContext context) {
    final c = _palette[label.length % _palette.length];
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(
            horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: c.withValues(alpha: 0.16),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
              color: c.withValues(alpha: 0.45)),
        ),
        child: Text(label,
            style: TextStyle(
                color: c,
                fontSize: 12,
                fontWeight: FontWeight.w600)),
      ),
    );
  }
}

class _TrendingNow extends ConsumerWidget {
  const _TrendingNow({required this.ref});
  final WidgetRef ref;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final trending = ref.watch(trendingProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _SectionHeader(title: 'Trending now'),
        SizedBox(
          height: 148,
          child: trending.when(
            data: (items) => ListView.separated(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              scrollCacheExtent: ScrollCacheExtent.pixels(600),
              padding:
                  const EdgeInsets.symmetric(horizontal: 16),
              itemCount: items.take(10).length,
              separatorBuilder: (_, _) =>
                  const SizedBox(width: 10),
              itemBuilder: (_, i) {
                final m = items.take(10).toList()[i];
                return GestureDetector(
                  onTap: () {
                    AppHaptics.tap();
                    context.push(
                      m.mediaType == 'tv'
                          ? '/tv/${m.id}'
                          : '/movie/${m.id}',
                    );
                  },
                  child: Column(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: SizedBox(
                          width: 88,
                          height: 100,
                          child: m.posterPath == null
                              ? Container(
                                  color: Colors.white10,
                                  child: const Icon(
                                      Icons.movie,
                                      color:
                                          Colors.white38),
                                )
                              : Image.network(
                                  AppConfig.posterUrl(
                                      m.posterPath),
                                  fit: BoxFit.cover,
                                ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      SizedBox(
                        width: 88,
                        child: Text(m.title,
                            maxLines: 1,
                            overflow:
                                TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontSize: 11)),
                      ),
                      Text(
                          '★ ${m.voteAverage.toStringAsFixed(1)}',
                          style: const TextStyle(
                              fontSize: 10,
                              color: Colors.amber)),
                    ],
                  ),
                );
              },
            ),
            loading: () => const SizedBox.shrink(),
            error: (_, _) => const SizedBox.shrink(),
          ),
        ),
      ],
    );
  }
}
