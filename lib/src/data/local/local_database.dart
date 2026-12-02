import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

/// Local-first database. No cloud sync.
/// Tables: watchlist, favorites, history, continue_watching,
/// recent_searches, requests, notifications.
class LocalDatabase {
  LocalDatabase._(this._db);
  final Database _db;

  static Future<LocalDatabase> open() async {
    final dir = await getDatabasesPath();
    final path = p.join(dir, 'movies_unloaded.db');
    final db = await openDatabase(
      path,
      version: 7,
      onCreate: (db, _) async {
        await db.execute('''
          CREATE TABLE watchlist(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            tmdb_id INTEGER NOT NULL,
            media_type TEXT NOT NULL,
            title TEXT NOT NULL,
            poster_path TEXT,
            created_at INTEGER NOT NULL,
            UNIQUE(tmdb_id, media_type)
          )''');
        await db.execute('''
          CREATE TABLE favorites(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            tmdb_id INTEGER NOT NULL,
            media_type TEXT NOT NULL,
            title TEXT NOT NULL,
            poster_path TEXT,
            created_at INTEGER NOT NULL,
            UNIQUE(tmdb_id, media_type)
          )''');
        await db.execute('''
          CREATE TABLE history(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            tmdb_id INTEGER NOT NULL,
            media_type TEXT NOT NULL,
            title TEXT NOT NULL,
            poster_path TEXT,
            season INTEGER,
            episode INTEGER,
            server TEXT,
            watched_at INTEGER NOT NULL
          )''');
        await db.execute('''
          CREATE TABLE continue_watching(
            tmdb_id INTEGER NOT NULL,
            media_type TEXT NOT NULL,
            title TEXT NOT NULL,
            poster_path TEXT,
            season INTEGER,
            episode INTEGER,
            position_ms INTEGER NOT NULL,
            duration_ms INTEGER NOT NULL,
            updated_at INTEGER NOT NULL,
            PRIMARY KEY (tmdb_id, media_type, season, episode)
          )''');
        await db.execute('''
          CREATE TABLE recent_searches(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            query TEXT NOT NULL UNIQUE,
            created_at INTEGER NOT NULL
          )''');
        await db.execute('''
          CREATE TABLE requests(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            request_id TEXT NOT NULL UNIQUE,
            title TEXT NOT NULL,
            media_type TEXT NOT NULL,
            tmdb_id INTEGER,
            season INTEGER,
            episode INTEGER,
            telegram_user_id TEXT,
            status TEXT NOT NULL,
            updated_at INTEGER,
            created_at INTEGER NOT NULL
          )''');
        await db.execute('''
          CREATE TABLE notifications(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            title TEXT NOT NULL,
            body TEXT NOT NULL,
            category TEXT NOT NULL,
            created_at INTEGER NOT NULL,
            read INTEGER NOT NULL DEFAULT 0,
            remote_id TEXT,
            link TEXT
          )''');
        // FCM dedupe: same push (background-persist + tap-open) lands once.
        await db.execute('''
          CREATE UNIQUE INDEX IF NOT EXISTS idx_notifications_remote
          ON notifications(remote_id) WHERE remote_id IS NOT NULL
        ''');
        await db.execute('''
          CREATE TABLE rec_cache(
            key TEXT PRIMARY KEY,
            payload TEXT NOT NULL,
            tick INTEGER NOT NULL DEFAULT 0,
            updated_at INTEGER NOT NULL,
            expires_at INTEGER NOT NULL
          )''');
      },
      onUpgrade: (db, oldV, newV) async {
        if (oldV < 7) {
          final cols = await db.rawQuery('PRAGMA table_info(notifications)');
          final names = cols.map((c) => '${c['name']}').toSet();
          if (!names.contains('link')) {
            await db.execute('ALTER TABLE notifications ADD COLUMN link TEXT');
          }
        }
        if (oldV < 6) {
          final cols = await db.rawQuery('PRAGMA table_info(notifications)');
          final names = cols.map((c) => '${c['name']}').toSet();
          if (!names.contains('remote_id')) {
            await db.execute(
              'ALTER TABLE notifications ADD COLUMN remote_id TEXT',
            );
          }
          await db.execute('''
            CREATE UNIQUE INDEX IF NOT EXISTS idx_notifications_remote
            ON notifications(remote_id) WHERE remote_id IS NOT NULL
          ''');
        }
        if (oldV < 5) {
          await db.execute('ALTER TABLE history ADD COLUMN server TEXT');
        }
        if (oldV < 4) {
          // SQLite treats NULLs in a PRIMARY KEY as distinct, so movie
          // rows (season/episode NULL) could repeat. Normalize to -1
          // and collapse duplicates, keeping the latest update.
          await db.execute(
            'UPDATE continue_watching SET season=-1 WHERE season IS NULL',
          );
          await db.execute(
            'UPDATE continue_watching SET episode=-1 WHERE episode IS NULL',
          );
          await db.execute('''
            DELETE FROM continue_watching WHERE rowid NOT IN (
              SELECT MAX(rowid) FROM continue_watching GROUP BY
                tmdb_id, media_type, season, episode
            )
          ''');
        }
        if (oldV < 3) {
          await db.execute('''
            CREATE TABLE IF NOT EXISTS rec_cache(
              key TEXT PRIMARY KEY,
              payload TEXT NOT NULL,
              tick INTEGER NOT NULL DEFAULT 0,
              updated_at INTEGER NOT NULL,
              expires_at INTEGER NOT NULL
            )''');
        }
        if (oldV < 2) {
          final cols = await db.rawQuery('PRAGMA table_info(requests)');
          final names = cols.map((c) => '${c['name']}').toSet();
          if (!names.contains('season')) {
            await db.execute('ALTER TABLE requests ADD COLUMN season INTEGER');
          }
          if (!names.contains('episode')) {
            await db.execute('ALTER TABLE requests ADD COLUMN episode INTEGER');
          }
          if (!names.contains('telegram_user_id')) {
            await db.execute(
              'ALTER TABLE requests ADD COLUMN telegram_user_id TEXT',
            );
          }
          if (!names.contains('updated_at')) {
            await db.execute(
              'ALTER TABLE requests ADD COLUMN updated_at INTEGER',
            );
          }
        }
      },
    );
    return LocalDatabase._(db);
  }

