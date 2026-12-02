import 'recommendation_profile.dart';

/// ALL weights live here. Change the numbers, keep the sum at 1.0.
/// Final scores are always normalized to 0–100.
class RecoWeights {
  const RecoWeights({
    this.genre = 0.30,
    this.keyword = 0.20,
    this.cast = 0.15,
    this.creator = 0.10,
    this.language = 0.05,
    this.behavior = 0.10,
    this.interaction = 0.05,
    this.rating = 0.05,
  });

  final double genre;
  final double keyword;
  final double cast;
  final double creator;
  final double language;
  final double behavior;
  final double interaction;
  final double rating;

  static const defaults = RecoWeights();

  /// Legend shown under "Recommended for You" (matches the numbers above).
  static const label =
      'Genre 30 • Keywords 20 • Cast 15 • Director 10 • Watch 10';
}

/// Weights for title-vs-title similarity (More Like This,
/// Because You Watched). Sums to 1.0.
class SimilarityWeights {
  const SimilarityWeights({
    this.genre = 0.35,
    this.keyword = 0.25,
    this.cast = 0.15,
    this.creator = 0.10,
    this.language = 0.05,
    this.rating = 0.10,
  });

  final double genre;
  final double keyword;
  final double cast;
  final double creator;
  final double language;
  final double rating;

  static const defaults = SimilarityWeights();

  /// Legend shown under "Because you watched" rows.
  static const label = 'Genre 35 • Keywords 25 • Cast 15 • Director 10';
}

/// Weights for the regional score. Sums to 1.0. This is a blend of
/// TMDB regional signals — NOT measured per-country viewership.
class RegionalWeights {
  const RegionalWeights({
    this.popularity = 0.35,
    this.regionalRelease = 0.20,
    this.language = 0.15,
    this.genre = 0.10,
    this.freshness = 0.10,
    this.vote = 0.10,
  });

  final double popularity;
  final double regionalRelease;
  final double language;
  final double genre;
  final double freshness;
  final double vote;

  static const defaults = RegionalWeights();
}

/// One scored candidate. 0–100, higher is better.
class ScoredCandidate {
  ScoredCandidate({
    required this.id,
    required this.mediaType,
    required this.personal,
    required this.regional,
    required this.finalScore,
    required this.signals,
  });

  final int id;
  final String mediaType;
  final double personal;
  final double regional;
  final double finalScore;
  final TitleSignals signals;

  String get key => '$mediaType:$id';
}

class RecommendationEngine {
  const RecommendationEngine({
    this.weights = RecoWeights.defaults,
    this.similarity = SimilarityWeights.defaults,
    this.regional = RegionalWeights.defaults,
  });

  final RecoWeights weights;
  final SimilarityWeights similarity;
  final RegionalWeights regional;

  /// Full personal score 0–100 for one candidate.
  ///
  /// [behavior] is the watch-behavior signal 0..1 (completion ratio
  /// mapped: >0.8 → 1.0, 0.4–0.8 → 0.6, 0.1–0.4 → 0.25, else 0).
  /// [interaction] is 1.0 for favorites, 0.6 for watchlist, else 0.
  double scoreCandidate(
    UserProfile profile,
    TitleSignals signals, {
    double behavior = 0,
    double interaction = 0,
    String mediaType = '',
  }) {
    if (!profile.hasHistory) {
      // Cold: fall back to raw quality so nothing renders empty.
      return (signals.voteNorm * 0.6 + signals.popularityNorm * 0.4) * 100;
    }
    final genre = _featureScore(profile.genres, signals.genres);
    final keyword = _featureScore(profile.keywords, signals.keywords);
    final cast = _featureScore(profile.cast, signals.topCast);
    final creator = _featureScore(profile.creators, signals.creators);
    final language = signals.language.isEmpty
        ? 0.5
        : (profile.languages[signals.language] ?? 0.1);
    final rating = profile.avgVote > 0
        ? 1 - ((signals.vote - profile.avgVote).abs() / 10)
        : signals.voteNorm;
    final mediaBoost = _mediaTypeBoost(profile, mediaType);

    final total =
        genre * weights.genre +
        keyword * weights.keyword +
        cast * weights.cast +
        creator * weights.creator +
        language.clamp(0.0, 1.0) * weights.language +
        behavior.clamp(0.0, 1.0) * weights.behavior +
        interaction.clamp(0.0, 1.0) * weights.interaction +
        rating.clamp(0.0, 1.0) * weights.rating;
    return (total * 100 + mediaBoost).clamp(0.0, 100.0);
  }

