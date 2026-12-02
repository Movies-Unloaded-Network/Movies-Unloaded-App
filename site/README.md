# Movies Unloaded — landing page (Cloudflare Pages)

Static site in this folder. No build step — upload as-is.

Current release: **v2.1.0** (universal APK, 112.9 MB).

## Deploy (2 options)

### A) Dashboard upload (fastest)
1. https://dash.cloudflare.com → Workers & Pages → Create → Pages → **Upload assets**
2. Name it `movies-unloaded-app`, drag-drop **the contents of `site/`**
3. Deploy → you get `https://movies-unloaded-app.pages.dev`

### B) Git-connected (auto-deploy on push)
1. Push this repo to GitHub (make sure `site/` is committed)
2. Pages → Create → **Connect to Git** → pick repo
3. Build settings: Framework preset **None**, Build command *(empty)*,
   Output directory **`site`**
4. Deploy. Optional: Custom domain → `watch.moviesunloaded…` etc.

## Update screenshots
Retake on-device via ADB (app must be installed):
```powershell
adb shell "am start -a android.intent.action.VIEW -d 'myapp://movie/550'; sleep 9; screencap -p /sdcard/s.png"
adb pull /sdcard/s.png site/screenshots/movie.png
```
Crop status bar (top ~85px) + nav bar (below ~2280px) before publishing.

Current set: `home`, `search`, `live-tv`, `movie`, `tv`, `player`, `downloads`,
`watchlist`, `history`, `profile`, `splash`.

## Update the APK link (GitHub Releases)
1. Upload the APK to a GitHub release, e.g. tag `v2.1.0`
2. Attach `movies-unloaded-v2.1.0-universal.apk` → **Publish release**
3. Copy the asset URL:
   `https://github.com/Movies-Unloaded-Network/Movies-Unloaded-App/releases/download/v2.1.0/movies-unloaded-v2.1.0-universal.apk`
4. Update `APK_VERSION` and the three URLs, sizes, and SHA-256 values in
   `APKS` at the top of `site/app.js`
5. Update the version, default hash, and build links in `site/index.html`
6. Redeploy `site/` to Cloudflare Pages

The main download button auto-selects `arm64-v8a` or `armeabi-v7a` when the
browser exposes the phone's architecture. If detection fails, it falls back to
the universal APK.
