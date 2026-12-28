"""Writes small, synthetic EPUB fixtures and a disposable Calibre library built from them.

Usage: python3 -I test/make_fixtures.py OUT_DIR
Nothing here reads a real library. Calibre's own `calibredb` builds the fixture library when it is installed.
"""
import os, shutil, struct, subprocess, sys, zipfile, zlib

def png(r, g, b):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xffffffff)
    raw = b"".join(b"\x00" + bytes([r, g, b]) * 8 for _ in range(8))
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 8, 8, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")

def epub(path, title, authors, ident, language="en", version="3.0", cover=None, series=None, description="", chapters=3, publisher="Fixture Press", big=False):
    creators = "".join(f"<dc:creator>{a}</dc:creator>" for a in authors)
    meta = []
    items = []
    if cover:
        if version.startswith("3"):
            items.append('<item id="cover" href="images/cover.png" media-type="image/png" properties="cover-image"/>')
        else:
            items.append('<item id="cover-img" href="images/cover.png" media-type="image/png"/>')
            meta.append('<meta name="cover" content="cover-img"/>')
    if series:
        meta.append(f'<meta name="calibre:series" content="{series[0]}"/><meta name="calibre:series_index" content="{series[1]}"/>')
    title_xml = f"<dc:title>{title}</dc:title>" if title else ""
    chapter_items = "".join(f'<item id="c{i}" href="text/c{i}.xhtml" media-type="application/xhtml+xml"/>' for i in range(chapters))
    spine = "".join(f'<itemref idref="c{i}"/>' for i in range(chapters))
    nav = '<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>' if version.startswith("3") else ""
    opf = f"""<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="{version}" unique-identifier="id">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:opf="http://www.idpf.org/2007/opf">
{title_xml}{creators}<dc:language>{language}</dc:language><dc:identifier id="id">{ident}</dc:identifier>
<dc:publisher>{publisher}</dc:publisher><dc:date>2001-02-03</dc:date><dc:description>{description}</dc:description>{''.join(meta)}
</metadata><manifest>{nav}{''.join(items)}{chapter_items}</manifest><spine>{spine}</spine></package>"""
    with zipfile.ZipFile(path, "w") as z:
        z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip", compress_type=zipfile.ZIP_STORED)
        z.writestr("META-INF/container.xml", '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>', compress_type=zipfile.ZIP_DEFLATED)
        z.writestr("OEBPS/content.opf", opf, compress_type=zipfile.ZIP_DEFLATED)
        if nav:
            z.writestr("OEBPS/nav.xhtml", '<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><body><nav epub:type="toc"><ol><li><a href="text/c0.xhtml">One</a></li></ol></nav></body></html>', compress_type=zipfile.ZIP_DEFLATED)
        if cover:
            z.writestr("OEBPS/images/cover.png", png(*cover), compress_type=zipfile.ZIP_STORED)
        if big:
            import random
            rng = random.Random(7)
            words = " ".join("".join(rng.choice("abcdefghijklmnopqrstuvwxyz") for _ in range(rng.randint(2, 9))) for _ in range(120000))
            z.writestr("OEBPS/text/c0.xhtml", f'<html xmlns="http://www.w3.org/1999/xhtml"><body><p>{words}</p></body></html>', compress_type=zipfile.ZIP_STORED)
        for i in range(1 if big else 0, chapters):
            body = "".join(f"<p>{title or 'Untitled'} chapter {i} paragraph {j}. " + "Words " * 40 + "</p>" for j in range(60))
            z.writestr(f"OEBPS/text/c{i}.xhtml", f'<html xmlns="http://www.w3.org/1999/xhtml"><head><title>c{i}</title></head><body><h1>Chapter {i}</h1>{body}</body></html>', compress_type=zipfile.ZIP_DEFLATED)