  /// Collapse pre-fix duplicates: keep the newest row per
  /// title/episode, drop the rest. Runs on provider init.
  Future<void> dedupeHistory() async {
    await _db.execute('''
      DELETE FROM history WHERE id NOT IN (
        SELECT MAX(id) FROM history GROUP BY
          tmdb_id, media_type,
          IFNULL(season, -1), IFNULL(episode, -1)
      )
    ''');
  }

  // --- Watchlist ---
  Future<void> toggleWatchlist(
    int tmdbId,
    String mediaType,
    String title,
    String? poster,
  ) async {
    final existing = await _db.query(
      'watchlist',
      where: 'tmdb_id=? AND media_type=?',
      whereArgs: [tmdbId, mediaType],
    );
    if (existing.isEmpty) {
      await _db.insert('watchlist', {
        'tmdb_id': tmdbId,
        'media_type': mediaType,
        'title': title,
        'poster_path': poster,
        'created_at': DateTime.now().millisecondsSinceEpoch,
      });
    } else {
      await _db.delete(
        'watchlist',
        where: 'tmdb_id=? AND media_type=?',
        whereArgs: [tmdbId, mediaType],
      );
    }
  }

  Future<bool> isInWatchlist(int tmdbId, String mediaType) async {
    final r = await _db.query(
      'watchlist',
      where: 'tmdb_id=? AND media_type=?',
      whereArgs: [tmdbId, mediaType],
      limit: 1,
    );
    return r.isNotEmpty;
  }

  Future<List<Map<String, Object?>>> watchlist() =>
      _db.query('watchlist', orderBy: 'created_at DESC');

