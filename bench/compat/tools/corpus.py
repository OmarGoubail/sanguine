"""Shared parts of bench/compat: settings, cases, books, EPUB building and font families."""
import hashlib
import html
import re
import json
import os
import shutil
import zipfile

TOOLS = os.path.dirname(os.path.abspath(__file__))
COMPAT = os.path.dirname(TOOLS)
REPO = os.path.dirname(os.path.dirname(COMPAT))
BUILD = os.path.join(REPO, "build", "compat")
FONTS = os.path.join(COMPAT, "fonts")
REFS = os.path.join(COMPAT, "refs")

# One page size for every case and for the reference renders: a phone in portrait, in pixels.
WIDTH, HEIGHT, SIZE, MARGIN = 800, 1100, 24, 48
PAGES = 3

# Reader families: the font files the reader would offer for a book in that script.
FAMILY_FILES = {
    "literata": os.path.join(REPO, "assets", "fonts", "Literata"),
}
for _name in ("dejavu", "deva", "tamil", "arabic", "cjk"):
    FAMILY_FILES[_name] = os.path.join(FONTS, _name)

STYLES = ("Regular", "Italic", "Bold", "BoldItalic")

# Real books are not vendored. The checks look for them here, by name and checksum; fetch.sh downloads them.
BOOK_DIRS = [d for d in os.environ.get("COMPAT_BOOKS", "").split(":") if d] + [
    os.path.join(REPO, "build", "compat", "books"),
]


def family_prefix(name):
    return FAMILY_FILES[name]


def family_face(name, face):
    return f"{FAMILY_FILES[name]}-{STYLES[face]}.ttf"


def load_cases():
    """Every case, synthetic and real, in a stable order."""
    out = []
    for kind in ("cases", "books"):
        root = os.path.join(COMPAT, kind)
        for name in sorted(os.listdir(root)):
            path = os.path.join(root, name)
            spec = os.path.join(path, "case.json") if os.path.isdir(path) else path
            if not spec.endswith(".json") or not os.path.exists(spec):
                continue
            case = json.load(open(spec, encoding="utf-8"))
            case["id"] = name[:-5] if name.endswith(".json") else name
            case["kind"] = "synthetic" if kind == "cases" else "real"
            case["dir"] = path if os.path.isdir(path) else None
            case.setdefault("family", "literata")
            case.setdefault("spine", 0)
            case.setdefault("pages", PAGES)
            out.append(case)
    return out


def books():
    rows = {}
    for line in open(os.path.join(COMPAT, "books.tsv"), encoding="utf-8"):
        if line.startswith("#") or not line.strip():
            continue
        name, sha, url, lic = line.rstrip("\n").split("\t")[:4]
        rows[name] = {"name": name, "sha256": sha, "url": url, "license": lic}
    return rows


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def find_book(name):
    """The path of a pinned real book, or an error that says what is missing."""
    want = books()[name]
    for d in BOOK_DIRS:
        p = os.path.join(d, name)
        if os.path.exists(p):
            got = sha256(p)
            if got != want["sha256"]:
                return None, f"{p} has sha256 {got[:12]}, the manifest pins {want['sha256'][:12]}"
            return p, None
    return None, f"{name} not found in {':'.join(BOOK_DIRS)}; run bench/compat/fetch.sh"


# A fixed time for every archive entry, so that the same sources give the same bytes.
STAMP = (1980, 1, 1, 0, 0, 0)

CONTAINER = """<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="EPUB/package.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>
"""

TYPES = {".xhtml": "application/xhtml+xml", ".css": "text/css", ".svg": "image/svg+xml", ".ttf": "font/ttf",
         ".otf": "font/otf", ".woff": "font/woff", ".woff2": "font/woff2", ".png": "image/png", ".jpg": "image/jpeg"}


def _entry(z, name, data, stored=False):
    info = zipfile.ZipInfo(name, STAMP)
    info.compress_type = zipfile.ZIP_STORED if stored else zipfile.ZIP_DEFLATED
    info.external_attr = 0o644 << 16
    z.writestr(info, data)


def _obfuscate(data, uid):
    """IDPF font obfuscation: the first 1040 bytes XORed with the SHA-1 of the unique identifier."""
    key = hashlib.sha1("".join(uid.split()).encode()).digest()
    head = bytes(b ^ key[i % 20] for i, b in enumerate(data[:1040]))
    return head + data[1040:]


def case_files(case):
    """The files of a synthetic case as {archive path under EPUB/: bytes}."""
    files = {}
    for name in sorted(os.listdir(case["dir"])):
        if name == "case.json":
            continue
        files[name] = open(os.path.join(case["dir"], name), "rb").read()
    for font in case.get("fonts", []):
        files["fonts/" + font] = open(os.path.join(FONTS, font), "rb").read()
    return files


