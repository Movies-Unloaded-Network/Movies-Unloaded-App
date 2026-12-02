import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:dio/dio.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'wasm_decrypt.dart';

String _unescape(String s) {
  var out = s;
  for (var i = 0; i < 5 && out.contains('&amp;'); i++) {
    out = out.replaceAll('&amp;', '&');
  }
  out = out.replaceAll('&#038;', '&');
  out = out.replaceAll('&#38;', '&');
  out = out.replaceAll('&quot;', '"');
  out = out.replaceAll('&#34;', '"');
  return out;
}

/// Mirror candidates embedded in an unlocked `links.kmhd.me` file page.
///
/// The SvelteKit payload carries per-file ids in `upload_links` and the
/// rotating host bases in `links`, e.g.
/// `hubdrive_res:"njqirdtpiiitzrn"` paired with
/// `hubdrive_res:{link:"https://hubcloud.ist/drive/"}`. HubCloud comes
/// first (the resolver fully expands it); the rest are ordered mirrors.
/// Empty when the page is still locked.
List<String> kmhdMirrorLinks(String html) {
  final upBlock = RegExp(
    r'upload_links:\{([^}]+)\}',
    caseSensitive: false,
  ).firstMatch(html)?.group(1);
  if (upBlock == null) return const [];
  final linksBlock = RegExp(
    r'[,{]\s*links:\{(.*?)\},\s*ads:',
    caseSensitive: false,
    dotAll: true,
  ).firstMatch(html)?.group(1);

  String? id(String key) {
    final m = RegExp('$key\\s*:\\s*"([^"]+)"').firstMatch(upBlock);
    final v = m?.group(1)?.trim();
    if (v == null || v.isEmpty || v.toLowerCase() == 'none') return null;
    return v;
  }

  String? base(String key) {
    if (linksBlock == null) return null;
    final entry = RegExp('$key\\s*:\\s*\\{([^}]*)\\}').firstMatch(linksBlock);
    if (entry == null) return null;
    final m = RegExp(r'''link\s*:\s*"([^"]+)"''').firstMatch(entry.group(1)!);
    final v = m?.group(1)?.replaceAll(r'\/', '/');
    if (v == null || v.isEmpty) return null;
    return v;
  }

  String? join(String key) {
    final v = id(key);
    if (v == null) return null;
    if (v.startsWith('http://') || v.startsWith('https://')) return v;
    final b = base(key);
    if (b == null) return null;
    if (v.startsWith('?')) return '$b$v';
    return b.endsWith('/') ? '$b$v' : '$b/$v';
  }

  const order = [
    'hubdrive_res',
    'gdflix_res',
    'katdrive_res',
    'sendcm_res',
    'ffast_res',
    'fichier_res',
    'streamtape_res',
    'streamwish_res',
  ];
  final out = <String>[];
  for (final key in order) {
    final u = join(key);
    if (u != null && !out.contains(u)) out.add(u);
  }
  return out;
}

/// Original file name carried by a resolved link, taken from the URL
/// path's last segment (percent-decoded). Returns null when the
/// segment is not a real file name (opaque ids, hashes).
String? _fileNameFromUrl(String url) {
  try {
    final uri = Uri.tryParse(url);
    if (uri == null) return null;
    // Most hosts put the name in the path, but signed download URLs
    // (bbupload, Katmovies mirrors) often carry it in a query value.
    final candidates = <String>[
      ...uri.pathSegments.reversed,
      ...uri.queryParameters.values,
      ...uri.queryParametersAll.values.expand((v) => v),
    ];
    for (final raw in candidates) {
      var last = raw.trim();
      if (last.isEmpty) continue;
      try {
        last = Uri.decodeComponent(last);
      } catch (_) {}
      if (!RegExp(
        r'\.(mp4|mkv|webm|mov|avi|zip)$',
        caseSensitive: false,
      ).hasMatch(last)) {
        continue;
      }
      if (!RegExp(r'[A-Za-z]').hasMatch(last)) continue;
      final stem = last.split('.').first;
      if (RegExp(r'^[0-9a-f]{16,}$', caseSensitive: false).hasMatch(stem)) {
        continue;
      }
      return last;
    }
    return null;
  } catch (_) {
    return null;
  }
}

/// Original file name from a `Content-Disposition` header
/// (`filename*=UTF-8''…` or `filename="…"`). Null when absent.
String? _nameFromDisposition(String cd) {
  try {
    final star = RegExp(
      r"filename\*\s*=\s*([^;]+)",
      caseSensitive: false,
    ).firstMatch(cd);
    if (star != null) {
      var v = star.group(1)!.trim().replaceAll('"', '');
      if (v.contains("''")) {
        v = v.split("''").skip(1).join("''");
      }
      final decoded = Uri.decodeComponent(v.trim());
      if (decoded.isNotEmpty) return decoded;
    }
    final plain = RegExp(
      r'filename\s*=\s*"?([^";]+)"?',
      caseSensitive: false,
    ).firstMatch(cd);
    if (plain != null) {
      final v = plain.group(1)!.trim().replaceAll('"', '').trim();
      if (v.isEmpty) return null;
      return Uri.decodeComponent(v);
    }
  } catch (_) {}
  return null;
}

class DirectLink {
  DirectLink({
    required this.url,
    required this.label,
    this.oneClick = false,
    this.headers = const {},
    this.sizeBytes,
    this.contentType,
    this.fileName,
    this.requiresCaptcha = false,
    this.verifyUrl,
    List<String>? alternates,
  }) : alternates = alternates ?? <String>[];

  final String url;
  String label;
  bool oneClick;
  final Map<String, String> headers;
  int? sizeBytes;
  String? contentType;

  /// Original file name carried by the link (host metadata or the URL
  /// path). Preserved as the saved file name instead of a synthesized
  /// "Title_Label" name.
  String? fileName;

  /// The provider gates the real file behind an interactive captcha
  /// (goodstream → STREAMSVR → pkayprek). The UI opens [verifyUrl] in a
  /// visible WebView, lets the user solve the captcha, then captures the
  /// signed `yourfilecloudkh.shop` URL and starts the download.
  final bool requiresCaptcha;

  /// Page to open for [requiresCaptcha] links (the goodstream page).
  final String? verifyUrl;

  /// Copy with a fresh [url] after captcha verification. Keeps the
  /// label/headers/filename and clears the captcha flag.
  DirectLink resolvedWith(String newUrl, {String? fileName}) => DirectLink(
    url: newUrl,
    label: label,
    oneClick: true,
    headers: headers,
    sizeBytes: sizeBytes,
    contentType: contentType,
    fileName: fileName ?? this.fileName,
    alternates: List<String>.from(alternates),
  );

  /// Same file (identical name + size) from another source entry.
  /// Upstream lists every title twice, so the de-duplicated mirror is
  /// kept here and tried when the primary link dies before 10%.
  final List<String> alternates;
}

class DecryptFailure implements Exception {
  DecryptFailure(this.message, this.debug);
  final String message;
  final Map<String, String> debug;
  @override
  String toString() => message;
}

String _fmtSize(int bytes) {
  const kb = 1024;
  const mb = kb * 1024;
  const gb = mb * 1024;
  if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(2)} GB';
  if (bytes >= mb) return '${(bytes / mb).toStringAsFixed(2)} MB';
  if (bytes >= kb) return '${(bytes / kb).toStringAsFixed(0)} KB';
  return '$bytes B';
}

/// Generic host placeholders ("File", "Download") must never become the
/// visible filename. Real names are returned unchanged.
String? _cleanFileTag(Object? raw) {
  final v = (raw ?? '').toString().trim();
  if (v.isEmpty) return null;
  final lower = v.toLowerCase();
  if (lower == 'file' ||
      lower == 'files' ||
      lower == 'download' ||
      lower == 'source' ||
      lower == 'unknown' ||
      lower == 'n/a' ||
      lower == 'null') {
    return null;
  }
  return v.length > 300 ? v.substring(0, 300) : v;
}

/// Parse a byte count from a JSON number or a human string such as
/// `2.53 GB`, `873.24 MB`, `900000000`.
int? _parseByteSizeValue(Object? raw) {
  if (raw == null) return null;
  if (raw is num) return raw > 0 ? raw.toInt() : null;
  final text = raw.toString().trim().toLowerCase().replaceAll(',', '');
  if (text.isEmpty) return null;
  final m = RegExp(r'([0-9]+(?:\.[0-9]+)?)\s*(b|kb|kib|mb|mib|gb|gib|tb|tib)?')
      .firstMatch(text);
  if (m == null) return null;
  final value = double.tryParse(m.group(1)!);
  if (value == null || value <= 0) return null;
  final unit = m.group(2) ?? 'b';
  final mult = switch (unit) {
    'tb' || 'tib' => 1024.0 * 1024 * 1024 * 1024,
    'gb' || 'gib' => 1024.0 * 1024 * 1024,
    'mb' || 'mib' => 1024.0 * 1024,
    'kb' || 'kib' => 1024.0,
    _ => 1.0,
  };
  return (value * mult).round();
}

Map<String, dynamic>? _mapFromJson(Object? raw, [int depth = 0]) {
  if (depth > 3) return null;
  if (raw is Map<String, dynamic>) return raw;
  if (raw is Map) return Map<String, dynamic>.from(raw);
  if (raw is List) {
    for (final item in raw) {
      final found = _mapFromJson(item, depth + 1);
      if (found != null) return found;
    }
    return null;
  }
  if (raw is String) {
    final t = raw.trim();
    if (t.startsWith('{') || t.startsWith('[')) {
      try {
        return _mapFromJson(jsonDecode(t), depth + 1);
      } catch (_) {}
    }
  }
  return null;
}

/// ffprobe-style summary of a media file, inferred from its name/label.
class MediaInfo {
  const MediaInfo({
    this.res = '',
    this.codec = '',
    this.bitDepth = '',
    this.hdr = '',
    this.fps = '',
    this.audio = '',
    this.channels = '',
    this.languages = '',
    this.subs = '',
    this.source = '',
    this.container = '',
    this.size = '',
    this.duration = '',
  });

  /// Resolution token, e.g. `2160p` / `1080p` / `4K`.
  final String res;

  /// Video codec, e.g. `HEVC (x265)`.
  final String codec;

  /// Colour depth, e.g. `10-bit`.
  final String bitDepth;

  /// High dynamic range format, e.g. `HDR10+` / `Dolby Vision`.
  final String hdr;

  /// Frame rate parsed from a `24fps` / `23.976 fps` token.
  final String fps;

  /// Audio codec only, e.g. `DD+` / `AAC`. The channel layout is kept
  /// separately in [channels] so `DD 5.1` and a bare `5.1` stay
  /// distinguishable.
  final String audio;

  /// Audio channel layout, e.g. `5.1` / `7.1`.
  final String channels;

  /// Detected audio languages, comma separated.
  final String languages;

  /// Subtitle info, e.g. `English` / `Included`.
  final String subs;

  /// Release source, e.g. `WEBRip` / `BluRay`.
  final String source;

  /// File container extension (lowercase), e.g. `mkv`.
  final String container;

  /// Human readable size, e.g. `7.23 GB`.
  final String size;

  /// Runtime, e.g. `2h 2m`.
  final String duration;

  static String _join(List<String> parts) =>
      parts.map((s) => s.trim()).where((s) => s.isNotEmpty).join(' · ');

  String get videoLine => _join([codec, res, bitDepth, hdr]);

