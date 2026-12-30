# Sanguine Blood desktop

Run `blood-desktop/build.sh OUT_DIR` from the checkout root. Use an empty output directory. The script never installs the app.

| Target | Build requirements | Run from OUT_DIR | Transfer package |
| --- | --- | --- | --- |
| Linux x86-64 | C compiler, unzip, Vulkan driver, Wayland, XCB, xkbcommon, FreeType, HarfBuzz and Fontconfig development headers | `Sanguine/Sanguine` | `Sanguine-linux.tar.gz` |
| macOS 15.0+ | Xcode command line tools and Metal | `Sanguine.app/Contents/MacOS/Sanguine` | `Sanguine-mac.zip` |

Both builds need Blood 0.0.23, Bash, curl, tar, patch and shasum. The first build needs network access. The script verifies the Blood sources and the Linux wgpu-native download. Set `BLOOD_SOURCE` to the absolute path of a Blood Git clone with the locked revision to skip the source download. Set `WGPU_ZIP` to the absolute path of the Linux x86-64 v29.0.1.1 release zip to reuse it.

`blood-desktop/ink` implements the app in Blood. It calls the `desk` EPUB engine directly. The Mac build uses `blood-desktop/Resources`. Tests use the EPUBs and jacket cases in `blood-desktop/Fixtures`. Blood UI uses Metal on macOS and Vulkan on Linux. Only the temporary build copy receives the native file drop hooks and the Blood HTTPS patch for server key checks. The Mac bundle has a separate identifier and an ad hoc signature. The ZIP has no notarization or Developer ID signature.

## Build and check a disposable copy

Run these commands in the extracted source directory. Keep the working path free of spaces for the capture script. The script uses temporary homes and the supplied EPUBs. It checks the real UI at both 1× and 2×. Linux needs a Vulkan driver even without a display. Mesa lavapipe works.

```sh
out=$(mktemp -d)
blood-desktop/build.sh "$out"
bin="$out/Sanguine/Sanguine"
if [ "$(uname)" = Darwin ]; then bin="$out/Sanguine.app/Contents/MacOS/Sanguine"; fi
blood-desktop/check.sh "$bin" "$out/captures"
# Optional: decode pairing screenshots with Python 3 and ZBar (zbarimg).
python3 blood-desktop/pairing_test.py "$bin" "$out/pairing"
# Optional interactive launch. Use a fresh home, with no linked library.
env -u SANGUINE_SERVER_CONFIG SANGUINE_HOME="$out/reader" "$bin" blood-desktop/Fixtures/books/moby.epub
```

`SANGUINE_SCRIPT` names a replay script; the app then runs headless in the window size from `SANGUINE_WIDTH` and `SANGUINE_HEIGHT` (default 1120 × 780) and exits at the end. Each line is one step. `tap LABEL` clicks the first control with that accessible label, `press PATH` clicks a node by its key path such as `root/reader/header/aa` (a `#3` segment names the fourth row of a list), and `drag PATH X1 Y1 X2 Y2` drags inside that node. `key`, `cmd`, `text`, `wheel`, `do COMMAND` and `capture FILE` drive the window; `labels` prints every label on screen. Checks such as `screen`, `panel`, `chapter`, `notice`, `field`, `copied`, `size`, `theme`, `sidebar`, `quiet`, `sees` and `lacks` stop the script on a mismatch and print what they found. `SANGUINE_DEMO=1` adds placeholder server-only, downloading and failed rows to the shelves for captures.

The [engine checks](../engine/README.md) run in `engine` and cover `tools/*` without desktop dependencies. Check the desktop in a fresh build directory. `stage.sh` copies the desktop into `ui/tools/ink` with its private Blood UI and TLS dependencies. On Linux, set `WGPU_ZIP` first. The tests use a temporary loopback server. The optional HTTPS fixtures need Python 3 and OpenSSL 3.

Linux needs both settings below. Put the absolute path to `ui/tools/ink/lib` in `LD_LIBRARY_PATH` so native tests can load `libwgpu_native.so`. Keep `BLOOD_TEST_VM=1` to run pure tests in the VM. With Blood 0.0.23, three pure tests fail to load that library in the native runner even with the path set.

```sh
root=$PWD
out=$(mktemp -d)
(cd server && blood build sanguine_server.main -o "$out/test-server")
(
  cd "$out" || exit 1
  if [ "$(uname)" = Linux ]; then unzip -q "$WGPU_ZIP" -d wgpu; fi
  "$root/blood-desktop/stage.sh" || exit 1
  cd ui || exit 1
  blood check tools/ink || exit 1
  unset SANGUINE_SERVER_CONFIG
  export SANGUINE_TEST_SERVER="$out/test-server" SANGUINE_TEST_EPUB="$root/engine/bench/controlled/hiawatha.epub"
  export LD_LIBRARY_PATH="$PWD/tools/ink/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
  BLOOD_TEST_VM=1 BLOOD_NO_VERDICT_CACHE=1 blood test tools/ink || exit 1
  python3 "$root/blood-desktop/transport_test.py"
)
```

## Phone screens

A window narrower than 600 points draws the phone screens from `prototypes/studio/phone.html`. They share the model, library, sync, storage, journal and reader code with the desktop. The `phone*.blood` files hold the phone layouts and page gestures. A tap in the outer third of a page turns it, a tap in the middle shows the controls, a sideways swipe turns the page and a held finger selects a sentence.

`blood-desktop/phone.sh BIN OUT_DIR` replays the phone states headless at 402 × 778 points, the safe area of the iPhone 18 Pro Simulator. Set `W` and `H` for another size. When `agent-browser` and ImageMagick are installed, it also renders the same prototype states and writes `pair-*.png` with the prototype on the left. `PROTO=0` skips the prototype. Linux draws Unicode stand-ins for the SF Symbols that iOS shows.

