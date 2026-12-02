import 'package:flutter_test/flutter_test.dart';
import 'package:movies_unloaded/src/data/download/adaptive_download.dart';

void main() {
  group('AdaptiveRangeController', () {
    test('starts at one connection and climbs while throughput improves',
        () {
      final c = AdaptiveRangeController();
      expect(c.workers, 1);
      expect(c.onWindow(1000000, 0), 2);
      expect(c.onWindow(2000000, 0), 4);
      expect(c.onWindow(4000000, 0), 8);
      expect(c.onWindow(8000000, 0), 8, reason: 'ladder tops out at 8');
    });

    test('plateau steps back one rung and locks', () {
      final c = AdaptiveRangeController();
      c.onWindow(1000000, 0); // -> 2
      c.onWindow(2000000, 0); // -> 4
      expect(c.workers, 4, reason: 'climbed to 4');
      c.onWindow(2000000, 0); // stale 1
      expect(c.workers, 4);
      c.onWindow(2000000, 0); // stale 2 -> step back + lock
      expect(c.workers, 2);
      expect(c.locked, isTrue);
      c.onWindow(9000000, 0); // improvement cannot unlock
      expect(c.workers, 2);
    });

    test('two+ errors in one window shrink immediately', () {
      final c = AdaptiveRangeController(initialIndex: 3);
      expect(c.workers, 8);
      expect(c.onWindow(0, 3), 4);
      expect(c.onWindow(0, 2), 2);
    });

    test('single-error windows shrink only after two in a row', () {
      final c = AdaptiveRangeController(initialIndex: 2); // 4 workers
      c.onWindow(1000, 1);
      expect(c.workers, 4);
      c.onWindow(1000, 1);
      expect(c.workers, 2);
    });

    test('stall windows (bps<=0) never climb', () {
      final c = AdaptiveRangeController();
      c.onWindow(0, 0);
      expect(c.workers, 1);
    });

    test('initial index is clamped to the ladder', () {
      expect(AdaptiveRangeController(initialIndex: 99).workers, 8);
      expect(AdaptiveRangeController(initialIndex: -5).workers, 1);
    });
  });

  group('ladderIndexFor', () {
    test('no hint means single connection', () {
      expect(ladderIndexFor(kWorkerLadder, null), 0);
    });
    test('hint maps to the largest width not exceeding it', () {
      expect(ladderIndexFor(kWorkerLadder, 1), 0);
      expect(ladderIndexFor(kWorkerLadder, 2), 1);
      expect(ladderIndexFor(kWorkerLadder, 3), 1);
      expect(ladderIndexFor(kWorkerLadder, 4), 2);
      expect(ladderIndexFor(kWorkerLadder, 8), 3);
      expect(ladderIndexFor(kWorkerLadder, 100), 3);
    });
  });

  group('ChunkLedger', () {
    test('sequential claims cover the file exactly once', () {
      const total = 8 * 1024 * 1024 * 3 + 123; // 3 chunks + tail
      final led = ChunkLedger(total: total, chunkSize: kChunkSize);
      expect(led.chunkCount, 4);
      final written = <List<int>>[];
      while (true) {
        final c = led.claim();
        if (c == null) break;
        written.add([c.from, c.end]);
        led.markDone(c.index);
      }
      expect(led.allDone, isTrue);
      expect(led.doneBytes, total);
      _expectNoOverlapAndFullCoverage(written, total);
    });

    test('claims return null once everything is in flight', () {
      final led = ChunkLedger(total: kChunkSize * 2, chunkSize: kChunkSize);
      expect(led.claim(), isNotNull);
      expect(led.claim(), isNotNull);
      expect(led.claim(), isNull);
    });

    test('requeued chunk resumes from its written prefix', () {
      final led = ChunkLedger(total: kChunkSize * 2, chunkSize: kChunkSize);
      final a = led.claim()!;
      final b = led.claim()!;
      expect(a.index, 0);
      expect(b.index, 1);
      led.requeue(a.index, 12345);
      final again = led.claim()!;
      expect(again.index, 0);
      expect(again.start, 0);
      expect(again.from, 12345, reason: 'resumes mid-chunk');
      led.markDone(again.index);
      led.markDone(b.index);
      expect(led.allDone, isTrue);
      expect(led.doneBytes, kChunkSize * 2);
    });

    test('partial prefixes never rewind on repeated requeues', () {
      final led = ChunkLedger(total: kChunkSize, chunkSize: kChunkSize);
      final a = led.claim()!;
      led.requeue(a.index, 5000);
      final b = led.claim()!;
      expect(b.from, 5000);
      led.requeue(b.index, 1000); // smaller report must not rewind
      final c = led.claim()!;
      expect(c.from, 5000);
    });

    test('out-of-order completion advances the cursor correctly', () {
      final led = ChunkLedger(total: kChunkSize * 3, chunkSize: kChunkSize);
      final a = led.claim()!;
      final b = led.claim()!;
      final c = led.claim()!;
      led.markDone(c.index); // last first
      led.markDone(a.index);
      expect(led.allDone, isFalse);
      led.markDone(b.index);
      expect(led.allDone, isTrue);
      expect(led.doneChunks, 3);
      expect(led.claim(), isNull);
    });

    test('markDone is idempotent and doneBytes counts spans once', () {
      final led = ChunkLedger(total: kChunkSize + 10, chunkSize: kChunkSize);
      led.markDone(0);
      led.markDone(0);
      expect(led.doneBytes, kChunkSize);
      expect(led.doneChunks, 1);
    });

    test('serialization round-trips progress and partial prefixes', () {
      final led = ChunkLedger(total: kChunkSize * 3, chunkSize: kChunkSize);
      final a = led.claim()!;
      final b = led.claim()!;
      led.markDone(a.index);
      led.requeue(b.index, 777);
      final restored = ChunkLedger.fromJson(led.toJson())!;
      expect(restored.total, led.total);
      expect(restored.chunkSize, led.chunkSize);
      expect(restored.chunkCount, led.chunkCount);
      expect(restored.doneChunks, 1);
      expect(restored.doneBytes, kChunkSize);
      // In-flight chunk b came back as missing but keeps its prefix.
      final c = restored.claim()!;
      expect(c.index, 1);
      expect(c.from, kChunkSize + 777);
      // Chunk 0 is done and never re-claimed.
      restored.markDone(c.index);
      final d = restored.claim()!;
      expect(d.index, 2);
    });

    test('fromJson rejects malformed snapshots', () {
      expect(ChunkLedger.fromJson(null), isNull);
      expect(ChunkLedger.fromJson('nope'), isNull);
      expect(
        ChunkLedger.fromJson(<String, dynamic>{
          'total': 100,
          'chunk': 10,
          'state': '22', // wrong length
        }),
        isNull,
      );
      expect(
        ChunkLedger.fromJson(<String, dynamic>{
          'total': 0,
          'chunk': 10,
          'state': '',
        }),
        isNull,
      );
    });

    test('assembled writes never overlap and cover the whole file '
        'even with interleaved requeues', () {
      const total = 32 * 1024 * 1024 + 513;
      final led = ChunkLedger(total: total, chunkSize: kChunkSize);
      final written = <List<int>>[];
      var guard = 0;
      while (!led.allDone && guard++ < 100) {
        final c = led.claim();
        if (c == null) break;
        // Simulate a flaky chunk: abort halfway, requeue, re-claim.
        if (guard % 3 == 0 && c.end > c.from) {
          final wroteTo = c.from + ((c.end - c.from) ~/ 2);
          written.add([c.from, wroteTo]);
          led.requeue(c.index, wroteTo - c.start + 1);
          final again = led.claim();
          if (again == null) continue;
          written.add([again.from, again.end]);
          led.markDone(again.index);
        } else {
          written.add([c.from, c.end]);
          led.markDone(c.index);
        }
      }
      expect(led.allDone, isTrue);
      expect(led.doneBytes, total);
      _expectNoOverlapAndFullCoverage(written, total);
    });
  });

  group('RetryPolicy', () {
    test('exponential backoff 2s/4s/8s with 3 tries', () {
      const p = RetryPolicy();
      expect(p.maxTries, 3);
      expect(p.delayFor(1), const Duration(seconds: 2));
      expect(p.delayFor(2), const Duration(seconds: 4));
      expect(p.delayFor(3), const Duration(seconds: 8));
      expect(p.delayFor(4), const Duration(seconds: 16));
    });
  });

  group('Representation', () {
    test('same size/etag/modified is consistent', () {
      const a = Representation(
        total: 100,
        etag: '"abc"',
        lastModified: 'Mon, 01 Jan 2026 00:00:00 GMT',
      );
      const b = Representation(
        total: 100,
        etag: 'abc',
        lastModified: 'Mon, 01 Jan 2026 00:00:00 GMT',
      );
      expect(a.sameAs(b), isTrue);
    });

    test('size drift is detected', () {
      expect(
        const Representation(total: 100).sameAs(const Representation(total: 101)),
        isFalse,
      );
    });

    test('etag drift is detected, missing values tolerated', () {
      expect(
        const Representation(etag: '"a"').sameAs(const Representation(etag: '"b"')),
        isFalse,
      );
      expect(
        const Representation(etag: '"a"').sameAs(const Representation()),
        isTrue,
      );
      expect(
        const Representation(etag: '-').sameAs(const Representation(etag: '-')),
        isTrue,
      );
    });

    test('last-modified drift is detected', () {
      expect(
        const Representation(lastModified: 'x').sameAs(
          const Representation(lastModified: 'y'),
        ),
        isFalse,
      );
    });
  });

  group('HostHints', () {
    test('records and reads hints, ignoring junk', () {
      final h = HostHints();
      h.record('files.example.com', 4, 1000);
      expect(h.workersFor('files.example.com', 2000), 4);
      h.record('', 8, 1000);
      h.record('x', 0, 1000);
      expect(h.length, 1);
    });

    test('expires stale hints after the TTL', () {
      final h = HostHints();
      h.record('a', 2, 0);
      expect(h.workersFor('a', HostHints.ttlMs + 1), isNull);
      expect(h.length, 0);
    });

    test('caps the table and evicts the oldest entry', () {
      final h = HostHints();
      for (var i = 0; i < HostHints.maxEntries + 5; i++) {
        h.record('h$i', 2, i);
      }
      expect(h.length, HostHints.maxEntries);
      expect(h.workersFor('h0', 1000), isNull);
      expect(h.workersFor('h${HostHints.maxEntries + 4}', 1000), 2);
    });

    test('json round-trip', () {
      final h = HostHints();
      h.record('a', 8, 42);
      final back = HostHints(h.toJson());
      expect(back.workersFor('a', 43), 8);
      expect(HostHints(const {'bad': 5}).length, 0);
    });
  });
}

void _expectNoOverlapAndFullCoverage(List<List<int>> intervals, int total) {
  final sorted = [...intervals.where((i) => i[1] >= i[0])]
    ..sort((a, b) => a[0].compareTo(b[0]));
  var cursor = 0;
  for (final i in sorted) {
    expect(i[0], cursor,
        reason: 'interval $i overlaps a previous write or leaves a hole');
    expect(i[1], greaterThanOrEqualTo(i[0]));
    expect(i[0], greaterThanOrEqualTo(0));
    expect(i[1], lessThan(total));
    cursor = i[1] + 1;
  }
  expect(cursor, total, reason: 'writes must cover every byte');
}
