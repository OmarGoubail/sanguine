# Sanguine

One Git checkout contains the EPUB engine, self-hosted library server, native macOS reader and Ink design prototype. The engine and server use Blood 0.0.23 with separate dependency locks. Run commands in the indicated directory. The desktop app can open local EPUBs without a server.

| Directory | Start here | What it runs |
| --- | --- | --- |
| [engine](engine/README.md) | `blood check && blood test pkg/sanguine pkg/shape pkg/bookfile pkg/otf pkg/svg pkg/mathml tools/countcheck tools/bidicheck` | Native layout, drawing, navigation and tests |
| [server](server/README.md) | `blood check && blood test` | Library and sync tests. Use disposable copies for imports. |
| [desktop](desktop/README.md) | Build `desk.main` in the engine, then use `scripts/build-app.sh` on macOS | Native Ink reader with local files, offline resume and optional server sync |
| [ios](ios/README.md) | `ios/Vendor/SanguineMobile/build.sh`, then `xcodegen generate` in `ios/` on macOS | iPhone Ink reader with local import, tap turns and offline resume |
| [prototypes](prototypes/README.md) | `./scripts/render.sh && python3 -I scripts/build.py` | Open `dist/ink.html` offline. The sample uses pre-rendered pages, not a live server. |

Use a full Git clone for the prototype. Its renderer extracts a historical engine revision. To try the current engine, run `SANGUINE_REV=HEAD ./scripts/render.sh` in `prototypes/` before building the HTML.
