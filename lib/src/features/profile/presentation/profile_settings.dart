import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/haptics/app_haptics.dart';
import '../../../core/bug_report/bug_reporter.dart';
import '../../../core/notifications/fcm_service.dart';
import '../../../core/notifications/notification_links.dart';
import '../../../core/pip/pip.dart';
import '../../../core/theme/glass.dart';
import '../../../core/update/update_tile.dart';
import '../../../core/widgets/subtitle_size_sheet.dart';
import '../../../data/local/local_database.dart';
import '../../../data/local/prefs.dart';
import '../../../data/recommendations/recommendation_engine.dart';
import '../../../data/recommendations/recommendation_repository.dart';
import '../../telegram/data/telegram_auth.dart';
import '../../telegram/data/verify_api.dart';

import 'dart:io';

class ProfileScreen extends ConsumerWidget {
  const ProfileScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final identityAsync = ref.watch(telegramIdentityProvider);
    final memberAsync = ref.watch(memberStateProvider);
    return Scaffold(
      backgroundColor: Glass.bgBottom,
      appBar: AppBar(
        title: const Text(
          'Profile',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        backgroundColor: Glass.surface,
      ),
      body: Container(
        decoration: Glass.page,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            FadeSlideIn(
              child: Glass.panel(
                child: identityAsync.when(
                  loading: () => const ListTile(title: Text('Loading…')),
                  error: (_, _) =>
                      ListTile(title: Text('Could not load profile.')),
                  data: (identity) {
                    if (identity == null) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: CircleAvatar(
                              radius: 24,
                              backgroundColor: Color(0xFFE8B4B8),
                              child: Icon(
                                Icons.person,
                                color: Color(0xFF450A0A),
                              ),
                            ),
                            title: Text(
                              'Guest',
                              style: TextStyle(fontWeight: FontWeight.w700),
                            ),
                            subtitle: Text(
                              'Your data is stored only on this device.',
                            ),
                          ),
                          const SizedBox(height: 12),
                          FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: Glass.accent,
                              padding: const EdgeInsets.symmetric(vertical: 14),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                            onPressed: () => _openLink(
                              'https://t.me/movies_unloaded_network',
                            ),
                            icon: const Icon(Icons.send, size: 18),
                            label: const Text('Join Our Network'),
                          ),
                          const SizedBox(height: 8),
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(vertical: 14),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                              side: const BorderSide(color: Colors.white24),
                            ),
                            onPressed: () =>
                                _openLink('https://t.me/Movies_desire_bot'),
                            icon: const Icon(Icons.smart_toy, size: 18),
                            label: const Text('Movie Bot'),
                          ),
                          const SizedBox(height: 12),
                        ],
                      );
                    }
                    final verified = memberAsync.maybeWhen(
                      data: (m) => m.verified && m.source == 'backend',
                      orElse: () => false,
                    );
                    return Column(
                      children: [
                        ListTile(
                          leading: const CircleAvatar(child: Icon(Icons.send)),
                          title: Text(
                            identity.username != null
                                ? '@${identity.username} (Telegram)'
                                : 'Telegram User',
                          ),
                          subtitle: Text(
                            verified
                                ? 'âœ“ Channel Verified'
                                : 'Tap to verify channel',
                          ),
                          onTap: () => context.push('/channel-verify'),
                        ),
                        FutureBuilder(
                          future: ref
                              .watch(localDbProvider.future)
                              .then(
                                (db) async => {
                                  'watchlist': (await db.watchlist()).length,
                                  'favorites': (await db.favorites()).length,
                                  'history': (await db.history()).length,
                                  'requests': (await db.requests()).length,
                                },
                              ),
                          builder: (_, snap) {
                            final c =
                                snap.data ??
                                {
                                  'watchlist': 0,
                                  'favorites': 0,
                                  'history': 0,
                                  'requests': 0,
                                };
                            return Wrap(
                              spacing: 8,
                              children: [
                                Chip(
                                  label: Text('Watchlist ${c['watchlist']}'),
                                ),
                                Chip(
                                  label: Text('Favorites ${c['favorites']}'),
                                ),
                                Chip(label: Text('History ${c['history']}')),
                                Chip(label: Text('Requests ${c['requests']}')),
                              ],
                            );
                          },
                        ),
                        TextButton(
                          onPressed: () async {
                            await ref
                                .read(telegramIdentityProvider.notifier)
                                .logout();
                            ref
                                .read(memberStateProvider.notifier)
                                .setNotConfigured();
                          },
                          child: const Text('Logout Telegram'),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
            const SizedBox(height: 12),
            FadeSlideIn(
              delayMs: 80,
              child: Glass.panel(
                padding: EdgeInsets.zero,
                child: Column(
                  children: [
                    _MenuRow(
                      icon: Icons.bookmark,
                      iconColor: Glass.accent,
                      title: 'Watchlist',
                      subtitle: 'Movies & shows you saved',
                      onTap: () => context.go('/watchlist'),
                    ),
                    _MenuRow(
                      icon: Icons.favorite,
                      iconColor: Glass.accent,
                      title: 'Favorites',
                      subtitle: 'Your liked content',
                      onTap: () => context.push('/favorites'),
                    ),
                    _MenuRow(
                      icon: Icons.history,
                      iconColor: Colors.orange,
                      title: 'History',
                      subtitle: 'Recently watched',
                      onTap: () => context.go('/history'),
                    ),
                    _MenuRow(
                      icon: Icons.download,
                      iconColor: Colors.blue,
                      title: 'Downloads',
                      subtitle: 'Offline files',
                      onTap: () => context.push('/downloads'),
                    ),
                    _MenuRow(
                      icon: Icons.settings,
                      iconColor: Colors.green,
                      title: 'Settings',
                      onTap: () => context.push('/settings'),
                    ),
                    const UpdateTile(),
                    _MenuRow(
                      icon: Icons.info_outline,
                      iconColor: Colors.teal,
                      title: 'About',
                      subtitle: 'App info and developer',
                      onTap: () => context.push('/about'),
                      showDivider: false,
                    ),
                    _MenuRow(
                      icon: Icons.share,
                      iconColor: Colors.blue,
                      title: 'Share app',
                      subtitle: 'Invite friends to Movies Unloaded',
                      onTap: () {
                        // ignore: discarded_futures
                        Share.share(
                          'Movies Unloaded — Your cinema in your pocket!\n\n'
                          'Watch movies & TV shows, track your watchlist '
                          'and get smart recommendations. Free forever.\n\n'
                          'Download here:\n'
                          'https://movies-unloaded-app.pages.dev/',
                          subject: 'Movies Unloaded',
                        );
                      },
                    ),
                    _MenuRow(
                      icon: Icons.notifications,
                      iconColor: Colors.amber,
                      title: 'Notifications (local)',
                      onTap: () => context.push('/notifications'),
                      showDivider: false,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Mock-style menu row: tinted icon, title + subtitle, chevron.
class _MenuRow extends StatelessWidget {
  const _MenuRow({
    required this.icon,
    required this.title,
    required this.onTap,
    this.subtitle,
    this.iconColor = Colors.white70,
    this.showDivider = true,
  });
  final IconData icon;
  final String title;
  final VoidCallback onTap;
  final String? subtitle;
  final Color iconColor;
  final bool showDivider;

  @override
  Widget build(BuildContext context) {
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: () {
          AppHaptics.selection();
          onTap();
        },
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                children: [
                  Icon(icon, color: iconColor, size: 22),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          title,
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                            fontSize: 14,
                          ),
                        ),
                        if (subtitle != null)
                          Text(
                            subtitle!,
                            style: const TextStyle(
                              color: Colors.white54,
                              fontSize: 12,
                            ),
                          ),
                      ],
                    ),
                  ),
                  const Icon(
                    Icons.chevron_right,
                    color: Colors.white24,
                    size: 20,
                  ),
                ],
              ),
            ),
            if (showDivider)
              const Divider(height: 1, indent: 48, color: Color(0x14FFFFFF)),
          ],
        ),
      ),
    );
  }
}

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final prefs = ref.watch(prefsProvider);
    return Scaffold(
      backgroundColor: Glass.bgBottom,
      appBar: AppBar(
        title: const Text(
          'Settings',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        backgroundColor: Glass.surface,
      ),
      body: Container(
        decoration: Glass.page,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            FadeSlideIn(
              child: Glass.panel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (prefs != null) ...[
                      SwitchListTile(
                        title: const Text('Autoplay'),
                        value: prefs.autoplay(),
                        onChanged: (v) async {
                          await prefs.setAutoplay(v);
                          // ignore: unused_result
                          ref.refresh(sharedPrefsProvider);
                        },
                      ),
                      SwitchListTile(
                        title: const Text('Auto-next episode'),
                        value: prefs.autoNext(),
                        onChanged: (v) async {
                          await prefs.setAutoNext(v);
                          // ignore: unused_result
                          ref.refresh(sharedPrefsProvider);
                        },
                      ),
                      SwitchListTile(
                        title: const Text('Picture-in-picture'),
                        value: prefs.pip(),
                        onChanged: (v) async {
                          await prefs.setPip(v);
                          // Off must also drop the native auto-enter flag,
                          // otherwise a running video keeps popping into
                          // PiP after the user disabled it.
                          await Pip.setAllowed(v);
                          if (!v) {
                            await Pip.setAutoEnter(false);
                          }
                          // ignore: unused_result
                          ref.refresh(sharedPrefsProvider);
                        },
                      ),
                      ListTile(
                        leading: const Icon(Icons.closed_caption_rounded),
                        title: const Text('Subtitle size'),
                        subtitle: Text(
                          '${(ref.watch(subtitleScaleProvider) * 100).round()}%'
                          ' — presets or a custom size',
                        ),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap: () {
                          AppHaptics.light();
                          showSubtitleSizeSheet(context, ref);
                        },
                      ),
                      SwitchListTile(
                        title: const Text('Background play'),
                        subtitle: const Text(
                          'Keep audio playing when you leave the app',
                        ),
                        value: prefs.backgroundPlay(),
                        onChanged: (v) async {
                          AppHaptics.light();
                          await prefs.setBackgroundPlay(v);
                          // ignore: unused_result
                          ref.refresh(sharedPrefsProvider);
                        },
                      ),
                      SwitchListTile(
                        title: const Text('Haptic feedback'),
                        subtitle: const Text('Vibrate on taps & actions'),
                        value: ref.watch(hapticsEnabledProvider),
                        onChanged: (v) async {
                          AppHaptics.enabled = v;
                          ref.read(hapticsEnabledProvider.notifier).state = v;
                          await prefs.setHaptics(v);
                          if (v) await AppHaptics.selection();
                        },
                      ),
                      ListTile(
                        leading: const Icon(Icons.vibration),
                        title: const Text('Test vibration'),
                        subtitle: const Text('Play a strong buzz'),
                        onTap: () async {
                          await AppHaptics.heavy();
                        },
                      ),
                      ListTile(
                        leading: const Icon(Icons.public),
                        title: const Text('Content Region'),
                        subtitle: Text(
                          _regionLabel(ref.watch(contentRegionProvider)),
                        ),
                        onTap: () => _pickRegion(context, ref),
                      ),
                    ],
                    const Divider(height: 32),
                    Text(
                      'Data',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    ListTile(
                      leading: const Icon(Icons.upload),
                      title: const Text('Export my data'),
                      onTap: () {
                        AppHaptics.light();
                        _export(context, ref);
                      },
                    ),
                    ListTile(
                      leading: const Icon(Icons.download),
                      title: const Text('Import data'),
                      onTap: () {
                        AppHaptics.light();
                        _import(context, ref);
                      },
                    ),
                    ListTile(
                      leading: const Icon(Icons.delete_forever),
                      title: const Text('Clear watch history'),
                      onTap: () async {
                        await AppHaptics.heavy();
                        final db = await ref.read(localDbProvider.future);
                        await db.clearHistory();
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('History cleared.')),
                          );
                        }
                      },
                    ),
                    ListTile(
                      leading: const Icon(Icons.delete_forever),
                      title: const Text('Clear all local data'),
                      onTap: () async {
                        await AppHaptics.heavy();
                        final db = await ref.read(localDbProvider.future);
                        await db.clearLibrary();
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('Local data cleared.'),
                            ),
                          );
                        }
                      },
                    ),
                    const Divider(height: 32),
                    const Text(
                      'Your app activity is stored locally on your device. Watch history, '
                      'favorites, watchlist, playback progress and preferences are not '
                      'stored on our servers. Third-party metadata/playback providers '
                      'may receive info needed to provide their services.',
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _export(BuildContext context, WidgetRef ref) async {
    final db = await ref.read(localDbProvider.future);
    final data = {
      'watchlist': await db.watchlist(),
      'favorites': await db.favorites(),
      'history': await db.history(),
      'continue': await db.continueWatching(),
      'requests': await db.requests(),
      'exportedAt': DateTime.now().toIso8601String(),
    };
    final dir = await getTemporaryDirectory();
    final f = File('${dir.path}/movieapp_backup.json');
    await f.writeAsString(jsonEncode(data));
    await Share.shareXFiles([XFile(f.path)], text: 'movieapp_backup.json');
  }

  Future<void> _import(BuildContext context, WidgetRef ref) async {
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['json'],
      withData: true,
    );
    if (picked == null || picked.files.isEmpty) return;
    try {
      final bytes = picked.files.first.bytes;
      if (bytes == null) throw Exception('Could not read file');
      final data = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      // Minimal restore: re-insert watchlist/favorites titles if present.
      final db = await ref.read(localDbProvider.future);
      for (final w in (data['watchlist'] as List? ?? [])) {
        final m = w as Map<String, dynamic>;
        await db.toggleWatchlist(
          (m['tmdb_id'] as num).toInt(),
          (m['media_type'] ?? 'movie') as String,
          (m['title'] ?? '') as String,
          m['poster_path'] as String?,
        );
      }
      bumpRecoTick(ref);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Backup restored (watchlist).')),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Import failed: $e')));
      }
    }
  }
}

