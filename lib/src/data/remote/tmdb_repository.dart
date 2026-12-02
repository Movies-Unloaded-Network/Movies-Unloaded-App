import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/config/app_config.dart';
import '../../core/network/dio_client.dart';
import '../../core/network/tmdb_api.dart';
import '../local/local_database.dart';
import '../local/tmdb_cache.dart';
import 'tmdb_models.dart';

final tmdbApiProvider = Provider<TmdbApi>((ref) => TmdbApi(ref.watch(dioProvider)));

final trendingProvider = FutureProvider<List<MediaItem>>((ref) async {
  if (!AppConfig.hasTmdbKey) return [];
  final api = ref.watch(tmdbApiProvider);
  final db = await ref.watch(localDbProvider.future);
  final json = await fetchTmdbCached(
    db: db,
    key: tmdbCacheKey('trending/all/week'),
    ttlHours: tmdbTrendingTtlHours,
    fetch: () => api.trending(),
  );
  return MediaItem.listFrom(json);
});

/// Regional families — every home row localizes to the viewer.
final trendingRegionalProvider =
    FutureProvider.family<List<MediaItem>, String>((ref, region) async {
  if (!AppConfig.hasTmdbKey) return [];
  final api = ref.watch(tmdbApiProvider);
  final db = await ref.watch(localDbProvider.future);
  final json = await fetchTmdbCached(
    db: db,
    key: tmdbCacheKey('trending/all/day', {'region': region}),
    ttlHours: tmdbTrendingTtlHours,
    fetch: () => api.trendingByRegion(region: region),
  );
  return MediaItem.listFrom(json);
});

final popularMoviesRegionalProvider =
    FutureProvider.family<List<MediaItem>, String>((ref, region) async {
  if (!AppConfig.hasTmdbKey) return [];
  final api = ref.watch(tmdbApiProvider);
  final db = await ref.watch(localDbProvider.future);
  final json = await fetchTmdbCached(
    db: db,
    key: tmdbCacheKey('movie/popular', {'region': region}),
    ttlHours: tmdbListTtlHours,
    fetch: () => api.popularMovies(region: region),
  );
  return MediaItem.listFrom(json);
});

final popularTvRegionalProvider =
    FutureProvider.family<List<MediaItem>, String>((ref, region) async {
  if (!AppConfig.hasTmdbKey) return [];
  final api = ref.watch(tmdbApiProvider);
  final db = await ref.watch(localDbProvider.future);
  final json = await fetchTmdbCached(
    db: db,
    key: tmdbCacheKey('tv/popular', {'region': region}),
    ttlHours: tmdbListTtlHours,
    fetch: () => api.popularTv(region: region),
  );
  return MediaItem.listFrom(json);
});

final topRatedRegionalProvider =
    FutureProvider.family<List<MediaItem>, String>((ref, region) async {
  if (!AppConfig.hasTmdbKey) return [];
  final api = ref.watch(tmdbApiProvider);
  final db = await ref.watch(localDbProvider.future);
  final json = await fetchTmdbCached(
    db: db,
    key: tmdbCacheKey('movie/top_rated', {'region': region}),
    ttlHours: tmdbListTtlHours,
    fetch: () => api.topRatedMovies(region: region),
  );
  return MediaItem.listFrom(json);
});

final upcomingRegionalProvider =
    FutureProvider.family<List<MediaItem>, String>((ref, region) async {
  if (!AppConfig.hasTmdbKey) return [];
  final api = ref.watch(tmdbApiProvider);
  final db = await ref.watch(localDbProvider.future);
  final json = await fetchTmdbCached(
    db: db,
    key: tmdbCacheKey('movie/upcoming', {'region': region}),
    ttlHours: tmdbListTtlHours,
    fetch: () => api.upcoming(region: region),
  );
  return MediaItem.listFrom(json);
});

final popularMoviesProvider = FutureProvider<List<MediaItem>>((ref) async {
  if (!AppConfig.hasTmdbKey) return [];
  final api = ref.watch(tmdbApiProvider);
  final db = await ref.watch(localDbProvider.future);
  final json = await fetchTmdbCached(
    db: db,
    key: tmdbCacheKey('movie/popular'),
    ttlHours: tmdbListTtlHours,
    fetch: () => api.popularMovies(),
  );
  return MediaItem.listFrom(json);
});

final popularTvProvider = FutureProvider<List<MediaItem>>((ref) async {
  if (!AppConfig.hasTmdbKey) return [];
  final api = ref.watch(tmdbApiProvider);
  final db = await ref.watch(localDbProvider.future);
  final json = await fetchTmdbCached(
    db: db,
    key: tmdbCacheKey('tv/popular'),
    ttlHours: tmdbListTtlHours,
    fetch: () => api.popularTv(),
  );
  return MediaItem.listFrom(json);
});

