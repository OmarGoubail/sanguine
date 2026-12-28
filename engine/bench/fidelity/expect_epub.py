#!/usr/bin/env python3
"""Derives fidelity expectations for any EPUB from its own source files, for check.py.

usage: python3 -I bench/fidelity/expect_epub.py BOOK.epub OUT.expect.json [TOKENS_PER_SPINE [LINKS [IMAGES]]]
       python3 -I bench/fidelity/expect_epub.py --agree BOOK.epub GENERATED.expect.json

--agree derives expectations for a reference book and checks that its TOC rows, link targets and
image placements match the ones make_refs.py wrote, so the deriver is tested on books with known content.

It reads the package, the spine documents and the EPUB 3 nav (or the NCX when there is no nav). No
engine is involved. Text tokens are words of 7 or more letters that occur once in the whole book,
sampled evenly through each spine item (default 25 per item), so each can show on one page only.
Only words in scripts that separate words with spaces count, since Japanese or Chinese text has
none. Images under 64 pixels a side are counted in small_images and not checked. Text inside SVG is drawn as a picture, so an inline SVG is expected as a picture and its text is
not expected as page text; an image in the spine is expected as a picture too. Links (default 40,
sampled through the book) carry the last unique word in the 25 before the
link and the first unique word in the 12 after the target, when there are such words. A picture of 64
pixels a side or more can fill the rest of a page, so neither word reaches past one; nor does a source
word reach back into a table or across a horizontal rule. A link to an anchor that ends its spine item may also land at the start of
the next item (or_next, with that item's next_token). Images (default 30) carry their size and the sampled
tokens either side.

The tokens ignore CSS: text or a link that the book hides with a class shows up as expected. check.py
prints each failure, so read them before blaming an engine.
"""
import io
import json
import os
import posixpath
import re
import sys
import urllib.parse
import xml.etree.ElementTree as ET
import zipfile
from html.parser import HTMLParser

VOID = {"area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr"}
SKIP = {"head", "script", "style", "title"}
# Text runs on across these tags, so `<a>Manifestation</a>s` is one word, as a reader shows it.
INLINE = {"a", "abbr", "b", "bdi", "bdo", "big", "cite", "code", "data", "del", "dfn", "em", "font", "i", "ins",
          "kbd", "mark", "q", "s", "samp", "small", "span", "strike", "strong", "sub", "sup", "time", "tt", "u", "var"}
WORD = re.compile(r"[^\W\d_]+", re.UNICODE)
# Tokens come only from scripts that put spaces between words (Latin, Greek, Cyrillic, Hebrew, Arabic);
# a run of Japanese is a whole sentence.
SPACED = re.compile(r"^[A-Za-z\u00c0-\u024f\u0370-\u03ff\u0400-\u04ff\u0590-\u05ff\u0600-\u06ff]+$")


def words(text):
    # Soft hyphens and zero-width spaces sit inside words.
    return WORD.findall(text.replace("\u00ad", "").replace("\u200b", ""))


class Doc(HTMLParser):
    """Visible words of one XHTML file, with where ids, links and images sit among them."""

    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.words, self.ids, self.links, self.images = [], {}, [], []
        self.source_breaks = []  # section dividers and table ends
        self.stack = []  # (tag, hides, in svg)
        self.hidden = 0
        self.svg = 0  # text inside SVG is drawn as a picture, not as page text
        self.run = ""  # visible text since the last tag that parts words

    def flush(self):
        self.words += words(self.run)
        self.run = ""

    def start(self, tag, attrs, closes):
        if tag not in INLINE:
            self.flush()
        # A tag inside a word, as in `<a>Manifestation</a>s`, sits at that word.
        begun = words(self.run)
        at = len(self.words) + len(begun) - (1 if begun and WORD.match(self.run.replace("\u00ad", "")[-1:]) else 0)
        a = dict(attrs)
        hides = tag in SKIP or "hidden" in a or re.search(r"display\s*:\s*none", a.get("style") or "") is not None
        for key in ("id", "name") if tag == "a" else ("id",):
            if a.get(key) and a[key] not in self.ids:
                self.ids[a[key]] = at
        if not self.hidden and not hides:
            if tag == "hr":
                self.source_breaks.append(at)
            if tag == "a" and a.get("href"):
                self.links.append((a["href"], at))
            if tag == "img" and a.get("src"):
                self.images.append((a["src"], at, a.get("alt") or ""))
            if tag == "image":
                src = a.get("xlink:href") or a.get("href")
                if src:
                    self.images.append((src, at, ""))
            elif tag == "svg" and not self.svg:
                self.images.append((None, at, ""))
        if not closes and tag not in VOID:
            self.stack.append((tag, hides, tag == "svg"))
            self.hidden += hides
            self.svg += tag == "svg"

    def handle_starttag(self, tag, attrs):
        self.start(tag, attrs, False)

    def handle_startendtag(self, tag, attrs):
        self.start(tag, attrs, True)

    def handle_endtag(self, tag):
        if tag not in INLINE:
            self.flush()
        if tag == "table" and not self.hidden:
            self.source_breaks.append(len(self.words))
        for i in range(len(self.stack) - 1, -1, -1):
            if self.stack[i][0] == tag:
                for _, hides, svg in self.stack[i:]:
                    self.hidden -= hides
                    self.svg -= svg
                del self.stack[i:]
                return

    def handle_data(self, data):
        if not self.hidden and not self.svg:
            self.run += data