  /// Compact card line. When only the channel layout is present we say
  /// `5.1 (codec not listed)` instead of silently showing `5.1` — that
  /// is the difference between a plain DD/DD+ release and one whose
  /// codec was never listed.
  String get audioLine {
    final c = audio.trim();
    final layout = channels.trim();
    if (c.isEmpty && layout.isEmpty) return languages;
    if (c.isEmpty) {
      return _join(['$layout (codec not listed)', languages]);
    }
    return _join([c, layout, languages]);
  }

  String get subsLine => subs;

  String get mediaLine =>
      _join([container.toUpperCase(), size, source, duration]);

  /// Labelled lines for the compact download card; only non-empty rows.
  List<({String label, String value})> get rows => [
    if (videoLine.isNotEmpty) (label: 'Video', value: videoLine),
    if (audioLine.isNotEmpty) (label: 'Audio', value: audioLine),
    if (subsLine.isNotEmpty) (label: 'Subs', value: subsLine),
    if (mediaLine.isNotEmpty) (label: 'Media', value: mediaLine),
  ];

  /// Full field list for the Details sheet. Missing values stay visible
  /// as `Not listed` so the sheet reads like an ffprobe report instead
  /// of silently omitting fields.
  List<({String label, String value})> get detailsRows {
    String orMissing(String v) => v.trim().isEmpty ? 'Not listed' : v;
    return [
      (label: 'Resolution', value: orMissing(res)),
      (label: 'Video codec', value: orMissing(codec)),
      (label: 'Frame rate', value: orMissing(fps)),
      (label: 'Bit depth', value: orMissing(bitDepth)),
      (label: 'HDR', value: orMissing(hdr)),
      (label: 'Audio codec', value: orMissing(audio)),
      (label: 'Channels', value: orMissing(channels)),
      (label: 'Audio languages', value: orMissing(languages)),
      (label: 'Subtitles', value: orMissing(subs)),
      (label: 'Source', value: orMissing(source)),
      (label: 'Container', value: orMissing(container.toUpperCase())),
      (label: 'Size', value: orMissing(size)),
      (label: 'Duration', value: orMissing(duration)),
    ];
  }

  bool get isEmpty => rows.isEmpty;
}

abstract class LinkEvent {}

class LinkStatus implements LinkEvent {
  LinkStatus(this.text);
  final String text;
}

class LinkFound implements LinkEvent {
  LinkFound(this.link, this.stage);
  final DirectLink link;
  final String stage;
}

class LinkError implements LinkEvent {
  LinkError(this.message, {this.copyDebug});
  final String message;
  final Map<String, String>? copyDebug;
}

class VidukiLinks {
  VidukiLinks(this._dio);

  final Dio _dio;

  static const String l1 = 'https://api.viduki.net';
  static const String one = 'https://www.1tube.org';
  static const String ua =
      'Mozilla/5.0 (Linux; Android 10) AppleWebKit/537.36 Chrome/155 Safari/537.36';
  static const List<String> solvers = [
    'https://cf.vltcx.eu.cc',
    'http://148.163.69.182:9988',
  ];

  static final Set<String> bareHosts = {};

  // Metadata captured by the in-branch worker/pixel probes, consumed by
  // `_probe` so every link is probed exactly once (mirrors enforce a
  // per-file quota, so a second probe can get 403 "quota exceeded").
  final Map<String, ({String ct, int size, String name})> _probedMeta = {};

  static const String _jarKey = 'cfjar';
  static const int _fallbackExp = 1823240495;

  final Map<String, String> _h = {
    'User-Agent': ua,
    'Origin': one,
    'Referer': '$one/',
  };

  /// Resolved download links stay warm for a quarter of an hour, so
  /// tapping Download again on the same title (or reopening the links
  /// sheet) renders instantly instead of re-hitting the resolver.
  static const Duration _linkCacheTtl = Duration(minutes: 15);
  static final Map<String, ({List<DirectLink> links, DateTime at})> _linkCache =
      {};

  String _cacheKey({
    required int tmdbId,
    required String mediaType,
    int? season,
    int? episode,
  }) => '$mediaType:$tmdbId:${season ?? 0}:${episode ?? 0}';

  void clearLinkCache() {
    try {
      _linkCache.clear();
    } catch (_) {}
  }

  /// Replace a cached captcha-gated entry after the user completes it.
  /// Reopening the links sheet inside the 15-minute window then shows the
  /// signed file directly instead of asking for the captcha again.
  static void rememberResolved(
    String verifyUrl,
    String finalUrl, {
    String? fileName,
  }) {
    if (finalUrl.isEmpty) return;
    try {
      final now = DateTime.now();
      for (final entry in _linkCache.entries.toList()) {
        final links = entry.value.links;
        var changed = false;
        for (var i = 0; i < links.length; i++) {
          final l = links[i];
          if (l.requiresCaptcha &&
              (l.verifyUrl == verifyUrl || l.url == verifyUrl)) {
            links[i] = l.resolvedWith(finalUrl, fileName: fileName);
            changed = true;
          }
        }
        if (changed) {
          _linkCache[entry.key] = (links: links, at: now);
        }
      }
    } catch (_) {}
  }

  String get _tokenUrl => '$l1/download-token';

  Future<void> _applyCf(String value, String? ua) async {
    _h['Cookie'] = 'cf_clearance=$value';
    if (ua != null && ua.isNotEmpty) {
      _h['User-Agent'] = ua;
    }
  }