  // --- Favorites ---
  Future<void> toggleFavorite(
    int tmdbId,
    String mediaType,
    String title,
    String? poster,
  ) async {
    final existing = await _db.query(
      'favorites',
      where: 'tmdb_id=? AND media_type=?',
      whereArgs: [tmdbId, mediaType],
    );
    if (existing.isEmpty) {
      await _db.insert('favorites', {
        'tmdb_id': tmdbId,
        'media_type': mediaType,
        'title': title,
        'poster_path': poster,
        'created_at': DateTime.now().millisecondsSinceEpoch,
      });
    } else {
      await _db.delete(
        'favorites',
        where: 'tmdb_id=? AND media_type=?',
        whereArgs: [tmdbId, mediaType],
      );
    }
  }

  Future<bool> isFavorite(int tmdbId, String mediaType) async {
    final r = await _db.query(
      'favorites',
      where: 'tmdb_id=? AND media_type=?',
      whereArgs: [tmdbId, mediaType],
      limit: 1,
    );
    return r.isNotEmpty;
  }

  Future<List<Map<String, Object?>>> favorites() =>
      _db.query('favorites', orderBy: 'created_at DESC');

  // --- History / continue watching ---
  Future<void> addHistory({
    required int tmdbId,
    required String mediaType,
    required String title,
    String? poster,
    int? season,
    int? episode,
    String? server,
  }) async {
    // Replace, never pile: one row per title/episode.
    await _db.delete(
      'history',
      where:
          'tmdb_id=? AND media_type=? AND '
          'IFNULL(season,-1)=IFNULL(?, -1) AND '
          'IFNULL(episode,-1)=IFNULL(?, -1)',
      whereArgs: [tmdbId, mediaType, season, episode],
    );
    await _db.insert('history', {
      'tmdb_id': tmdbId,
      'media_type': mediaType,
      'title': title,
      'poster_path': poster,
      'season': season,
      'episode': episode,
      'server': server,
      'watched_at': DateTime.now().millisecondsSinceEpoch,
    });
  }

  Future<List<Map<String, Object?>>> history() =>
      _db.query('history', orderBy: 'watched_at DESC', limit: 200);

  /// Refresh the stored server for a history row (called whenever the
  /// playing server changes and on exit, so resume uses the server
  /// actually watched — not the one selected at load time).
  Future<void> updateHistoryServer({
    required int tmdbId,
    required String mediaType,
    int? season,
    int? episode,
    required String server,
  }) async {
    await _db.update(
      'history',
      {'server': server, 'watched_at': DateTime.now().millisecondsSinceEpoch},
      where:
          'tmdb_id=? AND media_type=? AND '
          'IFNULL(season,-1)=IFNULL(?, -1) AND '
          'IFNULL(episode,-1)=IFNULL(?, -1)',
      whereArgs: [tmdbId, mediaType, season, episode],
    );
  }

  Future<void> clearHistory() => _db.delete('history');
  Future<void> removeHistory(int rowId) =>
      _db.delete('history', where: 'id=?', whereArgs: [rowId]);

