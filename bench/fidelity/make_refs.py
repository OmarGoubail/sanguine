#!/usr/bin/env python3
"""Writes the fidelity reference EPUBs and their expectations.

usage: python3 -I bench/fidelity/make_refs.py OUT_DIR

Each book NAME gives OUT_DIR/NAME.epub and OUT_DIR/NAME.expect.json. The expectations come from the
same spec that writes the book, never from an engine. Output bytes are fixed: ZIP times are 1980-01-01
and the images come from fixed pixels. Pillow writes the JPEGs, so another Pillow version can change
their bytes but not their content.

Every paragraph carries one token such as K0204 (book 02, paragraph 04). Tokens have digits, so
hyphenation does not split them. Each illustration is one flat grey that body text never fills, so
a checker finds it on the page without knowing how the engine draws.
"""
import io
import json
import os
import sys
import zipfile

from PIL import Image

WORDS = ("the quiet harbour kept its lamps lit while small boats drifted past the old stone wall and "
         "a gull called twice over grey water before evening settled on the roofs of the town").split()


def filler(seed, n):
    """n words, the same for the same seed."""
    out = []
    x = seed * 2654435761 % 4294967296
    for _ in range(n):
        x = (x * 1103515245 + 12345) % 2147483648
        out.append(WORDS[x % len(WORDS)])
    return " ".join(out)


def png(w, h, grey):
    b = io.BytesIO()
    Image.new("L", (w, h), grey).save(b, "PNG", optimize=False)
    return b.getvalue()


def jpeg(w, h, grey):
    b = io.BytesIO()
    Image.new("L", (w, h), grey).save(b, "JPEG", quality=95, subsampling=0)
    return b.getvalue()


XHTML = """<?xml version="1.0" encoding="utf-8"?>
{doctype}
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" lang="en" xml:lang="en">
<head><title>{title}</title></head>
<body>
{body}
</body>
</html>
"""


DOCTYPE2 = '<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.1//EN" "http://www.w3.org/TR/xhtml11/DTD/xhtml11.dtd">'


class Book:
    """Collects chapters, files and expectations for one EPUB."""

    def __init__(self, name, code, version="3.0"):
        self.name, self.code, self.version = name, code, version
        self.chapters = []  # (href, title, body)
        self.files = {}  # path under OEBPS -> (bytes, media type)
        self.paragraphs = 0
        self.expect = {"book": name + ".epub", "version": version, "spine": [], "text": [], "images": [],
                       "missing_images": [], "links": None, "toc": None}
        self.nav = None
        self.ncx = None

    def token(self):
        self.paragraphs += 1
        return "K%02d%02d" % (self.code, self.paragraphs)

    def para(self, spine, words=40, tag="p", attrs="", inside=""):
        """A paragraph whose first word is its token. `inside` goes after the token."""
        t = self.token()
        self.expect["text"].append({"spine": spine, "token": t})
        text = filler(self.code * 1000 + self.paragraphs, words)
        return t, "<%s%s>%s %s%s</%s>" % (tag, attrs, t, inside, text, tag)

    def chapter(self, href, title, parts):
        self.chapters.append((href, title, "\n".join(parts)))
        self.expect["spine"].append("OEBPS/text/" + href)

    def write(self, out):
        manifest, spine = [], []
        for i, (href, title, body) in enumerate(self.chapters):
            manifest.append('<item id="c%d" href="text/%s" media-type="application/xhtml+xml"/>' % (i, href))
            spine.append('<itemref idref="c%d"/>' % i)
        for path, (_, mt) in sorted(self.files.items()):
            iid = path.replace("/", "-").replace(".", "-")
            props = ' properties="nav"' if path == "text/nav.xhtml" else ""
            manifest.append('<item id="%s" href="%s" media-type="%s"%s/>' % (iid, path, mt, props))
        toc_attr = ' toc="text-toc-ncx"' if "text/toc.ncx" in self.files else ""
        meta = ('<meta property="dcterms:modified">2026-12-28T00:00:00Z</meta>' if self.version.startswith("3")
                else "")
        opf = """<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="%s" unique-identifier="id">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
<dc:identifier id="id">urn:sanguine:fidelity:%s</dc:identifier>
<dc:title>Fidelity %s</dc:title><dc:language>en</dc:language>%s
</metadata>
<manifest>
%s
</manifest>
<spine%s>
%s
</spine>
</package>
""" % (self.version, self.name, self.name, meta, "\n".join(manifest), toc_attr, "\n".join(spine))
        entries = [("mimetype", b"application/epub+zip"),
                   ("META-INF/container.xml", b"""<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
<rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>
"""), ("OEBPS/content.opf", opf.encode())]
        for href, title, body in self.chapters:
            # EPUB 2 chapters name the XHTML 1.1 DTD, as real EPUB 2 books do.
            doctype = DOCTYPE2 if self.version.startswith("2") else "<!DOCTYPE html>"
            entries.append(("OEBPS/text/" + href, XHTML.format(doctype=doctype, title=title, body=body).encode()))
        for path, (data, _) in sorted(self.files.items()):
            entries.append(("OEBPS/" + path, data))
        with zipfile.ZipFile(os.path.join(out, self.name + ".epub"), "w") as z:
            for i, (path, data) in enumerate(entries):
                info = zipfile.ZipInfo(path, (1980, 1, 1, 0, 0, 0))
                info.compress_type = zipfile.ZIP_STORED if i == 0 else zipfile.ZIP_DEFLATED
                info.external_attr = 0o644 << 16
                z.writestr(info, data)
        with open(os.path.join(out, self.name + ".expect.json"), "w") as f:
            json.dump(self.expect, f, indent=1, ensure_ascii=False)
            f.write("\n")


