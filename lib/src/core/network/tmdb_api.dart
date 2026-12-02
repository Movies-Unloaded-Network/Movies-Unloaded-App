import 'package:dio/dio.dart';

/// Thin TMDB wrapper. Only metadata — no streaming URLs here.
class TmdbApi {
  TmdbApi(this._dio);
  final Dio _dio;

  Future<Map<String, dynamic>> trending(
      {String window = 'week', String? region}) async {
    final res = await _dio.get('/trending/all/$window',
        queryParameters: {if (region case final r) 'region': r});
    return res.data as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> popularMovies(
      {int page = 1, String? region}) async {
    final res = await _dio.get('/movie/popular', queryParameters: {
      'page': page,
      if (region case final r) 'region': r,
    });
    return res.data as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> popularTv(
      {int page = 1, String? region}) async {
    final res = await _dio.get('/tv/popular', queryParameters: {
      'page': page,
      if (region case final r) 'region': r,
    });
    return res.data as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> topRatedMovies(
      {int page = 1, String? region}) async {
    final res = await _dio.get('/movie/top_rated', queryParameters: {
      'page': page,
      if (region case final r) 'region': r,
    });
    return res.data as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> upcoming(
      {int page = 1, String? region}) async {
    final res = await _dio.get('/movie/upcoming', queryParameters: {
      'page': page,
      if (region case final r) 'region': r,
    });
    return res.data as Map<String, dynamic>;
  }

  /// Now-playing localized by region — backbone of location recs.
  Future<Map<String, dynamic>> nowPlaying(
      {int page = 1, String region = 'US'}) async {
    final res = await _dio.get('/movie/now_playing',
        queryParameters: {'page': page, 'region': region});
    return res.data as Map<String, dynamic>;
  }

  /// Region-aware trending (day window for freshness).
  Future<Map<String, dynamic>> trendingByRegion(
      {String region = 'US'}) async {
    final res = await _dio.get('/trending/all/day',
        queryParameters: {'region': region});
    return res.data as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> searchMulti(String query, {int page = 1}) async {
    final res = await _dio.get(
      '/search/multi',
      queryParameters: {'query': query, 'page': page, 'include_adult': false},
    );
    return res.data as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> movieDetails(int id) async {
    final res = await _dio.get(
      '/movie/$id',
      queryParameters: {
        'append_to_response': 'credits,videos,similar,recommendations,keywords'
      },
    );
    return res.data as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> tvDetails(int id) async {
    final res = await _dio.get(
      '/tv/$id',
      queryParameters: {
        'append_to_response': 'credits,videos,similar,recommendations,keywords'
      },
    );
    return res.data as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> seasonDetails(
    int tvId,
    int season,
  ) async {
    final res = await _dio.get('/tv/$tvId/season/$season');
    return res.data as Map<String, dynamic>;
  }

  /// Region-aware discovery. `region` localizes release data,
  /// `watchRegion` filters by streaming availability in that country.
  /// Used only to top up the recommendation pool when local rows run
  /// thin — home rows keep using the existing list endpoints.
  Future<Map<String, dynamic>> discoverMovies({
    String? region,
    String? watchRegion,
    int page = 1,
    String sortBy = 'popularity.desc',
    String? withGenres,
    String? withOriginalLanguage,
  }) async {
    final res = await _dio.get('/discover/movie', queryParameters: {
      'page': page,
      'sort_by': sortBy,
      'include_adult': false,
      if (region case final r) 'region': r,
      if (watchRegion case final w) 'watch_region': w,
      if (withGenres case final g) 'with_genres': g,
      if (withOriginalLanguage case final l) 'with_original_language': l,
    });
    return res.data as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> discoverTv({
    String? watchRegion,
    int page = 1,
    String sortBy = 'popularity.desc',
  }) async {
    final res = await _dio.get('/discover/tv', queryParameters: {
      'page': page,
      'sort_by': sortBy,
      'include_adult': false,
      if (watchRegion case final w) 'watch_region': w,
    });
    return res.data as Map<String, dynamic>;
  }
}
