import 'package:flutter_test/flutter_test.dart';
import 'package:movies_unloaded/src/core/deep_links/share_links.dart';

void main() {
  test('ShareLinks builds myapp:// links', () {
    expect(ShareLinks.movie(1), 'myapp://movie/1');
    expect(ShareLinks.tv(2), 'myapp://tv/2');
    expect(ShareLinks.episode(2, 1, 3), 'myapp://tv/2/season/1/episode/3');
  });

  test('ShareLinks.toRoute parses known links', () {
    expect(ShareLinks.toRoute(Uri.parse('myapp://movie/42')), '/movie/42');
    expect(ShareLinks.toRoute(Uri.parse('myapp://tv/7')), '/tv/7');
    expect(
      ShareLinks.toRoute(Uri.parse('myapp://tv/7/season/2/episode/4')),
      '/player?tmdbId=7&type=tv&season=2&episode=4',
    );
    expect(ShareLinks.toRoute(Uri.parse('https://example.com')), isNull);
  });
}
