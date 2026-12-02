import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'adaptive_download.dart';
import 'download_notifications.dart';
import '../../core/storage/storage_stats.dart';
import '../local/prefs.dart';
import 'viduki_links.dart';

/// Per-item download state. Fail-soft: errors land on the item
/// ([status] = failed + [error]) instead of throwing past the UI.
enum DlStatus { queued, downloading, done, failed, canceled }

class DlItem {
  DlItem({
    required this.id,
    required this.title,
    required this.filename,
    required this.url,
    this.headers = const {},
    this.filePath = '',
    this.status = DlStatus.queued,
    this.progress = 0,
    this.error,
    this.tmdbId,
    this.mediaType,
    this.season,
    this.episode,
    this.posterPath,
    this.completedAt,
    List<String>? alternates,
  }) : alternates = alternates ?? <String>[];

  final String id;
  String title;
  String filename;
  String url;
  Map<String, String> headers;
  String filePath;
  DlStatus status;

  /// Resolve ids for re-resolving fresh links on retry
  /// (signed links expire — retry must not reuse the stale URL).
  int? tmdbId;
  String? mediaType;
  int? season;
  int? episode;

  /// TMDB poster path shown on download cards. Persisted to a
  /// `<file>.meta.json` sidecar so rehydrated disk items keep it.
  String? posterPath;

  /// When the download finished (status set to done).
  DateTime? completedAt;

  /// 0..1 fraction of bytes received.
  double progress;
  String? error;

  /// True while a downloaded ZIP is being expanded into its video file.
  bool _extracting = false;
  bool get extracting => _extracting;

  /// Mirror URLs for the same file (same name + size from another
  /// source entry). Consumed one by one when a run fails before it
  /// reaches 10% — expired signatures, 403s, dead hosts.
  final List<String> alternates;

  /// Bytes already on disk from an interrupted attempt, so Retry can
  /// resume instead of restarting (null when there is nothing to resume).
  int? resumeBytes;

  /// True when the last failure can be resumed (partial bytes on disk).
  bool get canResume => status == DlStatus.failed && (resumeBytes ?? 0) > 0;

  /// Bytes/sec measured as received / elapsed since download begin.
  double speedBps = 0;
  int receivedBytes = 0;
  int? totalBytes;
  DateTime? startTime;
  DateTime? lastNotify;

  String get speedLabel {
    if (speedBps < 1024) return '${speedBps.toStringAsFixed(0)} B/s';
    if (speedBps < 1024 * 1024) {
      return '${(speedBps / 1024).toStringAsFixed(1)} KB/s';
    }
    return '${(speedBps / 1024 / 1024).toStringAsFixed(1)} MB/s';
  }

  String get etaLabel {
    final total = totalBytes;
    if (total == null || total <= 0 || speedBps <= 0) return '--';
    final remaining = total - receivedBytes;
    if (remaining <= 0) return '0m 0s';
    final secs = (remaining / speedBps).round();
    final m = secs ~/ 60;
    final s = secs % 60;
    return '${m}m ${s}s';
  }
}

class _DlCancel implements Exception {
  const _DlCancel();
}

class DownloadManager extends ChangeNotifier {
  final Map<String, DlItem> items = {};
  final Map<String, List<HttpClient>> _clients = {};
  final Set<String> _canceled = {};
  final Dio _dio = Dio();

  /// Maximum simultaneously downloading files (spec: 2). Extra starts
  /// wait in [DlStatus.queued]; a slot frees when a run reaches a
  /// terminal state.
  static const int maxConcurrentFiles = 2;

  /// Files currently inside a run (queued items are NOT counted).
  int _running = 0;

  /// DirectLinks for queued items so the pump can start them later.
  final Map<String, DirectLink> _pendingLinks = {};

  /// Advisory per-host worker-width hints (persisted across runs).
  HostHints _hostHints = HostHints();
  bool _hintsLoaded = false;
  static const String _hostHintsKey = 'dl_host_hints_v1';

  int _activeDownloads() => _running;

  /// True while any file is queued or downloading. Update installs wait
  /// for this so a running download is never killed by the installer.
  bool get busy => items.values.any(
    (i) => i.status == DlStatus.downloading || i.status == DlStatus.queued,
  );

  /// Completes once [busy] turns false (immediately when already idle).
  Future<void> whenIdle() {
    if (!busy) return Future<void>.value();
    final done = Completer<void>();
    void check() {
      if (busy || done.isCompleted) return;
      removeListener(check);
      done.complete();
    }

    addListener(check);
    return done.future;
  }

  void _pumpQueue() {
    if (_pendingLinks.isEmpty) return;
    if (_activeDownloads() >= maxConcurrentFiles) return;
    for (final id in _pendingLinks.keys.toList()) {
      if (_activeDownloads() >= maxConcurrentFiles) break;
      final link = _pendingLinks.remove(id);
      final item = items[id];
      if (link == null || item == null) continue;
      debugPrint('[dl] queued start id=$id');
      unawaited(_run(item, link));
    }
  }

  /// Runs [item] now, or parks it in the queue when the file slots are
  /// full (pumped automatically when a run finishes).
  Future<void> _launch(DlItem item, DirectLink link) async {
    // A retry reuses the item id, so clear the cancellation suppression
    // from the previous run before progress can be shown again.
    DownloadNotifications.allow(item.id);
    if (_activeDownloads() >= maxConcurrentFiles) {
      _pendingLinks[item.id] = link;
      item.status = DlStatus.queued;
      debugPrint('[dl] queued id=${item.id} active=$_activeDownloads()');
      notifyListeners();
      return;
    }
    await _run(item, link);
  }

  void _registerClient(String id, HttpClient c) {
    (_clients[id] ??= <HttpClient>[]).add(c);
  }

  void _closeClients(String id) {
    final list = _clients.remove(id);
    if (list == null) return;
    for (final c in list) {
      try {
        c.close(force: true);
      } catch (_) {}
    }
  }

  DownloadManager() {
    DownloadNotifications.onCancelRequested = cancel;
    unawaited(_rehydrate());
  }

  /// Rehydrate in-memory list from files left on disk by previous runs.
  /// Never throws; fail-soft by design.
  Future<void> _rehydrate() async {
    try {
      final dir = await _dlDir();
      var added = false;
      bool isVideo(String p) {
        final l = p.toLowerCase();
        return _videoExtensions.any(l.endsWith);
      }

      String basename(String p) => p.split(RegExp(r'[\\/]')).last;
      String titleFor(String b) {
        final dot = b.lastIndexOf('.');
        final noExt = dot > 0 ? b.substring(0, dot) : b;
        return noExt.replaceAll('_', ' ');
      }

      void addFile(File f, String title) {
        try {
          final lowerPath = f.path.toLowerCase();
          final isZip = lowerPath.endsWith('.zip');
          final isVid = isVideo(f.path);
          if (!isVid && !isZip) return;
          final len = f.lengthSync();
          // Keep the expired-link floor for archives, but never hide an
          // extracted video just because it is a short clip or extra.
          if (len <= 0) return;
          if (isZip && len <= 100 * 1024) return;
          if (isZip) {
            final b = basename(f.path);
            final base = b.toLowerCase().endsWith('.zip')
                ? b.substring(0, b.length - 4)
                : b;
            final marker = File(p.join(f.parent.path, base, _zipDoneMarker));
            if (marker.existsSync()) return;
          }
          final b = basename(f.path);
          final id = 'disk_${f.path.hashCode}';
          if (items.containsKey(id)) return;
          Map<String, dynamic>? meta;
          try {
            final mf = File(_metaPath(f.path));
            if (mf.existsSync()) {
              meta = jsonDecode(mf.readAsStringSync()) as Map<String, dynamic>;
            }
          } catch (_) {}
          DateTime? completed;
          if (!isZip) {
            try {
              completed = f.statSync().modified;
            } catch (_) {}
          }
          items[id] =
              DlItem(
                  id: id,
                  title: (meta?['title'] as String?) ?? title,
                  filename: b,
                  url: '',
                  status: isZip ? DlStatus.failed : DlStatus.done,
                  progress: 1,
                  error: isZip
                      ? 'ZIP downloaded — tap Retry to extract.'
                      : null,
                  filePath: f.path,
                  tmdbId: meta?['tmdbId'] as int?,
                  mediaType: meta?['mediaType'] as String?,
                  season: meta?['season'] as int?,
                  episode: meta?['episode'] as int?,
                  posterPath: meta?['posterPath'] as String?,
                  completedAt: completed,
                )
                ..receivedBytes = len
                ..totalBytes = len;
          added = true;
        } catch (_) {}
      }

      List<FileSystemEntity> entries;
      try {
        // Recursive because a multi-video ZIP may preserve season folders
        // (e.g. downloads/Show.S01/Season 1/E01.mkv).
        entries = dir.listSync(recursive: true, followLinks: false);
      } catch (_) {
        return;
      }

      // Repair ZIP extraction state before adding any items. A completed
      // extraction has a marker file; its archive is just leftover cleanup.
      // Without the marker, any output folder is a partial extraction and
      // must be removed before the archive is shown as retryable.
      for (final e in entries) {
        if (e is! File) continue;
        final lower = e.path.toLowerCase();
        if (!lower.endsWith('.zip')) continue;
        try {
          final zipBase = basename(e.path);
          final base = zipBase.toLowerCase().endsWith('.zip')
              ? zipBase.substring(0, zipBase.length - 4)
              : zipBase;
          final folder = Directory(p.join(e.parent.path, base));
          final marker = File(p.join(folder.path, _zipDoneMarker));
          if (marker.existsSync()) {
            try {
              e.deleteSync();
            } catch (_) {}
            try {
              final mf = File(_metaPath(e.path));
              if (mf.existsSync()) mf.deleteSync();
            } catch (_) {}
          } else if (folder.existsSync()) {
            try {
              folder.deleteSync(recursive: true);
            } catch (_) {}
          }
        } catch (_) {}
      }

      for (final e in entries) {
        try {
          if (e is! File || !e.existsSync()) continue;
          final l = e.path.toLowerCase();
          if (l.endsWith('.part') || l.endsWith('.tmp')) {
            // A .part with a resume sidecar keeps its bytes so Retry
            // can continue where it stopped; anything else is a stray
            // stage file and gets cleaned up.
            if (l.endsWith('.part') && _rehydrateResumable(e)) {
              added = true;
              continue;
            }
            try {
              e.deleteSync();
            } catch (_) {}
            _deletePartMetaSync(e.path);
            continue;
          }
          if (isVideo(e.path) || l.endsWith('.zip')) {
            final rel = p.relative(e.path, from: dir.path);
            final parent = p.dirname(rel);
            final title = parent == '.' || parent.isEmpty
                ? titleFor(basename(e.path))
                : '${basename(parent)}/${titleFor(basename(e.path))}';
            addFile(e, title);
          }
        } catch (_) {}
      }
      if (!_hintsLoaded) {
        _hintsLoaded = true;
        try {
          final sp = await SharedPreferences.getInstance();
          final raw = sp.getString(_hostHintsKey);
          if (raw != null) {
            _hostHints = HostHints(jsonDecode(raw));
          }
        } catch (_) {}
      }
      if (added) notifyListeners();
      final days = await Prefs.dlAutoDeleteDaysFromStore();
      await autoDeleteExpired(days);
      if (await Prefs.dlAutoFreeSpaceFromStore()) {
        await autoDeleteForLowSpace();
      }
    } catch (_) {}
  }

