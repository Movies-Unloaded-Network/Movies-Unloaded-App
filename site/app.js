// ---- Download config: GitHub Release assets ----
// The main button auto-selects the best ARM build and falls back to universal.
const APK_VERSION = 'v2.1.0';
const RELEASE_BASE =
  'https://github.com/Movies-Unloaded-Network/Movies-Unloaded-App/releases/download/v2.1.0';
const APKS = {
  arm64: {
    label: 'arm64-v8a',
    size: '56.4 MB',
    url: `${RELEASE_BASE}/movies-unloaded-v2.1.0-arm64-v8a.apk`,
    hash: '1EF0ADCCAE4CBAEFAD35424D377BAD4C83A9F9A0F97EF6C596EF8883CECC043B',
  },
  armv7: {
    label: 'armeabi-v7a',
    size: '66.7 MB',
    url: `${RELEASE_BASE}/movies-unloaded-v2.1.0-armeabi-v7a.apk`,
    hash: 'DF3389E96AA92A95F535DD1C9C33345AEED1790C7EBFC30B1F3118D06435BE06',
  },
  universal: {
    label: 'Universal',
    size: '112.9 MB',
    url: `${RELEASE_BASE}/movies-unloaded-v2.1.0-universal.apk`,
    hash: 'ECB28E57A9FD8B818B0BCE495AABE0A6FED2494DF3D4C1EA07494E73260ECBEF',
  },
};
const apkBtn = document.getElementById('apkBtn');
const apkMeta = document.getElementById('apkMeta');
const apkDetected = document.getElementById('apkDetected');
const apkHash = document.getElementById('apkHash');
const apkHashBuild = document.getElementById('apkHashBuild');

function applyApk(key, note) {
  const apk = APKS[key] || APKS.universal;
  if (apkBtn) {
    apkBtn.href = apk.url;
    apkBtn.setAttribute('download', '');
  }
  if (apkMeta) {
    apkMeta.textContent = `${APK_VERSION} • ${apk.label} • ${apk.size} • SHA-256 verified`;
  }
  if (apkHash) apkHash.textContent = apk.hash;
  if (apkHashBuild) apkHashBuild.textContent = `(${apk.label})`;
  if (apkDetected && note) apkDetected.textContent = note;
}

function armFromPlatform() {
  const platform =
    `${navigator.userAgent || ''} ${navigator.platform || ''} ${navigator.oscpu || ''}`.toLowerCase();
  if (/\b(aarch64|arm64|arm_64)\b/.test(platform)) return 'arm64';
  if (/\b(armv7|armv7l|armeabi|arm_32)\b/.test(platform)) return 'armv7';
  return 'universal';
}

function detectArmVariant() {
  const ua = navigator.userAgent || '';
  const isAndroid =
    /Android/i.test(ua) || navigator.userAgentData?.platform === 'Android';
  if (!isAndroid) return Promise.resolve('universal');

  try {
    if (navigator.userAgentData?.getHighEntropyValues) {
      return navigator.userAgentData
        .getHighEntropyValues(['architecture', 'bitness'])
        .then(({ architecture, bitness }) => {
          const arch = String(architecture || '').toLowerCase();
          if (arch.includes('arm')) {
            if (String(bitness) === '64') return 'arm64';
            if (String(bitness) === '32') return 'armv7';
          }
          return armFromPlatform();
        })
        .catch(() => armFromPlatform());
    }
  } catch (_) {
    return Promise.resolve(armFromPlatform());
  }
  return Promise.resolve(armFromPlatform());
}

// Universal works on both ARM types; swap it as soon as the ARM type is known.
applyApk('universal', 'Detecting the best APK for your phone…');
detectArmVariant()
  .then((key) => {
    if (key === 'universal') {
      applyApk(
        'universal',
        'Couldn’t detect your ARM type — using the universal APK.',
      );
    } else {
      applyApk(key, `Detected ${APKS[key].label} — best build for your phone.`);
    }
  })
  .catch(() => {
    applyApk(
      'universal',
      'Couldn’t detect your ARM type — using the universal APK.',
    );
  });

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
  '.card, .step, .shot, .stat, .dl-card, .about-copy, .hero-copy',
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

// Screenshot lightbox
const box = document.getElementById('lightbox');
const boxImg = box ? box.querySelector('img') : null;
document.querySelectorAll('.shot img').forEach((img) => {
  img.addEventListener('click', () => {
    if (!box || !boxImg) return;
    boxImg.src = img.src;
    boxImg.alt = img.alt;
    box.classList.add('open');
    document.body.style.overflow = 'hidden';
  });
});
if (box) {
  box.addEventListener('click', () => {
    box.classList.remove('open');
    document.body.style.overflow = '';
  });
  document.addEventListener('keydown', (e) => {
    if (e.key === 'Escape') {
      box.classList.remove('open');
      document.body.style.overflow = '';
    }
  });
}

// Hero 3D tilt (desktop pointers only)
const heroPhones = document.querySelector('.hero-phones');
if (heroPhones && window.matchMedia('(pointer: fine)').matches) {
  const hero = heroPhones.closest('.hero');
  const base = hero || document;
  base.addEventListener('mousemove', (e) => {
    const r = heroPhones.getBoundingClientRect();
    const x = (e.clientX - (r.left + r.width / 2)) / r.width;
    const y = (e.clientY - (r.top + r.height / 2)) / r.height;
    heroPhones.style.transform =
      `rotateY(${x * 8}deg) rotateX(${-y * 8}deg)`;
  });
  base.addEventListener('mouseleave', () => {
    heroPhones.style.transform = '';
  });
}

// Copy APK hash (clipboard API needs HTTPS — fall back to execCommand
// for plain-HTTP/file preview contexts).
const copyBtn = document.getElementById('copyHash');
if (copyBtn) {
  copyBtn.addEventListener('click', async () => {
    const code = document.getElementById('apkHash');
    const hash = code ? code.textContent.trim() : '';
    let ok = false;
    try {
      await navigator.clipboard.writeText(hash);
      ok = true;
    } catch (_) {
      try {
        const ta = document.createElement('textarea');
        ta.value = hash;
        ta.setAttribute('readonly', '');
        ta.style.position = 'absolute';
        ta.style.left = '-9999px';
        document.body.appendChild(ta);
        ta.select();
        ok = document.execCommand('copy');
        document.body.removeChild(ta);
      } catch (_) {
        ok = false;
      }
    }
    copyBtn.textContent = ok ? 'Copied ✓' : 'Copy failed — long-press the hash';
    setTimeout(() => { copyBtn.textContent = 'Copy hash'; }, 2200);
  });
}

// Footer year
const year = document.getElementById('year');
if (year) year.textContent = String(new Date().getFullYear());
