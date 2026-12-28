"""Writes a small, fixed EPUB for the limit check: CHAPTERS chapters of PARAS paragraphs each.

usage: python3 -I bench/limits/make_epub.py OUT.epub [CHAPTERS] [PARAS]
"""
import sys
import zipfile

out = sys.argv[1]
chapters = int(sys.argv[2]) if len(sys.argv) > 2 else 12
paras = int(sys.argv[3]) if len(sys.argv) > 3 else 60

text = (
    "Anna Pávlovna’s drawing room was <i>gradually</i> filling; the highest Petersburg society "
    "was assembled there, people differing widely in age and character but alike in the social circle to "
    "which they belonged. Prince Vasíli’s daughter, the beautiful Hélène, came to take "
    "her father to the ambassador’s entertainment; she wore a <b>ball dress</b> and her badge as maid of honor."
)

container = """<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
<rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>"""

items = "".join(f'<item id="c{i}" href="c{i}.xhtml" media-type="application/xhtml+xml"/>' for i in range(chapters))
refs = "".join(f'<itemref idref="c{i}"/>' for i in range(chapters))
opf = f"""<?xml version="1.0"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">limits</dc:identifier><dc:title>Limits</dc:title></metadata>
<manifest>{items}</manifest><spine>{refs}</spine></package>"""

with zipfile.ZipFile(out, "w") as z:
    z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip")
    z.writestr("META-INF/container.xml", container, zipfile.ZIP_DEFLATED)
    z.writestr("OEBPS/content.opf", opf, zipfile.ZIP_DEFLATED)
    for i in range(chapters):
        body = f"<h1>Chapter {i + 1}</h1>" + "".join(f"<p>{text}</p>" for _ in range(paras))
        page = f'<?xml version="1.0" encoding="utf-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>{i}</title></head><body>{body}</body></html>'
        z.writestr(f"OEBPS/c{i}.xhtml", page, zipfile.ZIP_DEFLATED)
