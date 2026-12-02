import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

const iptvBaseUrl = 'https://iptv-org.github.io';

/// One playable URL for a channel. iptv-org playlists often carry several
/// per channel (different qualities/servers under the same `tvg-id` —
/// e.g. 9XM has four) — the player walks them in order until one plays.
class LiveStream {
  const LiveStream({
    required this.url,
    this.referrer,
    this.userAgent,
    this.height,
  });

  final String url;

  /// Optional per-stream headers some broadcasters require (taken from
  /// `http-referrer` / `http-user-agent` attributes or `#EXTVLCOPT`).
  final String? referrer;
  final String? userAgent;

  /// Video resolution hint in pixels ("1080p" → 1080), mined from the
  /// playlist display name and the streams database `quality` field. Used
  /// to start each channel on its best-quality mirror instead of risking
  /// an SD one on a fast connection.
  final int? height;

  Map<String, String> get httpHeaders => {
        if (referrer != null && referrer!.isNotEmpty) 'Referer': referrer!,
        if (userAgent != null && userAgent!.isNotEmpty) 'User-Agent': userAgent!,
      };
}

/// A single live TV channel parsed from an iptv-org playlist, with all
/// its playable sources in playlist order.
class LiveChannel {
  LiveChannel({
    required this.name,
    required this.streams,
    this.logo,
    this.group,
    this.tvgId,
  });

  final String name;
  final List<LiveStream> streams;
  final String? logo;
  final String? group;
  final String? tvgId;

  /// Primary (first-listed) source — kept as a convenience.
  LiveStream get primary => streams.first;
  String get url => primary.url;
  Map<String, String> get httpHeaders => primary.httpHeaders;
}

class IptvCountry {
  const IptvCountry({required this.code, required this.name, this.flag});

  final String code;
  final String name;
  final String? flag;
}

/// Finds the first `,` that is not inside a quoted attribute value —
/// channel names may contain commas, and so may `group-title="News, World"`.
int _commaOutsideQuotes(String s) {
  var inQuotes = false;
  for (var i = 0; i < s.length; i++) {
    final c = s[i];
    if (c == '"') {
      inQuotes = !inQuotes;
    } else if (c == ',' && !inQuotes) {
      return i;
    }
  }
  return -1;
}

String? _attr(String s, String key) {
  final m = RegExp('$key="([^"]*)"').firstMatch(s);
  final v = m?.group(1)?.trim();
  return (v == null || v.isEmpty) ? null : v;
}

/// Maps a quality label to a pixel height. Sources of labels: channel
/// names carry `(1080p)`-style suffixes; the streams database stores
/// "1080p"/"720p" and older `HD`/`SD`/`FHD` markers.
int? _qualityHeight(String? label) {
  if (label == null) return null;
  final t = label.trim().toLowerCase();
  final m = RegExp(r'(\d{3,4})p\b').firstMatch(t);
  if (m != null) return int.tryParse(m.group(1)!);
  return switch (t) {
    'uhd' || '4k' || '2160p' => 2160,
    'fhd' || 'full hd' || 'fullhd' || '1080p' => 1080,
    'hd' || '720p' => 720,
    'hq' => 720,
    'sd' || '480p' => 480,
    _ => null,
  };
}

