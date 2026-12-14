# Engraves a lesson as a printed-looking page of sheet music (with beams,
# wrapped systems, a title and finger numbers), then optionally makes it
# look like a phone photo. The pages test the iPad's own sheet-music reader
# (PhotoReader); the lesson itself is the answer key.
#
# Usage: python3 tools/engrave_page.py <Bravura.otf> <lesson.json> <out.pgm> [--photo SEED] [--png out.png]
# Needs Pillow and numpy.
import json, sys, math, random
from PIL import Image, ImageDraw, ImageFont, ImageFilter
import numpy as np

font_path, lesson_path, out_path = sys.argv[1:4]
args = sys.argv[4:]
photo_seed = int(args[args.index('--photo') + 1]) if '--photo' in args else None
png_path = args[args.index('--png') + 1] if '--png' in args else None

L = json.load(open(lesson_path))
S = 16                      # staff space in pixels
W, MARGIN = 1400, 70
music = ImageFont.truetype(font_path, 4 * S)
try:
    text_font = ImageFont.truetype('/usr/share/fonts/truetype/dejavu/DejaVuSerif-Bold.ttf', 34)
    finger_font = ImageFont.truetype('/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf', 15)
except OSError:
    text_font = finger_font = ImageFont.load_default()

num, den = L['timeSignature']
bar_beats = num * 4 / den
key = L['keySignature']
events = L['events']
hands_used = sorted({e['hand'] for e in events if e['notes']})
grand = 'left' in hands_used and 'right' in hands_used
staves = ['right', 'left'] if grand else hands_used or ['right']
clef_of = {'right': 'treble', 'left': 'bass'}
if not grand and staves == ['left']:
    clef_of['left'] = 'bass'
total_beats = max(e['beat'] + e['duration'] for e in events)
bars = max(1, math.ceil(total_beats / bar_beats - 1e-9))
BARS_PER_SYSTEM = 4 if bar_beats >= 3 else 5
systems = [list(range(i, min(bars, i + BARS_PER_SYSTEM))) for i in range(0, bars, BARS_PER_SYSTEM)]
STAFF_GAP = 10 * S          # top line to top line, grand staff
SYSTEM_GAP = (STAFF_GAP + 4 * S + 9 * S) if grand else 12 * S
H = 220 + len(systems) * SYSTEM_GAP + 60
img = Image.new('L', (W, H), 255)
d = ImageDraw.Draw(img)

LETTERS = 'CDEFGAB'
SHARP_ORDER, FLAT_ORDER = 'FCGDAEB', 'BEADGCF'
key_alter = {}
for i in range(abs(key)):
    key_alter[(SHARP_ORDER if key > 0 else FLAT_ORDER)[i]] = 1 if key > 0 else -1
SHARP_SPELL = [('C', 0), ('C', 1), ('D', 0), ('D', 1), ('E', 0), ('F', 0), ('F', 1), ('G', 0), ('G', 1), ('A', 0), ('A', 1), ('B', 0)]
FLAT_SPELL = [('C', 0), ('D', -1), ('D', 0), ('E', -1), ('E', 0), ('F', 0), ('G', -1), ('G', 0), ('A', -1), ('A', 0), ('B', -1), ('B', 0)]

def spell(midi):
    letter, alter = (FLAT_SPELL if key < 0 else SHARP_SPELL)[midi % 12]
    octave = midi // 12 - 1
    return letter, alter, octave

def step_of(letter, octave):        # diatonic steps from C0
    return octave * 7 + LETTERS.index(letter)

BOTTOM = {'treble': step_of('E', 4), 'bass': step_of('G', 2)}

def y_of(step, top, clef):
    bottom_line_y = top + 4 * S
    return bottom_line_y - (step - BOTTOM[clef]) * S / 2

def glyph(code, x, y, anchor='ls'):
    d.text((x, y), chr(code), font=music, fill=0, anchor=anchor)

def gw(code):
    b = music.getbbox(chr(code), anchor='ls')
    return b[2] - b[0]

# Title.
d.text((W / 2, 70), L['title'], font=text_font, fill=0, anchor='mm')
if 'summary' in L:
    d.text((W - MARGIN, 125), 'Arr. for the family', font=finger_font, fill=60, anchor='rm')

