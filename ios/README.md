# Sanguine for iPhone

A SwiftUI reader for iOS 17.4 or later. The Blood engine draws every page in process through the `SanguineMobile` binding in [Vendor/SanguineMobile](Vendor/SanguineMobile). The app reads local EPUBs with no network. Paired with a private Sanguine library server, it also downloads books and syncs reading positions and highlights with the Mac.

| Piece | Does |
| --- | --- |
| `Sanguine/LibraryView.swift` | Ink's phone library from Studio `phone.html`: Continue with the last opened book, the other books, and Add from Files with an import summary that reports each file once. |
| `Sanguine/ReaderView.swift` | The engine's page in Studio's phone layout (19 pt Literata, 1.5 leading, 24 pt margins, left aligned) with a quiet header (chapter and title) and Studio's footer: percent read, a bar, and pages left in the chapter. Landscape centers one column of about 70 characters. Tap the left third for back, the middle for controls, the right third for next. Swipes also turn. VoiceOver reads the page text and offers Next page and Previous page. The footer is one element that includes the chapter, because the header is hidden from VoiceOver. |
| `Sanguine/ReaderModel.swift` | The position rules below. |
| `Sanguine/PairingView.swift` | Pairs with a library server: an address, or a whole `sanguine://library?…` link, an optional owner setup code and an optional certificate fingerprint for a self-signed server. Shows the waiting code, the connected library, changes that wait to be sent, sync now, disconnect, revoked access, a different library, and choices for changes made in two places. |
| `Sanguine/PhoneConnection.swift` | The server link: device-only Keychain credentials, book downloads checked against their digest, and queued position and highlight changes that wait offline. It never moves the open page; it offers a newer place above the footer. |
| `Sanguine/Appearance.swift`, `AppearanceSheet.swift` | The Aa sheet: size, Literata or Fira Sans, spacing, margins, alignment and seven themes. Changes preview on the page and save only on Done. |
| `Sanguine/HighlightLayer.swift`, `HighlightsList.swift` | Press and hold to highlight, colours, notes, and the Highlights list. Every change is written locally first, then queued for sync. |
| `Sanguine/BookSearch.swift` | In-book search in a second engine for the same copy, on its own queue, so a search never holds up a turn. It starts on the first query of two or more letters, shows the first rows after 12 matches and stops at 60. A newer query replaces the older one. Each row names its chapter from located headings, or its section when no heading is certain. Also the way back after a jump. |
| `Sanguine/NavigationViews.swift` | Studio's Contents and Search sheets, the "Back to" strip above the footer, and the mark on the picked match. |
| `Sanguine/EngineSession.swift` | Sends desk JSON to the binding on one app-wide serial queue. Checks the copy's SHA-256 before the engine opens it. Refuses page sizes past the binding limits before the engine sees them. |
| `../desktop/Sources/SanguineCore/{Library,EPUBMetadata,DeskProtocol,Access,Sync,Annotations,Highlights,Link,OutboxTransfer}.swift` | Shared with the macOS reader: the library store, metadata, desk replies, pairing, sync and highlights. |

## Build and test

