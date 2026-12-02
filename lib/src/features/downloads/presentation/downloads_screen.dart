import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/config/app_config.dart';
import '../../../core/haptics/app_haptics.dart';
import '../../../core/media/media_probe.dart';
import '../../../core/share/share_file.dart';
import '../../../core/storage/storage_stats.dart';
import '../../../core/theme/glass.dart';
import '../../../data/download/download_manager.dart';
import '../../../data/local/prefs.dart';

const _accent = Glass.accent;
const _green = Color(0xFF4ADE80);
const _errorRed = Color(0xFFF87171);

enum _DlFilter { all, downloading, completed, failed }

/// Offline files list — premium card layout with status filters,
/// poster art, progress and per-item actions. Tapping a finished card
/// (or Open) shows the portrait download page, which leads to the
/// local player; failed items can retry with freshly resolved links.
class DownloadsScreen extends ConsumerStatefulWidget {
  const DownloadsScreen({super.key});

  @override
  ConsumerState<DownloadsScreen> createState() => _DownloadsScreenState();
}

class _DownloadsScreenState extends ConsumerState<DownloadsScreen> {
  _DlFilter _filter = _DlFilter.all;
  bool _searchOpen = false;
  String _query = '';
  final _searchCtrl = TextEditingController();
  late final Future<StorageStats?> _storage = fetchStorageStats();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  void _toggleSearch() {
    setState(() {
      _searchOpen = !_searchOpen;
      if (!_searchOpen) {
        _query = '';
        _searchCtrl.clear();
      }
    });
  }

  List<DlItem> _filtered(List<DlItem> items) {
    List<DlItem> list;
    switch (_filter) {
      case _DlFilter.all:
        list = items;
      case _DlFilter.downloading:
        list = items
            .where(
              (i) =>
                  i.status == DlStatus.downloading ||
                  i.status == DlStatus.queued,
            )
            .toList();
      case _DlFilter.completed:
        list = items.where((i) => i.status == DlStatus.done).toList();
      case _DlFilter.failed:
        list = items
            .where(
              (i) =>
                  i.status == DlStatus.failed || i.status == DlStatus.canceled,
            )
            .toList();
    }
    final q = _query.trim().toLowerCase();
    if (q.isNotEmpty) {
      list = list
          .where(
            (i) =>
                i.filename.toLowerCase().contains(q) ||
                i.title.toLowerCase().contains(q),
          )
          .toList();
    }
    return list;
  }

