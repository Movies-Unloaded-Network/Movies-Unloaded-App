import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../core/config/app_config.dart';
import '../data/telegram_auth.dart';
import '../data/verify_api.dart';

/// Telegram login flow (Phase 2).
/// No bot token in app. Two modes:
/// - Backend configured: link-code + poll /link/:code, then server-verified.
/// - No backend: local-only linking (username), requests stay local pending,
///   membership is NEVER claimed.
class TelegramLoginScreen extends ConsumerStatefulWidget {
  const TelegramLoginScreen({super.key});
  @override
  ConsumerState<TelegramLoginScreen> createState() =>
      _TelegramLoginScreenState();
}

class _TelegramLoginScreenState extends ConsumerState<TelegramLoginScreen> {
  String? _linkCode;
  bool _polling = false;
  String? _error;
  final _manualCtrl = TextEditingController();

  @override
  void dispose() {
    _manualCtrl.dispose();
    super.dispose();
  }

  Future<void> _startLink() async {
    final code = ref.read(telegramAuthStoreProvider).newLinkCode();
    setState(() {
      _linkCode = code;
      _error = null;
    });
    if (AppConfig.hasVerifyBackend) {
      setState(() => _polling = true);
      try {
        final api = ref.read(verifyApiProvider);
        // Poll for up to ~60s: user taps Start in Telegram, bot maps code->user.
        for (var i = 0; i < 20; i++) {
          await Future.delayed(const Duration(seconds: 3));
          if (!mounted) return;
          final linked = await api.pollLink(code);
          if (linked != null) {
            final id = TelegramIdentity(
              telegramUserId: '${linked['telegramUserId'] ?? ''}',
              username: linked['username'] as String?,
              firstName: linked['firstName'] as String?,
              linkCode: code,
              linkedAt: DateTime.now(),
              isVerifiedBackend: true,
            );
            await ref
                .read(telegramIdentityProvider.notifier)
                .setIdentity(id);
            if (mounted) context.go('/channel-verify');
            return;
          }
        }
        setState(() => _error =
            'No confirmation yet. Open Telegram, press Start, then retry.');
      } catch (e) {
        setState(() => _error = 'Linking failed: $e');
      } finally {
        if (mounted) setState(() => _polling = false);
      }
    }
  }

  Future<void> _openBot() async {
    final url = AppConfig.telegramBotLink(_linkCode);
    if (url.isEmpty) {
      setState(() => _error =
          'Set TELEGRAM_BOT_USERNAME via --dart-define to enable.');
      return;
    }
    final uri = Uri.parse(url);
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } else {
      setState(() => _error = 'Could not open Telegram.');
    }
  }

  Future<void> _saveManual() async {
    final raw = _manualCtrl.text.trim().replaceAll('@', '');
    if (raw.isEmpty) {
      setState(() => _error = 'Enter your Telegram @username.');
      return;
    }
    final code = _linkCode ??
        ref.read(telegramAuthStoreProvider).newLinkCode();
    final id = TelegramIdentity(
      telegramUserId: '@$raw',
      username: raw,
      linkCode: code,
      linkedAt: DateTime.now(),
      isVerifiedBackend: false,
    );
    await ref.read(telegramIdentityProvider.notifier).setIdentity(id);
    if (mounted) context.go('/channel-verify');
  }

  @override
  Widget build(BuildContext context) {
    final backend = AppConfig.hasVerifyBackend;
    return Scaffold(
      appBar: AppBar(title: const Text('Login with Telegram')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text('Step 1 — Link', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 8),
          Text(
            backend
                ? 'Generate a link code, open the bot, press Start. The backend maps the code to your Telegram ID.'
                : 'Backend not configured — you can still link locally, but requests stay on-device as pending and membership is not verified.',
          ),
          const SizedBox(height: 16),
          if (_linkCode != null)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  children: [
                    const Text('Your link code'),
                    SelectableText(
                      _linkCode!,
                      style: Theme.of(context).textTheme.headlineMedium,
                    ),
                  ],
                ),
              ),
            ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: _startLink,
            child: Text(_linkCode == null ? 'Generate link code' : 'Regenerate code'),
          ),
          const SizedBox(height: 8),
          FilledButton.tonal(
            onPressed: _linkCode == null ? null : _openBot,
            child: const Text('Open Telegram Bot'),
          ),
          if (_polling) ...[
            const SizedBox(height: 16),
            const LinearProgressIndicator(),
            const SizedBox(height: 8),
            const Text('Waiting for Telegram confirmation…'),
          ],
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, style: const TextStyle(color: Colors.red)),
          ],
          const Divider(height: 32),
          Text('Local-only linking (no backend)',
              style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          TextField(
            controller: _manualCtrl,
            decoration: const InputDecoration(
              labelText: 'Telegram @username',
              border: OutlineInputBorder(),
              prefixText: '@',
            ),
          ),
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: _saveManual,
            child: const Text('Save locally (unverified)'),
          ),
          const SizedBox(height: 16),
          const Text(
            'Security: the app never embeds a bot token. Membership is only '
            'trusted when the verification backend confirms it.',
            style: TextStyle(fontSize: 12),
          ),
        ],
      ),
    );
  }
}
