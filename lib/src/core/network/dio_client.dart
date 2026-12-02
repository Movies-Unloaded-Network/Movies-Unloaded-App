import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../config/app_config.dart';

final dioProvider = Provider<Dio>((ref) {
  final dio = Dio(
    BaseOptions(
      baseUrl: AppConfig.tmdbBaseUrl,
      connectTimeout: const Duration(seconds: 20),
      receiveTimeout: const Duration(seconds: 30),
      headers: {'Accept': 'application/json'},
    ),
  );
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        if (AppConfig.hasTmdbKey) {
          options.queryParameters['api_key'] = AppConfig.tmdbApiKey;
        }
        options.queryParameters.putIfAbsent('language', () => 'en-US');
        return handler.next(options);
      },
      // Self-healing: transient timeouts/blips retry in place (2x
      // with 2s/4s backoff) instead of surfacing instantly. Dead
      // networks still fail fast-ish: at most ~50s of trying.
      onError: (err, handler) async {
        final retriable = err.type == DioExceptionType.connectionTimeout ||
            err.type == DioExceptionType.sendTimeout ||
            err.type == DioExceptionType.receiveTimeout ||
            err.type == DioExceptionType.unknown;
        final noRetry = err.requestOptions.extra['noRetry'] == true;
        final tries = (err.requestOptions.extra['retries'] as int?) ?? 0;
        if (!noRetry && retriable && tries < 2) {
          await Future.delayed(Duration(seconds: tries == 0 ? 2 : 4));
          err.requestOptions.extra['retries'] = tries + 1;
          try {
            final res = await dio.fetch(err.requestOptions);
            return handler.resolve(res);
          } catch (_) {
            return handler.next(err);
          }
        }
        return handler.next(err);
      },
    ),
  );
  return dio;
});
