"""Runs the compatibility corpus against Sanguine and against the committed references.

usage: python3 -I bench/compat/check.py [--strict] [--write-baseline] [--only ID[,ID...]] [--probe PATH]

Every check runs twice: on what Sanguine draws (the probe's glyphs and page image) and on the reference, which is
Chromium's boxes and screenshot or HarfBuzz's glyphs. A check that the reference fails is a broken check, not a
finding, and makes the run fail. A check that the reference passes and Sanguine fails catches a missing feature.

Exit status: 0 when every result matches bench/compat/baseline.tsv; 1 on a regression (a baseline pass that now
fails), a broken check, a missing fixture or a probe crash. --strict also fails on any Sanguine failure.
"""
import argparse
import io
import json
import os
import re
import shutil
import statistics
import subprocess
import sys
import unicodedata

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "tools"))
import corpus  # noqa: E402

from fontTools.ttLib import TTFont  # noqa: E402

TOFU = "�"


def norm(text):
    """The form texts are compared in: compatibility forms folded, no whitespace."""
    return "".join(ch for ch in unicodedata.normalize("NFKC", text)
                   if not ch.isspace() and unicodedata.category(ch) != "Cf")


# ---------------------------------------------------------------- what an engine drew


class Item:
    __slots__ = ("ch", "x0", "x1", "yc", "size", "italic", "bold", "gid", "face", "dy", "page", "hyphen", "order", "rec", "src")

    def __init__(self, **kw):
        self.hyphen = False
        self.gid = None
        self.face = None
        self.dy = 0.0
        self.page = 0
        self.rec = None
        self.src = None
        for k, v in kw.items():
            setattr(self, k, v)


class Drawn:
    """Characters an engine drew, in the order it emitted them, with boxes in page pixels."""

    def __init__(self, items, pages=None, faces=None):
        self.items = [i for i in items]
        for n, it in enumerate(self.items):
            it.order = n
        self.pages = pages or {}  # page index -> gray image (PIL)
        self.faces = faces or {}
        self.pictures = None  # picture boxes, when the engine reports them
        self.texts = {}
        chars, owner = [], []
        for n, it in enumerate(self.items):
            if it.hyphen:
                continue
            for ch in norm(it.ch):
                chars.append(ch)
                owner.append(n)
        self.stream, self.owner = "".join(chars), owner
        self.lines = self._lines()

    def _lines(self):
        """Items grouped into lines by their vertical centre, page by page, each sorted left to right."""
        out = []
        by_page = {}
        marks = []
        for it in self.items:
            if it.hyphen or not (it.gid is not None or norm(it.ch)):
                continue
            # A zero-width mark belongs to the letter before it, however high it is raised.
            if it.gid is not None and it.x1 - it.x0 < 0.02 * it.size and it.order > 0:
                marks.append(it)
                continue
            by_page.setdefault(it.page, []).append(it)
        home = {}
        for page in sorted(by_page):
            rows = []
            for it in sorted(by_page[page], key=lambda i: i.yc):
                if rows and abs(it.yc - rows[-1]["yc"]) < 0.3 * min(it.size, rows[-1]["size"]):
                    rows[-1]["items"].append(it)
                else:
                    rows.append({"yc": it.yc, "size": it.size, "items": [it]})
                home[it.order] = rows[-1]
            for m in marks:
                if m.page == page:
                    k = m.order - 1
                    while k >= 0 and k not in home:
                        k -= 1
                    if k >= 0:
                        home[k]["items"].append(m)
            for r in rows:
                r["items"].sort(key=lambda i: (i.x0, i.order))
                r["page"] = page
                out.append(r)
        return out

    def find(self, text, start=0):
        """The items that draw `text`, in emitted order or, for right-to-left text, read along a line from the right."""
        t = norm(text)
        if not t:
            return None, start
        at = self.stream.find(t, start)
        if at >= 0:
            idx = sorted(set(self.owner[at:at + len(t)]))
            return [self.items[i] for i in idx], at + len(t)
        for line in self.lines:
            rev = sorted(line["items"], key=lambda i: (-i.x1, i.order))
            s, own = [], []
            for it in rev:
                for ch in norm(it.ch):
                    s.append(ch)
                    own.append(it)
            j = "".join(s).find(t)
            if j >= 0:
                return own[j:j + len(t)], start
        return None, start

    def visual_lines(self):
        return ["".join(norm(i.ch) for i in line["items"]) for line in self.lines]

    def line_of(self, item):
        for line in self.lines:
            if item in line["items"]:
                return line
        return None


