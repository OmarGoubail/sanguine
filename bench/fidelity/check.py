#!/usr/bin/env python3
"""Scores what an engine showed against expectations that come from the book, never from an engine.

usage:
  python3 -I bench/fidelity/check.py score EXPECT.json OBS_DIR [--json OUT.json]
  python3 -I bench/fidelity/check.py selftest EXPECT.json OBS_DIR
  python3 -I bench/fidelity/check.py summary RESULT.json...

OBS_DIR is what a probe wrote (see README.md): pages.tsv with page images and text, and toc.tsv and
links.tsv when the engine has them. `score` prints one line per category and the first failures. It
exits 0 whatever the score, so a run of many books goes on; read the lines or the JSON.

`selftest` damages a passing observation in ways a reader would notice (a lost page, a lost
paragraph, a repeated or swapped page, an erased picture, a squashed or
moved picture, a lost, flattened or misplaced TOC entry, a link or return that lands elsewhere). Each
damage must fail its check. It also prints tools/bench's density rule (exit 0, every page 1% to 50%
dark) before and after a light picture is erased; it does not move. Exits 1 when a damage passes.
"""
import copy
import json
import os
import re
import sys
import urllib.parse

import numpy as np

SHOW = 6  # failures printed per category


# ---------- observations ----------

def read_pgm(path):
    with open(path, "rb") as f:
        data = f.read()
    m = re.match(rb"P5\s+(\d+)\s+(\d+)\s+(\d+)\s", data)
    w, h = int(m.group(1)), int(m.group(2))
    return np.frombuffer(data[m.end():m.end() + w * h], np.uint8).reshape(h, w)


def norm(t):
    t = t.replace("\u00ad", "").replace("\u00a0", " ").replace("\u200b", "")
    # A word hyphenated at a line end comes back as "harb- our".
    t = re.sub(r"(?<=[^\W\d_])-\s+(?=[a-z])", "", t)
    return re.sub(r"\s+", " ", t).strip()


def load_obs(d):
    """Pages in reading order: spine, text, image path or None. TOC and links are None when not written."""
    pages = []
    chapters = {}
    for row in open(os.path.join(d, "pages.tsv"), encoding="utf-8").read().splitlines():
        f = row.split("\t")
        spine = int(f[0])
        if f[1] == "-":
            pages.append({"spine": spine, "text": "", "pgm": None, "blank": True})
            continue
        if len(f) >= 6:  # the text of the page in its own file
            text = open(os.path.join(d, f[5]), encoding="utf-8", errors="replace").read()
        else:  # byte offsets of the first and last glyph into the chapter text
            if spine not in chapters:
                raw = open(os.path.join(d, "s%d.txt" % spine), "rb").read()
                starts = {int(r.split()[0]) for r in open(os.path.join(d, "s%d.blocks" % spine)).read().splitlines()}
                chapters[spine] = (raw, starts)
            raw, starts = chapters[spine]
            a, b = int(f[2]), int(f[3])
            while b < len(raw) and not raw[b:b + 1].isspace() and b + 1 not in starts:
                b += 1  # the last glyph's whole word
            b += 1
            # Blocks follow each other with no separator in the chapter text.
            cuts = [a] + sorted(x for x in starts if a < x < b) + [b]
            text = "\n".join(raw[x:y].decode("utf-8", "replace") for x, y in zip(cuts, cuts[1:]))
        # A page ends inside a word when that word is hyphenated across the turn. Blaze then drops the
        # hyphen and ends the text with a letter; Sanguine's next page starts at a byte inside the word.
        # Neither page text holds a hyphen the engine added, so a page that ends with one ends with the
        # book's own hyphen, as in "tomb-" before "stones", and the next page starts a word.
        if len(f) >= 6:
            open_tail = re.search(r"[^\W\d_]$", text) is not None
            cut_head = False
        else:
            open_tail = False
            cut_head = a > 0 and a not in starts and not raw[a - 1:a].isspace()
        pages.append({"spine": spine, "text": text, "pgm": os.path.join(d, f[4]) if f[4] != "-" else None,
                      "blank": False, "open_tail": open_tail, "cut_head": cut_head})
    # A word hyphenated across a page turn belongs to the page it starts on.
    for p in pages:
        p["norm"] = norm(p["text"])
    for a, b in zip(pages, pages[1:]):
        if b.get("cut_head"):
            b["norm"] = b["norm"].partition(" ")[2]  # the previous page already holds the whole word
        # A page that ends a paragraph also ends with a letter, but the next page then starts a new one.
        elif a.get("open_tail") and a["spine"] == b["spine"] and b["norm"][:1].islower():
            head, _, rest = b["norm"].partition(" ")
            a["norm"] = a["norm"] + head
            b["norm"] = rest
    obs = {"pages": pages, "toc": None, "links": None, "exit": 0, "dir": d}
    if os.path.exists(os.path.join(d, "exit")):
        obs["exit"] = int(open(os.path.join(d, "exit")).read().strip() or 1)

    def text_of(name):
        return norm(open(os.path.join(d, name), encoding="utf-8", errors="replace").read()) if name != "-" else None

    path = os.path.join(d, "toc.tsv")
    if os.path.exists(path):
        obs["toc"] = []
        for row in open(path, encoding="utf-8").read().splitlines():
            f = row.split("\t")
            obs["toc"].append({"depth": int(f[0]), "label": f[1], "spine": None if f[2] == "-" else int(f[2]),
                               "landed": text_of(f[3])})
    path = os.path.join(d, "links.tsv")
    if os.path.exists(path):
        obs["links"] = {}
        for row in open(path, encoding="utf-8").read().splitlines():
            f = row.split("\t")
            obs["links"][(int(f[0]), int(f[1]))] = {"href": f[2], "source": text_of(f[3]), "moved": f[4] == "1",
                                                     "spine": None if f[5] == "-" else int(f[5]),
                                                     "landed": text_of(f[6]), "back": text_of(f[7])}
    return obs


