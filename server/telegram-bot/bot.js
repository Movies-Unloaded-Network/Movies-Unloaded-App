// Controlled-env service: Telegram admin bot + minimal app-facing API.
// Run ONLY on infra you control (VPS/local). BOT_TOKEN stays here.
//
// Endpoints used by the Flutter app (no auth, operational only):
//   GET  /link/:code          -> linked telegram identity or 404
//   GET  /verify?userId=...   -> { member: bool }  (server-checked via getChatMember)
//   POST /requests            -> create request, notifies admins
//   GET  /requests/:id        -> { status }
//
// Admin surface = Telegram bot commands (admin IDs only):
//   /start [code]  /requests  /pending  /users  /notify  /stats
//   /broadcast <text>  /approve ID  /reject ID  /status ID
//
// Operational store only (requests + link codes). No watch history,
// no favorites, no playback positions are ever collected.

import 'node:fs';
import express from 'express';
import TelegramBot from 'node-telegram-bot-api';
import Database from 'better-sqlite3';

const BOT_TOKEN = process.env.BOT_TOKEN ?? '';
const CHANNEL = process.env.CHANNEL_ID ?? '';
const ADMIN_IDS = (process.env.ADMIN_IDS ?? '')
  .split(',')
  .map((s) => s.trim())
  .filter(Boolean);
const PORT = Number(process.env.PORT ?? 8787);

if (!BOT_TOKEN) {
  console.error('Missing BOT_TOKEN env. Copy .env.example to .env.');
  process.exit(1);
}

const db = new Database('bot.db');
db.exec(`
CREATE TABLE IF NOT EXISTS links(code TEXT PRIMARY KEY, telegram_id TEXT NOT NULL, username TEXT, first_name TEXT, created_at INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS requests(request_id TEXT PRIMARY KEY, title TEXT NOT NULL, media_type TEXT NOT NULL, tmdb_id INTEGER, season INTEGER, episode INTEGER, telegram_id TEXT NOT NULL, status TEXT NOT NULL DEFAULT 'pending', created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL);
`);

const bot = new TelegramBot(BOT_TOKEN, { polling: true });
const app = express();
app.use(express.json());

const isAdmin = (id) => ADMIN_IDS.includes(String(id));
const now = () => Date.now();

// ---- App API ----
app.get('/link/:code', (req, res) => {
  const row = db
    .prepare('SELECT telegram_id, username, first_name FROM links WHERE code=?')
    .get(req.params.code);
  if (!row) return res.status(404).json({ error: 'not_found' });
  res.json({
    telegramUserId: row.telegram_id,
    username: row.username ?? undefined,
    firstName: row.first_name ?? undefined,
  });
});

app.get('/verify', async (req, res) => {
  const userId = String(req.query.userId ?? '');
  if (!userId) return res.status(400).json({ error: 'userId required' });
  if (!CHANNEL) return res.status(503).json({ error: 'channel not configured' });
  try {
    const m = await bot.getChatMember(CHANNEL, userId);
    const member = ['creator', 'administrator', 'member'].includes(m.status);
    res.json({ member });
  } catch (e) {
    res.status(502).json({ error: 'telegram_unavailable' });
  }
});

app.post('/requests', async (req, res) => {
  const b = req.body ?? {};
  if (!b.requestId || !b.title || !b.telegramUserId) {
    return res.status(400).json({ error: 'requestId/title/telegramUserId required' });
  }
  db.prepare(
    `INSERT INTO requests(request_id,title,media_type,tmdb_id,season,episode,telegram_id,status,created_at,updated_at)
     VALUES(?,?,?,?,?,?,?,?,?,?)
     ON CONFLICT(request_id) DO UPDATE SET status='pending', updated_at=excluded.updated_at`,
  ).run(
    b.requestId, b.title, b.mediaType ?? 'movie', b.tmdbId ?? null,
    b.season ?? null, b.episode ?? null, String(b.telegramUserId),
    'pending', now(), now(),
  );
  const text =
    `🎬 NEW REQUEST\n\nRequest: #${b.requestId}\n\nTitle: ${b.title}\nType: ${b.mediaType ?? 'movie'}\nID: ${b.tmdbId ?? '-'}\n\nUser: ${b.telegramUserId}`;
  for (const admin of ADMIN_IDS) {
    try {
      await bot.sendMessage(admin, text, {
        reply_markup: {
          inline_keyboard: [[
            { text: 'APPROVE', callback_data: `approve:${b.requestId}` },
            { text: 'REJECT', callback_data: `reject:${b.requestId}` },
            { text: 'PENDING', callback_data: `pending:${b.requestId}` },
          ]],
        },
      });
    } catch {}
  }
  res.json({ requestId: b.requestId, status: 'pending' });
});

app.get('/requests/:id', (req, res) => {
  const row = db
    .prepare('SELECT status FROM requests WHERE request_id=?')
    .get(req.params.id);
  if (!row) return res.status(404).json({ error: 'not_found' });
  res.json({ status: row.status });
});

