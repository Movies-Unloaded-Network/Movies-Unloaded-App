import 'dart:math' as math;

/// Pure, network-free logic for the adaptive ranged downloader. Kept
/// free of dart:io so every policy below is fully unit-testable:
///  - [AdaptiveRangeController] benchmarks worker-widths 1/2/4/8 and
///    settles on the fastest stable one.
///  - [ChunkLedger] plans 4-8 MB chunk claims, tracks completion (in
///    any order), keeps written prefixes of partial chunks and can be
///    serialized so an interrupted download resumes across restarts.
///  - [RetryPolicy] bounds per-chunk retries with exponential backoff.
///  - [Representation] guards "same URL -> same bytes": size/etag/
///    last-modified must not drift between probe and chunk responses.
///  - [HostHints] caches the worker width that worked per host for a
///    bounded time, used only as an initial hint (never trusted).

/// Chunk size for ranged downloads (spec window: 4-8 MB).
const int kChunkSize = 8 * 1024 * 1024;

/// Worker-width ladder walked while benchmarking a host.
const List<int> kWorkerLadder = <int>[1, 2, 4, 8];

/// Picks the ladder index for a cached host hint (largest width that
/// does not exceed the hint; no hint -> single connection).
int ladderIndexFor(List<int> ladder, int? hint) {
  if (hint == null || ladder.isEmpty) return 0;
  var idx = 0;
  for (var i = 0; i < ladder.length; i++) {
    if (ladder[i] <= hint) idx = i;
  }
  return idx;
}

/// Window-based concurrency controller. The manager feeds one window
/// (~4s) at a time; the controller decides the next pool width.
///
/// Rules:
///  - Throughput clearly better than the best seen (+15%) -> climb the
///    ladder (unless locked).
///  - Two consecutive windows without a clear gain -> step back one
///    rung and lock (keep the last width that actually paid).
///  - A window with errors -> hold; two error windows in a row shrink.
///  - Two+ errors in one window shrink immediately.
class AdaptiveRangeController {
  AdaptiveRangeController({int initialIndex = 0, List<int>? ladder})
      : ladder = List<int>.unmodifiable(ladder ?? kWorkerLadder) {
    _index = math.min(math.max(initialIndex, 0), this.ladder.length - 1);
  }

  final List<int> ladder;
  late int _index;
  double _bestBps = 0;
  int _stale = 0;
  int _warn = 0;
  bool _locked = false;

  int get index => _index;
  int get workers => ladder[_index];
  double get bestBps => _bestBps;
  bool get locked => _locked;

  /// Feed one measurement window: [bps] aggregate bytes/sec (<=0 means
  /// stall), [errors] transfer errors observed in the window.
  int onWindow(double bps, int errors) {
    if (errors >= 2) {
      _warn = 0;
      _stale = 0;
      if (_index > 0) _index--;
      return workers;
    }
    if (errors == 1) {
      _warn++;
      if (_warn >= 2) {
        _warn = 0;
        _stale = 0;
        if (_index > 0) _index--;
      }
      return workers;
    }
    _warn = 0;
    if (bps <= 0) return workers;
    if (bps > _bestBps * 1.15) {
      _bestBps = bps;
      _stale = 0;
      if (!_locked && _index < ladder.length - 1) _index++;
      return workers;
    }
    _stale++;
    if (_stale >= 2 && !_locked) {
      if (_index > 0) _index--;
      _locked = true;
    }
    return workers;
  }
}

/// Tracks chunk completion for one ranged file. Chunks are claimed
/// from a rotating cursor; completions may arrive out of order;
/// partial chunks remember their written prefix so retries resume
/// mid-chunk instead of re-downloading it.
class ChunkLedger {
  ChunkLedger._(this.total, this.chunkSize, this._state, this._partial)
      : chunkCount = _state.length;

  factory ChunkLedger({required int total, required int chunkSize}) {
    final n = total <= 0 || chunkSize <= 0
        ? 0
        : (total + chunkSize - 1) ~/ chunkSize;
    return ChunkLedger._(
      total,
      chunkSize,
      List<int>.filled(n, 0),
      List<int>.filled(n, 0),
    );
  }

  final int total;
  final int chunkSize;
  final int chunkCount;

  // 0 = missing, 1 = in flight, 2 = done.
  final List<int> _state;
  final List<int> _partial; // bytes written from this chunk's start
  int _cursor = 0;
  int _done = 0;
  int _doneBytes = 0;

  int get doneChunks => _done;
  int get doneBytes => _doneBytes;

  /// Bytes written for chunks that are not complete yet (in-flight or
  /// requeued). Used to start progress where an interrupted run left.
  int get partialBytes {
    var sum = 0;
    for (var i = 0; i < chunkCount; i++) {
      if (_state[i] != 2) sum += _partial[i];
    }
    return sum;
  }

  bool get allDone => chunkCount > 0 && _done >= chunkCount;

  int chunkStart(int i) => i * chunkSize;
  int chunkEnd(int i) => math.min(chunkStart(i) + chunkSize, total) - 1;
  int spanLength(int i) => chunkEnd(i) - chunkStart(i) + 1;

  /// Next chunk to download, or null when every chunk is done or in
  /// flight. [from] accounts for a previously written prefix (>= start).
  ({int index, int start, int end, int from})? claim() {
    if (chunkCount == 0) return null;
    for (var i = 0; i < chunkCount; i++) {
      final idx = (_cursor + i) % chunkCount;
      if (_state[idx] == 0) {
        _state[idx] = 1;
        final start = chunkStart(idx);
        final end = chunkEnd(idx);
        final written = _partial[idx].clamp(0, end - start + 1);
        final from = written >= end - start + 1 ? end : start + written;
        return (index: idx, start: start, end: end, from: from);
      }
    }
    return null;
  }

