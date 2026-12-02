import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movies_unloaded/src/data/download/download_manager.dart';
import 'package:movies_unloaded/src/features/downloads/presentation/download_detail_screen.dart';

void main() {
  testWidgets('download page shows the file and a downloads-only shelf',
      (tester) async {
    final dir = Directory.systemTemp.createTempSync('dl_detail_test');
    addTearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });
    final playing = File('${dir.path}/Kick.2014.1080p.mp4')
      ..writeAsBytesSync(List.filled(4096, 0));
    final other = File('${dir.path}/Deva.2025.720p.mp4')
      ..writeAsBytesSync(List.filled(2048, 0));

    final manager = DownloadManager();
    manager.items['a'] = DlItem(
      id: 'a',
      title: 'Kick',
      filename: 'Kick.2014.1080p.mp4',
      url: 'https://example.test/a',
      filePath: playing.path,
      status: DlStatus.done,
      mediaType: 'movie',
      completedAt: DateTime(2025, 2, 1),
    )..totalBytes = 4096;
    manager.items['b'] = DlItem(
      id: 'b',
      title: 'Deva',
      filename: 'Deva.2025.720p.mp4',
      url: 'https://example.test/b',
      filePath: other.path,
      status: DlStatus.done,
      mediaType: 'movie',
      completedAt: DateTime(2025, 1, 1),
    )..totalBytes = 2048;
    // Still downloading: must never appear in the rail.
    manager.items['c'] = DlItem(
      id: 'c',
      title: 'Mad Money',
      filename: 'Mad.Money.2008.mp4',
      url: 'https://example.test/c',
      filePath: '${dir.path}/Mad.Money.2008.mp4',
      status: DlStatus.downloading,
      progress: 0.4,
      mediaType: 'movie',
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          downloadManagerProvider.overrideWith((ref) => manager),
        ],
        child: MaterialApp(home: DownloadDetailScreen(filePath: playing.path)),
      ),
    );
    await tester.pumpAndSettle();

    // Header + hero + actions for the opened file. The release filename
    // is not used for technical metadata; FFprobe reads the real file.
    expect(find.text('Kick'), findsWidgets);
    expect(find.textContaining('1080p'), findsNothing);
    expect(find.text('DOWNLOADED'), findsOneWidget);
    expect(find.text('Watchlist'), findsOneWidget);
    expect(find.text('Delete'), findsOneWidget);

    // Shelf: finished downloads only, never the in-flight one.
    expect(find.text('More Like This'), findsOneWidget);
    expect(find.text('Deva'), findsOneWidget);
    expect(find.text('Mad Money'), findsNothing);
  });
}
