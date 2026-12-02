import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/config/app_config.dart';
import 'telegram_auth.dart';

/// Minimal backend client (controlled env YOU operate).
/// The app never holds the bot token; this API does (server-side).
///
/// Expected endpoints (see server/telegram-bot/README.md):
///  GET  {base}/link/{code}            -> { telegramUserId, username?, firstName? } or 404
///  GET  {base}/verify?userId=...      -> { member: bool }
///  POST {base}/requests               -> { requestId, status }
///  GET  {base}/requests/{id}          -> { status }
class VerifyApi {
  VerifyApi(this._dio);
  final Dio _dio;

  bool get configured => AppConfig.hasVerifyBackend;

  void _requireConfigured() {
    if (!configured) {
      throw const VerifyNotConfigured();
    }
  }

  Future<Map<String, dynamic>?> pollLink(String code) async {
    _requireConfigured();
    try {
      final res = await _dio.get('/link/$code');
      return res.data as Map<String, dynamic>;
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) return null;
      rethrow;
    }
  }

  /// Returns true/false ONLY when backend confirms. Never trust client input.
  Future<bool> checkMembership(String telegramUserId) async {
    _requireConfigured();
    final res = await _dio.get(
      '/verify',
      queryParameters: {'userId': telegramUserId},
    );
    final data = res.data as Map<String, dynamic>;
    return (data['member'] ?? false) as bool;
  }

  Future<Map<String, dynamic>> submitRequest(
      Map<String, dynamic> payload) async {
    _requireConfigured();
    final res = await _dio.post('/requests', data: payload);
    return res.data as Map<String, dynamic>;
  }

  Future<String?> fetchRequestStatus(String requestId) async {
    _requireConfigured();
    try {
      final res = await _dio.get('/requests/$requestId');
      final data = res.data as Map<String, dynamic>;
      return data['status'] as String?;
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) return null;
      rethrow;
    }
  }
}

class VerifyNotConfigured implements Exception {
  const VerifyNotConfigured();
  @override
  String toString() =>
      'Verification backend not configured. Set VERIFY_API_BASE via --dart-define.';
}

final verifyApiProvider = Provider<VerifyApi>((ref) {
  final dio = Dio(
    BaseOptions(
      baseUrl: AppConfig.verifyApiBase,
      connectTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 15),
      headers: {'Accept': 'application/json'},
    ),
  );
  return VerifyApi(dio);
});

/// Cached membership state. `source` is 'backend' or 'none'.
/// IMPORTANT: verified=true is only ever set from backend response.
class MemberState {
  const MemberState({
    required this.verified,
    required this.source,
    this.checkedAt,
  });
  final bool verified;
  final String source;
  final DateTime? checkedAt;
}

final memberStateProvider =
    StateNotifierProvider<MemberNotifier, AsyncValue<MemberState>>(
        (ref) => MemberNotifier(ref));

class MemberNotifier extends StateNotifier<AsyncValue<MemberState>> {
  MemberNotifier(this._ref)
      : super(const AsyncValue.data(
            MemberState(verified: false, source: 'none')));
  final Ref _ref;

  Future<void> check() async {
    state = const AsyncValue.loading();
    try {
      final api = _ref.read(verifyApiProvider);
      final idAsync = _ref.read(telegramIdentityProvider);
      final identity = idAsync.maybeWhen(data: (v) => v, orElse: () => null);
      if (identity == null) {
        state = const AsyncValue.data(
            MemberState(verified: false, source: 'none'));
        return;
      }
      final member = await api.checkMembership(identity.telegramUserId);
      await _ref
          .read(telegramAuthStoreProvider)
          .saveMemberCache(verified: member, source: 'backend');
      state = AsyncValue.data(MemberState(
          verified: member, source: 'backend', checkedAt: DateTime.now()));
    } on VerifyNotConfigured catch (e, st) {
      state = AsyncValue.error(e, st);
    } catch (e, st) {
      state = AsyncValue.error(e, st);
    }
  }

  void setNotConfigured() {
    state = const AsyncValue.data(
        MemberState(verified: false, source: 'none'));
  }
}