for si, sysbars in enumerate(systems):
    top0 = 170 + si * SYSTEM_GAP + (2 * S if not grand else 0)
    tops = {h: top0 + i * STAFF_GAP for i, h in enumerate(staves)}
    x0, x1 = MARGIN, W - MARGIN
    # Staff lines.
    for h, top in tops.items():
        for i in range(5):
            y = top + i * S
            d.line([(x0, y), (x1, y)], fill=0, width=2)
    # Brace-ish line and system barline at the left.
    d.line([(x0, tops[staves[0]]), (x0, tops[staves[-1]] + 4 * S)], fill=0, width=3)
    # Clefs, key, time.
    x = x0 + S * 0.6
    for h, top in tops.items():
        clef = clef_of[h]
        if clef == 'treble':
            glyph(0xE050, x, y_of(BOTTOM['treble'] + 2, top, clef))
        else:
            glyph(0xE062, x, y_of(BOTTOM['bass'] + 6, top, clef))
    x += 3.2 * S
    for i in range(abs(key)):
        letter = (SHARP_ORDER if key > 0 else FLAT_ORDER)[i]
        for h, top in tops.items():
            clef = clef_of[h]
            # Standard key-signature octaves.
            if key > 0:
                base = {'treble': {'F': 5, 'C': 5, 'G': 5, 'D': 5, 'A': 4, 'E': 5, 'B': 4},
                        'bass': {'F': 3, 'C': 3, 'G': 3, 'D': 3, 'A': 2, 'E': 3, 'B': 2}}[clef]
            else:
                base = {'treble': {'B': 4, 'E': 5, 'A': 4, 'D': 5, 'G': 4, 'C': 5, 'F': 4},
                        'bass': {'B': 2, 'E': 3, 'A': 2, 'D': 3, 'G': 2, 'C': 3, 'F': 2}}[clef]
            glyph(0xE262 if key > 0 else 0xE260, x, y_of(step_of(letter, base[letter]), top, clef))
        x += 1.1 * S
    if si == 0:
        x += 0.5 * S
        for h, top in tops.items():
            glyph(0xE080 + num, x, top + S)
            glyph(0xE080 + den, x, top + 3 * S)
        x += 2.5 * S
    x += 1.0 * S
    bar_w = (x1 - x) / len(sysbars)
    for bi, bar in enumerate(sysbars):
        bx0 = x + bi * bar_w
        bx1 = bx0 + bar_w
        # Bar line at the end of the bar.
        last = bar == bars - 1
        yb0, yb1 = tops[staves[0]], tops[staves[-1]] + 4 * S
        if last:
            d.line([(bx1 - 6, yb0), (bx1 - 6, yb1)], fill=0, width=2)
            d.line([(bx1 - 1, yb0), (bx1 - 1, yb1)], fill=0, width=5)
        else:
            d.line([(bx1, yb0), (bx1, yb1)], fill=0, width=2)
        def xpos(beat):
            return bx0 + 1.6 * S + (beat - bar * bar_beats) / bar_beats * (bar_w - 3 * S)
        for h in staves:
            top = tops[h]
            clef = clef_of[h]
            mine = [e for e in events if e['hand'] == h and bar * bar_beats - 1e-9 <= e['beat'] < (bar + 1) * bar_beats - 1e-9]
            mine.sort(key=lambda e: e['beat'])
            if not grand and not mine:
                continue
            accidentals = {}           # (letter, octave) -> alter shown in this bar
            stems = []                 # for beaming: (event, x_stem, tip_y, up)
            for e in mine:
                ex = xpos(e['beat'])
                dur = e['duration']
                dotted = dur in (3, 1.5, 0.75, 0.375)
                base_dur = dur / 1.5 if dotted else dur
                mid = y_of(BOTTOM[clef] + 4, top, clef)
                if not e['notes']:
                    code = {4: 0xE4E3, 2: 0xE4E4, 1: 0xE4E5, 0.5: 0xE4E6, 0.25: 0xE4E7}.get(base_dur, 0xE4E5)
                    if base_dur == 4 or (base_dur >= bar_beats):
                        glyph(0xE4E3, (bx0 + bx1) / 2 - gw(0xE4E3) / 2, top + S)
                    elif base_dur == 2:
                        glyph(0xE4E4, ex, top + 2 * S)
                    else:
                        glyph(code, ex, mid)
                    if dotted:
                        d.ellipse([ex + gw(code) + 4, top + 1.5 * S - 3, ex + gw(code) + 10, top + 1.5 * S + 3], fill=0)
                    continue
                heads = []
                for m in e['notes']:
                    letter, alter, octave = spell(m)
                    st = step_of(letter, octave)
                    heads.append((st, letter, alter, octave))
                heads.sort()
                head_code = 0xE0A2 if base_dur >= 4 else (0xE0A3 if base_dur >= 2 else 0xE0A4)
                hw = gw(head_code)
                avg = sum(h_[0] for h_ in heads) / len(heads)
                up = avg < BOTTOM[clef] + 4
                prev = None
                for idx, (st, letter, alter, octave) in enumerate(heads):
                    hy = y_of(st, top, clef)
                    # Seconds in a chord sit on the other side of the stem.
                    shift = 0
                    if prev is not None and st - prev == 1:
                        shift = hw if up else -hw
                        prev = None
                    else:
                        prev = st
                    glyph(head_code, ex + shift, hy)
                    # Ledger lines.
                    rel = st - BOTTOM[clef]
                    for lr in range(-2, rel - 1, -2) if rel <= -2 else []:
                        ly = y_of(BOTTOM[clef] + lr, top, clef)
                        d.line([(ex + shift - 5, ly), (ex + shift + hw + 5, ly)], fill=0, width=2)
                    for lr in range(10, rel + 1, 2) if rel >= 10 else []:
                        ly = y_of(BOTTOM[clef] + lr, top, clef)
                        d.line([(ex + shift - 5, ly), (ex + shift + hw + 5, ly)], fill=0, width=2)
                    # Accidentals against the key and earlier notes in the bar.
                    expected = accidentals.get((letter, octave), key_alter.get(letter, 0))
                    if alter != expected:
                        code = {1: 0xE262, -1: 0xE260, 0: 0xE261}[alter]
                        glyph(code, ex - gw(code) - 4 - (idx % 2) * 10, hy)
                        accidentals[(letter, octave)] = alter
                    if dotted:
                        dy = hy if rel % 2 else hy - S / 2
                        d.ellipse([ex + hw + 5, dy - 3, ex + hw + 11, dy + 3], fill=0)
                # Fingers.
                if e.get('fingers'):
                    for k, f in enumerate(sorted(zip(e['notes'], e['fingers']))[::-1] if h == 'right' else sorted(zip(e['notes'], e['fingers']))):
                        fy = (top - 1.2 * S - k * 15) if h == 'right' else (top + 5.4 * S + k * 15)
                        d.text((ex + hw / 2, fy), str(f[1]), font=finger_font, fill=0, anchor='mm')
                if base_dur >= 4:
                    continue
                sx = ex + hw - 1 if up else ex + 1
                lo, hi = y_of(heads[0][0], top, clef), y_of(heads[-1][0], top, clef)
                tip = (hi - 3.5 * S) if up else (lo + 3.5 * S)
                stems.append({'e': e, 'x': sx, 'tip': tip, 'base': lo if up else hi, 'up': up, 'dur': base_dur})
            # Beam eighths and sixteenths in the same beat; flag the rest.
            i = 0
            while i < len(stems):
                s = stems[i]
                if s['dur'] >= 1:
                    d.line([(s['x'], s['base']), (s['x'], s['tip'])], fill=0, width=2)
                    i += 1
                    continue
                beat_no = math.floor(s['e']['beat'] + 1e-9)
                group = [s]
                j = i + 1
                while j < len(stems) and stems[j]['dur'] < 1 and math.floor(stems[j]['e']['beat'] + 1e-9) == beat_no \
                        and abs(stems[j]['e']['beat'] - (group[-1]['e']['beat'] + group[-1]['e']['duration'])) < 1e-9:
                    group.append(stems[j]); j += 1
                if len(group) == 1:
                    d.line([(s['x'], s['base']), (s['x'], s['tip'])], fill=0, width=2)
                    code = (0xE240 if s['up'] else 0xE241) if s['dur'] >= 0.5 else (0xE242 if s['up'] else 0xE243)
                    glyph(code, s['x'] - 1, s['tip'])
                else:
                    up = sum(1 for g in group if g['up']) * 2 >= len(group)
                    for g in group:   # re-stem in one direction
                        g['x'] = g['x'] if g['up'] == up else (g['x'] - (gw(0xE0A4) - 2) if g['up'] else g['x'] + gw(0xE0A4) - 2)
                    tipy = min(g['tip'] if g['up'] else g['base'] - 3.5 * S for g in group) if up \
                        else max(g['tip'] if not g['up'] else g['base'] + 3.5 * S for g in group)
                    for g in group:
                        d.line([(g['x'], g['base']), (g['x'], tipy)], fill=0, width=2)
                    bt = 0.5 * S
                    d.polygon([(group[0]['x'], tipy), (group[-1]['x'], tipy),
                               (group[-1]['x'], tipy + (bt if up else -bt)), (group[0]['x'], tipy + (bt if up else -bt))], fill=0)
                    if any(g['dur'] <= 0.25 for g in group):
                        off = 0.8 * S if up else -0.8 * S
                        d.polygon([(group[0]['x'], tipy + off), (group[-1]['x'], tipy + off),
                                   (group[-1]['x'], tipy + off + (bt if up else -bt)), (group[0]['x'], tipy + off + (bt if up else -bt))], fill=0)
                i = j