def pixels(page):
    if "img" not in page:
        page["img"] = read_pgm(page["pgm"]) if page["pgm"] and os.path.exists(page["pgm"]) else None
    return page["img"]


# ---------- text ----------

def has(text, token):
    return text is not None and re.search(r"(?<![\w])%s(?![\w])" % re.escape(token), text) is not None


def where(obs, token):
    """(page, position) of every place the token shows."""
    pat = re.compile(r"(?<![\w])%s(?![\w])" % re.escape(token))
    return [(i, m.start()) for i, p in enumerate(obs["pages"]) for m in pat.finditer(p["norm"])]


def check_text(exp, obs):
    fails, last, passed = [], None, 0
    for e in exp["text"]:
        seen = where(obs, e["token"])
        if not seen:
            fails.append("missing %s (spine %d)" % (e["token"], e["spine"]))
            continue
        ok = True
        if len(seen) > 1:
            fails.append("%s shows %d times, pages %s" % (e["token"], len(seen), [s[0] for s in seen]))
            ok = False
        spine = obs["pages"][seen[0][0]]["spine"]
        if spine != e["spine"]:
            fails.append("%s on spine %d, wanted %d" % (e["token"], spine, e["spine"]))
            ok = False
        if last is not None and seen[0] < last[1]:
            fails.append("%s comes before %s" % (e["token"], last[0]))
            ok = False
        last = (e["token"], seen[0])
        passed += ok
    return passed, len(exp["text"]), fails


# ---------- pictures ----------

def runs(row):
    """Start and end of each run of True."""
    d = np.diff(np.concatenate(([0], row.astype(np.int8), [0])))
    return list(zip(np.flatnonzero(d == 1), np.flatnonzero(d == -1)))


def components(mask, min_area):
    """Bounding boxes (x0, y0, x1, y1, area) of 4-connected regions of at least min_area pixels."""
    parent, boxes, prev = [], [], []

    def find(a):
        while parent[a] != a:
            parent[a] = parent[parent[a]]
            a = parent[a]
        return a
    for y in range(mask.shape[0]):
        if not mask[y].any():
            prev = []
            continue
        cur = []
        for a, b in runs(mask[y]):
            k = len(parent)
            parent.append(k)
            boxes.append([a, y, b, y + 1, b - a])
            for pa, pb, pk in prev:
                if pa < b and a < pb:
                    ra, rb = find(pk), find(k)
                    if ra != rb:
                        parent[rb] = ra
            cur.append((a, b, k))
        prev = cur
    merged = {}
    for k, (x0, y0, x1, y1, n) in enumerate(boxes):
        r = find(k)
        if r in merged:
            m = merged[r]
            m[0], m[1], m[2], m[3], m[4] = min(m[0], x0), min(m[1], y0), max(m[2], x1), max(m[3], y1), m[4] + n
        else:
            merged[r] = [x0, y0, x1, y1, n]
    return [tuple(m) for m in merged.values() if m[4] >= min_area]


