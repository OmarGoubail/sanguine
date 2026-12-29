# Sanguine desktop

Run `desktop/blood/build.sh OUT_DIR` from the checkout root. Use an empty output directory. The script never installs the app.

| Target | Build requirements | Run from OUT_DIR | Transfer package |
| --- | --- | --- | --- |
| Linux x86-64 | C compiler, unzip, Vulkan driver, Wayland, XCB, xkbcommon, FreeType, HarfBuzz and Fontconfig development headers | `Sanguine/Sanguine` | `Sanguine-linux.tar.gz` |
| macOS 15.0+ | Xcode command line tools and Metal | `Sanguine.app/Contents/MacOS/Sanguine` | `Sanguine-mac.zip` |

Both builds need Blood 0.0.23, Bash, curl, tar, patch and shasum. The first build needs network access. The script verifies the Blood sources and the Linux wgpu-native download. Set `BLOOD_SOURCE` to the absolute path of a Blood Git clone with the locked revision to skip the source download. Set `WGPU_ZIP` to the absolute path of the Linux x86-64 v29.0.1.1 release zip to reuse it.

`desktop/blood/ink` implements the app in Blood. It calls the `desk` EPUB engine directly. Blood UI uses Metal on macOS and Vulkan on Linux. Only the temporary build copy receives the native file drop hooks and the Blood HTTPS patch for server key checks. The Mac bundle has a separate identifier and an ad hoc signature. The ZIP has no notarization or Developer ID signature.

## Build and check a disposable copy

Run these commands in the extracted source directory. Keep the working path free of spaces for the capture script. The script uses temporary homes and the supplied EPUBs. It checks the real UI at both 1× and 2×. Linux needs a Vulkan driver even without a display. Mesa lavapipe works.

```sh
out=$(mktemp -d)
desktop/blood/build.sh "$out"
bin="$out/Sanguine/Sanguine"
if [ "$(uname)" = Darwin ]; then bin="$out/Sanguine.app/Contents/MacOS/Sanguine"; fi
desktop/blood/check.sh "$bin" "$out/captures"
# Optional: decode pairing screenshots with Python 3 and ZBar (zbarimg).
python3 desktop/blood/pairing_test.py "$bin" "$out/pairing"
# Optional interactive launch. Use a fresh home, with no linked library.
env -u SANGUINE_SERVER_CONFIG SANGUINE_HOME="$out/reader" "$bin" prototypes/assets/books/moby.epub
```

The [engine checks](../engine/README.md) run in `engine` and cover `tools/*` without desktop dependencies. Check the desktop in a fresh build directory. `stage.sh` copies the desktop into `ui/tools/ink` with its private Blood UI and TLS dependencies. On Linux, set `WGPU_ZIP` first. The tests use a temporary loopback server. The optional HTTPS fixtures need Python 3 and OpenSSL 3.

```sh
root=$PWD
out=$(mktemp -d)
(cd server && blood build sanguine_server.main -o "$out/test-server")
(
  cd "$out" || exit 1
  if [ "$(uname)" = Linux ]; then unzip -q "$WGPU_ZIP" -d wgpu; fi
  "$root/desktop/blood/stage.sh" || exit 1
  cd ui || exit 1
  blood check tools/ink || exit 1
  unset SANGUINE_SERVER_CONFIG
  export SANGUINE_TEST_SERVER="$out/test-server" SANGUINE_TEST_EPUB="$root/engine/bench/controlled/hiawatha.epub"
  export LD_LIBRARY_PATH="$PWD/tools/ink/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
  BLOOD_TEST_VM=1 BLOOD_NO_VERDICT_CACHE=1 blood test tools/ink || exit 1
  python3 "$root/desktop/blood/transport_test.py"
)
```

## Use the Blood reader

Open local EPUBs from the command line, drop them on the window, or choose **Add EPUB**. Linux uses Zenity for the optional file picker. You can always enter a path. Use Ctrl on Linux and Command on macOS for O (open), L (library), F (search) and R (sync). Arrow keys turn pages. Use `/` to search, `t` for Appearance, `f` for Flip or Scroll, `q` for Quiet, and `j` for a thought. Drag across text to copy or highlight it. Click a highlight to change or remove it.

Journal → Reading log → Export books starts with one book and excludes private entries. Select additional books to include them. A blank path copies the export. A new path saves it. The reader will not replace an existing file.

