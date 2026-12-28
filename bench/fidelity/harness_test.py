"""Checks the fidelity harness itself on small books whose layout is known, with no engine.

usage: python3 -I bench/fidelity/harness_test.py

Each case derives expectations for a small EPUB with expect_epub.py, writes an observation as a probe would,
and scores it with check.py. A faithful observation must pass. Each fault, the same observation damaged the
way a reader would notice, must fail. It exits 1 and names each case that does not hold.
"""
import io
import json
import os
import subprocess
import sys
import tempfile
import zipfile

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import check  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
bad = []


def png(w, h):
    from PIL import Image
    out = io.BytesIO()
    Image.new("L", (w, h), 128).save(out, "PNG")
    return out.getvalue()


def epub(dir, chapters, files=None, css=""):
    """A book with one spine item per chapter body and an EPUB 3 nav that lists every chapter."""
    os.makedirs(dir, exist_ok=True)
    path = os.path.join(dir, "t.epub")
    z = zipfile.ZipFile(path, "w")
    z.writestr("mimetype", "application/epub+zip")
    z.writestr("META-INF/container.xml", '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:'
               'opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/p.opf" media-type="application/'
               'oebps-package+xml"/></rootfiles></container>')
    items = ['<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>',
             '<item id="css" href="s.css" media-type="text/css"/>']
    refs, nav = [], []
    for i, body in enumerate(chapters):
        items.append('<item id="c%d" href="c%d.xhtml" media-type="application/xhtml+xml"/>' % (i, i))
        refs.append('<itemref idref="c%d"/>' % i)
        nav.append('<li><a href="c%d.xhtml">Part %d</a></li>' % (i, i))
        z.writestr("OEBPS/c%d.xhtml" % i, '<html xmlns="http://www.w3.org/1999/xhtml"><head><link rel="stylesheet" '
                   'href="s.css"/></head><body>%s</body></html>' % body)
    for name, data in (files or {}).items():
        items.append('<item id="%s" href="%s" media-type="image/png"/>' % (name.replace(".", "_"), name))
        z.writestr("OEBPS/" + name, data)
    z.writestr("OEBPS/s.css", css)
    z.writestr("OEBPS/nav.xhtml", '<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/'
               'ops"><body><nav epub:type="toc"><ol>%s</ol></nav></body></html>' % "".join(nav))
    z.writestr("OEBPS/p.opf", '<package xmlns="http://www.idpf.org/2007/opf" version="3.0"><manifest>%s</manifest>'
               '<spine>%s</spine></package>' % ("".join(items), "".join(refs)))
    z.close()
    return path


def derive(book):
    out = book + ".expect.json"
    subprocess.run([sys.executable, "-I", os.path.join(HERE, "expect_epub.py"), book, out, "25", "1000", "1000"],
                   check=True, stdout=subprocess.DEVNULL)
    return json.load(open(out, encoding="utf-8"))


def observe(dir, pages, links=(), toc=()):
    """pages: (spine, text); links: (spine, ordinal, href, source, moved, spine, landed, back); toc: (depth,
    label, spine, landed). Texts become files the way the probes write them."""
    os.makedirs(dir)
    n = [0]

    def put(text):
        if text is None:
            return "-"
        n[0] += 1
        open(os.path.join(dir, "t%d.txt" % n[0]), "w", encoding="utf-8").write(text)
        return "t%d.txt" % n[0]
    rows = ["%d\t%d\t-\t-\t-\t%s" % (s, k, put(t)) for k, (s, t) in enumerate(pages)]
    open(os.path.join(dir, "pages.tsv"), "w", encoding="utf-8").write("\n".join(rows) + "\n")
    rows = ["%d\t%d\t%s\t%s\t%d\t%d\t%s\t%s" % (s, o, h, put(a), m, ls, put(b), put(c))
            for s, o, h, a, m, ls, b, c in links]
    open(os.path.join(dir, "links.tsv"), "w", encoding="utf-8").write("".join(r + "\n" for r in rows))
    rows = ["%d\t%s\t%d\t%s" % (d, lab, s, put(t)) for d, lab, s, t in toc]
    open(os.path.join(dir, "toc.tsv"), "w", encoding="utf-8").write("".join(r + "\n" for r in rows))
    return check.load_obs(dir)


