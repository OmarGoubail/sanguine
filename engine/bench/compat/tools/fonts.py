"""Builds the fonts that bench/compat vendors, from fonts installed on a Linux machine.

usage: python3 -I bench/compat/tools/fonts.py [SYSTEM_FONT_DIR]

Run it only to refresh bench/compat/fonts; the checks use the committed files and never this script.
Each font is cut down to the characters the corpus needs, with every OpenType layout feature kept, so that
shaping still has its joining, reordering and ligature rules. fonts/SOURCES.tsv records where each came from.
"""
import hashlib
import io
import os
import sys

from fontTools import subset
from fontTools.ttLib import TTFont

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(os.path.dirname(HERE), "fonts")
ROOT = sys.argv[1] if len(sys.argv) > 1 else "/usr/share/fonts"

LATIN = "U+0020-007E,U+00A0-017F,U+2010-2027,U+2030-205E,U+20AC"
BIDI = "U+200B-200F,U+202A-202E,U+2066-2069"
CJK_TEXT = "漢字振仮名東京日本語読書本文山川花鳥風月春夏秋冬人"

# family: (faces as (style, source path relative to ROOT, font number), unicode ranges, extra text)
FAMILIES = {
    "dejavu": (
        [("Regular", "TTF/DejaVuSans.ttf", 0), ("Italic", "TTF/DejaVuSans-Oblique.ttf", 0),
         ("Bold", "TTF/DejaVuSans-Bold.ttf", 0), ("BoldItalic", "TTF/DejaVuSans-BoldOblique.ttf", 0)],
        ",".join([LATIN, BIDI, "U+0300-036F,U+0590-05FF,U+FB1D-FB4F,U+0600-06FF,U+FB50-FDFF,U+FE70-FEFF,U+2200-22FF,U+2600-26FF,U+27F0-27FF"]), ""),
    "deva": (
        [("Regular", "noto/NotoSansDevanagari-Regular.ttf", 0), ("Bold", "noto/NotoSansDevanagari-Bold.ttf", 0)],
        ",".join([LATIN, BIDI, "U+0900-097F,U+A8E0-A8FF,U+1CD0-1CFF,U+25CC"]), ""),
    "tamil": (
        [("Regular", "noto/NotoSansTamil-Regular.ttf", 0), ("Bold", "noto/NotoSansTamil-Bold.ttf", 0)],
        ",".join([LATIN, BIDI, "U+0B80-0BFF,U+25CC"]), ""),
    "arabic": (
        [("Regular", "noto/NotoSansArabic-Regular.ttf", 0), ("Bold", "noto/NotoSansArabic-Bold.ttf", 0)],
        ",".join([LATIN, BIDI, "U+0600-06FF,U+0750-077F,U+08A0-08FF,U+FB50-FDFF,U+FE70-FEFF,U+25CC"]), ""),
    "cjk": (
        [("Regular", "noto-cjk/NotoSansCJK-Regular.ttc", 0), ("Bold", "noto-cjk/NotoSansCJK-Bold.ttc", 0)],
        ",".join([LATIN, "U+3000-30FF,U+FF00-FFEF"]), CJK_TEXT),
}

# Fonts that synthetic books embed, so that they differ clearly from every reader family.
EMBEDDED = {
    "mono": ("noto/NotoSansMono-Regular.ttf", LATIN),
    "mono-bold": ("noto/NotoSansMono-Bold.ttf", LATIN),
}


def ranges(spec):
    out = []
    for part in spec.split(","):
        part = part.strip()[2:]
        if "-" in part:
            a, b = part.split("-")
            out.extend(range(int(a, 16), int(b, 16) + 1))
        else:
            out.append(int(part, 16))
    return out


