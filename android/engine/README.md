# Android reader

The app calls the local Blood reader through JNI. No reader process or network service runs.

| Build | What it checks |
| --- | --- |
| `:engine:assembleDebug` | Gradle builds the Android ARM64 libraries and packages them with the Literata fonts. |
| `bash android/engine/smoke/run.sh` | The Linux JVM loads the same JNI and reader sources compiled for Linux. It opens, turns, resizes and resumes three books. |

Use Blood 0.0.23 on `PATH`. Run `blood pkg fetch` in `engine/` once. The `desk` package must include its mobile exports.

Install SDK 35, Build Tools 35.0.0 and NDK 28.2.13676358 in the Android SDK. Leave `BLOOD_CC` unset. Run `./gradlew :engine:assembleDebug` from `android/`. Blood supports `android-arm64` from API 28. It emits a shared library, not a static archive. Gradle links the JNI library against the generated header and library.

Run the smoke command from the repository root with JDK 21, Clang and curl. It checks for nonblank pixels and a changed position. It also checks exact text and pixels after reopening and rejection of a changed chapter digest. This does not test Android loading. Run the app on an ARM64 Android device to check that separately.

## App contract

Copy `fonts/Literata-*.ttf` from the app assets to a private directory. Pass the absolute EPUB path and the absolute font prefix ending in `/Literata` to `io.sanguine.engine.NativeReader`. Use a worker thread. Call `request(String)` with one [desk JSON request](../../engine/tools/desk/README.md). Close the reader after use.

The app owns progress. Save only after deliberate navigation. A failed resume or oversized viewport returns a JSON error. Keep the original progress. Requests over 64 KiB and interrupts before dispatch leave the session unchanged.

If a native reply fails, exceeds 16 MiB or the worker is interrupted during the call, the reader closes before throwing. Interrupts preserve the thread flag. Reopen at the last confirmed position. Never repeat an unconfirmed turn. Discard late callbacks when leaving the reader. Close on a worker thread because close waits for the current request.
