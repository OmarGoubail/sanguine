# Sanguine

An EPUB engine written in Blood. It turns a book into page images and keeps the layout separate from the font size, so a size change only breaks lines again.

It is early. It reads headings, paragraphs, quotes, lists, bold and italic in left-to-right books. It does not yet read publisher CSS, images, tables, links, embedded fonts or right-to-left text.

| Package | Job |
| --- | --- |
| `pkg/sanguine` | Book, chapters, line breaking, pages, drawing |
| `pkg/shaper` | Chooses and places glyphs |
| `pkg/otf`, `pkg/raster` | Font files, glyph shapes |
| `pkg/textbreak`, `pkg/unicode`, `pkg/utils` | Hyphenation and Unicode data |

All code is in this repository except Blood's own `zip` and `xml` packages, which `package.lock` pins. Imported code and its licenses are listed in `licenses/`.

```sh
blood check && blood test pkg/sanguine
blood build render.main -o build/render
./build/render BOOK.epub assets/fonts/Literata 1236 1648 44 96 build/page- 30
python3 bench/compare.py BLAZE_DIR BOOK.epub     # speed against Kobalt's engine
python3 bench/harfbuzz.py BOOK.epub FONT.ttf     # every glyph against HarfBuzz
```
