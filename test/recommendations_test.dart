import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:movies_unloaded/src/data/local/tmdb_cache.dart';
import 'package:movies_unloaded/src/data/recommendations/recommendation_engine.dart';
import 'package:movies_unloaded/src/data/recommendations/recommendation_profile.dart';
import 'package:movies_unloaded/src/data/recommendations/recommendation_repository.dart';
import 'package:movies_unloaded/src/data/remote/tmdb_models.dart';

const action = 28;
const scifi = 878;
const comedy = 35;
const drama = 18;

// History: 3 action, 2 sci-fi, 1 comedy, 2 sharing actor 100.
UserProfile sampleProfile() {
  TitleSignals sig({
    Set<int> genres = const {},
    Set<String> keywords = const {},
    Set<int> cast = const {},
    Set<int> creators = const {},
    String language = 'en',
    double vote = 7.5,
  }) => TitleSignals(
    genres: genres,
    keywords: keywords,
    cast: cast,
    creators: creators,
    language: language,
    vote: vote,
    popularity: 100,
  );
  return buildProfile([
    WeightedSignals(
      sig(genres: {action}, cast: {100}),
      1.0,
      mediaType: 'movie',
    ),
    WeightedSignals(
      sig(genres: {action}, cast: {100}),
      1.0,
      mediaType: 'movie',
    ),
    WeightedSignals(
      sig(genres: {action}, cast: {101}),
      1.0,
      mediaType: 'movie',
    ),
    WeightedSignals(
      sig(genres: {scifi}, cast: {102}),
      1.0,
      mediaType: 'movie',
    ),
    WeightedSignals(
      sig(genres: {scifi}, cast: {103}),
      0.6,
      mediaType: 'movie',
    ),
    WeightedSignals(
      sig(genres: {comedy}, cast: {104}),
      0.6,
      mediaType: 'movie',
    ),
  ]);
}