class GlyphNames:
    """Maps a font's glyph ids back to text: the cmap first, then what its substitutions make from those glyphs."""

    cache = {}

    @classmethod
    def of(cls, path):
        if path not in cls.cache:
            cls.cache[path] = cls(path)
        return cls.cache[path]

    def __init__(self, path):
        f = TTFont(path, lazy=False)
        self.order = f.getGlyphOrder()
        ids = {n: i for i, n in enumerate(self.order)}
        best = f.getBestCmap()
        text = {}
        for cp, name in sorted(best.items(), key=lambda kv: (kv[0] >= 0xFB00, kv[0])):
            text.setdefault(ids[name], chr(cp))
        self.cmap = {cp: ids[name] for cp, name in best.items()}
        # The face's own style, for faces the reader did not choose: the head and OS/2 flags of the file.
        mac = f["head"].macStyle
        sel = f["OS/2"].fsSelection if "OS/2" in f else 0
        weight = f["OS/2"].usWeightClass if "OS/2" in f else 400
        self.italic = bool(mac & 2 or sel & 1)
        self.bold = bool(mac & 1 or sel & 32 or weight >= 600)
        if "GSUB" in f:
            lookups = f["GSUB"].table.LookupList.Lookup if f["GSUB"].table.LookupList else []
            for _ in range(4):
                for lookup in lookups:
                    for st in lookup.SubTable:
                        if st.LookupType == 7:
                            st = st.ExtSubTable
                        kind = st.LookupType
                        if kind == 1:
                            for a, b in st.mapping.items():
                                if ids[a] in text:
                                    text.setdefault(ids[b], text[ids[a]])
                        elif kind == 2:
                            for a, seq in st.mapping.items():
                                if ids[a] in text and seq:
                                    text.setdefault(ids[seq[0]], text[ids[a]])
                                    for b in seq[1:]:
                                        text.setdefault(ids[b], "")
                        elif kind == 3:
                            for a, alts in st.alternates.items():
                                if ids[a] in text:
                                    for b in alts:
                                        text.setdefault(ids[b], text[ids[a]])
                        elif kind == 4:
                            for first, ligs in st.ligatures.items():
                                for lig in ligs:
                                    parts = [first] + list(lig.Component)
                                    if all(ids[p] in text for p in parts):
                                        text.setdefault(ids[lig.LigGlyph], "".join(text[ids[p]] for p in parts))
        self.text = text

    def char(self, gid):
        if gid == 0:
            return TOFU
        return self.text.get(gid, "")

    def name(self, gid):
        return self.order[gid] if gid < len(self.order) else f"gid{gid}"


def read_probe(out_dir, spine, unpacked):
    """What Sanguine drew on each visible page of one spine item, from the probe's records.

    The text of each glyph comes from the font that drew it, never from the engine's own idea of the source, so
    a missing-glyph box reads as TOFU and a wrong glyph reads as the character it really shows."""
    rows = [r.split("\t") for r in open(os.path.join(out_dir, "probe.tsv"), encoding="utf-8").read().splitlines()]
    faces = {}
    for f in rows:
        if f[0] == "face":
            path = f[2]
            faces[int(f[1])] = os.path.join(unpacked, path[5:]) if path.startswith("book:") else path
    items, pictures, texts, imgs = [], [], {}, {}
    page, seen, found = -1, False, False
    for f in rows:
        if f[0] == "chapter":
            seen = int(f[1]) == spine
            found = found or seen
        elif f[0] == "error" and int(f[1]) == spine:
            raise RuntimeError("Sanguine cannot open the chapter")
        elif not seen:
            continue
        elif f[0] == "page":
            page = int(f[1])
            from PIL import Image
            imgs[page] = Image.open(os.path.join(out_dir, f[2])).convert("L")
        elif f[0] == "text":
            texts[page] = re.sub(r"\\(.)", lambda m: {"n": "\n", "t": "\t"}.get(m.group(1), m.group(1)), f[1])
        elif f[0] == "picture":
            pictures.append({"page": page, "box": tuple(int(v) for v in f[1:5]), "shown": f[5], "painted": f[6], "src": f[7]})
        elif f[0] in ("g", "hyphen"):
            face, gid = int(f[1]), int(f[2])
            x, baseline = int(f[3]) / 100, int(f[4]) / 100
            if f[0] == "g":
                dy, adv, size, row, src = int(f[5]) / 100, int(f[6]) / 100, int(f[7]) / 100, int(f[8]), int(f[9])
            else:
                dy, adv, size, row, src = 0.0, 0.3 * int(f[5]) / 100, int(f[5]) / 100, int(f[6]), 0x2D
            path = faces.get(face, "")
            names = GlyphNames.of(path) if path and os.path.exists(path) else None
            ch = TOFU if gid == 0 else (names.char(gid) if names else "")
            reader = face < 4
            italic = bool(face & 1) if reader else (names.italic if names else None)
            bold = bool(face & 2) if reader else (names.bold if names else None)
            items.append(Item(ch="-" if f[0] == "hyphen" else ch, x0=x, x1=x + max(adv, 0.0), yc=baseline - dy - 0.3 * size,
                              size=size, italic=italic, bold=bold,
                              gid=gid, face=path, dy=dy, page=page, hyphen=f[0] == "hyphen", rec=(page, row), src=src))
    if not found:
        raise RuntimeError(f"the probe reports no spine item {spine}")
    d = Drawn(items, imgs, faces)
    d.pictures, d.texts = pictures, texts
    return d


