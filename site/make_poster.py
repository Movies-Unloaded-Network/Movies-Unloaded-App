"""Launch poster for the Movies Unloaded app announcement.
1080x1350 (Telegram-friendly portrait). Composes brand art + logo +
feature list + links. Run: python site/make_poster.py
"""
from PIL import Image, ImageDraw, ImageFont, ImageFilter

W, H = 1080, 1350
ROOT = __file__.rsplit('site', 1)[0].rstrip('/\\') or '.'

BG = f'{ROOT}/assets/images/splash_bg.jpg'
LOGO = f'{ROOT}/android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png'
OUT = f'{ROOT}/site/launch_poster.png'

ORANGE = (255, 148, 53)
GOLD = (255, 196, 107)
WHITE = (250, 246, 239)
MUT = (184, 175, 163)


def font(name, size):
    try:
        return ImageFont.truetype(f'C:/Windows/Fonts/{name}.ttf', size)
    except OSError:
        return ImageFont.load_default()


def centered(draw, y, text, fnt, fill, tracking=0):
    if tracking:
        widths = [draw.textlength(ch, font=fnt) for ch in text]
        total = sum(widths) + tracking * (len(text) - 1)
        x = (W - total) / 2
        for ch, w in zip(text, widths):
            draw.text((x, y), ch, font=fnt, fill=fill)
            x += w + tracking
        return y + fnt.size + 8
    w = draw.textlength(text, font=fnt)
    draw.text(((W - w) / 2, y), text, font=fnt, fill=fill)
    return y + fnt.size + 8


# --- background: brand art, dimmed with bottom gradient for text legibility
bg = Image.open(BG).convert('RGB').resize((W, H), Image.LANCZOS)
dim = Image.new('L', (W, H), 0)
dd = ImageDraw.Draw(dim)
for y in range(H):
    t = y / H
    dd.line([(0, y), (W, y)], fill=int(165 + 75 * max(0.0, (t - 0.3) / 0.7)))
bg = Image.composite(
    Image.new('RGB', (W, H), (4, 4, 7)),
    bg.filter(ImageFilter.GaussianBlur(4)),
    dim.filter(ImageFilter.GaussianBlur(2)),
)

# --- logo medallion
logo = Image.open(LOGO).convert('RGBA').resize((190, 190), Image.LANCZOS)
mask = Image.new('L', (190, 190), 0)
ImageDraw.Draw(mask).rounded_rectangle([0, 0, 190, 190], 48, fill=255)
bg.paste(logo, (int((W - 190) / 2), 118), mask)

d = ImageDraw.Draw(bg)
y = 330
y = centered(d, y, 'MOVIES UNLOADED', font('arialbd', 64), WHITE, tracking=3)
y = centered(d, y + 2, 'OFFICIAL APP UPDATE  •  v2.1.0', font('arialbd', 30), GOLD, tracking=2)

# divider
y += 14
d.line([(W / 2 - 120, y), (W / 2 + 120, y)], fill=ORANGE, width=4)
y += 30

feats = [
    'Movies & Web Series with full details',
    'Live TV  •  Offline downloads',
    'Watchlist  •  Smart recommendations',
    'Multi-server HD  •  Auto Play Next',
]
f_feat = font('arial', 30)
for f in feats:
    w = d.textlength('\u2022  ' + f, font=f_feat)
    d.text(((W - w) / 2, y), '\u2022  ' + f, font=f_feat, fill=WHITE)
    y += 52

y += 26
# download pill
pill_w, pill_h = 640, 92
px, py = int((W - pill_w) / 2), int(y)
d.rounded_rectangle([px, py, px + pill_w, py + pill_h], 46, fill=ORANGE)
t = 'DOWNLOAD FREE'
f_pill = font('arialbd', 36)
tw = d.textlength(t, font=f_pill)
d.text((px + (pill_w - tw) / 2, py + 24), t, font=f_pill, fill=(20, 10, 0))
y = py + pill_h + 30

y = centered(d, y, 'movies-unloaded-app.pages.dev', font('arialbd', 32), WHITE)
y = centered(d, y + 6, 't.me/movies_unloaded_network', font('arial', 28), MUT)

bg.save(OUT)
print('saved', OUT)
