import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// Housekeeping for throwaway files: poster/backdrop images, share
/// copies and other render scratch. Anything that has not been written
/// for [maxAge] is removed so the cache can never pile up.
///
/// Downloads live under the app's documents directory (not the cache
/// dir) and are never touched — the sweep only walks the temporary
/// cache tree.
class CacheJanitor {
  CacheJanitor._();

  /// How long an untouched cache file survives.
  static const Duration maxAge = Duration(hours: 24);

  /// Minimum gap between sweeps inside one app session.
  static const Duration minInterval = Duration(hours: 1);

  static DateTime? _lastRun;

  /// Sweeps at most once per [minInterval]. Safe to call on every boot;
  /// all IO is asynchronous and fail-soft.
  static Future<int> sweepIfDue() async {
    final now = DateTime.now();
    final last = _lastRun;
    if (last != null && now.difference(last) < minInterval) return 0;
    _lastRun = now;
    return sweep();
  }

  /// Deletes every cache file older than [maxAge]. Returns the number of
  /// files removed (0 when the platform has no temp dir).
  static Future<int> sweep() async {
    Directory? tmp;
    try {
      tmp = await getTemporaryDirectory();
    } catch (_) {
      return 0;
    }
    final removed = await purge(tmp, maxAge);
    if (removed > 0) {
      debugPrint('[cache] purged $removed stale file(s)');
    }
    return removed;
  }

  /// Recursively removes files under [dir] whose last write is older
  /// than [maxAge], then drops the directories that became empty.
  /// [dir] itself is kept.
  @visibleForTesting
  static Future<int> purge(Directory dir, Duration maxAge) async {
    if (!await dir.exists()) return 0;
    final cutoff = DateTime.now().subtract(maxAge);
    final children = <FileSystemEntity>[];
    try {
      await for (final entity in dir.list(followLinks: false)) {
        children.add(entity);
      }
    } catch (_) {
      return 0;
    }

    var removed = 0;
    for (final entity in children) {
      try {
        if (entity is File) {
          final stat = await entity.stat();
          if (stat.modified.isBefore(cutoff)) {
            await entity.delete();
            removed++;
          }
        } else if (entity is Directory) {
          removed += await purge(entity, maxAge);
          // Keep only folders that still hold something.
          final leftovers = await entity.list(followLinks: false).isEmpty;
          if (leftovers) {
            try {
              await entity.delete();
            } catch (_) {}
          }
        }
      } catch (_) {
        // Locked / vanished entries are skipped, never fatal.
      }
    }
    return removed;
  }
}