def expect(name, cond):
    print("%-72s %s" % (name, "ok" if cond else "WRONG"))
    if not cond:
        bad.append(name)


def failures(exp, obs, cat):
    r = check.score(exp, obs)[cat]
    return r["total"] - r["passed"], r["failures"]


def links_case(t):
    # Chapter 0 hides its second link with a class, as internallinks.epub hides its notes. The deriver reads no
    # stylesheet, so it expects that link; Sanguine lists only the links it shows, Blaze lists every <a href>.
    body = ('<p>Opening paragraph mentions Albatross <a href="c1.xhtml#a">first</a>'
            '<span class="note"><a href="http://example.org/hidden">hidden</a></span>, then Bowsprit '
            '<a href="c1.xhtml#b">second</a> and Capstan <a href="c1.xhtml#b">again</a>.</p>')
    target = '<p id="a">Destination Albacore here.</p><p id="b">Destination Barnacle here.</p>'
    exp = derive(epub(t, [body, target], css="span.note { display: none }"))
    src = "Opening paragraph mentions Albatross first, then Bowsprit second and Capstan again."
    dest = "Destination Albacore here. Destination Barnacle here."
    pages = [(0, src), (1, dest)]
    shown = [(0, 0, "c1.xhtml#a", src, 1, 1, dest, src), (0, 1, "c1.xhtml#b", src, 1, 1, dest, src),
             (0, 2, "c1.xhtml#b", src, 1, 1, dest, src)]
    n, f = failures(exp, observe(t + "/s", pages, shown), "links")
    expect("links: a link hidden by CSS shifts no later link (Sanguine)",
           n == 1 and "hidden: not found" in f[0])
    blaze = [(0, 0, "#_doc_fragment_1_ a", src, 1, 1, dest, src), (0, 1, "http://example.org/hidden", src, 0, 0, src, "-"),
             (0, 2, "#_doc_fragment_1_ b", src, 1, 1, dest, src), (0, 3, "#_doc_fragment_1_ b", src, 1, 1, dest, src)]
    expect("links: Blaze's rewritten hrefs match the book's", failures(exp, observe(t + "/b", pages, blaze), "links")[0] == 0)
    n, f = failures(exp, observe(t + "/d", pages, shown[:2]), "links")
    expect("fault: the engine drops the second link to #b", n == 2 and any("link 0.3 c1.xhtml#b: not found" in x for x in f))
    wrong = [shown[0], shown[1], (0, 2, "c1.xhtml#b", src, 1, 0, src, src)]
    n, f = failures(exp, observe(t + "/w", pages, wrong), "links")
    expect("fault: the second link to #b lands in its own chapter", n == 2 and any("landed on spine 0" in x for x in f))


def end_anchor_case(t):
    # Moby-Dick ends a chapter file with an empty anchor for the next chapter's heading.
    body = '<p>Contents <a href="c1.xhtml#end">next</a> and <a href="c1.xhtml#mid">middle</a>.</p>'
    one = '<p id="mid">Mizzenmast standing here.</p><p><a id="end"></a></p>'
    two = '<h1>Grand Armada</h1><p>Leviathan opening words.</p>'
    exp = derive(epub(t, [body, one, two]))
    e = {x["fragment"]: x for x in exp["links"]}
    expect("deriver: only the anchor that ends its spine item may lead on", e["end"].get("or_next") is True
           and not e["mid"].get("or_next") and e["end"].get("next_token") == "Leviathan")
    src, mid, nxt = "Contents next and middle.", "Mizzenmast standing here.", "Grand Armada Leviathan opening words."
    pages = [(0, src), (1, mid), (2, nxt)]

    def run(name, end, middle):
        rows = [(0, 0, "c1.xhtml#end", src, 1) + end + (src,), (0, 1, "c1.xhtml#mid", src, 1) + middle + (src,)]
        return failures(exp, observe(t + "/" + name, pages, rows), "links")[0]
    expect("links: the ending anchor lands at the start of the next item", run("a", (2, nxt), (1, mid)) == 0)
    expect("links: the ending anchor lands on its own item", run("b", (1, mid), (1, mid)) == 0)
    expect("fault: the ending anchor lands on the next item without its opening", run("c", (2, "Other text."), (1, mid)) == 1)
    expect("fault: an anchor inside its item lands on the next item", run("d", (2, nxt), (2, nxt)) == 1)


