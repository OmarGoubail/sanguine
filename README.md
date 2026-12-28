# Sanguine

One Git checkout contains the EPUB engine, the self-hosted library server and the Ink interface prototype. The engine and server use Blood 0.0.23 with separate dependency locks. Run commands in the indicated directory. No server is needed to build the prototype or test the engine.

| Directory | Start here | What it runs |
| --- | --- | --- |
| [engine](engine/README.md) | `blood check && blood test pkg/sanguine pkg/shape pkg/bookfile pkg/otf pkg/svg pkg/mathml tools/countcheck tools/bidicheck` | Native layout, drawing, navigation and tests |
| [server](server/README.md) | `blood check && blood test` | Library and sync tests. Use disposable copies for imports. |
| [prototypes](prototypes/README.md) | `./scripts/render.sh && python3 -I scripts/build.py` | Open `dist/ink.html` offline. The sample uses pre-rendered pages, not a live server. |

Use a full Git clone for the prototype. Its renderer extracts a historical engine revision. To try the current engine, run `SANGUINE_REV=HEAD ./scripts/render.sh` in `prototypes/` before building the HTML.