In Devices, choose **Pair** and enter the library address or link. The desktop creates the QR code locally. It includes the library address, optional public key pin and eight-letter code. The owner can also enter the letters in **Devices → Approve**. Compare both codes before approval. Choose **Check approval** on the new device. For links of 300 bytes or more, use the letters alone.

The Blood reader uses a separate `Sanguine Blood` folder in the user configuration directory. It stores books by SHA-256 and replaces `desktop.json` atomically. The reading state and local sync state share one file. `SANGUINE_HOME` overrides the folder and requires mode 700. Never point both apps at the same folder. To test migration, use a private copy of `books`, `library.json`, `settings.json`, `highlights`, `journal` and `stats.json`. The reader imports these files when `desktop.json` does not exist. It does not migrate Swift sync queues. Finish outstanding sync operations in the old app before migration. Pair separately in Devices.

## Swift reference and shared iOS code

The rest of this guide describes the previous macOS target and its data formats. The Blood build does not use Swift or launch a separate reader process.

A native macOS reader for Sanguine. Swift with SwiftUI and AppKit, macOS 14 or later. The Blood engine draws every page. The app talks to it through the `desk` process described in [engine/tools/desk/README.md](../engine/tools/desk/README.md).

| Piece | Does |
| --- | --- |
| `Sources/SanguineCore/Engine.swift` | Starts `desk EPUB FONT_PREFIX`. Sends one JSON request per line and reads one reply per line. Checks each page reply: size, base64 pixels, storable progress. |
| `Sources/SanguineCore/Spread.swift` | Puts one or two facing pages over the single engine cursor. Keeps the left page's exact point through resizes, lookups and previews: it returns to the left page by opening its progress, never by turning back. Tells pages apart by progress string, as the protocol repeats a page at both ends of the book. |
| `Sources/SanguineCore/Column.swift` | Scroll flow: a window of at most eight consecutive pages over the same cursor. Adding a page at one end drops one at the other. |
| `Sources/SanguineCore/Library.swift` | Keeps a read-only copy of each EPUB, named by SHA-256. Checks the digest again before it trusts a saved position. |
| `Sources/SanguineCore/EPUBMetadata.swift` | Reads the title and author from the package. Treats them as untrusted: bounded ZIP and XML reads, no external entities, control and bidi characters removed, length capped. |
| `Sources/SanguineCore/Sync.swift`, `Link.swift` | The library server client from `docs/reading-position.md`: catalog, verified download, change log with cursor, progress operations with stable IDs, and conflicts kept for the reader. |
| `Sources/SanguineCore/Search.swift` | In-book search over the engine's `search` request: paging by cursor through empty batches, skipped and stopped searches reported as partial, the return point, and contents headings placed with `locate`. |
| `Sources/SanguineCore/Highlights.swift` | Highlights per book, stored in `highlights/<sha256>.json`. Locator `{"sanguine":1,"start":S,"end":E}` with `end` exclusive and both in one chapter. Quote capped at 4096 UTF-8 bytes. |
| `Sources/SanguineCore/Pagination.swift` | Page counts in a second, background-priority `desk`: `paginate` for every spine entry and `locate` for each contents heading, under all seven layout settings. A new layout or a close ends the running process at once; a count for an old layout is never delivered. Maps a position to the last canonical page start at or before it. |
| `Sources/SanguineCore/Annotations.swift` | Annotation sync: stable UUIDs, queued and in-flight operations retried with the same operation ID, changes against a stale head kept as conflicts, server changes applied only where this Mac has nothing pending. Annotations in another reader's format are never changed. |
| `Sources/SanguineCore/Journal.swift` | The private reading journal from `docs/reading-journal.md`: reads, status, dates, rating, review, chapter thoughts and which highlights are private, in `journal/<sha256>.json`. Builds the Markdown and plain text export from the selected books only. Private entries are left out unless the reader includes them, and the file never mentions them. |
| `Sources/SanguineCore/ReadingStats.swift` | Estimated reading time: a clock that counts the time between real inputs while text is on screen and drops any gap over the idle limit, the split at local midnight, and `stats.json`. |
| `Sources/SanguineCore/Access.swift` | Device pairing and agent grants from [device pairing](../docs/device-pairing.md) and [agent access](../docs/agent-access.md). This Mac asks for an RFC 8628 code and polls for its token. An owner looks up a code, allows or denies it, renames and removes devices, and creates and revokes agent grants. No UI. |
| `Sources/Sanguine/AccessModel.swift`, `AccessView.swift` | Ink's Devices and Agents screens. They open over the library from Sanguine › Devices… (⇧⌘D) or the sidebar link. They never touch reading state. |
| `Sources/Sanguine/` | Ink's Blood desktop design: the library (Reading, Covers, Index, Journal, Statistics), the reader with its header, optional sidebar (Contents, Highlights, Search) and Quiet mode, Flip with one or two pages and Scroll with one column, the floating note, selection and highlights, link and note follow, one return bar for every jump, Appearance with previews, and the position chooser. `ReadingSettings.swift` holds the settings and their scopes. `Script.swift` is a verification driver. It runs only when `SANGUINE_SCRIPT` is set. |
| `Sources/sanguine-check/` | Headless checks of the core against a real `desk` binary and, with `--server`, a server. |
| `Sources/sanguine-access-check/` | Headless checks of codes, QR payloads, pins and the private access file. With `--server`, it pairs, denies, removes and self-revokes devices and creates and revokes a grant on a disposable server. |

