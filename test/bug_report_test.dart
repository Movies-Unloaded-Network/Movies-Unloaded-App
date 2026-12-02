import 'package:flutter_test/flutter_test.dart';
import 'package:movies_unloaded/src/core/bug_report/bug_reporter.dart';
import 'package:movies_unloaded/src/core/bug_report/shake_detector.dart';

void main() {
  group('BugReporter.buildMessage', () {
    const env = BugReportEnv(
      appVersion: '1.1.0 (2)',
      deviceLabel: 'Redmi 22101320I',
      androidLabel: 'Android 13 (SDK 33)',
    );

    test('includes app, device, android and the description', () {
      final msg = BugReporter.buildMessage(env, 'Player crashes on open');
      expect(msg, contains('App version: 1.1.0 (2)'));
      expect(msg, contains('Device: Redmi 22101320I'));
      expect(msg, contains('Android: Android 13 (SDK 33)'));
      expect(msg, contains('Player crashes on open'));
    });

    test('falls back to a placeholder for an empty description', () {
      final msg = BugReporter.buildMessage(env, '   ');
      expect(msg, contains('(no description)'));
    });
  });

  group('ShakeRules', () {
    var now = DateTime(2026, 1, 1);
    ShakeRules rules() => ShakeRules(clock: () => now);

    setUp(() => now = DateTime(2026, 1, 1));

    test('two spikes inside the window fire once', () {
      final r = rules();
      now = now.add(const Duration(milliseconds: 100));
      expect(r.onSample(20.0), isFalse);
      now = now.add(const Duration(milliseconds: 200));
      expect(r.onSample(18.0), isTrue);
    });

    test('a single spike does not fire', () {
      final r = rules();
      expect(r.onSample(30.0), isFalse);
    });

    test('spikes too far apart do not fire', () {
      final r = rules();
      expect(r.onSample(20.0), isFalse);
      now = now.add(const Duration(milliseconds: 700));
      expect(r.onSample(20.0), isFalse);
      now = now.add(const Duration(milliseconds: 200));
      expect(r.onSample(20.0), isTrue);
    });

    test('samples below the spike threshold are ignored', () {
      final r = rules();
      expect(r.onSample(13.9), isFalse);
      expect(r.onSample(9.8), isFalse);
      now = now.add(const Duration(milliseconds: 100));
      expect(r.onSample(14.1), isFalse);
      now = now.add(const Duration(milliseconds: 100));
      expect(r.onSample(15.0), isTrue);
    });

    test('cooldown blocks re-fire, then allows after it passes', () {
      final r = rules();
      now = now.add(const Duration(milliseconds: 100));
      r.onSample(20.0);
      now = now.add(const Duration(milliseconds: 100));
      expect(r.onSample(20.0), isTrue);
      now = now.add(const Duration(milliseconds: 100));
      r.onSample(20.0);
      now = now.add(const Duration(milliseconds: 100));
      expect(r.onSample(20.0), isFalse, reason: 'inside cooldown');
      now = now.add(const Duration(seconds: 5));
      r.onSample(20.0);
      now = now.add(const Duration(milliseconds: 100));
      expect(r.onSample(20.0), isTrue, reason: 'after cooldown');
    });
  });
}
