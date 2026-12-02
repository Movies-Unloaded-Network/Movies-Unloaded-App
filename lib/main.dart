import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart';
import 'package:url_launcher/url_launcher.dart';

import 'dart:async';

import 'src/core/analytics/analytics_service.dart';
import 'src/core/bug_report/bug_report_sheet.dart';
import 'src/core/bug_report/shake_detector.dart';
import 'src/core/cache/cache_janitor.dart';
import 'src/core/deep_links/deep_link_handler.dart';
import 'src/core/deep_links/share_links.dart';
import 'src/core/haptics/app_haptics.dart';
import 'src/core/notifications/fcm_service.dart';
import 'src/core/pip/pip.dart';
import 'src/core/router/app_router.dart';
import 'src/core/theme/app_theme.dart';
import 'src/core/update/update_service.dart';
import 'src/core/update/update_tile.dart';
import 'src/data/download/wasm_decrypt.dart';
import 'src/data/local/prefs.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // Portrait everywhere except player fullscreen (which opts into
  // landscape temporarily and restores portrait on exit/pop).
  SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  // Hide notification shade (status bar) + nav on cold start so the
  // splash is true full-bleed. Splash restores edgeToEdge on exit.
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  // Push notifications: fail-soft (dormant until google-services.json
  // lands), never blocks boot.
  // ignore: discarded_futures
  FcmService.init();
  // Google Analytics: anonymous, debug-off by default, independent of
  // FCM (initializes Firebase itself). Dormant until GA is linked in
  // console and google-services.json carries a measurement config.
  // ignore: discarded_futures
  AnalyticsService.init();
  // libmpv (media_kit) for the offline player: audio-track switching +
  // embedded subtitle rendering.
  MediaKit.ensureInitialized();
  runApp(const ProviderScope(child: MoviesApp()));
}

class MoviesApp extends ConsumerStatefulWidget {
  const MoviesApp({super.key});

  @override
  ConsumerState<MoviesApp> createState() => _MoviesAppState();
}

class _MoviesAppState extends ConsumerState<MoviesApp> {
  DeepLinkHandler? _links;
  StreamSubscription<String>? _linkSub;

  @override
  void initState() {
    super.initState();
    _links = DeepLinkHandler(appRouter)..init();
    // Push-tap links: myapp:// routes in-app, http(s) opens externally.
    _linkSub = FcmService.linkTaps.listen(_openPushLink);
    // Cache hygiene: drop poster art / share copies untouched for 24 h.
    // Delayed so it never competes with the first frame.
    Timer(const Duration(seconds: 4), () {
      unawaited(CacheJanitor.sweepIfDue());
    });
    // Update check once per launch, after the splash hands over to home.
    Timer(const Duration(seconds: 4), () {
      unawaited(_checkUpdate());
    });
    // Sync haptics toggle from SharedPreferences (v1.1.0).
    Future.microtask(() async {
      try {
        final sp = await ref.read(sharedPrefsProvider.future);
        final on = sp.getBool('haptics_enabled') ?? true;
        AppHaptics.enabled = on;
        ref.read(hapticsEnabledProvider.notifier).state = on;
        // PiP preference gates every player's auto-enter.
        Pip.allowed = sp.getBool('pip_enabled') ?? true;
      } catch (_) {}
    });
  }

  /// Startup update check: asks GitHub once per launch and, when a newer
  /// release exists, offers the notes with Update now / Update later.
  Future<void> _checkUpdate() async {
    try {
      // An APK from a previous update attempt is no longer needed.
      await UpdateService.instance.clearDownloads();
      final update = await UpdateService.instance.check();
      final context = rootNavigatorKey.currentContext;
      if (update == null || context == null || !context.mounted) return;
      await showUpdatePrompt(context, update);
    } on StateError catch (e) {
      // Installer permission missing, etc. The prompt already opened the
      // system settings; tell the user what to do when they come back.
      _toast(e.message);
    } catch (_) {
      // Offline or GitHub rate-limited: stay quiet at launch.
    }
  }

  void _toast(String message) {
    final context = rootNavigatorKey.currentContext;
    if (context == null || !context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  /// Shake-to-report: opens the bug sheet inside the router navigator.
  void _onShake() {
    final context = appRouter.routerDelegate.navigatorKey.currentContext;
    if (context == null) return;
    // ignore: discarded_futures
    showBugReportSheet(context);
  }

  void _openPushLink(String link) {
    final uri = Uri.tryParse(link.trim());
    if (uri == null) return;
    final route = ShareLinks.toRoute(uri);
    if (route != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        try {
          appRouter.go(route);
        } catch (_) {}
      });
      return;
    }
    if (uri.scheme == 'http' || uri.scheme == 'https') {
      // ignore: discarded_futures
      launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  @override
  void dispose() {
    _linkSub?.cancel();
    _links?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final themeMode = ref.watch(themeModeProvider);
    return Stack(
      alignment: Alignment.topLeft,
      children: [
        MaterialApp.router(
          title: 'Movies Unloaded',
          theme: AppTheme.light(),
          darkTheme: AppTheme.dark(),
          themeMode: themeMode,
          routerConfig: appRouter,
          debugShowCheckedModeBanner: false,
          builder: (context, child) => ShakeDetector(
            onShake: _onShake,
            child: child ?? const SizedBox.shrink(),
          ),
        ),
        Offstage(offstage: true, child: WasmDecryptor.instance.buildHidden()),
      ],
    );
  }
}
