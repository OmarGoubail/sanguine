# Sanguine desktop

A native macOS reader for Sanguine. Swift with SwiftUI and AppKit, macOS 14 or later. The Blood engine draws every page. The app talks to it through the `desk` process described in [engine/tools/desk/README.md](../engine/tools/desk/README.md).

| Piece | Does |
| --- | --- |
| `Sources/SanguineCore/Engine.swift` | Starts `desk EPUB FONT_PREFIX`. Sends one JSON request per line and reads one reply per line. Checks each page reply: size, base64 pixels, storable progress. |
| `Sources/SanguineCore/Spread.swift` | Puts one or two facing pages over the single engine cursor. Tells pages apart by progress string, as the protocol repeats a page at both ends of the book. |
| `Sources/SanguineCore/Library.swift` | Keeps a read-only copy of each EPUB, named by SHA-256. Checks the digest again before it trusts a saved position. |
| `Sources/SanguineCore/EPUBMetadata.swift` | Reads the title and author from the package. Treats them as untrusted: bounded ZIP and XML reads, no external entities, control and bidi characters removed, length capped. |
| `Sources/SanguineCore/Sync.swift`, `Link.swift` | The library server client from `docs/reading-position.md`: catalog, verified download, change log with cursor, progress operations with stable IDs, and conflicts kept for the reader. |
| `Sources/SanguineCore/Highlights.swift` | Highlights per book, stored in `highlights/<sha256>.json`. Locator `{"sanguine":1,"start":S,"end":E}` with `end` exclusive and both in one chapter. Quote capped at 4096 UTF-8 bytes. |
| `Sources/SanguineCore/Annotations.swift` | Annotation sync: stable UUIDs, queued and in-flight operations retried with the same operation ID, changes against a stale head kept as conflicts, server changes applied only where this Mac has nothing pending. Annotations in another reader's format are never changed. |
| `Sources/Sanguine/` | Ink's Blood desktop design: the library (Reading, Covers, Index), the spread reader, the floating note, selection and highlights, the Contents and Highlights panels, link and note follow with a return bar, appearance, and the position chooser. `Script.swift` is a verification driver. It runs only when `SANGUINE_SCRIPT` is set. |
| `Sources/sanguine-check/` | Headless checks of the core against a real `desk` binary and, with `--server`, a server. |

## Build

```sh
# engine/: build the bridge (Blood 0.0.23)
blood build desk.main -o build/desk
# desktop/: build the app. Xcode is needed for the SwiftUI macros; the script uses it through DEVELOPER_DIR.
SANGUINE_ATS_HOST=europa.example.ts.net scripts/build-app.sh ../engine/build/desk ../engine/assets/fonts OUT_DIR
```

`build-app.sh` copies `desk` to `Contents/Helpers/desk`. It copies the four Literata faces and their OFL license to `Contents/Resources/fonts`. It signs the bundle ad hoc. `SANGUINE_ATS_HOST` is optional. It adds one plain-HTTP exception for a `.ts.net` or `.local` host. Otherwise the app allows only HTTPS and local networking.

## Check

```sh
swift build -c release
SANGUINE_HOME=$(mktemp -d) .build/release/sanguine-check ../engine/build/desk ../engine/assets/fonts/Literata BOOK.epub
SANGUINE_HOME=$(mktemp -d) SANGUINE_SERVER_CONFIG=/private/server.json .build/release/sanguine-check … BOOK.epub --server
```

`--server` writes progress for the book with the same digest. It also leaves one review record on the server. Use only a disposable server.

## Data and configuration

| Path | Holds |
| --- | --- |
| `~/Library/Application Support/Sanguine/books/<sha256>/book.epub` | Read-only original copies |
| `…/library.json` | Titles, authors and the chosen position on this Mac |
| `…/settings.json` | Theme, contrast, rules, corners, type size, pages |
| `…/highlights/<sha256>.json` | This Mac's highlights for the book |
| `…/sync.json` | Device ID, change cursor, server books, confirmed heads, queued and in-flight choices, conflicts |
| `…/server.json` | Optional: `{"url": "http://host:port", "tokenFile": "/absolute/path"}`. Only loopback, private or Tailscale hosts may use plain HTTP. The token file must have mode 600. The token never enters the bundle, logs or `sync.json`. |

`SANGUINE_HOME` moves the whole folder, and `SANGUINE_SERVER_CONFIG` names another configuration. Both are for tests.

## Reading position rules

- A deliberate turn saves the left page's progress string. Opening, resizing, changing type and previewing a note save nothing.
- An open with a saved string that the engine refuses keeps the saved string. The reader then chooses to start from the beginning. The app never guesses another place.
- Another device's position is adopted only for books that are not open and have no unsent choice. An open book gets an offer, and its page never changes by itself.
- If this Mac has an unsent or rejected choice and another device moved, the book shows CHOOSE. The reader picks one. Keeping this Mac's position sends a new operation against the current head. Taking the other device's position sends nothing.
- A server position in another format, such as a KOReader XPointer, stays stored but is not opened.

## Highlight rules

- Drag across text on either page to select it. Pick a color to save it. Click a highlight to change its color or remove it.
- Overlays come from the engine's cell positions, so they follow resize and type size.
- A change that reaches the server after another device changed the same highlight is kept for review. The Highlights panel shows it as CHANGED ON ANOTHER DEVICE. Keep this Mac's sends this Mac's version against the current head. Use the other takes the server's version and sends nothing.

## Keys

← → Space PageUp PageDown turn. + and − change type size. T opens Appearance. C opens Contents. H opens Highlights. M shows the bar. Esc closes the note, the panel or the bar, and then returns to the library. ⌘O opens files, and you can also drop EPUBs on the library. ⌘R syncs.

## Limits

- No page count or font family choice: `desk` does not offer them yet.
- Contents are only as nested as the book's navigation document. Some books, such as War and Peace from Standard Ebooks, are flat.
- Highlight conflicts are resolved one at a time. Selection snaps to whole engine cells.
- A click asks the engine for a note first, so each click costs one extra request (about 1 ms).
- The app signs itself ad hoc for this Mac only. Distribution needs a Developer ID and notarization.
- Plain HTTP is accepted only for the one host named at build time. The test server has no TLS.
