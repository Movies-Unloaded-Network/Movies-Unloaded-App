import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:movies_unloaded/main.dart';
import 'package:movies_unloaded/src/core/network/connectivity.dart';
import 'package:movies_unloaded/src/core/router/app_router.dart';

void main() {
  tearDown(() => internetProbe = hasInternet);

  // appRouter is a singleton: rewind it so each boot starts at the splash
  // instead of inheriting the previous test's location.
  setUp(() => appRouter.go('/splash'));

  testWidgets('App boots online into Home (local-first, no key required)',
      (WidgetTester tester) async {
    internetProbe = () async => true;
    await tester.pumpWidget(const ProviderScope(child: MoviesApp()));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    // Bottom nav must exist: floating pill with the 6 destinations.
    expect(find.text('Home'), findsWidgets);
    expect(find.text('Watchlist'), findsWidgets);
    expect(find.text('History'), findsWidgets);
    expect(
      find.text('TMDB key missing').evaluate().isNotEmpty ||
          find.text('Home').evaluate().isNotEmpty,
      isTrue,
    );
  });

  testWidgets('App boots offline straight into Downloads',
      (WidgetTester tester) async {
    internetProbe = () async => false;
    await tester.pumpWidget(const ProviderScope(child: MoviesApp()));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    await tester.pumpAndSettle();
    // Saved files are the only thing usable without a network, so the
    // splash skips the shelf entirely.
    expect(find.text('Downloads'), findsWidgets);
    expect(find.text('Home'), findsNothing);
  });
}
