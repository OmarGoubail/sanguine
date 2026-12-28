"""Shapes every paragraph of a book with Sanguine and with HarfBuzz and compares each glyph.

usage: harfbuzz.py BOOK.epub|TEXT.txt FONT...   (needs uharfbuzz; build tools/shapecheck first)
"""
import html, json, pathlib, re, subprocess, sys, zipfile
import uharfbuzz as hb
root = pathlib.Path(__file__).resolve().parent.parent
def paragraphs(path):
    if path.endswith(".txt"):
        parts = pathlib.Path(path).read_text().split("\n")
    else:
        z = zipfile.ZipFile(path)
        parts = [html.unescape(re.sub(r"<[^>]+>", "", m)) for n in z.namelist() if n.endswith(("html", "htm"))
                 for m in re.findall(r"<(?:p|h[1-6])\b[^>]*>(.*?)</(?:p|h[1-6])>", z.read(n).decode(), re.S)]
    return [t for t in (re.sub(r"\s+", " ", p).strip() for p in parts) if t]
texts, failed = paragraphs(sys.argv[1]), False
for path in map(lambda f: str(pathlib.Path(f).resolve()), sys.argv[2:]):
    font, want = hb.Font(hb.Face(hb.Blob.from_file_path(path))), []
    for t in texts:
        b = hb.Buffer(); b.add_str(t); b.guess_segment_properties(); hb.shape(font, b, {})
        want.append([(i.codepoint, i.cluster, p.x_offset, p.y_offset, p.x_advance) for i, p in zip(b.glyph_infos, b.glyph_positions)])
    ask = "".join(json.dumps(dict(id=str(i), font=path, text=t, codepoints=[], options="--no-glyph-names")) + "\n" for i, t in enumerate(texts))
    got = [json.loads(l) for l in subprocess.run([root / "build/shapecheck"], input=ask.encode(), capture_output=True, check=True).stdout.splitlines()]
    glyph = re.compile(r"(\d+)=(\d+)(?:@(-?\d+),(-?\d+))?\+(-?\d+)")
    bad = sum(not g["ok"] or [tuple(int(x or 0) for x in m) for m in glyph.findall(g["output"])] != w for g, w in zip(got, want))
    bad += abs(len(got) - len(want))
    failed |= bad > 0
    print(f"{pathlib.Path(path).name}: {len(texts)} paragraphs, {sum(map(len, want))} glyphs, {bad} paragraphs differ")
sys.exit(failed)
