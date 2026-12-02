import 'dart:async';
import 'package:app_links/app_links.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'share_links.dart';

/// Listens for myapp:// deep links (cold start + while running)
/// and navigates via go_router.
class DeepLinkHandler {
  DeepLinkHandler(this._router);
  final GoRouter _router;
  StreamSubscription<Uri>? _sub;

  Future<void> init() async {
    final appLinks = AppLinks();
    try {
      final initial = await appLinks.getInitialLink();
      if (initial != null) _go(initial);
    } catch (_) {}
    _sub = appLinks.uriLinkStream.listen(_go, onError: (_) {});
  }

  void _go(Uri uri) {
    final route = ShareLinks.toRoute(uri);
    if (route != null) {
      // Post-frame to avoid navigation during build.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        try {
          _router.go(route);
        } catch (_) {}
      });
    }
  }

  void dispose() {
    _sub?.cancel();
  }
}
