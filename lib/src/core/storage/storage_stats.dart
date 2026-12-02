import 'package:flutter/services.dart';

/// Device storage stats from the Android side (StatFs on the data
/// partition). Returns null when unavailable (non-Android, errors).
class StorageStats {
  const StorageStats({required this.totalBytes, required this.freeBytes});
  final int totalBytes;
  final int freeBytes;

  int get usedBytes => totalBytes - freeBytes;
}

const _channel = MethodChannel('stream.movies.unloaded/storage');
Future<StorageStats?>? _cached;

Future<StorageStats?> fetchStorageStats() {
  return _cached ??= _fetch();
}

/// Uncached probe for callers that need live values (e.g. the
/// low-space cleanup loop re-checking after each deletion).
Future<StorageStats?> fetchStorageStatsNow() => _fetch();

Future<StorageStats?> _fetch() async {
  try {
    final res = await _channel.invokeMethod<Map<Object?, Object?>>('stats');
    final total = (res?['total'] as num?)?.toInt() ?? 0;
    final free = (res?['free'] as num?)?.toInt() ?? 0;
    if (total <= 0) return null;
    return StorageStats(totalBytes: total, freeBytes: free);
  } catch (_) {
    return null;
  }
}