  /// Delete completed downloads older than [days] (0 or less = off).
  /// Age is the completion time, falling back to the file's mtime for
  /// items restored from disk. Fail-soft: never throws.
  Future<void> autoDeleteExpired(int days) async {
    if (days <= 0) return;
    try {
      final cutoff = DateTime.now().subtract(Duration(days: days));
      final expired = <String>[];
      for (final item in items.values.toList()) {
        if (item.status != DlStatus.done) continue;
        DateTime? age = item.completedAt;
        if (age == null && item.filePath.isNotEmpty) {
          try {
            age = (await File(item.filePath).stat()).modified;
          } catch (_) {}
        }
        if (age != null && age.isBefore(cutoff)) expired.add(item.id);
      }
      for (final id in expired) {
        await remove(id, true);
      }
    } catch (_) {}
  }

  /// Free-space threshold for the "delete when storage is low" option.
  static const lowSpaceFreeBytes = 2 * 1024 * 1024 * 1024; // 2 GB

  /// Injectable free-space probe for tests (null = real device probe).
  Future<int> Function()? freeSpaceProbe;

  Future<int> _freeBytes() async {
    final probe = freeSpaceProbe;
    if (probe != null) return probe();
    final stats = await fetchStorageStatsNow();
    return stats?.freeBytes ?? -1;
  }

  /// While free storage is below [minFreeBytes], delete the oldest
  /// finished downloads until it recovers. Returns how many items were
  /// removed. Fail-soft: never throws, no-op when the probe is
  /// unavailable (non-Android) or nothing is deletable.
  Future<int> autoDeleteForLowSpace({
    int minFreeBytes = lowSpaceFreeBytes,
  }) async {
    var removed = 0;
    try {
      if (await _freeBytes() < 0) return 0;
      while (await _freeBytes() < minFreeBytes) {
        final done =
            items.values.where((i) => i.status == DlStatus.done).toList()..sort(
              (a, b) =>
                  (a.completedAt ?? DateTime.fromMillisecondsSinceEpoch(0))
                      .compareTo(
                        b.completedAt ?? DateTime.fromMillisecondsSinceEpoch(0),
                      ),
            );
        if (done.isEmpty) break;
        await remove(done.first.id, true);
        removed++;
      }
    } catch (_) {}
    return removed;
  }

  Future<void> _maybeLowSpaceCleanup() async {
    try {
      if (!await Prefs.dlAutoFreeSpaceFromStore()) return;
      await autoDeleteForLowSpace();
    } catch (_) {}
  }