  void markDone(int index) {
    if (index < 0 || index >= chunkCount || _state[index] == 2) return;
    _state[index] = 2;
    _partial[index] = spanLength(index);
    _done++;
    _doneBytes += spanLength(index);
    while (_cursor < chunkCount && _state[_cursor] == 2) {
      _cursor++;
    }
  }

  /// Return an in-flight chunk with the bytes already written from its
  /// start (0 = nothing written). Never rewinds past a recorded prefix.
  void requeue(int index, int bytesWritten) {
    if (index < 0 || index >= chunkCount || _state[index] == 2) return;
    _state[index] = 0;
    final w = bytesWritten.clamp(0, spanLength(index));
    if (w > _partial[index]) _partial[index] = w;
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'v': 1,
        'total': total,
        'chunk': chunkSize,
        'state': _state.join(),
        'partial': <String, int>{
          for (var i = 0; i < chunkCount; i++)
            if (_state[i] != 2 && _partial[i] > 0) '$i': _partial[i],
        },
      };

  static ChunkLedger? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final total = (raw['total'] as num?)?.toInt() ?? 0;
    final chunk = (raw['chunk'] as num?)?.toInt() ?? 0;
    final s = raw['state'] as String?;
    if (total <= 0 || chunk <= 0 || s == null || s.isEmpty) return null;
    final n = (total + chunk - 1) ~/ chunk;
    if (s.length != n) return null;
    // In-flight chunks from a crash snapshot become missing again.
    final state =
        List<int>.generate(n, (i) => s[i] == '2' ? 2 : 0, growable: false);
    final partial = List<int>.filled(n, 0);
    final p = raw['partial'];
    if (p is Map) {
      p.forEach((k, v) {
        final i = int.tryParse('$k');
        if (i != null && i >= 0 && i < n && v is num) {
          partial[i] = v.toInt();
        }
      });
    }
    final led = ChunkLedger._(total, chunk, state, partial);
    led._recount();
    return led;
  }

  void _recount() {
    _done = 0;
    _doneBytes = 0;
    for (var i = 0; i < chunkCount; i++) {
      if (_state[i] == 2) {
        _done++;
        _doneBytes += spanLength(i);
      }
    }
    _cursor = 0;
    while (_cursor < chunkCount && _state[_cursor] == 2) {
      _cursor++;
    }
  }
}

/// Per-chunk retry budget with exponential backoff (2s, 4s, 8s...).
class RetryPolicy {
  const RetryPolicy({this.maxTries = 3, this.base = const Duration(seconds: 2)});

  final int maxTries;
  final Duration base;

  Duration delayFor(int tryNumber) {
    final n = (tryNumber - 1).clamp(0, 6);
    return base * math.pow(2, n).toInt();
  }
}

/// Identity of the served bytes as advertised by HTTP headers.
class Representation {
  const Representation({this.total, this.etag, this.lastModified});

  final int? total;
  final String? etag;
  final String? lastModified;

  static String? normEtag(String? raw) {
    if (raw == null) return null;
    final t = raw.replaceAll('"', '').trim();
    return (t.isEmpty || t == '-') ? null : t;
  }

  /// False only when both sides advertise a value and they disagree.
  bool sameAs(Representation other) {
    if (total != null && other.total != null && total != other.total) {
      return false;
    }
    final a = normEtag(etag);
    final b = normEtag(other.etag);
    if (a != null && b != null && a != b) return false;
    if (lastModified != null &&
        other.lastModified != null &&
        lastModified != other.lastModified) {
      return false;
    }
    return true;
  }
}

class HostHint {
  const HostHint({required this.workers, required this.atMs});

  final int workers;
  final int atMs;

  Map<String, dynamic> toJson() => <String, dynamic>{'w': workers, 'at': atMs};

  static HostHint? fromJson(Object? j) {
    if (j is! Map) return null;
    final w = (j['w'] as num?)?.toInt();
    final at = (j['at'] as num?)?.toInt();
    if (w == null || w <= 0 || at == null) return null;
    return HostHint(workers: w, atMs: at);
  }
}

/// Bounded, TTL-ed cache of the worker width that last worked per
/// host. Hints are advisory: the controller still benchmarks/verifies
/// ranges on every download because URLs (and their backends) change.
class HostHints {
  HostHints([Object? from]) {
    if (from is Map) {
      from.forEach((k, v) {
        final h = HostHint.fromJson(v);
        if (h != null && '$k'.isNotEmpty) _map['$k'] = h;
      });
    }
  }

  static const int ttlMs = 24 * 60 * 60 * 1000;
  static const int maxEntries = 32;

  final Map<String, HostHint> _map = <String, HostHint>{};

  int get length => _map.length;

  int? workersFor(String host, int nowMs) {
    final h = _map[host];
    if (h == null) return null;
    if (nowMs - h.atMs > ttlMs) {
      _map.remove(host);
      return null;
    }
    return h.workers;
  }

  void record(String host, int workers, int nowMs) {
    if (host.isEmpty || workers <= 0) return;
    _map[host] = HostHint(workers: workers, atMs: nowMs);
    while (_map.length > maxEntries) {
      String? oldest;
      var best = 1 << 62;
      _map.forEach((k, v) {
        if (v.atMs < best) {
          best = v.atMs;
          oldest = k;
        }
      });
      if (oldest == null) break;
      _map.remove(oldest);
    }
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        for (final e in _map.entries) e.key: e.value.toJson(),
      };
}
