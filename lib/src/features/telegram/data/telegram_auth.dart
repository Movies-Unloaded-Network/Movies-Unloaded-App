import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:uuid/uuid.dart';

/// Telegram identity stored ONLY on device (secure storage).
/// No bot tokens here. Identity alone never proves channel membership —
/// membership must be confirmed by the controlled backend (see VerifyApi).
class TelegramIdentity {
  const TelegramIdentity({
    required this.telegramUserId,
    this.username,
    this.firstName,
    required this.linkCode,
    required this.linkedAt,
    this.isVerifiedBackend = false,
  });

  final String telegramUserId;
  final String? username;
  final String? firstName;
  final String linkCode;
  final DateTime linkedAt;
  final bool isVerifiedBackend;

  Map<String, dynamic> toJson() => {
        'telegramUserId': telegramUserId,
        'username': username,
        'firstName': firstName,
        'linkCode': linkCode,
        'linkedAt': linkedAt.toIso8601String(),
        'isVerifiedBackend': isVerifiedBackend,
      };

  factory TelegramIdentity.fromJson(Map<String, dynamic> j) =>
      TelegramIdentity(
        telegramUserId: '${j['telegramUserId'] ?? ''}',
        username: j['username'] as String?,
        firstName: j['firstName'] as String?,
        linkCode: '${j['linkCode'] ?? ''}',
        linkedAt:
            DateTime.tryParse('${j['linkedAt'] ?? ''}') ?? DateTime.now(),
        isVerifiedBackend: (j['isVerifiedBackend'] ?? false) as bool,
      );
}

class TelegramAuthStore {
  TelegramAuthStore(this._storage);
  final FlutterSecureStorage _storage;
  static const _keyIdentity = 'telegram_identity_v1';
  static const _keyMemberCache = 'channel_member_cache_v1';
  // { verified: bool, at: iso, source: backend|none }

  Future<TelegramIdentity?> loadIdentity() async {
    final raw = await _storage.read(key: _keyIdentity);
    if (raw == null || raw.isEmpty) return null;
    try {
      return TelegramIdentity.fromJson(
          jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  Future<void> saveIdentity(TelegramIdentity id) =>
      _storage.write(key: _keyIdentity, value: jsonEncode(id.toJson()));

  Future<void> clearIdentity() => _storage.delete(key: _keyIdentity);

  Future<Map<String, dynamic>?> loadMemberCache() async {
    final raw = await _storage.read(key: _keyMemberCache);
    if (raw == null || raw.isEmpty) return null;
    try {
      return jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  Future<void> saveMemberCache(
      {required bool verified, required String source}) =>
      _storage.write(
        key: _keyMemberCache,
        value: jsonEncode({
          'verified': verified,
          'at': DateTime.now().toIso8601String(),
          'source': source,
        }),
      );

  Future<void> clearMemberCache() =>
      _storage.delete(key: _keyMemberCache);

  String newLinkCode() => const Uuid().v4().substring(0, 8);
}

final _storageProvider =
    Provider<FlutterSecureStorage>((_) => const FlutterSecureStorage());

final telegramAuthStoreProvider =
    Provider<TelegramAuthStore>((ref) => TelegramAuthStore(ref.watch(_storageProvider)));

/// Nullable identity; null = Guest mode.
final telegramIdentityProvider =
    StateNotifierProvider<TelegramIdentityNotifier, AsyncValue<TelegramIdentity?>>(
        (ref) => TelegramIdentityNotifier(ref));

class TelegramIdentityNotifier
    extends StateNotifier<AsyncValue<TelegramIdentity?>> {
  TelegramIdentityNotifier(this._ref)
      : super(const AsyncValue.loading()) {
    _load();
  }
  final Ref _ref;

  Future<void> _load() async {
    try {
      final id =
          await _ref.read(telegramAuthStoreProvider).loadIdentity();
      state = AsyncValue.data(id);
    } catch (e, st) {
      state = AsyncValue.error(e, st);
    }
  }

  Future<void> setIdentity(TelegramIdentity id) async {
    await _ref.read(telegramAuthStoreProvider).saveIdentity(id);
    state = AsyncValue.data(id);
  }

  Future<void> logout() async {
    final store = _ref.read(telegramAuthStoreProvider);
    await store.clearIdentity();
    await store.clearMemberCache();
    state = const AsyncValue.data(null);
  }

  Future<void> refresh() => _load();
}

final isTelegramLinkedProvider = Provider<bool>((ref) {
  return ref.watch(telegramIdentityProvider).maybeWhen(
        data: (id) => id != null,
        orElse: () => false,
      );
});
