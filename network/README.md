# Movies Unloaded Network — hub site (Cloudflare Pages)

Separate Pages project from the app landing page (that one lives in `site/`).

## Deploy
1. Pages → Create → **Upload assets** (or Connect to Git with output dir `network`)
2. Drag-drop the contents of `network/` (or set output directory to `network`)
3. Suggested name: `movies-unloaded-network` → `https://movies-unloaded-network.pages.dev`

## Notes
- Phone screenshots hotlink `https://movies-unloaded-app.pages.dev/screenshots/*`
  (no duplication). If the app site moves, update the `img src` URLs in `index.html`.
- Cross-link: the app site should link back here (footer/network row) when ready.

## Live member counts (Telegram)
Browsers can't query Telegram member counts directly (needs a bot token,
which must stay server-side). Stars are already live via GitHub's public API.
To light up the per-channel member numbers:
1. Workers → Create Worker, paste:
```js
export default {
  async fetch(req, env) {
    const TOKEN = env.BOT_TOKEN; // wrangler secret, never in code
    const chats = ['movies_unloaded_network', 'Movies_unloaded2',
      'Diverse_motion', 'Movies_Request_02'];
    const out = {};
    for (const c of chats) {
      const r = await fetch(
        `https://api.telegram.org/bot${TOKEN}/getChatMemberCount?chat_id=@${c}`);
      const j = await r.json().catch(() => null);
      if (j && j.ok) out[c] = j.result;
    }
    return new Response(JSON.stringify(out), { headers: {
      'Content-Type': 'application/json',
      'Access-Control-Allow-Origin': '*',
      'Cache-Control': 'public, max-age=600' } });
  }
};
```
2. `wrangler secret put BOT_TOKEN` (token of any admin bot in those chats)
3. Paste the worker URL as `TG_COUNTS_URL` in `app.js`, redeploy.
