import 'dart:async';
import 'dart:ui' show Color;

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../data/local/local_database.dart';

/// Firebase Cloud Messaging, local-first and fail-soft.
///
/// Reads its config from the native `google-services.json` (registered
/// app id `stream.movies.unloaded`). Until that file lands, [init]
/// returns false and the app runs exactly as before — FCM dormant.
/// No watch history or personal behavior ever leaves the device for FCM;
/// only the anonymous push token is registered with Firebase.
class FcmService {
  FcmService._();

  static bool _ready = false;
  static bool get isReady => _ready;

  static const _tokenKey = 'fcm_token';
  static const _channelId = 'high_importance_channel';

  static final _local = FlutterLocalNotificationsPlugin();

  /// Tap bus: every push-tap (tray tap, foreground banner tap, history
  /// row tap) drops its `link` here. main.dart routes `myapp://` links
  /// in-app and opens http(s) externally. Empty = no link attached.
  static final StreamController<String> _linkTaps =
      StreamController<String>.broadcast();
  static Stream<String> get linkTaps => _linkTaps.stream;

  /// Push `link` data field, normalized. '' when absent.
  static String linkOf(RemoteMessage message) =>
      (message.data['link']?.toString() ?? '').trim();

  static void _forwardLink(RemoteMessage message) {
    final link = linkOf(message);
    if (link.isNotEmpty) _linkTaps.add(link);
  }

  /// Shared DB handle for push persistence (separate from the UI's
  /// provider connection; tiny rare writes, fail-soft on lock).
  static Future<LocalDatabase>? _dbFuture;

  /// Persist every received push so the Notifications tab shows full
  /// history — foreground, background-tap and terminated-launch all
  /// funnel here. Same FCM id twice lands once (unique index).
  static Future<void> _recordMessage(RemoteMessage message) async {
    try {
      final n = message.notification;
      final title =
          n?.title ?? message.data['title']?.toString() ?? 'Movies Unloaded';
      final body = n?.body ?? message.data['body']?.toString() ?? '';
      if (title.isEmpty && body.isEmpty) return;
      _dbFuture ??= LocalDatabase.open();
      final db = await _dbFuture!;
      await db.addNotification(
        title: title,
        body: body,
        category: message.data['category']?.toString() ?? 'push',
        remoteId: message.messageId,
        link: linkOf(message).isEmpty ? null : linkOf(message),
      );
    } catch (_) {
      // Locked / isolate without sqflite: drop this copy, retry fresh
      // next time. Never blocks boot or playback.
      _dbFuture = null;
    }
  }

  /// Must run on a top-level function for background wakeups.
  @pragma('vm:entry-point')
  static Future<void> onBackgroundMessage(RemoteMessage message) async {
    // Notification-payload messages are shown by the system tray
    // automatically. Data-only payloads arriving here are logged;
    // full background rendering stays out to keep the isolate lean.
    // Persist for the in-app history (best-effort in this isolate).
    await _recordMessage(message);
  }

  /// Fire-and-forget from main(). Never throws, never blocks boot.
  static Future<bool> init() async {
    try {
      await Firebase.initializeApp();
      final messaging = FirebaseMessaging.instance;

      await messaging.requestPermission(alert: true, badge: true, sound: true);
      await messaging.setForegroundNotificationPresentationOptions(
        alert: true,
        badge: true,
        sound: true,
      );

      // Monochrome small icon — full-color launcher art renders as a
      // grey blob in the status bar.
      const androidSettings = AndroidInitializationSettings(
        '@drawable/ic_stat_notification',
      );
      await _local.initialize(
        const InitializationSettings(android: androidSettings),
        // Foreground banner tap → same link bus (payload = push link).
        onDidReceiveNotificationResponse: (resp) {
          final p = (resp.payload ?? '').trim();
          if (p.isNotEmpty) _linkTaps.add(p);
        },
      );
      const channel = AndroidNotificationChannel(
        _channelId,
        'Important',
        description: 'New releases and watch reminders.',
        importance: Importance.high,
      );
      await _local
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >()
          ?.createNotificationChannel(channel);

      FirebaseMessaging.onBackgroundMessage(onBackgroundMessage);
      FirebaseMessaging.onMessage.listen((m) {
        // ignore: discarded_futures
        _recordMessage(m);
        // ignore: discarded_futures
        _showForeground(m);
      });
      // Tapped from background + launched from terminated: same persist
      // path (deduped by FCM message id) + forward the link for routing.
      FirebaseMessaging.onMessageOpenedApp.listen((m) {
        // ignore: discarded_futures
        _recordMessage(m);
        _forwardLink(m);
      });
      // ignore: discarded_futures
      messaging.getInitialMessage().then((m) {
        if (m != null) {
          _recordMessage(m);
          _forwardLink(m);
        }
      });
      FirebaseMessaging.instance.onTokenRefresh.listen(_saveToken);

      final token = await messaging.getToken();
      if (token != null && token.isNotEmpty) {
        await _saveToken(token);
      }
      try {
        await messaging.subscribeToTopic('all');
      } catch (_) {}
      _ready = true;
      return true;
    } catch (_) {
      // No google-services.json / no network / no Play services:
      // FCM stays dormant, everything else works.
      _ready = false;
      return false;
    }
  }

  static Future<void> _saveToken(String token) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_tokenKey, token);
    } catch (_) {}
  }

  /// Last known push token ('' when FCM never initialized).
  static Future<String> token() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString(_tokenKey) ?? '';
    } catch (_) {
      return '';
    }
  }

  /// Small status map for the Notifications screen tile.
  static Future<Map<String, String>> status() async {
    final t = await token();
    final settings = _ready
        ? await FirebaseMessaging.instance.getNotificationSettings()
        : null;
    final auth = settings?.authorizationStatus.name ?? 'not Determined';
    return {'ready': _ready ? 'on' : 'off', 'permission': auth, 'token': t};
  }

  static Future<void> _showForeground(RemoteMessage message) async {
    try {
      final n = message.notification;
      final title =
          n?.title ?? message.data['title']?.toString() ?? 'Movies Unloaded';
      final body = n?.body ?? message.data['body']?.toString() ?? '';
      if (title.isEmpty && body.isEmpty) return;
      final link = linkOf(message);
      await _local.show(
        DateTime.now().millisecondsSinceEpoch ~/ 1000,
        title,
        body,
        const NotificationDetails(
          android: AndroidNotificationDetails(
            _channelId,
            'Important',
            importance: Importance.high,
            priority: Priority.high,
            icon: '@drawable/ic_stat_notification',
            color: Color(0xFF2FDAB5),
          ),
        ),
        payload: link.isEmpty ? null : link,
      );
    } catch (_) {}
  }
}