// ---- Bot ----
bot.onText(/\/start(?:\s+(\S+))?/, async (msg, match) => {
  const code = match?.[1];
  if (code) {
    db.prepare(
      'INSERT OR REPLACE INTO links(code,telegram_id,username,first_name,created_at) VALUES(?,?,?,?,?)',
    ).run(code, String(msg.from.id), msg.from.username ?? null, msg.from.first_name ?? null, now());
    await bot.sendMessage(
      msg.chat.id,
      'Linked! Return to the app — it will confirm automatically.',
    );
  } else {
    await bot.sendMessage(msg.chat.id, 'Welcome. Open the app to get a link code, then tap Start with it.');
  }
});

function stats() {
  const total = db.prepare('SELECT COUNT(*) c FROM requests').get().c;
  const pending = db.prepare("SELECT COUNT(*) c FROM requests WHERE status='pending'").get().c;
  const approved = db.prepare("SELECT COUNT(*) c FROM requests WHERE status='available'").get().c;
  const rejected = db.prepare("SELECT COUNT(*) c FROM requests WHERE status='rejected'").get().c;
  return { total, pending, approved, rejected };
}

bot.onText(/\/stats/, async (msg) => {
  if (!isAdmin(msg.from.id)) return;
  const s = stats();
  await bot.sendMessage(
    msg.chat.id,
    `📊 Requests: total ${s.total}, pending ${s.pending}, available ${s.approved}, rejected ${s.rejected}`,
  );
});

bot.onText(/\/pending/, async (msg) => {
  if (!isAdmin(msg.from.id)) return;
  const rows = db.prepare("SELECT request_id,title FROM requests WHERE status='pending' ORDER BY created_at DESC LIMIT 20").all();
  await bot.sendMessage(msg.chat.id, rows.length ? rows.map((r) => `#${r.request_id} ${r.title}`).join('\n') : 'No pending requests.');
});

bot.onText(/\/(requests|users|notify)/, async (msg) => {
  if (!isAdmin(msg.from.id)) return;
  await bot.sendMessage(msg.chat.id, 'Use /pending, /stats, /approve ID, /reject ID, /status ID, /broadcast <text>.', {
    reply_markup: {
      keyboard: [[{ text: '🎬 Requests' }, { text: '📢 Broadcast' }], [{ text: '📊 Statistics' }, { text: '⚙️ Settings' }]],
      resize_keyboard: true,
    },
  });
});

bot.onText(/\/broadcast (.+)/, async (msg, m) => {
  if (!isAdmin(msg.from.id)) return;
  // NOTE: implement audience storage only if you add explicit opt-in.
  await bot.sendMessage(msg.chat.id, `Broadcast queued (implement subscriber list): ${m[1]}`);
});

async function setStatus(id, status, by) {
  const row = db.prepare('SELECT telegram_id,title FROM requests WHERE request_id=?').get(id);
  if (!row) return false;
  db.prepare('UPDATE requests SET status=?, updated_at=? WHERE request_id=?').run(status, now(), id);
  try {
    await bot.sendMessage(row.telegram_id, `Your request #${id} (${row.title}) is now: ${status}`);
  } catch {}
  try {
    await bot.sendMessage(by, `#${id} -> ${status}`);
  } catch {}
  return true;
}

bot.onText(/\/approve (\S+)/, async (msg, m) => {
  if (!isAdmin(msg.from.id)) return;
  const ok = await setStatus(m[1], 'available', msg.chat.id);
  if (!ok) await bot.sendMessage(msg.chat.id, 'Not found.');
});
bot.onText(/\/reject (\S+)/, async (msg, m) => {
  if (!isAdmin(msg.from.id)) return;
  const ok = await setStatus(m[1], 'rejected', msg.chat.id);
  if (!ok) await bot.sendMessage(msg.chat.id, 'Not found.');
});
bot.onText(/\/status (\S+)/, async (msg, m) => {
  if (!isAdmin(msg.from.id)) return;
  const row = db.prepare('SELECT status FROM requests WHERE request_id=?').get(m[1]);
  await bot.sendMessage(msg.chat.id, row ? `#${m[1]}: ${row.status}` : 'Not found.');
});

bot.on('callback_query', async (q) => {
  if (!isAdmin(q.from.id)) {
    await bot.answerCallbackQuery(q.id, { text: 'Admins only.' });
    return;
  }
  const [action, id] = String(q.data ?? '').split(':');
  const map = { approve: 'available', reject: 'rejected', pending: 'checking' };
  if (map[action] && id) {
    await setStatus(id, map[action], q.message.chat.id);
    await bot.answerCallbackQuery(q.id, { text: `#${id} -> ${map[action]}` });
  }
});

app.listen(PORT, () => console.log(`verify+bot API on :${PORT}`));
