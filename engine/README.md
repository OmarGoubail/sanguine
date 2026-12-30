# Sanguine

An EPUB engine written in Blood. `Book.read_at` parses the selected chapter and shapes paragraphs near the visible page. Provide `bookfile.Open(path)` for selective reads or `InMemory(archive)` for an existing archive. The render tool uses selective reads for `first` and `session` unless `SANGUINE_ARCHIVE=memory`.

`Reader.position` maps a touch to a UTF-8 byte in normalized chapter text. Use that byte for `resize` or `change_font`. Save `bookmark()` with the same book edition. `turn` crosses chapter boundaries. `count_job` is optional: call `count_step` once per idle opportunity until it returns false. A resize invalidates old counts. `page_count` counts the chapter from its start, independently of the current anchor.

`Book.contents` reads the table of contents only when asked. It reads the EPUB 3 navigation document, or the EPUB 2 NCX when that is absent, broken or empty, and never a chapter. Each `TocEntry` has its label, its depth in document order and a `Target` with the spine index and decoded fragment. Headings without a target in the spine stay in the list. `render BOOK toc` prints them.

Pass a contents target to `Reader.jump` as its spine index and fragment. Use `Reader.link_at` for a touch. `Reader.note` returns a separate chapter for a floating preview without moving the page or changing history. `Note.more` indicates a truncated preview. Use `follow` and `return_from_link` for the full passage.

`Book.read_at` and `Reader.turn` load the visible JPEG and PNG pictures. After a local page turn or resize, call `Reader.load_pictures` before drawing. Drawing never reads the archive. Missing files use a text label with the book's alternative text.

Linked stylesheets, `<style>` elements in the head and inline `style` attributes can set `font-style`, `font-weight`, `font-family`, `text-align`, `text-indent`, `font-size`, vertical and side margins, and side padding. Selectors support tags, classes, ids, attribute tests, `:first-child`, `:not()` of one compound selector, `::before` and `::after`, and descendant, child and sibling combinators, with CSS specificity and `!important`. Other pseudo-classes and pseudo-elements are skipped. Rules inside `@media` apply when a query names `all` or `screen`, with no feature other than `color` and `prefers-color-scheme: light`, because the styles do not change with the page size. Rules inside `@supports` apply when the reader reads each declaration or follows each `selector()`, joined by `not`, `and` and `or`. `font-style` and `font-weight` take `inherit`, `unset` and `initial`, so `em { font-style: inherit }` is upright in upright text. Sheets apply in document order, and an `@import` at the start of a sheet adds the imported sheet before the sheet's own rules. An import for other media, with `layer()` or `supports()`, outside the book or from the archive root is skipped, and so is a `<style>` for other media. A chapter applies at most 64 sheets, imports nest at most 8 deep, a sheet that imports one of its importers stops there, and `Entries.size` refuses an imported file over 1 MiB before any read. A chapter whose list of sheets matches the previous chapter's reads none of them, and one that keeps some of them reads only the others. Alignment, indent and size inherit. Vertical margins collapse, and side margins of nested blocks add up.

The reader keeps its base size, family, page margins, leading and justified or ragged setting. A book can center or right-align a paragraph, but left and justified text follow the reader. `html` and `body` pass on only their font size. Each chapter is scaled so that most of its running text has the reader's size, when the book's size for it is within a quarter of that. Sizes stay between half and three times the reader's size. Inline sizes affect line breaks and touch positions. Large initials can overlap the previous line because line spacing follows the paragraph. Side insets take at most two fifths of the column, a hanging indent stops at the page margin, and the space above a paragraph is at most 8 ems. The reader handles `display:none`, `hidden` and preformatted text. `text-transform` makes text upper case, lower case or capitalized, and inherits. A character whose other case has another UTF-8 length, such as `ß` or `İ`, keeps its case, so every byte offset matches the untransformed text. `content` strings and quotation marks of `::before` and `::after`, and the marks of `<q>`, go into `Chapter.text` inside their element, so its links and ids include them and touches, bookmarks and previews treat them as text. Quotes default to “ ” and then ‘ ’, and `quotes` can change or remove them. Counters, `attr()` and images in `content` are left out. It does not implement `line-height`, general CSS widths or forced page breaks.

Text wraps around floated pictures, and around floated text such as a sidebar when its CSS sets a `width`. A floated text box keeps its paragraphs in reading order, stacks under a float just above it on the same side, and on a page too narrow for text beside it stands in the column below any float. A float without a width, such as a floated inline drop cap, stays in the line. Tables support captions, aligned columns and spanning cells. Narrow tables that cannot fit their columns stack their cells. Nested tables read as paragraphs inside the outer cell.

