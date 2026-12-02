import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

/// A GitHub release newer than the installed build.
class AppUpdate {
  const AppUpdate({
    required this.version,
    required this.notes,
    required this.url,
    required this.size,
  });

  final String version;
  final String notes;
  final Uri url;
  final int size;
}

/// Self-update from the public GitHub releases: check the latest tag,
/// download the APK matching the device ABI, hand it to the installer.
class UpdateService {
  UpdateService._();

  static final UpdateService instance = UpdateService._();

  static const String _repo = 'Movies-Unloaded-Network/Movies-Unloaded-App';
  static const MethodChannel _channel = MethodChannel(
    'stream.movies.unloaded/update',
  );

  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 20),
      receiveTimeout: const Duration(minutes: 5),
      headers: {
        'Accept': 'application/vnd.github+json',
        'User-Agent': 'Movies-Unloaded-App',
      },
    ),
  );

  /// Null when this build is current or the release has no APK.
  Future<AppUpdate?> check() async {
    final release = await _latestRelease();
    final tag = (release['tag_name'] as String? ?? '').replaceFirst(
      RegExp('^[vV]'),
      '',
    );
    if (tag.isEmpty) return null;
    final installed = (await PackageInfo.fromPlatform()).version;
    if (!isNewerVersion(tag, installed)) return null;

    final assets = (release['assets'] as List? ?? const [])
        .cast<Map<String, dynamic>>();
    final apk = await _pickApk(assets);
    if (apk == null) return null;
    return AppUpdate(
      version: tag,
      notes: (release['body'] as String? ?? '').trim(),
      url: Uri.parse(apk['browser_download_url'] as String),
      size: (apk['size'] as num?)?.toInt() ?? 0,
    );
  }

  /// The APK for [update] if it is already on disk and complete.
  Future<File?> downloaded(AppUpdate update) async {
    try {
      final file = File(
        '${(await getTemporaryDirectory()).path}/updates/'
        '${update.url.pathSegments.last}',
      );
      if (!await file.exists()) return null;
      if (update.size > 0 && await file.length() != update.size) return null;
      return file;
    } catch (_) {
      return null;
    }
  }

  /// Downloads into the app cache (`updates/`), which is what the
  /// FileProvider exposes to the installer. An APK that is already
  /// downloaded is reused instead of being fetched again.
  Future<File> download(
    AppUpdate update,
    void Function(double progress) onProgress,
  ) async {
    final dir = Directory('${(await getTemporaryDirectory()).path}/updates');
    await dir.create(recursive: true);
    final file = File('${dir.path}/${update.url.pathSegments.last}');
    final existing = await downloaded(update);
    if (existing != null) {
      onProgress(1);
      return existing;
    }
    if (await file.exists()) await file.delete();
    await _dio.download(
      update.url.toString(),
      file.path,
      onReceiveProgress: (got, total) {
        if (total > 0) onProgress(got / total);
      },
    );
    return file;
  }

  /// Launches the system package installer. Throws when the user still
  /// has to allow installs from this app (the settings screen is opened).
  Future<void> install(File apk) async {
    final allowed = await _channel.invokeMethod<bool>('canInstall') ?? false;
    if (!allowed) {
      await _channel.invokeMethod<void>('settings');
      throw StateError(
        'Allow "Install unknown apps" for Movies Unloaded, then try again.',
      );
    }
    await _channel.invokeMethod<void>('install', {'path': apk.path});
  }

  /// One retry: a phone that just woke often drops the first request, and
  /// the launch check has no UI to show a failure.
  Future<Map<String, dynamic>> _latestRelease() async {
    final url = 'https://api.github.com/repos/$_repo/releases/latest';
    for (var attempt = 1; ; attempt++) {
      try {
        final res = await _dio.get<Map<String, dynamic>>(url);
        return res.data ?? const <String, dynamic>{};
      } catch (_) {
        if (attempt >= 2) rethrow;
      }
    }
  }

  /// Removes APKs left in `cache/updates`, except one that is still newer
  /// than this build: that is a pending update the user chose to install
  /// later, so it is reused instead of downloaded again. After the install
  /// the version matches and the file is deleted on the next launch.
  Future<void> clearDownloads() async {
    try {
      final dir = Directory('${(await getTemporaryDirectory()).path}/updates');
      if (!await dir.exists()) return;
      final installed = (await PackageInfo.fromPlatform()).version;
      await for (final f in dir.list()) {
        try {
          final pending = versionOf(f.uri.pathSegments.last);
          // shortcut: an interrupted download of a newer version is kept
          // too; download() deletes it on the next attempt. Size is only
          // known from the release, not from the file name.
          if (pending != null && isNewerVersion(pending, installed)) continue;
          await f.delete();
        } catch (_) {}
      }
    } catch (_) {}
  }

  /// Release version encoded in a downloaded asset name, e.g.
  /// `movies-unloaded-v2.1.0-arm64-v8a.apk` → `2.1.0`.
  String? versionOf(String fileName) =>
      RegExp(r'v(\d+\.\d+\.\d+)').firstMatch(fileName)?.group(1);

  Future<Map<String, dynamic>?> _pickApk(
    List<Map<String, dynamic>> assets,
  ) async {
    var abi = 'universal';
    if (Platform.isAndroid) {
      try {
        final abis = (await DeviceInfoPlugin().androidInfo).supportedAbis;
        if (abis.contains('arm64-v8a')) {
          abi = 'arm64-v8a';
        } else if (abis.contains('armeabi-v7a')) {
          abi = 'armeabi-v7a';
        }
      } catch (_) {}
    }
    Map<String, dynamic>? universal;
    for (final asset in assets) {
      final name = (asset['name'] as String? ?? '').toLowerCase();
      if (!name.endsWith('.apk')) continue;
      if (name.contains(abi)) return asset;
      if (name.contains('universal')) universal = asset;
    }
    return universal;
  }

  /// Numeric dotted compare, e.g. 2.0.10 > 2.0.3. A non-numeric tag
  /// segment counts as 0, so odd tags simply don't offer an update.
  bool isNewerVersion(String latest, String installed) {
    final a = latest.split('.');
    final b = installed.split('.');
    final len = a.length > b.length ? a.length : b.length;
    for (var i = 0; i < len; i++) {
      final x = i < a.length ? int.tryParse(a[i]) ?? 0 : 0;
      final y = i < b.length ? int.tryParse(b[i]) ?? 0 : 0;
      if (x != y) return x > y;
    }
    return false;
  }
}
