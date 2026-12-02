import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/location/region_service.dart';
import '../local/local_database.dart';
import '../local/prefs.dart';
import '../local/tmdb_cache.dart';
import '../remote/tmdb_models.dart';
import '../remote/tmdb_repository.dart';
import 'recommendation_engine.dart';
import 'recommendation_profile.dart';

/// Bumped on every library mutation (watch, favorite, watchlist,
/// progress persist) so recommendation providers rebuild.
/// Mirrors the existing [watchlistVersionProvider] convention.
final recoTickProvider = StateProvider<int>((_) => 0);

void bumpRecoTick(WidgetRef ref) {
  ref.read(recoTickProvider.notifier).state++;
}

/// Sync mirror of the stored content-region override ('auto' = device).
final contentRegionProvider = StateProvider<String>((ref) {
  return ref.watch(prefsProvider)?.contentRegion() ?? 'auto';
});

/// Effective region: Settings override → GPS country → locale → US.
/// Personal history/favorites are NEVER touched by region changes —
/// only the regional scoring layer moves.
final activeRegionProvider = FutureProvider<String>((ref) async {
  final override = ref.watch(contentRegionProvider);
  if (override != 'auto') return override;
  try {
    return await memoGpsRegion();
  } catch (_) {
    return ref.watch(regionProvider).valueOrNull ?? 'US';
  }
});

// ------------------------------------------------------------------
// Signals helpers (in-memory detail cache, session-scoped)
// ------------------------------------------------------------------

final Map<String, TitleSignals> _signalsCache = {};
final Map<String, MediaItem> _poolIndex = {};

String _sigKey(String type, int id) => '$type:$id';

/// Feature bag from a full details JSON (credits + keywords included
/// via append_to_response). Works for movie and tv payloads.
TitleSignals signalsFromDetails(Map<String, dynamic> j, String type) {
  final genres = ((j['genres'] as List?) ?? [])
      .map((e) => ((e as Map)['id'] as num?)?.toInt() ?? 0)
      .where((e) => e > 0)
      .toSet();
  final kwRaw = type == 'tv'
      ? (j['keywords']?['results'] as List?)
      : (j['keywords']?['keywords'] as List?);
  final keywords =
      ((kwRaw ?? [])
              .map((e) => ((e as Map)['name'] ?? '') as String)
              .map((e) => e.toLowerCase())
              .where((e) => e.isNotEmpty))
          .toSet();
  final cast =
      (((j['credits']?['cast'] as List?) ?? [])
              .take(12)
              .map((e) => ((e as Map)['id'] as num?)?.toInt() ?? 0)
              .where((e) => e > 0))
          .toSet();
  final crew = ((j['credits']?['crew'] as List?) ?? []).cast<Map>();
  final creators = <int>{};
  if (type == 'movie') {
    for (final p in crew) {
      if (p['job'] == 'Director') {
        final id = (p['id'] as num?)?.toInt() ?? 0;
        if (id > 0) creators.add(id);
        if (creators.length >= 2) break;
      }
    }
  } else {
    for (final p in ((j['created_by'] as List?) ?? [])) {
      final id = ((p as Map)['id'] as num?)?.toInt() ?? 0;
      if (id > 0) creators.add(id);
    }
    for (final p in crew) {
      if (p['job'] == 'Director' || p['job'] == 'Executive Producer') {
        final id = (p['id'] as num?)?.toInt() ?? 0;
        if (id > 0) creators.add(id);
        if (creators.length >= 3) break;
      }
    }
  }
  final date = ((j['release_date'] ?? j['first_air_date'] ?? '') as String);
  final year = int.tryParse(date.split('-').firstOrNull ?? '');
  final coll = j['belongs_to_collection'] as Map?;
  return TitleSignals(
    genres: genres,
    keywords: keywords,
    cast: cast,
    creators: creators,
    language: (j['original_language'] ?? '') as String,
    vote: ((j['vote_average'] ?? 0) as num).toDouble(),
    popularity: ((j['popularity'] ?? 0) as num).toDouble(),
    year: year,
    franchise: coll == null ? null : '${coll['id']}',
  );
}