## Build

```sh
# engine/: build the bridge (Blood 0.0.23)
blood build desk.main -o build/desk
# desktop/: build the app. Xcode is needed for the SwiftUI macros; the script uses it through DEVELOPER_DIR.
SANGUINE_ATS_HOST=europa.example.ts.net scripts/build-app.sh ../engine/build/desk ../engine/assets/fonts OUT_DIR
```

`build-app.sh` copies `desk` to `Contents/Helpers/desk`. It copies the four Literata faces and their OFL license to `Contents/Resources/fonts`. It signs the bundle ad hoc. `SANGUINE_ATS_HOST` is optional. It names one `.ts.net` or `.local` host whose library uses a self-signed key, such as a private library reached by its library link. Without it, macOS App Transport Security refuses a self-signed key on that name, even when the pin matches. The exception key (`NSExceptionAllowsInsecureHTTPLoads`) would also allow plain HTTP, so the app itself refuses plain HTTP to every host except this Mac. The pin does the trust work. Otherwise the app allows only HTTPS and local networking.

## Check

```sh
swift build -c release
swift test   # journal store and export, byte for byte against docs/reading-journal.md
SANGUINE_HOME=$(mktemp -d) .build/release/sanguine-check ../engine/build/desk ../engine/assets/fonts/Literata BOOK.epub
# Search and return, with a desk that answers `search`:
SANGUINE_HOME=$(mktemp -d) .build/release/sanguine-check … warpeace.epub --search "Prince Andrew" --overlap aha --miss qzxjv
# --pages also checks page counts. It needs a desk with paginate.
SANGUINE_HOME=$(mktemp -d) .build/release/sanguine-check ../engine/build/desk ../engine/assets/fonts/Literata BOOK.epub --pages
SANGUINE_HOME=$(mktemp -d) SANGUINE_SERVER_CONFIG=/private/server.json .build/release/sanguine-check … BOOK.epub --server
```

`--server` creates a collection and tests adding and removing a book. It also writes progress, annotations and review records. Use only a disposable server.

```sh
# Offline. CERT.der and its pin from: openssl x509 -pubkey -noout | openssl pkey -pubin -outform der | openssl dgst -sha256 -binary | base64
.build/release/sanguine-access-check [--cert CERT.der sha256/PIN]
# Against a disposable loopback server that runs with SANGUINE_TOKEN read from OWNER_TOKEN_FILE (mode 600)
.build/release/sanguine-access-check --server http://127.0.0.1:PORT OWNER_TOKEN_FILE --agents
```

It never prints a token, a device code or a connect code.

## Data and configuration