def read_chromium(case_id):
    path = os.path.join(corpus.REFS, "chromium", case_id + ".json")
    if not os.path.exists(path):
        return None
    data = json.load(open(path, encoding="utf-8"))
    items = []
    families = data.get("families", [])
    for ch, left, right, top, bottom, size, italic, bold, family in data["items"]:
        items.append(Item(ch=ch, x0=left, x1=right, yc=(top + bottom) / 2, size=size, italic=bool(italic),
                          bold=bool(bold), face=families[family] if families else family, page=0))
    imgs = {}
    png = os.path.join(corpus.REFS, "chromium", case_id + ".png")
    if os.path.exists(png):
        from PIL import Image
        imgs[0] = Image.open(png).convert("L")
    return Drawn(items, imgs)


# ---------------------------------------------------------------- checks


def where(items):
    it = items[0]
    return f"page {it.page + 1} at x={it.x0:.0f} y={it.yc:.0f}"


def anchor(d, c):
    """Where to start looking: after the first match of the check's `after` text, or at the start."""
    if not c.get("after"):
        return 0
    items, end = d.find(c["after"])
    if items is None:
        raise Miss(f"'{c['after']}', which the check starts after, is not drawn")
    return end


def need(d, text, start=0):
    items, _ = d.find(text, start)
    if items is None:
        raise Miss(f"'{text}' is not drawn" + (" after its anchor" if start else "") + text_hint(d, text))
    return items


def text_hint(d, text):
    """Says when the engine's own page text has what its glyphs do not show."""
    t = norm(text)
    for page, s in sorted(d.texts.items()):
        if t in norm(s):
            tofu = sum(1 for i in d.items if i.ch == TOFU and i.page == page)
            more = f", and draws {tofu} missing-glyph boxes on that page" if tofu else ""
            return f"; page {page + 1} has it in Reader.page_text, but its glyphs draw other characters{more}"
    return ""


class Miss(Exception):
    pass


def span(items):
    return min(i.x0 for i in items), max(i.x1 for i in items)


def yc(items):
    return statistics.median(i.yc for i in items)


def size(items):
    return statistics.median(i.size for i in items)


def check_drawn(d, c, ctx):
    items = need(d, c["text"], anchor(d, c))
    return f"drawn on {where(items)}"


def check_absent(d, c, ctx):
    items, _ = d.find(c["text"])
    if items is not None:
        raise Miss(f"'{c['text']}' is drawn on {where(items)}" + (f" although {c['why']}" if c.get("why") else ""))
    return "not drawn"


def check_order(d, c, ctx):
    pos = 0
    for t in c["texts"]:
        items, nxt = d.find(t, pos)
        if items is None:
            before, _ = d.find(t)
            raise Miss(f"'{t}' is not drawn" if before is None else f"'{t}' is drawn before the text that must precede it")
        pos = nxt
    return "in order"


def check_chars(d, c, ctx):
    have = {}
    for ch in d.stream:
        have[ch] = have.get(ch, 0) + 1
    missing = []
    for ch in norm(c["text"]):
        if have.get(ch, 0) <= 0:
            missing.append(f"U+{ord(ch):04X} {ch}")
        else:
            have[ch] -= 1
    if missing:
        raise Miss("not drawn: " + ", ".join(missing[:8]) + (" ..." if len(missing) > 8 else ""))
    return "every character drawn"


def check_visual(d, c, ctx):
    want = norm(c["text"])
    for s in d.visual_lines():
        if want in s:
            return "seen left to right on one line"
    best = max(d.visual_lines(), key=lambda s: overlap(s, want), default="")
    raise Miss(f"no line reads '{c['text']}' left to right; the closest line reads '{best[:60]}'")


def overlap(a, b):
    return sum(1 for ch in set(b) if ch in a)


def check_style(d, c, ctx):
    items = need(d, c["text"], anchor(d, c))
    bad = []
    for key in ("italic", "bold"):
        if key in c:
            got = {getattr(i, key) for i in items}
            if got != {c[key]}:
                face = os.path.basename(items[0].face or "")
                state = "unknown" if None in got else ("mixed" if len(got) > 1 else ("on" if True in got else "off"))
                bad.append(f"{key} should be {'on' if c[key] else 'off'}, is {state}" + (f" (face {face})" if face else ""))
    if bad:
        raise Miss(f"'{c['text']}': " + "; ".join(bad))
    return "style matches"


def check_size(d, c, ctx):
    items = need(d, c["text"], anchor(d, c))
    r = size(items) / corpus.SIZE
    lo, hi = c["ratio"]
    if not lo <= r <= hi:
        raise Miss(f"'{c['text']}' is {r:.2f} times the body size; it should be {lo}-{hi}")
    return f"{r:.2f} times the body size"


def check_same_line(d, c, ctx):
    a, b = pair(d, c)
    if a[0].page != b[0].page or abs(yc(a) - yc(b)) > 0.35 * max(size(a), size(b)):
        raise Miss(f"'{c['a']}' ({where(a)}) and '{c['b']}' ({where(b)}) are not on one line")
    return "on one line"


def pair(d, c):
    """The items of `a` and `b`; with `near`, `b` is the first match after `a` in emitted order."""
    start = anchor(d, c)
    a, end = d.find(c["a"], start)
    if a is None:
        raise Miss(f"'{c['a']}' is not drawn")
    if c.get("near"):
        b, _ = d.find(c["b"], end)
        if b is None:
            raise Miss(f"'{c['b']}' is not drawn after '{c['a']}'")
        return a, b
    return a, need(d, c["b"], start)