  /// Title-vs-title similarity 0–100 (symmetric).
  double contentSimilarity(TitleSignals a, TitleSignals b) {
    final genre = _setScore(a.genres, b.genres);
    final keyword = _setScore(a.keywords, b.keywords);
    final cast = _setScore(a.topCast, b.topCast);
    final creator = _setScore(a.creators, b.creators);
    final language = (a.language.isNotEmpty && a.language == b.language)
        ? 1.0
        : (a.language.isEmpty || b.language.isEmpty ? 0.5 : 0.0);
    final rating = 1 - ((a.vote - b.vote).abs() / 10);
    final total =
        genre * similarity.genre +
        keyword * similarity.keyword +
        cast * similarity.cast +
        creator * similarity.creator +
        language * similarity.language +
        rating.clamp(0.0, 1.0) * similarity.rating;
    return (total * 100).clamp(0.0, 100.0);
  }

  /// Regional score 0–100 from TMDB regional signals.
  ///
  /// [inRegionalRelease] — title surfaced by a region-aware endpoint
  /// (now-playing / regional trending) for the user's country.
  /// [languageMatch] — title language matches a regional language.
  /// [regionalGenreFit] — 0..1 fit against regional genre taste.
  /// [yearsSinceRelease] — drives freshness (0 = brand new).
  double regionalScore(
    TitleSignals signals, {
    bool inRegionalRelease = false,
    bool languageMatch = false,
    double regionalGenreFit = 0.5,
    double? yearsSinceRelease,
  }) {
    final freshness = yearsSinceRelease == null
        ? 0.5
        : (1 / (1 + yearsSinceRelease)).clamp(0.0, 1.0);
    final total =
        signals.popularityNorm * regional.popularity +
        (inRegionalRelease ? 1.0 : 0.3) * regional.regionalRelease +
        (languageMatch ? 1.0 : 0.4) * regional.language +
        regionalGenreFit.clamp(0.0, 1.0) * regional.genre +
        freshness * regional.freshness +
        signals.voteNorm * regional.vote;
    return (total * 100).clamp(0.0, 100.0);
  }

  /// Adaptive personal/regional blend. New users lean regional (0.2/0.8),
  /// established users lean personal (0.7/0.3).
  double blend(double personal, double regionalScore, int historyCount) {
    final t = (historyCount / UserProfile.coldStartThreshold).clamp(0.0, 1.0);
    final pw = 0.2 + (0.7 - 0.2) * t;
    return personal * pw + regionalScore * (1 - pw);
  }

  /// Diversity pass over a score-sorted list. Caps same-genre runs,
  /// same-franchise runs and actor-heavy repeats; guarantees a
  /// movie/tv mix when both exist; stable for the rest.
  List<ScoredCandidate> diversify(
    List<ScoredCandidate> ranked, {
    UserProfile? profile,
    int maxPerGenre = 2,
    int maxPerFranchise = 2,
    int maxPerActor = 3,
    int limit = 20,
  }) {
    final picked = <ScoredCandidate>[];
    final deferred = <ScoredCandidate>[];
    final genreRuns = <int, int>{};
    final franchiseRuns = <String, int>{};
    final actorRuns = <int, int>{};
    var movies = 0;
    var tv = 0;

    for (final c in ranked) {
      // Representative genre = the title genre the user likes most
      // (falls back to the first genre id when no profile).
      var topGenre = -1;
      var topW = -1.0;
      for (final g in c.signals.genres) {
        final w = profile?.genres[g] ?? 0;
        if (w > topW) {
          topW = w;
          topGenre = g;
        }
      }
      final gCount = genreRuns[topGenre] ?? 0;
      final fCount = c.signals.franchise == null
          ? 0
          : (franchiseRuns[c.signals.franchise] ?? 0);
      var actorHit = false;
      for (final a in c.signals.topCast) {
        if ((actorRuns[a] ?? 0) >= maxPerActor) {
          actorHit = true;
          break;
        }
      }
      final excellent = c.finalScore >= 85;
      if (!excellent &&
          (gCount >= maxPerGenre || fCount >= maxPerFranchise || actorHit)) {
        deferred.add(c);
        continue;
      }
      picked.add(c);
      genreRuns[topGenre] = gCount + 1;
      if (c.signals.franchise != null) {
        franchiseRuns[c.signals.franchise!] = fCount + 1;
      }
      for (final a in c.signals.topCast) {
        actorRuns[a] = (actorRuns[a] ?? 0) + 1;
      }
      if (c.mediaType == 'tv') {
        tv++;
      } else {
        movies++;
      }
      if (picked.length >= limit) break;
    }

    // Backfill with deferred (still score-ordered) up to the limit.
    for (final c in deferred) {
      if (picked.length >= limit) break;
      picked.add(c);
      if (c.mediaType == 'tv') {
        tv++;
      } else {
        movies++;
      }
    }

    // Media-type mix: if one side is <20% but exists in the ranked
    // pool, swap the lowest picks for the best missing-type items.
    final total = picked.length;
    if (total >= 5) {
      final minorityTv = tv < total * 0.2;
      final minorityMovie = movies < total * 0.2;
      if (minorityTv || minorityMovie) {
        final want = minorityTv ? 'tv' : 'movie';
        final pickedKeys = picked.map((e) => e.key).toSet();
        final spares = ranked
            .where((e) => e.mediaType == want && !pickedKeys.contains(e.key))
            .take(3)
            .toList();
        for (final spare in spares) {
          if (picked.length < 5) break;
          final idx = picked.lastIndexWhere((e) => e.mediaType != want);
          if (idx < 0) break;
          picked[idx] = spare;
        }
      }
    }
    return picked;
  }