/// Cheap signals straight from list-level TMDB data (no extra fetch).
TitleSignals signalsFromListItem(MediaItem m) => TitleSignals(
  genres: m.genreIds.toSet(),
  language: m.originalLanguage,
  vote: m.voteAverage,
  popularity: m.popularity,
  year: int.tryParse((m.releaseDate ?? '').split('-').firstOrNull ?? ''),
);

/// Full signals, enriching via details on first use (then cached).
/// Layers: session memory → persistent TMDB cache (7d) → network.
Future<TitleSignals> signalsForItem(Ref ref, MediaItem m) async {
  final key = _sigKey(m.mediaType, m.id);
  final hit = _signalsCache[key];
  if (hit != null) return hit;
  final base = signalsFromListItem(m);
  try {
    final api = ref.read(tmdbApiProvider);
    final db = await ref.read(localDbProvider.future);
    final json = await fetchTmdbCached(
      db: db,
      key: tmdbCacheKey('details/${m.mediaType}/${m.id}'),
      ttlHours: tmdbDetailsTtlHours,
      fetch: () =>
          m.mediaType == 'tv' ? api.tvDetails(m.id) : api.movieDetails(m.id),
    );
    final full = signalsFromDetails(json, m.mediaType);
    // Keep list-level fallbacks where details are thin.
    final merged = TitleSignals(
      genres: full.genres.isEmpty ? base.genres : full.genres,
      keywords: full.keywords,
      cast: full.cast,
      creators: full.creators,
      language: full.language.isEmpty ? base.language : full.language,
      vote: full.vote > 0 ? full.vote : base.vote,
      popularity: full.popularity > 0 ? full.popularity : base.popularity,
      year: full.year ?? base.year,
      franchise: full.franchise,
    );
    _signalsCache[key] = merged;
    return merged;
  } catch (_) {
    _signalsCache[key] = base;
    return base;
  }
}

// ------------------------------------------------------------------
// Taste profile (rebuilt from current DB state on every tick)
// ------------------------------------------------------------------

double _watchWeight(double ratio) {
  if (ratio > 0.8) return 1.0; // completed → strong
  if (ratio >= 0.4) return 0.6; // moderate
  if (ratio >= 0.1) return 0.25; // sampled
  return 0; // abandoned early → teaches nothing
}

final userProfileProvider = FutureProvider<UserProfile>((ref) async {
  ref.watch(recoTickProvider);
  final db = await ref.watch(localDbProvider.future);
  final history = await db.history();
  final favorites = await db.favorites();
  final watchlist = await db.watchlist();
  final progress = await db.continueWatching();

  final ratioByKey = <String, double>{
    for (final r in progress)
      '${r['media_type']}:${r['tmdb_id']}':
          (((r['position_ms'] as int?) ?? 0) /
                  (((r['duration_ms'] as int?) ?? 1)))
              .clamp(0.0, 1.0),
  };
  final repeats = <String, int>{};
  for (final r in history) {
    final k = '${r['media_type']}:${r['tmdb_id']}';
    repeats[k] = (repeats[k] ?? 0) + 1;
  }
  final favKeys = {
    for (final r in favorites) '${r['media_type']}:${r['tmdb_id']}',
  };
  final listKeys = {
    for (final r in watchlist) '${r['media_type']}:${r['tmdb_id']}',
  };

  // One event per unique title, most-recent history first (cap fetches).
  final seen = <String>{};
  final events = <_PendingEvent>[];
  void add(Map<String, Object?> r, {required bool fromHistory}) {
    final type = (r['media_type'] ?? 'movie') as String;
    final id = (r['tmdb_id'] as int?) ?? 0;
    if (id <= 0) return;
    final key = '$type:$id';
    if (!seen.add(key)) return;
    events.add(
      _PendingEvent(
        item: MediaItem(
          id: id,
          mediaType: type,
          title: (r['title'] ?? '') as String,
          posterPath: r['poster_path'] as String?,
        ),
        ratio: ratioByKey[key] ?? (fromHistory ? 0.7 : 0),
        repeats: repeats[key] ?? 0,
        favorite: favKeys.contains(key),
        watchlisted: listKeys.contains(key),
      ),
    );
  }

  for (final r in history) {
    if (events.length >= 60) break;
    add(r, fromHistory: true);
  }
  for (final r in favorites) {
    add(r, fromHistory: false);
  }
  for (final r in watchlist) {
    add(r, fromHistory: false);
  }

  // Enrich in parallel batches (in-memory cache absorbs repeats).
  final weighted = <WeightedSignals>[];
  for (var i = 0; i < events.length; i += 10) {
    final batch = events.sublist(i, (i + 10).clamp(0, events.length));
    final sigs = await Future.wait(
      batch.map((e) => signalsForItem(ref, e.item)),
    );
    for (var k = 0; k < batch.length; k++) {
      final e = batch[k];
      var w = _watchWeight(e.ratio);
      if (e.repeats > 1) {
        w = (w * (1 + 0.3 * (e.repeats - 1))).clamp(0.0, 2.0);
      }
      if (e.favorite) w = (w + 1.5).clamp(0.0, 2.5);
      if (e.watchlisted) w = (w + 0.6).clamp(0.0, 2.5);
      if (w <= 0 && !e.favorite && !e.watchlisted) continue;
      if (w <= 0) w = 0.6; // listed but unwatched still counts
      weighted.add(WeightedSignals(sigs[k], w, mediaType: e.item.mediaType));
    }
  }
  return buildProfile(weighted);
});

