// Minimal TMDB models without codegen (Phase 1).
class MediaItem {
  MediaItem({
    required this.id,
    required this.mediaType,
    required this.title,
    this.posterPath,
    this.backdropPath,
    this.overview = '',
    this.voteAverage = 0,
    this.releaseDate,
    this.genreIds = const [],
    this.popularity = 0,
    this.originalLanguage = '',
  });

  final int id;
  final String mediaType; // movie | tv | person
  final String title;
  final String? posterPath;
  final String? backdropPath;
  final String overview;
  final double voteAverage;
  final String? releaseDate;
  final List<int> genreIds;

  /// TMDB popularity (list endpoints include it). 0 when unknown.
  final double popularity;

  /// ISO-639-1 (list endpoints include it). '' when unknown.
  final String originalLanguage;

  /// True when the title is already out (or its date is unknown).
  /// [releaseDate] carries `first_air_date` for TV.
  bool get isReleased {
    final raw = releaseDate?.trim();
    if (raw == null || raw.isEmpty) return true;
    final date = raw.length >= 10 ? raw.substring(0, 10) : raw;
    final now = DateTime.now();
    final today =
        '${now.year.toString().padLeft(4, '0')}-'
        '${now.month.toString().padLeft(2, '0')}-'
        '${now.day.toString().padLeft(2, '0')}';
    return date.compareTo(today) <= 0;
  }

  factory MediaItem.fromJson(Map<String, dynamic> j) {
    final type =
        (j['media_type'] ?? (j['name'] != null ? 'tv' : 'movie')) as String;
    return MediaItem(
      id: (j['id'] as num).toInt(),
      mediaType: type,
      title: (j['title'] ?? j['name'] ?? 'Untitled') as String,
      posterPath: j['poster_path'] as String?,
      backdropPath: j['backdrop_path'] as String?,
      overview: (j['overview'] ?? '') as String,
      voteAverage: ((j['vote_average'] ?? 0) as num).toDouble(),
      releaseDate: (j['release_date'] ?? j['first_air_date']) as String?,
      genreIds: ((j['genre_ids'] as List?) ?? [])
          .map((e) => (e as num).toInt())
          .toList(),
      popularity: ((j['popularity'] ?? 0) as num).toDouble(),
      originalLanguage: (j['original_language'] ?? '') as String,
    );
  }

  static List<MediaItem> listFrom(dynamic json) {
    final results = (json as Map<String, dynamic>)['results'] as List? ?? [];
    return results
        .map((e) => MediaItem.fromJson(e as Map<String, dynamic>))
        .where((e) => e.mediaType == 'movie' || e.mediaType == 'tv')
        .toList();
  }
}

class VideoItem {
  VideoItem({required this.key, required this.site, required this.type});
  final String key;
  final String site;
  final String type;
  factory VideoItem.fromJson(Map<String, dynamic> j) => VideoItem(
    key: (j['key'] ?? '') as String,
    site: (j['site'] ?? '') as String,
    type: (j['type'] ?? '') as String,
  );
}

class EpisodeItem {
  EpisodeItem({
    required this.id,
    required this.episodeNumber,
    required this.seasonNumber,
    required this.name,
    this.overview = '',
    this.stillPath,
    this.runtime,
  });
  final int id;
  final int episodeNumber;
  final int seasonNumber;
  final String name;
  final String overview;
  final String? stillPath;
  final int? runtime;

  factory EpisodeItem.fromJson(Map<String, dynamic> j) => EpisodeItem(
    id: (j['id'] as num).toInt(),
    episodeNumber: (j['episode_number'] as num).toInt(),
    seasonNumber: (j['season_number'] as num?)?.toInt() ?? 0,
    name: (j['name'] ?? '') as String,
    overview: (j['overview'] ?? '') as String,
    stillPath: j['still_path'] as String?,
    runtime: (j['runtime'] as num?)?.toInt(),
  );
}

/// TMDB genre id → display name (movie + TV dictionaries merged).
const tmdbGenreNames = <int, String>{
  28: 'Action',
  12: 'Adventure',
  16: 'Animation',
  35: 'Comedy',
  80: 'Crime',
  99: 'Documentary',
  18: 'Drama',
  10751: 'Family',
  14: 'Fantasy',
  36: 'History',
  27: 'Horror',
  10402: 'Music',
  9648: 'Mystery',
  10749: 'Romance',
  878: 'Sci-Fi',
  10770: 'TV Movie',
  53: 'Thriller',
  10752: 'War',
  37: 'Western',
  10759: 'Action & Adventure',
  10762: 'Kids',
  10763: 'News',
  10764: 'Reality',
  10765: 'Sci-Fi & Fantasy',
  10766: 'Soap',
  10767: 'Talk',
  10768: 'War & Politics',
};

String tmdbGenreName(int id) => tmdbGenreNames[id] ?? '';

/// ISO-639-1 → display name for the languages this catalog sees most.
const tmdbLanguageNames = <String, String>{
  'en': 'English',
  'hi': 'Hindi',
  'te': 'Telugu',
  'ta': 'Tamil',
  'ml': 'Malayalam',
  'kn': 'Kannada',
  'bn': 'Bengali',
  'mr': 'Marathi',
  'pa': 'Punjabi',
  'ur': 'Urdu',
  'es': 'Spanish',
  'fr': 'French',
  'de': 'German',
  'ja': 'Japanese',
  'ko': 'Korean',
  'zh': 'Chinese',
  'ar': 'Arabic',
  'tr': 'Turkish',
  'it': 'Italian',
  'pt': 'Portuguese',
  'ru': 'Russian',
};

String tmdbLanguageName(String code) =>
    tmdbLanguageNames[code.toLowerCase()] ?? code.toUpperCase();

/// Minutes → "2h 38m" / "45m" label.
String runtimeLabel(int? minutes) {
  if (minutes == null || minutes <= 0) return '';
  final h = minutes ~/ 60;
  final m = minutes % 60;
  return h > 0 ? '${h}h ${m}m' : '${m}m';
}