MathML uses the reader's faces for fractions, scripts, roots, limits, stretched brackets, accents and matrices. Supply extra symbols with `Fonts.add_math_face` or `SANGUINE_MATH_FONT`. The chapter keeps a plain text version for reading positions and previews. Display equations shrink to at least 60% of their size. Long indivisible expressions can still overflow. Formulas use their own layout rules, not CSS. Mixed-direction paragraphs with formulas or ruby do not have full bidirectional layout.

Embedded fonts come from `@font-face` rules in the book's stylesheets, and each `url()` is relative to the sheet that holds it, or to the chapter for a `<style>` element. A `src` list keeps each TrueType, OpenType, WOFF or WOFF2 file in order, and a face that cannot be loaded from one file is tried from the next. A `font-family` list takes the first family that such a rule declares; any other list, such as `serif`, keeps the reader's family. A chapter reads only the faces that its runs use, when it opens, through `Entries`. Layout and drawing never read them. Faces stay loaded for the rest of the book. `Entries.size` refuses a file over 8 MiB before any read. A book keeps at most 16 faces and 24 MiB. WOFF and WOFF2 files are unpacked when they are read, and the unpacked font must also fit 8 MiB and the book's remaining bytes: decoding stops at that limit. Font collections and WOFF2 transforms other than those of glyf, loca and hmtx are refused. A face that is refused, missing or not a font file falls back to the reader's face of the same style. That includes obfuscated fonts: Sanguine does not remove IDPF or Adobe font obfuscation. Characters that a face lacks come from that reader face, one grapheme at a time. An upright face never draws italic text, and a missing bold uses the regular face. Set `Fonts.publisher = false` before opening a book, or call `Reader.publisher_fonts`, to keep the reader's family everywhere. `Reader.font_use` reports faces and font bytes read. `Book.prepare` draws every run in the reader's family. `unicode-range`, the `font` shorthand and synthetic bold or italic are not supported.

A reader can add up to four script fallback faces with `Fonts.add_fallback`, in order of preference. The app supplies these files. Each missing grapheme uses the first fallback face that covers it. `Fonts.add_fallback_sized` also scales a face, for scripts whose letters look small beside the reader's Latin. One fallback face serves every style, without synthetic italic or bold. A face without a hyphen ends its lines with the reader's regular hyphen. Fallback faces do not count against the book's face limits. `change_font` takes the fallback faces of the new `Fonts`. `SANGUINE_FALLBACK_FONTS=A.ttf:B.otf` gives the render tool fallback faces. Font collections (`.ttc`) are not read.

Ruby (`<ruby>` with `<rt>`, `<rb>` and `<rp>`) sets each reading at half size, centred above its base. Readings stay out of `Chapter.text`, so bookmarks, touches, links and ids name base text only. `Chapter.rubies` gives each reading with its base span. `<rp>` fallback parentheses and `<rtc>` second readings are dropped. A line never breaks inside a base. A base narrower than its reading gets room, and the reading may reach over kana or punctuation next to it. A paragraph with ruby has a line distance of at least 1.75 em. Chinese and Japanese lines break between characters, keep the common kinsoku rules and justify between characters. Text is horizontal only.

| Package | Job |
| --- | --- |
| `pkg/sanguine` | Book, chapters, line breaking, pages, drawing |
| `pkg/bookfile` | Reads the ZIP directory and selected records. Blood's `zip` checks and decompresses each selected record. |
| `pkg/shape` | Reads fonts, chooses and places glyphs |
| `pkg/bloodbuzz` | Shapes Arabic and Indic text for `pkg/shape` |
| `pkg/svg` | Draws SVG illustrations and reports unsupported features |
| `pkg/mathml` | Parses and lays out equations as glyphs and filled shapes |
| `pkg/otf`, `pkg/raster` | Font files, WOFF and WOFF2 unpacking with Blood's `brotli`, glyph shapes |
| `pkg/textbreak`, `pkg/unicode` | English hyphenation, bidirectional text and Unicode data. `pkg/sanguine/prepare.blood` and `cjk.blood` choose line breaks. |

The file reader rejects ZIP64. It checks local headers and checksums only when it reads the entry. It reopens the file for each record and rejects changes to the file metadata.

The reader still parses the selected chapter in full. It splits paragraphs above 16 KiB near 8 KiB intervals before shaping. These fixed breaks can change page counts or leave short lines on narrow screens. Cuts in long unspaced text can interrupt ligatures. A single oversized grapheme can split between code points.