/// Parses an M3U/M3U8 playlist from iptv-org into [LiveChannel]s.
///
/// Tolerates the quirks in the wild playlists: quoted attributes with
/// commas, inline `http-referrer`/`http-user-agent` attrs, `#EXTVLCOPT`
/// lines between `#EXTINF` and the URL, `#EXTGRP` directives, blank
/// lines and duplicate channel entries.
List<LiveChannel> parseM3u(String text, {int limit = 4000}) {
  final out = <LiveChannel>[];
  final index = <String, int>{};

  String? name;
  String? logo;
  String? group;
  String? tvgId;
  String? referrer;
  String? userAgent;
  int? height;
  var inEntry = false;

  void reset() {
    name = null;
    logo = null;
    group = null;
    tvgId = null;
    referrer = null;
    userAgent = null;
    height = null;
    inEntry = false;
  }

  for (final raw in text.split('\n')) {
    final line = raw.trim();
    if (line.isEmpty) continue;

    if (line.startsWith('#EXTINF')) {
      reset();
      inEntry = true;
      final comma = _commaOutsideQuotes(line);
      final attrs = comma < 0 ? line : line.substring(0, comma);
      final display = comma < 0 ? '' : line.substring(comma + 1).trim();
      final meaningful = display.replaceAll(',', '').trim();
      name = meaningful.isEmpty ? null : display;
      logo = _attr(attrs, 'tvg-logo');
      group = _attr(attrs, 'group-title');
      tvgId = _attr(attrs, 'tvg-id');
      referrer = _attr(attrs, 'http-referrer');
      userAgent = _attr(attrs, 'http-user-agent');
      height = _qualityHeight(display);
      continue;
    }

    if (line.startsWith('#EXTVLCOPT')) {
      final colon = line.indexOf(':');
      final body = colon < 0 ? '' : line.substring(colon + 1).trim();
      final eq = body.indexOf('=');
      if (eq > 0) {
        final k = body.substring(0, eq).trim().toLowerCase();
        final v = body.substring(eq + 1).trim();
        if (v.isEmpty) continue;
        if (k == 'http-referrer') referrer = v;
        if (k == 'http-user-agent') userAgent = v;
      }
      continue;
    }

    if (line.startsWith('#')) continue;

    if (inEntry &&
        (line.startsWith('http://') || line.startsWith('https://'))) {
      final label = (name == null || name!.isEmpty)
          ? (group == null || group!.isEmpty ? 'Live TV' : group!)
          : name!;
      // Entries sharing a tvg-id are the same channel on different
      // servers/qualities — group them so the player can fall back.
      // Without a tvg-id, dedupe by name + group as before.
      final key = (tvgId != null && tvgId!.isNotEmpty)
          ? 'id:${tvgId!.toLowerCase()}'
          : '${label.toLowerCase()}|${group ?? ''}';
      final stream = LiveStream(
        url: line,
        referrer: referrer,
        userAgent: userAgent,
        height: height,
      );
      final at = index[key];
      if (at == null) {
        index[key] = out.length;
        out.add(LiveChannel(
          name: label,
          streams: <LiveStream>[stream],
          logo: logo,
          group: group,
          tvgId: tvgId,
        ));
      } else if (!out[at].streams.any((s) => s.url == stream.url)) {
        out[at].streams.add(stream);
      }
      reset();
      if (out.length >= limit) break;
    }
  }
  return out;
}

/// Merges every known mirror from iptv-org's `api/streams.json` database
/// into [channels]. Country/category playlists carry only one server per
/// channel, while the database holds them all — matched by base channel id
/// (the `tvg-id` minus any `@feed` suffix, e.g. `9XM.in@SD` → `9XM.in`).
/// Playlist sources keep their order; extra mirrors are appended once.
/// Every channel's stream list is then ranked best-quality-first so the
/// player starts on an HD/FHD mirror when one exists.
void mergeApiStreams(List<LiveChannel> channels, Iterable<dynamic> records) {
  final byChannel = <String, List<LiveStream>>{};
  for (final raw in records) {
    if (raw is! Map) continue;
    final id = raw['channel'];
    final url = raw['url'];
    if (id is! String || id.isEmpty || url is! String || url.isEmpty) {
      continue;
    }
    final referrer = raw['referrer'];
    final userAgent = raw['user_agent'];
    (byChannel[id.toLowerCase()] ??= <LiveStream>[]).add(LiveStream(
      url: url,
      referrer: referrer is String && referrer.isNotEmpty ? referrer : null,
      userAgent: userAgent is String && userAgent.isNotEmpty ? userAgent : null,
      height: _qualityHeight(raw['quality'] is String ? raw['quality'] : null),
    ));
  }
  for (final channel in channels) {
    final id = channel.tvgId;
    if (id == null || id.isEmpty) continue;
    final at = id.indexOf('@');
    final base = (at > 0 ? id.substring(0, at) : id).toLowerCase();
    final extras = byChannel[base];
    if (extras == null) continue;
    for (final extra in extras) {
      if (!channel.streams.any((s) => s.url == extra.url)) {
        channel.streams.add(extra);
      }
    }
  }
  rankStreamsBestFirst(channels);
}