| Path | Holds |
| --- | --- |
| `~/Library/Application Support/Sanguine/books/<sha256>/book.epub` | Read-only original copies |
| `…/library.json` | Titles, authors and the chosen position on this Mac |
| `…/settings.json` | All books: theme, contrast, rules, corners and the default type. This book: type settings that differ from the default, by digest. This device: Quiet, sidebar, library view. Older files with `typeSize` and `pages` are read into the default type. |
| `…/highlights/<sha256>.json` | This Mac's highlights for the book |
| `…/journal/<sha256>.json` | The private journal for the book, mode 600. Never sent to a server. Marking a highlight private changes only exports; the highlight still syncs. |
| `…/stats.json` | Estimated reading time by local day and book digest, and whether counting is paused, mode 600. Never sent to a server. |
| `…/sync.json` | Device ID, change cursor, server books, collections and memberships, confirmed heads, queued and in-flight choices, conflicts |
| `…/device.json` | Mode 600. This Mac's pairing: library addresses, TLS pin, device ID, name, role, scopes and its `sgd_` token. The app refuses the file if group or others can read it. It never shows or logs the token. Disconnecting revokes the token and deletes the file. |
| `…/server.json` | Optional: `{"url": "http://host:port", "tokenFile": "/absolute/path"}`. Plain HTTP works only for `127.0.0.1` or `localhost`. Every other host needs HTTPS. The token file must have mode 600. The token never enters the bundle, logs or `sync.json`. |

`SANGUINE_HOME` moves the whole folder, and `SANGUINE_SERVER_CONFIG` names another configuration. Both are for tests. `SANGUINE_PAGE_COUNTS=0` turns off page counts.

With a server configured, the Mac can browse the last saved catalog and collections offline. Only downloaded books open offline. Creating a collection or changing membership requires a connection. A failed refresh keeps the previous catalog. If an edit loses its reply, refresh to see what the server saved.

The Mac keeps separate caches and queues for each server URL and credential. The first uses `sync.json`. Other connections use `sync-<fingerprint>.json`. Reconnect with the original settings to send pending changes. If a different library answers at the same address, sync stops.

The library ID stays the same across restores. Older caches use the original generation from their change cursor as that ID. When the generation changes, the Mac rebuilds the catalog, positions and highlights before it sends edits. It compares the restored values with pending edits even if the revision numbers match. A change to a missing edition waits for that edition to return. Servers that report `libraryID` must accept writes at `/v1/libraries/{generation}/operations`. The Mac never retries a refused write on the older route.

Only the local server owner can create collections and change membership. Connect to `127.0.0.1` or `localhost` with the server port. Refresh the catalog before editing. The server must return `X-Sanguine-Collection-Generation` on `GET /v1/collections` and check that generation on writes to `/v1/libraries/{generation}/collections`. Older servers allow browsing only. Update the server to edit collections. If the server refuses collection access, reading sync can still run.

While upgrading offline, the Mac saves turns and highlights for previously linked copies. They stay pending until the original library is verified. After a mismatch, the Mac hides that catalog even on offline restarts. If the queue file cannot be replaced, the Mac tries to save local edits beside it in a `.recovery` file. On restart, the newer copy wins. If the folder is unwritable or the disk is full, keep the app open. Fix the file permissions or free disk space, then use Sync Now.

## Reading position rules

- A deliberate turn saves the left page's progress string. Opening, resizing, changing type, searching and previewing a note save nothing.
- A jump from Contents, a highlight, a link or a search result saves its new place and keeps one return point: the passage it left. Page turns keep the return point. Returning (the bar, ⌫ or Esc) opens that exact progress string with the current window and type size, saves it, and clears the return point. A refused jump keeps the page, the saved place and the old return point. The return point lives only while the book is open.
- An open with a saved string that the engine refuses keeps the saved string. The reader then chooses to start from the beginning. The app never guesses another place.
- Another device's position is adopted only for books that are not open and have no unsent choice. An open book gets an offer, and its page never changes by itself.
- If this Mac has an unsent or rejected choice and another device moved, the book shows CHOOSE. The reader picks one. Keeping this Mac's position sends a new operation against the current head. Taking the other device's position sends nothing.
- A server position in another format, such as a KOReader XPointer, stays stored but is not opened.

## Reading time

Statistics shows today, the last seven days and each book's total. Choose a day to see its time by book. All figures are estimates.