def hyphen_case(t):
    # Moby-Dick has "tombstones" once and "tomb-stones" once, broken after its own hyphen at a page turn.
    pages = [(0, "Gloomy tombstones staring at me."), (0, "fitted to sit down on tomb-"),
             (0, "stones and break the mould. Pictured harb"), (0, "our lights.")]
    exp = {"book": "t.epub", "text": [{"spine": 0, "token": "tombstones"}, {"spine": 0, "token": "Pictured"},
                                      {"spine": 0, "token": "harbour"}], "images": [], "toc": None, "links": None}
    n, f = failures(exp, observe(t + "/a", pages), "text")
    expect("text: a word that ends a page with its own hyphen joins nothing", n == 0)
    pages[2] = (0, "stones and tombstones again. Pictured harb")
    n, f = failures(exp, observe(t + "/b", pages), "text")
    expect("fault: tombstones shows on a second page", n == 1 and "tombstones shows 2 times" in f[0])
    pages[2], pages[3] = (0, "stones and break the mould. Pictured it."), (0, "lights.")
    n, f = failures(exp, observe(t + "/c", pages), "text")
    expect("fault: the second half of harbour is lost", n == 1 and "missing harbour" in f[0])


def words_case(t):
    # epub30-spec.epub writes `<a>Manifestation</a>s`: one word on the page.
    exp = derive(epub(t, ['<p>Several <a href="#x">Manifestation</a>s of something. <em>Uniquely</em>placed text.</p>'
                          '<p id="x">The Manifestations differ, and Quixotic stays.</p>']))
    tokens = {x["token"] for x in exp["text"]}
    expect("deriver: a word split by an inline tag is one word", "Manifestations" not in tokens
           and "Manifestation" not in tokens and "Uniquelyplaced" in tokens and "Quixotic" in tokens)


def pictures_case(t):
    # figure-gallery-bindings.epub: a heading, then a picture that fills the page, then the first caption.
    big = derive(epub(t + "/big", ['<h1>Phases Moon</h1><img src="p.png"/><p>The modern definition follows.</p>'],
                      {"p.png": png(360, 360)}))
    small = derive(epub(t + "/small", ['<h1>Phases Moon</h1><img src="p.png"/><p>The modern definition follows.</p>'],
                        {"p.png": png(56, 125)}))
    expect("deriver: no TOC token past a picture that can fill the page", big["toc"][0]["target_token"] is None)
    expect("deriver: an icon under 64 pixels keeps the TOC token", small["toc"][0]["target_token"] == "definition")
    obs = observe(t + "/o", [(0, "Phases Moon"), (0, "The modern definition follows.")],
                  toc=[(0, "Part 0", 0, "Phases Moon")])
    expect("fault: with the icon, the TOC entry lands on a page without definition",
           failures(small, obs, "toc")[0] == 1)
    # internallinks.epub: the source token sits in a table that ends before the link.
    tab = derive(epub(t + "/tab", ['<table><tr><th>Paperwhite header</th></tr></table><p>See <a href="#f">figure</a>.</p>'
                                   '<p>Sentinel <a href="#f">here</a>.</p><p id="f">Target.</p>']))
    src = {x["ordinal"]: x["source_token"] for x in tab["links"]}
    expect("deriver: no source token from a table before the link", src[0] is None and src[1] == "Sentinel")
    section = derive(epub(t + "/section", ['<p>Credits</p><hr/><p><a href="#f">Go</a></p>'
                                           '<p>Sentinel <a href="#f">here</a>.</p><p id="f">Target.</p>']))
    expect("deriver: a source word cannot cross a section divider",
           [x["source_token"] for x in section["links"]] == [None, "Sentinel"])


for case in (links_case, end_anchor_case, hyphen_case, words_case, pictures_case):
    with tempfile.TemporaryDirectory() as t:
        case(t)
print("%d cases wrong" % len(bad) if bad else "every case holds")
sys.exit(1 if bad else 0)
