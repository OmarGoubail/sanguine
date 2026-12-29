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
| `{"op":"note","x":136,"y":288}` | Gives the text of the note that the link at this pixel points to. The page and the position do not move. |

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

A note reply is `{"ok":true,"note":"…"}`. The note text is empty when no link is at that point, or when the link has no note target.

An error is `{"ok":false,"error":"…"}`. After an error, the open session keeps its page and position. If the EPUB itself cannot be opened, `desk` answers every request with the same error and exits 1 at EOF.

## Position rules

| Event | Position |
| --- | --- |
| `next` / `back` that moves | Becomes the first byte of the new top line |
| `next` / `back` at a book boundary | No change |
| `resize`, `note`, error | No change. A resize that returns to earlier settings shows the earlier page pixel for pixel. |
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
- `desk` does not offer a contents list, link follow, jump, page count or font change yet.
