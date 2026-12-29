# Sanguine reading prototypes

Open [the field guide](studio/guide.html) directly. Keep its Ink decisions, defaults and searchable cards current when a design changes. The inventory includes proposals, not just features in the installed app.

Run `python3 -I studio/build.py` from `prototypes/`. Open `dist/ink-studio.html` offline. Compare Desktop, Phone and E-reader. Use the top menu on narrow screens. Each study uses separate sample data. Back returns to the previous study. Restart resets the selected study.

| Study | Try | Design contract |
| --- | --- | --- |
| Devices | Pair a reader with a phone, then remove access. | [Device pairing](../docs/device-pairing.md) |
| Agents | Limit a task and compare a drawn jacket with the original. | [Agent access](../docs/agent-access.md) |
| Paths | Follow one chapter or explore a branch. | [Reading paths](../docs/reading-paths.md) |
| Journal | Write a thought, rate a book and export notes. | [Reading journal](../docs/reading-journal.md) |

The studio simulates the server, hardware and agents. Do not enter credentials. Use the journal preview if a browser blocks downloads.

The current prototype is **Ink with the Blood theme**. Open `dist/ink.html` after the rebuild below. The library, queue and theme choices are local samples. The original comparison is still available in `dist/sanguine-prototypes.html`.

Interactive design prototypes for a Sanguine reading app on iOS, Android and desktop. They compare two directions on the same book. The pages, the note and the contents come from the Sanguine engine. Library data, themes and system chrome are simulated. Nothing here changes the Sanguine app or engine.

| | A · Ink | B · Paper |
| --- | --- | --- |
| Reference | Kobalt: full-width bars, heavy rules, mono tab labels, inverted selection, paged lists | KOReader: footnote panel with a thick top rule, Aa size toggles, status line with chapter ticks |
| Note | Card anchored to the reference. It covers text already read. | Panel from the bottom. Swipe down closes it; swipe up reads in context. |
| Type controls | Stepper with snap marks and engine-drawn font swatches | Rows of segmented toggles |
| Library | Home, list and cover grid with outlined progress bars | Continue-reading card and list; sidebar and grid on desktop |
| Motion and color | None; black and white | Short slides; warm paper and a sanguine red accent |

Both directions share the same nouns (Library, Contents, Note), the same tap thirds (back, menu, forward), and one rule: a note never moves the page. Closing it with ×, a tap on the page, Esc, Android Back or a swipe leaves the passage where it was.

## Open it

Build `dist/sanguine-prototypes.html` (below) and open it in a browser. It is one file and works offline. `#A/ios`, `#B/android`, `#AB/desktop` and the other pairs open a view directly.

## Rebuild

You need Blood (toolchain 0.0.23), Python 3 with Pillow, a Sanguine Git checkout and the Noto Serif family.

```sh
./scripts/render.sh          # engine pages, notes and contents into work/out
python3 -I scripts/build.py   # dist/ink.html and dist/sanguine-prototypes.html
```

- `render.sh` extracts Sanguine commit `a7f5cf1` with `git archive` into `work/engine`, so it never writes to the checkout. Set `SANGUINE_REV` to render another commit.
- It adds `engine-tool/` to that copy as `tools/proto` and builds it. The tool calls `Book.read_at`, `Reader.turn`, `Reader.page_text`, `Reader.page_glyphs`, `Reader.link_at`, `Reader.note`, `Reader.follow`, `Reader.return_from_link` and `Book.contents`.
- It renders 2 families × 3 sizes for phone pages (390 × 740 points at 2×) and desktop pages (520 × 700 points at 1.5×). Literata comes from the Sanguine checkout. Set `NOTO_SERIF` to the Noto Serif file prefix if it is not `/usr/share/fonts/noto/NotoSerif`.
- It stops when any setting fails to find the note or to return to the same pixels.
- `build.py` reduces each page to 8 gray levels, as lossless WebP, so the single file stays under 4 MiB.

With the same inputs, the build is byte-for-byte identical.

To check the flows, open the built file and run `tests/regress.js` in the page. See the comment at its top.

## What is real

| Source | What |
| --- | --- |
| Sanguine | Page images, line breaks, hyphens, chapter page counts, the note body, the followed note page, the return to the same pixels, the contents list, the font swatches |
| Sample | Library books, their progress and the plain covers. The War and Peace and Moby-Dick covers come from their EPUB files. |
| Simulated | Sepia and night (CSS over the gray pages), clock, battery, Search, Settings, bookmarks, Android Back |
| Edited | `scripts/make_sample_epub.py` links the one asterisk in Book One, Chapter II to its note. The Gutenberg edition prints the note as a plain paragraph. The note text is unchanged. |

## Limits

- Only Book One, Chapter II is rendered, from its first page to the passage the smallest size shows on four pages. Other chapters in Contents show a notice.
- Size and family changes swap pre-rendered pages. The prototype keeps the page that holds the first byte of the old page, as `Reader.resize` keeps an anchor. It does not run the engine live.
- Line spacing, margins and justification are fixed.
- The desktop view is 1200 points wide and is small on a phone.

## Layout

| Path | Contents |
| --- | --- |
| `prototype/` | The page shell and styles (`proto.html`) and the app (`app.js`) |
| `engine-tool/` | The Blood tool that drives Sanguine |
| `scripts/` | Sample book, rendering, covers and the build |
| `assets/books/` | Project Gutenberg #2600 War and Peace and #2701 Moby-Dick, public domain in the USA, with the Gutenberg license inside each EPUB |
| `tests/regress.js` | The in-page regression pass |
