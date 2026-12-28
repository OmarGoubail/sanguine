#!/usr/bin/env python3
"""Builds dist/sanguine-prototypes.html: one offline page with the prototype and the Sanguine pages inlined.

Run scripts/render.sh first. It writes the pages, notes and contents that this script reads from work/out.
"""
import base64, io, json, os
from PIL import Image, ImageOps

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, 'work', 'out')
R = os.path.join(OUT, 'r')
LEVELS = 8


def webp(im, crop_note=False):
    if crop_note:
        bb = ImageOps.invert(im).getbbox()
        if bb:
            im = im.crop((0, 0, im.width, min(im.height, bb[3] + 14)))
    im = im.point(lambda v: round(v * (LEVELS - 1) / 255) * 255 // (LEVELS - 1))
    b = io.BytesIO()
    im.save(b, 'WEBP', lossless=True, method=6)
    return 'data:image/webp;base64,' + base64.b64encode(b.getvalue()).decode(), im.size


def facts(prefix):
    rows = [l.rstrip('\n').split('\t') for l in open(prefix + '.tsv', encoding='utf-8') if l.strip()]
    out = {'pages': [], 'marker': None, 'returned': None}
    for r in rows:
        if r[0] == 'chapter':
            out['total'] = int(r[2])
        elif r[0] == 'page':
            out['pages'].append({'spine': int(r[2]), 'offset': int(r[3])})
        elif r[0] == 'marker':
            out['marker'] = {'page': int(r[1]), 'x': float(r[2]), 'baseline': float(r[3]), 'size': float(r[4]),
                             'advance': float(r[5]), 'href': r[6], 'more': r[7] == 'true'}
        elif r[0] == 'returned':
            out['returned'] = r[1] == 'true'
    return out


configs = {}
total_bytes = 0
for form, w, h in (('phone', 780, 1480), ('desk', 780, 1050)):
    for fam in ('L', 'N'):
        base = facts(f'{R}/{form}-{fam}-0')
        # Cover the passage that the smallest size shows on its first four pages.
        limit = base['pages'][4]['offset']
        for size in range(3):
            prefix = f'{R}/{form}-{fam}-{size}'
            f = facts(prefix)
            pages = []
            for i, p in enumerate(f['pages']):
                if p['spine'] == 3 and p['offset'] >= limit:
                    break
                if form == 'phone' and size == 0 and i >= 4:
                    break
                src, _ = webp(Image.open(f'{prefix}-{i}.pgm'))
                total_bytes += len(src)
                text = open(f'{prefix}-{i}.txt', encoding='utf-8').read()
                pages.append({**p, 'src': src, 'text': text})
            note_src, note_size = webp(Image.open(prefix + '-note.pgm'), crop_note=True)
            fol_src, _ = webp(Image.open(prefix + '-followed.pgm'))
            total_bytes += len(note_src) + len(fol_src)
            configs[f'{form}-{fam}-{size}'] = {
                'w': w, 'h': h, 'total': f['total'], 'pages': pages, 'marker': f['marker'], 'returned': f['returned'],
                'note': {'src': note_src, 'w': note_size[0], 'h': note_size[1],
                         'text': open(prefix + '-note.txt', encoding='utf-8').read()},
                'followed': {'src': fol_src, 'text': open(prefix + '-followed.txt', encoding='utf-8').read()},
            }

# Family swatches: the chapter heading as Sanguine drew it in each family.
swatches = {}
for fam in ('L', 'N'):
    im = Image.open(f'{R}/phone-{fam}-1-0.pgm')
    top = im.crop((0, 0, im.width, 160))
    bb = ImageOps.invert(top).getbbox()
    swatches[fam], _ = webp(top.crop((bb[0] - 6, bb[1] - 6, bb[2] + 6, bb[3] + 6)))

toc = []
for l in open(f'{R}/toc.tsv', encoding='utf-8'):
    d, spine, frag, label = l.rstrip('\n').split('\t', 3)
    toc.append({'depth': int(d), 'spine': None if spine == '-' else int(spine), 'label': label.strip()})


def cover(name):
    return 'data:image/jpeg;base64,' + base64.b64encode(open(os.path.join(OUT, f'cover-{name}.jpg'), 'rb').read()).decode()


data = {'configs': configs, 'swatches': swatches, 'toc': toc,
        'covers': {'warpeace': cover('warpeace'), 'moby': cover('moby')}}
blob = json.dumps(data, ensure_ascii=False, separators=(',', ':'))
app = open(os.path.join(ROOT, 'prototype', 'app.js'), encoding='utf-8').read()
html = open(os.path.join(ROOT, 'prototype', 'proto.html'), encoding='utf-8').read()
html = html.replace('/*APP*/', app).replace('/*DATA*/null', blob)
os.makedirs(os.path.join(ROOT, 'dist'), exist_ok=True)
out = os.path.join(ROOT, 'dist', 'sanguine-prototypes.html')
open(out, 'w', encoding='utf-8').write(html)
print(out, len(html) // 1024, 'KB;', len(configs), 'settings;', sum(len(c['pages']) for c in configs.values()), 'pages')

with open(os.path.join(ROOT, 'prototype', 'ink.html'), encoding='utf-8') as source:
    studio = source.read()
styles = html[html.index('<style>'):html.index('<style id="dirB">')]
reader = app.split('// ---------- Prototype shell ----------')[0]
with open(os.path.join(ROOT, 'dist', 'ink.html'), 'w', encoding='utf-8') as output:
    output.write(studio.replace('<!--styles-->', styles).replace('/*reader*/', reader).replace('/*data*/null', blob))
