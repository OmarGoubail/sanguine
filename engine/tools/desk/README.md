# desk: a persistent reader process for desktop apps

`desk` holds one EPUB open. The app sends one JSON request per line on standard input. `desk` writes exactly one JSON reply per line on standard output. It writes no greeting. It exits when standard input ends.

```sh
# Run from engine/
blood build desk.main -o build/desk
./build/desk BOOK.epub assets/fonts/Literata
```

`FONT_PREFIX` names four files: `PREFIX-Regular.ttf`, `-Italic.ttf`, `-Bold.ttf` and `-BoldItalic.ttf`. The `SANGUINE_PUBLISHER_FONTS`, `SANGUINE_FALLBACK_FONTS` and `SANGUINE_MATH_FONT` variables work as in `tools/render`.

Desk and its mobile binding select publisher fonts independently for each spine entry. A turn, jump, fresh open and count use the same font limits: 16 publisher faces, 8 MiB per face and 24 MiB total. A prior chapter cannot use up another chapter's allowance. Reader and fallback fonts stay loaded. Publisher files can be reused in the same request order. Other engine clients keep the default book-wide policy.

## Requests

| Request | Effect |
| --- | --- |
| `{"op":"open","width":600,"height":800,"size":24,"margin":32,"progress":""}` | Opens the book. An empty `progress` opens the first page that shows something. A `sanguine:1` string resumes there. An `open` can also replace the open session. |
| `{"op":"paginate","spine":3,"width":600,"height":800,"size":24,"margin":32}` | Gives the page starts for one spine entry. Works before `open` and never changes the session. |
| `{"op":"next"}`, `{"op":"back"}` | Turns one page and crosses chapters. At either end of the book, the reply repeats the same page. |
| `{"op":"resize","width":520,"height":600,"size":30,"margin":20}` | Lays out the page again, with the chosen position at the top. |
| `{"op":"note","x":136,"y":288}` | Says whether a link into the book is at this pixel, and gives the text of the note it points to. The page and the position do not move. |
| `{"op":"contents"}` | Gives the table of contents. Nothing moves. |
| `{"op":"locate","spine":3,"fragment":"ch2"}` | Resolves a contents target to its exact normalized byte offset without laying out a page. |
| `{"op":"search","query":"Nawadaha","limit":10}` | Finds a batch of matches in reading order without moving the page. |
| `{"op":"jump","spine":3,"fragment":"ch2"}` | Opens spine entry `spine` with element `fragment` at the top of the page. An empty or missing `fragment` opens the entry at its start. |
| `{"op":"follow","x":136,"y":288}` | Follows the link at this pixel. Its target goes to the top of the page. |
| `{"op":"quote","start":120,"end":168}` | Gives bytes `start..end` of the normalized text of the chapter in view. Nothing moves. |

`open`, `resize` and `paginate` require `width`, `height`, `size` and `margin` in pixels. Each side must be 1 to 8192 pixels. Size must be 4 to 400 pixels. The same nonnegative margin applies to all four edges. Both inner dimensions must be at least twice the type size.

| Optional field | Default | Values |
| --- | --- | --- |
| `family` | `"serif"` | `"serif"` uses the launch prefix. `"sans"` uses the four `FiraSans` files in the same directory. Publisher faces still follow `SANGUINE_PUBLISHER_FONTS`. |
| `leading` | `1.5` | Body line spacing as a multiple of type size, from 1.2 through 2.0. |
| `justify` | `true` | `false` keeps natural word spacing. Centered and end-aligned paragraphs retain their alignment. |

`open` and standalone pagination use the defaults for omitted fields. On `resize`, each omitted optional field keeps its current value.
For example, a `resize` that changes only `leading` keeps the current family and alignment. Include all seven resolved settings in layout cache keys.
Preview with `resize` and keep the original settings until the reader confirms. Cancel with another `resize` using all seven original settings.
Returning to that layout before navigation restores the exact page and turn history, including leading blank lines and short pages built backwards.
Keep the chosen `progress` and selection byte range. Replace the displayed cells after each reflow. Do not save progress on a preview or resize.

## Replies

A page reply:

```json
{"ok":true,"width":600,"height":800,"pixels":"…","progress":"sanguine:1:6:12345:…","percentage":0.27,"text":"…","spine":6}
```

- `pixels` is standard base64 (with padding) of `width × height` bytes. The bytes are 8-bit gray in row-major order: 0 is ink and 255 is paper.
- `progress` follows [docs/reading-position.md](../../../docs/reading-position.md). Save it after a deliberate turn.
- `percentage` is `(spine + offset / chapterBytes) / spineCount`, in [0, 1]. It is for display only.
- `text` is the page text in reading order, with one paragraph per line.