String _regionLabel(String code) => code == 'auto'
    ? 'Auto (device)'
    : '${regionDisplayName(code)} ${regionFlag(code)}';

/// Opens a Telegram link in the Telegram app (or browser fallback).
Future<void> _openLink(String url) async {
  final uri = Uri.parse(url);
  try {
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  } catch (_) {}
}

/// Content-region picker. Switching region only re-layers regional
/// recommendations — history, favorites, watchlist and taste stay put.
Future<void> _pickRegion(BuildContext context, WidgetRef ref) async {
  final current = ref.read(contentRegionProvider);
  final picked = await showDialog<String>(
    context: context,
    builder: (ctx) => SimpleDialog(
      title: const Text('Content Region'),
      children: [
        RadioGroup<String>(
          groupValue: current.toUpperCase(),
          onChanged: (v) => Navigator.of(ctx).pop(v),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final e in supportedRegions)
                RadioListTile<String>(
                  value: e[0],
                  title: Text(
                    e[0] == 'AUTO' ? e[1] : '${e[1]} ${regionFlag(e[0])}',
                  ),
                ),
            ],
          ),
        ),
      ],
    ),
  );
  if (picked == null || picked == current) return;
  final code = picked == 'AUTO' ? 'auto' : picked;
  await ref.read(prefsProvider)?.setContentRegion(code);
  ref.read(contentRegionProvider.notifier).state = code;
  ref.invalidate(candidatePoolProvider);
  ref.invalidate(recoSectionsProvider);
  // ignore: unused_result
  ref.refresh(activeRegionProvider);
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Region set to ${_regionLabel(code)}. '
          'Recommendations refreshed.',
        ),
      ),
    );
  }
}