  Future<void> clearCf(String url, {bool force = false}) async {
    try {
      final host = Uri.parse(url).host;
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_jarKey);
      if (!force && raw != null && raw.isNotEmpty) {
        try {
          final jar = jsonDecode(raw) as Map<String, dynamic>;
          final entry = jar[host];
          if (entry is Map) {
            final exp = entry['exp'];
            final now = DateTime.now().millisecondsSinceEpoch;
            if (exp is num && exp.toInt() > now) {
              final value = entry['value']?.toString() ?? '';
              if (value.isNotEmpty) {
                await _applyCf(value, entry['ua']?.toString());
                return;
              }
            }
          }
        } catch (_) {
          // Corrupt jar: fall through to solvers.
        }
      }

      for (final solver in solvers) {
        try {
          final res = await _dio.post(
            '$solver/solve-challenge',
            data: {'siteurl': url, 'timeout': 60},
            options: Options(
              sendTimeout: const Duration(seconds: 60),
              receiveTimeout: const Duration(seconds: 60),
            ),
          );

          String value = '';
          String? solverUa;
          int? expires;

          // Dio 5 surfaces cookies via Set-Cookie response headers.
          try {
            final setCookies = res.headers['set-cookie'] ?? const <String>[];
            for (final sc in setCookies) {
              final parts = sc.split(';');
              if (parts.isEmpty) continue;
              final pair = parts.first.trim();
              final eq = pair.indexOf('=');
              if (eq <= 0) continue;
              if (pair.substring(0, eq).trim() != 'cf_clearance') {
                continue;
              }
              value = pair.substring(eq + 1).trim();
              for (final attr in parts.skip(1)) {
                final a = attr.trim();
                if (a.toLowerCase().startsWith('expires=')) {
                  try {
                    expires =
                        HttpDate.parse(a.substring(8).trim())
                            .millisecondsSinceEpoch ~/
                        1000;
                  } catch (_) {}
                }
              }
              if (value.isNotEmpty) break;
            }
          } catch (_) {
            // Fall through to JSON body parsing below.
          }

          final data = res.data;
          if (data is Map) {
            solverUa = (data['user_agent'] ?? data['userAgent'])?.toString();
            final cookies = data['cookies'];
            if ((value.isEmpty) && cookies is List) {
              for (final c in cookies) {
                if (c is Map && c['name']?.toString() == 'cf_clearance') {
                  value = c['value']?.toString() ?? '';
                  final e = c['expires'] ?? c['expiry'] ?? c['exp'];
                  if (e is num) expires = e.toInt();
                  if (e is String) expires = int.tryParse(e);
                  break;
                }
              }
            }
            if (expires == null) {
              final e = data['expires'] ?? data['expiry'] ?? data['exp'];
              if (e is num) expires = e.toInt();
              if (e is String) expires = int.tryParse(e);
            }
          }

          if (value.isEmpty) continue;

          await _applyCf(value, solverUa);

          try {
            Map<String, dynamic> jar = {};
            final existing = prefs.getString(_jarKey);
            if (existing != null && existing.isNotEmpty) {
              final decoded = jsonDecode(existing);
              if (decoded is Map<String, dynamic>) jar = decoded;
            }
            jar[host] = {
              'value': value,
              'ua': solverUa ?? _h['User-Agent'] ?? ua,
              'exp': (expires ?? _fallbackExp) * 1000,
            };
            await prefs.setString(_jarKey, jsonEncode(jar));
          } catch (_) {
            // Jar persistence is best-effort.
          }
          return;
        } catch (_) {
          continue;
        }
      }
    } catch (_) {
      // Fail-soft.
    }
  }

  Future<String?> _fetchToken() async {
    try {
      final res = await _dio.get(
        _tokenUrl,
        options: Options(
          headers: {..._h, 'Cache-Control': 'no-store'},
          responseType: ResponseType.json,
          sendTimeout: const Duration(seconds: 15),
          receiveTimeout: const Duration(seconds: 15),
        ),
      );
      final data = res.data;
      if (data is Map) {
        final t = data['token'] ?? data['downloadToken'] ?? data['data'];
        if (t is String && t.isNotEmpty) return t;
        if (t is Map) {
          final inner = t['token']?.toString();
          if (inner != null && inner.isNotEmpty) return inner;
        }
      } else if (data is String && data.isNotEmpty) {
        try {
          final decoded = jsonDecode(data);
          if (decoded is Map) {
            final t = decoded['token']?.toString();
            if (t != null && t.isNotEmpty) return t;
          }
        } catch (_) {
          return data;
        }
      }
    } catch (_) {
      // Fail-soft: caller retries / throws blocked error.
    }
    return null;
  }

  Future<void> _probe(Dio dio, DirectLink link) async {
    if (!link.oneClick) return;
    final host = Uri.tryParse(link.url)?.host ?? '?';
    final pre = _probedMeta.remove(link.url);
    if (pre != null) {
      link.contentType = pre.ct.isEmpty ? null : pre.ct;
      if (pre.size > 0) link.sizeBytes = pre.size;
      if (pre.name.isNotEmpty) link.fileName = pre.name;
      link.fileName ??= _fileNameFromUrl(link.url);
      if (host.isNotEmpty && host != '?') bareHosts.add(host);
      debugPrint(
        '[dl] probe host=$host cached-ok ct=${pre.ct} size=${pre.size}',
      );
      return;
    }
    try {
      Future<
        ({int status, String ct, List<int> bytes, String cd, int cl, String cr})
      >
      fetch(Map<String, String> headers) async {
        final hc = HttpClient();
        hc.connectionTimeout = const Duration(seconds: 8);
        try {
          final req = await hc.getUrl(Uri.parse(link.url));
          headers.forEach((k, v) {
            try {
              req.headers.set(k, v);
            } catch (_) {}
          });
          // A tiny range request is enough to sniff the payload and,
          // when supported, returns the real total in Content-Range
          // even for hosts that stream chunked responses.
          try {
            req.headers.set('range', 'bytes=0-65535');
          } catch (_) {}
          final rs = await req.close().timeout(const Duration(seconds: 10));
          final status = rs.statusCode;
          final ct = (rs.headers.value('content-type') ?? '')
              .toLowerCase()
              .trim();
          final cd = (rs.headers.value('content-disposition') ?? '').trim();
          final cl =
              int.tryParse(rs.headers.value('content-length') ?? '') ?? 0;
          final cr = (rs.headers.value('content-range') ?? '').trim();
          final bytes = await rs
              .expand((chunk) => chunk)
              .take(65536)
              .fold<List<int>>(<int>[], (a, b) => a..add(b))
              .timeout(const Duration(seconds: 10));
          return (status: status, ct: ct, bytes: bytes, cd: cd, cl: cl, cr: cr);
        } finally {
          try {
            hc.close(force: true);
          } catch (_) {}
        }
      }

      var bare = true;
      var r = await fetch(const <String, String>{});
      if (r.status == 401 || r.status == 403) {
        bare = false;
        final withHeaders = Map<String, String>.from(link.headers);
        if (!withHeaders.keys.any((k) => k.toLowerCase() == 'cache-control')) {
          withHeaders['Cache-Control'] = 'no-cache';
        }
        if (!withHeaders.keys.any((k) => k.toLowerCase() == 'pragma')) {
          withHeaders['Pragma'] = 'no-cache';
        }
        r = await fetch(withHeaders);
      }

      final status = r.status;
      final ct = r.ct;
      final bytes = r.bytes;
      final len = bytes.length >= 65536 ? '64KB+' : '${bytes.length}';

      final isVideoish =
          ct.contains('video/') ||
          ct.contains('octet-stream') ||
          ct.contains('x-matroska') ||
          ct.contains('mp4') ||
          ct.contains('zip') ||
          ct.contains('x-msvideo') ||
          ct.contains('quicktime');
      final demoteDoc =
          !isVideoish &&
          (ct.contains('application/xml') || ct.contains('text/html'));
      final demoteM3u8 = ct.contains('m3u8') || ct.contains('mpegurl');
      bool keep = false;
      if ((status == 200 || status == 206) &&
          !demoteDoc &&
          !demoteM3u8 &&
          bytes.length >= 8 * 1024) {
        keep = true;
        link.contentType = ct.isEmpty ? null : ct;
      }
      if (keep && bare) {
        try {
          if (host.isNotEmpty && host != '?') bareHosts.add(host);
        } catch (_) {}
        debugPrint('[dl] probe host=$host bare-ok');
      }
      // Original filename + real size from the host's response — best
      // source for "keep the filename from the link".
      if (keep) {
        final crTotal =
            int.tryParse(
              RegExp(r'/(\d+)\s*$').firstMatch(r.cr)?.group(1) ?? '',
            ) ??
            0;
        final total = crTotal > 0
            ? crTotal
            // For a 206 without a total, Content-Length is just the
            // 64 KB slice, not the file size.
            : (r.status == 206 ? 0 : r.cl);
        if (total > 0) link.sizeBytes = total;
      }
      if (keep && r.cd.isNotEmpty) {
        final cdName = _nameFromDisposition(r.cd);
        if (cdName != null && cdName.isNotEmpty) link.fileName = cdName;
      }
      link.fileName ??= _fileNameFromUrl(link.url);
      if (!keep) {
        try {
          final head = utf8.decode(bytes, allowMalformed: true);
          final trimmed = head.trimLeft();
          final lower = trimmed.toLowerCase();
          final looksXml =
              trimmed.startsWith('<?xml') ||
              trimmed.contains('<Error') ||
              trimmed.contains('<Code>') ||
              (trimmed.startsWith('<') &&
                  !lower.startsWith('<!doctype') &&
                  !lower.startsWith('<html'));
          if (looksXml) {
            var body = head.replaceAll(
              RegExp(r'[?&][A-Za-z0-9_%-]{2,}=[^&<>\s]+'),
              '',
            );
            if (body.length > 400) body = body.substring(0, 400);
            body = body.replaceAll(RegExp(r'\s+'), ' ').trim();
            if (body.isNotEmpty) debugPrint('[dl] probe body: $body');
          }
        } catch (_) {}
        link.oneClick = false;
      }
      debugPrint('[dl] probe host=$host keep=$keep ct=$ct len=$len');
      return;
    } catch (_) {
      // Fail-open: keep oneClick as-is on any exception/timeout.
      debugPrint('[dl] probe err host=$host');
    }
  }

  static Map<String, String> parseMedia(
    String label,
    String url, {
    int? sizeBytes,
  }) {
    try {
      String firstOn(String hay, RegExp re, {bool upper = false}) {
        try {
          final m = re.firstMatch(hay);
          if (m == null) return '';
          var s = (m.group(0) ?? '').trim();
          if (upper) s = s.toUpperCase();
          return s;
        } catch (_) {
          return '';
        }
      }

      String formatProbedSize(int bytes) {
        const gb = 1024 * 1024 * 1024;
        const mb = 1024 * 1024;
        const kb = 1024;
        if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(2)} GB';
        if (bytes >= mb) return '${(bytes / mb).round()} MB';
        if (bytes >= kb) return '${(bytes / kb).round()} KB';
        return '$bytes B';
      }

      var res = '';
      var codec = '';
      var audio = '';
      var size = '';
      try {
        res = firstOn(
          label,
          RegExp(r'2160p|1080p|720p|480p', caseSensitive: false),
        );
        if (res.isEmpty) {
          res = firstOn(
            label,
            RegExp(r'4K|HD|SD', caseSensitive: false),
            upper: true,
          );
        }
      } catch (_) {
        res = '';
      }
      try {
        codec = firstOn(
          label,
          RegExp(r'x265|HEVC|H\.265|x264|AVC|AV1|VP9', caseSensitive: false),
          upper: true,
        );
      } catch (_) {
        codec = '';
      }
      try {
        audio = firstOn(
          label,
          RegExp(
            r'DDP?\s?5\.1|DTS[^,]*|AAC\s?2\.0|AAC|EAC3|AC3|TrueHD|Atmos|DD\+?',
            caseSensitive: false,
          ),
        );
        if (audio.isNotEmpty) {
          audio = audio.trim().replaceAll(RegExp(r'[\]\)\s]+$'), '').trim();
        }
      } catch (_) {
        audio = '';
      }
      try {
        if (sizeBytes != null && sizeBytes > 0) {
          size = formatProbedSize(sizeBytes);
        } else {
          final m = RegExp(
            r'\[?(\d+(\.\d+)?\s?(GB|MB))\]?',
            caseSensitive: false,
          ).firstMatch('$label $url');
          if (m != null) {
            size = ((m.group(1) ?? m.group(0) ?? '')).trim();
          }
        }
      } catch (_) {
        size = '';
      }
      var container = '';
      var host = '';
      try {
        final uri = Uri.tryParse(url);
        if (uri != null) {
          host = uri.host;
          final path = uri.path;
          final dot = path.lastIndexOf('.');
          if (dot >= 0 && dot < path.length - 1) {
            final ext = path
                .substring(dot + 1)
                .toLowerCase()
                .split(RegExp(r'[^a-z0-9]'))
                .first;
            if (ext == 'mkv' ||
                ext == 'mp4' ||
                ext == 'webm' ||
                ext == 'mov' ||
                ext == 'avi' ||
                ext == 'zip') {
              container = ext;
            }
          }
        }
      } catch (_) {
        container = '';
        host = '';
      }
      return {
        'res': res,
        'codec': codec,
        'audio': audio,
        'size': size,
        'container': container,
        'host': host,
      };
    } catch (_) {
      return {
        'res': '',
        'codec': '',
        'audio': '',
        'size': '',
        'container': '',
        'host': '',
      };
    }
  }

  /// Rich, ffprobe-style media metadata derived from a file name /
  /// link label (+ URL extension and probed size). Only fields present
  /// in the text are filled; never throws.
  static MediaInfo mediaInfo(String raw, {String url = '', int? sizeBytes}) {
    try {
      bool has(String re) => RegExp(re, caseSensitive: false).hasMatch(raw);

      String pick(String re, {bool upper = false}) {
        final m = RegExp(re, caseSensitive: false).firstMatch(raw);
        if (m == null) return '';
        final s = m.group(0)!.trim();
        return upper ? s.toUpperCase() : s;
      }

      var res = pick(r'\b(2160p|1440p|1080p|720p|576p|480p|360p)\b');
      if (res.isEmpty) res = pick(r'\b(4k|8k|uhd)\b', upper: true);

      var codec = '';
      if (RegExp(r'(x265|hevc|h\.?265)', caseSensitive: false).hasMatch(raw)) {
        codec = 'HEVC (x265)';
      } else if (RegExp(
        r'(x264|avc|h\.?264)',
        caseSensitive: false,
      ).hasMatch(raw)) {
        codec = 'H.264 (x264)';
      } else if (RegExp(r'\bav1\b', caseSensitive: false).hasMatch(raw)) {
        codec = 'AV1';
      } else if (RegExp(r'\bvp9\b', caseSensitive: false).hasMatch(raw)) {
        codec = 'VP9';
      }

      var bitDepth = '';
      if (RegExp(r'10\s?-?\s?bit', caseSensitive: false).hasMatch(raw)) {
        bitDepth = '10-bit';
      } else if (RegExp(r'8\s?-?\s?bit', caseSensitive: false).hasMatch(raw)) {
        bitDepth = '8-bit';
      }

      var hdr = '';
      if (RegExp(r'hdr10\s?(\+|plus)', caseSensitive: false).hasMatch(raw)) {
        hdr = 'HDR10+';
      } else if (RegExp(r'hdr10|\bhdr\b', caseSensitive: false).hasMatch(raw)) {
        hdr = 'HDR10';
      } else if (RegExp(
        r'\bdv\b|dovi|dolby\s?vision',
        caseSensitive: false,
      ).hasMatch(raw)) {
        hdr = 'Dolby Vision';
      } else if (RegExp(r'\bhlg\b', caseSensitive: false).hasMatch(raw)) {
        hdr = 'HLG';
      }

      var fps = '';
      final fpsMatch = RegExp(
        // No leading word boundary: groups also write `1080p60fps`.
        r'(\d{1,3}(?:\.\d{1,3})?)\s?fps\b',
        caseSensitive: false,
      ).firstMatch(raw);
      if (fpsMatch != null) {
        final n = double.tryParse(fpsMatch.group(1)!);
        if (n != null && n >= 1 && n <= 240) {
          fps = '${fpsMatch.group(1)} fps';
        }
      }
      if (fps.isEmpty) {
        // Some groups write the common rates without the "fps" suffix.
        final common = RegExp(
          r'\b(23\.976|29\.97|59\.94)\b',
          caseSensitive: false,
        ).firstMatch(raw);
        if (common != null) fps = '${common.group(1)} fps';
      }

      // Codec only — channel layout is parsed separately below. Keeping
      // them separate is what makes `DD 5.1` distinguishable from a
      // release that merely says `5.1` (codec not listed).
      var audio = '';
      if (has(
        r'dolby\s?digital\s?(?:plus|\+)|dd\s?\+\s?|\bddp|e-?ac-?3|eac3',
      )) {
        audio = 'DD+';
      } else if (has(r'dolby\s?digital|\bdd(?![a-z])')) {
        audio = 'DD';
      } else if (has(r'ac-?3')) {
        audio = 'AC-3';
      } else if (has(r'dts[-\s]?hd[\s.-]?ma|dts[-\s]?hdma')) {
        audio = 'DTS-HD MA';
      } else if (has(r'dts[-\s]?hd')) {
        audio = 'DTS-HD';
      } else if (has(r'dts[:\s.-]?x|\bdtsx\b')) {
        audio = 'DTS:X';
      } else if (has(r'\bdts\b')) {
        audio = 'DTS';
      } else if (has(r'truehd')) {
        audio = 'TrueHD';
      } else if (has(r'\batmos\b')) {
        audio = 'Atmos';
      } else if (has(r'\baac\b')) {
        audio = 'AAC';
      } else if (has(r'\bflac\b')) {
        audio = 'FLAC';
      } else if (has(r'\bopus\b')) {
        audio = 'Opus';
      } else if (has(r'\bmp3\b')) {
        audio = 'MP3';
      }
      if (audio.isNotEmpty && audio != 'Atmos' && has(r'\batmos\b')) {
        audio = '$audio Atmos';
      }

      final channelSet = <String>{};
      for (final m in RegExp(
        r'\b(7\.1\.4|7\.1\.2|5\.1\.2|9\.1|7\.1|6\.1|5\.1|4\.0|3\.0|2\.1|2\.0|1\.0)\b',
      ).allMatches(raw)) {
        channelSet.add(m.group(1)!);
      }
      final channels = channelSet.join(', ');

      const langs = [
        'Tamil',
        'Telugu',
        'Hindi',
        'Malayalam',
        'Kannada',
        'Bengali',
        'Marathi',
        'Gujarati',
        'Punjabi',
        'English',
        'Japanese',
        'Korean',
        'Chinese',
        'French',
        'Spanish',
        'German',
        'Italian',
        'Portuguese',
        'Russian',
        'Arabic',
        'Turkish',
        'Dutch',
        'Swedish',
        'Polish',
      ];
      final found = <String>[];
      for (final l in langs) {
        if (RegExp('\\b$l\\b', caseSensitive: false).hasMatch(raw)) {
          found.add(l);
        }
      }
      const abbreviations = <String, String>{
        'hin': 'Hindi',
        'tam': 'Tamil',
        'tel': 'Telugu',
        'mal': 'Malayalam',
        'kan': 'Kannada',
        'ben': 'Bengali',
        'mar': 'Marathi',
        'eng': 'English',
        'jpn': 'Japanese',
        'kor': 'Korean',
        'chi': 'Chinese',
        'fre': 'French',
        'spa': 'Spanish',
        'ger': 'German',
        'ita': 'Italian',
        'por': 'Portuguese',
        'rus': 'Russian',
        'ara': 'Arabic',
      };
      for (final e in abbreviations.entries) {
        if (!found.contains(e.value) &&
            RegExp('\\b${e.key}\\b', caseSensitive: false).hasMatch(raw)) {
          found.add(e.value);
        }
      }
      final languages = found.join(', ');

      var subs = '';
      if (RegExp(
        r'esubs?\b|english\s?subs?|subs?[^a-z]{0,4}english',
        caseSensitive: false,
      ).hasMatch(raw)) {
        subs = 'English';
      } else if (RegExp(
        r'\bsubs?\b|subbed|subtitle',
        caseSensitive: false,
      ).hasMatch(raw)) {
        subs = 'Included';
      }

      var source = '';
      const srcPats = <String, String>{
        r'web-?dl': 'WEB-DL',
        r'webrip|web-?rip': 'WEBRip',
        r'blu-?ray|bdrip': 'BluRay',
        r'brrip': 'BRRip',
        r'hdrip': 'HDRip',
        r'hdtv': 'HDTV',
        r'predvd|pre-?dvd': 'PreDVD',
        r'\bdvd\b': 'DVD',
        r'\bweb\b': 'WEB',
      };
      for (final e in srcPats.entries) {
        if (has(e.key)) {
          source = e.value;
          break;
        }
      }

      var container = '';
      try {
        final p = Uri.tryParse(url)?.path ?? '';
        final dot = p.lastIndexOf('.');
        if (dot >= 0 && dot < p.length - 1) {
          final ext = p
              .substring(dot + 1)
              .toLowerCase()
              .split(RegExp(r'[^a-z0-9]'))
              .first;
          if (const ['mkv', 'mp4', 'webm', 'mov', 'avi', 'zip'].contains(ext)) {
            container = ext;
          }
        }
      } catch (_) {}
      if (container.isEmpty) {
        final m = RegExp(
          r'\.(mkv|mp4|webm|mov|avi|zip)(?:\b|\?)',
          caseSensitive: false,
        ).firstMatch(raw);
        if (m != null) container = m.group(1)!.toLowerCase();
      }

      var size = '';
      if (sizeBytes != null && sizeBytes > 0) {
        size = _fmtSize(sizeBytes);
      } else {
        final m = RegExp(
          r'\[?(\d+(?:\.\d+)?\s?(?:GB|MB))\]?',
          caseSensitive: false,
        ).firstMatch(raw);
        if (m != null) size = m.group(1)!.trim();
      }

      var duration = '';
      final d = RegExp(
        r'\b(\d{1,2})\s?h(?:rs?|ours?)?\s?(\d{1,2})\s?m(?:in)?\b',
        caseSensitive: false,
      ).firstMatch(raw);
      if (d != null) {
        duration = '${d.group(1)}h ${d.group(2)}m';
      } else {
        final d2 = RegExp(
          r'\b(\d{1,3})\s?min\b',
          caseSensitive: false,
        ).firstMatch(raw);
        if (d2 != null) duration = '${d2.group(1)} min';
      }

      return MediaInfo(
        res: res,
        codec: codec,
        bitDepth: bitDepth,
        hdr: hdr,
        fps: fps,
        audio: audio,
        channels: channels,
        languages: languages,
        subs: subs,
        source: source,
        container: container,
        size: size,
        duration: duration,
      );
    } catch (_) {
      return const MediaInfo();
    }
  }

  Stream<LinkEvent> linksStream({
    required int tmdbId,
    required String mediaType,
    int? season,
    int? episode,
    bool refresh = false,
  }) async* {
    final cacheKey = _cacheKey(
      tmdbId: tmdbId,
      mediaType: mediaType,
      season: season,
      episode: episode,
    );
    if (!refresh) {
      try {
        final cached = _linkCache[cacheKey];
        if (cached != null &&
            DateTime.now().difference(cached.at) < _linkCacheTtl &&
            cached.links.isNotEmpty) {
          yield LinkStatus('Cached links…');
          for (final l in List<DirectLink>.from(cached.links)) {
            yield LinkFound(l, 'cache');
          }
          yield LinkStatus('Done');
          return;
        }
      } catch (_) {}
    }
    try {
      yield LinkStatus('Token…');
      String? token;
      for (var attempt = 1; attempt <= 3; attempt++) {
        token = await _fetchToken();
        if (token == null || token.isEmpty) {
          await clearCf(_tokenUrl, force: attempt > 1);
          token = await _fetchToken();
        }
        debugPrint(
          '[dl] links token attempt=$attempt got=${token != null && token.isNotEmpty} preview=${(token != null && token.isNotEmpty) ? token.substring(0, token.length > 8 ? 8 : token.length) : "miss"}',
        );
        if (token != null && token.isNotEmpty) break;
      }
      if (token == null || token.isEmpty) {
        throw Exception('Download blocked (429/403). Wait ~10 min.');
      }
      final String validToken = token;

      final String path =
          (mediaType == 'tv' && season != null && episode != null)
          ? '$l1/download/tv/$tmdbId/$season/$episode'
          : '$l1/download/movie/$tmdbId';

      yield LinkStatus('Fetching sources…');
      late final Map<String, dynamic> enc;
      try {
        final res = await _dio.get(
          path,
          options: Options(
            headers: {..._h, 'x-download-token': validToken},
            responseType: ResponseType.json,
            sendTimeout: const Duration(seconds: 15),
            receiveTimeout: const Duration(seconds: 15),
          ),
        );
        final data = res.data;
        if (data is Map<String, dynamic>) {
          enc = data;
        } else if (data is Map) {
          enc = Map<String, dynamic>.from(data);
        } else if (data is String) {
          enc = Map<String, dynamic>.from(jsonDecode(data) as Map);
        } else {
          throw Exception('No sources for this title');
        }
      } catch (e) {
        if (e is Exception && e.toString().contains('No sources')) {
          rethrow;
        }
        throw Exception('No sources for this title');
      }

      debugPrint(
        '[dl] links payload hasCt=${enc.containsKey('ct')} hasTag=${enc.containsKey('tag') || enc.containsKey('mac') || enc.containsKey('authTag')} hasError=${enc.containsKey('error')} ctNull=${enc['ct'] == null}',
      );
      if (enc['error'] != null || enc['ct'] == null) {
        throw Exception('No sources for this title');
      }
      yield LinkStatus('Decrypting…');
      final Map<String, dynamic> decoded;
      try {
        decoded = await decrypt(
          enc,
          validToken,
          endpoint: Uri.parse(path).path,
        );
      } on DecryptFailure {
        rethrow;
      }
      final srcs = decoded['sources'] as List;
      debugPrint('[dl] links sources count=${srcs.length}');

      final snapshot = Map<String, String>.from(_h);
      final dropRe = RegExp(
        r'moondl\.com|takefile\.link|111477\.xyz|goodstream\.',
      );
      final adRe = RegExp(r'greenmotors\.club|gamerxyt');
      int dropped = 0;
      int dupes = 0;
      // Upstream lists every file twice (paired entries resolving to the
      // same hubcloud drive), so collapse identical results — but keep
      // the extra URL as a fallback mirror for the same file.
      final byKey = <String, DirectLink>{};
      yield LinkStatus('Resolving links…');
      const perSource = Duration(seconds: 20);
      const maxActive = 8;
      final budgetEnd = DateTime.now().add(const Duration(seconds: 75));
      final pending = <Map>[];
      for (final s in srcs) {
        if (s is! Map) continue;
        final url = s['url']?.toString() ?? s['link']?.toString() ?? '';
        if (url.isEmpty) continue;
        if (dropRe.hasMatch(url)) {
          dropped++;
          continue;
        }
        pending.add(s);
      }

      DirectLink rawLink(Map s) {
        final url = s['url']?.toString() ?? s['link']?.toString() ?? '';
        final gated = url.contains('goodstream.cc/download/');
        return DirectLink(
          url: url,
          label: (s['label'] ?? s['quality'] ?? 'Source').toString(),
          oneClick: false,
          headers: Map<String, String>.from(snapshot),
          fileName: _fileNameFromUrl(url),
          requiresCaptcha: gated,
          verifyUrl: gated ? url : null,
        );
      }

      Future<({DirectLink link, String src})> resolveOne(Map s) async {
        final url = s['url']?.toString() ?? s['link']?.toString() ?? '';
        String label = (s['label'] ?? s['quality'] ?? 'Source').toString();
        var oneClick = false;
        String? name;
        var resolvedUrl = url;
        // goodstream never exposes a direct file: its STREAMSVR button
        // leads to a pkayprek article gated by a Google reCAPTCHA, and
        // only the POSTed form returns the signed yourfilecloudkh URL.
        // Mark it for the visible verification sheet instead of burning
        // the 20 s resolver budget on a page that cannot be solved
        // headlessly.
        if (url.contains('goodstream.cc/download/')) {
          final link = DirectLink(
            url: url,
            label: label,
            headers: Map<String, String>.from(snapshot),
            requiresCaptcha: true,
            verifyUrl: url,
          );
          return (link: link, src: url);
        }
        try {
          final r = await resolve(url).timeout(
            perSource,
            onTimeout: () => (link: url, one: false, name: null as String?),
          );
          if (r.link.isNotEmpty) resolvedUrl = r.link;
          oneClick = r.one;
          name = r.name;
        } catch (_) {
          // Tag: resolve-fail — keep raw url, default label.
        }
        var cleanName = name?.trim() ?? '';
        int? namedSize;
        final sizeTag = RegExp(r'\s*\[([^\]]+)\]\s*$').firstMatch(cleanName);
        if (sizeTag != null) {
          final parsed = _parseByteSizeValue(sizeTag.group(1));
          if (parsed != null) {
            namedSize = parsed;
            cleanName = cleanName.substring(0, sizeTag.start).trim();
          }
        }
        final tag = _cleanFileTag(cleanName);
        if (tag != null) label += ' ($tag)';
        final namedFile =
            (tag != null &&
                RegExp(
                  r'\.(mp4|mkv|webm|mov|avi|zip)$',
                  caseSensitive: false,
                ).hasMatch(tag))
            ? tag
            : null;
        final original = namedFile ?? _fileNameFromUrl(resolvedUrl);
        final link = DirectLink(
          url: resolvedUrl,
          label: label,
          oneClick: oneClick,
          headers: Map<String, String>.from(snapshot),
          sizeBytes: namedSize,
          fileName: original,
        );
        if (link.oneClick) {
          try {
            await _probe(_dio, link).timeout(const Duration(seconds: 10));
          } catch (_) {}
        }
        return (link: link, src: url);
      }

      final ctl = StreamController<LinkEvent>();
      var next = 0;
      var active = 0;
      var finished = 0;

      void emitResult(({DirectLink link, String src}) r) {
        if (ctl.isClosed) return;
        final link = r.link;
        if (!link.oneClick && adRe.hasMatch(link.url)) {
          dropped++;
          return;
        }
        // Failed/unresolved sources are not downloadable in-app. Hide
        // them entirely instead of surfacing them as external providers.
        if (!link.oneClick && !link.requiresCaptcha) {
          dropped++;
          debugPrint(
            '[dl] hide unresolved host=${Uri.tryParse(link.url)?.host ?? "?"}',
          );
          return;
        }
        final dKey =
            '${(link.fileName ?? link.url).toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim()}|${link.sizeBytes ?? 0}';
        final existing = byKey[dKey];
        if (existing != null) {
          // Same file from another entry: remember the mirror so a
          // 403/early failure can switch to it instead of dying.
          if (link.url.isNotEmpty &&
              link.url != existing.url &&
              !existing.alternates.contains(link.url)) {
            existing.alternates.add(link.url);
          }
          dupes++;
          return;
        }
        byKey[dKey] = link;
        ctl.add(LinkFound(link, 'viduki'));
        debugPrint(
          '[dl] links resolve label=${link.label.length > 120 ? link.label.substring(0, 120) : link.label} oneClick=${link.oneClick} host=${Uri.tryParse(r.src)?.host ?? "?"}',
        );
      }

      void pump() {
        while (active < maxActive && next < pending.length) {
          final s = pending[next++];
          active++;
          final Future<({DirectLink link, String src})> fut =
              DateTime.now().isAfter(budgetEnd)
              ? Future.value((
                  link: rawLink(s),
                  src: s['url']?.toString() ?? s['link']?.toString() ?? '',
                ))
              : resolveOne(s);
          fut.then(emitResult).catchError((_) {}).whenComplete(() {
            active--;
            finished++;
            if (!ctl.isClosed) {
              ctl.add(
                LinkStatus('Resolving links… $finished/${pending.length}'),
              );
            }
            if (next >= pending.length && active == 0) {
              ctl.close();
            } else {
              pump();
            }
          });
        }
      }

      pump();
      yield* ctl.stream;
      // Warm the 15-minute link cache even for callers that consume the
      // stream directly (details sheet, player). Without this only
      // [links] used to populate it, so re-opening the download sheet
      // always re-resolved from scratch.
      if (byKey.isNotEmpty) {
        try {
          final now = DateTime.now();
          _linkCache.removeWhere(
            (_, v) => now.difference(v.at) > _linkCacheTtl,
          );
          _linkCache[cacheKey] = (
            links: List<DirectLink>.from(byKey.values),
            at: now,
          );
        } catch (_) {}
      }
      debugPrint('[dl] links dropped=$dropped dupes=$dupes');
    } on DecryptFailure catch (e) {
      debugPrint('viduki failed: $e');
      yield LinkError(e.message, copyDebug: e.debug);
    } catch (e) {
      debugPrint('viduki failed: $e');
      var msg = e.toString();
      const prefix = 'Exception: ';
      if (msg.startsWith(prefix)) {
        msg = msg.substring(prefix.length).trim();
      }
      if (msg.isEmpty || msg == 'Exception') {
        msg = 'No sources for this title';
      }
      yield LinkError(msg);
    } finally {
      yield LinkStatus('Done');
    }
  }

  Future<List<DirectLink>> links({
    required int tmdbId,
    required String mediaType,
    int? season,
    int? episode,
    bool refresh = false,
  }) async {
    final cacheKey = _cacheKey(
      tmdbId: tmdbId,
      mediaType: mediaType,
      season: season,
      episode: episode,
    );
    if (!refresh) {
      try {
        final cached = _linkCache[cacheKey];
        if (cached != null &&
            DateTime.now().difference(cached.at) < _linkCacheTtl &&
            cached.links.isNotEmpty) {
          debugPrint('[dl] links cache hit');
          return List<DirectLink>.from(cached.links);
        }
      } catch (_) {}
    }
    final found = <DirectLink>[];
    LinkError? firstError;
    LinkError? decryptError;
    // NOTE: oneClick verification (_probe HEAD check) is applied inside
    // linksStream before each LinkFound is emitted, so every link collected
    // here has already been probed in final yield order; no re-probe here to
    // avoid double HEAD latency. Cached hits below reuse probed entries.
    await for (final e in linksStream(
      tmdbId: tmdbId,
      mediaType: mediaType,
      season: season,
      episode: episode,
      refresh: refresh,
    )) {
      if (e is LinkFound) {
        found.add(e.link);
      } else if (e is LinkError) {
        firstError ??= e;
        if (e.copyDebug != null) decryptError ??= e;
      }
    }
    if (found.isNotEmpty) {
      try {
        final now = DateTime.now();
        _linkCache.removeWhere((_, v) => now.difference(v.at) > _linkCacheTtl);
      } catch (_) {}
      try {
        _linkCache[cacheKey] = (
          links: List<DirectLink>.from(found),
          at: DateTime.now(),
        );
      } catch (_) {}
      return found;
    }
    if (decryptError != null) {
      throw DecryptFailure(decryptError.message, decryptError.copyDebug ?? {});
    }
    if (firstError != null) throw Exception(firstError.message);
    throw Exception('No sources for this title yet.');
  }

  Future<Map<String, dynamic>> decrypt(
    Map<String, dynamic> enc,
    String token, {
    String? endpoint,
  }) async {
    final String tokenHex = token.toString();
    final String ivHex = enc['iv']?.toString() ?? '';
    final String ctFull = (enc['ct'] ?? enc['data'])?.toString() ?? '';
    final String tagHex =
        (enc['tag'] ?? enc['mac'] ?? enc['authTag'])?.toString() ?? '';
    Map<String, String> debugMap() => {
      'token': tokenHex,
      'iv': ivHex,
      'ct': ctFull,
      'tag': tagHex,
      'endpoint': endpoint ?? '',
    };
    try {
      debugPrint(
        '[dl] decrypt ctLen=${ctFull.length} ivLen=${ivHex.length} '
        'tagLen=${tagHex.length} tokenLen=${tokenHex.length}',
      );
      final out = await WasmDecryptor.instance.decrypt(enc: enc, token: token);
      if (out['sources'] is! List) {
        throw DecryptFailure('WASM returned no sources.', debugMap());
      }
      debugPrint('[dl] decrypt ok sources=${(out['sources'] as List).length}');
      return out;
    } on DecryptFailure {
      rethrow;
    } catch (e) {
      var msg = e.toString();
      const prefix = 'Exception: ';
      if (msg.startsWith(prefix)) {
        msg = msg.substring(prefix.length).trim();
      }
      const badState = 'Bad state: ';
      if (msg.startsWith(badState)) {
        msg = msg.substring(badState.length).trim();
      }
      if (msg.isEmpty || msg == 'Exception') {
        msg = 'WASM decrypt failed.';
      }
      throw DecryptFailure(msg, debugMap());
    }
  }

  String _rot13(String s) {
    final units = s.codeUnits.map((c) {
      if (c >= 0x61 && c <= 0x7A) return 0x61 + ((c - 0x61 + 13) % 26);
      if (c >= 0x41 && c <= 0x5A) return 0x41 + ((c - 0x41 + 13) % 26);
      return c;
    }).toList();
    return String.fromCharCodes(units);
  }

  String _b64d(String s) {
    var t = s.trim();
    t += '=' * ((4 - t.length % 4) % 4);
    return utf8.decode(base64.decode(t));
  }

  Future<({String link, bool one, String? name})> resolve(String url) async {
    Map<String, String> snap() => Map<String, String>.from(_h);
    Options textOpts() => Options(
      headers: {...snap(), 'Cache-Control': 'no-cache', 'Pragma': 'no-cache'},
      responseType: ResponseType.plain,
      sendTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 15),
      extra: const <String, dynamic>{'noRetry': true},
    );

    // Ad/landing pages that hide the real file behind an obfuscated
    // payload (greenmotors.club, gamerxyt, …). Several known recipes:
    //   a) greenmotors: s('o','<payload>') double base64/rot13 JSON.
    //   b) link-locker: sessionStorage.setItem('xl', <dest>).
    //   c) plain atob('<base64-of-url>').
    //   d) an embedded hubcloud/hubdrive url.
    //   e) a JS/meta redirect target.
    const adMarkers = ['greenmotors', 'gamerxyt'];
    if (adMarkers.any(url.contains)) {
      debugPrint('[dl] resolve ad-page url=$url');
      try {
        final page =
            (await _dio.get(url, options: textOpts())).data?.toString() ?? '';
        debugPrint('[dl] resolve ad-page pageLen=${page.length}');

        // (a) greenmotors-style double-encoded payload.
        final m = RegExp(r"s\('o','([^']+)'").firstMatch(page);
        if (m != null) {
          final v = m.group(1)!;
          try {
            final inner = jsonDecode(_b64d(_rot13(_b64d(_b64d(v))))) as Map;
            final dest = _b64d(inner['o'].toString());
            if (dest.isNotEmpty) {
              final head = dest.length > 160 ? dest.substring(0, 160) : dest;
              debugPrint('[dl] resolve ad-page payload=ok dest=$head');
              final chained =
                  dest.contains('hubcloud.') ||
                  RegExp(r'hubdrive\.[a-z]{2,}/file/').hasMatch(dest) ||
                  dest.contains('filesdl.in/cloud/') ||
                  adMarkers.any(dest.contains);
              if (chained) return await resolve(dest);
              return (link: dest, one: false, name: null);
            }
          } catch (_) {
            debugPrint('[dl] resolve ad-page payload=decode-fail');
          }
        }

        // (b) link-locker: sessionStorage.setItem('xl', <dest>).
        final xl = RegExp(
          r"""setItem\(\s*['"]xl['"]\s*,\s*(?:atob\(\s*)?['"]([^'"]+)['"]""",
        ).firstMatch(page);
        if (xl != null) {
          final raw = xl.group(1)!;
          var dest = raw;
          if (!dest.startsWith('http')) {
            try {
              dest = _b64d(raw);
            } catch (_) {
              dest = raw;
            }
          }
          if (dest.startsWith('http')) {
            debugPrint('[dl] resolve ad-page xl=ok');
            return await resolve(dest);
          }
        }

        // (c) any atob('<base64-of-url>').
        for (final a in RegExp(
          r"""atob\(\s*['"]([^'"]+)['"]""",
        ).allMatches(page)) {
          try {
            final d = _b64d(a.group(1)!);
            if (d.startsWith('http')) {
              debugPrint('[dl] resolve ad-page atob=ok');
              return await resolve(d);
            }
          } catch (_) {}
        }

        // (d) an embedded hubcloud/hubdrive url.
        final hub = RegExp(
          "https?://[^\"'\\s<>]*(?:hubcloud|hubdrive)[^\"'\\s<>]*",
        ).firstMatch(page);
        if (hub != null) {
          debugPrint('[dl] resolve ad-page hub-url=ok');
          return await resolve(hub.group(0)!);
        }

        // (e) a JS/meta redirect target.
        final redir = RegExp(
          r"""(?:location(?:\.href)?|content)\s*=\s*['"](https?://[^'"]+)['"]""",
        ).firstMatch(page);
        if (redir != null) {
          debugPrint('[dl] resolve ad-page redirect=ok');
          return await resolve(redir.group(1)!);
        }

        // Diagnostics: where the payload might live.
        final si = page.indexOf('setItem');
        if (si >= 0) {
          var a = si - 60;
          if (a < 0) a = 0;
          var b = si + 260;
          if (b > page.length) b = page.length;
          debugPrint('[dl] ad-page setItem> ${page.substring(a, b)}');
        } else {
          final n = page.length < 400 ? page.length : 400;
          debugPrint('[dl] ad-page head> ${page.substring(0, n)}');
        }
        final ext = RegExp(r"""<script[^>]+src=['"]([^'"]+)['"]""")
            .allMatches(page)
            .map((e) => e.group(1))
            .take(8)
            .join(' ');
        debugPrint('[dl] ad-page scripts> $ext');
        debugPrint('[dl] resolve ad-page hit=none');
        return (link: url, one: false, name: null);
      } catch (_) {
        debugPrint('[dl] resolve ad-page err');
        return (link: url, one: false, name: null);
      }
    }

    // HubDrive is a thin wrapper around a HubCloud drive page, and its
    // TLD rotates (hubdrive.pics → hubdrive.bar → …). Match the host
    // family and pull the embedded hubcloud link out of the page.
    if (RegExp(r'hubdrive\.[a-z]{2,}/file/').hasMatch(url)) {
      try {
        final page =
            (await _dio.get(url, options: textOpts())).data?.toString() ?? '';
        final m = RegExp("https?://[^\"'\\s<>]*hubcloud[^\"'\\s<>]*")
            .firstMatch(page);
        if (m == null) {
          return (link: url, one: false, name: null);
        }
        return await resolve(m.group(0)!);
      } catch (_) {
        return (link: url, one: false, name: null);
      }
    }

    // links.kmhd.me (Katmovies) hides every /file/<id> behind a one-click
    // interstitial. GET /file/<id> → /locked?redirect=<b64>; POST the
    // SvelteKit `?/unlock` action (empty form) sets a one-shot
    // `unlocked=true` cookie; the next GET embeds `upload_links` and the
    // current mirror bases. hubdrive_res is a HubCloud drive id, so
    // recurse into the hubcloud branch above and let it produce the file.
    if (RegExp(
      r'^https?://links\.kmhd\.[a-z]{2,}/file/',
      caseSensitive: false,
    ).hasMatch(url)) {
      try {
        var page =
            (await _dio.get(url, options: textOpts())).data?.toString() ?? '';
        var mirrors = kmhdMirrorLinks(page);
        if (mirrors.isEmpty) {
          final rawAction = RegExp(r'''action="([^"]+)"''')
              .firstMatch(page)
              ?.group(1);
          if (rawAction == null) {
            debugPrint('[dl] resolve kmhd locked=no-action');
            return (link: url, one: false, name: null);
          }
          final origin = Uri.parse(url).origin;
          final action = _unescape(rawAction);
          final actionUrl = Uri.parse(action).hasScheme
              ? action
              : Uri.parse('$origin/locked').resolve(action).toString();
          final post = await _dio.post(
            actionUrl,
            data: '',
            options: Options(
              headers: {
                ...snap(),
                'Content-Type': 'application/x-www-form-urlencoded',
                'Origin': origin,
                'Referer': '$origin/locked',
              },
              responseType: ResponseType.plain,
              followRedirects: false,
              validateStatus: (_) => true,
              sendTimeout: const Duration(seconds: 15),
              receiveTimeout: const Duration(seconds: 15),
              extra: const <String, dynamic>{'noRetry': true},
            ),
          );
          final setCookies = post.headers['set-cookie'] ?? const <String>[];
          final unlocked = setCookies.any(
            (c) =>
                c.toLowerCase().startsWith('unlocked=') &&
                !c.toLowerCase().contains('max-age=0'),
          );
          debugPrint(
            '[dl] resolve kmhd unlock=${unlocked ? 'ok' : 'miss'} '
            'status=${post.statusCode}',
          );
          final cookie = snap()['Cookie'];
          page =
              (await _dio.get(
                url,
                options: Options(
                  headers: {
                    ...snap(),
                    if (unlocked)
                      'Cookie': (cookie == null || cookie.isEmpty)
                          ? 'unlocked=true'
                          : '$cookie; unlocked=true',
                  },
                  responseType: ResponseType.plain,
                  sendTimeout: const Duration(seconds: 15),
                  receiveTimeout: const Duration(seconds: 15),
                  extra: const <String, dynamic>{'noRetry': true},
                ),
              )).data?.toString() ??
              '';
          mirrors = kmhdMirrorLinks(page);
        }
        if (mirrors.isEmpty) {
          debugPrint('[dl] resolve kmhd hit=none');
          return (link: url, one: false, name: null);
        }
        final host = Uri.tryParse(mirrors.first)?.host ?? '?';
        debugPrint('[dl] resolve kmhd mirrors=${mirrors.length} first=$host');
        return await resolve(mirrors.first);
      } catch (_) {
        debugPrint('[dl] resolve kmhd err');
        return (link: url, one: false, name: null);
      }
    }

    if (url.contains('filesdl.in/cloud/')) {
      try {
        final page =
            (await _dio.get(url, options: textOpts())).data?.toString() ?? '';
        final zRe = RegExp(
          r"<a href='(https:\/\/fffast\.filesdl\.in\/zdownload\.php[^']+)'[^>]*>Direct Download",
        );
        final zMatch = zRe.firstMatch(page);
        if (zMatch == null) {
          return (link: url, one: false, name: null);
        }
        final z = _unescape(zMatch.group(1)!);
        try {
          final r = await _dio.get(
            z,
            options: Options(
              headers: {
                ...snap(),
                'Cache-Control': 'no-cache',
                'Pragma': 'no-cache',
              },
              followRedirects: false,
              sendTimeout: const Duration(seconds: 15),
              receiveTimeout: const Duration(seconds: 15),
              validateStatus: (_) => true,
            ),
          );
          final status = r.statusCode ?? 0;
          if (status >= 300 && status < 400) {
            final loc = r.headers.value('location') ?? '';
            if (loc.isNotEmpty) {
              return (link: _unescape(loc), one: true, name: null);
            }
          }
        } catch (_) {
          // Fall through to normal GET below.
        }
        final zPage =
            (await _dio.get(z, options: textOpts())).data?.toString() ?? '';
        final gRe = RegExp(
          "https:\\/\\/video-downloads\\.googleusercontent\\.com\\/[^\"'<>\\s]+",
        );
        final gMatch = gRe.firstMatch(zPage);
        if (gMatch != null) {
          return (link: _unescape(gMatch.group(0)!), one: true, name: null);
        }
        return (link: url, one: false, name: null);
      } catch (_) {
        return (link: url, one: false, name: null);
      }
    }

    if (url.contains('hubcloud.')) {
      bool cfCleared = false;
      Future<String> fetchText(String u) async {
        cfCleared = false;
        try {
          return (await _dio.get(u, options: textOpts())).data?.toString() ??
              '';
        } on DioException catch (e) {
          final status = e.response?.statusCode;
          if (status == 401 ||
              status == 403 ||
              status == 429 ||
              status == 451 ||
              status == 503) {
            await clearCf(u, force: true);
            cfCleared = true;
            return (await _dio.get(u, options: textOpts())).data?.toString() ??
                '';
          }
          rethrow;
        }
      }

      final driveHost = Uri.tryParse(url)?.host ?? '?';
      String page;
      try {
        page = await fetchText(url);
      } catch (_) {
        debugPrint(
          '[dl] resolve hubcloud drive=$driveHost hopFound=false hopStatus=fail',
        );
        debugPrint('[dl] resolve hubcloud hit=none');
        rethrow;
      }
      final driveStatus = cfCleared ? 'cf-cleared' : 'ok';
      ({String link, String kind})? extractStrong(String html) {
        // `fsl` is the green download button. Attribute order varies
        // (`href` may precede `id`), so pull the tag first, then href.
        final fslTag = RegExp(r'''<a\b[^>]*\bid="fsl"[^>]*>''')
            .firstMatch(html)
            ?.group(0);
        final fslMatch = fslTag == null
            ? null
            : RegExp(r'''href="([^"]+)"''').firstMatch(fslTag);
        if (fslMatch != null) {
          final raw = fslMatch.group(1)!;
          final link = _unescape(raw);
          debugPrint(
            '[dl] resolve fsl rawLen=${raw.length} finalLen=${link.length} same=${raw == link} amp=${link.contains('&amp;')} semi=${link.contains(';')}',
          );
          return (link: link, kind: 'fsl');
        }
        final r2Re = RegExp(
          r'''(https:\/\/[a-z0-9.\-]*r2\.cloudflarestorage\.com\/[^"'\s<>]+)''',
        );
        final r2Match = r2Re.firstMatch(html);
        if (r2Match != null) {
          final raw = r2Match.group(1)!;
          final link = _unescape(raw);
          debugPrint(
            '[dl] resolve r2 rawLen=${raw.length} finalLen=${link.length} same=${raw == link} amp=${link.contains('&amp;')} semi=${link.contains(';')}',
          );
          return (link: link, kind: 'r2');
        }
        final gpdlRe = RegExp(
          r'''(https://gpdl\.hubcloud\.ist/\?id=[^"'\s<>]+)''',
        );
        final gpdlMatch = gpdlRe.firstMatch(html);
        if (gpdlMatch != null) {
          return (link: _unescape(gpdlMatch.group(1)!), kind: 'gpdl');
        }
        return null;
      }

      // Worker/DDL candidates (gamerxyt.com/hubcloud.php gateway pages):
      // green "Download File [size]" buttons on *.workers.dev hosts
      // (cloudserver/jioservers/ZipDisk — resume supported), plus the
      // 10Gbps pixel mirror as a last-resort fallback. The worker pool
      // rotates and sometimes lists dead hosts ("Coming Soon" stubs), so
      // collect every candidate and probe until one serves a file.
      // NOTE: a hubcloud.php anchor is just the gateway itself (would loop).
      ({List<String> workers, String? pixel}) scanCandidates(String html) {
        final pref = <String>[];
        final rest = <String>[];
        String? pixel;
        for (final a in RegExp(
          r'''<a\b[^>]*?href="([^"]+)"[^>]*>([\s\S]{0,300}?)</a>''',
        ).allMatches(html)) {
          final href = _unescape(a.group(1)!);
          final label = a.group(2)!.toLowerCase();
          if (href.contains('workers.dev')) {
            if (href.contains('cloudserver') ||
                label.contains('zipdisk') ||
                label.contains('resume')) {
              if (!pref.contains(href)) pref.add(href);
            } else if (!rest.contains(href)) {
              rest.add(href);
            }
          } else if (pixel == null && href.contains('pixel.hubcloud.ist')) {
            pixel = href;
          }
        }
        return (workers: <String>[...pref, ...rest], pixel: pixel);
      }

      // Lightweight ranged GET: returns file metadata when the candidate
      // actually serves a file (not an HTML/XML stub or a playlist).
      Future<({String ct, int size, String name})?> probeWorker(
        String href,
      ) async {
        final host = Uri.tryParse(href)?.host ?? '?';
        try {
          final hc = HttpClient();
          hc.connectionTimeout = const Duration(seconds: 8);
          try {
            final req = await hc.getUrl(Uri.parse(href));
            req.headers.set('range', 'bytes=0-65535');
            final rs = await req.close().timeout(const Duration(seconds: 12));
            final status = rs.statusCode;
            final ct = (rs.headers.value('content-type') ?? '')
                .toLowerCase()
                .trim();
            final cl =
                int.tryParse(rs.headers.value('content-length') ?? '') ?? 0;
            final cr = rs.headers.value('content-range') ?? '';
            final cd = (rs.headers.value('content-disposition') ?? '').trim();
            final bytes = await rs
                .expand((chunk) => chunk)
                .take(65536)
                .fold<List<int>>(<int>[], (a, b) => a..add(b))
                .timeout(const Duration(seconds: 10));
            final isVideoish =
                ct.contains('video/') ||
                ct.contains('octet-stream') ||
                ct.contains('x-matroska') ||
                ct.contains('mp4') ||
                ct.contains('zip') ||
                ct.contains('x-msvideo') ||
                ct.contains('quicktime');
            final demoteDoc =
                !isVideoish &&
                (ct.contains('application/xml') || ct.contains('text/html'));
            final demoteM3u8 = ct.contains('m3u8') || ct.contains('mpegurl');
            final ok =
                (status == 200 || status == 206) &&
                !demoteDoc &&
                !demoteM3u8 &&
                (bytes.length >= 8 * 1024 || cl >= 8 * 1024);
            debugPrint(
              '[dl] resolve hubcloud cand host=$host status=$status ct=$ct ok=$ok',
            );
            if (!ok) return null;
            var total = 0;
            final cm = RegExp(r'/(\d+)\s*$').firstMatch(cr);
            if (cm != null) total = int.tryParse(cm.group(1)!) ?? 0;
            final size = total > 0 ? total : cl;
            final name = _nameFromDisposition(cd) ?? '';
            _probedMeta[href] = (ct: ct, size: size, name: name);
            return (ct: ct, size: size, name: name);
          } finally {
            try {
              hc.close(force: true);
            } catch (_) {}
          }
        } catch (_) {
          debugPrint(
            '[dl] resolve hubcloud cand host=$host status=err ok=false',
          );
          return null;
        }
      }

      // Direct-file candidates hidden in a pixel/landing page: query
      // params, JS redirects, meta refreshes, atob payloads and plain
      // file links. Ordered so real file URLs are tried first.
      List<String> pixelCandidates(String text) {
        final out = <String>[];
        void add(String? raw) {
          if (raw == null) return;
          var v = raw.trim();
          if (v.isEmpty) return;
          v = v.replaceAll(r'\/', '/').replaceAll('&amp;', '&');
          for (var k = 0; k < 2; k++) {
            try {
              final d = Uri.decodeComponent(v);
              if (d == v) break;
              v = d;
            } catch (_) {
              break;
            }
          }
          if (!v.startsWith('http')) {
            try {
              final d = utf8.decode(base64.decode(base64.normalize(v)));
              if (d.startsWith('http')) v = d;
            } catch (_) {}
          }
          if (!v.startsWith('http')) return;
          if (!out.contains(v)) out.add(v);
        }

        for (final m in RegExp(
          r'''[?&](?:link|url|u|r|target|redirect|download|file|dest)=([^&"'\s<>]+)''',
          caseSensitive: false,
        ).allMatches(text)) {
          add(m.group(1));
        }
        for (final m in RegExp(
          r'''(?:location(?:\.href)?|location\.replace|window\.location)\s*(?:=|\()\s*['"]([^'"]+)['"]''',
        ).allMatches(text)) {
          add(m.group(1));
        }
        for (final m in RegExp(
          r'''http-equiv=["']?refresh["']?[^>]*?url=([^"'>\s]+)''',
          caseSensitive: false,
        ).allMatches(text)) {
          add(m.group(1));
        }
        for (final m in RegExp(
          r'''atob\(\s*['"]([^'"]+)['"]''',
        ).allMatches(text)) {
          add(m.group(1));
        }
        for (final m in RegExp(
          r'''https?:(?:\\/\\/|//)[^"'\s<>\\]+''',
        ).allMatches(text)) {
          final u = m.group(0)!.replaceAll(r'\/', '/');
          if (_isFileLike(u)) add(u);
        }

        int rank(String u) {
          final l = u.toLowerCase();
          if (l.contains('googleusercontent.com')) return 0;
          if (l.contains('workers.dev')) return 1;
          if (l.contains('r2.cloudflarestorage.com')) return 2;
          return 3;
        }

        out.sort((a, b) => rank(a).compareTo(rank(b)));
        return out;
      }

      // The 10Gbps pixel mirror is an ad interstitial whose 302 chain
      // ends on a landing page carrying the real file behind a link
      // param, a JS redirect or an atob payload. The intermediaries
      // reject anonymous clients, so every hop reuses the resolver's UA
      // and cookies, and candidates are probed in priority order.
      Future<String?> expandPixel(String pixelUrl) async {
        final hc = HttpClient();
        hc.connectionTimeout = const Duration(seconds: 8);
        final headers = Map<String, String>.from(_h);
        final ua = headers['User-Agent'];
        if (ua != null && ua.isNotEmpty) hc.userAgent = ua;
        final cookie = headers['Cookie'];
        final referer = headers['Referer'] ?? '${Uri.parse(url).origin}/';
        final visited = <String>{};
        final found = <String>[];
        final probed = <String>{};
        try {
          var cur = pixelUrl;
          for (var hop = 0; hop < 8; hop++) {
            if (!visited.add(cur)) break;
            if (_isFileLike(cur) && !found.contains(cur)) found.add(cur);
            final req = await hc.getUrl(Uri.parse(cur));
            req.followRedirects = false;
            req.headers.set(
              'accept',
              'text/html,application/xhtml+xml,application/json;q=0.9,*/*;q=0.8',
            );
            req.headers.set('accept-language', 'en-US,en;q=0.9');
            if (cookie != null && cookie.isNotEmpty) {
              req.headers.set('cookie', cookie);
            }
            if (referer.isNotEmpty) req.headers.set('referer', referer);
            final rs = await req.close().timeout(const Duration(seconds: 12));
            final status = rs.statusCode;
            final loc = (rs.headers.value('location') ?? '').trim();
            var body = '';
            if (status >= 300 && status < 400 && loc.isNotEmpty) {
              await rs.drain<void>();
            } else {
              body = await rs
                  .transform(utf8.decoder)
                  .join()
                  .timeout(const Duration(seconds: 8));
            }
            debugPrint(
              '[dl] resolve pixel host=${Uri.tryParse(cur)?.host ?? '?'} '
              'status=$status len=${body.length} loc=${loc.isNotEmpty}',
            );
            for (final c in pixelCandidates('$loc $body')) {
              if (!found.contains(c)) found.add(c);
            }
            for (final c in List<String>.from(found)) {
              // Probe each candidate once: repeated range requests from
              // the same IP can trip the mirrors' rate limits.
              if (!probed.add(c)) continue;
              if (await probeWorker(c) != null) return c;
            }
            if (status >= 300 && status < 400 && loc.isNotEmpty) {
              cur = Uri.parse(cur).resolve(loc).toString();
              continue;
            }
            break;
          }
        } catch (_) {
          // Fall through to the best unprobed candidate.
        } finally {
          try {
            hc.close(force: true);
          } catch (_) {}
        }
        return found.isEmpty ? null : found.first;
      }

      // `fsl`/`r2` are the file itself; `gpdl` is an ad interstitial that
      // 302s through a workers.dev hop to a landing page whose `link`
      // param is the real file (no range support). Expand it like pixel.
      Future<({String link, bool one, String? name})?> resolveHit(
        ({String link, String kind}) hit,
        String base,
      ) async {
        var link = hit.link;
        if (link.startsWith('/')) link = Uri.parse(base).origin + link;
        if (hit.kind != 'gpdl') return (link: link, one: true, name: null);
        final g = await expandPixel(link);
        if (g == null) return null;
        final ok = await probeWorker(g) != null;
        debugPrint('[dl] resolve hubcloud gpdl=$ok');
        return (link: g, one: ok, name: null);
      }

      final hopRe = RegExp(
        r'''((?:https?:\/\/[^"' ]+)?\/hubcloud\.php\?host=hubcloud&id=([^&]+)&token=([^"' ]+))''',
      );
      final hopMatch = hopRe.firstMatch(page);
      final hopFound = hopMatch != null;
      final driveHit = extractStrong(page);
      if (driveHit != null) {
        final hit = await resolveHit(driveHit, url);
        if (hit != null) {
          debugPrint(
            '[dl] resolve hubcloud drive=$driveHost hopFound=$hopFound hopStatus=$driveStatus',
          );
          debugPrint('[dl] resolve hubcloud hit=${driveHit.kind}');
          return hit;
        }
      }
      final driveCands = scanCandidates(page);
      final probeEnd = DateTime.now().add(const Duration(seconds: 18));
      for (final w in driveCands.workers.take(8)) {
        if (DateTime.now().isAfter(probeEnd)) break;
        if (await probeWorker(w) != null) {
          debugPrint(
            '[dl] resolve hubcloud drive=$driveHost hopFound=$hopFound hopStatus=$driveStatus',
          );
          debugPrint('[dl] resolve hubcloud hit=worker');
          return (link: w, one: true, name: null);
        }
      }
      String? pixel = driveCands.pixel;
      String? hop;
      var hopStatus = driveStatus;
      var hopWorkers = const <String>[];
      if (hopMatch != null) {
        hop = hopMatch.group(1)!;
        if (hop.startsWith('/')) {
          hop = Uri.parse(url).origin + hop;
        }
        try {
          final hopPage = await fetchText(hop);
          hopStatus = cfCleared ? 'cf-cleared' : 'ok';
          // Gateway pages (gamerxyt.com/hubcloud.php) usually carry the
          // signed r2 file or the gpdl proxy directly; use it instead of
          // probing worker stubs / the pixel mirror.
          final hopHit = extractStrong(hopPage);
          if (hopHit != null) {
            final hit = await resolveHit(hopHit, hop);
            if (hit != null) {
              debugPrint(
                '[dl] resolve hubcloud drive=$driveHost hopFound=true hopStatus=$hopStatus',
              );
              debugPrint('[dl] resolve hubcloud hit=hop-${hopHit.kind}');
              return hit;
            }
          }
          final hopCands = scanCandidates(hopPage);
          hopWorkers = hopCands.workers;
          pixel ??= hopCands.pixel;
          if (hopWorkers.isEmpty && pixel == null) {
            debugPrint(
              '[dl] resolve hubcloud drive=$driveHost hopFound=true hopStatus=$hopStatus',
            );
            debugPrint(
              '[dl] resolve hubcloud hopLen=${hopPage.length} wdev=${hopPage.contains('workers.dev')} zip=${hopPage.contains('.zip')} pix=${hopPage.contains('pixel.hubcloud.ist')}',
            );
          }
        } catch (_) {
          hopStatus = 'fail';
        }
      }
      for (final w in hopWorkers.take(8)) {
        if (DateTime.now().isAfter(probeEnd)) break;
        if (await probeWorker(w) != null) {
          debugPrint(
            '[dl] resolve hubcloud drive=$driveHost hopFound=true hopStatus=$hopStatus',
          );
          debugPrint('[dl] resolve hubcloud hit=worker');
          return (link: w, one: true, name: null);
        }
      }
      if (hopWorkers.isNotEmpty) {
        debugPrint(
          '[dl] resolve hubcloud drive=$driveHost hopFound=true hopStatus=$hopStatus',
        );
        debugPrint('[dl] resolve hubcloud hit=worker-dead');
      }
      if (pixel != null) {
        String? g;
        for (var attempt = 0; attempt < 2 && g == null; attempt++) {
          g = await expandPixel(pixel);
        }
        if (g != null) {
          final ok = await probeWorker(g) != null;
          debugPrint('[dl] resolve hubcloud drive=$driveHost pixel-gcs=$ok');
          debugPrint(
            '[dl] resolve hubcloud hit=${ok ? 'pixel-gcs' : 'pixel-gcs-raw'}',
          );
          return (link: g, one: ok, name: null);
        }
      }
      final fallback = pixel ?? (hopStatus != 'fail' ? hop : null) ?? url;
      debugPrint(
        '[dl] resolve hubcloud drive=$driveHost hopFound=$hopFound hopStatus=$hopStatus',
      );
      debugPrint(
        '[dl] resolve hubcloud hit=${fallback == url ? 'drive-raw' : 'hop-raw'}',
      );
      return (link: fallback, one: false, name: null);
    }

    if (url.contains('bbupload.to/download?v=')) {
      final v =
          Uri.parse(url).queryParameters['v'] ??
          RegExp(r'[?&]v=([^&]+)').firstMatch(url)?.group(1) ??
          '';
      final res = await _dio.get(
        'https://download.bbupload.to/ajax.php?action=getdownload&data=$v',
        options: Options(
          headers: {
            ...snap(),
            'Cache-Control': 'no-cache',
            'Pragma': 'no-cache',
          },
          responseType: ResponseType.json,
          sendTimeout: const Duration(seconds: 15),
          receiveTimeout: const Duration(seconds: 15),
        ),
      );
      final data = res.data;
      final root = _mapFromJson(data) ?? <String, dynamic>{};
      final inner = _mapFromJson(root['data']);
      final nested = _mapFromJson(inner?['data']);
      final maps = <Map<String, dynamic>>[
        root,
        ?inner,
        ?nested,
        ?_mapFromJson(root['result']),
        ?_mapFromJson(inner?['result']),
        ?_mapFromJson(root['file']),
        ?_mapFromJson(inner?['file']),
        ?_mapFromJson(nested?['file']),
      ];
      final link =
          (maps
                  .map((m) => m['downloadUrl'] ?? m['download_url'] ?? m['url'])
                  .firstWhere(
                    (v) => v != null && v.toString().isNotEmpty,
                    orElse: () => null,
                  ))
              ?.toString() ??
          '';
      String? file;
      int? size;
      for (final m in maps) {
        file ??= _cleanFileTag(
          m['fileName'] ??
              m['filename'] ??
              m['file_name'] ??
              m['name'] ??
              m['title'],
        );
        size ??= _parseByteSizeValue(
          m['fileSize'] ??
              m['filesize'] ??
              m['file_size'] ??
              m['size'] ??
              m['bytes'] ??
              m['contentLength'] ??
              m['content_length'],
        );
        if (file != null && size != null) break;
      }
      final name = <String>[
        ?file,
        if (size != null) '[${_fmtSize(size)}]',
      ].join(' ');
      return (link: link, one: true, name: name.isEmpty ? null : name);
    }

    if (url.contains('a.111477.xyz/')) {
      try {
        try {
          await clearCf('https://p.111477.xyz/');
        } catch (_) {}
        final r = await _dio.get(
          url,
          options: Options(
            headers: snap(),
            followRedirects: false,
            sendTimeout: const Duration(seconds: 15),
            receiveTimeout: const Duration(seconds: 15),
            validateStatus: (_) => true,
          ),
        );
        String loc = '';
        try {
          final vals = r.headers['location'];
          if (vals != null && vals.isNotEmpty) {
            loc = vals.first.toString();
          }
          if (loc.isEmpty) {
            loc = r.headers.value('location') ?? '';
          }
        } catch (_) {}
        if (loc.isNotEmpty) {
          return (link: loc, one: true, name: null);
        }
        return (link: url, one: true, name: null);
      } catch (_) {
        return (link: url, one: true, name: null);
      }
    }

    final oc =
        url.contains('r2') ||
        url.contains('googleusercontent') ||
        url.contains('.mp4') ||
        url.contains('.mkv');
    return (link: url, one: oc, name: null);
  }
}