- Time counts only while a page of text is on screen in the front window, and the Mac is awake and unlocked. A note, Appearance, a sidebar over the page, a sheet, Devices and Agents, another app, hiding the window, sleep and the lock screen stop it.
- Turns, Scroll by wheel, trackpad or scroller, clicks and selections on the page renew it. Opening, resizing, type changes, reflow and saves do not.
- A gap longer than 2 minutes between them counts nothing. Slow pages can be missed and short distractions can count. Tests may set `SANGUINE_STATS_IDLE` to a number of seconds.
- A jump from Contents, Search, Highlights or a link, and the return bar, restart the clock, so the time spent choosing before a jump does not count. Looking through a sidebar without jumping counts like reading, up to the 2-minute limit.
- An interval that crosses midnight is split between the two days. Elapsed time uses the system uptime, so a clock change or a missed sleep notice adds nothing.
- Rereading adds time. Reading time never changes the saved position, and Sanguine does not estimate pages from it.
- Paused counts nothing and keeps the history. Resume counting is next to the paused notice and under On this Mac. Clear statistics removes only reading time; books, positions, highlights and the journal stay.
- Time is written when the clock stops (another app, a cover, sleep, lock, closing the book, quitting) and every 30 seconds while reading. A crash or forced quit while reading loses the time since the last write: up to 30 seconds already counted plus the interval in progress, which is at most 2 minutes.
- `stats.json` that exists but cannot be read is never replaced. Statistics shows why and counts nothing until Sanguine is reopened with a readable file.
- A damaged file, or one with impossible values (seconds that are not a number, below 0 or above 25 hours a day), is first copied to `stats-unreadable-….json`. Only then is `stats.json` replaced with an empty paused file, because the old choice is unknown. If the copy fails, the file is left alone and nothing counts. If the replacement fails, the original stays and the next launch tries again.
- If `stats.json` is missing but a `stats-unreadable-….json` copy exists, counting starts paused until you choose Resume. Only a library with neither starts counting.
- A file from another format version is left unchanged. Statistics says so and counts nothing.
- A pause, resume or clear that cannot be saved says so: a failed clear removes nothing, a failed resume stays paused, and a failed pause holds until Sanguine quits.

## Highlight rules

- Drag across text on either page to select it. Pick a color to save it. Click a highlight to change its color or remove it.
- Overlays come from the engine's cell positions, so they follow resize and type size.
- A change that reaches the server after another device changed the same highlight is kept for review. The Highlights panel shows it as CHANGED ON ANOTHER DEVICE. Keep this Mac's sends this Mac's version against the current head. Use the other takes the server's version and sends nothing.

## Search

- / or ⌘F opens Search in the sidebar. It starts at two letters, ignores case and lists at most 60 matches in reading order. Each copy of a repeated phrase is its own row with its own text around it. Picking a row opens that copy and outlines it.
- A search that cannot cover the whole book says so: the engine skipped a chapter over its size limit, or stopped. The matches found before that stay listed.

## Devices and agents

- Pair this Mac: type the library address. The Mac shows a QR code and an 8-letter code. An owner allows it on their phone. The QR code holds the address, the library's key pin and the code. It never holds a password or token.
- A library link from the server operator, `sanguine://library?v=1&o=<origin>&pin=sha256:<pin>`, can be pasted into the address field. It holds no secret. The Mac then trusts only that key from the first request. The library must name the same key and list the same address, and must serve that key, or the Mac saves nothing. A remote library answers owner setup with `local_only`; its operator approves the first owner on the server terminal.
- Pairing accepts HTTPS, or plain HTTP to a library on this Mac only. A typed address learns a self-signed key from its first answer only on loopback, `.local` and RFC 1918 addresses, and puts its pin in the QR code. A Tailscale name or a public address with a self-signed key needs the library link. The owner's phone compares that pin with its saved pin. The token answer must name the same pin, or the Mac saves nothing. After pairing, a self-signed key must match the pin.
- An owner on this Mac approves devices and manages agents. The owner is an owner pairing in `device.json`, else the legacy token in `server.json`, but only on a Mac that never paired. Once this Mac has paired, the legacy token is never sent again: `paired-before` is written before the first `device.json` and never removed, and Disconnect deletes only `device.json`. A reader Mac sees no owner controls. Every owner screen calls `AccessClient.owner(root:)`, and `send` makes owner requests without exposing the token. Owner replies over 8 MiB are refused.
- Sync uses the paired device's own token and issued device ID, over the pinned transport. A paired `device.json` wins over `server.json`. After Disconnect, the Mac syncs nothing and never falls back to `server.json`; owner screens can still use it. If the owner removes this Mac, sync stops with "Access removed" and keeps every pending change.
- Re-pair starts a new sync file with no cursor, heads or caches. A paired Mac never adopts an older `sync.json`. It copies unsent changes once, only from a verified file for the same library ID. The old file is never rewritten. These stay held on this Mac, with a notice: sent changes, conflicts, an older value for a book or highlight this pairing already changed, and a move that a crash interrupted. `outbox-transfers.json` records each decision before anything moves. Under `.outbox.lock`, an older client checks it before each send, so a change is sent by one pairing at most. Changes move only onto a book or highlight this pairing has no server head for yet; otherwise they are held. Until older outboxes are checked, a paired Mac neither pulls nor pushes, and each sync tries the transfer again. A moved change for a book that already has a server head waits as a conflict for review.
- First owner: on the pairing screen, choose "New library? Set it up with its setup code". Type the library address and the setup code that the server prints on its own terminal. For a self-signed key, confirm the key before the Mac sends the setup code.
- Approve: type the device's code, check it, choose sync and import, then Allow or Deny. Books is always on. A request from the internet needs "I am holding this device".
- Agent grants: choose a name, operations, a fixed list of library books and an end time (1 hour to 30 days). The connect code shows once and leaves this Mac with the screen. Revoke stops the grant at once and can discard its waiting drafts.

