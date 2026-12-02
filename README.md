<div align="center">

[![Typing SVG](https://readme-typing-svg.herokuapp.com?font=Fira+Code&weight=700&size=28&duration=2500&pause=800&color=FF6B00&center=true&vCenter=true&width=560&lines=Movies+Unloaded;Your+cinema+in+your+pocket)](https://movies-unloaded-app.pages.dev/)

[![Version](https://img.shields.io/badge/version-2.1.0-FF6B00?style=for-the-badge)](https://github.com/Movies-Unloaded-Network/Movies-Unloaded-App/releases/tag/v2.1.0)
[![Platform](https://img.shields.io/badge/platform-Android_8.0%2B-3DDC84?style=for-the-badge&logo=android&logoColor=white)](https://github.com/Movies-Unloaded-Network/Movies-Unloaded-App/releases)
[![Stars](https://img.shields.io/github/stars/Movies-Unloaded-Network/Movies-Unloaded-App?style=for-the-badge&logo=github&color=FFB300)](https://github.com/Movies-Unloaded-Network/Movies-Unloaded-App/stargazers)
[![Downloads](https://img.shields.io/github/downloads/Movies-Unloaded-Network/Movies-Unloaded-App/total?style=for-the-badge&color=0096FF)](https://github.com/Movies-Unloaded-Network/Movies-Unloaded-App/releases)

<br />

[![Download APK](https://img.shields.io/badge/Download_APK-v2.1.0_(112.9_MB)-E50914?style=for-the-badge)](https://github.com/Movies-Unloaded-Network/Movies-Unloaded-App/releases/download/v2.1.0/movies-unloaded-v2.1.0-universal.apk)
[![Join Telegram](https://img.shields.io/badge/Join-Telegram_Channel-229ED9?style=for-the-badge&logo=telegram&logoColor=white)](https://t.me/movies_unloaded_network)
[![Movie Bot](https://img.shields.io/badge/Movie-Bot-229ED9?style=for-the-badge&logo=telegram&logoColor=white)](https://t.me/Movies_desire_bot)

</div>

# Movies Unloaded

Local-first Android app to browse movies & TV shows — your cinema in your pocket.

**Site:** https://movies-unloaded-app.pages.dev/
**Channel:** https://t.me/movies_unloaded_network
**Movie Bot:** https://t.me/Movies_desire_bot

## About

Movies Unloaded is an OTT-style app built around one promise: **your data stays
on your device**. Watchlist, favorites, history, continue-watching progress
and your taste profile live only on your phone — no account, no sign-up,
nothing personal ever uploaded.

## Features

- Browse, search and rich details for movies and series (typos are forgiven)
- Watchlist, favorites, history and per-episode continue-watching
- On-device taste recommendations with match scores and signal captions
- Multi-server playback with automatic failover
- Live TV with channel guide and playback
- Auto Play Next, Up Next rails and season/episode picker for series
- Multi-video ZIP downloads with per-episode entries and offline playback
- Push alerts for new releases with tap-to-open links + in-app history
- Missing-title requests straight from search via Telegram
- In-app updates from your Profile: the right APK is picked, downloaded and
  installed for you; an already downloaded update is reused
- Anonymous analytics only — no tracking, no ads

## What's new in v2.1.0

- **In-app updates** — check for the latest version from Profile, download the
  right APK for your phone, and install it without leaving the app.
- **Search that forgives typos** — close misspellings like "Meistro in Blue"
  now find the right title.
- **Cleaner search history** — only searches you actually open are saved, not
  every letter you type.
- **More download links work** — HubCloud sources that go through a "generate
  direct link" page now resolve to the real file instead of disappearing from
  the list.
- **Fullscreen stays fullscreen** — tapping the screen while a video is in
  fullscreen no longer snaps the app back to portrait.

## Changelog

### v2.1.0 — 2026-11-09

- Added in-app update checks with download and install from Profile.
- Added typo-tolerant search.
- Fixed search history saving every typed prefix.
- Fixed HubCloud download links that were hidden before reaching the real file.
- Fixed fullscreen playback dropping to portrait on a screen tap.
- The About page now shows the installed version.

### v2.0.3 — 2026-10-23

- Added Live TV.
- Revamped the UI.
- Added downloads with offline playback, multi-video ZIP, and season-pack
  support.
- Fixed old bugs across playback, recommendations, downloads and notifications.
- Improved overall smoothness and speed.

### v1.0.0 — 2026-10-09

- First public release: smart recommendations with match scores, Auto Play
  Next + Up Next rails, season/episode picker, push notifications with deep
  links, and Telegram requests.

## Framework & stack

- **Flutter (Dart)** — single codebase, Material 3 UI
- **Firebase** — push messaging and analytics
- **SQLite (on-device)** — local library, history and recommendations cache
- **media_kit / libmpv + ffmpeg-kit** — playback and real file inspection
- **Cloudflare Pages** — the landing site (`site/`), mirrored by `network/`

## Download

Latest stable release: **v2.1.0**

| Build | Best for | Size |
| --- | --- | --- |
| [Universal APK](https://github.com/Movies-Unloaded-Network/Movies-Unloaded-App/releases/download/v2.1.0/movies-unloaded-v2.1.0-universal.apk) | Any ARM phone; one file for arm64 + armv7 | ~112.9 MB |
| [arm64-v8a APK](https://github.com/Movies-Unloaded-Network/Movies-Unloaded-App/releases/download/v2.1.0/movies-unloaded-v2.1.0-arm64-v8a.apk) | Most modern Android phones | ~56.4 MB |
| [armeabi-v7a APK](https://github.com/Movies-Unloaded-Network/Movies-Unloaded-App/releases/download/v2.1.0/movies-unloaded-v2.1.0-armeabi-v7a.apk) | Older 32-bit ARM phones | ~66.7 MB |

```text
1EF0ADCCAE4CBAEFAD35424D377BAD4C83A9F9A0F97EF6C596EF8883CECC043B  movies-unloaded-v2.1.0-arm64-v8a.apk
DF3389E96AA92A95F535DD1C9C33345AEED1790C7EBFC30B1F3118D06435BE06  movies-unloaded-v2.1.0-armeabi-v7a.apk
ECB28E57A9FD8B818B0BCE495AABE0A6FED2494DF3D4C1EA07494E73260ECBEF  movies-unloaded-v2.1.0-universal.apk
```

- Requires Android 8.0+ and the "Install unknown apps" permission on first
  install.
- Install only one APK. The package ID is `stream.movies.unloaded`.

## Source code

The full app source is public in this repository.

## Contact

- Network channel: https://t.me/movies_unloaded_network
- Requests: https://t.me/Movies_Request_02
- Bot: https://t.me/Movies_desire_bot

> Vibes-coded end-to-end — the whole app was built by describing ideas in plain
> words and letting AI write the code.
