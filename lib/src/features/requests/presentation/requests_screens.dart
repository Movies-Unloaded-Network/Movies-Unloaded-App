import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:uuid/uuid.dart';
import '../../../data/local/local_database.dart';
import '../../telegram/data/telegram_auth.dart';
import '../../telegram/data/verify_api.dart';

IconData statusIcon(String s) => switch (s) {
      'available' => Icons.check_circle,
      'rejected' => Icons.cancel,
      'checking' => Icons.search,
      _ => Icons.hourglass_empty,
    };

final myRequestsProvider =
    FutureProvider<List<Map<String, Object?>>>((ref) async {
  final db = await ref.watch(localDbProvider.future);
  return db.requests();
});

/// PRD §15 flow: Search -> Can't find? -> Request -> Confirm -> Telegram Bot -> Admin.
/// Gated: requires Telegram link. Membership verified users sync to backend
/// when configured; otherwise stored locally as pending.
class RequestScreen2 extends ConsumerStatefulWidget {
  const RequestScreen2({
    super.key,
    this.title,
    this.tmdbId,
    this.mediaType = 'movie',
    this.season,
    this.episode,
  });
  final String? title;
  final int? tmdbId;
  final String mediaType;
  final int? season;
  final int? episode;

  @override
  ConsumerState<RequestScreen2> createState() => _RequestScreen2State();
}

class _RequestScreen2State extends ConsumerState<RequestScreen2> {
  late final TextEditingController _title;
  late String _type;
  bool _sending = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _title = TextEditingController(text: widget.title ?? '');
    _type = widget.mediaType;
  }

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final t = _title.text.trim();
    if (t.isEmpty) {
      setState(() => _error = 'Enter a title.');
      return;
    }
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      final db = await ref.read(localDbProvider.future);
      final idAsync = ref.read(telegramIdentityProvider);
      final identity = idAsync.maybeWhen(data: (v) => v, orElse: () => null);
      if (identity == null) {
        setState(() => _error = 'Login with Telegram first.');
        return;
      }
      final requestId = const Uuid().v4().substring(0, 8).toUpperCase();
      final payload = {
        'requestId': requestId,
        'title': t,
        'tmdbId': widget.tmdbId,
        'mediaType': _type,
        'season': widget.season,
        'episode': widget.episode,
        'telegramUserId': identity.telegramUserId,
        'timestamp': DateTime.now().toIso8601String(),
      };
      String status = 'pending';
      var synced = false;
      try {
        final api = ref.read(verifyApiProvider);
        final res = await api.submitRequest(payload);
        status = '${res['status'] ?? 'pending'}';
        synced = true;
      } on VerifyNotConfigured {
        status = 'pending';
      }
      await db.upsertRequest(
        requestId: requestId,
        title: t,
        mediaType: _type,
        tmdbId: widget.tmdbId,
        season: widget.season,
        episode: widget.episode,
        telegramUserId: identity.telegramUserId,
        status: status,
      );
      if (!mounted) return;
      ref.invalidate(myRequestsProvider);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(synced
              ? 'Request #$requestId sent.'
              : 'Request #$requestId saved locally (pending).')));
      context.go('/my-requests');
    } catch (e) {
      setState(() => _error = 'Submit failed: $e');
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final idAsync = ref.watch(telegramIdentityProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Request movie/series')),
      body: idAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('Something went wrong. Please reopen this screen.')),
        data: (identity) {
          if (identity == null) {
            return Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                children: [
                  const Text('Telegram login required for requests.'),
                  const SizedBox(height: 12),
                  FilledButton(
                    onPressed: () => context.go('/telegram-login'),
                    child: const Text('Login with Telegram'),
                  ),
                ],
              ),
            );
          }
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              TextField(
                controller: _title,
                decoration: const InputDecoration(
                    labelText: 'Title', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 12),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'movie', label: Text('Movie')),
                  ButtonSegment(value: 'tv', label: Text('TV')),
                ],
                selected: {_type},
                onSelectionChanged: (s) => setState(() => _type = s.first),
              ),
              if (widget.tmdbId != null) ...[
                const SizedBox(height: 8),
                Text('TMDB ID: ${widget.tmdbId}'
                    '${widget.season != null ? ' • S${widget.season}E${widget.episode}' : ''}'),
              ],
              const SizedBox(height: 8),
              Text('Requesting as ${identity.telegramUserId}',
                  style: const TextStyle(fontSize: 12)),
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(_error!, style: const TextStyle(color: Colors.red)),
              ],
              const SizedBox(height: 12),
              FilledButton(
                onPressed: _sending ? null : _submit,
                child: Text(_sending ? 'Sending…' : 'Confirm request'),
              ),
            ],
          );
        },
      ),
    );
  }
}

class MyRequestsScreen extends ConsumerWidget {
  const MyRequestsScreen({super.key});

  Future<void> _refreshStatus(WidgetRef ref) async {
    final api = ref.read(verifyApiProvider);
    if (!api.configured) return;
    final db = await ref.read(localDbProvider.future);
    final rows = await db.requests();
    for (final r in rows) {
      final rid = '${r['request_id']}';
      final cur = '${r['status']}';
      if (cur == 'available' || cur == 'rejected') continue;
      try {
        final latest = await api.fetchRequestStatus(rid);
        if (latest != null && latest != cur) {
          await db.updateRequestStatus(rid, latest);
          await db.addNotification(
            title: 'Request #$rid: $latest',
            body: '${r['title']} is now $latest.',
            category: 'requests',
          );
        }
      } catch (_) {
        // Keep last known status locally on failure.
      }
    }
    ref.invalidate(myRequestsProvider);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final v = ref.watch(myRequestsProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('My Requests'),
        actions: [
          IconButton(
            tooltip: 'Refresh status',
            icon: const Icon(Icons.refresh),
            onPressed: () => _refreshStatus(ref),
          ),
        ],
      ),
      body: v.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('Something went wrong. Please reopen this screen.')),
        data: (rows) {
          if (rows.isEmpty) {
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('No requests yet.'),
                  const SizedBox(height: 8),
                  FilledButton(
                    onPressed: () => context.go('/request'),
                    child: const Text('New request'),
                  ),
                ],
              ),
            );
          }
          return RefreshIndicator(
            onRefresh: () => _refreshStatus(ref),
            child: ListView.builder(
              itemCount: rows.length,
              itemBuilder: (_, i) {
                final r = rows[i];
                final status = '${r['status']}';
                return ListTile(
                  leading: Icon(statusIcon(status),
                      semanticLabel: 'Status $status'),
                  title: Text('#${r['request_id']} ${r['title']}'),
                  subtitle: Text(
                      'Status: $status${r['season'] != null && (r['season'] as int?) != null ? ' • S${r['season']}E${r['episode']}' : ''}'),
                );
              },
            ),
          );
        },
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: () => context.go('/request'),
        child: const Icon(Icons.add),
      ),
    );
  }
}