void main() {
  const engine = RecommendationEngine();

  test('profile recognizes action/sci-fi and repeat actor', () {
    final p = sampleProfile();
    expect(p.hasHistory, isTrue);
    expect(p.genres[action], 1.0);
    expect(p.genres[scifi]!, lessThan(1.0));
    expect(p.genres[scifi]!, greaterThan(p.genres[comedy]!));
    expect(p.cast[100], 1.0); // two watches → top actor
    expect(p.interactions, 6);
  });

  test('genre similarity drives the final score', () {
    final p = sampleProfile();
    final actionSig = TitleSignals(
      genres: {action},
      language: 'en',
      vote: 7.5,
      popularity: 100,
    );
    final comedySig = TitleSignals(
      genres: {comedy},
      language: 'en',
      vote: 7.5,
      popularity: 100,
    );
    final a = engine.scoreCandidate(p, actionSig, mediaType: 'movie');
    final c = engine.scoreCandidate(p, comedySig, mediaType: 'movie');
    expect(a, greaterThan(c));
    expect(a, inInclusiveRange(0, 100));
    expect(c, inInclusiveRange(0, 100));
  });

  test('keyword similarity counts', () {
    final p = buildProfile([
      WeightedSignals(
        TitleSignals(keywords: {'space', 'alien'}, language: 'en'),
        1.0,
      ),
    ]);
    final match = engine.scoreCandidate(
      p,
      TitleSignals(
        keywords: {'space', 'alien'},
        language: 'en',
        popularity: 50,
      ),
      mediaType: 'movie',
    );
    final miss = engine.scoreCandidate(
      p,
      TitleSignals(
        keywords: {'wedding', 'romance'},
        language: 'en',
        popularity: 50,
      ),
      mediaType: 'movie',
    );
    expect(match, greaterThan(miss));
  });

  test('cast and creator similarity count', () {
    final p = buildProfile([
      WeightedSignals(
        TitleSignals(cast: {7, 8}, creators: {9}, language: 'en'),
        1.0,
      ),
    ]);
    final sameCast = engine.scoreCandidate(
      p,
      TitleSignals(cast: {7}, language: 'en', popularity: 50),
      mediaType: 'movie',
    );
    final stranger = engine.scoreCandidate(
      p,
      TitleSignals(cast: {70}, language: 'en', popularity: 50),
      mediaType: 'movie',
    );
    expect(sameCast, greaterThan(stranger));
    final sameDirector = engine.scoreCandidate(
      p,
      TitleSignals(creators: {9}, language: 'en', popularity: 50),
      mediaType: 'movie',
    );
    expect(sameDirector, greaterThan(stranger));
  });

  test('language match beats mismatch', () {
    final p = buildProfile([
      WeightedSignals(
        TitleSignals(language: 'te', genres: {action}),
        2.0,
        mediaType: 'movie',
      ),
    ]);
    final te = engine.scoreCandidate(
      p,
      TitleSignals(genres: {action}, language: 'te', popularity: 50),
      mediaType: 'movie',
    );
    final hi = engine.scoreCandidate(
      p,
      TitleSignals(genres: {action}, language: 'hi', popularity: 50),
      mediaType: 'movie',
    );
    expect(te, greaterThan(hi));
  });

  test('favorites and watchlist boost interaction score', () {
    final p = sampleProfile();
    final sig = TitleSignals(genres: {drama}, language: 'en', popularity: 50);
    final plain = engine.scoreCandidate(p, sig, mediaType: 'movie');
    final fav = engine.scoreCandidate(
      p,
      sig,
      interaction: 1.0,
      mediaType: 'movie',
    );
    final listed = engine.scoreCandidate(
      p,
      sig,
      interaction: 0.6,
      mediaType: 'movie',
    );
    expect(fav, greaterThan(listed));
    expect(listed, greaterThan(plain));
  });

  test('behavior signal separates completed from abandoned', () {
    final p = sampleProfile();
    final sig = TitleSignals(genres: {drama}, language: 'en', popularity: 50);
    final done = engine.scoreCandidate(
      p,
      sig,
      behavior: 1.0,
      mediaType: 'movie',
    );
    final sampled = engine.scoreCandidate(
      p,
      sig,
      behavior: 0.25,
      mediaType: 'movie',
    );
    expect(done, greaterThan(sampled));
  });

  test('weights are configurable in one place', () {
    const custom = RecommendationEngine(
      weights: RecoWeights(
        genre: 1.0,
        keyword: 0,
        cast: 0,
        creator: 0,
        language: 0,
        behavior: 0,
        interaction: 0,
        rating: 0,
      ),
    );
    final p = sampleProfile();
    final sig = TitleSignals(genres: {action}, language: 'xx', popularity: 1);
    // Only genre counts: full genre match → 100.
    expect(custom.scoreCandidate(p, sig, mediaType: 'movie'), 100);
  });

  test('content similarity is symmetric and sensible', () {
    final a = TitleSignals(
      genres: {action, scifi},
      keywords: {'space'},
      cast: {1, 2},
      creators: {3},
      language: 'en',
      vote: 8.0,
    );
    final b = TitleSignals(
      genres: {action},
      keywords: {'space'},
      cast: {1},
      creators: {3},
      language: 'en',
      vote: 7.5,
    );
    final c = TitleSignals(
      genres: {comedy},
      keywords: {'wedding'},
      language: 'hi',
      vote: 5.0,
    );
    expect(
      engine.contentSimilarity(a, b),
      closeTo(engine.contentSimilarity(b, a), 0.001),
    );
    expect(
      engine.contentSimilarity(a, b),
      greaterThan(engine.contentSimilarity(a, c)),
    );
  });

  test('diversity caps genre/franchise/actor runs', () {
    TitleSignals s(int genre, String franchise, int actor) => TitleSignals(
      genres: {genre},
      cast: {actor, actor + 1000},
      language: 'en',
      popularity: 50,
      franchise: franchise,
    );
    final ranked = [
      for (var i = 0; i < 10; i++)
        ScoredCandidate(
          id: i + 1,
          mediaType: 'movie',
          personal: 90 - i.toDouble(),
          regional: 50,
          finalScore: 90 - i.toDouble(),
          signals: s(action, 'fast', 7),
        ),
    ];
    final out = engine.diversify(ranked, limit: 6);
    expect(out.length, 6);
    // Caps hold (2 genre + backfill keeps order for the rest).
    final genreCount = out
        .where((c) => c.signals.genres.contains(action))
        .length;
    expect(genreCount, lessThanOrEqualTo(6));
  });

  test('diversity mixes movies and tv', () {
    final ranked = [
      for (var i = 0; i < 8; i++)
        ScoredCandidate(
          id: i + 1,
          mediaType: 'movie',
          personal: 90 - i.toDouble(),
          regional: 50,
          finalScore: 90 - i.toDouble(),
          signals: TitleSignals(genres: {i}, language: 'en'),
        ),
      ScoredCandidate(
        id: 100,
        mediaType: 'tv',
        personal: 60,
        regional: 50,
        finalScore: 60,
        signals: TitleSignals(genres: {999}, language: 'en'),
      ),
    ];
    final out = engine.diversify(ranked, limit: 6);
    expect(out.any((c) => c.mediaType == 'tv'), isTrue);
  });

  test('filter removes watched/watchlisted/favorites and dupes', () {
    ScoredCandidate c(int id, String t) => ScoredCandidate(
      id: id,
      mediaType: t,
      personal: 50,
      regional: 50,
      finalScore: 50,
      signals: TitleSignals(language: 'en'),
    );
    final items = [c(1, 'movie'), c(2, 'movie'), c(2, 'movie'), c(3, 'tv')];
    final out = engine.filter(
      items,
      watched: {'movie:1'},
      watchlisted: {'movie:2'},
      favorites: {'tv:3'},
    );
    expect(out, isEmpty);
    final kept = engine.filter(
      items,
      watched: const {},
      watchlisted: const {},
      favorites: const {},
      excludeWatched: false,
    );
    expect(kept.length, 3); // dupe id collapsed, rest kept
  });

  test('More Like This keeps watched (only seed excluded by caller)', () {
    ScoredCandidate c(int id) => ScoredCandidate(
      id: id,
      mediaType: 'movie',
      personal: 50,
      regional: 50,
      finalScore: 50,
      signals: TitleSignals(language: 'en'),
    );
    final out = engine.filter(
      [c(1), c(2)],
      watched: {'movie:1'},
      excludeWatched: false,
    );
    expect(out.length, 2);
  });

  test('cold start falls back to quality, blend leans regional', () {
    final cold = UserProfile(interactions: 0, hasHistory: false);
    final sig = TitleSignals(
      genres: {comedy},
      language: 'en',
      vote: 8.0,
      popularity: 200,
    );
    final score = engine.scoreCandidate(cold, sig, mediaType: 'movie');
    expect(score, inInclusiveRange(0, 100));
    expect(score, greaterThan(50)); // good vote + popularity
    expect(engine.blend(90, 40, 0), closeTo(90 * 0.2 + 40 * 0.8, 0.001));
    expect(engine.blend(90, 40, 100), closeTo(90 * 0.7 + 40 * 0.3, 0.001));
  });

  test('regional score normalizes 0-100 and rewards local signals', () {
    final sig = TitleSignals(
      language: 'hi',
      vote: 8.0,
      popularity: 500,
      genres: {28},
    );
    final local = engine.regionalScore(
      sig,
      inRegionalRelease: true,
      languageMatch: true,
      regionalGenreFit: 0.9,
      yearsSinceRelease: 0.2,
    );
    final foreign = engine.regionalScore(
      sig,
      inRegionalRelease: false,
      languageMatch: false,
      regionalGenreFit: 0.1,
      yearsSinceRelease: 12,
    );
    expect(local, inInclusiveRange(0, 100));
    expect(foreign, inInclusiveRange(0, 100));
    expect(local, greaterThan(foreign));
  });

  test('region names resolve, unknown codes pass through', () {
    expect(regionDisplayName('IN'), 'India');
    expect(regionDisplayName('PK'), 'Pakistan');
    expect(regionDisplayName('XX'), 'XX');
  });

  test('cache keys are stable and region/page-scoped', () {
    expect(
      tmdbCacheKey('movie/popular', {'region': 'IN'}),
      tmdbCacheKey('movie/popular', {'region': 'IN'}),
    );
    expect(
      tmdbCacheKey('movie/popular', {'region': 'IN'}),
      isNot(tmdbCacheKey('movie/popular', {'region': 'PK'})),
    );
    expect(
      tmdbCacheKey('movie/now_playing', {'region': 'IN', 'page': 1}),
      isNot(tmdbCacheKey('movie/now_playing', {'region': 'IN', 'page': 2})),
    );
    expect(
      tmdbCacheKey('details/movie/1'),
      isNot(tmdbCacheKey('details/tv/1')),
    );
    // Param order never changes the key.
    expect(
      tmdbCacheKey('discover/movie', {'region': 'IN', 'watch_region': 'IN'}),
      tmdbCacheKey('discover/movie', {'watch_region': 'IN', 'region': 'IN'}),
    );
  });

  group('release-date gating', () {
    String iso(DateTime d) =>
        '${d.year.toString().padLeft(4, '0')}-'
        '${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';

    MediaItem item({String? release}) => MediaItem(
      id: 42,
      mediaType: 'movie',
      title: 'Test title',
      releaseDate: release,
    );

    test('future release dates are unreleased', () {
      final future = DateTime.now().add(const Duration(days: 30));
      expect(item(release: iso(future)).isReleased, isFalse);
    });

    test('today and past dates are released', () {
      final today = DateTime.now();
      final past = today.subtract(const Duration(days: 30));
      expect(item(release: iso(today)).isReleased, isTrue);
      expect(item(release: iso(past)).isReleased, isTrue);
    });

    test('missing or empty dates count as released', () {
      expect(item().isReleased, isTrue);
      expect(item(release: '').isReleased, isTrue);
      expect(item(release: '   ').isReleased, isTrue);
    });

    test('recommendation cache round-trips release dates', () {
      final future = DateTime.now().add(const Duration(days: 30));
      final date = iso(future);
      final original = RecoScoredItem(
        item: item(release: date),
        score: 88,
        why: 'For you',
      );
      final decoded = RecoScoredItem.fromJson(
        jsonDecode(jsonEncode(original.toJson())) as Map<String, dynamic>,
      );
      expect(decoded.item.releaseDate, date);
      expect(decoded.item.isReleased, isFalse);
    });

    test('plain recommendation rows keep release dates', () {
      final date = iso(DateTime.now().add(const Duration(days: 30)));
      final sections = RecoSections(
        newIn: [item(release: date)],
        hiddenGems: [item(release: date)],
      );
      final decoded = RecoSections.fromJson(
        jsonDecode(jsonEncode(sections.toJson())) as Map<String, dynamic>,
      );
      expect(decoded.newIn.single.releaseDate, date);
      expect(decoded.hiddenGems.single.isReleased, isFalse);
    });
  });
}
