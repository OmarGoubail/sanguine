# Fidelity

These checks ask whether a reader sees the book: every paragraph once and in order, each picture with its shape, a table of contents that lands on its sections, and links that land and come back. A run can exit 0 and draw dark pages while it drops all of these, so each check compares what an engine showed with expectations taken from the book, never from an engine.

```sh
bench/fidelity/run.sh                    # references, then 9 real books; about 100 seconds
bench/fidelity/run.sh BOOK.epub...       # references, then these books
OUT=build/fidelity-x BLAZE_BOOK_STYLES=0 bench/fidelity/run.sh
python3 -I bench/fidelity/check.py score EXPECT.json OBS_DIR        # one book, one engine
python3 -I bench/fidelity/check.py selftest EXPECT.json OBS_DIR     # damage a passing run; each damage must fail
python3 -I bench/fidelity/harness_test.py                         # the harness on small books; a second or so
```

`run.sh` checks that the reference books reproduce byte for byte. Sanguine must pass all reference checks. Both engines must pass the plain control. Each deliberate fault must fail its check. The report records real-book differences separately in `build/fidelity/summary.md` and `build/fidelity/report.txt`.

## Expectations come from the book

| Source | Books | How |
| --- | --- | --- |
| `make_refs.py` writes the book and its expectations from one spec | `refs/*.epub` | Each paragraph starts with a token such as `K0204`. Each picture is one flat grey that text never fills, so the checker finds it by its grey and measures its shape. |
| `expect_epub.py` reads the book's package, spine documents and nav or NCX | any EPUB | Tokens are words of 7 or more letters that occur once in the book, 25 per spine item. A word runs on across inline tags such as `<a>` and `<em>`. Links and TOC entries carry the unique word nearest the source and the target, unless a picture of 64 pixels a side or more, or for a source the end of a table, comes between them. Pictures carry their size and the tokens either side. |

`expect_epub.py --agree` derives expectations for each reference and compares its TOC rows, link targets and picture placements with the generator's. They agree on all five, which tests the deriver on books whose content is known.

| Reference | Content | Checks |
| --- | --- | --- |
| `plain` | 3 chapters of text | Control: every engine that draws text passes it |
| `images` | a PNG figure with caption, a JPEG in a paragraph, a JPEG plate alone in its chapter, a 2400×1600 JPEG photo, a small PNG, a missing file with alt text | each picture is visible once, keeps its aspect within 4%, is not cut at the page edge and sits between its neighbouring paragraphs; the missing file shows its alt text |
| `notes` | an EPUB 3 footnote in an `aside`, endnotes in another chapter, an EPUB 2 style note, a link to a later page of another chapter, a broken link, an outside link, and links back from each note | each link lands on a page with its target token in the target spine item, and going back shows the source again; broken and outside links leave the reader where it is |
| `toc3` | EPUB 3 nav only: 3 levels, fragments deep in a chapter, `&`, `é`, a heading without a link, landmarks and page-list navs that are not the TOC | labels in order, depth, and each entry lands on a page with its heading token |
| `toc2` | EPUB 2 NCX only, the same tree, XHTML 1.1 doctype | as `toc3` |

## What the checker counts as an omission

| Category | Fails when |
| --- | --- |
| Text | a token is missing, shows on more than one page, sits in another spine item, or comes before an earlier token |
| Nonblank pages (`plain` only) | a page image is missing or lacks either dark pixels (below 128) or light pixels. This checks that the engine drew something, not that its glyphs are correct. |
| Pictures | no region of the picture's grey (references), or no picture-like region and no page that matches the decoded picture (real books), on a page between the picture's neighbours |
| TOC | an entry is missing, extra, at another depth, or lands on a page without its target token |
| Links | the link is missing, does not move, lands in another spine item or on a page without the target token, or going back does not show the source token. A link to an anchor that ends its spine item may land at the start of the next one, on a page with that item's first token. |

The **density rule** column applies `tools/bench`'s page check to every page: exit 0, and each page between 1% and 50% of pixels below 128. It is there for contrast. It fails Blaze's correct pages with light pictures, and it cannot see a lost picture lighter than mid-grey: `selftest` erases the 168-grey picture in `images` and the dark share stays at 9.470%.

`selftest` damages Blaze's passing observations of each reference and checks that each damage fails: a page erased without changing its reported text, a lost page, a lost paragraph, a repeated page, two swapped pages, an erased, squashed or moved picture, a lost, flattened or misplaced TOC entry, a link that lands on its own page, and a return that stays at the note.

`harness_test.py` checks the harness on small books whose layout is known. A link hidden by a class shifts no later link, Blaze's rewritten hrefs match, a word that ends a page with its own hyphen joins nothing, a word split by an inline tag is one word, and a large picture or a table ends a token's reach. Each case also damages its observation, such as a dropped or misplaced link, a repeated word or a lost half word, and the damage must fail.

## Probes and their output

Both probes take the same screen: 740×1040, size 30, margin 46, Literata.

| Probe | Build | Text of a page |
| --- | --- | --- |
| `probe/` (Blood, `fidelity.main`) | `blood build fidelity.main -o build/fidelity-probe` | `Reader.page_text`, one file per page |
| `blaze_probe.cpp` | `bench/fidelity/blaze.sh BLAZE_SRC build/blaze-fidelity` | `getPageText`, one file per page |

Blaze lays out with its own `data/epub.css`, a page break before each spine item, and the book's styles. `BLAZE_BOOK_STYLES=0` drops the book's styles.

An observation directory holds:

| File | Columns |
| --- | --- |
| `pages.tsv` | spine, page, first byte, last byte, page image (PGM), page text file. Use `-` for unused fields; a spine item that draws nothing gets one row with `-` after the spine. |
| `toc.tsv` | depth from 0, label, landed spine, landed page text file (`-` when the entry has no target) |
| `links.tsv` | spine, ordinal, href, source page text file, moved (0 or 1), landed spine, landed page text file, page text file after going back |
| `exit` | the probe's exit status |

A link's ordinal counts `<a href>` elements in document order within its spine item. Sanguine counts only the links it shows, so a link that the book hides with CSS moves the ordinals after it; Blaze counts every element. So `check.py` finds an expected link by its spine item, its fragment or outside URL, and how many earlier links of that item share it (`occurrence`). The probe opens each source page, follows the link and returns. It saves the text at each step. `SANGUINE_PROBE=other/probe` runs another build with the same arguments.