final topRatedProvider = FutureProvider<List<MediaItem>>((ref) async {
  if (!AppConfig.hasTmdbKey) return [];
  final api = ref.watch(tmdbApiProvider);
  final db = await ref.watch(localDbProvider.future);
  final json = await fetchTmdbCached(
    db: db,
    key: tmdbCacheKey('movie/top_rated'),
    ttlHours: tmdbListTtlHours,
    fetch: () => api.topRatedMovies(),
  );
  return MediaItem.listFrom(json);
});

final upcomingProvider = FutureProvider<List<MediaItem>>((ref) async {
  if (!AppConfig.hasTmdbKey) return [];
  final api = ref.watch(tmdbApiProvider);
  final db = await ref.watch(localDbProvider.future);
  final json = await fetchTmdbCached(
    db: db,
    key: tmdbCacheKey('movie/upcoming'),
    ttlHours: tmdbListTtlHours,
    fetch: () => api.upcoming(),
  );
  return MediaItem.listFrom(json);
});

/// Location-based: now-playing in the viewer's region, page 1.
final regionalNowPlayingProvider =
    FutureProvider.family<List<MediaItem>, String>((ref, region) async {
  if (!AppConfig.hasTmdbKey) return [];
  final api = ref.watch(tmdbApiProvider);
  final db = await ref.watch(localDbProvider.future);
  final json = await fetchTmdbCached(
    db: db,
    key: tmdbCacheKey('movie/now_playing', {'region': region}),
    ttlHours: tmdbListTtlHours,
    fetch: () => api.nowPlaying(region: region),
  );
  return MediaItem.listFrom(json);
});

/// Lazy paged state for infinite horizontal rows.
/// `loadMore` appends the next TMDB page; the row listens and extends.
class PagedRowState {
  PagedRowState({required this.items, this.page = 1, this.hasMore = true});
  final List<MediaItem> items;
  final int page;
  final bool hasMore;
}

class PagedRowNotifier extends StateNotifier<AsyncValue<PagedRowState>> {
  PagedRowNotifier(this.ref, this.region) : super(const AsyncLoading()) {
    loadMore();
  }

  final Ref ref;
  final String region;
  bool _loading = false;

  Future<void> loadMore() async {
    if (_loading) return;
    final current = state.valueOrNull;
    if (current != null && !current.hasMore) return;
    _loading = true;
    try {
      final nextPage = (current?.page ?? 0) + 1;
      final api = ref.watch(tmdbApiProvider);
      final db = await ref.watch(localDbProvider.future);
      final json = await fetchTmdbCached(
        db: db,
        key: tmdbCacheKey(
            'movie/now_playing', {'region': region, 'page': nextPage}),
        ttlHours: tmdbListTtlHours,
        fetch: () =>
            api.nowPlaying(page: nextPage, region: region),
      );
      final fresh = MediaItem.listFrom(json);
      final totalPages =
          (json['total_pages'] as num?)?.toInt() ?? nextPage;
      final merged = [...?current?.items, ...fresh];
      state = AsyncData(PagedRowState(
        items: merged,
        page: nextPage,
        hasMore: nextPage < totalPages && fresh.isNotEmpty,
      ));
    } catch (e, st) {
      if (state.valueOrNull == null) state = AsyncError(e, st);
    } finally {
      _loading = false;
    }
  }
}

final lazyRegionalProvider = StateNotifierProvider.family<
    PagedRowNotifier, AsyncValue<PagedRowState>, String>(
  (ref, region) => PagedRowNotifier(ref, region),
);

final movieDetailsProvider =
    FutureProvider.family<Map<String, dynamic>, int>((ref, id) async {
  final api = ref.watch(tmdbApiProvider);
  final db = await ref.watch(localDbProvider.future);
  return fetchTmdbCached(
    db: db,
    key: tmdbCacheKey('details/movie/$id'),
    ttlHours: tmdbDetailsTtlHours,
    fetch: () => api.movieDetails(id),
  );
});

final tvDetailsProvider =
    FutureProvider.family<Map<String, dynamic>, int>((ref, id) async {
  final api = ref.watch(tmdbApiProvider);
  final db = await ref.watch(localDbProvider.future);
  return fetchTmdbCached(
    db: db,
    key: tmdbCacheKey('details/tv/$id'),
    ttlHours: tmdbDetailsTtlHours,
    fetch: () => api.tvDetails(id),
  );
});

final seasonDetailsProvider =
    FutureProvider.family<Map<String, dynamic>, ({int tvId, int season})>(
        (ref, arg) async {
  final api = ref.watch(tmdbApiProvider);
  final db = await ref.watch(localDbProvider.future);
  return fetchTmdbCached(
    db: db,
    key: tmdbCacheKey(
        'details/tv/${arg.tvId}/season/${arg.season}'),
    ttlHours: tmdbSeasonTtlHours,
    fetch: () => api.seasonDetails(arg.tvId, arg.season),
  );
});
