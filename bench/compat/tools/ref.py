"""Writes the references that bench/compat checks against, into bench/compat/refs.

usage: python3 -I bench/compat/tools/ref.py [CASE...]

refs/chromium/ID.json   every character Chromium draws on the case's chapter, with its box and computed style
refs/chromium/ID.png    Chromium's first screen of that chapter, in gray
refs/hb/ID.json         HarfBuzz glyphs for each `glyphs` check and HarfBuzz widths for each `width` check

Chromium renders the chapter file itself, at the corpus page size, with the reader family as the default font.
Run it only to refresh the references; the checks read the committed files.
"""
import base64
import glob
import json
import os
import re
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import corpus  # noqa: E402
import hb  # noqa: E402

CHROME = os.environ.get("COMPAT_CHROME") or (sorted(glob.glob(os.path.expanduser(
    "~/.cache/ms-playwright/chromium_headless_shell-*/chrome-*/chrome-headless-shell"))) or [""])[-1]
MEASURE = os.path.join(corpus.TOOLS, "measure.js")


def ua_css(family):
    faces = []
    for i, style in enumerate(corpus.STYLES):
        weight = 700 if i & 2 else 400
        slant = "italic" if i & 1 else "normal"
        faces.append(f'@font-face {{ font-family: "CompatReader"; src: url("file://{corpus.family_face(family, i)}");'
                     f' font-weight: {weight}; font-style: {slant}; }}')
    path = os.path.join(corpus.BUILD, f"ua-{family}.css")
    os.makedirs(corpus.BUILD, exist_ok=True)
    open(path, "w").write("\n".join(faces) + f"""
html {{ font-family: "CompatReader"; font-size: {corpus.SIZE}px; line-height: 1.5; }}
body {{ margin: {corpus.MARGIN}px; }}
""")
    return path


def reference_page(unpacked, chapter, family):
    src = os.path.join(unpacked, chapter)
    text = open(src, encoding="utf-8").read()
    if chapter.endswith(".svg"):
        page = text.replace("</svg>", f'<script href="file://{MEASURE}"/></svg>', 1) if "</svg>" in text else text
    else:
        link = f'<link rel="stylesheet" type="text/css" href="file://{ua_css(family)}"/>'
        page, n = re.subn(r"(<head\b[^>]*>)", lambda m: m.group(1) + link, text, count=1)
        if n == 0:
            page = re.sub(r"(<html\b[^>]*>)", lambda m: m.group(1) + "<head>" + link + "</head>", page, count=1)
        script = f'<script type="text/javascript" src="file://{MEASURE}"></script>'
        page = page.replace("</body>", script + "</body>", 1) if "</body>" in page else page.replace("</html>", script + "</html>", 1)
    out = os.path.join(os.path.dirname(src), "__compat_ref" + os.path.splitext(chapter)[1])
    open(out, "w", encoding="utf-8").write(page)
    return out


def chrome(args):
    base = [CHROME, "--headless", "--no-sandbox", "--disable-gpu", "--hide-scrollbars", "--force-device-scale-factor=1",
            "--font-render-hinting=none", f"--window-size={corpus.WIDTH},{corpus.HEIGHT}", "--virtual-time-budget=8000",
            "--allow-file-access-from-files", "--disable-features=Translate"]
    return subprocess.run(base + args, capture_output=True, timeout=120)


def chromium_ref(case, epub):
    unpacked = corpus.unpack(epub, case["id"])
    spine, uid = corpus.spine_paths(unpacked)
    corpus.deobfuscate(unpacked, uid)
    chapter = spine[case["spine"]]
    page = reference_page(unpacked, chapter, case["family"])
    dom = chrome(["--dump-dom", "file://" + page]).stdout.decode("utf-8", "replace")
    m = re.search(r'id="compat-out"[^>]*>([A-Za-z0-9+/=\s]+)<', dom)
    if not m:
        raise RuntimeError(f"{case['id']}: Chromium gave no measurements")
    data = json.loads(base64.b64decode(m.group(1)).decode("utf-8"))
    # Keep the screens that the probe's pages can reach, with boxes to a tenth of a pixel and families as a table.
    reach = (case["pages"] + 1) * corpus.HEIGHT
    families, items = [], []
    for ch, left, right, top, bottom, size, italic, bold, family in data["items"]:
        if top > reach:
            continue
        if family not in families:
            families.append(family)
        items.append([ch, round(left, 1), round(right, 1), round(top, 1), round(bottom, 1), round(size, 2), italic, bold,
                      families.index(family)])
    data["items"], data["families"] = items, families
    data["chapter"] = chapter
    data["chrome"] = os.path.basename(os.path.dirname(os.path.dirname(CHROME)))
    os.makedirs(os.path.join(corpus.REFS, "chromium"), exist_ok=True)
    json.dump(data, open(os.path.join(corpus.REFS, "chromium", case["id"] + ".json"), "w", encoding="utf-8"),
              ensure_ascii=False, separators=(",", ":"))
    shot = os.path.join(corpus.BUILD, "shot.png")
    chrome([f"--screenshot={shot}", "file://" + page + "?shot"])
    from PIL import Image
    Image.open(shot).convert("L").save(os.path.join(corpus.REFS, "chromium", case["id"] + ".png"), optimize=True)
    return unpacked


def font_bytes(spec, case, unpacked):
    """`family:FACE` for a reader face, or a path inside the book (after any deobfuscation)."""
    if spec.startswith("family:"):
        return open(corpus.family_face(case["family"], int(spec.split(":")[1])), "rb").read()
    if spec.startswith("compat:"):
        return open(os.path.join(corpus.FONTS, spec.split(":", 1)[1]), "rb").read()
    data = open(os.path.join(unpacked, spec), "rb").read()
    if spec.endswith((".woff", ".woff2")):
        import io
        from fontTools.ttLib import TTFont
        f = TTFont(io.BytesIO(data))
        f.flavor = None
        buf = io.BytesIO()
        f.save(buf)
        data = buf.getvalue()
    return data


def hb_ref(case, unpacked):
    out = {"harfbuzz": hb.version(), "checks": []}
    for check in case["checks"]:
        if check["type"] == "glyphs":
            data = font_bytes(check.get("font", "family:0"), case, unpacked)
            glyphs, upem = hb.shape(data, check["text"], check.get("direction"), check.get("script"), check.get("lang"))
            out["checks"].append({"type": "glyphs", "text": check["text"], "upem": upem, "glyphs": glyphs})
        elif check["type"] == "width":
            want = hb.width_em(font_bytes(check["font"], case, unpacked), check["text"])
            reader = hb.width_em(font_bytes("family:0", case, unpacked), check["text"])
            out["checks"].append({"type": "width", "text": check["text"], "em": want, "reader_em": reader})
    os.makedirs(os.path.join(corpus.REFS, "hb"), exist_ok=True)
    json.dump(out, open(os.path.join(corpus.REFS, "hb", case["id"] + ".json"), "w", encoding="utf-8"),
              ensure_ascii=False, indent=1)


def main():
    want = set(sys.argv[1:])
    if not CHROME:
        sys.exit("no Chromium headless shell; set COMPAT_CHROME")
    for case in corpus.load_cases():
        if want and case["id"] not in want:
            continue
        epub, why = corpus.epub_for(case)
        if not epub:
            print(f"skip {case['id']}: {why}")
            continue
        unpacked = chromium_ref(case, epub)
        hb_ref(case, unpacked)
        print(f"ref {case['id']}")


if __name__ == "__main__":
    main()
