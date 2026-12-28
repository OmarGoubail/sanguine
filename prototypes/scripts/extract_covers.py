#!/usr/bin/env python3
"""Copies the cover pictures of the two sample books, reduced for the library screens.

Usage: extract_covers.py BOOKS_DIR OUT_DIR
"""
import io
import sys
import zipfile

from PIL import Image

COVERS = {'warpeace': 'OEBPS/3373314301306787227_cover.jpg', 'moby': 'OEBPS/2296071534275781326_cover.jpg'}


def main(books, out):
    for name, entry in COVERS.items():
        with zipfile.ZipFile(f'{books}/{name}.epub') as z:
            im = Image.open(io.BytesIO(z.read(entry))).convert('RGB')
        im.thumbnail((360, 540))
        im.save(f'{out}/cover-{name}.jpg', quality=72)


if __name__ == '__main__':
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(sys.argv[1], sys.argv[2])
