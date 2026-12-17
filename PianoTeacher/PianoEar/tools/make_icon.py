import sys, math
from PIL import Image, ImageDraw, ImageFilter, ImageChops

SS = 4
S = 1024 * SS

def lerp(a, b, t): return tuple(int(a[i] + (b[i] - a[i]) * t) for i in range(3))

def vgrad(size, top, bot):
    w, h = size
    g = Image.new('RGB', (1, h))
    for y in range(h): g.putpixel((0, y), lerp(top, bot, y / (h - 1)))
    return g.resize((w, h))

def radial(size, cx, cy, r, color, alpha):
    m = Image.new('L', size, 0)
    ImageDraw.Draw(m).ellipse((cx - r, cy - r, cx + r, cy + r), fill=alpha)
    m = m.filter(ImageFilter.GaussianBlur(r * 0.5))
    return Image.new('RGB', size, color), m

class Filled:
    def __init__(self, d): self.d = d
    def __getattr__(self, name):
        f = getattr(self.d, name)
        return lambda *a, **k: f(*a, **{**k, 'fill': 255})

def paste_shape(img, shape_fn, fill_img, blur=0):
    m = Image.new('L', img.size, 0); shape_fn(Filled(ImageDraw.Draw(m)))
    if blur: m = m.filter(ImageFilter.GaussianBlur(blur))
    img.paste(fill_img, (0, 0), m)

def solid(c): return Image.new('RGB', (S, S), c)