  /// Section filtering. Watched/watchlist/favorites are excluded from
  /// general lists; "Because You Watched" / "More Like This" keep
  /// watched items (only the seed itself is dropped by the caller).
  List<ScoredCandidate> filter(
    List<ScoredCandidate> items, {
    Set<String> watched = const {},
    Set<String> watchlisted = const {},
    Set<String> favorites = const {},
    bool excludeWatched = true,
    bool excludeWatchlisted = true,
    bool excludeFavorites = true,
    String? mediaType,
  }) {
    final seen = <String>{};
    final out = <ScoredCandidate>[];
    for (final c in items) {
      if (c.id <= 0) continue;
      if (mediaType != null && c.mediaType != mediaType) continue;
      if (!seen.add(c.key)) continue; // dedupe
      if (excludeWatched && watched.contains(c.key)) continue;
      if (excludeWatchlisted && watchlisted.contains(c.key)) continue;
      if (excludeFavorites && favorites.contains(c.key)) continue;
      out.add(c);
    }
    return out;
  }

  // --- internals ---

  /// Profile-weighted feature score: how much of the title's feature set
  /// the user cares about, normalized by feature count. Neutral 0.5 when
  /// either side is empty (cold / metadata gaps).
  double _featureScore<T>(Map<T, double> prefs, Set<T> features) {
    if (prefs.isEmpty || features.isEmpty) return 0.5;
    var sum = 0.0;
    for (final f in features) {
      sum += prefs[f] ?? 0;
    }
    return (sum / features.length).clamp(0.0, 1.0);
  }

  /// Symmetric set overlap 0..1 (Dice). Empty/empty → 0.5 neutral.
  double _setScore<T>(Set<T> a, Set<T> b) {
    if (a.isEmpty && b.isEmpty) return 0.5;
    if (a.isEmpty || b.isEmpty) return 0.0;
    var inter = 0;
    final small = a.length < b.length ? a : b;
    final big = identical(small, a) ? b : a;
    for (final e in small) {
      if (big.contains(e)) inter++;
    }
    return (2 * inter / (a.length + b.length)).clamp(0.0, 1.0);
  }

  /// Small nudge (±2 pts) toward the user's movie/tv lean.
  double _mediaTypeBoost(UserProfile profile, String mediaType) {
    if (profile.mediaTypes.isEmpty || mediaType.isEmpty) return 0;
    return ((profile.mediaTypes[mediaType] ?? 0.5) - 0.5) * 4;
  }
}

/// ISO country → display name for section titles and Settings.
const regionNames = <String, String>{
  'IN': 'India',
  'PK': 'Pakistan',
  'US': 'United States',
  'GB': 'United Kingdom',
  'BD': 'Bangladesh',
  'AE': 'UAE',
  'SA': 'Saudi Arabia',
  'QA': 'Qatar',
  'NP': 'Nepal',
  'LK': 'Sri Lanka',
  'CA': 'Canada',
  'AU': 'Australia',
  'DE': 'Germany',
  'FR': 'France',
  'JP': 'Japan',
};

/// Country picker entries: (code, name). 'AUTO' resolves via device.
const supportedRegions = <List<String>>[
  ['AUTO', 'Auto (device)'],
  ['IN', 'India'],
  ['PK', 'Pakistan'],
  ['BD', 'Bangladesh'],
  ['NP', 'Nepal'],
  ['LK', 'Sri Lanka'],
  ['AE', 'UAE'],
  ['SA', 'Saudi Arabia'],
  ['QA', 'Qatar'],
  ['US', 'United States'],
  ['GB', 'United Kingdom'],
  ['CA', 'Canada'],
  ['AU', 'Australia'],
  ['DE', 'Germany'],
  ['FR', 'France'],
  ['JP', 'Japan'],
];

String regionDisplayName(String code) =>
    regionNames[code.toUpperCase()] ?? code.toUpperCase();

/// Flag emoji per region for the Settings picker.
String regionFlag(String code) => switch (code.toUpperCase()) {
  'IN' => '🇮🇳',
  'PK' => '🇵🇰',
  'BD' => '🇧🇩',
  'NP' => '🇳🇵',
  'LK' => '🇱🇰',
  'AE' => '🇦🇪',
  'SA' => '🇸🇦',
  'QA' => '🇶🇦',
  'US' => '🇺🇸',
  'GB' => '🇬🇧',
  'CA' => '🇨🇦',
  'AU' => '🇦🇺',
  'DE' => '🇩🇪',
  'FR' => '🇫🇷',
  'JP' => '🇯🇵',
  _ => '🌐',
};
