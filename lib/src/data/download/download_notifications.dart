import 'dart:ui' show Color;

import 'package:flutter_local_notifications/flutter_local_notifications.dart';

/// Status-bar notifications for active downloads (progress bar,
/// completion and failure). Every call is fail-soft: a platform error
/// never interrupts the download itself.
class DownloadNotifications {
  DownloadNotifications._();

  static final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  static bool _ready = false;
  static const _channelId = 'downloads';
  static const _channelName = 'Downloads';

  /// Canceled downloads are suppressed until a retry starts. Progress
  /// callbacks are fire-and-forget, so one can land after the user taps
  /// Cancel and otherwise resurrect the notification.
  static final Set<String> _suppressed = <String>{};

  /// Set by the download manager so the "Cancel" notification action
  /// can stop the matching in-flight download.
  static void Function(String id)? onCancelRequested;

  static void _onResponse(NotificationResponse r) {
    final id = r.payload;
    if (r.actionId == 'cancel' && id != null && id.isNotEmpty) {
      try {
        onCancelRequested?.call(id);
      } catch (_) {}
    }
  }

  static Future<void> init() async {
    if (_ready) return;
    try {
      const android = AndroidInitializationSettings(
        '@drawable/ic_stat_notification',
      );
      await _plugin.initialize(
        const InitializationSettings(android: android),
        onDidReceiveNotificationResponse: _onResponse,
      );
      final impl = _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      await impl?.createNotificationChannel(
        const AndroidNotificationChannel(
          _channelId,
          _channelName,
          description: 'Download progress and completion.',
          importance: Importance.low,
          playSound: false,
          showBadge: false,
        ),
      );
      await impl?.requestNotificationsPermission();
      _ready = true;
    } catch (_) {}
  }

  /// Stable per-download id so each item owns one notification.
  static int _idFor(String id) => 0x4d550000 | (id.hashCode & 0xffff);

  /// Clears cancellation suppression when a retry starts.
  static void allow(String id) {
    _suppressed.remove(id);
  }

  /// Immediately removes the notification and blocks late progress or
  /// completion updates for [id]. Suppression stays in place until
  /// [allow] is called for a retry.
  static Future<void> suppress(String id) async {
    final first = _suppressed.add(id);
    if (!first) {
      await _cancel(id);
      return;
    }
    // Best-effort immediate hide; the plugin is normally initialized
    // already because this item has been showing progress.
    await _cancel(id);
    await init();
    if (!_suppressed.contains(id)) return;
    await _cancel(id);
    // A `show` that was already queued can reach the platform just
    // after the first cancel. Sweep once more after the channel drains.
    await Future<void>.delayed(const Duration(milliseconds: 250));
    if (_suppressed.contains(id)) await _cancel(id);
  }

  static Future<void> showProgress({
    required String id,
    required String title,
    required int received,
    int? total,
  }) async {
    if (_suppressed.contains(id)) return;
    await init();
    if (_suppressed.contains(id)) return;
    final known = total != null && total > 0;
    final pct = known ? (received * 100 / total).floor() : 0;
    final body = known
        ? '${_fmt(received)} / ${_fmt(total)}  ·  $pct%'
        : _fmt(received);
    try {
      await _plugin.show(
        _idFor(id),
        title,
        body,
        NotificationDetails(
          android: AndroidNotificationDetails(
            _channelId,
            _channelName,
            channelDescription: 'Download progress and completion.',
            importance: Importance.low,
            priority: Priority.low,
            icon: '@drawable/ic_stat_notification',
            color: const Color(0xFF2FDAB5),
            onlyAlertOnce: true,
            ongoing: true,
            autoCancel: false,
            showProgress: known,
            maxProgress: 1000,
            progress: known ? (received * 1000 / total).floor() : 0,
            playSound: false,
            enableVibration: false,
            category: AndroidNotificationCategory.progress,
            actions: const [
              AndroidNotificationAction(
                'cancel',
                'Cancel',
                cancelNotification: true,
              ),
            ],
          ),
        ),
        payload: id,
      );
    } catch (_) {}
  }

  static Future<void> complete({
    required String id,
    required String title,
  }) async {
    if (_suppressed.contains(id)) return;
    await init();
    if (_suppressed.contains(id)) return;
    try {
      await _plugin.show(
        _idFor(id),
        'Download complete',
        title,
        const NotificationDetails(
          android: AndroidNotificationDetails(
            _channelId,
            _channelName,
            channelDescription: 'Download progress and completion.',
            importance: Importance.defaultImportance,
            priority: Priority.defaultPriority,
            icon: '@drawable/ic_stat_notification',
            color: Color(0xFF2FDAB5),
            onlyAlertOnce: true,
            ongoing: false,
            autoCancel: true,
            showProgress: false,
            category: AndroidNotificationCategory.status,
          ),
        ),
      );
    } catch (_) {}
  }

  static Future<void> failed({
    required String id,
    required String title,
    required String message,
  }) async {
    if (_suppressed.contains(id)) return;
    await init();
    if (_suppressed.contains(id)) return;
    try {
      await _plugin.show(
        _idFor(id),
        'Download failed',
        '$title\n$message',
        const NotificationDetails(
          android: AndroidNotificationDetails(
            _channelId,
            _channelName,
            channelDescription: 'Download progress and completion.',
            importance: Importance.defaultImportance,
            priority: Priority.defaultPriority,
            icon: '@drawable/ic_stat_notification',
            color: Color(0xFF2FDAB5),
            onlyAlertOnce: true,
            ongoing: false,
            autoCancel: true,
            showProgress: false,
            category: AndroidNotificationCategory.error,
          ),
        ),
      );
    } catch (_) {}
  }

  static Future<void> dismiss(String id) async {
    await _cancel(id);
  }

  static Future<void> _cancel(String id) async {
    try {
      await _plugin.cancel(_idFor(id));
    } catch (_) {}
  }

  static String _fmt(int bytes) {
    const kb = 1024;
    const mb = kb * 1024;
    const gb = mb * 1024;
    if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(2)} GB';
    if (bytes >= mb) return '${(bytes / mb).toStringAsFixed(1)} MB';
    if (bytes >= kb) return '${(bytes / kb).toStringAsFixed(0)} KB';
    return '$bytes B';
  }
}