def check_above(d, c, ctx):
    a, b = pair(d, c)
    if a[0].page != b[0].page:
        raise Miss(f"'{c['a']}' and '{c['b']}' are on different pages")
    gap = (yc(b) - yc(a)) / size(b)
    want = c.get("min_em", 0.25)
    if gap < want:
        raise Miss(f"'{c['a']}' should sit at least {want} em above '{c['b']}'; it sits {gap:.2f} em above ({where(a)}, {where(b)})")
    return f"{gap:.2f} em above"


def check_apart(d, c, ctx):
    """`a` sits on its own level next to `b`, above or below it, as ruby does."""
    a, b = pair(d, c)
    gap = abs(yc(b) - yc(a)) / size(b)
    want = c.get("min_em", 0.4)
    if a[0].page != b[0].page or gap < want:
        raise Miss(f"'{c['a']}' should sit at least {want} em above or below '{c['b']}'; it is {gap:.2f} em away ({where(a)}, {where(b)})")
    return f"{gap:.2f} em apart"


def check_left_of(d, c, ctx):
    a, b = need(d, c["a"]), need(d, c["b"])
    if span(a)[1] > span(b)[0] + 0.1 * size(b):
        raise Miss(f"'{c['a']}' ends at x={span(a)[1]:.0f}, after '{c['b']}' starts at x={span(b)[0]:.0f}")
    return "to the left"


def check_aligned(d, c, ctx):
    a, b = need(d, c["a"]), need(d, c["b"])
    dx = abs(span(a)[0] - span(b)[0])
    if dx > 0.5 * corpus.SIZE:
        raise Miss(f"'{c['a']}' starts at x={span(a)[0]:.0f}, '{c['b']}' at x={span(b)[0]:.0f}: not one column")
    return "one column"


def content_frac(x):
    return (x - corpus.MARGIN) / (corpus.WIDTH - 2 * corpus.MARGIN)


def check_x_between(d, c, ctx):
    items = need(d, c["text"], anchor(d, c))
    f = content_frac(span(items)[0])
    lo, hi = c["range"]
    if not lo <= f <= hi:
        raise Miss(f"'{c['text']}' starts {f:.2f} of the way across the text area; it should start {lo}-{hi}")
    return f"starts {f:.2f} across"


def check_right_edge(d, c, ctx):
    items = need(d, c["text"], anchor(d, c))
    line = d.line_of(items[0])
    xs = [i for i in line["items"]]
    right, left = max(i.x1 for i in xs), min(i.x0 for i in xs)
    edge = corpus.WIDTH - corpus.MARGIN
    # Chromium separates these body paragraphs with margins. Sanguine indents the first line instead.
    tolerance = corpus.SIZE
    if "reader_first_line_indent_em" in c:
        if not ctx.get("chromium"):
            edge -= c["reader_first_line_indent_em"] * corpus.SIZE
        tolerance = 1.0
    if abs(right - edge) > tolerance or left < corpus.MARGIN + 3 * corpus.SIZE:
        raise Miss(f"the line with '{c['text']}' runs from x={left:.0f} to x={right:.0f}; a right-aligned line ends near x={edge}")
    return f"ends at x={right:.0f}, expected x={edge:.0f}"


def check_centered(d, c, ctx):
    items = need(d, c["text"], anchor(d, c))
    line = d.line_of(items[0])
    right, left = max(i.x1 for i in line["items"]), min(i.x0 for i in line["items"])
    mid = (left + right) / 2
    if abs(mid - corpus.WIDTH / 2) > 0.75 * corpus.SIZE or left < corpus.MARGIN + 2 * corpus.SIZE:
        raise Miss(f"the line with '{c['text']}' runs from x={left:.0f} to x={right:.0f}; its middle is {mid:.0f}, the page middle {corpus.WIDTH / 2:.0f}")
    return "centred"


def check_y_min(d, c, ctx):
    items = need(d, c["text"], anchor(d, c))
    if yc(items) < c["y"]:
        raise Miss(f"'{c['text']}' is at y={yc(items):.0f}; something {c.get('why', 'above it')} should push it below y={c['y']}")
    return f"at y={yc(items):.0f}"


def check_width(d, c, ctx):
    ref = ctx["hb"].get(("width", c["text"]))
    if ref is None:
        raise Broken("no HarfBuzz width in refs/hb; run tools/ref.py")
    tol = c.get("tolerance", 0.06)
    if abs(ref["em"] - ref["reader_em"]) < 2 * tol * ref["em"]:
        raise Broken(f"vacuous: the reader font gives {ref['reader_em']:.2f} em against {ref['em']:.2f} em")
    items = need(d, c["text"], anchor(d, c))
    rows = {}
    for i in items:
        line = d.line_of(i)
        rows.setdefault(id(line), []).append(i)
    em = sum(span(r)[1] - span(r)[0] for r in rows.values()) / size(items)
    if abs(em - ref["em"]) > tol * ref["em"]:
        reader = ref["reader_em"]
        hint = " (the reader font's width)" if abs(em - reader) <= tol * reader else ""
        raise Miss(f"'{c['text']}' is {em:.2f} em wide{hint}; in {c['font']} it is {ref['em']:.2f} em")
    return f"{em:.2f} em, as in {c['font']}"


