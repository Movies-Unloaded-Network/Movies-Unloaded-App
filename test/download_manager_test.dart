import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movies_unloaded/src/data/download/download_manager.dart';
import 'package:movies_unloaded/src/data/download/viduki_links.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  const channel = MethodChannel('plugins.flutter.io/path_provider');

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('dl_meta_test_');
    SharedPreferences.setMockInitialValues(const {});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getApplicationDocumentsDirectory') return tmp.path;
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

  Future<DownloadManager> hydrate({int? until}) async {
    final m = DownloadManager();
    for (var i = 0; i < 150; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      if (m.items.isNotEmpty &&
          (until == null || m.items.length >= until)) {
        return m;
      }
    }
    return m;
  }

  void video(String name, {int bytes = 200 * 1024}) {
    final f = File('${tmp.path}/downloads/$name');
    f.createSync(recursive: true);
    f.writeAsBytesSync(List<int>.filled(bytes, 7));
  }

  test('rehydrates poster and metadata from the sidecar meta file', () async {
    video('Avengers Endgame.mkv');
    File('${tmp.path}/downloads/Avengers Endgame.mkv.meta.json')
        .writeAsStringSync(jsonEncode({
      'title': 'Avengers: Endgame',
      'posterPath': '/or06FN3Dka5tukK1e9sl16pB3iy.jpg',
      'tmdbId': 299534,
      'mediaType': 'movie',
      'season': null,
      'episode': null,
    }));

    final m = await hydrate();
    expect(m.items, hasLength(1));
    final item = m.items.values.single;
    expect(item.title, 'Avengers: Endgame');
    expect(item.posterPath, '/or06FN3Dka5tukK1e9sl16pB3iy.jpg');
    expect(item.tmdbId, 299534);
    expect(item.mediaType, 'movie');
    expect(item.filename, 'Avengers Endgame.mkv');
    expect(item.status, DlStatus.done);
  });

  test('falls back to filename title when no meta file exists', () async {
    video('Some_Movie.mkv');

    final m = await hydrate();
    expect(m.items, hasLength(1));
    final item = m.items.values.single;
    expect(item.title, 'Some Movie');
    expect(item.posterPath, isNull);
    expect(item.status, DlStatus.done);
  });

  test('start() persists the sidecar with the resolve ids', () async {
    final m = DownloadManager();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await m.start(
      title: 'Hope',
      link: DirectLink(
        url: 'http://127.0.0.1:1/Hope.2026.720p.mkv',
        label: '720p',
        fileName: 'Hope.2026.720p.mkv',
      ),
      posterPath: '/hope.jpg',
      tmdbId: 42,
      mediaType: 'tv',
      season: 1,
      episode: 3,
    );

    final meta = File('${tmp.path}/downloads/Hope.2026.720p.mkv.meta.json');
    String? raw;
    for (var i = 0; i < 100; i++) {
      if (meta.existsSync()) {
        final s = meta.readAsStringSync();
        if (s.trim().isNotEmpty) {
          raw = s;
          break;
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(raw, isNotNull);
    final decoded = jsonDecode(raw!) as Map<String, dynamic>;
    expect(decoded['title'], 'Hope');
    expect(decoded['posterPath'], '/hope.jpg');
    expect(decoded['tmdbId'], 42);
    expect(decoded['mediaType'], 'tv');
    expect(decoded['season'], 1);
    expect(decoded['episode'], 3);

    // Let the doomed background attempt settle before teardown.
    await Future<void>.delayed(const Duration(milliseconds: 500));
  });

  test('autoDeleteExpired removes only completed items past the limit',
      () async {
    video('Old Movie.mkv');
    video('New Movie.mkv');
    final old = File('${tmp.path}/downloads/Old Movie.mkv')
      ..setLastModifiedSync(
          DateTime.now().subtract(const Duration(days: 10)));
    final oldMeta =
        File('${tmp.path}/downloads/Old Movie.mkv.meta.json')
          ..writeAsStringSync(jsonEncode({'title': 'Old Movie'}));
    final fresh = File('${tmp.path}/downloads/New Movie.mkv');

    final m = await hydrate(until: 2);
    expect(m.items, hasLength(2));

    await m.autoDeleteExpired(0); // off = no-op
    expect(m.items, hasLength(2));

    await m.autoDeleteExpired(7);
    expect(m.items, hasLength(1));
    expect(m.items.values.single.filename, 'New Movie.mkv');
    expect(old.existsSync(), isFalse);
    expect(oldMeta.existsSync(), isFalse);
    expect(fresh.existsSync(), isTrue);
  });

  test('rehydrate auto-deletes aged downloads when the pref is set',
      () async {
    SharedPreferences.setMockInitialValues({'dl_auto_delete_days': 7});
    video('Aged.mkv');
    final aged = File('${tmp.path}/downloads/Aged.mkv')
      ..setLastModifiedSync(
          DateTime.now().subtract(const Duration(days: 10)));

    final m = await hydrate(until: 1);
    for (var i = 0; i < 150 && m.items.isNotEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(m.items, isEmpty);
    expect(aged.existsSync(), isFalse);
  });

  test('low-space cleanup deletes oldest first and stops when recovered',
      () async {
    video('Older.mkv');
    video('Newer.mkv');
    File('${tmp.path}/downloads/Older.mkv').setLastModifiedSync(
        DateTime.now().subtract(const Duration(days: 10)));
    File('${tmp.path}/downloads/Newer.mkv')
        .setLastModifiedSync(DateTime.now().subtract(const Duration(days: 1)));

    final m = await hydrate(until: 2);
    var calls = 0;
    m.freeSpaceProbe = () async {
      calls++;
      // Report low space for the pre-check and the first loop pass,
      // then recovered — the loop must stop after deleting the oldest.
      return calls >= 3 ? DownloadManager.lowSpaceFreeBytes + 1 : 0;
    };

    final removed = await m.autoDeleteForLowSpace();
    expect(removed, 1);
    expect(m.items, hasLength(1));
    expect(m.items.values.single.filename, 'Newer.mkv');
    expect(File('${tmp.path}/downloads/Older.mkv').existsSync(), isFalse);
    expect(File('${tmp.path}/downloads/Newer.mkv').existsSync(), isTrue);
  });

  test('low-space cleanup no-ops when the free-space probe is unavailable',
      () async {
    video('Keep.mkv');
    final m = await hydrate(until: 1);
    // No probe injected: on the test host the storage platform channel
    // is missing, so free space counts as unknown and nothing is cut.
    final removed = await m.autoDeleteForLowSpace();
    expect(removed, 0);
    expect(m.items, hasLength(1));
    expect(File('${tmp.path}/downloads/Keep.mkv').existsSync(), isTrue);
  });
}