def nav_doc(items, extra=""):
    def ol(entries):
        rows = []
        for e in entries:
            label = e["label"].replace("&", "&amp;")
            head = '<a href="%s">%s</a>' % (e["href"], label) if e.get("href") else "<span>%s</span>" % label
            rows.append("<li>%s%s</li>" % (head, ol(e["children"]) if e.get("children") else ""))
        return "<ol>%s</ol>" % "".join(rows)
    body = '<nav epub:type="toc" id="toc"><h1>Contents</h1>%s</nav>\n%s' % (ol(items), extra)
    return XHTML.format(doctype="<!DOCTYPE html>", title="Contents", body=body).encode()


def ncx_doc(items):
    order = [0]

    def points(entries):
        rows = []
        for e in entries:
            order[0] += 1
            label = e["label"].replace("&", "&amp;")
            rows.append('<navPoint id="np%d" playOrder="%d"><navLabel><text>%s</text></navLabel>'
                        '<content src="%s"/>%s</navPoint>'
                        % (order[0], order[0], label, e["href"], points(e.get("children", []))))
        return "".join(rows)
    return ("""<?xml version="1.0" encoding="utf-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
<head><meta name="dtb:uid" content="urn:sanguine:fidelity"/><meta name="dtb:depth" content="3"/></head>
<docTitle><text>Fidelity</text></docTitle>
<navMap>%s</navMap>
</ncx>
""" % points(items)).encode()


def flat_toc(items, spines, depth=0):
    """Expected TOC rows in reading order. A row without href has no target."""
    rows = []
    for e in items:
        href = e.get("href")
        row = {"label": e["label"], "depth": depth, "spine": None, "fragment": None, "target_token": None}
        if href:
            # nav and NCX hrefs are relative to text/, as the chapters are.
            file, _, frag = href.partition("#")
            row.update(spine=spines.index(file), fragment=frag or None, target_token=e["token"])
        rows.append(row)
        rows += flat_toc(e.get("children", []), spines, depth + 1)
    return rows


def plain(out):
    """Control: text only. Every engine that draws text must pass it."""
    b = Book("plain", 1)
    for c in range(3):
        parts = [b.para(c, 0, tag="h1", inside="Chapter %d" % (c + 1))[1]]
        parts += [b.para(c, 45)[1] for _ in range(9)]
        b.chapter("c%d.xhtml" % (c + 1), "Chapter %d" % (c + 1), parts)
    b.files["text/nav.xhtml"] = (nav_doc([{"label": "Chapter 1", "href": "c1.xhtml"}]), "application/xhtml+xml")
    b.write(out)