class _PendingEvent {
  _PendingEvent({
    required this.item,
    required this.ratio,
    required this.repeats,
    required this.favorite,
    required this.watchlisted,
  });
  final MediaItem item;
  final double ratio;
  final int repeats;
  final bool favorite;
  final bool watchlisted;
}

// ------------------------------------------------------------------
// Candidate pool: existing providers first, discover top-up only
// ------------------------------------------------------------------

/// Pool of locally-available + barely-fetched candidates, keyed for reuse.
final candidatePoolProvider = FutureProvider<List<MediaItem>>((ref) async {
  ref.watch(recoTickProvider);
  final region = await ref.watch(activeRegionProvider.future);
  final out = <MediaItem>[];
  void addAll(List<MediaItem>? items) {
    if (items == null) return;
    for (final m in items) {
      // Recommendations are for things the user can actually watch now.
      if (!m.isReleased) continue;
      final key = _sigKey(m.mediaType, m.id);
      if (m.id > 0 && !_poolIndex.containsKey(key)) {
        _poolIndex[key] = m;
        out.add(m);
      }
    }
  }

  addAll(ref.watch(trendingRegionalProvider(region)).valueOrNull);
  addAll(ref.watch(popularMoviesRegionalProvider(region)).valueOrNull);
  addAll(ref.watch(popularTvRegionalProvider(region)).valueOrNull);
  addAll(ref.watch(topRatedRegionalProvider(region)).valueOrNull);
  addAll(ref.watch(upcomingRegionalProvider(region)).valueOrNull);
  addAll(ref.watch(regionalNowPlayingProvider(region)).valueOrNull);
  addAll(ref.watch(lazyRegionalProvider(region)).valueOrNull?.items);

  // Top-up only when the pool is thin (bounded, persistently cached).
  if (out.length < 60) {
    try {
      final api = ref.read(tmdbApiProvider);
      final db = await ref.read(localDbProvider.future);
      final json = await fetchTmdbCached(
        db: db,
        key: tmdbCacheKey('discover/movie', {
          'region': region,
          'watch_region': region,
        }),
        ttlHours: tmdbDiscoverTtlHours,
        fetch: () =>
            api.discoverMovies(region: region, watchRegion: region, page: 1),
      );
      addAll(MediaItem.listFrom(json));
    } catch (_) {}
  }
  return out;
});

// ------------------------------------------------------------------
// Sections
// ------------------------------------------------------------------

/// One recommended title with its 0–100 match score and the top
/// contributing signals ("Action • Nolan") for the weightage UI.
class RecoScoredItem {
  RecoScoredItem({required this.item, required this.score, required this.why});

  final MediaItem item;
  final double score;
  final String why;

