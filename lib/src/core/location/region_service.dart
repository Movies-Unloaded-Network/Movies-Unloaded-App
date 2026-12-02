import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';

/// Device region for location-based recommendations.
/// Priority: GPS-derived country → device locale → fallback US.
/// TMDB `region` param localizes now-playing / trending results.
class RegionService {
  RegionService._();

  /// Best-effort ISO 3166-1 country code, uppercase. Never throws.
  static Future<String> detectRegion() async {
    // 1. GPS — coarse only, country-level.
    try {
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.whileInUse ||
          perm == LocationPermission.always) {
        final pos = await Geolocator.getCurrentPosition(
          locationSettings:
              const LocationSettings(accuracy: LocationAccuracy.low),
        ).timeout(const Duration(seconds: 8));
        final code = _countryFromCoords(pos.latitude, pos.longitude);
        if (code != null) return code;
      }
    } catch (_) {}
    // 2. Device locale.
    try {
      final locale = WidgetsBinding.instance.platformDispatcher.locale;
      final cc = locale.countryCode;
      if (cc != null && cc.length == 2) return cc.toUpperCase();
    } catch (_) {}
    return 'US';
  }

  /// Coarse lat/lon → country bucket. City-level precision is never
  /// needed — TMDB regions are country-wide.
  static String? _countryFromCoords(double lat, double lon) {
    // South Asia
    if (lat >= 5 && lat <= 38 && lon >= 60 && lon <= 100) {
      if (lat >= 8 && lat <= 37 && lon >= 68 && lon <= 97) return 'IN';
      if (lat >= 23 && lat <= 27 && lon >= 88 && lon <= 93) return 'BD';
      if (lat >= 26 && lat <= 31 && lon >= 80 && lon <= 89) return 'NP';
      if (lat >= 5 && lat <= 10 && lon >= 79 && lon <= 82) return 'LK';
      return 'IN';
    }
    // Middle East / Gulf
    if (lat >= 12 && lat <= 32 && lon >= 35 && lon <= 60) {
      if (lat >= 24 && lat <= 27 && lon >= 50 && lon <= 52) return 'QA';
      if (lat >= 22 && lat <= 27 && lon >= 55 && lon <= 60) return 'AE';
      if (lat >= 20 && lat <= 33 && lon >= 34 && lon <= 40) return 'SA';
      return 'AE';
    }
    // North America
    if (lat >= 24 && lat <= 72 && lon >= -170 && lon <= -50) {
      if (lat >= 41 && lon >= -95 && lon <= -74) return 'US';
      if (lat >= 49) return 'CA';
      return 'US';
    }
    // Europe
    if (lat >= 36 && lat <= 71 && lon >= -10 && lon <= 40) {
      if (lat >= 50 && lat <= 59 && lon >= -6 && lon <= 2) return 'GB';
      if (lat >= 47 && lat <= 55 && lon >= 5 && lon <= 15) return 'DE';
      if (lat >= 41 && lat <= 51 && lon >= -2 && lon <= 9) return 'FR';
      return 'GB';
    }
    // East / SE Asia
    if (lat >= -10 && lat <= 50 && lon >= 95 && lon <= 145) {
      if (lat >= 30 && lat <= 46 && lon >= 129 && lon <= 146) return 'JP';
      if (lat >= 18 && lat <= 54 && lon >= 73 && lon <= 135) return 'CN';
      return 'IN';
    }
    // Oceania
    if (lat >= -45 && lat <= -10 && lon >= 110 && lon <= 180) return 'AU';
    // South America
    if (lat >= -56 && lat <= 12 && lon >= -82 && lon <= -34) return 'BR';
    // Africa
    if (lat >= -35 && lat <= 35 && lon >= -18 && lon <= 52) return 'ZA';
    return null;
  }
}

/// Session memo for the GPS lookup — one coarse fix per session,
// shared by Home and the recommendation engine.
Future<String>? _gpsMemo;
Future<String> memoGpsRegion() =>
    _gpsMemo ??= RegionService.detectRegion();

/// Current region code provider — resolved once per session.
final regionProvider = FutureProvider<String>((ref) async {
  // No context at provider scope — use locale only; GPS upgrade
  // happens in the home screen via [RegionService.detectRegion].
  try {
    final locale = WidgetsBinding.instance.platformDispatcher.locale;
    final cc = locale.countryCode;
    if (cc != null && cc.length == 2) return cc.toUpperCase();
  } catch (_) {}
  return 'US';
});