/// Stable-sorts each channel's sources highest-resolution first so the
/// player opens the best mirror without waiting for an auto-upgrade.
/// Ties keep the original order (playlists stay ahead of DB extras).
void rankStreamsBestFirst(List<LiveChannel> channels) {
  for (final channel in channels) {
    final streams = channel.streams;
    if (streams.length < 2) continue;
    final ranked = [
      for (var i = 0; i < streams.length; i++) (i, streams[i]),
    ]..sort((a, b) {
        final c = (b.$2.height ?? 0).compareTo(a.$2.height ?? 0);
        return c != 0 ? c : a.$1.compareTo(b.$1);
      });
    streams
      ..clear()
      ..addAll(ranked.map((e) => e.$2));
  }
}

final iptvDioProvider = Provider<Dio>((ref) {
  return Dio(
    BaseOptions(
      baseUrl: iptvBaseUrl,
      connectTimeout: const Duration(seconds: 20),
      receiveTimeout: const Duration(seconds: 45),
      headers: {'Accept': '*/*'},
    ),
  );
});

/// Fetches iptv-org playlists (countries/categories) with an in-memory
/// cache — playlists are a few hundred KB and change slowly.
class LiveTvRepo {
  LiveTvRepo(this._dio);

  final Dio _dio;
  final Map<String, List<LiveChannel>> _cache = {};
  Future<List<dynamic>>? _streamsDb;

  Future<List<IptvCountry>> countries() async {
    final res = await _dio.get<List<dynamic>>('/api/countries.json');
    final out = <IptvCountry>[
      for (final raw in res.data ?? const [])
        if (raw is Map)
          IptvCountry(
            code: '${raw['code'] ?? ''}',
            name: '${raw['name'] ?? ''}',
            flag: raw['flag'] as String?,
          ),
    ].where((c) => c.code.isNotEmpty && c.name.isNotEmpty).toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return out;
  }

  Future<List<LiveChannel>> byCountry(String code) =>
      _playlist('/iptv/countries/${code.toLowerCase()}.m3u');

  Future<List<LiveChannel>> byCategory(String id) =>
      _playlist('/iptv/categories/$id.m3u');

  Future<List<LiveChannel>> _playlist(String path) async {
    final hit = _cache[path];
    if (hit != null) return hit;
    final res = await _dio.get<String>(
      path,
      options: Options(responseType: ResponseType.plain),
    );
    final list = parseM3u(res.data ?? '');
    try {
      mergeApiStreams(list, await _loadStreamsDb());
    } catch (_) {
      // Extra mirrors are a bonus — the playlist alone still plays.
      rankStreamsBestFirst(list);
    }
    _cache[path] = list;
    return list;
  }

  /// The full iptv-org stream database (~3.6 MB, fetched once per run)
  /// powers multi-source fallback for every channel. Failures are not
  /// cached, so a later playlist fetch retries.
  Future<List<dynamic>> _loadStreamsDb() {
    return _streamsDb ??= _fetchStreamsDb().onError((Object e, StackTrace st) {
      _streamsDb = null;
      throw e;
    });
  }

  Future<List<dynamic>> _fetchStreamsDb() async {
    final res = await _dio.get<List<dynamic>>('/api/streams.json');
    return res.data ?? const <dynamic>[];
  }
}

final liveTvRepoProvider = Provider<LiveTvRepo>(
  (ref) => LiveTvRepo(ref.watch(iptvDioProvider)),
);

final iptvCountriesProvider = FutureProvider<List<IptvCountry>>(
  (ref) => ref.watch(liveTvRepoProvider).countries(),
);

/// Playlist key format: `c:<countryCode>` or `g:<categoryId>`.
final iptvPlaylistProvider =
    FutureProvider.family<List<LiveChannel>, String>((ref, key) {
  final repo = ref.watch(liveTvRepoProvider);
  final id = key.length > 2 ? key.substring(2) : '';
  if (key.startsWith('c:')) return repo.byCountry(id);
  if (key.startsWith('g:')) return repo.byCategory(id);
  return Future.value(const <LiveChannel>[]);
});