  Map<String, dynamic> toJson() => {
    'id': item.id,
    'type': item.mediaType,
    'title': item.title,
    'poster': item.posterPath,
    'vote': item.voteAverage,
    'release': item.releaseDate,
    'score': score,
    'why': why,
  };

  static RecoScoredItem fromJson(Map<String, dynamic> e) => RecoScoredItem(
    item: MediaItem(
      id: ((e)['id'] as num?)?.toInt() ?? 0,
      mediaType: (e['type'] ?? 'movie') as String,
      title: (e['title'] ?? '') as String,
      posterPath: e['poster'] as String?,
      voteAverage: ((e['vote'] ?? 0) as num).toDouble(),
      releaseDate: e['release'] as String?,
    ),
    score: ((e['score'] ?? 0) as num).toDouble(),
    why: (e['why'] ?? '') as String,
  );
}

/// One "Because you watched X" shelf: seed title + its ranked shelf.
class BecauseGroup {
  BecauseGroup({required this.seedTitle, required this.items});

  final String seedTitle;
  final List<RecoScoredItem> items;

  Map<String, dynamic> toJson() => {
    'seed': seedTitle,
    'items': [for (final s in items) s.toJson()],
  };

  static BecauseGroup fromJson(Map<String, dynamic> j) => BecauseGroup(
    seedTitle: (j['seed'] ?? '') as String,
    items: [
      for (final e in (j['items'] as List? ?? []))
        RecoScoredItem.fromJson(e as Map<String, dynamic>),
    ],
  );
}

/// Why-labels: top shared signals between seed and candidate.
String whyForSeed(TitleSignals seed, TitleSignals item) {
  final parts = <String>[];
  for (final g in seed.genres.intersection(item.genres).take(2)) {
    final n = tmdbGenreName(g);
    if (n.isNotEmpty) parts.add(n);
  }
  if (seed.creators.intersection(item.creators).isNotEmpty) {
    parts.add('Same director');
  } else if (seed.topCast.intersection(item.topCast).isNotEmpty) {
    parts.add('Shared cast');
  }
  if (parts.isEmpty) parts.add('Similar taste');
  return parts.take(2).join(' • ');
}

/// Why-labels for profile-scored rows: user's top genres present.
String whyForProfile(UserProfile profile, TitleSignals item) {
  final gs = item.genres.toList()
    ..sort(
      (a, b) => (profile.genres[b] ?? 0).compareTo(profile.genres[a] ?? 0),
    );
  final parts = <String>[];
  for (final g in gs.take(2)) {
    final n = tmdbGenreName(g);
    if (n.isNotEmpty) parts.add(n);
  }
  if (parts.isEmpty) parts.add('For you');
  return parts.take(2).join(' • ');
}

class RecoSections {
  RecoSections({
    this.forYou = const [],
    this.becauseGroups = const [],
    this.likedGroups = const [],
    this.newIn = const [],
    this.hiddenGems = const [],
  });

  final List<RecoScoredItem> forYou;
  final List<BecauseGroup> becauseGroups;
  final List<BecauseGroup> likedGroups;
  final List<MediaItem> newIn;
  final List<MediaItem> hiddenGems;

  bool get isEmpty =>
      forYou.isEmpty &&
      becauseGroups.isEmpty &&
      likedGroups.isEmpty &&
      newIn.isEmpty &&
      hiddenGems.isEmpty;

  Map<String, dynamic> toJson() => {
    'forYou': [for (final s in forYou) s.toJson()],
    'becauseGroups': [for (final g in becauseGroups) g.toJson()],
    'likedGroups': [for (final g in likedGroups) g.toJson()],
    'newIn': [for (final m in newIn) _plainJson(m)],
    'hiddenGems': [for (final m in hiddenGems) _plainJson(m)],
  };

  static Map<String, dynamic> _plainJson(MediaItem m) => {
    'id': m.id,
    'type': m.mediaType,
    'title': m.title,
    'poster': m.posterPath,
    'vote': m.voteAverage,
    'release': m.releaseDate,
  };

  static MediaItem _plainFrom(Map<String, dynamic> e) => MediaItem(
    id: ((e['id'] as num?)?.toInt() ?? 0),
    mediaType: (e['type'] ?? 'movie') as String,
    title: (e['title'] ?? '') as String,
    posterPath: e['poster'] as String?,
    voteAverage: ((e['vote'] ?? 0) as num).toDouble(),
    releaseDate: e['release'] as String?,
  );