def build_epub(case):
    """Writes the case's EPUB under build/compat/epub and returns its path. The same sources give the same bytes."""
    os.makedirs(os.path.join(BUILD, "epub"), exist_ok=True)
    out = os.path.join(BUILD, "epub", case["id"] + ".epub")
    uid = "urn:uuid:compat-" + case["id"]
    title = html.escape(case.get("title", case["id"]))
    files = case_files(case)
    spine = case.get("spine_files", ["chapter.xhtml"])
    lang = case.get("lang", "en")
    manifest, ids = [], {}
    for i, name in enumerate(files):
        ids[name] = f"f{i}"
        props = []
        text = files[name].decode("utf-8", "replace") if name.endswith((".xhtml", ".svg")) else ""
        if name.endswith(".xhtml") and "<svg" in text:
            props.append("svg")
        if name.endswith(".xhtml") and "<math" in text:
            props.append("mathml")
        ext = os.path.splitext(name)[1]
        p = f' properties="{" ".join(props)}"' if props else ""
        manifest.append(f'<item id="f{i}" href="{name}" media-type="{TYPES[ext]}"{p}/>')
    ppd = f' page-progression-direction="{case["progression"]}"' if case.get("progression") else ""
    opf = f"""<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid" xml:lang="{lang}">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="uid">{uid}</dc:identifier>
    <dc:title>{title}</dc:title>
    <dc:language>{lang}</dc:language>
    <meta property="dcterms:modified">2026-12-28T00:00:00Z</meta>
  </metadata>
  <manifest>
    <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
    {chr(10).join("    " + m for m in manifest).strip()}
  </manifest>
  <spine{ppd}>
    {chr(10).join(f'    <itemref idref="{ids[s]}"/>' for s in spine).strip()}
  </spine>
</package>
"""
    nav = f"""<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>Contents</title></head>
<body><nav epub:type="toc"><ol><li><a href="{spine[0]}">{title}</a></li></ol></nav></body></html>
"""
    obf = case.get("obfuscate", [])
    with zipfile.ZipFile(out, "w") as z:
        _entry(z, "mimetype", b"application/epub+zip", stored=True)
        _entry(z, "META-INF/container.xml", CONTAINER)
        if obf:
            refs = "".join(f"""
  <enc:EncryptedData><enc:EncryptionMethod Algorithm="http://www.idpf.org/2008/embedding"/>
    <enc:CipherData><enc:CipherReference URI="EPUB/{name}"/></enc:CipherData></enc:EncryptedData>""" for name in obf)
            _entry(z, "META-INF/encryption.xml", f"""<?xml version="1.0" encoding="UTF-8"?>
<encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" xmlns:enc="http://www.w3.org/2001/04/xmlenc#">{refs}
</encryption>
""")
        _entry(z, "EPUB/package.opf", opf)
        _entry(z, "EPUB/nav.xhtml", nav)
        for name, data in files.items():
            _entry(z, "EPUB/" + name, _obfuscate(data, uid) if name in obf else data)
    return out


def build_w3c(case):
    """Zips a vendored W3C epub-tests directory the way its generateEpubs.sh does, with fixed times."""
    src = os.path.join(COMPAT, "w3c", case["w3c"])
    os.makedirs(os.path.join(BUILD, "epub"), exist_ok=True)
    out = os.path.join(BUILD, "epub", case["id"] + ".epub")
    with zipfile.ZipFile(out, "w") as z:
        _entry(z, "mimetype", open(os.path.join(src, "mimetype"), "rb").read().strip(), stored=True)
        for root, _, names in sorted(os.walk(src)):
            for n in sorted(names):
                rel = os.path.relpath(os.path.join(root, n), src)
                if rel == "mimetype":
                    continue
                _entry(z, rel, open(os.path.join(root, n), "rb").read())
    return out


def epub_for(case):
    """The EPUB a case reads, or (None, reason)."""
    if case.get("book"):
        return find_book(case["book"])
    if case.get("w3c"):
        return build_w3c(case), None
    return build_epub(case), None


def unpack(epub, case_id):
    d = os.path.join(BUILD, "unpacked", case_id)
    shutil.rmtree(d, ignore_errors=True)
    os.makedirs(d)
    with zipfile.ZipFile(epub) as z:
        z.extractall(d)
    return d


def spine_paths(unpacked):
    """Archive paths of the spine items, the same way Sanguine resolves them, and the book's unique identifier."""
    import re
    container = open(os.path.join(unpacked, "META-INF", "container.xml"), encoding="utf-8").read()
    opf = re.search(r'full-path="([^"]+)"', container).group(1)
    text = open(os.path.join(unpacked, opf), encoding="utf-8").read()
    base = os.path.dirname(opf)
    items = {}
    for m in re.finditer(r"<item\b[^>]*>", text):
        tag = m.group(0)
        i = re.search(r'\bid="([^"]+)"', tag)
        h = re.search(r'\bhref="([^"]+)"', tag)
        if i and h:
            items[i.group(1)] = h.group(1).split("#")[0]
    spine = []
    for m in re.finditer(r'<itemref\b[^>]*\bidref="([^"]+)"', text):
        href = items.get(m.group(1))
        if href:
            from urllib.parse import unquote
            spine.append(os.path.normpath(os.path.join(base, unquote(href))))
    uid_ref = re.search(r'unique-identifier="([^"]+)"', text)
    uid = ""
    if uid_ref:
        m = re.search(r'<dc:identifier[^>]*id="%s"[^>]*>(.*?)</dc:identifier>' % re.escape(uid_ref.group(1)), text, re.S)
        uid = m.group(1).strip() if m else ""
    return spine, uid


def deobfuscate(unpacked, uid):
    enc = os.path.join(unpacked, "META-INF", "encryption.xml")
    if not os.path.exists(enc):
        return
    text = open(enc, encoding="utf-8").read()
    if "http://www.idpf.org/2008/embedding" not in text:
        return
    key = hashlib.sha1("".join(uid.split()).encode()).digest()
    for uri in re.findall(r'URI="([^"]+)"', text):
        p = os.path.join(unpacked, uri)
        if os.path.exists(p):
            data = open(p, "rb").read()
            open(p, "wb").write(bytes(b ^ key[i % 20] for i, b in enumerate(data[:1040])) + data[1040:])