def cut(path, number, unicodes, text, flavor=None):
    font = TTFont(path, fontNumber=number)
    opts = subset.Options()
    opts.layout_features = ["*"]
    opts.name_IDs = ["*"]
    opts.name_languages = ["*"]
    opts.notdef_outline = True
    opts.glyph_names = True
    opts.hinting = False
    opts.legacy_kern = True
    sub = subset.Subsetter(opts)
    sub.populate(unicodes=unicodes, text=text)
    sub.subset(font)
    if "CFF " in font:
        # A cubic-outline font would also test PostScript outlines; the corpus tests scripts, so convert it.
        from fontTools.pens.cu2quPen import Cu2QuPen
        from fontTools.pens.ttGlyphPen import TTGlyphPen
        from fontTools.ttLib import newTable
        glyph_set = font.getGlyphSet()
        glyf = newTable("glyf")
        glyf.glyphOrder = font.getGlyphOrder()
        glyf.glyphs = {}
        for name in glyf.glyphOrder:
            pen = TTGlyphPen(glyph_set)
            glyph_set[name].draw(Cu2QuPen(pen, 1.0, reverse_direction=True))
            glyf.glyphs[name] = pen.glyph()
        font["glyf"] = glyf
        font["loca"] = newTable("loca")
        del font["CFF "]
        if "VORG" in font:
            del font["VORG"]
        font["maxp"] = newTable("maxp")
        font["maxp"].tableVersion = 0x00010000
        for attr in ("maxZones", "maxTwilightPoints", "maxStorage", "maxFunctionDefs", "maxInstructionDefs",
                     "maxStackElements", "maxSizeOfInstructions", "maxComponentElements"):
            setattr(font["maxp"], attr, 0)
        font["maxp"].maxZones = 1
        font["head"].indexToLocFormat = 0
        font["head"].glyphDataFormat = 0
        font["post"].formatType = 2.0
        font["post"].extraNames = []
        font["post"].mapping = {}
        font["post"].glyphOrder = glyf.glyphOrder
        font.sfntVersion = "\x00\x01\x00\x00"
    font.flavor = flavor
    buf = io.BytesIO()
    font.save(buf)
    return buf.getvalue()


def sha(data):
    return hashlib.sha256(data).hexdigest()


def main():
    os.makedirs(OUT, exist_ok=True)
    rows = ["file\tsource\tsource_sha256\tlicense"]
    for name, (faces, spec, text) in FAMILIES.items():
        have = {}
        for style, rel, number in faces:
            src = os.path.join(ROOT, rel)
            data = cut(src, number, ranges(spec), text)
            have[style] = data
            rows.append(f"{name}-{style}.ttf\t{rel}#{number}\t{sha(open(src, 'rb').read())}\t{license_of(src, number)}")
        for style in ("Regular", "Italic", "Bold", "BoldItalic"):
            # A family without italics reuses its upright faces, as a reader would.
            data = have.get(style) or have.get(style.replace("Italic", "") or "Regular") or have["Regular"]
            open(os.path.join(OUT, f"{name}-{style}.ttf"), "wb").write(data)
    for name, (rel, spec) in EMBEDDED.items():
        src = os.path.join(ROOT, rel)
        for flavor, ext in ((None, "ttf"), ("woff", "woff"), ("woff2", "woff2")):
            open(os.path.join(OUT, f"{name}.{ext}"), "wb").write(cut(src, 0, ranges(spec), "", flavor))
        rows.append(f"{name}.ttf/.woff/.woff2\t{rel}#0\t{sha(open(src, 'rb').read())}\t{license_of(src, 0)}")
    open(os.path.join(OUT, "SOURCES.tsv"), "w").write("\n".join(rows) + "\n")
    print(f"wrote {OUT}")


def license_of(path, number):
    n = TTFont(path, fontNumber=number)["name"]
    text = (n.getDebugName(13) or "")
    if "Open Font License" in text:
        return "OFL-1.1"
    if "Bitstream" in text:
        return "Bitstream-Vera (DejaVu changes public domain)"
    return text[:40]


if __name__ == "__main__":
    main()