def make(variant, out):
    bg_top, bg_bot = {
        'night': ((36, 30, 86), (92, 58, 170)),
        'sky':   ((40, 170, 210), (70, 80, 200)),
        'plum':  ((60, 24, 80), (150, 50, 120)),
    }[variant]
    img = vgrad((S, S), bg_top, bg_bot)
    c, m = radial((S, S), S * 0.5, S * 0.42, S * 0.42, (255, 214, 150), 110)
    img.paste(c, (0, 0), m)

    # --- keyboard, in perspective-free flat style, across the bottom ---
    ky0 = int(S * 0.70)
    n = 7
    margin = int(-S * 0.04)
    w = (S - 2 * margin) / n
    # shadow under keys
    paste_shape(img, lambda d: d.rectangle((0, ky0 - S * 0.01, S, S)), solid((20, 16, 40)), blur=S * 0.02)
    for i in range(n):
        x0 = margin + i * w + S * 0.006; x1 = margin + (i + 1) * w - S * 0.006
        key = vgrad((S, S), (255, 255, 255), (222, 226, 240))
        paste_shape(img, lambda d, x0=x0, x1=x1: d.rounded_rectangle((x0, ky0, x1, S + 60), radius=S * 0.025), key)
    for i in [0, 1, 3, 4, 5]:
        cx = margin + (i + 1) * w
        bk = vgrad((S, S), (60, 56, 90), (18, 16, 30))
        paste_shape(img, lambda d, cx=cx: d.rounded_rectangle((cx - w * 0.3, ky0 - 4, cx + w * 0.3, ky0 + S * 0.17), radius=S * 0.016), bk)

    # --- Pip ---
    cx, cy, r = S * 0.5, S * 0.425, S * 0.255
    # ground shadow on keys
    paste_shape(img, lambda d: d.ellipse((cx - r * 0.9, ky0 - r * 0.12, cx + r * 0.9, ky0 + r * 0.16)), solid((60, 40, 80)), blur=S * 0.02)
    # feet
    for dx in (-0.32, 0.32):
        paste_shape(img, lambda d, dx=dx: d.ellipse((cx + dx * r - r * 0.17, ky0 - r * 0.1, cx + dx * r + r * 0.17, ky0 + r * 0.06)), solid((242, 110, 50)))
    # tuft
    for ang, ln in ((-18, 0.42), (6, 0.5), (28, 0.36)):
        a = math.radians(ang)
        tx, ty = cx + math.sin(a) * r * 0.9, cy - math.cos(a) * r * 0.9
        ex, ey = cx + math.sin(a) * r * (0.9 + ln), cy - math.cos(a) * r * (0.9 + ln)
        paste_shape(img, lambda d, tx=tx, ty=ty, ex=ex, ey=ey: d.ellipse((min(tx, ex) - r * 0.09, min(ty, ey) - r * 0.02, max(tx, ex) + r * 0.09, max(ty, ey) + r * 0.08)), solid((250, 140, 46)))
    # body: radial gradient yellow->orange
    body = Image.new('RGB', (S, S), (250, 140, 46))
    for k in range(40, 0, -1):
        t = k / 40
        col = lerp((250, 130, 40), (255, 222, 120), 1 - t)
        rr = r * t
        ox, oy = cx - r * 0.25 * (1 - t), cy - r * 0.3 * (1 - t)
        ImageDraw.Draw(body).ellipse((ox - rr, oy - rr, ox + rr, oy + rr), fill=col)
    body = body.filter(ImageFilter.GaussianBlur(S * 0.01))
    paste_shape(img, lambda d: d.ellipse((cx - r, cy - r * 1.0, cx + r, cy + r * 1.02)), body)
    # wings
    for sgn in (-1, 1):
        paste_shape(img, lambda d, sgn=sgn: d.ellipse((cx + sgn * r * 0.8 - r * 0.15, cy + r * 0.1, cx + sgn * r * 0.8 + r * 0.15, cy + r * 0.55)), solid((236, 112, 36)))
    # belly
    paste_shape(img, lambda d: d.ellipse((cx - r * 0.58, cy + r * 0.12, cx + r * 0.58, cy + r * 0.98)), solid((255, 246, 222)))
    # eyes
    for sgn in (-1, 1):
        ex, ey = cx + sgn * r * 0.34, cy - r * 0.16
        paste_shape(img, lambda d, ex=ex, ey=ey: d.ellipse((ex - r * 0.2, ey - r * 0.23, ex + r * 0.2, ey + r * 0.23)), solid((255, 255, 255)))
        px, py = ex + r * 0.04, ey + r * 0.03
        paste_shape(img, lambda d, px=px, py=py: d.ellipse((px - r * 0.13, py - r * 0.15, px + r * 0.13, py + r * 0.15)), solid((30, 24, 40)))
        paste_shape(img, lambda d, px=px, py=py: d.ellipse((px + r * 0.0, py - r * 0.11, px + r * 0.08, py - r * 0.03)), solid((255, 255, 255)))
        # cheek
        paste_shape(img, lambda d, sgn=sgn: d.ellipse((cx + sgn * r * 0.55 - r * 0.12, cy + r * 0.08 - r * 0.08, cx + sgn * r * 0.55 + r * 0.12, cy + r * 0.08 + r * 0.08)), solid((255, 120, 120)), blur=S * 0.006)
    # beak (open, singing)
    bx, by = cx, cy + r * 0.12
    paste_shape(img, lambda d: d.polygon([(bx - r * 0.15, by - r * 0.05), (bx + r * 0.15, by - r * 0.05), (bx, by + r * 0.1)]), solid((240, 96, 40)))
    paste_shape(img, lambda d: d.polygon([(bx - r * 0.11, by + r * 0.03), (bx + r * 0.11, by + r * 0.03), (bx, by + r * 0.2)]), solid((214, 74, 30)))

    # --- floating notes ---
    def note(x, y, s, col, beamed=False):
        paste_shape(img, lambda d: d.ellipse((x - s * 0.55, y - s * 0.4, x + s * 0.55, y + s * 0.4)), solid(col))
        paste_shape(img, lambda d: d.rectangle((x + s * 0.38, y - s * 2.1, x + s * 0.55, y)), solid(col))
        paste_shape(img, lambda d: d.polygon([(x + s * 0.55, y - s * 2.1), (x + s * 1.25, y - s * 1.5), (x + s * 1.2, y - s * 1.15), (x + s * 0.55, y - s * 1.6)]), solid(col))
    note(S * 0.83, S * 0.30, S * 0.06, (255, 214, 102))
    note(S * 0.16, S * 0.22, S * 0.04, (255, 255, 255))

    out_img = img.resize((1024, 1024), Image.LANCZOS)
    out_img.save(out)

make(sys.argv[1], sys.argv[2])