  Future<Directory> _dlDir() async {
    final base = await getApplicationDocumentsDirectory();
    final dir = Directory('${base.path}/downloads');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  /// Sidecar that carries card metadata (poster, ids, title) across
  /// restarts; lives next to the media file so they travel together.
  String _metaPath(String filePath) => '$filePath.meta.json';

  Future<void> _writeMeta(DlItem item) async {
    if (item.filePath.isEmpty) return;
    try {
      await File(_metaPath(item.filePath)).writeAsString(
        jsonEncode({
          'title': item.title,
          'posterPath': item.posterPath,
          'tmdbId': item.tmdbId,
          'mediaType': item.mediaType,
          'season': item.season,
          'episode': item.episode,
        }),
      );
    } catch (_) {}
  }

  /// Sidecar that lets an interrupted download resume after a restart.
  /// Stream parts carry a plain byte count; ranged parts embed the
  /// chunk [ChunkLedger] plus the representation (size/etag) they were
  /// fetched from so a changed file is detected and restarted.
  String _partMetaPath(String filePath) => '$filePath.part.meta.json';

  Future<Map<String, dynamic>?> _loadPartMeta(DlItem item) async {
    if (item.filePath.isEmpty) return null;
    try {
      final f = File(_partMetaPath(item.filePath));
      if (!await f.exists()) return null;
      final m = jsonDecode(await f.readAsString());
      return m is Map<String, dynamic> ? m : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> _writePartMeta(
    DlItem item, {
    required String mode,
    int bytes = 0,
    ChunkLedger? ledger,
    String? etag,
    String? lastMod,
  }) async {
    if (item.filePath.isEmpty) return;
    try {
      await File(_partMetaPath(item.filePath)).writeAsString(
        jsonEncode({
          'v': 1,
          'mode': mode,
          'title': item.title,
          'filename': item.filename,
          'posterPath': item.posterPath,
          'tmdbId': item.tmdbId,
          'mediaType': item.mediaType,
          'season': item.season,
          'episode': item.episode,
          'bytes': bytes,
          'total': item.totalBytes,
          'etag': etag,
          'lastmod': lastMod,
          'at': DateTime.now().millisecondsSinceEpoch,
          if (ledger != null) 'ledger': ledger.toJson(),
        }),
      );
    } catch (_) {}
  }

  Future<void> _deletePartMeta(String filePath) async {
    if (filePath.isEmpty) return;
    try {
      final f = File(_partMetaPath(filePath));
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  void _deletePartMetaSync(String partPath) {
    try {
      if (!partPath.toLowerCase().endsWith('.part')) return;
      final f = File('$partPath.meta.json');
      if (f.existsSync()) f.deleteSync();
    } catch (_) {}
  }

  /// True when the item's .part carries a ranged ledger, i.e. Retry may
  /// resume missing chunks instead of streaming from zero.
  Future<bool> _hasRangedResume(DlItem item) async {
    final meta = await _loadPartMeta(item);
    if (meta == null || meta['mode'] != 'ranged') return false;
    return ChunkLedger.fromJson(meta['ledger']) != null;
  }

  /// Rebuilds a failed, resumable item from a `<file>.part` +
  /// `<file>.part.meta.json` pair left by an interrupted run. Returns
  /// false when the sidecar is missing/invalid (caller deletes part).
  bool _rehydrateResumable(File part) {
    try {
      final mf = File('${part.path}.meta.json');
      if (!mf.existsSync()) return false;
      final meta = jsonDecode(mf.readAsStringSync()) as Map<String, dynamic>;
      final mode = meta['mode'] as String? ?? 'stream';
      final ledger = mode == 'ranged'
          ? ChunkLedger.fromJson(meta['ledger'])
          : null;
      if (mode == 'ranged' && ledger == null) return false;
      var bytes = (meta['bytes'] as num?)?.toInt() ?? 0;
      if (ledger != null) bytes = ledger.doneBytes;
      if (bytes <= 0) return false;
      final finalPath = part.path.substring(0, part.path.length - 5);
      final id = 'resume_${finalPath.hashCode}';
      if (items.containsKey(id)) return false;
      final b = finalPath.split(RegExp(r'[\\/]')).last;
      final total = (meta['total'] as num?)?.toInt();
      final pct = (total != null && total > 0)
          ? (bytes * 100 / total).round()
          : null;
      items[id] =
          DlItem(
              id: id,
              title: (meta['title'] as String?) ?? b.replaceAll('_', ' '),
              filename: (meta['filename'] as String?) ?? b,
              url: '',
              status: DlStatus.failed,
              filePath: finalPath,
              tmdbId: (meta['tmdbId'] as num?)?.toInt(),
              mediaType: meta['mediaType'] as String?,
              season: (meta['season'] as num?)?.toInt(),
              episode: (meta['episode'] as num?)?.toInt(),
              posterPath: meta['posterPath'] as String?,
            )
            ..resumeBytes = bytes
            ..totalBytes = total
            ..error = pct != null
                ? 'Interrupted at $pct% — tap Retry to resume.'
                : 'Interrupted — tap Retry to resume.';
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _saveHostHints() async {
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_hostHintsKey, jsonEncode(_hostHints.toJson()));
    } catch (_) {}
  }

  String _sanitize(String s) {
    var out = s.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_').trim();
    out = out.replaceAll(RegExp(r'\s+'), ' ');
    if (out.isEmpty) out = 'download';
    if (out.length > 120) out = out.substring(0, 120).trim();
    return out;
  }

  String _extFor(String url) {
    final clean = url.split('?').first.toLowerCase();
    for (final e in ['.mp4', '.mkv', '.webm', '.mov', '.avi', '.zip']) {
      if (clean.endsWith(e)) return e;
    }
    return '.mp4';
  }

  String _friendly(int? status, Object? err) {
    if (err is _DlCancel) {
      return 'Canceled';
    }
    if (status == 403) {
      return 'Server refused the file (403) — link expired or region-blocked. Resolve again for a fresh link.';
    }
    if (status == 404) {
      return 'File is gone (404) — try another quality.';
    }
    if (status == 401) {
      return 'Server needs login (401) — try another link.';
    }
    if (status == 429) {
      return 'Server rate-limited us (429) — wait a few minutes.';
    }
    if (err is TimeoutException) {
      return 'Server too slow — retry.';
    }
    if (err is SocketException) {
      return 'No connection — check network and retry.';
    }
    if (err is HttpException) {
      return 'Connection lost — retry.';
    }
    if (status != null) {
      return 'Download failed (HTTP $status) — retry.';
    }
    final msg = '${err ?? ''}'.replaceFirst('Exception: ', '').trim();
    if (msg.isEmpty) return 'Download failed';
    return msg.length > 140 ? msg.substring(0, 140) : msg;
  }

  /// Queue + run a download. Throws for HLS (.m3u8) links, which
  /// cannot be saved — the caller surfaces the message in a snackbar.
  /// All other failures are fail-soft (item marked failed).
  Future<void> start({
    required String title,
    required DirectLink link,
    String? filename,
    int? tmdbId,
    String? mediaType,
    int? season,
    int? episode,
    String? posterPath,
  }) async {
    final probe = link.url.split('?').first.toLowerCase();
    if (probe.endsWith('.m3u8') || probe.contains('.m3u8')) {
      throw Exception('HLS streams cannot be saved — play online instead');
    }
    final dir = await _dlDir();
    // Keep the original file name carried by the link when available
    // (host metadata / URL path); fall back to the link label. The
    // saved file is never renamed to a synthesized "Title_Label" name.
    final original = (filename != null && filename.trim().isNotEmpty)
        ? filename.trim()
        : (link.fileName != null && link.fileName!.trim().isNotEmpty)
        ? link.fileName!.trim()
        : link.label;
    var safe = _sanitize(original);
    if (!RegExp(
      r'\.(mp4|mkv|webm|mov|avi|zip)$',
      caseSensitive: false,
    ).hasMatch(safe)) {
      safe = '$safe${_extFor(link.url)}';
    }
    final path = '${dir.path}/$safe';
    final id = '${link.url.hashCode}_${DateTime.now().millisecondsSinceEpoch}';
    final item = DlItem(
      id: id,
      title: title,
      filename: safe,
      url: link.url,
      headers: link.headers,
      filePath: path,
      tmdbId: tmdbId,
      mediaType: mediaType,
      season: season,
      episode: episode,
      posterPath: posterPath,
      // Shared with the resolved link on purpose: mirrors can still be
      // appended while the source list finishes resolving.
      alternates: link.alternates,
    );
    items[id] = item;
    unawaited(_writeMeta(item));
    notifyListeners();
    unawaited(DownloadNotifications.init());
    unawaited(_launch(item, link));
  }

  /// Runs one download, then pumps the queue so a waiting item starts.
  Future<void> _run(DlItem item, DirectLink link) async {
    _running++;
    try {
      await _runBody(item, link);
      // Mirror fallback: the source lists each file twice, so a link
      // that dies before real progress (403/expired/blocked host) can
      // hand over to the twin entry instead of failing the download.
      // A cursor walks the list so the shared link cache stays intact
      // and mirrors discovered mid-resolution are still picked up.
      var cursor = 0;
      var swaps = 0;
      while (swaps < 3 &&
          _wantsFallback(item) &&
          cursor < item.alternates.length) {
        final next = item.alternates[cursor++];
        if (next.isEmpty || next == item.url) continue;
        swaps++;
        debugPrint(
          '[dl] mirror #$swaps after '
          '${(item.progress * 100).toStringAsFixed(1)}% '
          'host=${Uri.tryParse(item.url)?.host ?? "?"}',
        );
        await _resetForMirror(item);
        item.url = next;
        link = DirectLink(
          url: next,
          label: link.label,
          headers: link.headers,
          fileName: link.fileName,
          alternates: item.alternates,
        );
        await _runBody(item, link);
      }
    } finally {
      _running--;
      _pumpQueue();
    }
  }

  /// A run may switch to a mirror only when it failed (not canceled),
  /// made no meaningful progress, and another URL is on file.
  bool _wantsFallback(DlItem item) =>
      item.status == DlStatus.failed &&
      item.alternates.isNotEmpty &&
      item.progress < 0.10;

  /// Clears the failed attempt's bookkeeping and every partial byte, so
  /// the mirror starts from zero (its ranges are unrelated to the old
  /// host's).
  Future<void> _resetForMirror(DlItem item) async {
    item.status = DlStatus.downloading;
    item.error = null;
    item.progress = 0;
    item.receivedBytes = 0;
    item.speedBps = 0;
    item.totalBytes = null;
    item.resumeBytes = null;
    try {
      final part = File('${item.filePath}.part');
      if (await part.exists()) await part.delete();
    } catch (_) {}
    unawaited(_deletePartMeta(item.filePath));
    unawaited(DownloadNotifications.dismiss(item.id));
    notifyListeners();
  }

  /// Some download links are ZIP archives. Extract every video with
  /// streaming file I/O (never `readAsBytes`, which OOMs on multi-GB
  /// archives) in a background isolate so the UI stays responsive.
  /// Returns true when [file] was a ZIP (success or failure).
  Future<bool> _extractZipIfNeeded(DlItem item, File file) async {
    if (!await _looksLikeZip(file)) return false;
    if (_canceled.contains(item.id)) {
      item.status = DlStatus.canceled;
      item.error = 'Canceled';
      return true;
    }
    final zipPath = file.path;
    final zipName = p.basename(zipPath);
    final baseName = zipName.toLowerCase().endsWith('.zip')
        ? zipName.substring(0, zipName.length - 4)
        : zipName;
    final outDir = Directory(p.join(file.parent.path, baseName));
    item.status = DlStatus.downloading;
    item.progress = 1;
    item.error = null;
    item._extracting = true;
    notifyListeners();
    Map<String, Object?> result;
    try {
      result = await compute(_extractZipVideos, <String, String>{
        'zipPath': zipPath,
        'outDir': outDir.path,
      });
    } catch (e) {
      if (_canceled.contains(item.id)) {
        item._extracting = false;
        item.status = DlStatus.canceled;
        item.error = 'Canceled';
        notifyListeners();
        return true;
      }
      final msg = '$e';
      debugPrint(
        '[dl] zip isolate failed: ${msg.length > 160 ? msg.substring(0, 160) : msg}',
      );
      item._extracting = false;
      item.status = DlStatus.failed;
      item.error = 'Could not extract the ZIP archive. Tap Retry.';
      notifyListeners();
      return true;
    }
    final videos = <_ZipVideo>[];
    final rawVideos = result['videos'];
    if (rawVideos is List) {
      for (final raw in rawVideos) {
        if (raw is! Map) continue;
        final path = raw['path'];
        if (path is! String || path.isEmpty) continue;
        final size = (raw['size'] as num?)?.toInt() ?? 0;
        videos.add(_ZipVideo(path, size));
      }
    }
    if (_canceled.contains(item.id)) {
      for (final video in videos) {
        await _deleteFileQuietly(File(video.path));
      }
      await _deleteFileQuietly(File(p.join(outDir.path, _zipDoneMarker)));
      try {
        if (await outDir.exists()) await outDir.delete(recursive: true);
      } catch (_) {}
      item._extracting = false;
      item.status = DlStatus.canceled;
      item.error = 'Canceled';
      notifyListeners();
      return true;
    }
    final kind = result['error'] as String?;
    if (kind == 'corrupt') {
      await _deleteFileQuietly(file);
      await _deleteFileQuietly(File(_metaPath(zipPath)));
      await _removeEmptyDir(outDir);
      item._extracting = false;
      item.status = DlStatus.failed;
      item.error = 'Zip is corrupt or unreadable.';
      notifyListeners();
      return true;
    }
    if (kind == 'novideo') {
      await _deleteFileQuietly(file);
      await _deleteFileQuietly(File(_metaPath(zipPath)));
      await _removeEmptyDir(outDir);
      item._extracting = false;
      item.status = DlStatus.failed;
      item.error = 'No video files inside the zip.';
      notifyListeners();
      return true;
    }
    if (kind != null || videos.isEmpty) {
      final detail = (result['message'] as String?) ?? '';
      debugPrint(
        '[dl] zip extract failed: ${detail.length > 160 ? detail.substring(0, 160) : detail}',
      );
      item._extracting = false;
      item.status = DlStatus.failed;
      item.error = 'Could not extract the ZIP archive. Tap Retry.';
      notifyListeners();
      return true;
    }
    await _deleteFileQuietly(file);
    await _deleteFileQuietly(File(_metaPath(zipPath)));
    _registerExtractedVideos(item, videos);
    item.progress = 1;
    item.error = null;
    item._extracting = false;
    debugPrint(
      '[dl] _run zip extracted=${videos.length} first=${p.basename(videos.first.path)}',
    );
    return true;
  }

  Future<void> _deleteFileQuietly(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }

  Future<void> _removeEmptyDir(Directory dir) async {
    try {
      if (await dir.exists()) await dir.delete();
    } catch (_) {}
  }

  /// Register every video found in a ZIP. The item that represented the
  /// archive becomes the first video; the remaining videos become extra
  /// downloads so a season pack shows every episode instead of only the
  /// largest entry.
  void _registerExtractedVideos(DlItem pack, List<_ZipVideo> videos) {
    if (pack.mediaType == 'tv') {
      videos.sort((a, b) {
        final ea = _parseEpisodeFromName(p.basename(a.path));
        final eb = _parseEpisodeFromName(p.basename(b.path));
        if (ea != null && eb != null) {
          final bySeason = ea[0].compareTo(eb[0]);
          if (bySeason != 0) return bySeason;
          final byEpisode = ea[1].compareTo(eb[1]);
          if (byEpisode != 0) return byEpisode;
        } else if (ea != null) {
          return -1;
        } else if (eb != null) {
          return 1;
        }
        return p
            .basename(a.path)
            .toLowerCase()
            .compareTo(p.basename(b.path).toLowerCase());
      });
    }
    final now = DateTime.now();
    final multiple = videos.length > 1;
    final existingPaths = items.values
        .where((e) => e.id != pack.id)
        .map((e) => e.filePath)
        .toSet();
    final children = <DlItem>[];
    for (var i = 0; i < videos.length; i++) {
      final video = videos[i];
      final filename = p.basename(video.path);
      final parsed = _parseEpisodeFromName(filename);
      var season = pack.season;
      var episode = pack.episode;
      if (pack.mediaType == 'tv') {
        if (parsed != null) {
          season = parsed[0];
          episode = parsed[1];
        } else if (multiple) {
          // Never label every episode of a season pack with the episode
          // number of the link that happened to contain the ZIP.
          episode = null;
        }
      }
      if (i == 0) {
        pack.filePath = video.path;
        pack.filename = filename;
        pack.title = _episodeTitle(pack.title, season, episode);
        pack.season = season;
        pack.episode = episode;
        pack.receivedBytes = video.size;
        pack.totalBytes = video.size;
        pack.progress = 1;
        pack.error = null;
        pack._extracting = false;
        unawaited(_writeMeta(pack));
        continue;
      }
      if (existingPaths.contains(video.path)) continue;
      final childId = '${pack.id}_v${i + 1}';
      if (items.containsKey(childId)) continue;
      final child =
          DlItem(
              id: childId,
              title: _episodeTitle(pack.title, season, episode),
              filename: filename,
              url: '',
              filePath: video.path,
              status: DlStatus.done,
              progress: 1,
              tmdbId: pack.tmdbId,
              mediaType: pack.mediaType,
              season: season,
              episode: episode,
              posterPath: pack.posterPath,
              completedAt: now,
            )
            ..receivedBytes = video.size
            ..totalBytes = video.size;
      children.add(child);
      existingPaths.add(video.path);
      unawaited(_writeMeta(child));
    }
    if (children.isNotEmpty && items.containsKey(pack.id)) {
      // Downloads are rendered newest-first (map insertion order reversed).
      // Insert the extra episodes in reverse so E01, E02, ... display in
      // natural order.
      items.remove(pack.id);
      for (final child in children.reversed) {
        items[child.id] = child;
      }
      items[pack.id] = pack;
    }
  }

  /// Parse only the episode identity from a filename. Technical metadata
  /// (resolution, codec, bitrate) still comes exclusively from FFprobe.
  List<int>? _parseEpisodeFromName(String filename) {
    final base = p.basenameWithoutExtension(filename);
    final match = RegExp(r'[Ss](\d{1,2})[ ._-]*[Ee](\d{1,3})').firstMatch(base);
    if (match == null) return null;
    final season = int.tryParse(match.group(1)!);
    final episode = int.tryParse(match.group(2)!);
    if (season == null || episode == null) return null;
    return <int>[season, episode];
  }

  String _episodeTitle(String base, int? season, int? episode) {
    if (season == null || episode == null) return base;
    final cleaned = base
        .replaceFirst(
          RegExp(
            r'\s*(?:[Ss]\d{1,2}(?:\s*[Ee]\d{1,3})?|Season\s*\d{1,2})\s*$',
            caseSensitive: false,
          ),
          '',
        )
        .trim();
    final show = cleaned.isEmpty ? base : cleaned;
    return '$show S${season}E$episode';
  }

  Future<bool> _looksLikeZip(File file) async {
    if (file.path.toLowerCase().endsWith('.zip')) return true;
    try {
      final sig = await file
          .openRead(0, 2)
          .fold<List<int>>(<int>[], (prev, e) => prev..addAll(e));
      return sig.length >= 2 && sig[0] == 0x50 && sig[1] == 0x4B;
    } catch (_) {
      return false;
    }
  }

  Future<void> _runBody(DlItem item, DirectLink link) async {
    final file = File(item.filePath);
    // Skip if the file is already on disk.
    try {
      if (await file.exists()) {
        // A previous attempt may have left a ZIP after an extraction
        // failure. Retry should finish that extraction instead of just
        // marking the archive as a playable download.
        await _extractZipIfNeeded(item, file);
        if (item.status == DlStatus.failed ||
            item.status == DlStatus.canceled) {
          notifyListeners();
          return;
        }
        item.status = DlStatus.done;
        item.progress = 1;
        item.error = null;
        try {
          item.completedAt ??= (await File(item.filePath).stat()).modified;
        } catch (_) {}
        notifyListeners();
        return;
      }
    } catch (_) {}
    // Stage into "<name>.part" and rename to the final name only on
    // success — an interrupted download can then never be mistaken for
    // a finished file (rehydrate deletes stray .part files).
    final partFile = File('${item.filePath}.part');
    item.status = DlStatus.downloading;
    item.progress = 0;
    item.error = null;
    item.speedBps = 0;
    item.receivedBytes = 0;
    item.totalBytes = null;
    item.startTime = DateTime.now();
    item.lastNotify = null;
    notifyListeners();
    debugPrint(
      '[dl] _run start hostPath=${((Uri.tryParse(link.url)?.host ?? "?") + (Uri.tryParse(link.url)?.path ?? "")).length > 120 ? ((Uri.tryParse(link.url)?.host ?? "?") + (Uri.tryParse(link.url)?.path ?? "")).substring(0, 120) : ((Uri.tryParse(link.url)?.host ?? "?") + (Uri.tryParse(link.url)?.path ?? ""))} headers=${link.headers.keys.join(",").length > 120 ? link.headers.keys.join(",").substring(0, 120) : link.headers.keys.join(",")}',
    );
    final initialHost = Uri.tryParse(link.url)?.host ?? '?';
    _canceled.remove(item.id);
    _closeClients(item.id);

    DateTime? lastNotif;
    var notifStep = -1;

    void onDlProgress(int got, int total) {
      item.receivedBytes = got;
      if (total > 0) {
        item.totalBytes = total;
        item.progress = (got / total).clamp(0.0, 1.0);
      }
      final start = item.startTime ?? DateTime.now();
      final elapsedSeconds =
          DateTime.now().difference(start).inMilliseconds / 1000.0;
      final denom = elapsedSeconds < 1 ? 1.0 : elapsedSeconds;
      item.speedBps = got / denom;
      final now = DateTime.now();
      if (item.lastNotify == null ||
          now.difference(item.lastNotify!).inMilliseconds >= 500) {
        item.lastNotify = now;
        notifyListeners();
      }
      // Status-bar notification: at most once a second (and on the first
      // byte / each whole percent of movement).
      final step = total > 0 ? (got * 100 / total).floor() : notifStep;
      final due =
          lastNotif == null ||
          now.difference(lastNotif!).inMilliseconds >= 1000;
      if (due || (total > 0 && step > notifStep)) {
        lastNotif = now;
        notifStep = step;
        unawaited(
          DownloadNotifications.showProgress(
            id: item.id,
            title: item.filename,
            received: got,
            total: total > 0 ? total : null,
          ),
        );
      }
    }

    HttpClient newClient() {
      final c = HttpClient()..connectionTimeout = const Duration(seconds: 15);
      _registerClient(item.id, c);
      return c;
    }

    // Single raw HttpClient attempt: streams the response body into
    // the staged .part file via IOSink. Redirects are followed
    // automatically. Resumes from [startAt] via a Range request when
    // a partial .part already exists. Returns the HTTP status + final
    // host; only 200/206 stream a body.
    Future<({int status, String finalHost})> downloadOnce(
      Map<String, String> headers,
      int startAt,
      String tag,
    ) async {
      final client = newClient();
      debugPrint(
        '[dl] _run try $tag host=$initialHost from=$startAt headers=${headers.isEmpty ? "bare" : headers.keys.join(",")}',
      );
      final uri = Uri.parse(link.url);
      final req = await client.getUrl(uri).timeout(const Duration(seconds: 15));
      if (_canceled.contains(item.id)) throw const _DlCancel();
      req.followRedirects = true;
      req.maxRedirects = 5;
      if (startAt > 0) {
        try {
          req.headers.set('Range', 'bytes=$startAt-');
        } catch (_) {}
      }
      headers.forEach((k, v) {
        try {
          req.headers.set(k, v);
        } catch (_) {}
      });
      HttpClientResponse resp;
      try {
        resp = await req.close().timeout(const Duration(seconds: 15));
      } catch (e) {
        if (_canceled.contains(item.id)) throw const _DlCancel();
        rethrow;
      }
      var finalHost = initialHost;
      try {
        if (resp.redirects.isNotEmpty) {
          final loc = resp.redirects.last.location;
          if (loc.host.isNotEmpty) {
            finalHost = loc.host;
          } else {
            try {
              finalHost = uri.resolveUri(loc).host;
            } catch (_) {}
          }
        }
      } catch (_) {}
      final status = resp.statusCode;
      // Range refused → the body is the full file, restart from zero.
      var from = startAt;
      if (startAt > 0 && status == 200) from = 0;
      if (startAt > 0 && status == 206) {
        var rangeTotal = -1;
        final cr = resp.headers.value('content-range');
        if (cr != null) {
          final m = RegExp(r'bytes\s+\d+-\d+/(\d+)').firstMatch(cr);
          if (m != null) rangeTotal = int.tryParse(m.group(1)!) ?? -1;
        }
        // Total changed → the staged bytes belong to another/partial
        // response; start over to avoid a corrupt result.
        if (rangeTotal > 0 &&
            item.totalBytes != null &&
            item.totalBytes != rangeTotal) {
          from = 0;
        }
      }
      final len = resp.contentLength;
      debugPrint(
        '[dl] _run status $tag code=$status from=$from finalHost=$finalHost len=$len',
      );
      if (status != 200 && status != 206) {
        try {
          await resp.drain();
        } catch (_) {}
        return (status: status, finalHost: finalHost);
      }
      IOSink sink;
      if (from > 0) {
        sink = partFile.openWrite(mode: FileMode.append);
      } else {
        try {
          if (await partFile.exists()) await partFile.delete();
        } catch (_) {}
        sink = partFile.openWrite();
      }
      final total = len > 0 ? from + len : -1;
      var got = from;
      Timer? watchdog;
      var idleTimedOut = false;
      void armWatchdog() {
        watchdog?.cancel();
        watchdog = Timer(const Duration(seconds: 60), () {
          idleTimedOut = true;
          try {
            client.close(force: true);
          } catch (_) {}
        });
      }

      armWatchdog();
      try {
        await for (final chunk in resp) {
          if (_canceled.contains(item.id)) throw const _DlCancel();
          if (idleTimedOut) throw TimeoutException('idle 60s');
          sink.add(chunk);
          got += chunk.length;
          armWatchdog();
          onDlProgress(got, total);
        }
        await sink.flush();
        await sink.close();
        watchdog?.cancel();
        if (idleTimedOut) throw TimeoutException('idle 60s');
        if (_canceled.contains(item.id)) throw const _DlCancel();
        if (total > 0 && got < total) {
          throw HttpException('truncated $got/$total');
        }
        onDlProgress(got, total > 0 ? total : got);
      } catch (e) {
        watchdog?.cancel();
        try {
          await sink.close();
        } catch (_) {}
        try {
          client.close(force: true);
        } catch (_) {}
        if (e is _DlCancel || _canceled.contains(item.id)) {
          throw const _DlCancel();
        }
        if (idleTimedOut) throw TimeoutException('idle 60s');
        rethrow;
      }
      return (status: status, finalHost: finalHost);
    }

    // Adaptive parallel ranged download. Probes range support once
    // (`Range: bytes=0-0`), then streams sequential [kChunkSize] chunks
    // through a pool that benchmarks widths 1 → 2 → 4 → 8 and keeps
    // the fastest stable one for this host. Chunk completion is
    // tracked in a [ChunkLedger] that survives restarts, so an
    // interrupted ranged download resumes only its missing chunks; a
    // changed file (size/etag/metadata drift) discards the stale part.
    // Returns:
    //  - ok=true: the whole file landed in the .part.
    //  - ok=false + resumable=true: the .part keeps scattered chunks
    //    tracked by its ledger — do NOT stream over it; surface Retry.
    //  - ok=false + resumable=false: nothing worth keeping; [status]
    //    lets the caller fall back to a stream (null/200) or map
    //    errors (403/416/429...).
    Future<({bool ok, int? status, bool resumable})> downloadRanged(
      Map<String, String> headers,
      String tag,
    ) async {
      final uri = Uri.parse(link.url);
      final probeClient = newClient();
      var downloadUri = uri;
      int status;
      int? total;
      String? etag;
      String? lastMod;

      int? rangeStatusOf(Object? e) {
        if (e is! HttpException) return null;
        final m = RegExp(r'range status (\d+)').firstMatch(e.message);
        return m == null ? null : int.tryParse(m.group(1)!);
      }

      Future<void> dropScatteredPart() async {
        // A .part with a ranged ledger holds holes and must never be
        // streamed over; drop it (and its sidecar) before any fallback.
        try {
          if (await partFile.exists()) await partFile.delete();
        } catch (_) {}
        await _deletePartMeta(item.filePath);
        item.receivedBytes = 0;
      }

      try {
        final req = await probeClient
            .getUrl(uri)
            .timeout(const Duration(seconds: 15));
        if (_canceled.contains(item.id)) throw const _DlCancel();
        req.followRedirects = true;
        req.maxRedirects = 5;
        req.headers.set('Range', 'bytes=0-0');
        headers.forEach((k, v) {
          try {
            req.headers.set(k, v);
          } catch (_) {}
        });
        final resp = await req.close().timeout(const Duration(seconds: 15));
        status = resp.statusCode;
        etag = resp.headers.value('etag');
        lastMod = resp.headers.value('last-modified');
        final cr = resp.headers.value('content-range');
        if (cr != null) {
          final m = RegExp(r'bytes\s+\d+-\d+/(\d+)').firstMatch(cr);
          if (m != null) total = int.tryParse(m.group(1)!);
        }
        // Some hosts (GCS video-downloads → signed URL) lose the Range
        // header across the redirect hop and answer 200 with the whole
        // file. Re-probe the redirect target directly so ranges survive.
        if (status == 200 && resp.redirects.isNotEmpty) {
          Uri loc;
          try {
            loc = resp.redirects.last.location;
          } catch (_) {
            loc = uri;
          }
          try {
            probeClient.close(force: true);
          } catch (_) {}
          final probe2 = newClient();
          try {
            final req2 = await probe2
                .getUrl(loc)
                .timeout(const Duration(seconds: 15));
            if (_canceled.contains(item.id)) throw const _DlCancel();
            req2.followRedirects = true;
            req2.maxRedirects = 5;
            req2.headers.set('Range', 'bytes=0-0');
            headers.forEach((k, v) {
              try {
                req2.headers.set(k, v);
              } catch (_) {}
            });
            final resp2 = await req2.close().timeout(
              const Duration(seconds: 15),
            );
            final cr2 = resp2.headers.value('content-range');
            debugPrint(
              '[dl] _run ranged direct-probe status=${resp2.statusCode}',
            );
            if (resp2.statusCode == 206 && cr2 != null) {
              final m2 = RegExp(r'bytes\s+\d+-\d+/(\d+)').firstMatch(cr2);
              if (m2 != null) total = int.tryParse(m2.group(1)!);
              status = resp2.statusCode;
              etag = resp2.headers.value('etag') ?? etag;
              lastMod = resp2.headers.value('last-modified') ?? lastMod;
              downloadUri = resp2.redirects.isNotEmpty
                  ? resp2.redirects.last.location
                  : loc;
            }
          } catch (_) {
          } finally {
            try {
              probe2.close(force: true);
            } catch (_) {}
          }
        } else {
          try {
            probeClient.close(force: true);
          } catch (_) {}
          // Some CDNs mishandle "bytes=0-0" but DO answer a 2-byte
          // range with 206. Retry once so the parallel engine can
          // engage instead of dropping to a single stream.
          if (status == 200) {
            try {
              final probe3 = newClient();
              try {
                final req3 = await probe3
                    .getUrl(uri)
                    .timeout(const Duration(seconds: 15));
                if (_canceled.contains(item.id)) throw const _DlCancel();
                req3.followRedirects = true;
                req3.maxRedirects = 5;
                req3.headers.set('Range', 'bytes=0-1');
                headers.forEach((k, v) {
                  try {
                    req3.headers.set(k, v);
                  } catch (_) {}
                });
                final resp3 = await req3.close().timeout(
                  const Duration(seconds: 15),
                );
                final cr3 = resp3.headers.value('content-range');
                debugPrint(
                  '[dl] _run ranged 0-1 probe status=${resp3.statusCode}',
                );
                if (resp3.statusCode == 206 && cr3 != null) {
                  final m3 = RegExp(r'bytes\s+\d+-\d+/(\d+)').firstMatch(cr3);
                  if (m3 != null) total = int.tryParse(m3.group(1)!);
                  status = resp3.statusCode;
                  etag = resp3.headers.value('etag') ?? etag;
                  lastMod = resp3.headers.value('last-modified') ?? lastMod;
                  downloadUri = resp3.redirects.isNotEmpty
                      ? resp3.redirects.last.location
                      : uri;
                }
              } finally {
                try {
                  probe3.close(force: true);
                } catch (_) {}
              }
            } catch (_) {}
          }
        }
      } catch (e) {
        try {
          probeClient.close(force: true);
        } catch (_) {}
        if (_canceled.contains(item.id)) throw const _DlCancel();
        if (await _loadPartMeta(item) != null) {
          // Probe failed mid-resume: a scattered part must not survive
          // into the stream fallback.
          await dropScatteredPart();
        }
        rethrow;
      }
      final t = total;
      if (status != 206 || t == null || t <= 0) {
        debugPrint('[dl] _run ranged unsupported status=$status');
        if (await _loadPartMeta(item) != null) await dropScatteredPart();
        return (ok: false, status: status, resumable: false);
      }
      if (t < kChunkSize) {
        // Too small to be worth parallelizing; the stream is simpler.
        if (await _loadPartMeta(item) != null) await dropScatteredPart();
        return (ok: false, status: null, resumable: false);
      }

      // Resume: adopt the ledger saved next to the .part only while the
      // served bytes are the same representation; else start clean.
      final savedMeta = await _loadPartMeta(item);
      var ledger = ChunkLedger.fromJson(savedMeta?['ledger']);
      if (ledger != null) {
        final same = Representation(total: t, etag: etag, lastModified: lastMod)
            .sameAs(
              Representation(
                total: (savedMeta?['total'] as num?)?.toInt(),
                etag: savedMeta?['etag'] as String?,
                lastModified: savedMeta?['lastmod'] as String?,
              ),
            );
        var partLen = 0;
        try {
          partLen = await partFile.exists() ? await partFile.length() : 0;
        } catch (_) {}
        if (!same || ledger.total != t || partLen < ledger.doneBytes) {
          debugPrint(
            '[dl] _run ranged resume-mismatch same=$same '
            'part=$partLen done=${ledger.doneBytes}',
          );
          await dropScatteredPart();
          ledger = null;
        }
      }
      ledger ??= ChunkLedger(total: t, chunkSize: kChunkSize);
      final led = ledger;
      item.totalBytes = t;
      item.receivedBytes = led.doneBytes;
      if (led.doneBytes > 0) onDlProgress(led.doneBytes, t);

      final host = downloadUri.host;
      final hintMs = DateTime.now().millisecondsSinceEpoch;
      final hint = _hostHints.workersFor(host, hintMs);
      final ctl = AdaptiveRangeController(
        initialIndex: ladderIndexFor(kWorkerLadder, hint),
      );
      const retryPolicy = RetryPolicy();
      var target = ctl.workers;
      var active = 0;
      var abortAll = false;
      var canceledHere = false;
      Object? firstErr;
      var winBytes = 0;
      var winErrors = 0;
      var winStart = DateTime.now();
      Timer? windowTimer;
      final futures = <Future<void>>[];
      debugPrint(
        '[dl] _run ranged $tag host=$host total=$t hint=${hint ?? 0} '
        'start=$target resume=${led.doneBytes > 0}',
      );

      // Open WITHOUT truncating so a saved part resumes in place.
      // (Dart's FileMode.append is O_RDWR|O_CREAT with the position
      // moved to EOF — no O_APPEND flag — so positioned writes land
      // where we ask on both Linux and Windows.)
      final raf = await partFile.open(mode: FileMode.append);
      final io = _Serial();

      // Bytes written by in-flight (unfinished) chunks; completed chunk
      // bytes live in the ledger. Together they feed progress.
      var liveBytes = led.partialBytes;

      // One worker: claims chunks until the plan drains or the pool
      // shrinks below the active count. Per-chunk failures retry up to
      // [RetryPolicy.maxTries] with exponential backoff, resuming from
      // the partially written offset inside the chunk.
      Future<void> fetchChunk() async {
        while (!canceledHere && !abortAll) {
          if (active > target) return; // pool shrank — retire
          final claim = led.claim();
          if (claim == null) return; // nothing left to claim
          var offset = claim.from;
          final end = claim.end;
          var tries = 0;
          while (true) {
            tries++;
            final client = newClient();
            Timer? watchdog;
            var idle = false;
            void arm() {
              watchdog?.cancel();
              watchdog = Timer(const Duration(seconds: 60), () {
                idle = true;
                try {
                  client.close(force: true);
                } catch (_) {}
              });
            }

            try {
              final req = await client
                  .getUrl(downloadUri)
                  .timeout(const Duration(seconds: 15));
              if (_canceled.contains(item.id)) throw const _DlCancel();
              req.followRedirects = true;
              req.maxRedirects = 5;
              req.headers.set('Range', 'bytes=$offset-$end');
              headers.forEach((k, v) {
                try {
                  req.headers.set(k, v);
                } catch (_) {}
              });
              final resp = await req.close().timeout(
                const Duration(seconds: 15),
              );
              if (resp.statusCode != 206) {
                throw HttpException('range status ${resp.statusCode}');
              }
              // Same-representation guard: every chunk must be served
              // from the same file the probe measured (offset, span and
              // total must match; etag drift aborts).
              final cr = resp.headers.value('content-range');
              final m = cr == null
                  ? null
                  : RegExp(r'bytes\s+(\d+)-(\d+)/(\d+)').firstMatch(cr);
              if (m == null ||
                  int.tryParse(m.group(1)!) != offset ||
                  int.tryParse(m.group(2)!) != end ||
                  int.tryParse(m.group(3)!) != t) {
                throw HttpException('range mismatch ($cr)');
              }
              final chunkEtag = resp.headers.value('etag');
              if (etag != null &&
                  chunkEtag != null &&
                  Representation.normEtag(etag) !=
                      Representation.normEtag(chunkEtag)) {
                throw HttpException('range etag drift');
              }
              arm();
              await for (final chunk in resp) {
                if (_canceled.contains(item.id)) throw const _DlCancel();
                if (idle) throw TimeoutException('idle 60s');
                final off = offset;
                offset += chunk.length;
                await io.run(() async {
                  await raf.setPosition(off);
                  await raf.writeFrom(chunk);
                });
                liveBytes += chunk.length;
                winBytes += chunk.length;
                onDlProgress(led.doneBytes + liveBytes, t);
                arm();
              }
              watchdog?.cancel();
              if (offset != end + 1) {
                throw HttpException('short range');
              }
              led.markDone(claim.index);
              liveBytes -= (end - claim.start + 1);
              onDlProgress(led.doneBytes + liveBytes, t);
              break;
            } catch (e) {
              watchdog?.cancel();
              if (e is _DlCancel || _canceled.contains(item.id)) {
                canceledHere = true;
                rethrow;
              }
              final st = rangeStatusOf(e);
              final fatal =
                  e is HttpException &&
                  (e.message.startsWith('range mismatch') ||
                      e.message.startsWith('range etag'));
              final retryable =
                  !fatal &&
                  (st == null || st == 429 || st >= 500) &&
                  tries < retryPolicy.maxTries;
              if (retryable && !abortAll) {
                winErrors++;
                debugPrint(
                  '[dl] ranged chunk ${claim.index} retry=$tries '
                  'at=${offset - claim.start}/${end - claim.start + 1} '
                  'err=$e',
                );
                await Future.delayed(retryPolicy.delayFor(tries));
                continue;
              }
              // Terminal for this chunk: hand the remainder back with
              // its written prefix so a resume picks up where it left.
              led.requeue(claim.index, offset - claim.start);
              firstErr ??= e;
              winErrors++;
              abortAll = true;
              _closeClients(item.id);
              rethrow;
            } finally {
              try {
                client.close(force: true);
              } catch (_) {}
            }
          }
        }
      }

      void ensureWorkers() {
        while (active < target && !abortAll && !canceledHere) {
          active++;
          futures.add(() async {
            try {
              await fetchChunk();
            } catch (e) {
              // Terminal chunk errors are recorded via firstErr/abortAll.
              debugPrint('[dl] ranged worker exit err=$e');
            } finally {
              active--;
            }
          }());
        }
      }

      try {
        ensureWorkers();
        windowTimer = Timer.periodic(const Duration(seconds: 4), (_) {
          final now = DateTime.now();
          final secs = now.difference(winStart).inMilliseconds / 1000.0;
          winStart = now;
          if (secs <= 0) return;
          final bps = winBytes / secs;
          final errs = winErrors;
          winBytes = 0;
          winErrors = 0;
          final w = ctl.onWindow(bps, errs);
          if (w != target) {
            debugPrint(
              '[dl] ranged pool $target->$w '
              'bps=${bps.round()} errs=$errs',
            );
            target = w;
            ensureWorkers();
          }
        });

        // Wait for the ledger to complete (or the pool to die trying).
        while (!abortAll) {
          if (_canceled.contains(item.id)) {
            canceledHere = true;
            break;
          }
          if (led.allDone && active == 0) break;
          if (active == 0) break; // workers gone with work left
          await Future<void>.delayed(const Duration(milliseconds: 250));
        }
      } finally {
        windowTimer?.cancel();
        try {
          await raf.close();
        } catch (_) {}
      }
      if (canceledHere || _canceled.contains(item.id)) {
        throw const _DlCancel();
      }
      if (abortAll || !led.allDone) {
        final e = firstErr;
        final st = rangeStatusOf(e);
        final progress = led.doneBytes;
        if (progress > 0 && st != 416 && st != 404) {
          // Scattered chunks + ledger survive so Retry resumes only the
          // missing parts; streaming would have to restart from zero.
          await _writePartMeta(
            item,
            mode: 'ranged',
            bytes: progress,
            ledger: led,
            etag: etag,
            lastMod: lastMod,
          );
          item.receivedBytes = progress;
          if (t > 0) item.progress = (progress / t).clamp(0.0, 1.0);
          debugPrint(
            '[dl] _run ranged resumable done=$progress/$t '
            'err=${e ?? "workers stopped"}',
          );
          return (ok: false, status: st, resumable: true);
        }
        debugPrint('[dl] _run ranged failed st=$st err=${e ?? "?"}');
        await dropScatteredPart();
        if (st != null) return (ok: false, status: st, resumable: false);
        if (e is TimeoutException) throw e;
        throw HttpException('range download failed: $e');
      }
      // Integrity: the ledger accounted for every byte before we report
      // success (the caller still validates size + content sniffing).
      if (led.doneBytes != t) {
        debugPrint('[dl] _run ranged incomplete ${led.doneBytes}/$t');
        await dropScatteredPart();
        throw HttpException('range incomplete ${led.doneBytes}/$t');
      }
      _hostHints.record(
        host,
        ctl.workers,
        DateTime.now().millisecondsSinceEpoch,
      );
      unawaited(_saveHostHints());
      await _deletePartMeta(item.filePath);
      onDlProgress(t, t);
      debugPrint('[dl] _run ranged ok total=$t width=${ctl.workers}');
      return (ok: true, status: 206, resumable: false);
    }

    String truncErr(Object e) {
      final s = '$e'.replaceAll(RegExp(r'\s+'), ' ').trim();
      return s.length > 120 ? s.substring(0, 120) : s;
    }

    // True when the staged .part holds contiguous bytes worth resuming
    // (only the single-stream path guarantees that).
    var keepPart = false;

    try {
      // Bare-first policy: raw HttpClient GETs succeed against R2
      // presigned URLs while header-carrying clients get
      // SignatureDoesNotMatch, so attempt (1) is always BARE and
      // attempt (2) retries once WITH link.headers + no-cache, but
      // only on 403/401. Hosts in bareHosts are known bare-only, so
      // the headers retry is skipped for them.
      var isBareHost = false;
      try {
        final reqHost = Uri.tryParse(link.url)?.host ?? '';
        if (reqHost.isNotEmpty && VidukiLinks.bareHosts.contains(reqHost)) {
          isBareHost = true;
          debugPrint('[dl] _run bare-host $reqHost');
        }
      } catch (_) {}
      int? lastStatus;
      var lastFinalHost = initialHost;
      Object? lastErr;
      String lastMsg = 'Download failed';
      var downloadedOk = false;

      // Resilience policy:
      //  - attempt 1 tries a parallel ranged download (fast) on a fresh
      //    .part; hosts that ignore Range fall through to a stream.
      //  - a single stream then resumes from the staged length with a
      //    Range request, so a 429/403/timeout mid-download continues
      //    where it stopped instead of failing.
      //  - 401/403 retries once WITH link.headers + no-cache (bare-first
      //    keeps R2 presigned URLs working); 429/5xx/timeouts back off.
      const backoffs = [5, 10, 20, 30, 45];
      const maxAttempts = 6;
      var attempt = 0;
      var usedHeaders = false;

      Map<String, String> authHeaders() {
        if (!usedHeaders) return const <String, String>{};
        final h = Map<String, String>.from(link.headers);
        h.putIfAbsent('Cache-Control', () => 'no-cache');
        h.putIfAbsent('Pragma', () => 'no-cache');
        return h;
      }

      Future<int> partLength() async {
        try {
          return await partFile.exists() ? await partFile.length() : 0;
        } catch (_) {
          return 0;
        }
      }

      Duration backoffFor(int n) =>
          Duration(seconds: backoffs[(n - 1).clamp(0, backoffs.length - 1)]);

      while (!downloadedOk && attempt < maxAttempts) {
        attempt++;
        final hs = authHeaders();
        try {
          if (attempt == 1 &&
              (await partLength() == 0 || await _hasRangedResume(item))) {
            final ranged = await downloadRanged(hs, 'ranged');
            if (ranged.ok) {
              downloadedOk = true;
              lastStatus = 206;
              break;
            }
            if (ranged.resumable) {
              // Scattered chunks + ledger are kept; a stream would have
              // to restart from zero, so surface a resumable failure.
              keepPart = true;
              lastStatus = ranged.status;
              lastErr = HttpException('HTTP ${ranged.status ?? ''}');
              final rt = item.totalBytes;
              final rg = item.receivedBytes;
              lastMsg = (ranged.status == 429)
                  ? _friendly(429, lastErr)
                  : (rt != null && rt > 0 && rg > 0)
                  ? 'Interrupted at ${(rg * 100 / rt).round()}% — '
                        'tap Retry to resume.'
                  : 'Connection lost — tap Retry to resume.';
              break;
            }
            debugPrint('[dl] _run ranged fallback status=${ranged.status}');
            if (ranged.status == null || ranged.status == 200) {
              // Range unsupported → single stream below.
            } else if (ranged.status == 401 ||
                ranged.status == 403 ||
                ranged.status == 429) {
              lastStatus = ranged.status;
              lastErr = HttpException('HTTP ${ranged.status}');
              lastMsg = _friendly(ranged.status, lastErr);
              if ((ranged.status == 401 || ranged.status == 403) &&
                  !usedHeaders &&
                  !isBareHost) {
                usedHeaders = true;
                attempt--;
                continue;
              }
              keepPart = ranged.status == 429;
              if (attempt < maxAttempts) {
                await Future.delayed(backoffFor(attempt));
              }
              continue;
            } else {
              lastStatus = ranged.status;
              lastErr = HttpException('HTTP ${ranged.status}');
              lastMsg = _friendly(ranged.status, lastErr);
              continue;
            }
          }
          final startAt = await partLength();
          debugPrint(
            '[dl] _run stream attempt=$attempt from=$startAt bare=${hs.isEmpty}',
          );
          final r = await downloadOnce(hs, startAt, 'stream$attempt');
          lastStatus = r.status;
          lastFinalHost = r.finalHost;
          if (r.status == 200 || r.status == 206) {
            downloadedOk = true;
            break;
          }
          lastErr = HttpException('HTTP ${r.status}');
          lastMsg = _friendly(r.status, lastErr);
          if ((r.status == 401 || r.status == 403) &&
              !usedHeaders &&
              !isBareHost) {
            usedHeaders = true;
            attempt--;
            continue;
          }
          if (r.status == 429 || r.status >= 500) {
            keepPart = true;
            if (attempt < maxAttempts) {
              await Future.delayed(backoffFor(attempt));
            }
            continue;
          }
          break;
        } on _DlCancel {
          rethrow;
        } catch (e) {
          debugPrint('[dl] _run error attempt=$attempt msg=${truncErr(e)}');
          lastErr = e;
          lastMsg = _friendly(lastStatus, e);
          keepPart = true;
          if (attempt < maxAttempts) {
            await Future.delayed(backoffFor(attempt));
          }
        }
      }

      // Final guard: a closed-early stream must never look complete.
      if (downloadedOk) {
        final got = item.receivedBytes;
        final exp = item.totalBytes ?? 0;
        if (exp > 0 && got < exp) {
          debugPrint('[dl] _run short got=$got exp=$exp');
          downloadedOk = false;
          keepPart = true;
          lastMsg =
              'Download interrupted at ${(got * 100 / exp).round()}%. Tap Retry to resume.';
        }
      }

      if (!downloadedOk) {
        debugPrint(
          '[dl] _run forensics final status=$lastStatus finalHost=$lastFinalHost',
        );
        item.status = DlStatus.failed;
        item.error = lastMsg;
        return;
      }
      // Validate: ensure the saved file is actually video (not an HTML
      // error/landing page saved as .mp4). Fail-soft handled by caller;
      // validator exceptions fail open (keep file, allow playback attempt).
      try {
        final len = await partFile.length();
        debugPrint('[dl] _run validate size=$len');
        if (len < 100 * 1024) {
          item.status = DlStatus.failed;
          item.error = 'File too small — link likely expired. Retry.';
          return;
        }
        final end = len < 4096 ? len : 4096;
        final head = await partFile
            .openRead(0, end)
            .fold<List<int>>(<int>[], (prev, e) => prev..addAll(e));
        final text = ascii.decode(head, allowInvalid: true);
        final trimmed = text.trimLeft();
        final lower = text.toLowerCase();
        debugPrint(
          '[dl] _run validate sniff isHtml=${trimmed.startsWith('<') || lower.contains('<html')} size=$len',
        );
        if (trimmed.startsWith('<') || lower.contains('<html')) {
          item.status = DlStatus.failed;
          item.error = 'Server returned a web page, not a video. Link may need a browser or expired.';
          return;
        }
        // Container sniff (informational only, never fail): anything else
        // (mp4 ftyp / MKV / webm / avi / mov signatures or unknown bytes)
        // passes silently for a playback attempt.
      } catch (_) {
        if (item.status == DlStatus.failed) return;
        // Fail-open: fall through to mark done for a playback attempt.
      }
      // Promote the staged file to its final name.
      try {
        if (await file.exists()) await file.delete();
      } catch (_) {}
      try {
        await partFile.rename(item.filePath);
      } catch (_) {
        item.status = DlStatus.failed;
        item.error = 'Could not finalize the downloaded file.';
        return;
      }
      unawaited(_deletePartMeta(item.filePath));
      // ZIP branch: some download links are archives — auto-extract the
      // largest video with streaming I/O and delete the archive. Runs
      // after size + HTML validation (a ZIP starts with 'PK', never '<',
      // so it passes those checks).
      await _extractZipIfNeeded(item, file);
      if (item.status == DlStatus.failed || item.status == DlStatus.canceled) {
        return;
      }
      item.status = DlStatus.done;
      item.progress = 1;
      item.completedAt = DateTime.now();
    } on _DlCancel {
      item.status = DlStatus.canceled;
      item.error = 'Canceled';
      try {
        if (await file.exists()) await file.delete();
      } catch (_) {}
    } on TimeoutException catch (e) {
      debugPrint('[dl] _run timeout msg=${truncErr(e)}');
      if (_canceled.contains(item.id)) {
        item.status = DlStatus.canceled;
        item.error = 'Canceled';
      } else {
        item.status = DlStatus.failed;
        item.error = _friendly(null, e);
      }
      try {
        if (await file.exists() && item.status == DlStatus.canceled) {
          await file.delete();
        }
      } catch (_) {}
    } on SocketException catch (e) {
      debugPrint('[dl] _run socket msg=${truncErr(e)}');
      if (_canceled.contains(item.id)) {
        item.status = DlStatus.canceled;
        item.error = 'Canceled';
        try {
          if (await file.exists()) await file.delete();
        } catch (_) {}
      } else {
        item.status = DlStatus.failed;
        item.error = _friendly(null, e);
      }
    } on HttpException catch (e) {
      debugPrint('[dl] _run http msg=${truncErr(e)}');
      if (_canceled.contains(item.id)) {
        item.status = DlStatus.canceled;
        item.error = 'Canceled';
        try {
          if (await file.exists()) await file.delete();
        } catch (_) {}
      } else {
        item.status = DlStatus.failed;
        item.error = _friendly(null, e);
      }
    } catch (e) {
      if (_canceled.contains(item.id)) {
        item.status = DlStatus.canceled;
        item.error = 'Canceled';
        try {
          if (await file.exists()) await file.delete();
        } catch (_) {}
      } else {
        item.status = DlStatus.failed;
        item.error = '$e'.replaceFirst('Exception: ', '');
      }
    } finally {
      debugPrint(
        '[dl] _run final status=${item.status} error=${(item.error ?? "").length > 120 ? (item.error ?? "").substring(0, 120) : (item.error ?? "")}',
      );
      _closeClients(item.id);
      _canceled.remove(item.id);
      // Keep an interrupted .part so Retry resumes it (with its resume
      // sidecar); drop stray stage files otherwise — the final name
      // only appears after validation.
      if (item.status != DlStatus.done && !keepPart) {
        try {
          if (await partFile.exists()) await partFile.delete();
        } catch (_) {}
        unawaited(_deletePartMeta(item.filePath));
      }
      if (item.status == DlStatus.failed && keepPart) {
        item.resumeBytes = item.receivedBytes;
        if (item.receivedBytes > 0 && !await _hasRangedResume(item)) {
          unawaited(
            _writePartMeta(item, mode: 'stream', bytes: item.receivedBytes),
          );
        }
      } else {
        item.resumeBytes = null;
      }
      if (item.status == DlStatus.done) {
        unawaited(
          DownloadNotifications.complete(id: item.id, title: item.filename),
        );
        unawaited(_maybeLowSpaceCleanup());
      } else if (item.status == DlStatus.failed) {
        unawaited(
          DownloadNotifications.failed(
            id: item.id,
            title: item.filename,
            message: item.error ?? 'Download failed',
          ),
        );
      } else if (item.status == DlStatus.canceled) {
        unawaited(DownloadNotifications.dismiss(item.id));
      }
      notifyListeners();
    }
  }

  void cancel(String id) {
    _pendingLinks.remove(id);
    final item = items[id];
    if (item == null) {
      _closeClients(id);
      return;
    }
    if (item.status == DlStatus.queued) {
      item.status = DlStatus.canceled;
      item.error = 'Canceled';
      unawaited(DownloadNotifications.suppress(id));
      notifyListeners();
      return;
    }
    if (item.status != DlStatus.downloading) return;
    _canceled.add(id);
    _closeClients(id);
    item.status = DlStatus.canceled;
    item.error = 'Canceled';
    // Hide it now instead of waiting for the aborted run to unwind;
    // suppression also blocks progress callbacks already in flight.
    unawaited(DownloadNotifications.suppress(id));
    unawaited(() async {
      try {
        final f = File(item.filePath);
        if (await f.exists()) await f.delete();
        final p = File('${item.filePath}.part');
        if (await p.exists()) await p.delete();
        await _deletePartMeta(item.filePath);
      } catch (_) {}
    }());
    notifyListeners();
  }

  /// Re-resolve fresh direct links for an item using its stored ids.
  /// Throws if the item has no tmdbId/mediaType (caller falls back
  /// to the old retry behavior).
  Future<List<DirectLink>> freshLinks(DlItem item) async {
    final tmdbId = item.tmdbId;
    final mediaType = item.mediaType;
    if (tmdbId == null || mediaType == null) {
      throw Exception('No stored ids — cannot re-resolve.');
    }
    return VidukiLinks(_dio).links(
      tmdbId: tmdbId,
      mediaType: mediaType,
      season: item.season,
      episode: item.episode,
      // A retry means the previous URL failed — never hand back the
      // cached copy, even if it is only a minute old.
      refresh: true,
    );
  }

  /// Re-run a failed/canceled item in place (same id, same file).
  /// When the item carries tmdbId+mediaType, re-resolve fresh links
  /// first (stored signed URLs expire); otherwise reuse the old URL.
  Future<void> retry(String id) async {
    final item = items[id];
    if (item == null) return;
    // A leftover ZIP needs no network: extraction is local. This also
    // recovers archives downloaded before streaming extraction existed.
    try {
      final local = File(item.filePath);
      if (await local.exists() && await _looksLikeZip(local)) {
        await _launch(
          item,
          DirectLink(url: item.url, label: item.title, headers: item.headers),
        );
        return;
      }
    } catch (_) {}
    if (item.url.isEmpty && (item.tmdbId == null || item.mediaType == null)) {
      item.status = DlStatus.failed;
      item.error = 'No stored ids — cannot re-resolve.';
      notifyListeners();
      return;
    }
    if (item.tmdbId != null && item.mediaType != null) {
      List<DirectLink> fresh;
      try {
        fresh = await freshLinks(item);
      } catch (e) {
        item.status = DlStatus.failed;
        item.error = '$e'.replaceFirst('Exception: ', '');
        notifyListeners();
        return;
      }
      if (fresh.isEmpty) {
        item.status = DlStatus.failed;
        item.error = 'No links right now.';
        notifyListeners();
        return;
      }
      // A captcha-gated source cannot be replayed from the Downloads
      // list: the signed file URL is only produced after the user solves
      // the page. Keep the old URL and tell them to verify again from
      // the title screen instead of downloading the HTML gate.
      final usable = fresh.where((l) => !l.requiresCaptcha).toList();
      if (usable.isEmpty) {
        item.status = DlStatus.failed;
        item.error = 'Link expired — verify the captcha again to re-download.';
        notifyListeners();
        return;
      }
      DirectLink? pick;
      for (final l in usable) {
        if (l.url == item.url) {
          pick = l;
          break;
        }
      }
      if (pick == null) {
        for (final l in usable) {
          if (l.oneClick) {
            pick = l;
            break;
          }
        }
      }
      final chosen = pick ?? usable.first;
      // Keep filename + path; refresh the (possibly expired) URL/headers.
      item.url = chosen.url;
      item.headers = chosen.headers;
      // A fresh resolution re-supplies the twin mirror for a retry.
      final mirrors = chosen.alternates.where((u) => u != chosen.url).toList();
      item.alternates
        ..clear()
        ..addAll(mirrors);
      await _launch(item, chosen);
      return;
    }
    await _launch(
      item,
      DirectLink(url: item.url, label: item.title, headers: item.headers),
    );
  }

  Future<void> remove(String id, bool deleteFile) async {
    _pendingLinks.remove(id);
    cancel(id);
    unawaited(DownloadNotifications.suppress(id));
    final item = items.remove(id);
    if (deleteFile && item != null) {
      try {
        final f = File(item.filePath);
        if (await f.exists()) await f.delete();
        final p = File('${item.filePath}.part');
        if (await p.exists()) await p.delete();
        final m = File(_metaPath(item.filePath));
        if (await m.exists()) await m.delete();
        await _deletePartMeta(item.filePath);
      } catch (_) {}
    }
    notifyListeners();
  }
}

const _videoExtensions = <String>[
  '.mp4',
  '.mkv',
  '.webm',
  '.mov',
  '.avi',
  '.m4v',
  '.ts',
  '.m2ts',
];

const _zipDoneMarker = '.movies_unloaded_complete';

/// One video extracted from a ZIP archive. Kept as a tiny value object so
/// the manager can register every entry without retaining archive handles.
class _ZipVideo {
  const _ZipVideo(this.path, this.size);

  final String path;
  final int size;
}

/// Runs in a background isolate. Opens the ZIP through [InputFileStream]
/// and streams every video entry straight to disk, so neither the archive
/// nor any extracted file is ever held in memory. A marker file is written
/// only after all videos are complete; rehydrate uses it to distinguish a
/// finished extraction from one interrupted by an app kill.
Map<String, Object?> _extractZipVideos(Map<String, String> job) {
  final zipPath = job['zipPath']!;
  final outDirPath = job['outDir']!;
  final input = InputFileStream(zipPath);
  Archive? archive;
  final written = <String>[];
  try {
    Directory(outDirPath).createSync(recursive: true);
    // Clear any marker from an older extraction with the same archive
    // name; the marker must only describe this attempt's output.
    try {
      File(p.join(outDirPath, _zipDoneMarker)).deleteSync();
    } catch (_) {}
    try {
      archive = ZipDecoder().decodeStream(input);
    } catch (e) {
      return <String, Object?>{
        'videos': const <Object?>[],
        'error': 'corrupt',
        'message': '$e',
      };
    }
    const videoExts = _videoExtensions;
    final candidates = <Map<String, Object?>>[];
    for (final entry in archive.files) {
      if (!entry.isFile || entry.isSymbolicLink) continue;
      final rel = _safeZipEntry(entry.name);
      if (rel == null) continue;
      final lower = rel.toLowerCase();
      if (!videoExts.any(lower.endsWith)) continue;
      if (entry.size <= 0) continue;
      candidates.add(<String, Object?>{'entry': entry, 'rel': rel});
    }
    if (candidates.isEmpty) {
      return <String, Object?>{
        'videos': const <Object?>[],
        'error': 'novideo',
        'entries': archive.files.length,
      };
    }
    candidates.sort(
      (a, b) => (a['rel'] as String).toLowerCase().compareTo(
        (b['rel'] as String).toLowerCase(),
      ),
    );
    final root = p.normalize(outDirPath);
    final usedPaths = <String>{};
    final videos = <Map<String, Object?>>[];
    for (final candidate in candidates) {
      final entry = candidate['entry'] as ArchiveFile;
      final rel = candidate['rel'] as String;
      final outPath = p.join(outDirPath, rel);
      final normalizedOut = p.normalize(outPath);
      if (!p.isWithin(root, normalizedOut) || !usedPaths.add(normalizedOut)) {
        continue;
      }
      File(outPath).parent.createSync(recursive: true);
      written.add(outPath);
      final output = OutputFileStream(outPath, bufferSize: 1 << 20);
      try {
        entry.writeContent(output);
        if (entry.size > 0 && output.length != entry.size) {
          throw ArchiveException('Zip entry size mismatch: $rel');
        }
      } finally {
        output.closeSync();
      }
      videos.add(<String, Object?>{
        'path': outPath,
        'size': entry.size,
        'name': rel,
      });
    }
    if (videos.isEmpty) {
      return <String, Object?>{
        'videos': const <Object?>[],
        'error': 'novideo',
        'entries': archive.files.length,
      };
    }
    File(p.join(outDirPath, _zipDoneMarker)).writeAsStringSync('1');
    return <String, Object?>{'videos': videos, 'entries': archive.files.length};
  } catch (e) {
    for (final path in written) {
      try {
        File(path).deleteSync();
      } catch (_) {}
    }
    return <String, Object?>{
      'videos': const <Object?>[],
      'error': 'extract',
      'message': '$e',
    };
  } finally {
    archive?.clearSync();
    input.closeSync();
  }
}

String? _safeZipEntry(String raw) {
  final name = raw.replaceAll('\\', '/').trim();
  if (name.isEmpty || name.contains('\u0000')) return null;
  if (RegExp(r'^[a-zA-Z]:/').hasMatch(name)) return null;
  final normalized = p.normalize(name);
  if (normalized == '.' ||
      normalized == '..' ||
      normalized.startsWith('../') ||
      p.isAbsolute(normalized)) {
    return null;
  }
  return normalized;
}

/// Serializes async file writes so parallel chunk workers can share one
/// RandomAccessFile without interleaving setPosition/write pairs.
class _Serial {
  Future<void> _tail = Future<void>.value();

  Future<T> run<T>(Future<T> Function() fn) {
    final next = _tail.then((_) => fn());
    _tail = next.then((_) {}, onError: (_) {});
    return next;
  }
}

final downloadManagerProvider = ChangeNotifierProvider<DownloadManager>(
  (_) => DownloadManager(),
);
