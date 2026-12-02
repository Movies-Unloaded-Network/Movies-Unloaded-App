import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../core/config/app_config.dart';
import '../data/telegram_auth.dart';
import '../data/verify_api.dart';

/// PRD §3 flow: Login -> Check Membership -> Member? YES continue : NO show Join.
/// Never claims membership from client info alone.
class ChannelVerifyScreen extends ConsumerStatefulWidget {
  const ChannelVerifyScreen({super.key});
  @override
  ConsumerState<ChannelVerifyScreen> createState() =>
      _ChannelVerifyScreenState();
}

class _ChannelVerifyScreenState extends ConsumerState<ChannelVerifyScreen> {
  @override
  void initState() {
    super.initState();
    // Optional periodic re-verification: auto-check once on entry if linked.
    Future.microtask(() {
      final linked = ref.read(isTelegramLinkedProvider);
      if (linked && AppConfig.hasVerifyBackend) {
        ref.read(memberStateProvider.notifier).check();
      }
    });
  }

  Future<void> _join() async {
    final url = AppConfig.telegramChannelLink();
    if (url.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Set TELEGRAM_CHANNEL via --dart-define.')));
      }
      return;
    }
    final uri = Uri.parse(url);
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  @override
  Widget build(BuildContext context) {
    final identityAsync = ref.watch(telegramIdentityProvider);
    final memberAsync = ref.watch(memberStateProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('Channel Membership')),
      body: identityAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('Something went wrong. Please reopen this screen.')),
        data: (identity) {
          if (identity == null) {
            return Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Not linked',
                      style: Theme.of(context).textTheme.headlineSmall),
                  const SizedBox(height: 8),
                  const Text('Login with Telegram first.'),
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: () => context.go('/telegram-login'),
                    child: const Text('Login with Telegram'),
                  ),
                ],
              ),
            );
          }
          return ListView(
            padding: const EdgeInsets.all(20),
            children: [
              ListTile(
                leading: const CircleAvatar(child: Icon(Icons.send)),
                title: Text(identity.username != null
                    ? '@${identity.username}'
                    : identity.telegramUserId),
                subtitle: Text(
                  identity.isVerifiedBackend
                      ? 'Linked via backend'
                      : 'Local-only link (unverified)',
                ),
              ),
              const SizedBox(height: 8),
              Text('Join our Telegram channel',
                  style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: _join,
                child: const Text('JOIN CHANNEL'),
              ),
              const SizedBox(height: 8),
              const Text('After joining:'),
              const SizedBox(height: 8),
              memberAsync.when(
                loading: () => const Center(
                    child: Padding(
                        padding: EdgeInsets.all(16),
                        child: CircularProgressIndicator())),
                error: (e, _) => Column(
                  children: [
                    Text(
                      e is VerifyNotConfigured
                          ? 'Telegram verification is temporarily unavailable (backend not configured).\nRequests stay local.'
                          : 'Verification failed: $e',
                      style: const TextStyle(color: Colors.orange),
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton(
                      onPressed: () =>
                          ref.read(memberStateProvider.notifier).check(),
                      child: const Text('RETRY'),
                    ),
                  ],
                ),
                data: (m) {
                  if (m.verified && m.source == 'backend') {
                    return Column(
                      children: [
                        const ListTile(
                          leading: Icon(Icons.verified, color: Colors.green),
                          title: Text('Already a member ✓'),
                          subtitle: Text('Verified by backend.'),
                        ),
                        FilledButton(
                          onPressed: () => context.go('/my-requests'),
                          child: const Text('Continue to Requests'),
                        ),
                      ],
                    );
                  }
                  return Column(
                    children: [
                      if (m.checkedAt != null)
                        const ListTile(
                          leading:
                              Icon(Icons.cancel, color: Colors.redAccent),
                          title: Text('Not a member yet'),
                          subtitle: Text(
                              'Join the channel above, then re-check.'),
                        ),
                      FilledButton.tonal(
                        onPressed: () =>
                            ref.read(memberStateProvider.notifier).check(),
                        child: const Text('✓ CHECK MEMBERSHIP'),
                      ),
                      if (!AppConfig.hasVerifyBackend) ...[
                        const SizedBox(height: 8),
                        const Text(
                          'Backend not configured: membership cannot be verified. '
                          'Requests will be stored locally only.',
                          style: TextStyle(fontSize: 12),
                        ),
                      ],
                    ],
                  );
                },
              ),
              const SizedBox(height: 16),
              TextButton(
                onPressed: () async {
                  await ref
                      .read(telegramIdentityProvider.notifier)
                      .logout();
                  ref.read(memberStateProvider.notifier).setNotConfigured();
                  if (context.mounted) context.go('/profile');
                },
                child: const Text('Logout Telegram'),
              ),
            ],
          );
        },
      ),
    );
  }
}