def overlap_area(a, b):
    w = min(a[2], b[2]) - max(a[0], b[0])
    h = min(a[3], b[3]) - max(a[1], b[1])
    return max(w, 0) * max(h, 0)


def check_ocr(d, c, ctx):
    """Words read off the page image, for text that only pixels carry, such as text inside an SVG picture."""
    img = d.pages.get(0)
    if img is None:
        raise Miss("no page is drawn for this chapter")
    guard_pictures(d, c)
    x0, y0, x1, y1 = c["box"]
    crop = img.crop((x0, y0, x1, y1)).point(lambda p: 0 if p < 128 else 255)
    crop = crop.resize((crop.width * 3, crop.height * 3))
    path = os.path.join(corpus.BUILD, "ocr.png")
    crop.save(path)
    p = subprocess.run(["tesseract", path, "-", "-l", c.get("lang", "afr"), "--psm", str(c.get("psm", 11))],
                       capture_output=True, timeout=120)
    seen = norm(p.stdout.decode("utf-8", "replace")).lower()
    missing = [w for w in c["words"] if norm(w).lower() not in seen]
    if missing:
        raise Miss(f"OCR of the box {c['box']} does not find {', '.join(missing)}; it reads '{seen[:60]}'")
    return "OCR finds " + ", ".join(c["words"])


def guard_pictures(d, c):
    """A frame drawn for a picture that failed or did not load must not count as the picture."""
    if d.pictures is None:
        return
    x0, y0, x1, y1 = c["box"]
    area = (x1 - x0) * (y1 - y0)
    covered = 0
    for p in d.pictures:
        if p["page"] != 0:
            continue
        bx, by, bw, bh = p["box"]
        part = overlap_area((x0, y0, x1, y1), (bx, by, bx + bw, by + bh))
        if part and p["painted"] != "picture":
            what = "a crossed frame: the file failed to read or decode" if p["painted"] == "crossed" else "a light frame: it was not loaded"
            raise Miss(f"the picture {p['src'] or 'drawn from SVG markup'} ({p['shown']}) is shown as {what}")
        covered += part
    if covered < 0.5 * area:
        raise Miss(f"no drawn picture covers the box {c['box']}; {c.get('what', 'the picture')} is not drawn")


def check_ink(d, c, ctx):
    img = d.pages.get(0)
    if img is None:
        raise Miss("no page is drawn for this chapter")
    guard_pictures(d, c)
    x0, y0, x1, y1 = c["box"]
    box = img.crop((x0, y0, x1, y1))
    px = list(box.get_flattened_data()) if hasattr(box, "get_flattened_data") else list(box.getdata())
    dark = sum(1 for p in px if p < 230) / max(len(px), 1)
    if dark < c["min"]:
        raise Miss(f"{dark:.0%} of the box {c['box']} is drawn; {c.get('what', 'the picture')} should fill at least {c['min']:.0%}")
    return f"{dark:.0%} of the box drawn"


def check_no_tofu(d, c, ctx):
    bad = [i for i in d.items if i.ch == TOFU]
    if not bad:
        return "no missing glyphs"
    lacks = ""
    if ctx.get("reader_cmap") is not None and c.get("text"):
        miss = sorted({ch for ch in c["text"] if not ch.isspace() and ord(ch) not in ctx["reader_cmap"]})
        if miss:
            lacks = "; the reader font has no glyph for " + " ".join(f"U+{ord(m):04X}" for m in miss[:10])
    srcs = sorted({i.src for i in bad if i.src})
    if srcs:
        lacks += "; drawn as missing-glyph boxes: " + " ".join(f"U+{c:04X}" for c in srcs[:10]) + (" ..." if len(srcs) > 10 else "")
    first = bad[0]
    line = d.line_of(first)
    near = "".join(norm(i.ch) for i in line["items"])[:40] if line else ""
    raise Miss(f"{len(bad)} missing-glyph boxes drawn, first on {where([first])} in '{near}'{lacks}")


# A glyph matches HarfBuzz's when it is the same glyph drawn at the same place: x and raise within POS_EM of an em.
# Justified lines add up to LETTER_EM between letters (Sanguine's LETTER_MOST), so a word inside one may drift by
# that much per base glyph from its first one. Order among glyphs drawn at one place is not visible, so it is not
# compared; a mark that is missing, extra, moved or raised wrongly still fails.
POS_EM = 0.03
LETTER_EM = 0.012


def hb_places(ref):
    """HarfBuzz's glyphs as (gid, x, raise, advance) in ems, x from the pen at the left of the run."""
    pen, out = 0, []
    for g in ref["glyphs"]:
        out.append((g["gid"], (pen + g["x_offset"]) / ref["upem"], g["y_offset"] / ref["upem"], g["x_advance"] / ref["upem"]))
        pen += g["x_advance"]
    return out


