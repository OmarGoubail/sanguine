#!/usr/bin/env python3
"""Makes the sample edition of War and Peace that the prototypes render.

The Project Gutenberg edition prints the note in Book One, Chapter II as a plain paragraph after the
passage. This copy links the asterisk to that note, as an EPUB 3 noteref, and moves the note to the end
of the chapter as a footnote aside. The note text is unchanged. Nothing else in the book changes.

Usage: make_sample_epub.py SOURCE.epub OUT.epub
"""
import sys
import zipfile

CHAPTER = 'OEBPS/4682337957328675913_2600-h-2.htm.xhtml'
REFERENCE = '</i>, * was also there.'
LINKED = '</i>,<a epub:type="noteref" href="#fn-2-1">*</a> was also there.'
NOTE = '<p class="footnote">\n* The most fascinating woman in Petersburg.\n</p>\n'
ASIDE = '<aside epub:type="footnote" id="fn-2-1"><p>* The most fascinating woman in Petersburg.</p></aside>\n'


def link_note(xhtml):
    if xhtml.count(REFERENCE) != 1 or xhtml.count(NOTE) != 1:
        sys.exit('the chapter does not match the expected Gutenberg #2600 text')
    xhtml = xhtml.replace(REFERENCE, LINKED).replace(NOTE, '')
    end = xhtml.rfind('</div>')
    return xhtml[:end] + ASIDE + xhtml[end:]


def main(source, out):
    with zipfile.ZipFile(source) as src, zipfile.ZipFile(out, 'w') as dst:
        # The mimetype entry comes first and is stored, as EPUB requires.
        dst.writestr(src.getinfo('mimetype'), src.read('mimetype'), compress_type=zipfile.ZIP_STORED)
        for info in src.infolist():
            if info.filename == 'mimetype':
                continue
            data = src.read(info)
            if info.filename == CHAPTER:
                data = link_note(data.decode('utf-8')).encode('utf-8')
            dst.writestr(info.filename, data, compress_type=zipfile.ZIP_DEFLATED)


if __name__ == '__main__':
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(sys.argv[1], sys.argv[2])