`pkg/shape` shapes left-to-right Latin, Greek, Cyrillic, Armenian and Georgian itself. It sends Arabic, the nine Indic scripts from Devanagari to Malayalam, and every right-to-left run to `pkg/bloodbuzz`, a port of HarfRust. The reader resolves directions per paragraph and reorders each line for drawing and touch positions. Source offsets stay in logical order. `Shaper.limited` reports when the shaping work limit interrupts a run. See `licenses/` for package origins and `package.lock` for Blood dependencies.

`svg.render` draws paths, shapes, fills, strokes, linear gradients and horizontal text in the reader faces. It applies `style` rules whose selectors name one element by type, class or id, with CSS specificity and `!important`. `Picture.labels` records the labels. Unsupported features include text on a path, rotated labels, right-to-left or Indic labels, other selectors and at-rules, radial gradients, patterns, clipping and filters. `Picture.issues` identifies omissions. The reader marks incomplete images with a cross. An SVG document read as a chapter fills the text area on each side that its root leaves without a size, as a browser window does.

```sh
blood check && blood test
SVGDRAW_FONT=assets/fonts/Literata SCALE=2 tools/svgdraw/compare.sh build/svg tools/svgdraw/cases/*.svg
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
# A persistent reader for a desktop app: JSON lines in, JSON lines out. tools/desk/README.md gives the protocol.
blood build desk.main -o build/desk

# Against Kobalt's engine. BLAZE_SRC is a Blaze tree with a CMake build in out/.
bench/blaze.sh BLAZE_SRC build/blaze
blood build bench.main -o build/bench
# Cold first page of the middle chapter, pixels of the timed draw checked; exits 1 when a run fails.
# BENCH_SANGUINE=other/reader swaps build/render; tools/bench/main.blood gives its contract.
./build/bench first $PWD/build/blaze $PWD/BOOK.epub 11
./build/bench full $PWD/build/blaze $PWD/BOOK.epub 5
./build/bench lines $PWD/build/blaze $PWD/BOOK.epub 44

# Against stock KOReader CREngine as well. CRE_SRC is a koreader/crengine tree; its out/ is built with Blaze's
# options. CREngine has no slice: its row lays out the whole book. Each row says what it lays out, and bench
# fails a row whose directory holds the other engine's driver. Paths may hold spaces.
bench/koreader.sh CRE_SRC build/koreader
./build/bench first $PWD/build/blaze $PWD/BOOK.epub 11 $PWD/build/koreader
# A row is ranked only when the full first-page text matches after whitespace normalization. Otherwise
# bench keeps its raw numbers, rejects the ranking and exits 2. Real books differ in line breaks, so the
# controlled book, one verse line per paragraph over three pages, is where all engines show the same passage.
python3 -I bench/controlled/make_epub.py bench/controlled/hiawatha.epub
./build/bench first $PWD/build/blaze $PWD/bench/controlled/hiawatha.epub 11 $PWD/build/koreader
# The reader lifecycle on all three engines: open, turn, jump, font size, viewport, font family and reopen,
# timed inside each process. An operation is ranked only when its pages match Sanguine's text in every state.
bench/session/build.sh build/blaze build/koreader
bench/session/run.sh build/blaze build/koreader bench/controlled/hiawatha.epub 31 50 build/session-report PATH/NotoSerif
# Turns, jumps, font size, viewport and font family changes; then a reopen from KOReader's document cache.
(cd build/koreader && ./drive session BOOK.epub $PWD/../../assets/fonts/Literata 1236 1648 44 96 SPINE OUT_PREFIX PATH/NotoSerif)
(cd build/koreader && ./drive prime BOOK.epub $PWD/../../assets/fonts/Literata 1236 1648 44 96 SPINE CACHE_DIR)
(cd build/koreader && ./drive reopen BOOK.epub $PWD/../../assets/fonts/Literata 1236 1648 44 96 SPINE CACHE_DIR OUT.pgm)

# Every glyph against HarfBuzz, which only this test tool links.
blood build shapecheck.main -o build/shapecheck
./build/shapecheck BOOK.epub FONT.ttf...
# Arabic and Indic lines, with fonts that have those scripts.
./build/shapecheck tools/shapecheck/texts/arabic.txt /usr/share/fonts/noto/NotoNaskhArabic-Regular.ttf
# Copies bloodbuzz from its commit again and applies its patches; git diff stays empty.
pkg/bloodbuzz/vendor.sh
```