def place_match(items, want, origin, size, drift):
    """Pairs each HarfBuzz glyph with one drawn glyph at its place. Returns (unmatched HarfBuzz glyphs, used items)."""
    used, missing = set(), []
    bases = 0
    for gid, x, y, adv in sorted(want, key=lambda w: w[1]):
        tol = POS_EM + (LETTER_EM * bases if drift else 0.0)
        best = None
        for k, it in enumerate(items):
            if k in used or it.gid != gid:
                continue
            dx = abs((it.x0 - origin) / size - x)
            dy = abs(it.dy / size - y)
            if dx <= tol and dy <= POS_EM and (best is None or dx < best[1]):
                best = (k, dx)
        if best is None:
            missing.append((gid, x, y))
        else:
            used.add(best[0])
        if adv > 0:
            bases += 1
    return missing, used


def check_glyphs(d, c, ctx):
    ref = ctx["hb"].get(("glyphs", c["text"]))
    if ref is None:
        raise Broken("no HarfBuzz glyphs in refs/hb; run tools/ref.py")
    want = hb_places(ref)
    font_path = ctx["font_path"](c.get("font", "family:0"))
    names = GlyphNames.of(font_path) if font_path and os.path.exists(font_path) else None
    nm = names.name if names else (lambda g: f"gid{g}")
    lines = d.lines
    if d.items and d.items[0].rec is not None:
        recs = {}
        for it in d.items:
            if not it.hyphen:
                recs.setdefault(it.rec, {"page": it.page, "items": []})["items"].append(it)
        lines = [dict(r, items=sorted(r["items"], key=lambda i: (i.x0, i.order))) for _, r in sorted(recs.items())]
    # The leftmost glyph with an advance anchors HarfBuzz's run on the page.
    anchor = min((w for w in want if w[3] > 0), key=lambda w: w[1])

    def describe_miss(items, missing, origin, size):
        gid, x, y = missing[0]
        same = [i for i in items if i.gid == gid]
        if same:
            k = min(same, key=lambda i: abs((i.x0 - origin) / size - x))
            return (f"{nm(gid)} is drawn at x={(k.x0 - origin) / size:.3f} em raised {k.dy / size:.3f} em; HarfBuzz puts it at "
                    f"x={x:.3f} em raised {y:.3f} em")
        return f"{nm(gid)} is not drawn; HarfBuzz draws it at x={x:.3f} em raised {y:.3f} em"

    if c.get("contains"):
        near = None
        for line in lines:
            items = line["items"]
            for a in items:
                if a.gid != anchor[0]:
                    continue
                size = a.size
                origin = a.x0 - anchor[1] * size
                missing, used = place_match(items, want, origin, size, True)
                if not missing:
                    faces = {items[k].face for k in used}
                    if font_path and faces != {font_path}:
                        raise Miss(f"drawn with {', '.join(sorted(os.path.basename(f or '?') for f in faces))}; HarfBuzz shapes with {os.path.basename(font_path)}")
                    return f"a line draws HarfBuzz's {len(want)} glyphs at HarfBuzz's places"
                if near is None or len(missing) < near[0]:
                    near = (len(missing), describe_miss(items, missing, origin, size))
        raise Miss(f"no line draws HarfBuzz's {' '.join(nm(w[0]) for w in want)} at its places"
                   + (f"; the closest misses {near[0]}: {near[1]}" if near else ""))
    if "line" not in c:
        raise Broken("a whole-line glyphs check needs `line`")
    first = [l for l in lines if l["page"] == lines[0]["page"]] if lines else []
    if c["line"] >= len(first):
        raise Miss(f"no line {c['line'] + 1} on the first page")
    items = first[c["line"]]["items"]
    faces = {i.face for i in items}
    if font_path and faces != {font_path}:
        raise Miss(f"drawn with {', '.join(sorted(os.path.basename(f or '?') for f in faces))}; HarfBuzz shapes with {os.path.basename(font_path)}")
    size = items[0].size
    left = min((i.x0 for i in items if i.x1 - i.x0 > 0), default=items[0].x0)
    origin = left - anchor[1] * size
    missing, used = place_match(items, want, origin, size, False)
    extra = [items[k] for k in range(len(items)) if k not in used]
    if missing:
        raise Miss(describe_miss(items, missing, origin, size) + f" ({len(missing)} of {len(want)} HarfBuzz glyphs not matched)")
    if extra:
        e = extra[0]
        raise Miss(f"{len(extra)} glyphs drawn that HarfBuzz does not draw, first {nm(e.gid)} at x={(e.x0 - origin) / size:.3f} em")
    return f"{len(want)} glyphs at HarfBuzz's places"


class Broken(Exception):
    pass


CHECKS = {
    "drawn": check_drawn, "absent": check_absent, "order": check_order, "chars": check_chars, "visual": check_visual,
    "style": check_style, "size": check_size, "same_line": check_same_line, "above": check_above, "apart": check_apart,
    "left_of": check_left_of, "aligned": check_aligned, "x_between": check_x_between, "right_edge": check_right_edge,
    "centered": check_centered, "y_min": check_y_min, "width": check_width, "ink": check_ink, "ocr": check_ocr,
    "no_tofu": check_no_tofu, "glyphs": check_glyphs,
}

# Checks that the reference does not run: HarfBuzz is their reference, or Chromium cannot show missing glyphs.
SANGUINE_ONLY = {"glyphs": "HarfBuzz", "no_tofu": "n/a"}