## iPhone app

The iPhone app runs the same Blood code inside Blood UI's UIKit adapter, `BloodViewController`. `ink/ios.blood` exports the four calls the adapter makes and runs the desktop loop once per event. `ios/SanguineHost.m` adds the host calls the adapter leaves to the app and the scene delegate. On a Mac with Xcode and Blood 0.0.23, `blood-desktop/ios/build.sh OUT_DIR` builds `OUT_DIR/Sanguine.app` for the Simulator with bundle ID `dev.sanguine.blood`. Add `fixtures` to bundle the fixture books, which the app adds at launch. `DEBUG=1` builds in the automation below, `SANGUINE_BENCH`, `SANGUINE_COMMANDS` and `SANGUINE_TRACE`; release builds take only the `import PATH` commands the Files picker sends.

```sh
DEBUG=1 blood-desktop/ios/build.sh "$out" fixtures
xcrun simctl install booted "$out/Sanguine.app"
SIMCTL_CHILD_SANGUINE_BENCH=15 xcrun simctl launch booted dev.sanguine.blood
```

`SANGUINE_BENCH=SECONDS` waits that long, then drives the app with the events UIKit sends and times each one, from the event to its frame submitted to Metal, including any wait for a free drawable: 40 taps that rest 80 ms on the page, timed apart at the finger down and at the lift that turns the page, 180 frames of scrolling in Scroll mode, and three searches in War and Peace. It writes the results to `Documents/bench.txt` in the app's data container.

The desktop runs its page-count, sync and download workers as tasks that talk to the window over channels. UIKit owns the iPhone's run loop, so no Blood scope lasts between events. There the queues live in a shared `std.hot` box, and `SanguineHost.m` starts a thread that calls `blood_ios_work`. It runs the desktop's worker functions until the app closes, as desktop `main` does. While a worker has work or a reply waits, the app asks UIKit for frames, so replies arrive without input, as the desktop loop polls.

Add books opens the Files picker. The app sets a request bit that `SanguineHost.m` clears before the adapter reads the rest, presents `UIDocumentPickerViewController` for EPUBs, and sends each copy back as `import PATH`. `SANGUINE_COMMANDS` sends app commands, one per line, from 3 s after launch, so a script can show a state such as `browse` without touching the screen. A `sleep SECONDS` line waits before the next command, and `state` prints where the app is, including the pairing code, to standard error.

### On an iPhone

`TEAM=TEAM_ID blood-desktop/ios/install-device.sh OUT_DIR` installs the app on the paired iPhone, or on `DEVICE=UDID`. Xcode must be signed in to the team's Apple account. A free Personal Team gets a profile only from Xcode's automatic signing, so `ios/profile.sh` signs an empty app with bundle ID `dev.sanguine.blood` and takes the profile Xcode embeds in it. `build.sh` then builds for the device with `PROFILE` set: it refuses a profile for another app ID or one that has expired, embeds it, and signs with its entitlements and its certificate. A free profile lasts 7 days. With `--scheduled`, the script does nothing while the screen is locked, when Xcode cannot read its Apple ID from the keychain and would drop the account, or while the installed profile has more than 48 hours left. The LaunchAgent template `ios/dev.sanguine.blood.refresh.plist` runs it on unlock and every 4 hours. It builds the checkout's last commit, exported and staged afresh each time, never uncommitted work. When Xcode has lost the account, the installed profile is missing or unreadable, a build fails, or a reinstall leaves the expiry where it was, a scheduled run posts a notification and fails.

## Use the Blood reader

Open local EPUBs from the command line, drop them on the window, or choose **Add books…**. Linux uses Zenity for the optional file picker. You can always enter a path: Return opens it, or opens the file picker while the field is empty. Use Ctrl on Linux and Command on macOS for O (open), L (library), F (search) and R (sync). In a book, the same key with `+`, `-` and `0` changes that book's text size and sets it back to your default. In the library those keys change the size of the whole interface, from 75% to 160%, and Sanguine remembers it in `interface-scale`. On Linux a small window grows when a larger interface needs the room, and goes back to its size when you zoom out. Appearance stands beside the page when both fit, and along the bottom of the window when they do not. It keeps your changes however you leave it, unless you choose Cancel. Arrow keys turn pages. Use `/` to search, `t` for Appearance, `f` for Flip or Scroll, `q` for Quiet, and `j` for a thought. Drag across text to copy or highlight it. Click a highlight to change or remove it.

In the Journal, open a book, then choose **Export books…**. The export starts with one book and excludes private entries. Select additional books to include them. A blank path copies the export. A new path saves it. The reader will not replace an existing file.

In Devices, choose **Pair** and enter the library address or link. The desktop creates the QR code locally. It includes the library address, optional public key pin and eight-letter code. The owner can also enter the letters in **Devices → Approve**. Compare both codes before approval. Choose **Check approval** on the new device. For links of 300 bytes or more, use the letters alone.

The Blood reader uses a separate `Sanguine Blood` folder in the user configuration directory. It stores books by SHA-256 and replaces `desktop.json` atomically. The reading state and local sync state share one file. `SANGUINE_HOME` overrides the folder and requires mode 700. Never point both apps at the same folder. To test migration, use a private copy of `books`, `library.json`, `settings.json`, `highlights`, `journal` and `stats.json`. The reader imports these files when `desktop.json` does not exist. It does not migrate Swift sync queues. Finish outstanding sync operations in the old app before migration. Pair separately in Devices.