Run on a Mac with Xcode 26 or later, [XcodeGen](https://github.com/yonaskolb/XcodeGen) and Blood 0.0.23.

```sh
# Sanguine root: build the binding (arm64 device and Simulator slices)
ios/Vendor/SanguineMobile/build.sh
# ios/
xcodegen generate
xcodebuild -project Sanguine.xcodeproj -scheme Sanguine -destination 'platform=iOS Simulator,name=iPhone 17 Pro' test -only-testing:SanguineTests
```

Unsigned Simulator builds embed `Simulator-Keychain.plist` (only `application-identifier`) through a Simulator-only linker flag, because the Keychain refuses every call from an app without one. Device builds use normal signing. The Simulator does not prove device Keychain behavior.

`SanguineTests` has five parts. `EngineResumeTests` uses the real engine with Hiawatha, Moby-Dick and War and Peace at iPhone size. `NavigationTests` uses the real engine for search, Contents and Return: a repeated phrase, chapter jumps, reflow, refusals, a restart and whole-book searches beside page turns. `ReaderPositionTests` uses `FixtureEngine`, a labeled test double that draws nothing, to check the position rules. `AppearanceTests` and `HighlightTests` use the real engine for previews and reflow, and for highlight offsets and quotes. Set `TEST_RUNNER_SANGUINE_PROOF_DIR` to keep the engine's pages as PNG.

`SanguineUITests` drives the app: import, tap turns, rotation, the library and a relaunch. Before you run it, copy `war-and-peace.epub`, `moby-dick.epub`, `hiawatha.epub`, `notes.pdf` and a damaged `broken.epub` to Files › On My iPhone. In the Simulator, that folder is the `File Provider Storage` folder in `xcrun simctl get_app_container booted com.apple.DocumentsApp groups` (group `group.com.apple.FileProvider.LocalStorage`). Set `TEST_RUNNER_SANGUINE_UI_HOME` to a disposable folder and `TEST_RUNNER_SANGUINE_UI_SHOTS` to keep screenshots. `NavigationUITests` needs no Files setup: set `TEST_RUNNER_SANGUINE_UI_NAV_BOOK` to the full path of `prototypes/assets/books/moby.epub` and it makes its own library. `HighlightFlowUITests` needs `TEST_RUNNER_SANGUINE_UI_HOME` to hold a library with `SanguineTests/unicode.epub`.

## Reading position rules

- A turn that moves saves the new page's progress string. A turn at either end of the book saves nothing and says "Start of book" or "End of book".
- Opening, rotating and resizing save nothing.
- A saved string the engine refuses stays saved. The reader can start from the beginning. The app never guesses another place.
- If the engine throws, the app discards it, drops the turns that were waiting, and shows the problem. Try again opens a new engine at the last page the engine confirmed. A turn without a reply is never repeated.
- A rotation before the first page arrives reopens the place that open asked for. After Start over, that is the beginning, not the refused saved place.
- The open book and its page come back after a relaunch.

## Search, Contents and Return

- Opening Search or Contents, typing, and reading results move nothing and save nothing.
- Picking a match opens its first visible character with the current settings and marks its exact bytes on the page. Each copy of a repeated phrase is its own row and opens its own place. Picking a heading uses the engine's `jump`.
- Every picked match or heading saves the new page and keeps one way back: the page the reader left. Turns, rotation and resizing keep it. Back to reopens that exact passage with the current settings, saves it and clears the way back. The x discards it without moving.
- A jump the engine refuses keeps the page, the saved place and the earlier way back, and says so above the footer.
- The way back lasts for the reading session. A relaunch opens the saved place.

## Chapter and pages left

- The header names the nearest contents heading at or before the page. Headings in the current chapter count only after `locate` confirms their offset in the same chapter text. Nested contents add the part, as in "Book One · Chapter I". Front matter before the first heading has no label.
- Pages left come from one `paginate` of the current chapter with all seven layout settings, sent after the page is drawn. The count stops at the next heading `locate` places in the same entry, so an entry that holds several chapters counts only this one. It shows only when the page begins exactly at one of its starts and every heading in the entry is placed, and never on front matter. After a mid-page resume or a reflow, it stays hidden rather than guess. The app never counts the whole book.
- The footer shows "<1% read" once the position is past the start of a long book.

## Notices

The build copies Literata and Fira Sans with their licenses to `fonts/` and every file in `engine/licenses` (with its provenance `README.md`) plus bloodbuzz's license to `licenses/` in the app. The linked engine contains bgrep, bloodbuzz/HarfRust, Unicode data and typst-blood code.

## Data

`~/Library/Application Support/Sanguine/` in the app container holds the same `books/<sha256>/book.epub` and `library.json` as the macOS reader. `SANGUINE_HOME` moves it, for tests.

## Not yet

Covers, the Covers and Index tabs, following links, and creating a highlight with VoiceOver.