def describe(c):
    keys = [k for k in ("text", "a", "b", "texts") if k in c]
    return (c["type"] + " " + " / ".join(str(c[k]) for k in keys)).rstrip()


def run_check(d, c, ctx):
    try:
        return True, CHECKS[c["type"]](d, c, ctx)
    except Miss as e:
        return False, str(e)


# ---------------------------------------------------------------- running


def probe_case(case, epub, probe):
    out = os.path.join(corpus.BUILD, "pages", case["id"])
    shutil.rmtree(out, ignore_errors=True)
    os.makedirs(out)
    unpacked = corpus.unpack(epub, case["id"])
    corpus.deobfuscate(unpacked, corpus.spine_paths(unpacked)[1])
    cmd = [probe, epub, corpus.family_prefix(case["family"]), str(corpus.WIDTH), str(corpus.HEIGHT), str(corpus.SIZE),
           str(corpus.MARGIN), out, str(case["spine"]), str(case["pages"])]
    if case["feature"] == "font-fallback":
        cmd.extend(corpus.family_prefix(name) + "-Regular.ttf" for name in ("dejavu", "deva", "arabic", "cjk"))
    p = subprocess.run(cmd, capture_output=True, timeout=600, env=dict(os.environ, BLOOD_THREADS="1"))
    if p.returncode != 0:
        raise RuntimeError(f"probe exit {p.returncode}: {p.stderr.decode('utf-8', 'replace').strip()[-200:]}")
    return read_probe(out, case["spine"], unpacked)


def hb_index(case_id):
    path = os.path.join(corpus.REFS, "hb", case_id + ".json")
    out = {}
    if os.path.exists(path):
        for c in json.load(open(path, encoding="utf-8"))["checks"]:
            out[(c["type"], c["text"])] = c
    return out


def side_by_side(case, sg, ref):
    from PIL import Image, ImageDraw
    a = sg.pages.get(0) if sg else None
    b = ref.pages.get(0) if ref else None
    w, h = corpus.WIDTH, corpus.HEIGHT
    img = Image.new("L", (w * 2 + 12, h + 40), 255)
    dr = ImageDraw.Draw(img)
    dr.text((8, 12), f"Sanguine: {case['id']}", fill=0)
    dr.text((w + 20, 12), "Chromium reference", fill=0)
    if a:
        img.paste(a, (0, 40))
    if b:
        img.paste(b.crop((0, 0, w, h)), (w + 12, 40))
    dr.line([(w + 6, 0), (w + 6, h + 40)], fill=128, width=2)
    os.makedirs(os.path.join(corpus.BUILD, "side"), exist_ok=True)
    img.save(os.path.join(corpus.BUILD, "side", case["id"] + ".png"))


def font_resolver(case, epub):
    unpacked = os.path.join(corpus.BUILD, "unpacked", case["id"])

    def resolve(spec):
        if spec.startswith("family:"):
            return corpus.family_face(case["family"], int(spec.split(":")[1]))
        if spec.startswith("compat:"):
            return os.path.join(corpus.FONTS, spec.split(":", 1)[1])
        return os.path.join(unpacked, spec)
    return resolve


def classify(sg_ok, ref_ok, typ):
    if ref_ok is False:
        return "broken"
    if sg_ok:
        return "passes"
    return "catches"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--strict", action="store_true")
    ap.add_argument("--write-baseline", action="store_true")
    ap.add_argument("--only", default="")
    ap.add_argument("--probe", default=os.path.join(corpus.REPO, "build", "compatprobe"))
    args = ap.parse_args()
    only = set(filter(None, args.only.split(",")))
    if not os.path.exists(args.probe):
        sys.exit(f"no probe at {args.probe}: run `blood build compatprobe.main -o build/compatprobe`")
    rows, problems, report = [], [], []
    for case in corpus.load_cases():
        if only and case["id"] not in only:
            continue
        epub, why = corpus.epub_for(case)
        if not epub:
            problems.append(f"{case['id']}: missing fixture: {why}")
            for n, c in enumerate(case["checks"]):
                rows.append((case, n, c, None, "missing fixture", None, "", "missing"))
            continue
        ref = read_chromium(case["id"])
        ctx = {"hb": hb_index(case["id"]), "font_path": font_resolver(case, epub)}
        try:
            ctx["reader_cmap"] = set(TTFont(corpus.family_face(case["family"], 0)).getBestCmap())
        except Exception:
            ctx["reader_cmap"] = None
        try:
            sg = probe_case(case, epub, args.probe)
        except Exception as e:
            why = f"probe failed: {e}"
            problems.append(f"{case['id']}: {why}")
            for n, c in enumerate(case["checks"]):
                rows.append((case, n, c, None, why, None, "not checked", "broken"))
            continue
        side_by_side(case, sg, ref)
        for n, c in enumerate(case["checks"]):
            try:
                sg_ok, sg_msg = run_check(sg, c, ctx)
            except Broken as e:
                problems.append(f"{case['id']} #{n + 1}: {e}")
                rows.append((case, n, c, None, f"broken check: {e}", None, "not checked", "broken"))
                continue
            if c["type"] in SANGUINE_ONLY:
                ref_ok, ref_msg = None, SANGUINE_ONLY[c["type"]]
            elif ref is None:
                ref_ok, ref_msg = False, "no Chromium reference; run tools/ref.py"
            else:
                try:
                    ref_ok, ref_msg = run_check(ref, c, {**ctx, "chromium": True})
                except Broken as e:
                    ref_ok, ref_msg = False, str(e)
            if case.get("negative"):
                # A negative control must fail on Sanguine; the reference does not count.
                ref_ok, ref_msg = None, "negative control"
                cls = "control" if not sg_ok else "broken"
                if sg_ok:
                    problems.append(f"{case['id']} #{n + 1} {describe(c)}: the negative control passes: {sg_msg}")
                rows.append((case, n, c, sg_ok, sg_msg, ref_ok, ref_msg, cls))
                continue
            cls = classify(sg_ok, ref_ok, c["type"])
            if cls == "broken":
                problems.append(f"{case['id']} #{n + 1} {describe(c)}: the reference fails it: {ref_msg}")
            rows.append((case, n, c, sg_ok, sg_msg, ref_ok, ref_msg, cls))
    write_outputs(rows, problems, args)


