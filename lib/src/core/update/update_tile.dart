import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../../data/download/download_manager.dart';
import '../haptics/app_haptics.dart';
import 'update_service.dart';

/// "Check for updates" row: asks GitHub, then downloads and installs
/// the matching APK without leaving the app.
class UpdateTile extends StatefulWidget {
  const UpdateTile({super.key});

  @override
  State<UpdateTile> createState() => _UpdateTileState();
}

class _UpdateTileState extends State<UpdateTile> {
  String _version = '';
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _loadVersion();
  }

  Future<void> _loadVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (mounted) setState(() => _version = info.version);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 12),
          leading: const Icon(
            Icons.system_update,
            color: Colors.white70,
            size: 22,
          ),
          title: const Text(
            'Check for updates',
            style: TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w600,
              fontSize: 14,
            ),
          ),
          subtitle: Text(
            _busy
                ? 'Checking…'
                : (_version.isEmpty ? 'GitHub releases' : 'Version $_version'),
            style: const TextStyle(color: Colors.white54, fontSize: 12),
          ),
          trailing: _busy
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(
                  Icons.chevron_right,
                  color: Colors.white24,
                  size: 20,
                ),
          onTap: _busy ? null : _check,
        ),
        const Divider(height: 1, indent: 48, color: Color(0x14FFFFFF)),
      ],
    );
  }

  Future<void> _check() async {
    AppHaptics.light();
    setState(() => _busy = true);
    try {
      final update = await UpdateService.instance.check();
      if (!mounted) return;
      if (update == null) {
        _toast('You are on the latest version.');
        return;
      }
      await showUpdatePrompt(context, update);
    } catch (e) {
      if (mounted) {
        _toast('Update failed: ${e is StateError ? e.message : e}');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _toast(String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }
}

/// "Update available" dialog with the release notes, then download and
/// install the APK matching this device's ABI. Shared by the Profile tile
/// and the startup check. An APK left over from a previous attempt is
/// offered as "Install now" instead of being downloaded again.
Future<void> showUpdatePrompt(BuildContext context, AppUpdate update) async {
  final ready = await UpdateService.instance.downloaded(update) != null;
  if (!context.mounted) return;
  final go = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(ready ? 'Update ready to install' : 'Update available'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Version ${update.version}'
              '${update.size > 0 ? ' · ${(update.size / 1048576).toStringAsFixed(0)} MB' : ''}',
            ),
            if (update.notes.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(_plainNotes(update.notes)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Update later'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(ready ? 'Install now' : 'Update now'),
        ),
      ],
    ),
  );
  if (go != true || !context.mounted) return;
  await _downloadAndInstall(context, update);
}

/// Release bodies on GitHub are markdown. The dialog shows plain text, so
/// headings, bold markers and backticks are dropped and bullets become "•".
String _plainNotes(String notes) => notes
    .replaceAll(RegExp(r'^#{1,6}\s*', multiLine: true), '')
    .replaceAll('**', '')
    .replaceAll('`', '')
    .replaceAllMapped(RegExp(r'^[-*]\s+', multiLine: true), (_) => '• ')
    .trim();

Future<void> _downloadAndInstall(BuildContext context, AppUpdate update) async {
  final progress = ValueNotifier<double>(0);
  final nav = Navigator.of(context, rootNavigator: true);
  var apk = await UpdateService.instance.downloaded(update);
  if (!context.mounted) {
    progress.dispose();
    return;
  }
  try {
    if (apk == null) {
      unawaited(
        showDialog<void>(
          context: context,
          barrierDismissible: false,
          builder: (_) => PopScope(
            canPop: false,
            child: AlertDialog(
              title: Text('Downloading ${update.version}'),
              content: ValueListenableBuilder<double>(
                valueListenable: progress,
                builder: (_, value, _) => Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    LinearProgressIndicator(value: value > 0 ? value : null),
                    const SizedBox(height: 12),
                    Text('${(value * 100).round()}%'),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      apk = await UpdateService.instance.download(
        update,
        (value) => progress.value = value,
      );
      if (nav.canPop()) nav.pop();
    }
    // Never launch the installer over an active download: it would kill
    // the transfer. Wait for the queue to drain first.
    if (!context.mounted) return;
    if (!await _waitForDownloads(context)) return;
    await UpdateService.instance.install(apk);
  } catch (e) {
    if (nav.canPop()) nav.pop();
    rethrow;
  } finally {
    progress.dispose();
  }
}

/// Blocks with a dialog while the download queue is busy. Returns false
/// when the user cancels the update.
Future<bool> _waitForDownloads(BuildContext context) async {
  final downloads = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(downloadManagerProvider);
  if (!downloads.busy) return true;
  final nav = Navigator.of(context, rootNavigator: true);
  final answer = Completer<bool>();
  unawaited(
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('Downloads in progress'),
        content: const Text(
          'The update installs as soon as your downloads finish.',
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              if (!answer.isCompleted) answer.complete(false);
            },
            child: const Text('Cancel update'),
          ),
        ],
      ),
    ),
  );
  await downloads.whenIdle();
  if (!answer.isCompleted) {
    if (nav.canPop()) nav.pop();
    answer.complete(true);
  }
  return answer.future;
}