/// About: app info, network links, developer credit.
/// Resolved once: About rebuilds don't need to re-query the platform.
final Future<PackageInfo> _appVersion = PackageInfo.fromPlatform();

class AboutScreen extends StatelessWidget {
  const AboutScreen({super.key});

  /// Bugs and ideas land straight in the Telegram bot chat, pre-filled
  /// with the app/device snapshot so the report is useful without the
  /// user having to look anything up.
  Future<void> _openFeedback(BuildContext context) async {
    AppHaptics.selection();
    final messenger = ScaffoldMessenger.of(context);
    final env = await BugReporter.load();
    final ok = await BugReporter.openTelegram(
      BugReporter.buildFeedbackMessage(env),
    );
    if (!context.mounted) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? 'Opening Telegram — hit send.'
              : 'Could not open Telegram. Is it installed?',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Glass.bgBottom,
      appBar: AppBar(
        title: const Text(
          'About',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        backgroundColor: Glass.surface,
        leading: IconButton(
          tooltip: 'Back',
          icon: const Icon(Icons.arrow_back),
          onPressed: () => context.pop(),
        ),
      ),
      body: Container(
        decoration: Glass.page,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            FadeSlideIn(
              child: Glass.panel(
                child: Column(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(24),
                      child: Image.asset(
                        'assets/images/splash_bg.jpg',
                        width: 120,
                        height: 120,
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => const Icon(
                          Icons.movie,
                          color: Color(0xFFFF9435),
                          size: 72,
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'Movies Unloaded',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 4),
                    const Text(
                      'N E T W O R K',
                      style: TextStyle(
                        color: Color(0xFFFF9435),
                        fontSize: 12,
                        letterSpacing: 6,
                      ),
                    ),
                    const SizedBox(height: 8),
                    FutureBuilder<PackageInfo>(
                      future: _appVersion,
                      builder: (_, snap) => Text(
                        'Version ${snap.data?.version ?? ''}',
                        style: const TextStyle(
                          color: Colors.white38,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            FadeSlideIn(
              delayMs: 80,
              child: Glass.panel(
                padding: EdgeInsets.zero,
                child: Column(
                  children: [
                    ListTile(
                      leading: const Icon(Icons.group, color: Colors.white70),
                      title: const Text('Team'),
                      subtitle: const Text('@Movies_unloaded_Network'),
                    ),
                    ListTile(
                      leading: const Icon(Icons.send, color: Colors.white70),
                      title: const Text('Movies Unloaded Network'),
                      subtitle: const Text('t.me/movies_unloaded_network'),
                      onTap: () =>
                          _openLink('https://t.me/movies_unloaded_network'),
                    ),
                    ListTile(
                      leading: const Icon(
                        Icons.smart_toy,
                        color: Colors.white70,
                      ),
                      title: const Text('Movie Bot'),
                      subtitle: const Text('@Movies_desire_bot'),
                      onTap: () => _openLink('https://t.me/Movies_desire_bot'),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            FadeSlideIn(
              delayMs: 140,
              child: Glass.panel(
                padding: EdgeInsets.zero,
                child: ListTile(
                  leading: const Icon(
                    Icons.bug_report_outlined,
                    color: Colors.white70,
                  ),
                  title: const Text('Report a bug or suggest a feature'),
                  subtitle: const Text(
                    'Opens @movies_unloaded_bot on Telegram',
                  ),
                  trailing: const Icon(
                    Icons.open_in_new_rounded,
                    size: 18,
                    color: Colors.white38,
                  ),
                  onTap: () => _openFeedback(context),
                ),
              ),
            ),
            const SizedBox(height: 12),
            const Text(
              'Your activity stays on this device. Movie metadata '
              'comes from TMDB; playback is provided by third-party '
              'embed sources.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.white38, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }
}

class NotificationsScreen extends ConsumerStatefulWidget {
  const NotificationsScreen({super.key});

  @override
  ConsumerState<NotificationsScreen> createState() =>
      _NotificationsScreenState();
}

/// Full received-push history (newest first) + FCM status tile.
/// Every FCM message is persisted on arrival/tap/launch, so this list
/// is the complete on-device record. Pull down to refresh.
class _NotificationsScreenState extends ConsumerState<NotificationsScreen> {
  Future<List<Map<String, Object?>>>? _future;

  @override
  void initState() {
    super.initState();
    _future = ref.read(localDbProvider.future).then((db) => db.notifications());
  }

  Future<void> _refresh() async {
    setState(() {
      _future = ref
          .read(localDbProvider.future)
          .then((db) => db.notifications());
    });
    try {
      await _future;
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Glass.bgBottom,
      appBar: AppBar(
        title: const Text(
          'Notifications',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        backgroundColor: Glass.surface,
      ),
      body: Container(
        decoration: Glass.page,
        child: SafeArea(
          child: RefreshIndicator(
            onRefresh: _refresh,
            color: Glass.accent,
            child: FutureBuilder<List<Map<String, Object?>>>(
              future: _future,
              builder: (_, snap) {
                if (snap.connectionState == ConnectionState.waiting) {
                  return const Center(
                    child: CircularProgressIndicator(color: Glass.accent),
                  );
                }
                final rows = snap.data ?? [];
                return ListView.builder(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.all(12),
                  itemCount: rows.length + 2,
                  itemBuilder: (ctx, i) {
                    if (i == 0) {
                      return const Padding(
                        padding: EdgeInsets.only(bottom: 8),
                        child: _FcmStatusTile(),
                      );
                    }
                    if (rows.isEmpty) {
                      return Glass.panel(
                        radius: 16,
                        child: const ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            Icons.notifications_none,
                            color: Colors.white38,
                          ),
                          title: Text('No notifications yet'),
                          subtitle: Text(
                            'Pushes you receive land here. Pull down to refresh.',
                          ),
                        ),
                      );
                    }
                    if (i - 1 >= rows.length) {
                      return const SizedBox.shrink();
                    }
                    final r = rows[i - 1];
                    final category = '${r['category'] ?? 'push'}';
                    final isPush = category == 'push';
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Glass.panel(
                        radius: 16,
                        child: ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            isPush
                                ? Icons.notifications_active
                                : Icons.info_outline,
                            color: isPush ? Glass.accent : Colors.white54,
                          ),
                          title: Text((r['title'] ?? '') as String),
                          onTap: () {
                            final l = '${r['link'] ?? ''}';
                            if (l.isNotEmpty) {
                              // ignore: discarded_futures
                              openNotificationLink(ctx, l);
                            }
                          },
                          subtitle: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if ((r['body'] ?? '').toString().isNotEmpty)
                                Text(
                                  (r['body'] ?? '') as String,
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              const SizedBox(height: 4),
                              Text(
                                '${_timeAgo(r['created_at'])} • $category',
                                style: const TextStyle(
                                  color: Colors.white38,
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

String _timeAgo(Object? ms) {
  final t = (ms is num) ? ms.toInt() : 0;
  if (t <= 0) return 'unknown time';
  final d = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(t));
  if (d.inMinutes < 1) return 'just now';
  if (d.inHours < 1) return '${d.inMinutes}m ago';
  if (d.inDays < 1) return '${d.inHours}h ago';
  if (d.inDays < 30) return '${d.inDays}d ago';
  return '${(d.inDays / 30).floor()}mo ago';
}

/// Push-notification status: shows whether FCM is live and the device
/// token (tap to copy) for sending test messages from the Firebase
/// console. Dormant until google-services.json is configured.
class _FcmStatusTile extends StatelessWidget {
  const _FcmStatusTile();

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Map<String, String>>(
      future: FcmService.status(),
      builder: (_, snap) {
        final s = snap.data ?? const {'ready': 'off', 'token': ''};
        final on = s['ready'] == 'on';
        final token = s['token'] ?? '';
        final short = token.length > 16
            ? '${token.substring(0, 16)}…'
            : (token.isEmpty ? 'no token yet' : token);
        return Glass.panel(
          radius: 16,
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(
              on ? Icons.notifications_active : Icons.notifications_off,
              color: on ? Colors.green : Colors.white38,
            ),
            title: Text(
              on ? 'Push notifications: on' : 'Push notifications: off',
            ),
            subtitle: Text(
              on
                  ? 'Token: $short (tap to copy)'
                  : 'Add google-services.json to enable FCM',
              style: const TextStyle(color: Colors.white54, fontSize: 12),
            ),
            onTap: token.isEmpty
                ? null
                : () async {
                    await Clipboard.setData(ClipboardData(text: token));
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('FCM token copied.')),
                      );
                    }
                  },
          ),
        );
      },
    );
  }
}
