#!/usr/bin/env python3
"""Writes the controlled first-page book for tools/bench, where all engines should show the same passage.

usage: python3 -I bench/controlled/make_epub.py OUT.epub

The middle of three spine items holds the introduction of Longfellow's The Song of Hiawatha (1855, public
domain), one verse line per paragraph. Each line fits the bench page width with room to spare, so no engine
wraps or hyphenates it. The chapter has no heading or styled margin, so a page holds as many lines as its
height allows in any engine, and the 59 lines fill three pages at the bench size. Output bytes are fixed:
ZIP times are 1980-01-01.
"""
import sys
import zipfile

VERSE = """Should you ask me, whence these stories?
Whence these legends and traditions,
With the odours of the forest,
With the dew and damp of meadows,
With the curling smoke of wigwams,
With the rushing of great rivers,
With their frequent repetitions,
And their wild reverberations,
As of thunder in the mountains?
I should answer, I should tell you,
From the forests and the prairies,
From the great lakes of the Northland,
From the land of the Ojibways,
From the land of the Dacotahs,
From the mountains, moors, and fenlands,
Where the heron, the Shuh-shuh-gah,
Feeds among the reeds and rushes.
I repeat them as I heard them
From the lips of Nawadaha,
The musician, the sweet singer.
Should you ask where Nawadaha
Found these songs, so wild and wayward,
Found these legends and traditions,
I should answer, I should tell you,
In the bird's-nests of the forest,
In the lodges of the beaver,
In the hoof-prints of the bison,
In the eyrie of the eagle!
All the wild-fowl sang them to him,
In the moorlands and the fenlands,
In the melancholy marshes;
Chetowaik, the plover, sang them,
Mahng, the loon, the wild-goose, Wawa,
The blue heron, the Shuh-shuh-gah,
And the grouse, the Mushkodasa!
If still further you should ask me,
Saying, Who was Nawadaha?
Tell us of this Nawadaha,
I should answer your inquiries
Straightway in such words as follow.
In the vale of Tawasentha,
In the green and silent valley,
By the pleasant water-courses,
Dwelt the singer Nawadaha.
Round about the Indian village
Spread the meadows and the corn-fields,
And beyond them stood the forest,
Stood the groves of singing pine-trees,
Green in Summer, white in Winter,
Ever sighing, ever singing.
And the pleasant water-courses,
You could trace them through the valley,
By the rushing in the Spring-time,
By the alders in the Summer,
By the white fog in the Autumn,
By the black line in the Winter;
And beside them dwelt the singer,
In the vale of Tawasentha,
In the green and silent valley.""".split("\n")

PROSE = {
    "before.xhtml": "Henry Wadsworth Longfellow published The Song of Hiawatha in 1855. This short "
                    "chapter comes before the introduction, so the introduction is the middle of three.",
    "after.xhtml": "The introduction ends here. This short chapter follows it, so the bench opens the "
                   "middle chapter of three.",
}

XHTML = """<?xml version="1.0" encoding="utf-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" lang="en" xml:lang="en">
<head><title>{title}</title></head>
<body>
{body}
</body>
</html>
"""


def main(out):
    chapters = [("before.xhtml", "Before", "<p>%s</p>" % PROSE["before.xhtml"]),
                ("intro.xhtml", "Introduction", "\n".join("<p>%s</p>" % l for l in VERSE)),
                ("after.xhtml", "After", "<p>%s</p>" % PROSE["after.xhtml"])]
    manifest = "\n".join('<item id="c%d" href="%s" media-type="application/xhtml+xml"/>' % (i, h)
                         for i, (h, _, _) in enumerate(chapters))
    spine = "\n".join('<itemref idref="c%d"/>' % i for i in range(len(chapters)))
    opf = """<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
<dc:identifier id="id">urn:sanguine:bench:controlled</dc:identifier>
<dc:title>The Song of Hiawatha, Introduction</dc:title><dc:language>en</dc:language>
<meta property="dcterms:modified">2026-12-28T00:00:00Z</meta>
</metadata>
<manifest>
%s
<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
</manifest>
<spine>
%s
</spine>
</package>
""" % (manifest, spine)
    nav = XHTML.format(title="Contents", body='<nav xmlns:epub="http://www.idpf.org/2007/ops" epub:type="toc"><ol>%s</ol></nav>'
                       % "".join('<li><a href="%s">%s</a></li>' % (h, t) for h, t, _ in chapters))
    entries = [("mimetype", b"application/epub+zip"),
               ("META-INF/container.xml", b"""<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
<rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>
"""), ("OEBPS/content.opf", opf.encode()), ("OEBPS/nav.xhtml", nav.encode())]
    for href, title, body in chapters:
        entries.append(("OEBPS/" + href, XHTML.format(title=title, body=body).encode()))
    with zipfile.ZipFile(out, "w") as z:
        for i, (path, data) in enumerate(entries):
            info = zipfile.ZipInfo(path, (1980, 1, 1, 0, 0, 0))
            info.compress_type = zipfile.ZIP_STORED if i == 0 else zipfile.ZIP_DEFLATED
            info.external_attr = 0o644 << 16
            z.writestr(info, data)


if __name__ == "__main__":
    main(sys.argv[1])
