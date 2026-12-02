# Telegram admin bot + verify API (controlled env)

Runs **outside** the APK. Holds `BOT_TOKEN` server-side only.

## Setup

```bash
cd server/telegram-bot
cp .env.example .env   # fill BOT_TOKEN, CHANNEL_ID, ADMIN_IDS
npm install
npm start
```

App build flags (public values only — no secrets):

```powershell
flutter run `
  --dart-define=TMDB_API_KEY=... `
  --dart-define=TELEGRAM_BOT_USERNAME=MyAppRequestsBot `
  --dart-define=TELEGRAM_CHANNEL=mychannel `
  --dart-define=VERIFY_API_BASE=http://YOUR_HOST:8787
```

Without `VERIFY_API_BASE` the app stays local-only: no membership claims,
requests saved as `pending` on-device.

## Security notes

- Never put `BOT_TOKEN` or admin IDs in the Flutter app / git.
- Membership (`GET /verify`) is checked server-side via `getChatMember`.
- The app stores only Telegram identity + request mirrors locally.
- Operational stats only (counts). No watch history collection.