## Agent drafts

Agents propose; the owner decides on this Mac. The rules come from `docs/agent-access.md` and `docs/reading-paths.md`.

| Piece | Does |
| --- | --- |
| `Sources/SanguineCore/AgentInbox.swift` | Takes each `…/agent/inbox/<folder>/*.json` once and deletes it. No grant stands behind a local file, so every local draft shows as "Local file, unverified", and the folder name only keeps two folders' draft IDs apart. A refused draft keeps its status, code and pointer and shows under Refused drafts. Draft IDs are lowercase UUIDs. The same body again gets the first receipt; a reused ID with a new body gets `draft_id_reused`. |
| `Sources/SanguineCore/Jackets.swift`, `JacketReview.swift` | Checks and compiles a jacket spec as Studio does (51 golden cases in `Fixtures/jackets.json`). Where the server's validator v3 is stricter, it follows the server: repeated keys are `not_allowed`, the drawing must fit 120 KiB of SVG, text is cut by Unicode scalars at grapheme boundaries (the accessible name at 200), and `'` is written `&apos;`. Accept and skip work in batches. Undo restores the earlier cover only for books not changed since. Use original returns any book to its EPUB cover. The EPUB is never changed. |
| `Sources/SanguineCore/PathDrafts.swift`, `PlaceResolver.swift` | Checks each step against a private `desk` with the reader's `DeskEngine.locate(spine:fragment:)`, `locateRange` for where a spine entry ends, and exact `search`. A step is verified only when the label, spine and fragment exist, both ends locate, and an optional quote matches exactly once with complete search coverage; a quote with more matches than one search returns is not checked. Text follows validator v3: ZWNJ and ZWJ are allowed but never count as visible; other format controls, bidirectional controls, `<` and `>` are refused. Ranges never move. An unchecked, unresolved or changed place never joins a path, never becomes Next up and never opens. Accept writes a new revision after checking the whole path again, so a step ID another accept added is refused. A draft written for an earlier revision needs the owner's explicit "Accept into revision N". Undo restores the revision before. |
| `Sources/SanguineCore/JacketServer.swift` | Owner review of server drafts through the shared `AccessClient`: jackets by the server's review ID (list, decide, undo, original), and path drafts from `GET /v1/paths/drafts`, taken into this Mac's review under the agent's name. Taking the same review ID again adds nothing, so a refresh never accepts a draft twice. A reader device gets the server's owner-only refusal. Step IDs are opaque text up to 120 scalars and are never used as file names. |
| `Sources/Sanguine/AgentReview.swift`, `JacketReviewView.swift`, `PathsView.swift` | The Jackets and Paths screens: one primary action, Next up, a numbered Outline and a separate prerequisite Map. Jackets shows "On the library" (server drafts, owner only; a reader Mac sees why it cannot review) and "On this Mac" (local inbox files). Before accepting a path, the review lists parents and prerequisites that the accept leaves out. Path decisions say "on this Mac": the server has no path decision route yet, so the library still lists the proposal as pending, it counts toward the agent's 200 waiting drafts, and the agent is not told. Undo sits in a bar under the content. Opening a step reads there without saving a position. |
| `Sources/sanguine-agent-check/` | Headless checks of the above. `scripts/retitle-epub.py` makes the long-title EPUBs for `--server`. |

```sh
swift build --product sanguine-agent-check
SANGUINE_HOME=$(mktemp -d) .build/debug/sanguine-agent-check DESK_WITH_LOCATE ../engine/assets/fonts/Literata Fixtures/jackets.json \
  ../engine/bench/controlled/hiawatha.epub ../prototypes/assets/books/moby.epub ../prototypes/assets/books/warpeace.epub DESK_WITHOUT_LOCATE \
  [--server http://127.0.0.1:PORT SETUP_CODE_FILE]
node scripts/jacket-golden.mjs ../prototypes/studio/agents.html > Fixtures/jackets.json   # golden cases from Studio
```

`--server` needs a disposable server with the agent routes and five imported books: the three above and two copies of Hiawatha retitled by `scripts/retitle-epub.py`, one 202 scalars long ending in a joined emoji and one exactly 200 long ending in a combining accent (titles `Tom & Jerry's "<Odd>" cut …` and `… exact …`). Start the server in owner-setup mode with no `SANGUINE_TOKEN`, and pass a file that holds its setup code. The check pairs a real owner with that code, pairs a reader that the owner approves, and checks that the reader is refused. It writes `device.json`, never a legacy token. Data lives in `…/agent/jackets.json`, `…/agent/paths.json` and `…/paths/<id>.json`.

## Keys

← → Space PageUp PageDown turn, or move one screen in Scroll. ⌫ returns to the passage before the last jump. + and − change this book's type size. 1, 2 and 0 choose one page, two pages or Auto for this book. F switches Flip and Scroll. T opens Appearance. C and H show Contents and Highlights in the sidebar, and / or ⌘F shows Search; S shows or hides it. J opens a private journal thought for the current chapter; it moves no page and saves no position. Q switches Quiet; M or the top edge shows the header in Quiet. Esc closes the note, Appearance (keeping changes), a sidebar over the page or the header, follows the return bar, and then returns to the library. ⌘O opens files, and you can also drop EPUBs on the library. ⌘R syncs.

## Appearance

Every change shows on the page at once and keeps the passage at the top. Nothing is written to `settings.json` until Done; Cancel puts back every setting as it was when Appearance opened. Each row names its scope:

| Scope | Settings |
| --- | --- |
| This book | Flow, columns, text size, font, line spacing, margins, alignment. Reset this book drops them. Make default makes them the default; other books keep their own settings. |
| All books | Theme, contrast, rules, corners. Reset appearance restores Ink's look. Corners are square by default. |
| This device | Quiet, sidebar. Below 900 points the sidebar opens over the page and closes after a pick; the saved choice does not change. |

Auto shows two pages when each fits about 45 letters per line. Two keeps its choice in a narrow window and shows one. Scroll always shows one column and keeps the column choice for Flip. Font appears when Fira Sans is bundled; `build-app.sh` copies it with its license when the font directory has it. Previews, resizes and the switch between Flip and Scroll save no position. Scrolling saves the first whole line at the top once it settles.

## Limits

- In Scroll, drag selection and new highlights are not available; existing highlights show. Page joins can sit a little closer than paragraph spacing.
- The footer shows page numbers only after a background count for the current layout. Counting starts one second after a layout appears. Until it ends, or when `desk` refuses a chapter, the footer shows the percentage and the section number.
- A chapter name comes only from a contents heading that `locate` placed. A spine entry is never taken as a chapter. Where an unplaced heading could lie, the footer shows no chapter name.
- Contents are only as nested as the book's navigation document. Some books, such as War and Peace from Standard Ebooks, are flat.
- Highlight conflicts are resolved one at a time. Selection snaps to whole engine cells.
- A click asks the engine for a note first, so each click costs one extra request (about 1 ms).
- The app signs itself ad hoc for this Mac only. Distribution needs a Developer ID and notarization.
- A self-signed key on a `.ts.net` name works only in an app built with `SANGUINE_ATS_HOST` for that host. A default build refuses it and says so.
- Equal library generations do not prove the old outbox is current. A restore keeps the generation, so a change from before a restore can still move.
- The test server has no TLS, so its pin is empty. The pinned transport is tested only against local test fixtures.
- The Mac does not browse mDNS and opens no handoff listener. It has a keyboard, so the address is typed. It cannot scan QR codes, so owners on this Mac type the code.