def images(out):
    """PNG and JPEG illustrations, a plate chapter, an oversized photo and a missing file."""
    b = Book("images", 2)
    spec = [
        # name, kind, width, height, grey, how it sits
        ("wide", "png", 480, 240, 96, "figure"),
        ("tall", "jpeg", 300, 450, 168, "para"),
        ("plate", "jpeg", 600, 800, 136, "plate"),
        ("huge", "jpeg", 2400, 1600, 200, "figure"),
        ("small", "png", 160, 160, 56, "para"),
    ]
    for name, kind, w, h, grey, _ in spec:
        ext = "png" if kind == "png" else "jpg"
        data = png(w, h, grey) if kind == "png" else jpeg(w, h, grey)
        b.files["images/%s.%s" % (name, ext)] = (data, "image/png" if kind == "png" else "image/jpeg")

    def img(spine, name, kind, w, h, grey, before):
        ext = "png" if kind == "png" else "jpg"
        b.expect["images"].append({"id": name, "kind": kind, "spine": spine, "src": "images/%s.%s" % (name, ext),
                                   "intrinsic": [w, h], "grey": grey, "after_token": before, "before_token": None})
        return '<img src="../images/%s.%s" alt="Figure %s"/>' % (name, ext, name)

    def close(token):
        for e in b.expect["images"] + b.expect["missing_images"]:
            if e["before_token"] is None:
                e["before_token"] = token

    # Chapter 1: a figure with caption, then a JPEG inside a paragraph.
    parts = []
    for _ in range(3):
        t, p = b.para(0)
        parts.append(p)
    before = t
    parts.append("<figure>%s<figcaption>" % img(0, *spec[0][:5], before))
    t, cap = b.para(0, 6, tag="span")
    close(t)
    parts[-1] += cap + "</figcaption></figure>"
    t, p = b.para(0)
    parts.append(p)
    parts.append("<p>%s</p>" % img(0, *spec[1][:5], t))
    for _ in range(3):
        t, p = b.para(0)
        close(t)
        parts.append(p)
    b.chapter("c1.xhtml", "Figures", parts)
    # Chapter 2: an illustration alone, as plates and covers come.
    b.chapter("plate.xhtml", "Plate", ['<div class="plate">%s</div>' % img(1, *spec[2][:5], None)])
    # Chapter 3: a photo far larger than the page, a missing file, and a small PNG.
    parts = []
    for _ in range(2):
        t, p = b.para(2)
        parts.append(p)
    parts.append("<div>%s</div>" % img(2, *spec[3][:5], t))
    for _ in range(2):
        t, p = b.para(2)
        close(t)
        parts.append(p)
    b.expect["missing_images"].append({"spine": 2, "src": "images/gone.png", "alt": "ALTGONE7", "after_token": t,
                                       "before_token": None})
    parts.append('<p><img src="../images/gone.png" alt="ALTGONE7"/></p>')
    t, p = b.para(2)
    close(t)
    parts.append(p)
    parts.append("<p>%s</p>" % img(2, *spec[4][:5], t))
    for _ in range(2):
        t, p = b.para(2)
        close(t)
        parts.append(p)
    b.chapter("c3.xhtml", "Photo", parts)
    # The plate has no text either side; mark its neighbours by chapter instead.
    for e in b.expect["images"]:
        if e["id"] == "plate":
            e["after_token"], e["before_token"] = None, None
    b.files["text/nav.xhtml"] = (nav_doc([{"label": "Figures", "href": "c1.xhtml"}]), "application/xhtml+xml")
    b.write(out)


def notes(out):
    """Footnotes and endnotes with links back, a cross-chapter link, a broken one and an external one."""
    b = Book("notes", 3)
    links = []

    def link(spine, ordinal, source, href, tspine, frag, ttoken, kind):
        links.append({"spine": spine, "ordinal": ordinal, "href": href, "kind": kind, "source_token": source,
                      "target_spine": tspine, "fragment": frag, "target_token": ttoken})

    # Chapter 1 (spine 0). Link ordinals count <a href> in document order in each file.
    parts = []
    t, p = b.para(0)
    parts.append(p)
    t1, p = b.para(0, inside='<a epub:type="noteref" id="r1" href="#fn1">1</a> ')
    parts.append(p)
    t2, p = b.para(0, inside='<a epub:type="noteref" id="r2" href="notes.xhtml#en2">2</a> ')
    parts.append(p)
    t3, p = b.para(0, inside='<a id="r3" href="notes.xhtml#en3"><sup>3</sup></a> ')
    parts.append(p)
    t4, p = b.para(0, inside='<a id="r4" href="c2.xhtml#far">see the far section</a> ')
    parts.append(p)
    t5, p = b.para(0, inside='<a id="r5" href="#nowhere">a broken link</a> ')
    parts.append(p)
    t6, p = b.para(0, inside='<a id="r6" href="https://example.org/">an outside link</a> ')
    parts.append(p)
    for _ in range(2):
        parts.append(b.para(0)[1])
    # The footnote: a note token, not body text, so it is checked where its link lands.
    parts.append('<aside epub:type="footnote" id="fn1"><p>N0301 <a href="#r1">Back</a> the footnote text.</p></aside>')
    b.chapter("c1.xhtml", "Notes", parts)
    link(0, 0, t1, "#fn1", 0, "fn1", "N0301", "footnote")
    link(0, 1, t2, "notes.xhtml#en2", 2, "en2", "N0302", "endnote")
    link(0, 2, t3, "notes.xhtml#en3", 2, "en3", "N0303", "endnote-epub2")
    link(0, 3, t4, "c2.xhtml#far", 1, "far", None, "chapter")
    link(0, 4, t5, "#nowhere", None, None, None, "broken")
    link(0, 5, t6, "https://example.org/", None, None, None, "external")
    link(0, 6, "N0301", "#r1", 0, "r1", t1, "return")
    # Chapter 2 (spine 1): the far section starts after more than a page of text.
    parts = [b.para(1, 60)[1] for _ in range(14)]
    tf, p = b.para(1, 30, attrs=' id="far"')
    links[3]["target_token"] = tf
    parts.append(p)
    b.chapter("c2.xhtml", "Far", parts)
    # Notes chapter (spine 2): filler first so the notes land past the first page.
    parts = [b.para(2, 60)[1] for _ in range(14)]
    parts.append('<ol><li id="en2"><p>N0302 <a href="c1.xhtml#r2">Back</a> the second note.</p></li></ol>')
    parts.append(b.para(2, 60)[1])
    parts.append('<p id="en3">N0303 <a href="c1.xhtml#r3">Back</a> the third note, written as EPUB 2 books do.</p>')
    b.chapter("notes.xhtml", "Endnotes", parts)
    link(2, 0, "N0302", "c1.xhtml#r2", 0, "r2", t2, "return")
    link(2, 1, "N0303", "c1.xhtml#r3", 0, "r3", t3, "return")
    b.expect["links"] = links
    b.files["text/nav.xhtml"] = (nav_doc([{"label": "Notes", "href": "c1.xhtml"}]), "application/xhtml+xml")
    b.write(out)


