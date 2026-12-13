# Draws lesson layouts dumped by LayoutDumpTests, mirroring ScoreView.
# Usage: LAYOUT_DUMP=/tmp/l swift test --filter LayoutDumpTests
#        python3 tools/render_scores.py <Bravura.otf> /tmp/l scores.html   (needs: pip install fonttools)
import json, sys, os, glob
from fontTools.ttLib import TTFont
from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.pens.transformPen import TransformPen
font = TTFont(sys.argv[1]); cmap = font.getBestCmap(); gs = font.getGlyphSet()
upm = font['head'].unitsPerEm
S = 18
def glyph(code, x, y, colour='black'):
    name = cmap.get(code)
    if not name: return ''
    k = 4 * S / upm
    pen = SVGPathPen(gs)
    gs[name].draw(TransformPen(pen, (k, 0, 0, -k, x, y)))
    return f'<path d="{pen.getCommands()}" fill="{colour}"/>'
def adv(code): return font['hmtx'][cmap[code]][0] * 4 * S / upm
A = 4
def Y(step, staff):
    bottom = (A + 4) * S if staff == 't' else (A + 13) * S
    return bottom - (step - (30 if staff == 't' else 18)) * S / 2
COL = {}
out = []
for f in sorted(glob.glob(os.path.join(sys.argv[2], '*.json'))):
    L = json.load(open(f)); W = L["width"] * S + 20
    A = L.get("above", 4); H = (A + 13 + L.get("below", 5)) * S
    o = [f'<div style="font:bold 16px sans-serif">{L["title"]}</div><svg width="{W}" height="{H}" style="background:white">']
    for st in 'tb':
        for i in range(5):
            y = Y((30 if st == 't' else 18) + 2 * i, st)
            o.append(f'<line x1="0" x2="{W}" y1="{y}" y2="{y}" stroke="black" stroke-width="1.6"/>')
    top, bot = Y(38, 't'), Y(18, 'b')
    o.append(f'<line x1="{S*.4}" x2="{S*.4}" y1="{top}" y2="{bot}" stroke="black" stroke-width="5"/>')
    o.append(glyph(0xE050, S*.4 + S*.8, Y(32, 't'))); o.append(glyph(0xE062, S*.4 + S*.8, Y(24, 'b')))
    for k in L['key']:
        o.append(glyph(0xE262 if k['acc'] == 'sharp' else 0xE260, k['x'] * S, Y(k['step'], k['s'])))
    t, b, tx = L['ts']
    for st, mid in (('t', 34), ('b', 22)):
        for n, step in ((t, mid + 2), (b, mid - 2)):
            c = 0xE080 + int(n); o.append(glyph(c, tx * S - adv(c) / 2, Y(step, st)))
    for x in L['bars']:
        o.append(f'<line x1="{x*S}" x2="{x*S}" y1="{top}" y2="{bot}" stroke="black" stroke-width="2.2"/>')
    fx = L['final'] * S
    o.append(f'<line x1="{fx-S*.55}" x2="{fx-S*.55}" y1="{top}" y2="{bot}" stroke="black" stroke-width="2.2"/>')
    o.append(f'<line x1="{fx}" x2="{fx}" y1="{top}" y2="{bot}" stroke="black" stroke-width="8"/>')
    for r in L['rests']:
        c = {'whole': 0xE4E3, 'half': 0xE4E4, 'quarter': 0xE4E5, 'eighth': 0xE4E6}[r['kind']]
        o.append(glyph(c, r['x'] * S - adv(c) / 2, Y(r['step'], r['s'])))
    left = {}
    for h in L['heads']: left[h['e']] = min(left.get(h['e'], 0), h.get('dx', 0))
    for h in L['heads']:
        c = {'whole': 0xE0A2, 'half': 0xE0A3, 'filled': 0xE0A4}[h['kind']]; w = adv(c); x = (h['x'] + h.get('dx', 0)) * S; y = Y(h['step'], h['s'])
        cl = (h['x'] + left[h['e']]) * S
        for l in h['ledgers']:
            ly = Y(l, h['s']); o.append(f'<line x1="{x-w*.8}" x2="{x+w*.8}" y1="{ly}" y2="{ly}" stroke="black" stroke-width="{S*.16}"/>')
        o.append(glyph(c, x - w / 2, y))
        if h['acc']:
            a = {'sharp': 0xE262, 'flat': 0xE260, 'natural': 0xE261}[h['acc']]
            o.append(glyph(a, cl - w / 2 - adv(a) - S * .25 - h.get('col', 0) * S * 1.1, y))
        if h['dot']:
            ds = h['step'] + 1 if h['step'] % 2 == 0 else h['step']
            o.append(f'<circle cx="{x + w/2 + S*.45}" cy="{Y(ds, h["s"])}" r="{S*.2}"/>')
    for s in L['stems']:
        x = s['x'] * S; y0 = Y(s['from'], s['s']); y1 = Y(s['to'], s['s'])
        o.append(f'<line x1="{x}" x2="{x}" y1="{y0}" y2="{y1}" stroke="black" stroke-width="{S*.12}"/>')
        if s['flags']: o.append(glyph(0xE240 if s['up'] else 0xE241, x - S * .06, y1))
    for fg in L['fingers']:
        o.append(f'<text x="{fg["x"]*S}" y="{Y(fg["step"], fg["s"])}" font-size="{S*1.25}" font-weight="bold" fill="#666" text-anchor="middle" dominant-baseline="central" font-family="sans-serif">{fg["n"]}</text>')
    o.append('</svg>')
    out.append(''.join(o))
open(sys.argv[3], 'w').write('<html><body style="margin:10px">' + '<br>'.join(out) + '</body></html>')