def main(out):
    books = os.path.join(out, "epubs")
    os.makedirs(books, exist_ok=True)
    specs = [
        ("big-short.epub", dict(title="The Big Short", authors=["Michael Lewis"], ident="urn:isbn:9780393072235", cover=(200, 30, 30), description="<p>A &amp; B on the <b>bubble</b>.</p>")),
        ("liars-poker.epub", dict(title="Liar's Poker", authors=["Michael Lewis"], ident="urn:uuid:3f0c2c64-8a5c-4f2a-9f9e-1b2c3d4e5f60", version="2.0", cover=(30, 30, 200))),
        ("random-walk.epub", dict(title="A Random Walk Down Wall Street", authors=["Burton G. Malkiel"], ident="urn:isbn:9781324002185", series=("Investing", "2"))),
        ("selfish-gene.epub", dict(title="The Selfish Gene", authors=["Richard Dawkins"], ident="urn:isbn:9780198788607", cover=(30, 160, 30), big=True)),
        ("strategy-of-conflict.epub", dict(title="The Strategy of Conflict", authors=["Thomas C. Schelling"], ident="urn:isbn:9780674840317")),
        ("arabic.epub", dict(title="كتاب الاختبار", authors=["مؤلف تجريبي"], ident="urn:uuid:0b6e9a0e-2d36-4a4e-9a51-2f1b7c3a9d11", language="ar")),
        ("two-authors.epub", dict(title="Thinking Strategically", authors=["Avinash Dixit", "Barry Nalebuff"], ident="urn:isbn:9780393310351")),
        ("untitled.epub", dict(title=None, authors=[], ident="urn:uuid:77777777-7777-4777-8777-777777777777")),
    ]
    for name, spec in specs:
        epub(os.path.join(books, name), **spec)
    with open(os.path.join(books, "not-an-epub.epub"), "wb") as f:
        f.write(b"PK\x03\x04 this is not a zip archive")
    # A disposable Calibre library holding five of the books, with tags, a series and an identifier.
    calibredb = shutil.which("calibredb")
    if not calibredb:
        print("calibredb not found; skipping the Calibre fixture", file=sys.stderr)
        return
    lib = os.path.join(out, "calibre-library")
    shutil.rmtree(lib, ignore_errors=True)
    os.makedirs(lib)
    env = dict(os.environ, CALIBRE_CONFIG_DIRECTORY=os.path.join(out, "calibre-config"), QT_QPA_PLATFORM="offscreen")
    def db(*args):
        return subprocess.run([calibredb, "--with-library", lib, *args], env=env, check=True, capture_output=True, text=True).stdout
    for name, tags in [("big-short.epub", "Finance,Non-fiction"), ("liars-poker.epub", "Finance"), ("random-walk.epub", "Finance,Investing"),
                       ("selfish-gene.epub", "Non-fiction,Science"), ("arabic.epub", "Fiction")]:
        db("add", "--tags", tags, os.path.join(books, name))
    db("set_metadata", "1", "--field", "comments:<p>Edited in Calibre.</p>", "--field", "identifiers:isbn:9780393072235,goodreads:123")
    db("set_metadata", "3", "--field", "series:Investing Classics", "--field", "series_index:2")
    # Reading data, written through Calibre's own API so the rows look like the viewer's.
    script = os.path.join(out, "calibre-annotations.py")
    with open(script, "w") as f:
        f.write(CALIBRE_SCRIPT)
    subprocess.run(["calibre-debug", script, "--", lib], env=env, check=True, capture_output=True)
    print(db("list", "--fields", "id,title,authors,tags,series"))

CALIBRE_SCRIPT = """
import sys
from calibre.library import db
lib = sys.argv[-1]
api = db(lib).new_api
def hl(uuid, text, note, color, spine, ts):
    return dict(type="highlight", uuid=uuid, highlighted_text=text, notes=note, spine_index=spine, spine_name="text/c%d.xhtml" % spine,
                start_cfi="/4/2/%d:0" % (spine * 2 + 2), end_cfi="/4/2/%d:20" % (spine * 2 + 2),
                style=dict(kind="color", type="builtin", which=color), timestamp=ts)
api.merge_annotations_for_book(1, "EPUB", [
    hl("hl-big-1", "The Big Short chapter 1 paragraph 0.", "Housing bubble starts here", "yellow", 1, "2024-03-01T10:00:00.000Z"),
    hl("hl-big-2", "The Big Short chapter 2 paragraph 3.", "", "green", 2, "2024-03-02T10:00:00.000Z"),
    dict(type="bookmark", title="Where Burry appears", pos="epubcfi(/6/4!/4/2:0)", pos_type="epubcfi", timestamp="2024-03-03T10:00:00.000Z", uuid="bm-big-1"),
], user_type="web", user="*")
api.merge_annotations_for_book(4, "EPUB", [hl("hl-gene-1", "The Selfish Gene chapter 1 paragraph 5.", "Replicators", "purple", 1, "2024-04-01T10:00:00.000Z")], user_type="local", user="viewer")
api.set_last_read_position(1, "EPUB", user="*", device="phone", cfi="/6/4!/4/2:0", epoch=1709287200.0, pos_frac=0.42)
api.set_last_read_position(4, "EPUB", user="_", device="_", cfi="/6/2!/4/10:0", epoch=1711962000.0, pos_frac=0.17)
"""

if __name__ == "__main__":
    main(sys.argv[1])