def toc_book(out, name, code, epub2):
    """The same three chapters with an EPUB 3 nav or an EPUB 2 NCX."""
    b = Book(name, code, "2.0" if epub2 else "3.0")
    files = ["c1.xhtml", "c2.xhtml", "c3.xhtml"]
    heads = {}

    def section(spine, key, title, filler_paras):
        parts = []
        t, h = b.para(spine, 0, tag="h2", attrs=' id="%s"' % key if key else "", inside=title)
        heads[key or files[spine]] = t
        parts.append(h)
        parts += [b.para(spine, 60)[1] for _ in range(filler_paras)]
        return parts

    c1 = section(0, None, "Part One", 2) + section(0, "s11", "Opening", 8) + section(0, "s12", "Far", 3)
    c2 = section(1, None, "Part Two", 6) + section(1, "s21", "Nested", 7) + section(1, "s211", "Deeper", 2)
    c3 = section(2, None, "Extras", 6) + section(2, "x31", "Extra", 2)
    for i, parts in enumerate([c1, c2, c3]):
        b.chapter(files[i], "Chapter %d" % (i + 1), parts)
    items = [
        {"label": "Part One", "href": "c1.xhtml", "token": heads["c1.xhtml"], "children": [
            {"label": "1.1 Opening", "href": "c1.xhtml#s11", "token": heads["s11"]},
            {"label": "1.2 Far Section", "href": "c1.xhtml#s12", "token": heads["s12"]}]},
        {"label": "Part Two & Café", "href": "c2.xhtml", "token": heads["c2.xhtml"], "children": [
            {"label": "2.1 Nested", "href": "c2.xhtml#s21", "token": heads["s21"], "children": [
                {"label": "2.1.1 Deeper", "href": "c2.xhtml#s211", "token": heads["s211"]}]}]},
        # EPUB 3 allows a heading without a link; NCX does not, so the EPUB 2 book links it.
        {"label": "Extras", "href": "c3.xhtml" if epub2 else None, "token": heads["c3.xhtml"], "children": [
            {"label": "3.1 Extra", "href": "c3.xhtml#x31", "token": heads["x31"]}]},
    ]
    if epub2:
        b.files["text/toc.ncx"] = (ncx_doc(items), "application/x-dtbncx+xml")
    else:
        # Landmarks and page lists are navigation too, but not the table of contents.
        extra = ('<nav epub:type="landmarks" hidden=""><ol><li><a epub:type="bodymatter" href="c1.xhtml">Start</a>'
                 '</li></ol></nav><nav epub:type="page-list" hidden=""><ol><li><a href="c2.xhtml#s21">7</a></li>'
                 '</ol></nav>')
        b.files["text/nav.xhtml"] = (nav_doc(items, extra), "application/xhtml+xml")
    b.expect["toc"] = flat_toc(items, files)
    b.write(out)


def main():
    out = sys.argv[1]
    os.makedirs(out, exist_ok=True)
    plain(out)
    images(out)
    notes(out)
    toc_book(out, "toc3", 4, False)
    toc_book(out, "toc2", 5, True)


if __name__ == "__main__":
    main()