  factory RecoSections.fromJson(Map<String, dynamic> j) => RecoSections(
    forYou: [
      for (final e in (j['forYou'] as List? ?? []))
        RecoScoredItem.fromJson(e as Map<String, dynamic>),
    ],
    becauseGroups: [
      for (final e in (j['becauseGroups'] as List? ?? []))
        BecauseGroup.fromJson(e as Map<String, dynamic>),
    ],
    likedGroups: [
      for (final e in (j['likedGroups'] as List? ?? []))
        BecauseGroup.fromJson(e as Map<String, dynamic>),
    ],
    newIn: [
      for (final e in (j['newIn'] as List? ?? []))
        _plainFrom(e as Map<String, dynamic>),
    ],
    hiddenGems: [
      for (final e in (j['hiddenGems'] as List? ?? []))
        _plainFrom(e as Map<String, dynamic>),
    ],
  );
}

const _recoTtlHours = 6;

/// Assembled home sections. Country-scoped cache (`reco_{CC}`),
/// stale cache served offline, recompute on library changes.
final recoSectionsProvider = FutureProvider<RecoSections>((ref) async {
  final tick = ref.watch(recoTickProvider);
  final region = await ref.watch(activeRegionProvider.future);
  final db = await ref.watch(localDbProvider.future);
  final cacheKey = 'reco_v4_$region';

  Future<RecoSections?> readCache({required bool allowExpired}) async {
    try {
      final row = await db.recCache(cacheKey);
      if (row == null) return null;
      final expires = (row['expires_at'] as int?) ?? 0;
      final payloadTick = (row['tick'] as int?) ?? -1;
      final fresh = DateTime.now().millisecondsSinceEpoch < expires;
      if (!fresh && !allowExpired) return null;
      if (payloadTick != tick) return null;
      final payload =
          jsonDecode(row['payload'] as String) as Map<String, dynamic>;
      final sections = RecoSections.fromJson(payload);
      return sections.isEmpty ? null : sections;
    } catch (_) {
      return null;
    }
  }

  try {
    final cached = await readCache(allowExpired: false);
    if (cached != null) return cached;
    final fresh = await _computeSections(ref, db, region);
    try {
      await db.setRecCache(
        cacheKey,
        jsonEncode(fresh.toJson()),
        ttlHours: _recoTtlHours,
        tick: tick,
      );
    } catch (_) {}
    return fresh;
  } catch (_) {
    return await readCache(allowExpired: true) ?? RecoSections();
  }
});