  @override
  Widget build(BuildContext context) {
    final manager = ref.watch(downloadManagerProvider);
    final items = manager.items.values.toList().reversed.toList();
    final int downloading = items
        .where(
          (i) =>
              i.status == DlStatus.downloading || i.status == DlStatus.queued,
        )
        .length;
    final int completed = items.where((i) => i.status == DlStatus.done).length;
    final int failed = items
        .where(
          (i) => i.status == DlStatus.failed || i.status == DlStatus.canceled,
        )
        .length;
    final visible = _filtered(items);

    final scaffold = Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        // This screen can be a startup destination (offline launch),
        // so the back arrow falls back to Home when nothing can pop.
        leading: Builder(
          builder: (ctx) => IconButton(
            tooltip: 'Back',
            icon: const Icon(Icons.arrow_back_rounded),
            onPressed: () {
              AppHaptics.light();
              if (ctx.canPop()) {
                ctx.pop();
              } else {
                ctx.go('/home');
              }
            },
          ),
        ),
        title: _searchOpen
            ? TextField(
                controller: _searchCtrl,
                autofocus: true,
                style: const TextStyle(color: Colors.white, fontSize: 16),
                cursorColor: _accent,
                decoration: const InputDecoration(
                  hintText: 'Search downloads',
                  hintStyle: TextStyle(color: Colors.white38, fontSize: 16),
                  border: InputBorder.none,
                ),
                onChanged: (v) => setState(() => _query = v),
              )
            : const Text(
                'Downloads',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 20),
              ),
        actions: [
          if (items.isNotEmpty)
            IconButton(
              onPressed: _toggleSearch,
              tooltip: _searchOpen ? 'Close search' : 'Search',
              icon: Icon(
                _searchOpen ? Icons.close_rounded : Icons.search_rounded,
                color: Colors.white70,
              ),
            ),
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert_rounded, color: Colors.white70),
            color: const Color(0xFF1C1C22),
            onSelected: (v) {
              AppHaptics.light();
              if (v == 'settings') {
                _showSettings(items);
              } else if (v == 'clear') {
                _clearAll(items);
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(
                value: 'settings',
                child: Text(
                  'Download settings',
                  style: TextStyle(color: Colors.white),
                ),
              ),
              PopupMenuItem(
                value: 'clear',
                child: Text(
                  'Clear all downloads',
                  style: TextStyle(color: _errorRed),
                ),
              ),
            ],
          ),
        ],
      ),
      body: Container(
        decoration: Glass.page,
        child: items.isEmpty
            ? ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Glass.panel(
                    child: const Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.download_done_rounded,
                          color: Colors.white38,
                          size: 48,
                        ),
                        SizedBox(height: 12),
                        Text(
                          'No downloads yet',
                          style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w700,
                            fontSize: 16,
                          ),
                        ),
                        SizedBox(height: 6),
                        Text(
                          'Tap the download button on any title to save it for offline viewing.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: Colors.white54, fontSize: 13),
                        ),
                      ],
                    ),
                  ),
                ],
              )
            : Column(
                children: [
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
                    child: Row(
                      children: [
                        _FilterChip(
                          icon: Icons.download_rounded,
                          label: 'All',
                          count: items.length,
                          selected: _filter == _DlFilter.all,
                          onTap: () => setState(() => _filter = _DlFilter.all),
                        ),
                        const SizedBox(width: 8),
                        _FilterChip(
                          icon: Icons.downloading_rounded,
                          label: 'Downloading',
                          count: downloading,
                          selected: _filter == _DlFilter.downloading,
                          onTap: () =>
                              setState(() => _filter = _DlFilter.downloading),
                        ),
                        const SizedBox(width: 8),
                        _FilterChip(
                          icon: Icons.check_circle_rounded,
                          label: 'Completed',
                          count: completed,
                          selected: _filter == _DlFilter.completed,
                          onTap: () =>
                              setState(() => _filter = _DlFilter.completed),
                        ),
                        const SizedBox(width: 8),
                        _FilterChip(
                          icon: Icons.error_outline_rounded,
                          label: 'Failed',
                          count: failed,
                          selected: _filter == _DlFilter.failed,
                          onTap: () =>
                              setState(() => _filter = _DlFilter.failed),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: visible.isEmpty
                        ? const Center(
                            child: Text(
                              'Nothing here.',
                              style: TextStyle(
                                color: Colors.white38,
                                fontSize: 13,
                              ),
                            ),
                          )
                        : ListView.builder(
                            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                            itemCount: visible.length,
                            itemBuilder: (_, i) => _DlCard(item: visible[i]),
                          ),
                  ),
                  _bottomBar(items),
                ],
              ),
      ),
    );

    // When Downloads is the launch screen (offline start) there is no
    // route to pop, so system back should go Home instead of exiting.
    return PopScope(
      canPop: context.canPop(),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) context.go('/home');
      },
      child: scaffold,
    );
  }

  Widget _bottomBar(List<DlItem> items) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            FutureBuilder<StorageStats?>(
              future: _storage,
              builder: (_, snap) {
                final s = snap.data;
                if (s == null) return const SizedBox.shrink();
                final used = s.usedBytes;
                final frac = s.totalBytes <= 0
                    ? 0.0
                    : (used / s.totalBytes).clamp(0.0, 1.0);
                return Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Glass.panel(
                    radius: 16,
                    padding: const EdgeInsets.all(12),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () {
                        AppHaptics.light();
                        _showSettings(items);
                      },
                      child: Row(
                        children: [
                          Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.06),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: const Icon(
                              Icons.storage_rounded,
                              size: 20,
                              color: Colors.white70,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    const Expanded(
                                      child: Text(
                                        'Storage (Internal)',
                                        style: TextStyle(
                                          color: Colors.white,
                                          fontSize: 13,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                    Text(
                                      '${_fmtBytes(used)} / ${_fmtBytes(s.totalBytes)}',
                                      style: const TextStyle(
                                        color: Colors.white54,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(3),
                                  child: LinearProgressIndicator(
                                    value: frac,
                                    minHeight: 6,
                                    backgroundColor: Colors.white.withValues(
                                      alpha: 0.1,
                                    ),
                                    valueColor: const AlwaysStoppedAnimation(
                                      _accent,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
            Row(
              children: [
                Expanded(
                  child: SizedBox(
                    height: 48,
                    child: OutlinedButton.icon(
                      onPressed: () {
                        AppHaptics.light();
                        _showSettings(items);
                      },
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white,
                        backgroundColor: Colors.white.withValues(alpha: 0.05),
                        side: BorderSide(
                          color: Colors.white.withValues(alpha: 0.14),
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                        textStyle: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      icon: const Icon(Icons.settings_outlined, size: 18),
                      label: const Text('Download Settings'),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: SizedBox(
                    height: 48,
                    child: FilledButton.icon(
                      onPressed: () {
                        AppHaptics.heavy();
                        _clearAll(items);
                      },
                      style: FilledButton.styleFrom(
                        backgroundColor: _accent,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                        textStyle: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      icon: const Icon(Icons.delete_sweep_outlined, size: 18),
                      label: const Text('Clear All'),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showSettings(List<DlItem> items) async {
    final done = items.where((i) => i.status == DlStatus.done).toList();
    final total = done.fold<int>(0, (sum, i) => sum + (i.totalBytes ?? 0));
    var prefs = ref.read(prefsProvider);
    if (prefs == null) {
      try {
        prefs = Prefs(
          await ref
              .read(sharedPrefsProvider.future)
              .timeout(const Duration(seconds: 3)),
        );
      } catch (_) {
        prefs = null;
      }
    }
    if (!mounted) return;
    if (prefs == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Settings storage is unavailable. Restart the app to retry.',
          ),
        ),
      );
      return;
    }
    final p = prefs;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => StatefulBuilder(
        builder: (_, setSheetState) => Container(
          decoration: const BoxDecoration(
            color: Glass.surface,
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          ),
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  const Text(
                    'Download settings',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 12),
                  _settingRow(
                    Icons.folder_rounded,
                    'Storage location',
                    'App storage (private to this app)',
                  ),
                  const SizedBox(height: 10),
                  _settingRow(
                    Icons.sd_storage_rounded,
                    'Downloads size',
                    '${_fmtBytes(total)} • ${done.length} file${done.length == 1 ? '' : 's'}',
                  ),
                  const SizedBox(height: 10),
                  _settingRow(
                    Icons.auto_delete_rounded,
                    'Auto-delete downloads',
                    _autoDeleteLabel(p.dlAutoDeleteDays()),
                    onTap: () async {
                      AppHaptics.light();
                      final picked = await _showAutoDeletePicker(
                        p.dlAutoDeleteDays(),
                      );
                      if (picked == null) return;
                      await p.setDlAutoDeleteDays(picked);
                      await ref
                          .read(downloadManagerProvider)
                          .autoDeleteExpired(picked);
                      if (mounted) setSheetState(() {});
                    },
                  ),
                  const SizedBox(height: 10),
                  _settingRow(
                    Icons.disc_full_rounded,
                    'Delete when storage is low',
                    p.dlAutoFreeSpace()
                        ? 'On — oldest downloads go first below 2 GB free'
                        : 'Off',
                    trailing: Switch(
                      value: p.dlAutoFreeSpace(),
                      activeThumbColor: _accent,
                      inactiveThumbColor: Colors.white38,
                      inactiveTrackColor: Colors.white.withValues(alpha: 0.12),
                      onChanged: (v) async {
                        AppHaptics.light();
                        await p.setDlAutoFreeSpace(v);
                        if (v) {
                          await ref
                              .read(downloadManagerProvider)
                              .autoDeleteForLowSpace();
                        }
                        if (mounted) setSheetState(() {});
                      },
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    'Downloads play offline inside this app. Removing the app erases them.',
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.38),
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  static Widget _settingRow(
    IconData icon,
    String label,
    String value, {
    VoidCallback? onTap,
    Widget? trailing,
  }) {
    final row = Row(
      children: [
        Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(11),
          ),
          child: Icon(icon, size: 18, color: Colors.white70),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                value,
                style: const TextStyle(color: Colors.white54, fontSize: 12),
              ),
            ],
          ),
        ),
        if (trailing != null)
          trailing
        else if (onTap != null)
          Icon(
            Icons.chevron_right_rounded,
            size: 20,
            color: Colors.white.withValues(alpha: 0.38),
          ),
      ],
    );
    if (onTap == null) return row;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: row,
    );
  }

  static const _autoDeletePresets = [0, 1, 3, 7, 14, 30, 60, 90];

  static String _autoDeleteLabel(int days) {
    if (days <= 0) return 'Off — keep until deleted manually';
    if (days == 1) return 'After 1 day';
    return 'After $days days';
  }

  Future<int?> _showAutoDeletePicker(int current) async {
    const presets = _autoDeletePresets;
    final custom = current > 0 && !presets.contains(current);
    return showModalBottomSheet<int>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) {
        Widget optionTile(int d) {
          final selected = current == d;
          return InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () {
              AppHaptics.selection();
              Navigator.of(sheetCtx).pop(d);
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      d == 0
                          ? 'Off — keep until deleted manually'
                          : (d == 1 ? 'After 1 day' : 'After $d days'),
                      style: TextStyle(
                        color: selected ? _accent : Colors.white,
                        fontSize: 14,
                        fontWeight: selected
                            ? FontWeight.w700
                            : FontWeight.w500,
                      ),
                    ),
                  ),
                  if (selected)
                    const Icon(Icons.check_rounded, size: 18, color: _accent),
                ],
              ),
            ),
          );
        }

        return Container(
          decoration: const BoxDecoration(
            color: Glass.surface,
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          ),
          child: SafeArea(
            top: false,
            child: SingleChildScrollView(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Center(
                      child: Container(
                        width: 36,
                        height: 4,
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'Auto-delete downloads',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Finished downloads are removed from this device automatically once they are older than this.',
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.38),
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 10),
                    for (final d in presets) optionTile(d),
                    InkWell(
                      borderRadius: BorderRadius.circular(10),
                      onTap: () async {
                        AppHaptics.light();
                        final v = await _promptCustomAutoDeleteDays(current);
                        if (v != null && sheetCtx.mounted) {
                          Navigator.of(sheetCtx).pop(v);
                        }
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          vertical: 11,
                          horizontal: 4,
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                custom ? 'Custom · $current days' : 'Custom…',
                                style: TextStyle(
                                  color: custom ? _accent : Colors.white,
                                  fontSize: 14,
                                  fontWeight: custom
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                ),
                              ),
                            ),
                            if (custom)
                              const Icon(
                                Icons.check_rounded,
                                size: 18,
                                color: _accent,
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Future<int?> _promptCustomAutoDeleteDays(int current) async {
    final presets = _autoDeletePresets;
    final ctrl = TextEditingController(
      text: current > 0 && !presets.contains(current) ? '$current' : '',
    );
    final v = await showDialog<int>(
      context: context,
      builder: (dCtx) => AlertDialog(
        backgroundColor: Glass.surface,
        title: const Text(
          'Auto-delete after',
          style: TextStyle(color: Colors.white, fontSize: 16),
        ),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: TextInputType.number,
          style: const TextStyle(color: Colors.white),
          cursorColor: _accent,
          decoration: const InputDecoration(
            hintText: 'Days (1–365)',
            hintStyle: TextStyle(color: Colors.white38),
            suffixText: 'days',
            suffixStyle: TextStyle(color: Colors.white54),
          ),
          onSubmitted: (v) {
            final n = int.tryParse(v.trim());
            if (n != null && n >= 1 && n <= 365) {
              Navigator.of(dCtx).pop(n);
            }
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dCtx).pop(),
            child: const Text(
              'Cancel',
              style: TextStyle(color: Colors.white70),
            ),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: _accent),
            onPressed: () {
              final n = int.tryParse(ctrl.text.trim());
              if (n != null && n >= 1 && n <= 365) {
                Navigator.of(dCtx).pop(n);
              }
            },
            child: const Text('Set'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    return v;
  }

  Future<void> _clearAll(List<DlItem> items) async {
    if (items.isEmpty) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Glass.surface,
        title: const Text(
          'Clear all downloads?',
          style: TextStyle(color: Colors.white),
        ),
        content: const Text(
          'Remove all entries and delete every file from this device?',
          style: TextStyle(color: Colors.white70),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Keep files'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete all', style: TextStyle(color: _errorRed)),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final manager = ref.read(downloadManagerProvider);
    for (final id in items.map((i) => i.id).toList()) {
      manager.remove(id, true);
    }
  }
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({
    required this.icon,
    required this.label,
    required this.count,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final int count;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final fg = selected ? Colors.white : Colors.white70;
    return Material(
      color: selected ? _accent : Colors.white.withValues(alpha: 0.06),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: selected ? _accent : Colors.white.withValues(alpha: 0.08),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () {
          AppHaptics.selection();
          onTap();
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          child: Row(
            children: [
              Icon(icon, size: 15, color: fg),
              const SizedBox(width: 6),
              Text(
                '$label ($count)',
                style: TextStyle(
                  color: fg,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One download entry card: poster, title, metadata chips, progress,
/// status pill and contextual actions.
class _DlCard extends ConsumerWidget {
  const _DlCard({required this.item});
  final DlItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final manager = ref.read(downloadManagerProvider);
    final pct = (item.progress * 100).clamp(0, 100).toStringAsFixed(0);
    final chips = _chips(item);
    final rec = item.receivedBytes;
    final tot = item.totalBytes;
    final sizeLine = tot != null && tot > 0
        ? '${_fmtBytes(rec)} / ${_fmtBytes(tot)}'
        : rec > 0
        ? _fmtBytes(rec)
        : '';

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Glass.panel(
        radius: 18,
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: item.status == DlStatus.done
                  ? () {
                      AppHaptics.selection();
                      context.push(
                        '/download-details?filePath=${Uri.encodeComponent(item.filePath)}',
                      );
                    }
                  : null,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _Poster(item: item),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Text(
                                item.filename,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 13.5,
                                  height: 1.25,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            _StatusPill(
                              status: item.status,
                              extracting: item.extracting,
                            ),
                          ],
                        ),
                        if (item.title.trim().isNotEmpty) ...[
                          const SizedBox(height: 3),
                          Text(
                            item.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white54,
                              fontSize: 12,
                            ),
                          ),
                        ],
                        if (chips.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          Wrap(spacing: 6, runSpacing: 6, children: chips),
                        ],
                        if (item.status != DlStatus.done) ...[
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(3),
                                  child: LinearProgressIndicator(
                                    value: item.status == DlStatus.queued
                                        ? null
                                        : item.progress.clamp(0.0, 1.0),
                                    minHeight: 6,
                                    backgroundColor: Colors.white.withValues(
                                      alpha: 0.1,
                                    ),
                                    valueColor: const AlwaysStoppedAnimation(
                                      _accent,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                '$pct%',
                                style: const TextStyle(
                                  color: Colors.white70,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                        ],
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                sizeLine,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white54,
                                  fontSize: 11.5,
                                ),
                              ),
                            ),
                            Text(
                              _statusLine(item),
                              style: const TextStyle(
                                color: Colors.white54,
                                fontSize: 11.5,
                              ),
                            ),
                          ],
                        ),
                        if (item.status == DlStatus.failed &&
                            item.error != null) ...[
                          const SizedBox(height: 3),
                          Text(
                            item.error!,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: _errorRed,
                              fontSize: 11.5,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                if (item.status == DlStatus.done) ...[
                  Expanded(
                    child: _ActionBtn(
                      label: 'Open',
                      icon: Icons.play_circle_outline_rounded,
                      style: _ActionStyle.primary,
                      onTap: () {
                        AppHaptics.selection();
                        context.push(
                          '/download-details?filePath=${Uri.encodeComponent(item.filePath)}',
                        );
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _ActionBtn(
                      label: 'Share',
                      icon: Icons.share_rounded,
                      onTap: () async {
                        await AppHaptics.light();
                        try {
                          await shareLocalFile(
                            item.filePath,
                            text: item.filename,
                          );
                        } catch (_) {}
                      },
                    ),
                  ),
                ] else if (item.status == DlStatus.downloading ||
                    item.status == DlStatus.queued) ...[
                  Expanded(
                    child: _ActionBtn(
                      label: 'Cancel',
                      icon: Icons.close_rounded,
                      onTap: () {
                        AppHaptics.light();
                        manager.cancel(item.id);
                      },
                    ),
                  ),
                ] else ...[
                  Expanded(
                    child: _ActionBtn(
                      label: item.canResume ? 'Resume' : 'Retry',
                      icon: item.canResume
                          ? Icons.play_arrow_rounded
                          : Icons.refresh_rounded,
                      style: _ActionStyle.primary,
                      onTap: () {
                        AppHaptics.light();
                        // ignore: discarded_futures
                        manager.retry(item.id);
                      },
                    ),
                  ),
                ],
                const SizedBox(width: 8),
                Expanded(
                  child: _ActionBtn(
                    label: 'Details',
                    icon: Icons.description_outlined,
                    onTap: () {
                      AppHaptics.light();
                      _showDetails(context);
                    },
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _ActionBtn(
                    label: 'Delete',
                    icon: Icons.delete_outline_rounded,
                    style: _ActionStyle.danger,
                    onTap: () {
                      AppHaptics.heavy();
                      _confirmDelete(context, manager);
                    },
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmDelete(
    BuildContext context,
    DownloadManager manager,
  ) async {
    final del = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Glass.surface,
        title: const Text(
          'Delete download?',
          style: TextStyle(color: Colors.white),
        ),
        content: const Text(
          'Remove this entry and delete the file from this device?',
          style: TextStyle(color: Colors.white70),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Keep file'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete', style: TextStyle(color: _errorRed)),
          ),
        ],
      ),
    );
    if (del == true) {
      // ignore: discarded_futures
      manager.remove(item.id, true);
    } else if (del == false) {
      // ignore: discarded_futures
      manager.remove(item.id, false);
    }
  }

  void _showDetails(BuildContext context) {
    final completed = item.completedAt;
    String completedLabel = '—';
    String two(int n) => n.toString().padLeft(2, '0');
    if (completed != null) {
      completedLabel =
          '${two(completed.day)}/${two(completed.month)}/'
          '${completed.year} ${two(completed.hour)}:${two(completed.minute)}';
    }
    // Probe the actual file while the sheet is visible. The result is
    // cached, so opening the player afterwards does not run FFprobe again.
    final probe = item.filePath.isEmpty
        ? Future<ProbedMedia?>.value(null)
        : MediaProbe.probe(item.filePath);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => Container(
        decoration: const BoxDecoration(
          color: Glass.surface,
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  const Text(
                    'Details',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 14),
                  _detailRow('Status', _statusLine(item)),
                  _detailRow(
                    'Size',
                    item.totalBytes != null
                        ? _fmtBytes(item.totalBytes!)
                        : _fmtBytes(item.receivedBytes),
                  ),
                  _detailRow('Completed', completedLabel),
                  _detailRow(
                    'Location',
                    item.filePath.split(RegExp(r'[\\/]')).last,
                  ),
                  _mediaRows(probe),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _mediaRows(Future<ProbedMedia?> probe) {
    return FutureBuilder<ProbedMedia?>(
      future: probe,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Padding(
            padding: EdgeInsets.only(top: 4),
            child: Row(
              children: [
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white54,
                  ),
                ),
                SizedBox(width: 8),
                Text(
                  'Reading media info…',
                  style: TextStyle(color: Colors.white54, fontSize: 12),
                ),
              ],
            ),
          );
        }
        final media = snapshot.data;
        if (media == null) {
          return const Padding(
            padding: EdgeInsets.only(top: 4),
            child: Text(
              'Media info unavailable',
              style: TextStyle(color: Colors.white38, fontSize: 12),
            ),
          );
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 4),
            const Text(
              'Media info · FFprobe',
              style: TextStyle(
                color: Colors.white70,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 10),
            for (final row in media.detailsRows)
              _detailRow(row.label, row.value),
          ],
        );
      },
    );
  }

  static Widget _detailRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 90,
            child: Text(
              label,
              style: const TextStyle(color: Colors.white38, fontSize: 12.5),
            ),
          ),
          Expanded(
            child: Text(
              value,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white, fontSize: 12.5),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _chips(DlItem item) {
    final values = <String>[];
    void add(String s) {
      final v = s.trim();
      if (v.isEmpty) return;
      final lower = v.toLowerCase();
      if (values.any((e) => e.toLowerCase() == lower)) return;
      values.add(v);
    }

    // Keep the card honest: size comes from the transfer/file, and the
    // container comes from the real file extension. Codec/resolution are
    // only shown after FFprobe reads the file in Details.
    final bytes = item.totalBytes ?? 0;
    final shownBytes = bytes > 0 ? bytes : item.receivedBytes;
    if (shownBytes > 0) add(_fmtBytes(shownBytes));
    final path = item.filePath.isNotEmpty ? item.filePath : item.filename;
    final dot = path.lastIndexOf('.');
    if (dot > 0) {
      final ext = path
          .substring(dot + 1)
          .toLowerCase()
          .split(RegExp(r'[^a-z0-9]'))
          .first;
      if (const ['mp4', 'mkv', 'webm', 'mov', 'avi'].contains(ext)) {
        add(ext.toUpperCase());
      }
    }
    return values.map(_chip).toList();
  }

  static Widget _chip(String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        text,
        style: const TextStyle(
          color: Colors.white70,
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  static String _statusLine(DlItem item) {
    if (item.extracting) return 'Extracting…';
    switch (item.status) {
      case DlStatus.done:
        final c = item.completedAt;
        return c == null ? 'Completed' : 'Completed • ${_ago(c)}';
      case DlStatus.downloading:
        return '${item.speedLabel} • ETA ${item.etaLabel}';
      case DlStatus.queued:
        return 'Queued';
      case DlStatus.failed:
        return 'Failed';
      case DlStatus.canceled:
        return 'Canceled';
    }
  }
}

class _Poster extends StatelessWidget {
  const _Poster({required this.item});
  final DlItem item;

  @override
  Widget build(BuildContext context) {
    const w = 76.0;
    const h = 104.0;
    final path = item.posterPath;
    Widget child;
    if (path != null && path.isNotEmpty) {
      child = CachedNetworkImage(
        imageUrl: AppConfig.posterUrl(path),
        width: w,
        height: h,
        fit: BoxFit.cover,
        placeholder: (_, _) => _placeholder(),
        errorWidget: (_, _, _) => _placeholder(),
      );
    } else {
      child = _placeholder();
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: SizedBox(width: w, height: h, child: child),
    );
  }

  Widget _placeholder() {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF202027), Color(0xFF121216)],
        ),
      ),
      child: Icon(
        item.mediaType == 'tv' ? Icons.live_tv_rounded : Icons.movie_rounded,
        color: Colors.white24,
        size: 26,
      ),
    );
  }
}

enum _ActionStyle { normal, primary, danger }

class _ActionBtn extends StatelessWidget {
  const _ActionBtn({
    required this.label,
    required this.icon,
    required this.onTap,
    this.style = _ActionStyle.normal,
  });

  final String label;
  final IconData icon;
  final VoidCallback onTap;
  final _ActionStyle style;

  @override
  Widget build(BuildContext context) {
    late final Color bg;
    late final Color border;
    late final Color fg;
    switch (style) {
      case _ActionStyle.primary:
        bg = const Color(0xFF3A0A0E);
        border = _accent.withValues(alpha: 0.55);
        fg = const Color(0xFFF87171);
      case _ActionStyle.danger:
        bg = Colors.white.withValues(alpha: 0.05);
        border = Colors.white.withValues(alpha: 0.08);
        fg = _errorRed;
      case _ActionStyle.normal:
        bg = Colors.white.withValues(alpha: 0.06);
        border = Colors.white.withValues(alpha: 0.08);
        fg = Colors.white70;
    }
    return Material(
      color: bg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: border),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: SizedBox(
          height: 42,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 16, color: fg),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: fg,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.status, this.extracting = false});
  final DlStatus status;
  final bool extracting;

  @override
  Widget build(BuildContext context) {
    late Color c;
    late String label;
    late Widget icon;
    switch (status) {
      case DlStatus.done:
        c = _green;
        label = 'Done';
        icon = Icon(Icons.check_circle_rounded, size: 13, color: c);
      case DlStatus.downloading:
        c = _accent;
        label = 'Downloading';
        icon = const SizedBox(
          width: 11,
          height: 11,
          child: CircularProgressIndicator(strokeWidth: 1.6, color: _accent),
        );
      case DlStatus.queued:
        c = Colors.white54;
        label = 'Queued';
        icon = Icon(Icons.schedule_rounded, size: 13, color: c);
      case DlStatus.failed:
        c = _errorRed;
        label = 'Failed';
        icon = Icon(Icons.error_outline_rounded, size: 13, color: c);
      case DlStatus.canceled:
        c = Colors.white38;
        label = 'Canceled';
        icon = Icon(Icons.cancel_outlined, size: 13, color: c);
    }
    if (extracting) {
      c = _accent;
      label = 'Extracting';
      icon = const SizedBox(
        width: 11,
        height: 11,
        child: CircularProgressIndicator(strokeWidth: 1.6, color: _accent),
      );
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: c.withValues(alpha: 0.3)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          icon,
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              color: c,
              fontSize: 11,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

String _fmtBytes(int b) {
  const gb = 1024 * 1024 * 1024;
  const mb = 1024 * 1024;
  const kb = 1024;
  if (b >= gb) return '${(b / gb).toStringAsFixed(2)} GB';
  if (b >= mb) return '${(b / mb).toStringAsFixed(2)} MB';
  if (b >= kb) return '${(b / kb).toStringAsFixed(0)} KB';
  return '$b B';
}

String _ago(DateTime t) {
  final diff = DateTime.now().difference(t);
  if (diff.inMinutes < 1) return 'just now';
  if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
  if (diff.inHours < 24) return '${diff.inHours}h ago';
  return '${diff.inDays}d ago';
}
