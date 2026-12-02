import 'package:flutter_test/flutter_test.dart';
import 'package:movies_unloaded/src/core/update/update_service.dart';

void main() {
  final service = UpdateService.instance;

  test('version compare offers only newer releases', () {
    expect(service.isNewerVersion('2.1.0', '2.0.3'), isTrue);
    expect(service.isNewerVersion('2.0.10', '2.0.3'), isTrue);
    expect(service.isNewerVersion('3', '2.9.9'), isTrue);
    expect(service.isNewerVersion('2.0.3', '2.0.3'), isFalse);
    expect(service.isNewerVersion('2.0.3', '2.1.0'), isFalse);
    expect(service.isNewerVersion('2.1.0-beta', '2.1.0'), isFalse);
  });

  test('downloaded APK names resolve to their release version', () {
    expect(service.versionOf('movies-unloaded-v2.1.0-arm64-v8a.apk'), '2.1.0');
    expect(service.versionOf('movies-unloaded-v2.0.3-universal.apk'), '2.0.3');
    expect(service.versionOf('partial.apk.download'), isNull);
  });
}
