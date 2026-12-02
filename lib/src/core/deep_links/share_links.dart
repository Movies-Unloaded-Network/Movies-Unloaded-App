/// PRD §17 share/deep-link helpers (no backend needed).
class ShareLinks {
  static String movie(int id) => 'myapp://movie/$id';
  static String tv(int id) => 'myapp://tv/$id';
  static String episode(int id, int season, int episode) =>
      'myapp://tv/$id/season/$season/episode/$episode';

  /// Parse an incoming myapp:// link into an app route, or null if unknown.
  /// Supports:
  ///  myapp://movie/{id}
  ///  myapp://tv/{id}
  ///  myapp://tv/{id}/season/{s}/episode/{e}
  static String? toRoute(Uri uri) {
    if (uri.scheme != 'myapp') return null;
    final host = uri.host; // movie | tv
    final seg = uri.pathSegments;
    if (host == 'movie' && seg.isNotEmpty) {
      final id = int.tryParse(seg[0]);
      if (id != null) return '/movie/$id';
    } else if (host == 'tv' && seg.isNotEmpty) {
      final id = int.tryParse(seg[0]);
      if (id == null) return null;
      if (seg.length >= 4 && seg[1] == 'season' && seg[3] == 'episode') {
        final s = int.tryParse(seg[2]);
        final e = int.tryParse(seg[4].split('?').first);
        if (s != null && e != null) {
          return '/player?tmdbId=$id&type=tv&season=$s&episode=$e';
        }
      }
      return '/tv/$id';
    }
    return null;
  }
}