def write_outputs(rows, problems, args):
    base_path = os.path.join(corpus.COMPAT, "baseline.tsv")
    baseline = {}
    if os.path.exists(base_path):
        for line in open(base_path, encoding="utf-8"):
            if line.startswith("case\t") or not line.strip():
                continue
            f = line.rstrip("\n").split("\t")
            baseline[(f[0], int(f[1]))] = f[3]
    regress, fixed = [], []
    tsv = ["case\tcheck\tfeature\tsanguine\treference\tclass\tdescription"]
    for case, n, c, sg_ok, sg_msg, ref_ok, ref_msg, cls in rows:
        state = "pass" if sg_ok else "fail"
        ref_state = "n/a" if ref_ok is None else ("pass" if ref_ok else "fail")
        if cls == "missing":
            state = ref_state = "missing"
        tsv.append(f"{case['id']}\t{n + 1}\t{case['feature']}\t{state}\t{ref_state}\t{cls}\t{describe(c)}")
        was = baseline.get((case["id"], n + 1))
        if was == "pass" and state != "pass":
            regress.append(f"{case['id']} #{n + 1} {describe(c)}: {sg_msg}")
        if was == "fail" and state == "pass":
            fixed.append(f"{case['id']} #{n + 1} {describe(c)}")
    os.makedirs(corpus.BUILD, exist_ok=True)
    open(os.path.join(corpus.BUILD, "results.tsv"), "w", encoding="utf-8").write("\n".join(tsv) + "\n")
    if args.write_baseline:
        open(base_path, "w", encoding="utf-8").write("\n".join(tsv) + "\n")
    md = render_report(rows, problems, regress, fixed)
    open(os.path.join(corpus.BUILD, "report.md"), "w", encoding="utf-8").write(md)
    print(md)
    bad = problems or regress or (args.strict and any(not r[3] for r in rows))
    sys.exit(1 if bad else 0)


def render_report(rows, problems, regress, fixed):
    out = ["# Compatibility corpus", ""]
    feats = {}
    for case, n, c, sg_ok, sg_msg, ref_ok, ref_msg, cls in rows:
        f = feats.setdefault(case["feature"], {"cases": set(), "catches": 0, "passes": 0, "broken": 0, "missing": 0, "control": 0})
        f["cases"].add(case["id"])
        f[cls] += 1
    out += ["| Feature | Cases | Checks Sanguine fails (reference passes) | Checks Sanguine passes | Negative controls holding | Broken | Missing |",
            "| --- | --- | --- | --- | --- | --- | --- |"]
    for name in sorted(feats):
        f = feats[name]
        out.append(f"| {name} | {len(f['cases'])} | {f['catches']} | {f['passes']} | {f['control']} | {f['broken']} | {f['missing']} |")
    total = {k: sum(f[k] for f in feats.values()) for k in ("catches", "passes", "broken", "missing", "control")}
    out += ["", f"{len(rows)} checks: Sanguine fails {total['catches']}, passes {total['passes']}; {total['control']} negative controls hold; {total['broken']} broken, {total['missing']} missing.", ""]
    for title, items in (("Problems", problems), ("Regressions against baseline.tsv", regress), ("Now passing; update baseline.tsv", fixed)):
        if items:
            out += [f"## {title}", ""] + [f"- {p}" for p in items] + [""]
    out += ["## Every check", ""]
    current = None
    for case, n, c, sg_ok, sg_msg, ref_ok, ref_msg, cls in rows:
        if case["id"] != current:
            current = case["id"]
            tag = " (control)" if case.get("control") else ""
            out += ["", f"### {case['id']}{tag}: {case.get('title', '')}", ""]
        mark = {"catches": "FAIL", "passes": "pass", "broken": "BROKEN", "missing": "MISSING", "control": "control holds"}[cls]
        out.append(f"- {mark} {describe(c)}: {sg_msg}" + (f" (reference: {ref_msg})" if cls == "broken" else ""))
    return "\n".join(out) + "\n"


if __name__ == "__main__":
    main()
