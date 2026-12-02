// ignore_for_file: avoid_web_libraries_in_flutter, deprecated_member_use
import 'dart:html' as html;
import 'dart:ui_web' as ui_web;

import 'package:flutter/material.dart';

import '../../../data/streaming/streaming_source.dart';

/// Web-only inline embed player using a real <iframe>.
/// Registered per-URL so switching sources rebuilds the element.
class WebEmbedView extends StatefulWidget {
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
  State<WebEmbedView> createState() => _WebEmbedViewState();
}

class _WebEmbedViewState extends State<WebEmbedView> {
  late final String _viewId;

  @override
  void initState() {
    super.initState();
    _viewId =
        'embed-${widget.stream.url.hashCode}-${DateTime.now().microsecondsSinceEpoch}';
    ui_web.platformViewRegistry.registerViewFactory(_viewId, (int viewId) {
      final iframe = html.IFrameElement()
        ..src = widget.stream.url.toString()
        ..style.border = '0'
        ..style.width = '100%'
        ..style.height = '100%'
        ..allow = 'autoplay; fullscreen; picture-in-picture; encrypted-media'
        ..allowFullscreen = true;
      return iframe;
    });
    // Viduki failure listener lives in the parent window.
    html.window.addEventListener('message', (html.Event e) {
      final me = e as html.MessageEvent;
      final data = me.data;
      if (me.origin == 'https://www.viduki.net') {
        if (data is Map && data['type'] == 'viduki:all-servers-failed') {
          widget.onFallbackMessage();
        }
        return;
      }
      // VidSrc PLAYER_EVENT/completed → exact auto-advance.
      // Accepted only while a VidSrc stream is loaded, so ad
      // frames can never spoof playback state.
      if (!widget.stream.url.host.contains('vidsrc.')) return;
      if (data is Map &&
          data['type'] == 'PLAYER_EVENT' &&
          data['data'] is Map &&
          (data['data'] as Map)['player_status'] == 'completed') {
        widget.onCompleted?.call();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return HtmlElementView(viewType: _viewId);
  }
}