def flat_regions(img, grey, tol=10, min_area=400):
    """Solid regions of one grey: what a flat test picture leaves on the page and body text never does."""
    mask = np.abs(img.astype(np.int16) - grey) <= tol
    out = []
    for x0, y0, x1, y1, n in components(mask, min_area):
        if n >= 0.9 * (x1 - x0) * (y1 - y0):
            out.append((x0, y0, x1, y1))
    return out


def picture_regions(img, cell=16, dark=245, fill=0.85, min_cells=12):
    """Regions of 16-pixel cells that are nearly all ink. Text at reading sizes never fills a cell, so
    these are pictures. A line drawing on white is not found here; matches_picture finds it when it has
    the page to itself."""
    h, w = img.shape[0] // cell * cell, img.shape[1] // cell * cell
    cells = (img[:h, :w] < dark).reshape(h // cell, cell, w // cell, cell).mean(axis=(1, 3)) >= fill
    return [(x0 * cell, y0 * cell, x1 * cell, y1 * cell) for x0, y0, x1, y1, _ in components(cells, min_cells)]


def ink_box(a):
    ink = np.argwhere(a < 235)
    if len(ink) < 100:
        return None
    (y0, x0), (y1, x1) = ink.min(0), ink.max(0) + 1
    return x0, y0, x1, y1


def matches_picture(img, picture):
    """Whether the page's ink is this picture: a page that shows one picture alone, such as a cover or a
    plate, has an ink box of the shape of the picture's own ink box, and its pixels follow the picture's
    when scaled to it."""
    from PIL import Image
    if "grey" not in picture.info:
        white = Image.new("RGBA", picture.size, (255, 255, 255, 255))
        flat = Image.alpha_composite(white, picture.convert("RGBA")).convert("L")
        picture.info["grey"] = flat
        picture.info["box"] = ink_box(np.asarray(flat))
    page_box, pic_box = ink_box(img), picture.info["box"]
    if page_box is None or pic_box is None:
        return False
    x0, y0, x1, y1 = page_box
    px0, py0, px1, py1 = pic_box
    if abs((x1 - x0) / (y1 - y0) / ((px1 - px0) / (py1 - py0)) - 1) > 0.06:
        return False
    a = img[y0:y1, x0:x1].astype(np.float64)
    b = np.asarray(picture.info["grey"].crop(pic_box).resize((x1 - x0, y1 - y0), Image.BILINEAR), np.float64)
    a, b = a - a.mean(), b - b.mean()
    den = np.sqrt((a * a).sum() * (b * b).sum())
    return den > 0 and (a * b).sum() / den > 0.6


def load_picture(exp, src):
    if not exp.get("epub"):
        return None
    import io
    import zipfile
    from PIL import Image
    try:
        return Image.open(io.BytesIO(zipfile.ZipFile(exp["epub"]).read(src)))
    except Exception:
        return None


def token_page(obs, token, spine):
    if token is None:
        return None
    seen = where(obs, token)
    return seen[0][0] if seen else None


def check_images(exp, obs):
    fails, passed = [], 0
    for e in exp["images"]:
        lo = token_page(obs, e.get("after_token"), e["spine"])
        hi = token_page(obs, e.get("before_token"), e["spine"])
        found = []
        for i, p in enumerate(obs["pages"]):
            img = pixels(p)
            if img is None:
                continue
            if e.get("grey") is not None:
                boxes = flat_regions(img, e["grey"])
            else:
                if p["spine"] != e["spine"]:
                    continue
                boxes = picture_regions(img)
                if not boxes:
                    if "picture" not in e:
                        e["picture"] = load_picture(exp, e["src"])
                    if e["picture"] is not None and matches_picture(img, e["picture"]):
                        boxes = [(0, 0, img.shape[1], img.shape[0])]
            found += [(i, b) for b in boxes]
        if not found:
            fails.append("%s (%s, spine %d) not visible" % (e["id"], e["kind"], e["spine"]))
            continue
        problems = []
        pages_hit = sorted({i for i, _ in found})
        if e.get("grey") is not None:
            if len(found) > 1:
                problems.append("in %d pieces on pages %s" % (len(found), pages_hit))
            i, (x0, y0, x1, y1) = found[0]
            img = pixels(obs["pages"][i])
            want = e["intrinsic"][0] / e["intrinsic"][1]
            got = (x1 - x0) / (y1 - y0)
            if abs(got / want - 1) > 0.04:
                problems.append("aspect %.3f, wanted %.3f" % (got, want))
            if x0 == 0 or y0 == 0 or x1 == img.shape[1] or y1 == img.shape[0]:
                problems.append("touches the page edge, so it may be cut")
        else:
            # A real picture passes on any page between its neighbours; several may share one region.
            inside = [k for k in pages_hit if (lo is None or k >= lo) and (hi is None or k <= hi)]
            i = inside[0] if inside else pages_hit[0]
        spine = obs["pages"][i]["spine"]
        if spine != e["spine"]:
            problems.append("on spine %d, wanted %d" % (spine, e["spine"]))
        if (lo is not None and i < lo) or (hi is not None and i > hi):
            problems.append("on page %d, outside pages %s..%s of its neighbours" % (i, lo, hi))
        if problems:
            fails.append("%s: %s" % (e["id"], "; ".join(problems)))
        else:
            passed += 1
    for e in exp.get("missing_images", []):
        if any(has(p["norm"], e["alt"]) for p in obs["pages"] if p["spine"] == e["spine"]):
            passed += 1
        else:
            fails.append("missing file %s shows neither its alt text %s nor a placeholder text"
                         % (e["src"], e["alt"]))
    return passed, len(exp["images"]) + len(exp.get("missing_images", [])), fails


# ---------- navigation ----------

def label(s):
    return re.sub(r"\s+", " ", s).strip().lower()


def check_toc(exp, obs):
    want = exp["toc"]
    if obs["toc"] is None:
        return 0, len(want), ["no table of contents from this engine"]
    got = obs["toc"]
    fails, passed, j = [], 0, 0
    for e in want:
        # Entries match in order by label; anything skipped over is extra.
        k = next((k for k in range(j, len(got)) if label(got[k]["label"]) == label(e["label"])), None)
        if k is None:
            fails.append("missing entry %r" % e["label"])
            continue
        for x in got[j:k]:
            fails.append("extra entry %r" % x["label"])
        j = k + 1
        g = got[k]
        problems = []
        if g["depth"] != e["depth"]:
            problems.append("depth %d, wanted %d" % (g["depth"], e["depth"]))
        if e["target_token"] is not None:
            if g["landed"] is None:
                problems.append("no destination")
            else:
                if g["spine"] != e["spine"]:
                    problems.append("lands on spine %s, wanted %d" % (g["spine"], e["spine"]))
                if not has(g["landed"], e["target_token"]):
                    problems.append("landed page lacks %s" % e["target_token"])
        if problems:
            fails.append("%r: %s" % (e["label"], "; ".join(problems)))
        else:
            passed += 1
    for x in got[j:]:
        fails.append("extra entry %r" % x["label"])
    return passed, len(want), fails


def link_key(href):
    """What both probes keep of an href: an outside URL whole, otherwise its decoded fragment. Blaze rewrites
    an internal href to `#_doc_fragment_N_ FRAGMENT`, or `#_doc_fragment_N` without a fragment, and puts the
    document's folder before a `mailto:` URL, as in `EPUB/mailto:corporate@oreilly.com`."""
    m = re.match(r"(?:[^/:#]+/)*([a-zA-Z][a-zA-Z0-9+.-]*:.*)$", href)
    if m:
        return m.group(1)
    m = re.match(r"#_doc_fragment_\d+(?:_ (.*))?$", href)
    if m:
        return m.group(1) or ""
    return urllib.parse.unquote(href.partition("#")[2])


def find_link(exp, obs, e):
    """The engine's (spine, ordinal) for an expected link, or None. Ordinals cannot match directly: Sanguine
    lists only the links it shows, so a link the book hides with CSS shifts the later ones, while Blaze lists
    every <a href>. So a link is the n-th one in its spine item with its key, where n counts the book's links
    (`occurrence`, from expect_epub.py) or, for a reference that lists all its links, the expected ones."""
    key = link_key(e["href"])
    n = e.get("occurrence")
    if n is None:
        n = sum(1 for x in exp["links"] if x["spine"] == e["spine"] and x["ordinal"] < e["ordinal"]
                and link_key(x["href"]) == key)
    seen = sorted(k for k, g in obs["links"].items() if k[0] == e["spine"] and link_key(g["href"]) == key)
    return seen[n] if n < len(seen) else None


def check_links(exp, obs):
    want = exp["links"]
    if obs["links"] is None:
        return 0, len(want), ["no links from this engine"]
    fails, passed = [], 0
    for e in want:
        name = "link %d.%d %s" % (e["spine"], e["ordinal"], e["href"])
        k = find_link(exp, obs, e)
        g = obs["links"][k] if k is not None else None
        if g is None:
            fails.append("%s: not found" % name)
            continue
        problems = []
        src = e.get("source_token")
        if src and not has(g["source"], src):
            problems.append("its page lacks %s, so the link is another one" % src)
        if e["target_spine"] is None:
            # Broken or outside the book: the reader stays where it is.
            if g["moved"] and (not src or not has(g["landed"], src)):
                problems.append("moved to spine %s" % g["spine"])
        else:
            if not g["moved"]:
                problems.append("did not move")
            elif e.get("or_next") and g["spine"] == e["target_spine"] + 1:
                # The anchor ends its spine item, so the start of the next one is where it leads.
                if e.get("next_token") and not has(g["landed"], e["next_token"]):
                    problems.append("landed page lacks %s" % e["next_token"])
            elif g["spine"] != e["target_spine"]:
                problems.append("landed on spine %s, wanted %d" % (g["spine"], e["target_spine"]))
            if e.get("target_token") and not has(g["landed"], e["target_token"]):
                problems.append("landed page lacks %s" % e["target_token"])
            if src and not has(g["back"], src):
                problems.append("return page lacks %s" % src)
        if problems:
            fails.append("%s: %s" % (name, "; ".join(problems)))
        else:
            passed += 1
    return passed, len(want), fails


# ---------- naive checks, for contrast ----------

def dark(img):
    """Share of pixels below 128, as tools/bench counts them."""
    return float((img < 128).mean())


def ink(obs):
    """Mean dark share of all drawn pages: what a pixel-density check looks at."""
    vals = [dark(pixels(p)) for p in obs["pages"] if pixels(p) is not None]
    return 100 * sum(vals) / len(vals) if vals else 0.0


def naive(obs):
    """tools/bench's rule applied to every page: exit 0 and each drawn page 1% to 50% dark.
    Returns (passes, pages outside the rule, spine items with no page)."""
    drawn = [p for p in obs["pages"] if pixels(p) is not None]
    outside = sum(1 for p in drawn if not 0.01 <= dark(pixels(p)) <= 0.5)
    empty = sum(1 for p in obs["pages"] if p["blank"])
    return obs["exit"] == 0 and bool(drawn) and outside == 0 and empty == 0, outside, empty


def score(exp, obs):
    ok, outside, empty = naive(obs)
    out = {"naive_pass": ok, "naive_outside": outside, "naive_empty": empty, "exit": obs["exit"],
           "ink": round(ink(obs), 3), "pages": len(obs["pages"])}
    if exp["book"] == "plain.epub":
        # This fixture has only black text on white. Token coverage alone cannot detect a blank draw.
        failures = []
        for i, page in enumerate(obs["pages"]):
            img = pixels(page)
            if img is None or not 0 < dark(img) < 1:
                failures.append(f"page {i} has a missing or blank raster")
        n = len(obs["pages"])
        out["raster"] = {"passed": n - len(failures), "total": n, "failures": failures}
    for name, fn, key in [("text", check_text, "text"), ("images", check_images, "images"),
                          ("toc", check_toc, "toc"), ("links", check_links, "links")]:
        if exp.get(key) is None or (key == "images" and not exp["images"] and not exp.get("missing_images")):
            continue
        p, n, f = fn(exp, obs)
        out[name] = {"passed": p, "total": n, "failures": f}
    return out


def report(exp, res):
    lines = ["%s: %d pages, exit %d, density rule %s (%d pages outside 1-50%% dark, %d spine items empty), %.2f%% dark"
             % (exp["book"], res["pages"], res["exit"], "passes" if res["naive_pass"] else "fails",
                res["naive_outside"], res["naive_empty"], res["ink"])]
    for k in ("text", "raster", "images", "toc", "links"):
        if k in res:
            r = res[k]
            lines.append("  %-7s %d/%d %s" % (k, r["passed"], r["total"], "ok" if r["passed"] == r["total"] else "FAIL"))
            for f in r["failures"][:SHOW]:
                lines.append("          - " + f)
            if len(r["failures"]) > SHOW:
                lines.append("          - and %d more" % (len(r["failures"]) - SHOW))
    return "\n".join(lines)


# ---------- self test ----------

def selftest(exp, obs):
    base = score(exp, obs)
    bad = []

    def expect_fail(name, cat, mutated):
        res = score(exp, mutated)
        before, after = base[cat]["passed"], res[cat]["passed"]
        caught = after < before
        print("%-46s %-6s %s (%d -> %d passed)" % (name, cat, "caught" if caught else "MISSED", before, after))
        if not caught:
            bad.append(name)
        return res

    if base.get("text", {}).get("passed") == base.get("text", {}).get("total"):
        pages = obs["pages"]
        mid = max(i for i, p in enumerate(pages) if p["norm"]) // 2
        if "raster" in base:
            m = copy.deepcopy(obs)
            m["pages"][mid]["img"] = np.full_like(pixels(pages[mid]), 255)
            expect_fail("erase page pixels but keep text", "raster", m)
        m = copy.deepcopy(obs)
        del m["pages"][mid]
        expect_fail("drop page %d" % mid, "text", m)
        m = copy.deepcopy(obs)
        tok = next(e["token"] for e in exp["text"] if has(pages[mid]["norm"], e["token"]))
        m["pages"][mid]["norm"] = re.sub(r"%s.*?(?=K\d{4}|$)" % tok, "", m["pages"][mid]["norm"], count=1)
        expect_fail("drop the paragraph %s" % tok, "text", m)
        m = copy.deepcopy(obs)
        m["pages"].insert(mid, copy.deepcopy(pages[mid]))
        expect_fail("repeat page %d" % mid, "text", m)
        # Swap two neighbouring pages that both start a paragraph; a page inside one paragraph has no token.
        starts = [i for i, p in enumerate(pages) if any(has(p["norm"], e["token"]) for e in exp["text"])]
        a = next(i for i in starts if i >= mid and i + 1 in starts)
        m = copy.deepcopy(obs)
        m["pages"][a], m["pages"][a + 1] = m["pages"][a + 1], m["pages"][a]
        expect_fail("swap pages %d and %d" % (a, a + 1), "text", m)
    if "images" in base and base["images"]["passed"] > 0:
        # A picture lighter than mid-grey has no pixel below 128, so the density rule cannot see it go.
        for e in sorted(exp["images"], key=lambda e: e["grey"] < 128):
            hits = [(i, b) for i, p in enumerate(obs["pages"]) if pixels(p) is not None
                    for b in flat_regions(pixels(p), e["grey"])]
            if len(hits) != 1:
                continue
            i, (x0, y0, x1, y1) = hits[0]
            m = copy.copy(obs)
            m["pages"] = list(obs["pages"])
            page = dict(obs["pages"][i])
            img = pixels(page).copy()
            img[y0:y1, x0:x1] = 255
            page["img"] = img
            m["pages"][i] = page
            res = expect_fail("erase %s (grey %d)" % (e["id"], e["grey"]), "images", m)
            print("%-46s dark %.3f%% -> %.3f%%, density rule %s -> %s" % (
                "", base["ink"], res["ink"], "passes" if base["naive_pass"] else "fails",
                "passes" if res["naive_pass"] else "fails"))
            page = dict(obs["pages"][i])
            img = pixels(page).copy()
            img[y0:y1, x0 + (x1 - x0) * 7 // 10:x1] = 255
            page["img"] = img
            m["pages"][i] = page
            expect_fail("squash %s to 70%% width" % e["id"], "images", m)
            # The picture moves past the paragraph that follows it.
            after = token_page(obs, e["before_token"], e["spine"])
            if after is not None and after > 0:
                m = copy.copy(obs)
                m["pages"] = list(obs["pages"])
                for k in (i, after + 1):
                    if k < len(m["pages"]):
                        page = dict(obs["pages"][k])
                        img = pixels(page).copy()
                        if k == i:
                            img[y0:y1, x0:x1] = 255
                        else:
                            img[y0:y1, x0:x1] = pixels(obs["pages"][i])[y0:y1, x0:x1]
                        page["img"] = img
                        m["pages"][k] = page
                expect_fail("move %s after %s" % (e["id"], e["before_token"]), "images", m)
            break
    if "toc" in base and base["toc"]["passed"] == base["toc"]["total"] and obs["toc"]:
        m = copy.deepcopy(obs)
        del m["toc"][len(m["toc"]) // 2]
        expect_fail("drop a TOC entry", "toc", m)
        m = copy.deepcopy(obs)
        k = max(i for i, t in enumerate(m["toc"]) if t["depth"] > 0)
        m["toc"][k]["depth"] = 0
        expect_fail("flatten TOC entry %r" % m["toc"][k]["label"], "toc", m)
        m = copy.deepcopy(obs)
        want = {label(e["label"]): e["target_token"] for e in exp["toc"]}
        k = next(i for i, t in enumerate(m["toc"]) if t["landed"] and want.get(label(t["label"]))
                 and not has(m["toc"][0]["landed"], want[label(t["label"])]))
        m["toc"][k]["landed"] = m["toc"][0]["landed"]
        expect_fail("land TOC entry %r on the first page" % m["toc"][k]["label"], "toc", m)
    if "links" in base and base["links"]["passed"] > 0 and obs["links"]:
        e = next(e for e in exp["links"] if e["target_token"])
        k = find_link(exp, obs, e)
        m = copy.deepcopy(obs)
        g = m["links"][k]
        g["landed"] = g["source"]
        expect_fail("land %s on its own page" % e["href"], "links", m)
        m = copy.deepcopy(obs)
        g = m["links"][k]
        g["back"] = g["landed"]
        expect_fail("return from %s to the note" % e["href"], "links", m)
    return bad


def summary(paths):
    """One Markdown row per book and engine from `score --json` files."""
    print("| Book | Engine | Exit | Density rule | Text | Nonblank pages | Pictures | TOC | Links |")
    print("| --- | --- | --- | --- | --- | --- | --- | --- | --- |")
    rows = sorted((os.path.basename(p).split("-", 1)[1], os.path.basename(p).split("-", 1)[0], p) for p in paths)
    for _, engine, path in rows:
        r = json.load(open(path, encoding="utf-8"))
        cells = []
        for k in ("text", "raster", "images", "toc", "links"):
            c = r.get(k)
            cells.append("" if c is None else "%d/%d%s" % (c["passed"], c["total"], "" if c["passed"] == c["total"] else " ✗"))
        print("| %s | %s | %d | %s | %s |" % (r["book"], engine, r["exit"], "pass" if r["naive_pass"] else "fail",
                                              " | ".join(cells)))


def main():
    if sys.argv[1] == "summary":
        summary(sys.argv[2:])
        return
    cmd, exp_path, obs_dir = sys.argv[1:4]
    exp = json.load(open(exp_path, encoding="utf-8"))
    obs = load_obs(obs_dir)
    if cmd == "score":
        res = score(exp, obs)
        print(report(exp, res))
        if "--json" in sys.argv:
            res["book"] = exp["book"]
            with open(sys.argv[sys.argv.index("--json") + 1], "w") as f:
                json.dump(res, f, indent=1, ensure_ascii=False)
    elif cmd == "selftest":
        bad = selftest(exp, obs)
        sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
