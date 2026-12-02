// App-wide config. No secrets hardcoded.
// Provide keys via --dart-define=... (never commit real values).
class AppConfig {
  static const tmdbApiKey = String.fromEnvironment(
    'TMDB_API_KEY',
    defaultValue: '',
  );
  static const tmdbBaseUrl = 'https://api.themoviedb.org/3';
  static const tmdbImageBase = 'https://image.tmdb.org/t/p/';
  static const posterSize = 'w500';
  static const backdropSize = 'w780';

  static bool get hasTmdbKey => tmdbApiKey.isNotEmpty;

  static String posterUrl(String? path) =>
      path == null ? '' : '$tmdbImageBase$posterSize$path';
  static String backdropUrl(String? path) =>
      path == null ? '' : '$tmdbImageBase$backdropSize$path';

  // --- Phase 2: Telegram / verification (public handles only, no tokens) ---
  /// Public bot username without '@', e.g. MyAppRequestsBot.
  static const telegramBotUsername = String.fromEnvironment(
    'TELEGRAM_BOT_USERNAME',
    defaultValue: '',
  );

  /// Public channel handle without '@', e.g. mychannel.
  static const telegramChannel = String.fromEnvironment(
    'TELEGRAM_CHANNEL',
    defaultValue: '',
  );

  /// Optional minimal backend base URL you operate (controlled env).
  /// Example: https://api.example.com
  /// Empty = offline/local-only mode (no membership claims, requests stay local).
  static const verifyApiBase = String.fromEnvironment(
    'VERIFY_API_BASE',
    defaultValue: '',
  );

  static bool get hasTelegramBot => telegramBotUsername.isNotEmpty;
  static bool get hasChannel => telegramChannel.isNotEmpty;
  static bool get hasVerifyBackend => verifyApiBase.isNotEmpty;

  static String telegramBotLink([String? startParam]) => hasTelegramBot
      ? 'https://t.me/$telegramBotUsername${startParam == null || startParam.isEmpty ? '' : '?start=$startParam'}'
      : '';

  static String telegramChannelLink() =>
      hasChannel ? 'https://t.me/$telegramChannel' : '';
}
