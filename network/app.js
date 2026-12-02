// ---- Live counts ----
// GitHub stars: public API, no key needed — live on every load.
fetch('https://api.github.com/repos/Movies-Unloaded-Network/Movies-Unloaded-App')
  .then((r) => (r.ok ? r.json() : null))
  .then((j) => {
    if (!j || typeof j.stargazers_count !== 'number') return;
    document.querySelectorAll('[data-live-stars]').forEach((el) => {
      el.textContent = j.stargazers_count.toLocaleString('en-US');
    });
  })
  .catch(() => {});

// Telegram member counts need a server-side bridge — Bot API tokens
// must never ship in client JS. Deploy the worker in network/README.md,
// paste its URL below, redeploy. Slots stay hidden until then.
const TG_COUNTS_URL = '';
if (TG_COUNTS_URL) {
  fetch(TG_COUNTS_URL)
    .then((r) => (r.ok ? r.json() : null))
    .then((m) => {
      if (!m) return;
      document.querySelectorAll('[data-tg]').forEach((el) => {
        const n = m[el.dataset.tg];
        if (typeof n === 'number') {
          el.textContent = n.toLocaleString('en-US') + ' members';
        }
      });
    })
    .catch(() => {});
}

// Mobile nav
const burger = document.getElementById('burger');
const links = document.getElementById('navLinks');
if (burger && links) {
  burger.addEventListener('click', () => links.classList.toggle('open'));
  links.querySelectorAll('a').forEach((a) =>
    a.addEventListener('click', () => links.classList.remove('open')),
  );
}

// Animated counters
const counters = document.querySelectorAll('[data-count]');
const cio = new IntersectionObserver(
  (entries) => {
    entries.forEach((e) => {
      if (!e.isIntersecting) return;
      const el = e.target;
      cio.unobserve(el);
      const target = parseInt(el.dataset.count || '0', 10);
      const suffix = el.dataset.suffix || (target === 0 ? '' : '+');
      const t0 = performance.now();
      const tick = (t) => {
        const p = Math.min(1, (t - t0) / 900);
        el.textContent = Math.round(target * p) + suffix;
        if (p < 1) requestAnimationFrame(tick);
      };
      requestAnimationFrame(tick);
    });
  },
  { threshold: 0.4 },
);
counters.forEach((el) => cio.observe(el));

// Scroll reveal
const revealEls = document.querySelectorAll(
  '.brand-row, .fact, .src-card, .chan-card, .masthead',
);
revealEls.forEach((el) => el.classList.add('reveal'));
const rio = new IntersectionObserver(
  (entries) =>
    entries.forEach((e) => {
      if (e.isIntersecting) {
        e.target.classList.add('in');
        rio.unobserve(e.target);
      }
    }),
  { threshold: 0.12 },
);
revealEls.forEach((el) => rio.observe(el));

// Footer year
const year = document.getElementById('year');
if (year) year.textContent = String(new Date().getFullYear());
