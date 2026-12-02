import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

/// Telegram bot that receives shake-to-report bug reports.
const bugReportBotUsername = 'movies_unloaded_bot';

/// Environment snapshot attached to every bug report.
class BugReportEnv {
  const BugReportEnv({
    required this.appVersion,
    required this.deviceLabel,
    required this.androidLabel,
  });

  final String appVersion;
  final String deviceLabel;
  final String androidLabel;
}

/// Collects app/device details and hands the report to Telegram.
class BugReporter {
  BugReporter._();

  static BugReportEnv? _cached;

  /// App version name, device model and OS version — computed once.
  static Future<BugReportEnv> load() async {
    final cached = _cached;
    if (cached != null) return cached;

    var appVersion = 'unknown';
    try {
      final info = await PackageInfo.fromPlatform();
      appVersion = '${info.version} (${info.buildNumber})';
    } catch (_) {}

    var deviceLabel = 'unknown';
    var androidLabel = 'unknown';
    try {
      final device = DeviceInfoPlugin();
      if (Platform.isAndroid) {
        final a = await device.androidInfo;
        final brand = a.brand.trim().isEmpty ? a.manufacturer : a.brand;
        final model = a.model.trim();
        deviceLabel = model.toLowerCase().startsWith(brand.toLowerCase())
            ? model
            : '$brand $model';
        androidLabel = 'Android ${a.version.release} (SDK ${a.version.sdkInt})';
      } else if (Platform.isIOS) {
        final i = await device.iosInfo;
        deviceLabel = 'iPhone (${i.utsname.machine})';
        androidLabel = 'iOS ${i.systemVersion}';
      }
    } catch (_) {}

    return _cached = BugReportEnv(
      appVersion: appVersion,
      deviceLabel: deviceLabel,
      androidLabel: androidLabel,
    );
  }

  /// Plain-text report that gets pre-filled into the Telegram chat.
  static String buildMessage(BugReportEnv env, String description) {
    final text = description.trim();
    return [
      'Bug report — Movies Unloaded',
      'App version: ${env.appVersion}',
      'Device: ${env.deviceLabel}',
      'Android: ${env.androidLabel}',
      '------------------',
      text.isEmpty ? '(no description)' : text,
    ].join('\n');
  }

  /// Pre-filled text for the About → "Report a bug or suggest a feature"
  /// shortcut: same device snapshot, but phrased for ideas as well as
  /// defects.
  static String buildFeedbackMessage(BugReportEnv env) {
    return [
      'Movies Unloaded — bug report / feature request',
      'App version: ${env.appVersion}',
      'Device: ${env.deviceLabel}',
      'Android: ${env.androidLabel}',
      '------------------',
      'Describe the bug or the feature you want below this line…',
    ].join('\n');
  }

  /// Opens the @bot chat in Telegram with the report pre-filled.
  /// Tries the app's tg:// scheme first, then the t.me universal link.
  static Future<bool> openTelegram(String message) async {
    final deepLink = Uri(
      scheme: 'tg',
      host: 'resolve',
      queryParameters: {'domain': bugReportBotUsername, 'text': message},
    );
    try {
      if (await launchUrl(deepLink, mode: LaunchMode.externalApplication)) {
        return true;
      }
    } catch (_) {}
    final web = Uri.https('t.me', bugReportBotUsername, {'text': message});
    try {
      return await launchUrl(web, mode: LaunchMode.externalApplication);
    } catch (_) {
      return false;
    }
  }
}
