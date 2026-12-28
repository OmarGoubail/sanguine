# Sanguine

An EPUB engine written in Blood. It turns a book into page images and keeps the layout separate from the font size, so a size change only breaks lines again.

It is early. It reads headings, paragraphs, quotes, lists, bold and italic in left-to-right books. It does not yet read publisher CSS, images, tables, links, embedded fonts or right-to-left text.

| Package | Job |
| --- | --- |
| `pkg/sanguine` | Book, chapters, line breaking, pages, drawing |
| `pkg/shape` | Reads fonts, chooses and places glyphs |
| `pkg/otf`, `pkg/raster` | Font files, glyph shapes |
| `pkg/textbreak`, `pkg/unicode`, `pkg/utils` | Hyphenation and Unicode data |

`pkg/sanguine` and `pkg/shape` are our own. `pkg/shape` covers left-to-right Latin, Greek, Cyrillic, Armenian and Georgian; it does not yet join Arabic or reorder Indic text. The other packages are imported, and `licenses/` lists their origins. All code is in this repository except Blood's own `zip` and `xml` packages, which `package.lock` pins.

```sh
blood check && blood test pkg/sanguine
blood build render.main -o build/render
# Uses every core; BLOOD_THREADS=1 keeps it to one.
./build/render BOOK.epub assets/fonts/Literata 1236 1648 44 96 build/page- 30

# Against Kobalt's engine. BLAZE_SRC is a Blaze tree with a CMake build in out/.
bench/blaze.sh BLAZE_SRC build/blaze
blood build bench.main -o build/bench
# Cold first page of the middle chapter, pixels checked; exits 1 when a run fails.
# BENCH_SANGUINE=other/reader swaps build/render; tools/bench/main.blood gives its contract.
./build/bench first $PWD/build/blaze $PWD/BOOK.epub 11
./build/bench full $PWD/build/blaze $PWD/BOOK.epub 5
./build/bench lines $PWD/build/blaze $PWD/BOOK.epub 44

# Every glyph against HarfBuzz, which only this test tool links.
blood build shapecheck.main -o build/shapecheck
./build/shapecheck BOOK.epub FONT.ttf...
```
