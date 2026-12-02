import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

const _channel = MethodChannel('stream.movies.unloaded/share');

/// Shares a file that already lives on the device.
///
/// The Android side hard-links it into the share provider's cache (an
/// O(1) metadata operation) and fires `ACTION_SEND`, so the system sheet
/// opens immediately. Without this the plugin copies the entire movie
/// first — a few seconds of blank screen for a 1-2 GB file.
///
/// Falls back to [Share.shareXFiles] when the platform channel is
/// missing (iOS/desktop) or the native path declines the file.
Future<void> shareLocalFile(String path, {String? text}) async {
  var shared = false;
  try {
    shared =
        await _channel.invokeMethod<bool>('shareFile', {
          'path': path,
          'text': text,
          'mime': mimeForPath(path),
        }) ??
        false;
  } catch (_) {
    shared = false;
  }
  if (shared) return;

  final fallbackText = text ?? path.split('/').last;
  await Share.shareXFiles([XFile(path)], text: fallbackText);
}

/// MIME type from the file extension — receivers use it to pick a
/// preview/gallery handler instead of a generic blob.
String mimeForPath(String path) {
  final p = path.toLowerCase();
  if (p.endsWith('.mp4') || p.endsWith('.m4v')) return 'video/mp4';
  if (p.endsWith('.mkv')) return 'video/x-matroska';
  if (p.endsWith('.webm')) return 'video/webm';
  if (p.endsWith('.mov')) return 'video/quicktime';
  if (p.endsWith('.avi')) return 'video/x-msvideo';
  if (p.endsWith('.zip')) return 'application/zip';
  if (p.endsWith('.srt') || p.endsWith('.vtt')) return 'text/plain';
  return 'application/octet-stream';
}