- `cells` lists the selectable clusters of the page, as `[start,end,x,y,w,h,row]` integer arrays. See [Cells](#cells).

A `paginate` reply gives `spine`, the requested zero-based entry, `spineCount`, the number of entries in the book, and `starts`. Each value in `starts` is the UTF-8 bookmark offset from `progress` on a canonical forward turn from the chapter start. An empty chapter gives `[]`. A missing or out-of-range `spine` gives an error.

For a page label, use the largest bookmark at or below the saved offset. Use the first page before the first bookmark. An empty entry has no page. Bookmarks are not physical byte boundaries: a page can start with blank rows before its first bookmark. The label cannot establish which page contains a byte in such a gap.

Never use `starts` to turn pages. Reopening at a bookmark can omit leading blanks. Resuming mid-page or reflowing around a passage can also change subsequent page breaks. Use `next` and `back` to navigate and keep the original `progress` to resume.

Use a separate `desk` process with the same book, fonts and settings for background counts. Send `paginate` once per entry. Opening the reader does not start or wait for counting. Discard the counts when the layout changes. Keep using `progress` to resume.

A note reply is `{"ok":true,"link":true,"note":"…"}`. `link` is true when a link is at that point and its address resolves to a spine entry of this book. A note also needs a `#fragment` whose element exists; otherwise `note` is empty. A link to a chapter without a fragment gives `link` true and an empty `note`. An external link, such as `https:`, gives `link` false. No link gives `{"ok":true,"link":false,"note":""}`.

A contents reply is `{"ok":true,"items":[{"label":"…","depth":0,"spine":3,"fragment":"ch2"}]}`. Items come in book order. `depth` starts at 0. A heading with no place in the book has `spine` -1 and an empty `fragment`. A heading that names a chapter without `#` has an empty `fragment`. Send `spine` and `fragment` unchanged to `jump`. The EPUB 3 navigation document comes first; the NCX is used when the book has none.

A quote reply is `{"ok":true,"quote":"…"}`.

`jump` and `follow` give a page reply. Only an end anchor needs a search through later entries. A refusal keeps the page:

- `jump` without `spine`, or with a negative `spine`, is an invalid request.
- `jump` refuses a spine entry outside the book, an entry with no text, and a fragment that the entry does not have.
- `follow` refuses a point with no link, an external link, and a target that does not exist.

`follow` records no way back that the app can use. To return, the app saves `progress` before it follows, then sends `open` with that string. The same settings give the same page, pixel for pixel.

An error is `{"ok":false,"error":"…"}`. After an error, the open session keeps its page and position. If the EPUB itself cannot be opened, `desk` answers every request with the same error and exits 1 at EOF.

## Search and locate

Both requests need an open book. They use the same normalized chapter text as `quote`. They never lay out a page or change the chosen position.

`locate` takes `spine` and the decoded `fragment` from `contents`. An empty or absent fragment means byte zero. A missing fragment ID or a target without text gives an error. For an anchor at the end of a split file, `locate` and `jump` skip empty entries. They use the next readable entry or refuse if none remains. Use the returned spine.

```json
{"ok":true,"spine":1,"offset":0,"chapterBytes":1900,"progress":"sanguine:1:1:0:…","endProgress":"sanguine:1:1:1900:…"}
```

`search` takes a nonblank `query` of at most 200 Unicode scalars. Set `spine` to search just one entry. Matches can overlap. Matches and excerpts stay within one paragraph, including across pieces of a long paragraph. `before` and `after` surround the original `quote`.

By default `Natasha` finds `Natásha`. Search ignores combining accents U+0300 through U+036F, including those in canonically composed letters. It keeps the original bytes, including trailing accents, in the quote. Set `exact:true` for literal matching, including case and accent spelling.

Search uses simple Unicode case folding. It does not expand `ß` to `ss`, remove soft hyphens, or equate nonbreaking and ordinary spaces. Other combining marks remain significant. A match can split a grapheme.

```json
{"ok":true,"hits":[{"spine":1,"start":620,"end":628,"progress":"sanguine:1:1:620:…","endProgress":"sanguine:1:1:628:…","openProgress":"sanguine:1:1:620:…","before":"From the lips of ","quote":"Nawadaha","after":","}],"more":true,"cursor":"1:681","skipped":[]}
```

- `limit` is 1 to 60 hits, default 60. Each request scans up to 32 spine entries and 2 MiB of normalized text, plus trailing accents on the last hit. A large chapter is parsed in full for each batch. A cursor can resume inside that chapter.
- `skipped` lists spine indices with incomplete coverage. The engine skips entries over 8 MiB of uncompressed source or normalized text. It also reports a spine index when a run of accents would exceed the 4096-byte quote limit. Accumulate these indices across batches.
- While `more` is true, repeat the same request with the returned `cursor`, even when `hits` is empty. Discard the cursor when the query or book changes. Never use a cursor as a saved position.
- `start`, `end`, `offset` and `chapterBytes` count UTF-8 bytes. `progress` names the start. `endProgress` names the exclusive end of the match or, for `locate`, the end of the spine entry. Both use the same chapter fingerprint.
- For a search selection, send `open` with the hit's `openProgress` and the reader's settings. This targets the first nonspace character because a line break can hide a leading space. Only `open` checks that the page shows the target. Keep the exact `progress` and `endProgress` for the matched range.
- To check a reading path quote, require complete coverage and exactly one exact match within its scope. Never choose the first repeated match automatically.

## Cells

Each page reply has `cells`. One cell is one selectable cluster: the bytes of one or more glyphs, in normalized chapter text.

| Field | Meaning |
| --- | --- |
| `start`, `end` | Half-open UTF-8 byte range in the chapter text, the same bytes as the `progress` offset. Both are character boundaries. |
| `x`, `y`, `w`, `h` | Box in page pixels. The origin is the top left. `x` and `w` cover the glyph's advance and its share of spacing. `y` and `h` follow the actual line box, including any extra space for ruby or math. |
| `row` | The placed line of the page, from 0. The value grows down the page in reading order. Pictures and blank lines leave numbers unused. |

Rules:

- Cells come line by line, and by `start` within a line. In a right-to-left run, a later cell can be to the left of an earlier one.
- Within one row, each cell's `end` is the next cell's `start`. A space between words is a cell, with its justified width.
- The space where a line breaks belongs to no cell, because it draws nothing. Leading indentation has no cell either.
- A ligature, such as "fi", is one cell for both letters. Combining marks share their letter's cell.
- Generated line-end hyphens have no cell, so their pixels lie outside every box. A hyphen that the book's text holds is an ordinary cell.
- Pictures, blank lines and ruby annotations have no cells.
- A highlight is a `start..end` range in one chapter. Paint each cell that overlaps the range.
- To open a highlight, send `open` with `sanguine:1:SPINE:START:HASH`. Take `SPINE` and `HASH` from the `progress` of the page that showed it. A `start` taken from a cell resumes, because a laid-out line holds it.

`quote` reads the chapter in view, not only the page. It refuses these ranges:

- `start` ≥ `end`;
- `end` past the chapter text;
- more than 4096 bytes;
- either end inside a UTF-8 character.

A missing or negative `start` or `end` is an invalid request.

## Position rules

| Event | Position |
| --- | --- |
| `next` / `back` that moves, `jump`, `follow` | Becomes the first byte of the new top line |
| `next` / `back` at a book boundary | No change |
| `resize`, `note`, `contents`, `quote`, `paginate`, `search`, `locate`, error | No change. A resize that returns to earlier settings shows the earlier page pixel for pixel. |
| `open` with `progress` | The saved string, unchanged, until the next turn |

`open` with a saved position fails, and does not guess another place, when any of these is true:

- the spine entry is missing;
- the chapter text is empty;
- the SHA-256 of the normalized chapter text differs;
- the offset is past the text or inside a UTF-8 character;
- no laid-out line holds that byte.

Other formats and versions give `progress is not a sanguine:1 position`. The app must check the EPUB digest itself, because `desk` does not compare files.

## Limits

- Requests longer than 64 KiB give one error and are then skipped.
- `paginate` accepts at most 512 KiB each of uncompressed chapter source and normalized text, and at most 32,768 pages per entry. Picture-only entries do not need the picture body. The reply fits in 256 KiB. On refusal, discard the incomplete total and show the count as unknown. The next request can still run.
- `desk` reads one chapter for an open or a chapter turn. It never paginates the whole book. It hashes each chapter text once, when it enters that chapter.
- `note` returns plain text, at most `NOTE_BYTES` (4096). It does not draw the note. A note that ends in the middle is cut at a space.
- Each `follow` adds an entry to a return stack inside the reader that `desk` never reads. A session that follows thousands of links grows by a few dozen bytes per link.
- `desk` does not offer a way back from a link yet.
- A page reply carries one cell per character. A full 600 × 800 Moby-Dick page has 879 cells, which take 26 KB of JSON.
