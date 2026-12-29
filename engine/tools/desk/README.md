# desk: a persistent reader process for desktop apps

`desk` holds one EPUB open. The app sends one JSON request per line on standard input. `desk` writes exactly one JSON reply per line on standard output. It writes no greeting. It exits when standard input ends.

```sh
# Run from engine/
blood build desk.main -o build/desk
./build/desk BOOK.epub assets/fonts/Literata
```

`FONT_PREFIX` names four files: `PREFIX-Regular.ttf`, `-Italic.ttf`, `-Bold.ttf` and `-BoldItalic.ttf`. The `SANGUINE_PUBLISHER_FONTS`, `SANGUINE_FALLBACK_FONTS` and `SANGUINE_MATH_FONT` variables work as in `tools/render`.

## Requests

| Request | Effect |
| --- | --- |
| `{"op":"open","width":600,"height":800,"size":24,"margin":32,"progress":""}` | Opens the book. An empty `progress` opens the first page that shows something. A `sanguine:1` string resumes there. An `open` can also replace the open session. |
| `{"op":"next"}`, `{"op":"back"}` | Turns one page and crosses chapters. At either end of the book, the reply repeats the same page. |
| `{"op":"resize","width":520,"height":600,"size":30,"margin":20}` | Lays out the page again, with the chosen position at the top. |
| `{"op":"note","x":136,"y":288}` | Says whether a link into the book is at this pixel, and gives the text of the note it points to. The page and the position do not move. |
| `{"op":"contents"}` | Gives the table of contents. Nothing moves. |
| `{"op":"jump","spine":3,"fragment":"ch2"}` | Opens spine entry `spine` with element `fragment` at the top of the page. An empty or missing `fragment` opens the entry at its start. |
| `{"op":"follow","x":136,"y":288}` | Follows the link at this pixel. Its target goes to the top of the page. |
| `{"op":"quote","start":120,"end":168}` | Gives bytes `start..end` of the normalized text of the chapter in view. Nothing moves. |

All four settings are required for `open` and `resize`. Width and height must be 1 to 8192 pixels. Size must be 4 to 400 pixels. The margins must leave room for two lines.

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

A note reply is `{"ok":true,"link":true,"note":"…"}`. `link` is true when a link is at that point and its address resolves to a spine entry of this book. A note also needs a `#fragment` whose element exists; otherwise `note` is empty. A link to a chapter without a fragment gives `link` true and an empty `note`. An external link, such as `https:`, gives `link` false. No link gives `{"ok":true,"link":false,"note":""}`.

A contents reply is `{"ok":true,"items":[{"label":"…","depth":0,"spine":3,"fragment":"ch2"}]}`. Items come in book order. `depth` starts at 0. A heading with no place in the book has `spine` -1 and an empty `fragment`. A heading that names a chapter without `#` has an empty `fragment`. Send `spine` and `fragment` unchanged to `jump`. The EPUB 3 navigation document comes first; the NCX is used when the book has none.

A quote reply is `{"ok":true,"quote":"…"}`.

`jump` and `follow` give a page reply. They read only the target chapter. A refusal keeps the page:

- `jump` without `spine`, or with a negative `spine`, is an invalid request.
- `jump` refuses a spine entry outside the book, an entry with no text, and a fragment that the entry does not have.
- `follow` refuses a point with no link, an external link, and a target that does not exist.

`follow` records no way back that the app can use. To return, the app saves `progress` before it follows, then sends `open` with that string. The same settings give the same page, pixel for pixel.

An error is `{"ok":false,"error":"…"}`. After an error, the open session keeps its page and position. If the EPUB itself cannot be opened, `desk` answers every request with the same error and exits 1 at EOF.

## Cells

Each page reply has `cells`. One cell is one selectable cluster: the bytes of one or more glyphs, in normalized chapter text.

| Field | Meaning |
| --- | --- |
| `start`, `end` | Half-open UTF-8 byte range in the chapter text, the same bytes as the `progress` offset. Both are character boundaries. |
| `x`, `y`, `w`, `h` | Box in page pixels. The origin is the top left. `x` and `w` cover the glyph's advance and its share of spacing. `y` is the baseline minus 1.1 × the line's size, and `h` is 1.5 × the size. Body lines therefore stack without gaps. |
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
| `resize`, `note`, `contents`, `quote`, error | No change. A resize that returns to earlier settings shows the earlier page pixel for pixel. |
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
- `desk` reads one chapter for an open or a chapter turn. It never paginates the whole book. It hashes each chapter text once, when it enters that chapter.
- `note` returns plain text, at most `NOTE_BYTES` (4096). It does not draw the note. A note that ends in the middle is cut at a space.
- Each `follow` adds an entry to a return stack inside the reader that `desk` never reads. A session that follows thousands of links grows by a few dozen bytes per link.
- `desk` does not offer a page count, a font change or a way back from a link yet.
- A page reply carries one cell per character. A full 600 × 800 Moby-Dick page has 879 cells, which take 26 KB of JSON.
