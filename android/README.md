# Sanguine for Android

A native Android reader for Sanguine. It uses Kotlin and platform views, needs Android 9 (API 28) or later, and runs on ARM64 devices. The Blood engine draws every page in process through `io.sanguine.engine.NativeReader` from [engine/](engine/README.md). The app follows Studio's `prototypes/studio/phone.html` in the Blood theme with square corners.

| Piece | Does |
| --- | --- |
| `app/…/engine/ReaderSession.kt` | Sends [desk JSON](../engine/tools/desk/README.md) requests through an `EngineConnection` and checks each page reply: size, base64 gray pixels and a `sanguine:1` progress string. |
| `app/…/ReadingController.kt` | Applies the position rules for one open book. It also recovers after failures. |
| `app/…/library/` | Imports local EPUBs from Files. Each EPUB is stored as a read-only copy under `books/<sha256>/book.epub`. Titles and positions go in `library.json`. The package XML is read with bounded reads and refused if it has a DTD. |
| `app/…/ui/LibraryActivity.kt` | Library with Continue and All books. Shows an import summary that reports each file once: Added, Already in library, Not an EPUB or Damaged. |
| `app/…/ui/ReaderActivity.kt` | Shows the page between a header and a footer whose progress bar stays centred. The header names the nearest contents heading at or before the top line, with its parent part when the contents are nested. It hides a heading that repeats the title. The left third of the page turns back. The right third turns forward. The middle shows controls. Swipes and page keys also turn. |
| `app/…/engine/PageCounter.kt` | Counts the current chapter's pages with `paginate` on a second engine session and thread. The footer shows "N pages left in chapter" only on chapter pages, from such a count for the current layout, ending at the next located heading. |

## Build

```sh
# engine/, once: Blood 0.0.23 on PATH
blood pkg fetch
# android/: SDK 35, Build Tools 35.0.0 and NDK 28.2.13676358 in ANDROID_HOME; JDK 17 or 21
./gradlew assembleDebug
```

The debug APK is `app/build/outputs/apk/debug/app-debug.apk`. It contains only `arm64-v8a` libraries, so it does not install on an x86_64 emulator.

## Check

```sh
# engine/: the same engine built for the Linux host
blood build desk.main -o build/desk
# android/
SANGUINE_DESK=$PWD/../engine/build/desk SANGUINE_SHOTS=/tmp/shots ./gradlew :app:testDebugUnitTest
```

The JVM tests do not run on Android. Tests that need the engine drive the real Blood engine through the host `desk` process, with the same JSON that `NativeReader` takes. Without `SANGUINE_DESK`, those tests are skipped. `ScreensTest` runs the activities in Robolectric with native graphics and writes PNGs to `SANGUINE_SHOTS`. Test books come from `engine/bench/controlled/hiawatha.epub` and `prototypes/assets/books/`. Each test uses its own temporary home.

## Reading position rules

- Only a turn that moves saves. It saves the new top line, its percentage and the contents label. Opening, rotating, resizing and showing controls save nothing.
- A saved position that the engine refuses stays saved. The reader offers Start from the beginning, and that choice also saves nothing until the next turn.
- After any failed request, the app discards the engine session. The last confirmed page stays under the error sheet, which blocks taps. Try again opens the last position that was opened or turned to, on a new session. A failed turn is never repeated.
- Engine calls run on one worker thread. When the reader closes, results that arrive late are ignored. Queued work drains, and then the session closes on the worker thread.
- Pages are drawn at no more than 4096 px per side and 8,388,608 pixels. A larger screen gets a smaller page that is scaled up.
- Text is ragged right (`justify:false`), as Studio's Left default. Lines stay near 70 characters: a wide screen gets a centred column.
- Percent read shows "<1%" once the place is past the very start.

## Limits

- Type size (19 sp) and margins (24 dp) are fixed. Font, theme and Aa settings are not implemented.
- There is no whole-book page count. The footer shows percent read, with chapter N of M until the chapter's pages are counted.
- Only entries labelled "Chapter" or "Ch." are counted as chapters. Parts come only from nested contents; flat contents, such as War and Peace's, name the chapter alone.
- When a contents entry in the current file cannot be located, the header falls back to the file's first entry and pages left are hidden.
- There is no server sync, contents panel, highlights, notes or volume-key turning.