def parse(raw):
    d = Doc()
    d.feed(raw.decode("utf-8", "replace"))
    d.close()
    d.flush()
    return d


def link_key(href):
    """An outside URL whole, otherwise the decoded fragment; check.py finds an engine's link by the same key."""
    if re.match(r"[a-zA-Z][a-zA-Z0-9+.-]*:", href):
        return href
    return urllib.parse.unquote(href.partition("#")[2])


def resolve(base, href):
    """Archive path and fragment of href inside the file at base; (None, None) for an outside URL."""
    if re.match(r"[a-zA-Z][a-zA-Z0-9+.-]*:", href):
        return None, None
    file, _, frag = href.partition("#")
    file = urllib.parse.unquote(file)
    frag = urllib.parse.unquote(frag) or None
    path = posixpath.normpath(posixpath.join(posixpath.dirname(base), file)) if file else base
    return path, frag


def nav_rows(raw, base, spine, docs, after):
    """TOC rows from the nav document's toc list."""
    rows = []

    class Nav(HTMLParser):
        def __init__(self):
            super().__init__(convert_charrefs=True)
            self.on = 0  # depth of tags inside the toc nav
            self.depth = -1
            self.cur = None

        def handle_starttag(self, tag, attrs):
            a = dict(attrs)
            if not self.on:
                if tag == "nav" and "toc" in (a.get("epub:type") or "").split():
                    self.on = 1
                return
            if tag not in VOID:
                self.on += 1
            if tag == "ol":
                self.depth += 1
            if tag in ("a", "span") and self.cur is None:
                self.cur = {"label": "", "depth": self.depth, "href": a.get("href")}

        def handle_endtag(self, tag):
            if not self.on:
                return
            if tag in ("a", "span") and self.cur is not None:
                rows.append(self.cur)
                self.cur = None
            if tag == "ol":
                self.depth -= 1
            self.on -= 1

        def handle_data(self, data):
            if self.cur is not None:
                self.cur["label"] += data
    n = Nav()
    n.feed(raw.decode("utf-8", "replace"))
    return [row(r["label"], r["depth"], r["href"], base, spine, docs, after) for r in rows]


def ncx_rows(raw, base, spine, docs, after):
    ns = {"n": "http://www.daisy.org/z3986/2005/ncx/"}
    root = ET.fromstring(raw)
    rows = []

    def walk(el, depth):
        for p in el.findall("n:navPoint", ns):
            text = p.find("n:navLabel/n:text", ns)
            src = p.find("n:content", ns)
            rows.append(row(text.text if text is not None and text.text else "", depth,
                            src.get("src") if src is not None else None, base, spine, docs, after))
            walk(p, depth + 1)
    walk(root.find("n:navMap", ns), 0)
    return rows


def row(label, depth, href, base, spine, docs, after):
    r = {"label": re.sub(r"\s+", " ", label).strip(), "depth": depth, "spine": None, "fragment": None,
         "target_token": None}
    if href:
        path, frag = resolve(base, href)
        if path in spine:
            r.update(spine=spine.index(path), fragment=frag, target_token=after(path, frag))
    return r


