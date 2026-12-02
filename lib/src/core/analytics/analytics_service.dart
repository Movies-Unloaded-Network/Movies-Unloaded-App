import 'package:firebase_analytics/firebase_analytics.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

/// Google Analytics, anonymous and fail-soft.
///
/// No login, no watch-history upload by us — only standard
/// screen_view / app_open + explicit content events (movie id,
/// search term count, never personal data). Dormant until
/// `google-services.json` carries a measurement config; all
/// calls are try/catch so the app never breaks when Analytics
/// is unlinked in the Firebase console.
class AnalyticsService {
  AnalyticsService._();

  static FirebaseAnalytics? _analytics;
  static FirebaseAnalyticsObserver? _observer;

  static FirebaseAnalytics? get instance => _analytics;
  static FirebaseAnalyticsObserver? get observer => _observer;
  static bool get isReady => _analytics != null;

  /// Call at startup (fire-and-forget). Ensures Firebase itself is up
  /// rather than depending on FCM init, so Analytics works even when
  /// push is dormant. Never throws. No-op without a measurement
  /// config in google-services.json (GA not yet linked in console).
  static Future<void> init({bool enabled = !kDebugMode}) async {
    try {
      try {
        await Firebase.initializeApp();
      } catch (_) {
        // Already initialized — carry on.
      }
      final analytics = FirebaseAnalytics.instance;
      // Respect local-first promise: debug builds off by default
      // so dev sessions never pollute production funnels.
      await analytics.setAnalyticsCollectionEnabled(enabled);
      _analytics = analytics;
      _observer = FirebaseAnalyticsObserver(analytics: analytics);
      await analytics.logAppOpen();
    } catch (_) {
      _analytics = null;
      _observer = null;
    }
  }

  static Future<void> setEnabled(bool enabled) async {
    try {
      await _analytics?.setAnalyticsCollectionEnabled(enabled);
    } catch (_) {}
  }

  static Future<void> logScreen(String name) async {
    try {
      await _analytics?.logScreenView(screenName: name);
    } catch (_) {}
  }

  static Future<void> logMovieView(int tmdbId, String title) async {
    try {
      await _analytics?.logSelectContent(
        contentType: 'movie',
        itemId: '$tmdbId',
      );
      await _analytics?.logEvent(
        name: 'movie_view',
        parameters: {'tmdb_id': '$tmdbId', 'title': title},
      );
    } catch (_) {}
  }

  static Future<void> logTvView(int tmdbId, String title) async {
    try {
      await _analytics?.logSelectContent(contentType: 'tv', itemId: '$tmdbId');
      await _analytics?.logEvent(
        name: 'tv_view',
        parameters: {'tmdb_id': '$tmdbId', 'title': title},
      );
    } catch (_) {}
  }

  static Future<void> logSearch(String term) async {
    try {
      await _analytics?.logSearch(searchTerm: term);
    } catch (_) {}
  }
}
