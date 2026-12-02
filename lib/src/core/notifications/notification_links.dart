import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../deep_links/share_links.dart';

/// Open a push `link`: `myapp://` routes in-app (push keeps the back
/// stack so Back returns to the Notifications tab), http(s) opens in
/// the external browser. Unknown or empty links are ignored.
Future<void> openNotificationLink(BuildContext context, String? link) async {
  final raw = (link ?? '').trim();
  if (raw.isEmpty) return;
  final uri = Uri.tryParse(raw);
  if (uri == null) return;
  final route = ShareLinks.toRoute(uri);
  if (route != null) {
    try {
      if (context.mounted) context.push(route);
    } catch (_) {}
    return;
  }
  if (uri.scheme == 'http' || uri.scheme == 'https') {
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {}
  }
}
