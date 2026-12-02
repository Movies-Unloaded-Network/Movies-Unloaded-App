/// Pluggable streaming source abstraction.
///
/// Embed providers supply iframe URLs per their public docs.
/// The player loads them in a WebView — no scraping, no DRM bypass.
abstract class StreamingSource {
  String get id;
  String get displayName;
  Future<List<PlayableStream>> resolve({
    required int tmdbId,
    required String mediaType,
    int? season,
    int? episode,
    bool autoNext = true,
  });
}

class PlayableStream {
  PlayableStream({
    required this.label,
    required this.url,
    this.headers = const {},
    this.isEmbed = true,
  });
  final String label;
  final Uri url;
  final Map<String, String> headers;

  /// True for iframe-embed providers (loaded in WebView).
  /// False for direct file/HLS URLs (loaded in video_player).
  final bool isEmbed;
}

/// CineSrc — https://cinesrc.st/docs
/// Movie: https://cinesrc.st/embed/movie/{tmdbId}
/// TV:    https://cinesrc.st/embed/tv/{tmdbId}?s={season}&e={episode}
/// Params: autoplay, muted, color (%23-encoded), controls, autonext,
/// autoskip, quality, t (start seconds). Events/commands via postMessage.
class CineSrcSource implements StreamingSource {
  CineSrcSource({
    this.autoplay = true,
    this.muted = false,
    this.color = 'e50914',
    this.autoNext = true,
    this.autoSkipIntro = false,
    this.quality,
    this.slot = 5,
  });

  final bool autoplay;
  final bool muted;
  final String color;
  final bool autoNext;
  final bool autoSkipIntro;
  final String? quality;

  /// Position label (1-based). CineSrc sits last.
  final int slot;

  @override
  String get id => 'cinesrc';

  @override
  String get displayName => 'Server $slot • HD';

  @override
  Future<List<PlayableStream>> resolve({
    required int tmdbId,
    required String mediaType,
    int? season,
    int? episode,
    bool autoNext = true,
  }) async {
    final q = <String, String>{
      'autoplay': autoplay.toString(),
      'muted': muted.toString(),
      'color': '%23$color',
      'autonext': autoNext.toString(),
      'autoskip': autoSkipIntro.toString(),
      if (quality != null) 'quality': quality as String,
    };
    final qs = q.entries.map((e) => '${e.key}=${e.value}').join('&');
    late final Uri url;
    if (mediaType == 'tv') {
      final s = season ?? 1;
      final e = episode ?? 1;
      url = Uri.parse('https://cinesrc.st/embed/tv/$tmdbId?s=$s&e=$e&$qs');
    } else {
      url = Uri.parse('https://cinesrc.st/embed/movie/$tmdbId?$qs');
    }
    return [PlayableStream(label: displayName, url: url)];
  }
}

/// Viduki — https://www.viduki.net/
/// API 1 Multi Server, API 2 Multi Language, API 3 Multi Embeds,
/// API 4 Premium Embeds.
/// Movie: https://viduki.net/{api}/movie/{tmdbId}?color={hex}
/// TV:    https://viduki.net/{api}/tv/{tmdbId}/{season}/{episode}?color={hex}
/// Fallback: listens for `viduki:all-servers-failed` postMessage to
/// auto-switch API. Progress via `MEDIA_DATA` postMessage.
class VidukiSource implements StreamingSource {
  VidukiSource({this.api = 1, this.color = 'e50914', this.slot = 2});

  /// 1 = Multi Server, 2 = Multi Language, 3 = Multi Embeds, 4 = Premium.
  final int api;
  final String color;

  /// Position label (1-based), independent of the API number.
  final int slot;

  @override
  String get id => 'viduki-$api';

  @override
  String get displayName =>
      'Server $slot • ${['Multi', 'Language', 'Embeds', 'Premium'][api - 1]}';

  @override
  Future<List<PlayableStream>> resolve({
    required int tmdbId,
    required String mediaType,
    int? season,
    int? episode,
    bool autoNext = true,
  }) async {
    assert(api >= 1 && api <= 4, 'Viduki api must be 1-4');
    late final Uri url;
    if (mediaType == 'tv') {
      final s = season ?? 1;
      final e = episode ?? 1;
      url = Uri.parse('https://viduki.net/$api/tv/$tmdbId/$s/$e?color=$color');
    } else {
      url = Uri.parse('https://viduki.net/$api/movie/$tmdbId?color=$color');
    }
    return [PlayableStream(label: displayName, url: url)];
  }
}

/// VidSrc — https://vidsrc.sh/vidsrc/docs/ (vidsrc.sh origin currently
/// Cloudflare-504s, so Server 6 points at the healthy vidsrc.me mirror:
/// identical API, verified 200s on /info + /embed.)
/// Movie: https://vidsrc.sh/embed/movie/{tmdbId}
/// TV:    https://vidsrc.sh/embed/tv/{tmdbId}/{season}/{episode}
/// Accepts numeric TMDB IDs directly (no IMDB lookup needed).
/// Params are 0/1 (not true/false): autoplay, autonext, ds_lang.
/// The player posts PLAYER_EVENT {playing|paused|completed|seeked}
/// + progress/duration to the parent window — the app bridges
/// `completed` into exact auto-advance (see native bridge).
/// autonext is forced 0: embed-internal advancing would desync the
/// app route (episode list/history); the app owns advancement.
class VidSrcSource implements StreamingSource {
  VidSrcSource({this.autoplay = true, this.subLang = 'en', this.slot = 6});

  final bool autoplay;
  final String subLang;

  /// Position label (1-based).
  final int slot;

  @override
  String get id => 'vidsrc';

  @override
  String get displayName => 'Server $slot • VidSrc';

  @override
  Future<List<PlayableStream>> resolve({
    required int tmdbId,
    required String mediaType,
    int? season,
    int? episode,
    bool autoNext = true,
  }) async {
    // autonext=0 always: the app advances via PLAYER_EVENT/completed
    // + the Up-Next scheduler, keeping route/history in sync.
    // The autoNext pref gates those paths instead of this URL.
    const q = 'autoplay=1&autonext=0';
    late final Uri url;
    if (mediaType == 'tv') {
      final s = season ?? 1;
      final e = episode ?? 1;
      url = Uri.parse(
        'https://vidsrc.me/embed/tv/$tmdbId/$s/$e?$q&ds_lang=$subLang',
      );
    } else {
      url = Uri.parse(
        'https://vidsrc.me/embed/movie/$tmdbId?$q&ds_lang=$subLang',
      );
    }
    return [PlayableStream(label: displayName, url: url)];
  }
}

/// Registry — six servers: Viduki API 2 first, then API 1, 3, 4,
/// CineSrc, then VidSrc. Labels follow position (Server 1..6);
/// stable `id`s drive the sticky-server memory.
final List<StreamingSource> streamingSources = [
  VidukiSource(api: 2, slot: 1),
  VidukiSource(api: 1, slot: 2),
  VidukiSource(api: 3, slot: 3),
  VidukiSource(api: 4, slot: 4),
  CineSrcSource(slot: 5),
  // VidSrcSource(slot: 6), // OFF: gateway-timeout inside the app
  // WebView while Brave plays fine (likely Cloudflare vs the `wv`
  // WebView UA). Revisit with a desktop UA + DOM storage if wanted.
];
