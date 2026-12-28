# Sanguine

An EPUB engine written in Blood. `Book.read_at` parses the selected chapter and shapes paragraphs near the visible page. Provide `bookfile.Open(path)` for selective reads or `InMemory(archive)` for an existing archive. The render tool uses selective reads for `first` and `session` unless `SANGUINE_ARCHIVE=memory`.

`Reader.position` maps a touch to a UTF-8 byte in normalized chapter text. Use that byte for `resize` or `change_font`. Save `bookmark()` with the same book edition. `turn` crosses chapter boundaries. `count_job` is optional: call `count_step` once per idle opportunity until it returns false. A resize invalidates old counts. `page_count` counts the chapter from its start, independently of the current anchor.

`Book.contents` reads the table of contents only when asked. It reads the EPUB 3 navigation document, or the EPUB 2 NCX when that is absent, broken or empty, and never a chapter. Each `TocEntry` has its label, its depth in document order and a `Target` with the spine index and decoded fragment. Headings without a target in the spine stay in the list. `render BOOK toc` prints them.

Pass a contents target to `Reader.jump` as its spine index and fragment. Use `Reader.link_at` for a touch. `Reader.note` returns a separate chapter for a floating preview without moving the page or changing history. `Note.more` indicates a truncated preview. Use `follow` and `return_from_link` for the full passage.

It reads headings, paragraphs, quotes, lists, bold and italic in left-to-right books. Linked stylesheets and inline attributes can set `font-style` and `font-weight`. Selectors support tags and classes. The reader controls font size and family. It does not yet handle full CSS, images, tables, embedded fonts or right-to-left text.

| Package | Job |
| --- | --- |
| `pkg/sanguine` | Book, chapters, line breaking, pages, drawing |
| `pkg/bookfile` | Reads the ZIP directory and selected records. Blood's `zip` checks and decompresses each selected record. |
| `pkg/shape` | Reads fonts, chooses and places glyphs |
| `pkg/otf`, `pkg/raster` | Font files, glyph shapes |
| `pkg/textbreak`, `pkg/unicode`, `pkg/utils` | Hyphenation and Unicode data |

The file reader rejects ZIP64. It checks local headers and checksums only when it reads the entry. It reopens the file for each record and rejects changes to the file metadata.

The reader still parses the selected chapter in full. It splits paragraphs above 16 KiB near 8 KiB intervals before shaping. These fixed breaks can change page counts or leave short lines on narrow screens. Cuts in long unspaced text can interrupt ligatures. A single oversized grapheme can split between code points.

`pkg/sanguine`, `pkg/bookfile` and `pkg/shape` are our own. `pkg/shape` covers left-to-right Latin, Greek, Cyrillic, Armenian and Georgian; it does not yet join Arabic or reorder Indic text. The other packages are imported, and `licenses/` lists their origins. `package.lock` pins Blood's `zip`, `xml` and test-only `verify` packages.

```sh
blood check && blood test pkg/sanguine pkg/bookfile
# Blood's verify package is a test-only dependency. The parser tape runs in the VM.
blood test tools/countcheck && tools/countcheck/mutate.sh
bench/limits/check.sh
blood build render.main -o build/render
# Change size twice, change font, turn, go back and reopen. Supply the second family's file prefix.
./build/render BOOK.epub assets/fonts/Literata 740 1040 30 46 build/page- session PATH/NotoSerif
# Uses every core; BLOOD_THREADS=1 keeps it to one.
./build/render BOOK.epub assets/fonts/Literata 1236 1648 44 96 build/page- 30
# The table of contents: depth, spine index, fragment and label, after the bytes read.
./build/render BOOK.epub toc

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
