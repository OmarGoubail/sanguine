# Copies an EPUB with a new dc:title, for parity checks of long and joined titles.
# Usage: python3 -I retitle-epub.py SRC.epub DST.epub TITLE
# TITLE may hold JSON escapes such as ‍; they are decoded first. The title is XML-escaped into the OPF.
# Every other entry is copied unchanged, and mimetype stays first and stored, so the copy is still an EPUB.
import json, re, sys, zipfile
from xml.sax.saxutils import escape

src, dst, raw = sys.argv[1], sys.argv[2], sys.argv[3]
title = json.loads('"' + raw.replace('"', '\\"') + '"')
with zipfile.ZipFile(src) as zin:
    container = zin.read('META-INF/container.xml').decode('utf-8')
    opf = re.search(r'full-path="([^"]+)"', container).group(1)
    with zipfile.ZipFile(dst, 'w') as zout:
        for info in zin.infolist():
            data = zin.read(info.filename)
            if info.filename == opf:
                text, n = re.subn(r'(<dc:title[^>]*>)(.*?)(</dc:title>)', lambda m: m.group(1) + escape(title) + m.group(3),
                                  data.decode('utf-8'), count=1, flags=re.S)
                if n != 1:
                    sys.exit('no dc:title in ' + opf)
                data = text.encode('utf-8')
            zout.writestr(info, data, compress_type=zipfile.ZIP_STORED if info.filename == 'mimetype' else zipfile.ZIP_DEFLATED)