Future<RecoSections> _computeSections(
  Ref ref,
  LocalDatabase db,
  String region,
) async {
  const engine = RecommendationEngine();
  final profile = await ref.watch(userProfileProvider.future);
  final pool = await ref.watch(candidatePoolProvider.future);
  final history = await db.history();
  final favorites = await db.favorites();
  final watchlist = await db.watchlist();

  final watched = {
    for (final r in history) '${r['media_type']}:${r['tmdb_id']}',
  };
  final favSet = {
    for (final r in favorites) '${r['media_type']}:${r['tmdb_id']}',
  };
  final listSet = {
    for (final r in watchlist) '${r['media_type']}:${r['tmdb_id']}',
  };

  // Enrich the pool (bounded; cache absorbs repeats).
  final sigs = <String, TitleSignals>{};
  final rankable = pool.where((m) => m.isReleased).take(120).toList();
  for (var i = 0; i < rankable.length; i += 12) {
    final batch = rankable.sublist(i, (i + 12).clamp(0, rankable.length));
    final resolved = await Future.wait(
      batch.map((m) => signalsForItem(ref, m)),
    );
    for (var k = 0; k < batch.length; k++) {
      sigs[_sigKey(batch[k].mediaType, batch[k].id)] = resolved[k];
    }
  }

  int yearsSince(MediaItem m) {
    final y = int.tryParse((m.releaseDate ?? '').split('-').firstOrNull ?? '');
    if (y == null) return 3;
    return (DateTime.now().year - y).clamp(0, 30);
  }

  ScoredCandidate scoreOf(MediaItem m) {
    final s = sigs[_sigKey(m.mediaType, m.id)] ?? signalsFromListItem(m);
    final personal = engine.scoreCandidate(
      profile,
      s,
      behavior: 0,
      interaction: 0,
      mediaType: m.mediaType,
    );
    final regional = engine.regionalScore(
      s,
      inRegionalRelease: true,
      languageMatch: profile.languages.containsKey(s.language),
      regionalGenreFit: _genreFit(profile, s),
      yearsSinceRelease: yearsSince(m).toDouble(),
    );
    final finalScore = engine.blend(personal, regional, profile.interactions);
    return ScoredCandidate(
      id: m.id,
      mediaType: m.mediaType,
      personal: personal,
      regional: regional,
      finalScore: finalScore,
      signals: s,
    );
  }

  final ranked = pool.map(scoreOf).toList()
    ..sort((a, b) => b.finalScore.compareTo(a.finalScore));
  final byKey = {for (final m in pool) _sigKey(m.mediaType, m.id): m};
  List<RecoScoredItem> toScored(List<ScoredCandidate> list, [int take = 15]) =>
      [
        for (final c in list.take(take))
          RecoScoredItem(
            item: byKey[c.key]!,
            score: c.finalScore,
            why: whyForProfile(profile, c.signals),
          ),
      ];

  final claimed = <String>{};
  List<RecoScoredItem> claimScored(
    List<ScoredCandidate> list, [
    int take = 15,
  ]) {
    final fresh = list.where((c) => claimed.add(c.key)).take(take).toList();
    return toScored(fresh, take);
  }

  // 1. Recommended for You (needs a minimum of taste first).
  var forYou = <RecoScoredItem>[];
  if (profile.interactions >= UserProfile.personalThreshold) {
    final filtered = engine.filter(
      ranked,
      watched: watched,
      watchlisted: listSet,
      favorites: favSet,
    );
    forYou = claimScored(engine.diversify(filtered, profile: profile));
  }

  // Seeds: last few watched titles with usable signals (max 3).
  final seeds = <MediaItem>[];
  final seedSig = <String, TitleSignals>{};
  for (final r in history) {
    if (seeds.length >= 3) break;
    final type = (r['media_type'] ?? 'movie') as String;
    final id = (r['tmdb_id'] as int?) ?? 0;
    if (id <= 0) continue;
    final key = _sigKey(type, id);
    if (seedSig.containsKey(key)) continue;
    final s = sigs[key] ?? _signalsCache[key];
    if (s == null || s.genres.isEmpty) continue;
    seeds.add(
      MediaItem(
        id: id,
        mediaType: type,
        title: (r['title'] ?? '') as String,
        posterPath: r['poster_path'] as String?,
      ),
    );
    seedSig[key] = s;
  }

  // 2. Because You Watched X — one shelf per recent seed.
  final becauseGroups = <BecauseGroup>[];
  for (final seed in seeds) {
    final seedSignals = seedSig[_sigKey(seed.mediaType, seed.id)]!;
    final simmed = <ScoredCandidate>[];
    for (final m in pool) {
      if (m.mediaType == seed.mediaType && m.id == seed.id) continue;
      final mKey = _sigKey(m.mediaType, m.id);
      if (claimed.contains(mKey)) continue;
      final s = sigs[mKey] ?? signalsFromListItem(m);
      final sim = engine.contentSimilarity(seedSignals, s);
      final personal = engine.scoreCandidate(
        profile,
        s,
        mediaType: m.mediaType,
      );
      simmed.add(
        ScoredCandidate(
          id: m.id,
          mediaType: m.mediaType,
          personal: personal,
          regional: 0,
          finalScore: sim * 0.65 + personal * 0.35,
          signals: s,
        ),
      );
    }
    simmed.sort((a, b) => b.finalScore.compareTo(a.finalScore));
    final filtered = engine.filter(
      simmed,
      watched: const {}, // keep watched for BTW context
      watchlisted: listSet,
      favorites: favSet,
      excludeWatched: false,
    );
    final items = <RecoScoredItem>[];
    for (final c in engine.diversify(filtered, profile: profile, limit: 10)) {
      if (!claimed.add(c.key)) continue;
      items.add(
        RecoScoredItem(
          item: byKey[c.key]!,
          score: c.finalScore,
          why: whyForSeed(seedSignals, c.signals),
        ),
      );
      if (items.length >= 8) break;
    }
    if (items.length >= 3) {
      becauseGroups.add(BecauseGroup(seedTitle: seed.title, items: items));
    }
  }

  // 3. Because You Liked X — one shelf per liked title (max 3).
  // Unlike pool signals, liked titles are enriched on demand so the
  // shelf appears even for likes that never entered the pool.
  final likedGroups = <BecauseGroup>[];
  if (favorites.isNotEmpty) {
    var examined = 0;
    for (final r in favorites) {
      if (likedGroups.length >= 3 || examined >= 5) break;
      examined++;
      final type = (r['media_type'] ?? 'movie') as String;
      final id = (r['tmdb_id'] as int?) ?? 0;
      if (id <= 0) continue;
      final key = _sigKey(type, id);
      final seedTitle = (r['title'] ?? '') as String;
      if (likedGroups.any((g) => g.seedTitle == seedTitle)) continue;
      TitleSignals? likeSignals = sigs[key] ?? _signalsCache[key];
      likeSignals ??= await signalsForItem(
        ref,
        MediaItem(
          id: id,
          mediaType: type,
          title: seedTitle,
          posterPath: r['poster_path'] as String?,
        ),
      );
      if (likeSignals.genres.isEmpty) continue;
      final simmed = <ScoredCandidate>[];
      for (final m in pool) {
        if (m.mediaType == type && m.id == id) continue;
        final mKey = _sigKey(m.mediaType, m.id);
        if (claimed.contains(mKey)) continue;
        final s = sigs[mKey] ?? signalsFromListItem(m);
        final sim = engine.contentSimilarity(likeSignals, s);
        final personal = engine.scoreCandidate(
          profile,
          s,
          mediaType: m.mediaType,
        );
        simmed.add(
          ScoredCandidate(
            id: m.id,
            mediaType: m.mediaType,
            personal: personal,
            regional: 0,
            finalScore: sim * 0.6 + personal * 0.4,
            signals: s,
          ),
        );
      }
      simmed.sort((a, b) => b.finalScore.compareTo(a.finalScore));
      final filtered = engine.filter(
        simmed,
        watched: const {},
        watchlisted: listSet,
        favorites: favSet,
        excludeWatched: false,
      );
      final items = <RecoScoredItem>[];
      for (final c in engine.diversify(filtered, profile: profile, limit: 10)) {
        if (!claimed.add(c.key)) continue;
        items.add(
          RecoScoredItem(
            item: byKey[c.key]!,
            score: c.finalScore,
            why: whyForSeed(likeSignals, c.signals),
          ),
        );
        if (items.length >= 8) break;
      }
      if (items.length >= 3) {
        likedGroups.add(BecauseGroup(seedTitle: seedTitle, items: items));
      }
    }
  }

  // 4. New in {country}: now-playing + upcoming, released only,
  // freshest first. (Upcoming is unreleased by definition — the home
  // feed never shows it, so it only fills gaps here when dated.)
  final upcoming =
      ref.watch(upcomingRegionalProvider(region)).valueOrNull ?? [];
  final nowPlaying =
      ref.watch(regionalNowPlayingProvider(region)).valueOrNull ?? [];

  final newPool = [
    ...nowPlaying.where((m) => m.isReleased),
    ...upcoming.where((m) => m.isReleased),
  ];
  newPool.sort((a, b) => (b.releaseDate ?? '').compareTo(a.releaseDate ?? ''));
  final newIn = [
    for (final m in newPool)
      if (claimed.add(_sigKey(m.mediaType, m.id))) m,
  ].take(15).toList();

  // 5. Hidden Gems: high vote, outside the mainstream sets.
  final mainstream = {
    for (final m in [
      ...ref.watch(trendingRegionalProvider(region)).valueOrNull ?? [],
      ...ref.watch(popularMoviesRegionalProvider(region)).valueOrNull ?? [],
      ...ref.watch(popularTvRegionalProvider(region)).valueOrNull ?? [],
    ])
      _sigKey(m.mediaType, m.id),
  };
  final topRated =
      ref.watch(topRatedRegionalProvider(region)).valueOrNull ?? [];
  final hiddenGems = [
    for (final m in topRated)
      if (m.isReleased &&
          !mainstream.contains(_sigKey(m.mediaType, m.id)) &&
          m.voteAverage >= 7.0 &&
          claimed.add(_sigKey(m.mediaType, m.id)))
        m,
  ].take(15).toList();

  return RecoSections(
    forYou: forYou.length >= 4 ? forYou : [],
    becauseGroups: becauseGroups,
    likedGroups: likedGroups,
    newIn: newIn.length >= 4 ? newIn : [],
    hiddenGems: hiddenGems.length >= 4 ? hiddenGems : [],
  );
}