if photo_seed is not None:
    rnd = random.Random(photo_seed)
    img = img.rotate(rnd.uniform(-1.5, 1.5), resample=Image.BICUBIC, expand=False, fillcolor=255)
    img = img.filter(ImageFilter.GaussianBlur(rnd.uniform(0.6, 1.3)))
    a = np.asarray(img).astype(np.float32)
    # Uneven light: a soft shadow from one corner, and a grey cast.
    yy, xx = np.mgrid[0:a.shape[0], 0:a.shape[1]]
    cx, cy = rnd.uniform(0, a.shape[1]), rnd.uniform(0, a.shape[0])
    shade = 1 - 0.35 * np.exp(-(((xx - cx) / a.shape[1]) ** 2 + ((yy - cy) / a.shape[0]) ** 2) * 3)
    a = a * shade * rnd.uniform(0.8, 0.95) + rnd.uniform(5, 25)
    a += np.random.default_rng(photo_seed).normal(0, 7, a.shape)
    img = Image.fromarray(np.clip(a, 0, 255).astype(np.uint8))
    scale = rnd.uniform(0.75, 1.0)
    img = img.resize((int(img.width * scale), int(img.height * scale)), Image.BILINEAR)

with open(out_path, 'wb') as f:
    f.write(b'P5\n%d %d\n255\n' % img.size)
    f.write(img.tobytes())
if png_path:
    img.save(png_path)