  Future<void> saveProgress({
    required int tmdbId,
    required String mediaType,
    required String title,
    String? poster,
    int? season,
    int? episode,
    required int positionMs,
    required int durationMs,
  }) async {
    // Coerce NULL season/episode to -1: SQLite PKs treat NULLs as
    // distinct, which duplicated movie rows in Continue Watching.
    final s = season ?? -1;
    final e = episode ?? -1;
    await _db.insert('continue_watching', {
      'tmdb_id': tmdbId,
      'media_type': mediaType,
      'title': title,
      'poster_path': poster,
      'season': s,
      'episode': e,
      'position_ms': positionMs,
      'duration_ms': durationMs,
      'updated_at': DateTime.now().millisecondsSinceEpoch,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  /// Backfill real TMDB metadata into progress/history rows written before
  /// the player had loaded its title (legacy rows looked like
  /// `TMDB 1576389` with a blank poster).
  Future<void> updateProgressMetadata({
    required int tmdbId,
    required String mediaType,
    int? season,
    int? episode,
    required String title,
    String? poster,
  }) async {
    if (title.trim().isEmpty) return;
    final patch = <String, Object?>{
      'title': title,
      if (poster != null && poster.isNotEmpty) 'poster_path': poster,
    };
    String where() =>
        'tmdb_id=? AND media_type=? AND '
        'IFNULL(season,-1)=IFNULL(?, -1) AND '
        'IFNULL(episode,-1)=IFNULL(?, -1)';
    final args = <Object?>[tmdbId, mediaType, season, episode];
    await _db.update(
      'continue_watching',
      patch,
      where: where(),
      whereArgs: args,
    );
    await _db.update('history', patch, where: where(), whereArgs: args);
  }

  Future<List<Map<String, Object?>>> continueWatching() =>
      _db.query('continue_watching', orderBy: 'updated_at DESC', limit: 50);

  Future<void> clearProgress(int tmdbId, String mediaType) => _db.delete(
    'continue_watching',
    where: 'tmdb_id=? AND media_type=?',
    whereArgs: [tmdbId, mediaType],
  );

  // --- Searches ---
  Future<void> saveSearch(String q) async {
    await _db.insert('recent_searches', {
      'query': q,
      'created_at': DateTime.now().millisecondsSinceEpoch,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<List<String>> recentSearches() async {
    final rows = await _db.query(
      'recent_searches',
      orderBy: 'created_at DESC',
      limit: 20,
    );
    return rows.map((e) => e['query'] as String).toList();
  }

  Future<void> clearSearches() => _db.delete('recent_searches');

  // --- Requests (local mirror of Telegram request status) ---
  Future<void> upsertRequest({
    required String requestId,
    required String title,
    required String mediaType,
    int? tmdbId,
    int? season,
    int? episode,
    String? telegramUserId,
    required String status,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _db.insert('requests', {
      'request_id': requestId,
      'title': title,
      'media_type': mediaType,
      'tmdb_id': tmdbId,
      'season': season,
      'episode': episode,
      'telegram_user_id': telegramUserId,
      'status': status,
      'updated_at': now,
      'created_at': now,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> updateRequestStatus(String requestId, String status) async {
    await _db.update(
      'requests',
      {'status': status, 'updated_at': DateTime.now().millisecondsSinceEpoch},
      where: 'request_id=?',
      whereArgs: [requestId],
    );
  }

  Future<List<Map<String, Object?>>> requests() =>
      _db.query('requests', orderBy: 'created_at DESC');

  // --- Notifications (local + push) ---
  Future<void> addNotification({
    required String title,
    required String body,
    required String category,
    String? remoteId,
    String? link,
  }) async {
    await _db.insert(
      'notifications',
      {
        'title': title,
        'body': body,
        'category': category,
        'created_at': DateTime.now().millisecondsSinceEpoch,
        'read': 0,
        'remote_id': remoteId,
        'link': link,
      },
      // Same FCM id arriving twice (background persist + tap open)
      // is ignored instead of doubling the row.
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
  }

  Future<List<Map<String, Object?>>> notifications() =>
      _db.query('notifications', orderBy: 'created_at DESC', limit: 100);

  Future<void> clearLibrary() async {
    await _db.delete('watchlist');
    await _db.delete('favorites');
    await _db.delete('history');
    await _db.delete('continue_watching');
  }

  // --- Recommendation cache (country-scoped keys, TTL per entry) ---
  Future<Map<String, Object?>?> recCache(String key) async {
    final rows = await _db.query(
      'rec_cache',
      where: 'key=?',
      whereArgs: [key],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first;
  }

  Future<void> setRecCache(
    String key,
    String payload, {
    required int ttlHours,
    int tick = 0,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _db.insert('rec_cache', {
      'key': key,
      'payload': payload,
      'tick': tick,
      'updated_at': now,
      'expires_at': now + ttlHours * 3600 * 1000,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> clearRecCache() => _db.delete('rec_cache');
}

final localDbProvider = FutureProvider<LocalDatabase>((ref) async {
  final db = await LocalDatabase.open();
  await db.dedupeHistory();
  return db;
});
