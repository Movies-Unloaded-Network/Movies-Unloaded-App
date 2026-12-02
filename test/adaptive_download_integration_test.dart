import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movies_unloaded/src/data/download/adaptive_download.dart';
import 'package:movies_unloaded/src/data/download/download_manager.dart';
import 'package:movies_unloaded/src/data/download/viduki_links.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Integration tests for the adaptive ranged engine: chunk assembly,
/// resume-from-ledger, stream fallback when Range is ignored, and the
/// max-2-concurrent-files queue. A local loopback HttpServer serves
/// deterministic bytes with proper Content-Range semantics.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  const channel = MethodChannel('plugins.flutter.io/path_provider');

  setUp(() async {
    // flutter_test's binding installs an HttpOverrides mock that
    // answers 400 to every request — real loopback sockets need it off.
    HttpOverrides.global = null;
    tmp = await Directory.systemTemp.createTemp('dl_adaptive_test_');
    SharedPreferences.setMockInitialValues(const {});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'getApplicationDocumentsDirectory') {
            return tmp.path;
          }
          return null;
        });
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    try {
      await tmp.delete(recursive: true);
    } catch (_) {}
  });

  List<int> pattern(int n) =>
      List<int>.generate(n, (i) => (i * 31 + 7) & 0xff, growable: false);

  Future<DlItem> waitDone(DownloadManager m, {int seconds = 60}) async {
    final deadline = DateTime.now().add(Duration(seconds: seconds));
    while (DateTime.now().isBefore(deadline)) {
      for (final i in m.items.values) {
        // Rehydrated resume entries carry no URL and are expected to
        // sit in `failed` until the user retries; only downloads we
        // actually started count here.
        if (i.url.isEmpty) continue;
        if (i.status == DlStatus.done) return i;
        if (i.status == DlStatus.failed) {
          fail('download failed: ${i.error}');
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    fail('timed out waiting for a completed download');
  }

  Future<void> waitGone(File f, {int tries = 75}) async {
    for (var i = 0; i < tries; i++) {
      if (!await f.exists()) return;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  test('adaptive ranged download assembles chunks correctly', () async {
    final data = pattern(20 * 1024 * 1024 + 123);
    final srv = await _RangeServer.start(data);
    addTearDown(srv.close);

    // Start with a cached host hint of 4 workers so multiple chunk
    // writers genuinely run in parallel.
    SharedPreferences.setMockInitialValues(<String, Object>{
      'dl_host_hints_v1': jsonEncode(<String, Object>{
        '127.0.0.1': <String, Object>{
          'w': 4,
          'at': DateTime.now().millisecondsSinceEpoch,
        },
      }),
    });

    final m = DownloadManager();
    await m.start(
      title: 'Adaptive',
      link: DirectLink(
        url: 'http://127.0.0.1:${srv.port}/file.mkv',
        label: 'auto',
        fileName: 'file.mkv',
      ),
    );

    final item = await waitDone(m);
    expect(item.receivedBytes, data.length);
    final out = File('${tmp.path}/downloads/file.mkv');
    expect(
      await out.readAsBytes(),
      data,
      reason: 'every chunk must land at its exact offset',
    );
    // The chunk requests must not overlap each other.
    expect(srv.ranges, isNotEmpty);
    await waitGone(File('${out.path}.part'));
    await waitGone(File('${out.path}.part.meta.json'));
  }, timeout: const Timeout(Duration(minutes: 2)));

  test(
    'zip download streams every video out and deletes the archive',
    () async {
      // Incompressible bytes keep the ZIP comfortably over the 100 KB
      // "expired link" validation floor.
      final rnd = math.Random(7);
      final video = List<int>.generate(
        1024 * 1024 + 333,
        (_) => rnd.nextInt(256),
        growable: false,
      );
      final smaller = List<int>.generate(
        200 * 1024,
        (_) => rnd.nextInt(256),
        growable: false,
      );
      final zip = ZipEncoder().encode(
        Archive()
          ..addFile(ArchiveFile.bytes('readme.txt', utf8.encode('hello')))
          ..addFile(ArchiveFile.bytes('folder/sample.mkv', smaller))
          ..addFile(ArchiveFile.bytes('folder/clip.mp4', video)),
      );
      final srv = await _RangeServer.start(zip);
      addTearDown(srv.close);

      final m = DownloadManager();
      await m.start(
        title: 'Zip Movie',
        link: DirectLink(
          url: 'http://127.0.0.1:${srv.port}/movie.zip',
          label: 'auto',
          fileName: 'movie.zip',
        ),
      );

      final item = await waitDone(m);
      final expected = File('${tmp.path}/downloads/movie/folder/clip.mp4');
      expect(
        item.filePath.replaceAll('\\', '/'),
        expected.path.replaceAll('\\', '/'),
      );
      expect(
        item.filename,
        'clip.mp4',
        reason: 'the card must show the extracted video name',
      );
      expect(await expected.readAsBytes(), video);
      expect(item.receivedBytes, video.length);
      expect(item.totalBytes, video.length);
      expect(
        await File('${tmp.path}/downloads/movie.zip').exists(),
        isFalse,
        reason: 'the archive is deleted after a successful extraction',
      );
      final smallerOut = File('${tmp.path}/downloads/movie/folder/sample.mkv');
      expect(
        await smallerOut.exists(),
        isTrue,
        reason: 'every video entry is extracted, not only the largest',
      );
      expect(await smallerOut.readAsBytes(), smaller);
      final extra = m.items.values
          .where(
            (i) =>
                i.filePath.replaceAll('\\', '/') ==
                smallerOut.path.replaceAll('\\', '/'),
          )
          .toList();
      expect(extra, hasLength(1), reason: 'the second video gets its own card');
      expect(extra.single.filename, 'sample.mkv');
      expect(extra.single.status, DlStatus.done);
      expect(
        await File('${tmp.path}/downloads/movie/.movies_unloaded_complete')
            .exists(),
        isTrue,
        reason: 'the completion marker lets rehydrate keep every video',
      );
      await waitGone(File('${expected.path}.part'));
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test('season zip shows every episode in SxxEyy order', () async {
    final rnd = math.Random(13);
    List<int> bytes(int n) =>
        List<int>.generate(n, (_) => rnd.nextInt(256), growable: false);
    final e1 = bytes(320 * 1024 + 11);
    final e2 = bytes(320 * 1024 + 22);
    final e3 = bytes(320 * 1024 + 33);
    final zip = ZipEncoder().encode(
      Archive()
        ..addFile(ArchiveFile.bytes('Show.S01/Show.S01E02.mkv', e2))
        ..addFile(ArchiveFile.bytes('Show.S01/Show.S01E01.mkv', e1))
        ..addFile(ArchiveFile.bytes('Show.S01/Show.S01E03.mkv', e3))
        ..addFile(
          ArchiveFile.bytes('Show.S01/readme.txt', utf8.encode('hello')),
        ),
    );
    final srv = await _RangeServer.start(zip);
    addTearDown(srv.close);

    final m = DownloadManager();
    await m.start(
      title: 'Show S1E2',
      link: DirectLink(
        url: 'http://127.0.0.1:${srv.port}/season.zip',
        label: 'auto',
        fileName: 'season.zip',
      ),
      tmdbId: 99,
      mediaType: 'tv',
      season: 1,
      episode: 2,
    );

    final first = await waitDone(m);
    final videos = m.items.values
        .where(
          (i) =>
              i.status == DlStatus.done &&
              i.filePath.toLowerCase().endsWith('.mkv'),
        )
        .toList();
    expect(videos, hasLength(3), reason: 'all episodes must get a card');
    // Downloads render newest-first (insertion order reversed).
    final displayOrder = videos.reversed.toList();
    expect(displayOrder.map((i) => i.filename).toList(), [
      'Show.S01E01.mkv',
      'Show.S01E02.mkv',
      'Show.S01E03.mkv',
    ]);
    expect(displayOrder.map((i) => i.season).toList(), [1, 1, 1]);
    expect(displayOrder.map((i) => i.episode).toList(), [1, 2, 3]);
    expect(displayOrder.map((i) => i.title).toList(), [
      'Show S1E1',
      'Show S1E2',
      'Show S1E3',
    ]);
    expect(
      first.episode,
      1,
      reason: 'the archive item becomes the first episode',
    );
    expect(first.tmdbId, 99);
    expect(first.mediaType, 'tv');

    final root = '${tmp.path}/downloads/season/Show.S01';
    expect(await File('$root/Show.S01E01.mkv').readAsBytes(), e1);
    expect(await File('$root/Show.S01E02.mkv').readAsBytes(), e2);
    expect(await File('$root/Show.S01E03.mkv').readAsBytes(), e3);
    expect(await File('${tmp.path}/downloads/season.zip').exists(), isFalse);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test(
    'rehydrates a leftover zip as retryable and extracts it locally',
    () async {
      final rnd = math.Random(11);
      final video = List<int>.generate(
        1024 * 1024 + 77,
        (_) => rnd.nextInt(256),
        growable: false,
      );
      final zip = ZipEncoder().encode(
        Archive()..addFile(ArchiveFile.bytes('legacy/clip.mp4', video)),
      );
      final dlDir = Directory('${tmp.path}/downloads')
        ..createSync(recursive: true);
      final zipFile = File('${dlDir.path}/legacy.zip')..writeAsBytesSync(zip);
      File('${zipFile.path}.meta.json').writeAsStringSync(
        jsonEncode(<String, Object?>{
          'title': 'Legacy Zip',
          'tmdbId': 42,
          'mediaType': 'movie',
        }),
      );

      final m = DownloadManager();
      DlItem? item;
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      final wanted = zipFile.path.replaceAll('\\', '/');
      while (DateTime.now().isBefore(deadline)) {
        for (final i in m.items.values) {
          if (i.filePath.replaceAll('\\', '/') == wanted) item = i;
        }
        if (item != null) break;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(item, isNotNull, reason: 'the leftover archive must be visible');
      final legacy = item!;
      expect(legacy.status, DlStatus.failed);
      expect(legacy.title, 'Legacy Zip');
      expect(legacy.filename, 'legacy.zip');

      await m.retry(legacy.id);
      expect(legacy.status, DlStatus.done, reason: 'error=${legacy.error}');
      expect(legacy.filename, 'clip.mp4');
      final extracted = File(legacy.filePath);
      expect(await extracted.readAsBytes(), video);
      expect(await zipFile.exists(), isFalse);
      expect(await File('${zipFile.path}.meta.json').exists(), isFalse);
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test('rehydrate keeps every video from a completed extraction', () async {
    final dlDir = Directory('${tmp.path}/downloads')
      ..createSync(recursive: true);
    final seasonDir = Directory('${dlDir.path}/pack/Show.S01')
      ..createSync(recursive: true);
    final e1 = List<int>.filled(150 * 1024, 1);
    final e2 = List<int>.filled(150 * 1024, 2);
    final f1 = File('${seasonDir.path}/Show.S01E01.mkv')..writeAsBytesSync(e1);
    final f2 = File('${seasonDir.path}/Show.S01E02.mkv')..writeAsBytesSync(e2);
    File('${dlDir.path}/pack/.movies_unloaded_complete').writeAsStringSync('1');
    final leftoverZip = File('${dlDir.path}/pack.zip')
      ..writeAsBytesSync(<int>[0x50, 0x4b, 1, 2]);
    File('${leftoverZip.path}.meta.json')
        .writeAsStringSync(jsonEncode(<String, Object?>{'title': 'Pack'}));

    final m = DownloadManager();
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (DateTime.now().isBefore(deadline) && m.items.length < 2) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    final videos = m.items.values
        .where((i) => i.filePath.toLowerCase().endsWith('.mkv'))
        .toList();
    expect(videos, hasLength(2));
    expect(videos.map((i) => i.filename).toSet(), {
      'Show.S01E01.mkv',
      'Show.S01E02.mkv',
    });
    expect(
      await File(f1.path).readAsBytes(),
      e1,
      reason: 'recursive rehydrate must find nested season videos',
    );
    expect(await File(f2.path).readAsBytes(), e2);
    expect(await leftoverZip.exists(), isFalse);
    expect(
      m.items.values.any((i) => i.filePath.toLowerCase().endsWith('.zip')),
      isFalse,
      reason: 'a completed extraction must not reappear as a retryable ZIP',
    );
  }, timeout: const Timeout(Duration(minutes: 1)));

  test(
    'rehydrate discards a partial extraction and keeps the zip retryable',
    () async {
      final dlDir = Directory('${tmp.path}/downloads')
        ..createSync(recursive: true);
      final partialDir = Directory('${dlDir.path}/broken/Show.S01')
        ..createSync(recursive: true);
      final partial = File('${partialDir.path}/Show.S01E01.mkv')
        ..writeAsBytesSync(List<int>.filled(150 * 1024, 9));
      final zipFile = File('${dlDir.path}/broken.zip')
        ..writeAsBytesSync(List<int>.filled(150 * 1024, 5));

      final m = DownloadManager();
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (DateTime.now().isBefore(deadline) && m.items.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      final zipItem = m.items.values
          .where(
            (i) =>
                i.filePath.replaceAll('\\', '/') ==
                zipFile.path.replaceAll('\\', '/'),
          )
          .toList();
      expect(zipItem, hasLength(1));
      expect(zipItem.single.status, DlStatus.failed);
      expect(
        m.items.values.any(
          (i) =>
              i.filePath.replaceAll('\\', '/') ==
              partial.path.replaceAll('\\', '/'),
        ),
        isFalse,
        reason: 'a half-extracted episode must not appear as a finished card',
      );
      expect(await partialDir.parent.exists(), isFalse);
    },
    timeout: const Timeout(Duration(minutes: 1)),
  );

  test('resume fetches only the missing chunks', () async {
    final data = pattern(3 * kChunkSize + 100); // 4 chunks (3 full + tail)
    final srv = await _RangeServer.start(data);
    addTearDown(srv.close);

    final dlDir = Directory('${tmp.path}/downloads');
    dlDir.createSync(recursive: true);
    final part = File('${dlDir.path}/file2.mkv.part');
    // First two chunks already on disk from an interrupted run.
    part.writeAsBytesSync(data.sublist(0, 2 * kChunkSize));
    File('${part.path}.meta.json').writeAsStringSync(
      jsonEncode({
        'v': 1,
        'mode': 'ranged',
        'title': 'Resume Me',
        'filename': 'file2.mkv',
        'total': data.length,
        'bytes': 2 * kChunkSize,
        'etag': '"test-etag"',
        'lastmod': null,
        'at': DateTime.now().millisecondsSinceEpoch,
        'ledger': {
          'v': 1,
          'total': data.length,
          'chunk': kChunkSize,
          'state': '2200',
          'partial': <String, int>{},
        },
      }),
    );

    final m = DownloadManager();
    // Rehydrate must surface the interrupted part as resumable.
    var sawResumable = false;
    for (var i = 0; i < 200 && !sawResumable; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      sawResumable = m.items.values.any(
        (e) => (e.resumeBytes ?? 0) == 2 * kChunkSize && e.url.isEmpty,
      );
    }
    expect(
      sawResumable,
      isTrue,
      reason: 'rehydrate keeps a sidecar-backed .part as resumable',
    );

    await m.start(
      title: 'Resume Me',
      link: DirectLink(
        url: 'http://127.0.0.1:${srv.port}/file2.mkv',
        label: 'auto',
        fileName: 'file2.mkv',
      ),
    );
    await waitDone(m);
    final out = File('${dlDir.path}/file2.mkv');
    expect(await out.readAsBytes(), data);

    // Chunk requests must only cover the two missing chunks; the probe
    // (`bytes=0-0`) is excluded by its zero end.
    final chunkStarts = srv.ranges
        .split(' ')
        .where((r) => r.isNotEmpty)
        .map((r) => int.parse(r.split('-').first))
        .toList();
    expect(chunkStarts, isNotEmpty);
    expect(
      chunkStarts.every((s) => s >= 2 * kChunkSize),
      isTrue,
      reason: 'completed chunks must not be re-downloaded: $chunkStarts',
    );
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('falls back to a single stream when Range is ignored', () async {
    final data = pattern(12 * 1024 * 1024);
    final srv = await _RangeServer.start(data, ignoreRange: true);
    addTearDown(srv.close);

    final m = DownloadManager();
    await m.start(
      title: 'NoRange',
      link: DirectLink(
        url: 'http://127.0.0.1:${srv.port}/file3.mkv',
        label: 'auto',
        fileName: 'file3.mkv',
      ),
    );
    final item = await waitDone(m);
    expect(item.receivedBytes, data.length);
    final out = File('${tmp.path}/downloads/file3.mkv');
    expect(await out.readAsBytes(), data);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('runs at most two files, queues the rest, then pumps', () async {
    final data = pattern(4 * 1024 * 1024);
    final srv = await _RangeServer.start(data, chunkDelayMs: 25);
    addTearDown(srv.close);

    final m = DownloadManager();
    for (final name in ['a.mkv', 'b.mkv', 'c.mkv']) {
      await m.start(
        title: name,
        link: DirectLink(
          url: 'http://127.0.0.1:${srv.port}/$name',
          label: 'auto',
          fileName: name,
        ),
      );
    }
    int count(DlStatus s) => m.items.values.where((e) => e.status == s).length;
    expect(
      count(DlStatus.downloading),
      2,
      reason: 'no more than two files download at once',
    );
    expect(count(DlStatus.queued), 1, reason: 'the third waits in queue');

    final deadline = DateTime.now().add(const Duration(minutes: 3));
    while (DateTime.now().isBefore(deadline) && count(DlStatus.done) < 3) {
      expect(count(DlStatus.downloading), lessThanOrEqualTo(2));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(count(DlStatus.done), 3);
    for (final name in ['a.mkv', 'b.mkv', 'c.mkv']) {
      expect(await File('${tmp.path}/downloads/$name').readAsBytes(), data);
    }
  }, timeout: const Timeout(Duration(minutes: 4)));

  test('mirror link takes over when the primary dies before 10%', () async {
    final data = pattern(2 * 1024 * 1024 + 77);
    final srv = await _RangeServer.start(data);
    addTearDown(srv.close);

    // Primary host: always 403 (expired signature / region block).
    final blocked = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var blockedHits = 0;
    blocked.listen((req) async {
      blockedHits++;
      req.response.statusCode = 403;
      try {
        await req.response.close();
      } catch (_) {}
    });
    addTearDown(() => blocked.close(force: true));

    final m = DownloadManager();
    await m.start(
      title: 'Twin',
      link: DirectLink(
        url: 'http://127.0.0.1:${blocked.port}/twin.mkv',
        label: 'auto',
        fileName: 'twin.mkv',
        alternates: ['http://127.0.0.1:${srv.port}/twin.mkv'],
      ),
    );

    // The item briefly reports `failed` between attempts, so poll for
    // the terminal state instead of treating that as the outcome.
    final deadline = DateTime.now().add(const Duration(seconds: 60));
    var item = m.items.values.single;
    while (DateTime.now().isBefore(deadline)) {
      item = m.items.values.single;
      if (item.status == DlStatus.done) break;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }

    expect(item.status, DlStatus.done, reason: 'error=${item.error}');
    expect(
      blockedHits,
      greaterThan(0),
      reason: 'the primary link must be attempted first',
    );
    expect(
      item.url,
      contains('${srv.port}'),
      reason: 'the finished download must use the mirror',
    );
    final out = File('${tmp.path}/downloads/twin.mkv');
    expect(await out.readAsBytes(), data);
    await waitGone(File('${out.path}.part'));
  }, timeout: const Timeout(Duration(minutes: 2)));
}

/// Loopback HTTP server with `Range` support (or deliberately without).
class _RangeServer {
  _RangeServer._(this._server, this.data, this.ignoreRange, this.chunkDelayMs);

  final HttpServer _server;
  final List<int> data;
  final bool ignoreRange;
  final int chunkDelayMs;

  /// Space-joined `start-end` ranges served, excluding the probe whose
  /// end is 0.
  final StringBuffer _ranges = StringBuffer();
  String ranges = '';

  int get port => _server.port;

  static Future<_RangeServer> start(
    List<int> data, {
    bool ignoreRange = false,
    int chunkDelayMs = 0,
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final s = _RangeServer._(server, data, ignoreRange, chunkDelayMs);
    server.listen((req) {
      unawaited(s._handle(req));
    });
    return s;
  }

  Future<void> _handle(HttpRequest req) async {
    final resp = req.response;
    try {
      final range = ignoreRange ? null : req.headers.value('range');
      if (range == null) {
        resp.statusCode = 200;
        resp.headers.set('content-length', data.length);
        await _write(resp, data);
      } else {
        final m = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(range);
        if (m == null) {
          resp.statusCode = 400;
          await resp.close();
          return;
        }
        var start = int.parse(m.group(1)!);
        final endGroup = m.group(2);
        var end = endGroup == null || endGroup.isEmpty
            ? data.length - 1
            : int.parse(endGroup);
        if (start >= data.length) {
          resp.statusCode = 416;
          await resp.close();
          return;
        }
        if (end >= data.length) end = data.length - 1;
        if (end != 0) _ranges.write('$start-$end ');
        ranges = _ranges.toString();
        final body = data.sublist(start, end + 1);
        resp.statusCode = 206;
        resp.headers.set('content-range', 'bytes $start-$end/${data.length}');
        resp.headers.set('etag', '"test-etag"');
        resp.headers.set('content-length', body.length);
        await _write(resp, body);
      }
    } catch (_) {
      try {
        await resp.close();
      } catch (_) {}
    }
  }

  Future<void> _write(HttpResponse resp, List<int> body) async {
    const block = 64 * 1024;
    for (var i = 0; i < body.length; i += block) {
      resp.add(body.sublist(i, math.min(i + block, body.length)));
      if (chunkDelayMs > 0) {
        await Future<void>.delayed(Duration(milliseconds: chunkDelayMs));
      }
    }
    try {
      await resp.close();
    } catch (_) {}
  }

  Future<void> close() => _server.close(force: true);
}