/// True when [u] points at something that can be served as a file — a
/// mirror host or an explicit media/archive extension. Used to rank and
/// probe candidates extracted from pixel/landing pages.
bool _isFileLike(String u) {
  final l = u.toLowerCase();
  if (!l.startsWith('http')) return false;
  if (l.contains('googleusercontent.com') ||
      l.contains('workers.dev') ||
      l.contains('r2.cloudflarestorage.com') ||
      l.contains('gpdl.hubcloud.ist')) {
    return true;
  }
  return RegExp(
    r'\.(mp4|mkv|zip|webm|avi|mov)(\?|$)',
    caseSensitive: false,
  ).hasMatch(l);
}

/// Top-level reusable Cloudflare clearance fetcher for an arbitrary host.
///
/// Same logic as [VidukiLinks.clearCf] but stateless: reads the
/// SharedPreferences 'cfjar' JSON {host: {value, ua, exp}}, honours expiry
/// unless [force], POSTs each solver '/solve-challenge' with
/// {siteurl: hostUrl, timeout: 60}, parses Set-Cookie headers for
/// cf_clearance + expires, persists the jar, and returns
/// {'Cookie': 'cf_clearance=...', 'User-Agent': ua-if-present}.
/// Returns {} on total failure (never throws).
Future<Map<String, String>> clearHostCf(
  Dio dio,
  String hostUrl, {
  bool force = false,
}) async {
  try {
    final host = Uri.parse(hostUrl).host;
    if (host.isEmpty) return {};
    const jarKey = 'cfjar';
    const fallbackExp = 1823240495;
    final prefs = await SharedPreferences.getInstance();
    if (!force) {
      try {
        final raw = prefs.getString(jarKey);
        if (raw != null && raw.isNotEmpty) {
          final jar = jsonDecode(raw) as Map<String, dynamic>;
          final entry = jar[host];
          if (entry is Map) {
            final exp = entry['exp'];
            final now = DateTime.now().millisecondsSinceEpoch;
            if (exp is num && exp.toInt() > now) {
              final value = entry['value']?.toString() ?? '';
              if (value.isNotEmpty) {
                final out = <String, String>{'Cookie': 'cf_clearance=$value'};
                final ua = entry['ua']?.toString() ?? '';
                if (ua.isNotEmpty) out['User-Agent'] = ua;
                return out;
              }
            }
          }
        }
      } catch (_) {
        // Corrupt jar: fall through to solvers.
      }
    }

    for (final solver in VidukiLinks.solvers) {
      try {
        final res = await dio.post(
          '$solver/solve-challenge',
          data: {'siteurl': hostUrl, 'timeout': 60},
          options: Options(
            sendTimeout: const Duration(seconds: 60),
            receiveTimeout: const Duration(seconds: 60),
          ),
        );

        String value = '';
        String? solverUa;
        int? expires;
        final cookiePairs = <String>[];
        final seenCookieNames = <String>{};

        // Dio 5 surfaces cookies via Set-Cookie response headers.
        // Join ALL solver cookies in order ('n1=v1; n2=v2'); cf_clearance
        // is still required for success (checked below).
        try {
          final setCookies = res.headers['set-cookie'] ?? const <String>[];
          for (final sc in setCookies) {
            final parts = sc.split(';');
            if (parts.isEmpty) continue;
            final pair = parts.first.trim();
            final eq = pair.indexOf('=');
            if (eq <= 0) continue;
            final name = pair.substring(0, eq).trim();
            if (name.isEmpty) continue;
            final cVal = pair.substring(eq + 1).trim();
            if (seenCookieNames.add(name)) {
              cookiePairs.add('$name=$cVal');
            }
            if (name != 'cf_clearance') {
              continue;
            }
            if (value.isEmpty) {
              value = cVal;
              for (final attr in parts.skip(1)) {
                final a = attr.trim();
                if (a.toLowerCase().startsWith('expires=')) {
                  try {
                    expires =
                        HttpDate.parse(a.substring(8).trim())
                            .millisecondsSinceEpoch ~/
                        1000;
                  } catch (_) {}
                }
              }
            }
          }
        } catch (_) {
          // Fall through to JSON body parsing below.
        }

        final data = res.data;
        if (data is Map) {
          solverUa = (data['user_agent'] ?? data['userAgent'])?.toString();
          final cookies = data['cookies'];
          if (cookies is List) {
            for (final c in cookies) {
              if (c is Map) {
                final n = c['name']?.toString() ?? '';
                final v = c['value']?.toString() ?? '';
                if (n.isEmpty) continue;
                if (seenCookieNames.add(n)) {
                  cookiePairs.add('$n=$v');
                }
                if (n == 'cf_clearance' && value.isEmpty) {
                  value = v;
                  final e = c['expires'] ?? c['expiry'] ?? c['exp'];
                  if (e is num) expires = e.toInt();
                  if (e is String) expires = int.tryParse(e);
                }
              }
            }
          }
          if (expires == null) {
            final e = data['expires'] ?? data['expiry'] ?? data['exp'];
            if (e is num) expires = e.toInt();
            if (e is String) expires = int.tryParse(e);
          }
        }

        if (value.isEmpty) continue;

        try {
          Map<String, dynamic> jar = {};
          final existing = prefs.getString(jarKey);
          if (existing != null && existing.isNotEmpty) {
            final decoded = jsonDecode(existing);
            if (decoded is Map<String, dynamic>) jar = decoded;
          }
          jar[host] = {
            'value': value,
            'ua': solverUa ?? VidukiLinks.ua,
            'exp': (expires ?? fallbackExp) * 1000,
          };
          await prefs.setString(jarKey, jsonEncode(jar));
        } catch (_) {
          // Jar persistence is best-effort.
        }

        final cookieHeader = cookiePairs.isNotEmpty
            ? cookiePairs.join('; ')
            : 'cf_clearance=$value';
        final out = <String, String>{'Cookie': cookieHeader};
        if (solverUa != null && solverUa.isNotEmpty) {
          out['User-Agent'] = solverUa;
        }
        return out;
      } catch (_) {
        continue;
      }
    }
  } catch (_) {
    // Fail-soft.
  }
  return {};
}