def agree(book, generated):
    """Exit 1 when derived TOC rows, links or images differ from the generator's."""
    import tempfile
    gen = json.load(open(generated, encoding="utf-8"))
    with tempfile.TemporaryDirectory() as t:
        sys.argv = [sys.argv[0], book, os.path.join(t, "d.json"), "25", "1000", "1000"]
        main()
        der = json.load(open(os.path.join(t, "d.json"), encoding="utf-8"))
    bad = []
    if gen["toc"] is not None:
        keys = ("label", "depth", "spine", "fragment")
        g = [tuple(r[k] for k in keys) for r in gen["toc"]]
        d = [tuple(r[k] for k in keys) for r in der["toc"] or []]
        if g != d:
            bad.append("toc: generated %s, derived %s" % (g, d))
    if gen["links"] is not None:
        # A link that goes nowhere has no target, whatever fragment it names.
        def key(r):
            return r["spine"], r["ordinal"], r["target_spine"], r["fragment"] if r["target_spine"] is not None else None
        g = sorted(key(r) for r in gen["links"])
        d = sorted(key(r) for r in der["links"])
        if g != d:
            bad.append("links: generated %s, derived %s" % (g, d))
    g = sorted((r["spine"], r["src"].rsplit("/", 1)[-1], tuple(r["intrinsic"])) for r in gen["images"])
    d = sorted((r["spine"], r["src"].rsplit("/", 1)[-1], tuple(r["intrinsic"])) for r in der["images"])
    if g != d:
        bad.append("images: generated %s, derived %s" % (g, d))
    for b in bad:
        print("DISAGREE " + b)
    print("%s: derived expectations %s the generator" % (gen["book"], "differ from" if bad else "agree with"))
    sys.exit(1 if bad else 0)


