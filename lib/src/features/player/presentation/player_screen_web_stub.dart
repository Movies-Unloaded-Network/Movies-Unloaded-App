import 'package:flutter/material.dart';
import '../../../data/streaming/streaming_source.dart';

/// Stub used on non-web platforms so the conditional import resolves.
/// Never built — [WebEmbedView] from player_screen_web.dart is used on web.
class WebEmbedView extends StatelessWidget {
  const WebEmbedView({
    super.key,
    required this.stream,
    required this.onFallbackMessage,
    this.onCompleted,
  });

  final PlayableStream stream;
  final VoidCallback onFallbackMessage;
  final VoidCallback? onCompleted;

  @override
  Widget build(BuildContext context) =>
      const Center(child: CircularProgressIndicator());
}