double _genreFit(UserProfile profile, TitleSignals s) {
  if (profile.genres.isEmpty || s.genres.isEmpty) return 0.5;
  var sum = 0.0;
  for (final g in s.genres) {
    sum += profile.genres[g] ?? 0;
  }
  return (sum / s.genres.length).clamp(0.0, 1.0);
}

// ------------------------------------------------------------------
// More Like This (detail pages): TMDB pool re-ranked by the engine
// ------------------------------------------------------------------

final moreLikeThisProvider =
    FutureProvider.family<List<MediaItem>, ({String type, int id})>((
      ref,
      arg,
    ) async {
      ref.watch(recoTickProvider);
      const engine = RecommendationEngine();
      final region = await ref.watch(activeRegionProvider.future);
      final profile = await ref.watch(userProfileProvider.future);

      Map<String, dynamic> seedJson;
      try {
        seedJson = arg.type == 'tv'
            ? await ref.watch(tvDetailsProvider(arg.id).future)
            : await ref.watch(movieDetailsProvider(arg.id).future);
      } catch (_) {
        return [];
      }
      final seedSignals = signalsFromDetails(seedJson, arg.type);

      final pool = <MediaItem>[];
      void addAll(List<MediaItem>? items) {
        if (items == null) return;
        for (final m in items) {
          if (m.id > 0 &&
              m.isReleased &&
              !(m.mediaType == arg.type && m.id == arg.id)) {
            pool.add(m);
          }
        }
      }

      addAll(ref.watch(trendingRegionalProvider(region)).valueOrNull);
      addAll(ref.watch(popularMoviesRegionalProvider(region)).valueOrNull);
      addAll(ref.watch(popularTvRegionalProvider(region)).valueOrNull);
      addAll(ref.watch(topRatedRegionalProvider(region)).valueOrNull);
      // Detail JSON already carries TMDB's own similar/recommendations.
      for (final bucket in ['recommendations', 'similar']) {
        for (final e in ((seedJson[bucket]?['results'] as List?) ?? [])) {
          try {
            final m = MediaItem.fromJson({
              ...(e as Map<String, dynamic>),
              'media_type': arg.type,
            });
            if (m.isReleased) pool.add(m);
          } catch (_) {}
        }
      }

      final scored = <ScoredCandidate>[];
      for (final m in pool.take(150)) {
        final s = await signalsForItem(ref, m);
        final sim = engine.contentSimilarity(seedSignals, s);
        final personal = engine.scoreCandidate(
          profile,
          s,
          mediaType: m.mediaType,
        );
        scored.add(
          ScoredCandidate(
            id: m.id,
            mediaType: m.mediaType,
            personal: personal,
            regional: 0,
            finalScore: sim * 0.65 + personal * 0.35,
            signals: s,
          ),
        );
      }
      scored.sort((a, b) => b.finalScore.compareTo(a.finalScore));
      final byKey = {for (final m in pool) _sigKey(m.mediaType, m.id): m};
      final out = <MediaItem>[];
      for (final c in engine.diversify(scored, profile: profile, limit: 12)) {
        final m = byKey[c.key];
        if (m != null && m.isReleased) out.add(m);
      }
      return out;
    });
