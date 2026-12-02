import 'dart:convert';

import '../local/local_database.dart';

/// Persistent TMDB response cache. Reuses the existing `rec_cache`
/// table (key/payload/expiry) — no new tables, no migration.
///
/// Layering: providers first hit Riverpod's session cache, then this
/// persistent cache, then the network. Expired entries are still
/// served when the network fails (offline-first).

// TTLs (hours) per data kind.
const tmdbTrendingTtlHours = 6;
const tmdbListTtlHours = 12;
const tmdbDiscoverTtlHours = 24;
const tmdbDetailsTtlHours = 168; // 7 days — metadata barely changes
const tmdbSeasonTtlHours = 168;

/// Stable cache key: `tmdb:<endpoint>:<sorted params>`.
/// Region/page are part of the key so IN and US rows never collide.
String tmdbCacheKey(String endpoint, [Map<String, Object?> params = const {}]) {
  final parts = params.entries
      .where((e) => e.value != null)
      .map((e) => '${e.key}=${e.value}')
      .toList()
    ..sort();
  return 'tmdb:$endpoint:${parts.join('&')}';
}

/// Fresh cached payload, or null on miss/expiry. Never throws.
Future<Map<String, dynamic>?> readTmdbCache(
    LocalDatabase db, String key) async {
  try {
    final row = await db.recCache(key);
    if (row == null) return null;
    final expires = (row['expires_at'] as int?) ?? 0;
    if (DateTime.now().millisecondsSinceEpoch >= expires) return null;
    return jsonDecode(row['payload'] as String) as Map<String, dynamic>;
  } catch (_) {
    return null;
  }
}

/// Cached payload ignoring expiry (offline fallback). Never throws.
Future<Map<String, dynamic>?> readTmdbCacheStale(
    LocalDatabase db, String key) async {
  try {
    final row = await db.recCache(key);
    if (row == null) return null;
    return jsonDecode(row['payload'] as String) as Map<String, dynamic>;
  } catch (_) {
    return null;
  }
}

Future<void> writeTmdbCache(
  LocalDatabase db,
  String key,
  Map<String, dynamic> json, {
  required int ttlHours,
}) async {
  try {
    await db.setRecCache(key, jsonEncode(json), ttlHours: ttlHours);
  } catch (_) {}
}

/// Read-through cache: fresh entry → network (+store) → stale entry.
/// Throws only when there is nothing cached and the network fails.
Future<Map<String, dynamic>> fetchTmdbCached({
  required LocalDatabase db,
  required String key,
  required int ttlHours,
  required Future<Map<String, dynamic>> Function() fetch,
}) async {
  final hit = await readTmdbCache(db, key);
  if (hit != null) return hit;
  try {
    final fresh = await fetch();
    await writeTmdbCache(db, key, fresh, ttlHours: ttlHours);
    return fresh;
  } catch (_) {
    final stale = await readTmdbCacheStale(db, key);
    if (stale != null) return stale;
    rethrow;
  }
}
