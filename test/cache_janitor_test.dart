import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:movies_unloaded/src/core/cache/cache_janitor.dart';

void main() {
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('cache_janitor_test');
  });

  tearDown(() {
    try {
      root.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('purge keeps fresh files and removes stale ones', () async {
    final stale = File('${root.path}/poster_old.jpg')..writeAsStringSync('old');
    stale.setLastModifiedSync(
      DateTime.now().subtract(const Duration(hours: 30)),
    );
    final fresh = File('${root.path}/poster_new.jpg')..writeAsStringSync('new');

    final nested = Directory('${root.path}/libCachedImageData')..createSync();
    final nestedStale = File('${nested.path}/a.bin')..writeAsStringSync('old');
    nestedStale.setLastModifiedSync(
      DateTime.now().subtract(const Duration(hours: 26)),
    );
    final nestedFresh = File('${nested.path}/b.bin')..writeAsStringSync('new');

    final removed = await CacheJanitor.purge(root, const Duration(hours: 24));

    expect(removed, 2);
    expect(stale.existsSync(), isFalse);
    expect(fresh.existsSync(), isTrue);
    expect(nestedStale.existsSync(), isFalse);
    expect(nestedFresh.existsSync(), isTrue);
    // Root survives even if it had stale children.
    expect(root.existsSync(), isTrue);
  });

  test('purge removes cache folders that became completely empty', () async {
    final share = Directory('${root.path}/share_plus')..createSync();
    final copy = File('${share.path}/movie.mp4')..writeAsStringSync('x');
    copy.setLastModifiedSync(DateTime.now().subtract(const Duration(days: 2)));

    final removed = await CacheJanitor.purge(root, const Duration(hours: 24));

    expect(removed, 1);
    expect(copy.existsSync(), isFalse);
    expect(share.existsSync(), isFalse);
    expect(root.existsSync(), isTrue);
  });

  test('purge on a missing directory is a no-op', () async {
    final gone = Directory('${root.path}/nope');
    expect(await CacheJanitor.purge(gone, const Duration(hours: 24)), 0);
  });
}
