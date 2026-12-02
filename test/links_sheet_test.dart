import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movies_unloaded/src/core/haptics/app_haptics.dart';
import 'package:movies_unloaded/src/data/download/viduki_links.dart';
import 'package:movies_unloaded/src/features/detail/presentation/widgets/links_sheet.dart';

void main() {
  testWidgets('links sheet hides failed links and opens the details view', (
    tester,
  ) async {
    AppHaptics.enabled = false;
    final events = StreamController<LinkEvent>();
    addTearDown(() async {
      AppHaptics.enabled = true;
      await events.close();
    });
    var downloadsStarted = 0;

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!,
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => showLinksSheet(
                  context: context,
                  stream: events.stream,
                  onDownload: (_, _) async {
                    downloadsStarted++;
                  },
                ),
                child: const Text('Open links'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open links'));
    await tester.pump();
    // The resolving status strip has an indeterminate spinner, so
    // pumpAndSettle would never finish until links stream in.
    await tester.pump(const Duration(milliseconds: 350));

    events.add(
      LinkFound(
        DirectLink(
          url:
              'https://example.com/Movie.2024.1080p.BluRay.x264.'
              'DD+ 5.1.Hindi.English.mkv',
          label: 'Movie release',
          oneClick: true,
          fileName:
              'Movie.2024.1080p.BluRay.x264.'
              'DD+ 5.1.Hindi.English.mkv',
        ),
        'test',
      ),
    );
    await tester.pump();
    events.add(
      LinkFound(
        DirectLink(
          url: 'https://failed.example/watch/123',
          label: 'Katmovies Watch Online',
          oneClick: false,
        ),
        'test',
      ),
    );
    await tester.pump();
    events.add(LinkStatus('Done'));
    await tester.pumpAndSettle();

    expect(find.text('External providers'), findsNothing);
    expect(find.text('1-CLICK'), findsNothing);
    expect(find.text('Katmovies Watch Online'), findsNothing);
    expect(find.text('Details'), findsOneWidget);

    final details = find.text('Details');
    await tester.ensureVisible(details);
    await tester.pumpAndSettle();
    await tester.tap(details);
    await tester.pumpAndSettle();

    expect(downloadsStarted, 0);
    expect(find.text('Technical details'), findsOneWidget);
    expect(find.text('Audio codec'), findsOneWidget);
    expect(find.text('DD+'), findsOneWidget);
    expect(find.text('Frame rate'), findsOneWidget);
  });
}