def main():
    book, out = sys.argv[1], sys.argv[2]
    per_spine = int(sys.argv[3]) if len(sys.argv) > 3 else 25
    most_links = int(sys.argv[4]) if len(sys.argv) > 4 else 40
    most_images = int(sys.argv[5]) if len(sys.argv) > 5 else 30
    z = zipfile.ZipFile(book)
    names = set(z.namelist())
    container = ET.fromstring(z.read("META-INF/container.xml"))
    opf_path = container.find(".//{*}rootfile").get("full-path")
    opf = ET.fromstring(z.read(opf_path))
    version = opf.get("version", "")
    items = {}
    for it in opf.find("{*}manifest"):
        items[it.get("id")] = (posixpath.normpath(posixpath.join(posixpath.dirname(opf_path),
                                                                  urllib.parse.unquote(it.get("href")))),
                               it.get("media-type"), (it.get("properties") or "").split())
    spine_el = opf.find("{*}spine")
    spine = [items[r.get("idref")][0] for r in spine_el if r.get("idref") in items]
    kinds = {path: mt for path, mt, _ in items.values()}
    docs = {}
    for p in spine:
        if kinds.get(p, "").startswith("image/"):
            # A picture in the spine is a page that shows that picture.
            d = parse(b"")
            d.images.append((posixpath.basename(p), 0, ""))
            docs[p] = d
        else:
            docs[p] = parse(z.read(p)) if p in names else parse(b"")
    from PIL import Image

    def size(path):
        """A picture's pixel size; None when it is missing or PIL cannot read it, such as an SVG file."""
        if path not in names or kinds.get(path) == "image/svg+xml":
            return None
        try:
            return Image.open(io.BytesIO(z.read(path))).size
        except Exception:
            return None

    # Where in each spine item a picture big enough to fill a page sits. An icon under 64 pixels a side cannot;
    # an inline SVG or a picture of unknown size may.
    plates = {}
    for p in spine:
        plates[p] = []
        for src, at, _ in docs[p].images:
            path = resolve(p, src)[0] if src else None
            wh = size(path) if path else None
            if (path is None or path in names) and (wh is None or min(wh) >= 64):
                plates[p].append(at)
    counts = {}
    for d in docs.values():
        for w in d.words:
            counts[w.lower()] = counts.get(w.lower(), 0) + 1

    def unique(w):
        return len(w) >= 7 and SPACED.match(w) is not None and counts[w.lower()] == 1

    # A target's token must sit near the anchor, or it may fall on the next page. A picture after the anchor
    # can fill the rest of the page, so the token comes before any picture.
    def after(path, frag, reach=12):
        d = docs[path]
        at = d.ids.get(frag, 0) if frag else 0
        if frag and frag not in d.ids:
            return None
        end = min([at + reach] + [k for k in plates[path] if k >= at])
        return next((w for w in d.words[at:end] if unique(w)), None)

    exp = {"book": book.rsplit("/", 1)[-1], "epub": os.path.abspath(book), "version": version, "spine": spine, "text": [], "images": [],
           "missing_images": [], "links": [], "toc": None, "derived": True}
    sampled = {}
    for i, p in enumerate(spine):
        d = docs[p]
        cand = [(k, w) for k, w in enumerate(d.words) if unique(w)]
        step = max(1, len(cand) // per_spine)
        picks = cand[::step][:per_spine]
        sampled[p] = picks
        exp["text"] += [{"spine": i, "token": w} for _, w in picks]

    # Links, sampled through the book.
    # `occurrence` counts the earlier links of the spine item with the same key, by which check.py finds this one.
    every = []
    for i, p in enumerate(spine):
        occurrences = {}
        for k, (href, at) in enumerate(docs[p].links):
            key = link_key(href)
            n = occurrences.get(key, 0)
            every.append((i, p, k, href, at, n))
            occurrences[key] = n + 1
    step = max(1, len(every) // most_links)
    for i, p, k, href, at, occurrence in every[::step][:most_links]:
        d = docs[p]
        # A picture or a table between the source token and the link can fill the rest of a page.
        start = max([at - 25] + [x for x in d.source_breaks + plates[p] if x <= at])
        before = [w for w in d.words[max(0, start):at] if unique(w)]
        source = before[-1] if before else None
        path, frag = resolve(p, href)
        e = {"spine": i, "ordinal": k, "occurrence": occurrence, "href": href, "kind": "", "source_token": source,
             "target_spine": None, "fragment": frag, "target_token": None}
        if path is None:
            e["kind"] = "external"
        elif path not in spine:
            continue  # a file outside the spine; readers differ, so it is not checked
        elif frag and frag not in docs[path].ids:
            e["kind"] = "broken"
        else:
            e.update(kind="internal", target_spine=spine.index(path), target_token=after(path, frag))
            t = docs[path]
            end = t.ids[frag] if frag else 0
            if end == len(t.words) and not any(x >= end for x in plates[path]) and e["target_spine"] + 1 < len(spine):
                # Nothing shows after the anchor, so a reader may show the start of the next spine item.
                e.update(or_next=True, next_token=after(spine[e["target_spine"] + 1], None))
        exp["links"].append(e)

    # Images in the spine documents, with the sampled tokens either side.
    for i, p in enumerate(spine):
        for k, (src, at, alt) in enumerate(docs[p].images):
            if len(exp["images"]) >= most_images:
                break
            path = resolve(p, src)[0] if src else None
            e = {"id": "%d.%d:%s" % (i, k, posixpath.basename(src) if src else "inline-svg"), "kind": "real",
                 "spine": i, "src": path, "grey": None, "intrinsic": None,
                 "after_token": next((w for kk, w in reversed(sampled[p]) if kk <= at), None),
                 "before_token": next((w for kk, w in sampled[p] if kk > at), None)}
            if path is not None:
                if path not in names:
                    continue
                if kinds.get(path) != "image/svg+xml":
                    try:
                        e["intrinsic"] = list(Image.open(io.BytesIO(z.read(path))).size)
                    except Exception:
                        continue  # a file PIL cannot size
                    if min(e["intrinsic"]) < 64:
                        exp["small_images"] = exp.get("small_images", 0) + 1
                        continue  # an icon this small leaves too little ink to find
            exp["images"].append(e)

    nav = next((path for path, mt, props in items.values() if "nav" in props), None)
    ncx = items.get(spine_el.get("toc"), (None,))[0] or next(
        (path for path, mt, _ in items.values() if mt == "application/x-dtbncx+xml"), None)
    if nav and nav in names:
        exp["toc"] = nav_rows(z.read(nav), nav, spine, docs, after)
        exp["toc_source"] = nav
    elif ncx and ncx in names:
        exp["toc"] = ncx_rows(z.read(ncx), ncx, spine, docs, after)
        exp["toc_source"] = ncx
    with open(out, "w") as f:
        json.dump(exp, f, indent=1, ensure_ascii=False)
        f.write("\n")
    print("%s: spine %d, tokens %d, links %d, images %d, toc %s" % (exp["book"], len(spine), len(exp["text"]),
          len(exp["links"]), len(exp["images"]), len(exp["toc"]) if exp["toc"] is not None else "none"))


if __name__ == "__main__":
    if sys.argv[1] == "--agree":
        agree(sys.argv[2], sys.argv[3])
    main()
