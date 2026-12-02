import 'dart:math' as math;

/// Local taste profile. Pure Dart — no Flutter imports so the engine
/// stays unit-testable. Built from on-device activity only; nothing
/// leaves the device.
class TitleSignals {
  TitleSignals({
    this.genres = const {},
    this.keywords = const {},
    this.cast = const {},
    this.creators = const {},
    this.language = '',
    this.vote = 0,
    this.popularity = 0,
    this.year,
    this.franchise,
  });

  /// TMDB genre ids.
  final Set<int> genres;

  /// Keyword slugs / names, lowercased.
  final Set<String> keywords;

  /// TMDB person ids (top-billed cast).
  final Set<int> cast;

  /// Director (movie) / created-by + showrunner (tv) person ids.
  final Set<int> creators;

  /// ISO-639-1, e.g. 'en', 'hi', 'te'.
  final String language;

  /// TMDB vote_average 0..10.
  final double vote;

  /// TMDB popularity (raw, unbounded).
  final double popularity;

  final int? year;

  /// `belongs_to_collection` id as string, or null.
  final String? franchise;

  /// First few cast ids — the faces that drive actor-heavy diversity caps.
  Set<int> get topCast => cast.take(5).toSet();

  /// Log-scaled popularity in 0..1 (TMDB popularity runs ~0..1000+).
  double get popularityNorm {
    if (popularity <= 0) return 0;
    final v = math.log(1 + popularity) / math.ln10 / 3;
    return v.clamp(0.0, 1.0);
  }

  /// Vote scaled 0..1.
  double get voteNorm => (vote / 10).clamp(0.0, 1.0);
}

/// One interacted title with its learned strength.
class WeightedSignals {
  WeightedSignals(this.signals, this.weight, {this.mediaType = ''});
  final TitleSignals signals;

  /// Interaction strength: completed 1.0, partial 0.6/0.25,
  /// favorite adds +1.5, watchlist adds +0.6, repeats scale up.
  final double weight;

  /// 'movie' | 'tv' — feeds the movie-vs-tv preference.
  final String mediaType;
}

/// Aggregated on-device taste. All maps are max-normalized (top = 1.0)
/// so the dominant taste always scores full marks.
class UserProfile {
  UserProfile({
    this.genres = const {},
    this.keywords = const {},
    this.cast = const {},
    this.creators = const {},
    this.languages = const {},
    this.mediaTypes = const {},
    this.interactions = 0,
    this.completedCount = 0,
    this.avgVote = 0,
    this.hasHistory = false,
  });

  final Map<int, double> genres;
  final Map<String, double> keywords;
  final Map<int, double> cast;
  final Map<int, double> creators;
  final Map<String, double> languages;
  final Map<String, double> mediaTypes;

  /// Total weighted interactions the profile was built from.
  final int interactions;

  /// Titles watched past 80%.
  final int completedCount;

  /// Mean TMDB vote of interacted titles (0 when empty).
  final double avgVote;

  final bool hasHistory;

  /// Cold start: fewer than this many interactions → regional-first mix.
  static const coldStartThreshold = 12;

  /// Minimum interactions before "Recommended for You" goes personal-first.
  static const personalThreshold = 5;

  bool get isCold => interactions < coldStartThreshold;
}

/// Builds a [UserProfile] from weighted title signals.
/// Re-run whenever history / favorites / watchlist change — the caller
/// (repository) owns invalidation; this function is pure.
UserProfile buildProfile(List<WeightedSignals> items) {
  final genres = <int, double>{};
  final keywords = <String, double>{};
  final cast = <int, double>{};
  final creators = <int, double>{};
  final languages = <String, double>{};
  final mediaTypes = <String, double>{};
  var voteSum = 0.0;
  var voteN = 0;
  var completed = 0;

  for (final item in items) {
    final s = item.signals;
    final w = item.weight;
    if (w <= 0) continue; // abandoned titles teach nothing
    for (final g in s.genres) {
      genres[g] = (genres[g] ?? 0) + w;
    }
    for (final k in s.keywords) {
      keywords[k] = (keywords[k] ?? 0) + w;
    }
    for (final c in s.topCast) {
      cast[c] = (cast[c] ?? 0) + w;
    }
    for (final c in s.creators) {
      creators[c] = (creators[c] ?? 0) + w;
    }
    if (s.language.isNotEmpty) {
      languages[s.language] = (languages[s.language] ?? 0) + w;
    }
    if (item.mediaType.isNotEmpty) {
      mediaTypes[item.mediaType] =
          (mediaTypes[item.mediaType] ?? 0) + w;
    }
    if (s.vote > 0) {
      voteSum += s.vote * w;
      voteN++;
    }
    if (w >= 1.0) completed++;
  }

  int interactions = items.where((e) => e.weight > 0).length;

  return UserProfile(
    genres: _maxNormInt(genres),
    keywords: _maxNormString(keywords),
    cast: _maxNormInt(cast),
    creators: _maxNormInt(creators),
    languages: _maxNormString(languages),
    mediaTypes: _maxNormString(mediaTypes),
    interactions: interactions,
    completedCount: completed,
    avgVote: voteN == 0 ? 0 : voteSum / voteN,
    hasHistory: interactions > 0,
  );
}

Map<int, double> _maxNormInt(Map<int, double> m) {
  if (m.isEmpty) return const {};
  var max = 0.0;
  for (final v in m.values) {
    if (v > max) max = v;
  }
  if (max <= 0) return const {};
  return {for (final e in m.entries) e.key: e.value / max};
}

Map<String, double> _maxNormString(Map<String, double> m) {
  if (m.isEmpty) return const {};
  var max = 0.0;
  for (final v in m.values) {
    if (v > max) max = v;
  }
  if (max <= 0) return const {};
  return {for (final e in m.entries) e.key: e.value / max};
}
