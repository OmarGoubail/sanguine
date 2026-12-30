# Sanguine

One Git checkout contains the EPUB engine, self-hosted library server, native Linux and macOS reader and Ink design prototype. The engine and server use Blood 0.0.23 with separate dependency locks. Run commands in the indicated directory. The desktop app can open local EPUBs without a server.

| Directory | Start here | What it runs |
| --- | --- | --- |
| [engine](engine/README.md) | `blood check && blood test` | Native layout, drawing, navigation and tests |
| [server](server/README.md) | `blood check && blood test` | Library and sync tests. Use disposable copies for imports. |
| [mcp](mcp/README.md) | `blood check && blood test` | Stdio MCP server that gives an agent one grant's routes |
| [blood-desktop](blood-desktop/README.md) | `blood-desktop/build.sh OUT_DIR` from the checkout root | Blood UI reader for Linux and macOS with local files, offline resume and optional server sync |
| [archive](archive/) | Historical reference only | Swift desktop, Swift iOS and Android clients |
| [prototypes](prototypes/README.md) | `./scripts/render.sh && python3 -I scripts/build.py` | Open `dist/ink.html` offline. The sample uses pre-rendered pages, not a live server. |

Use a full Git clone for the prototype. Its renderer extracts a historical engine revision. To try the current engine, run `SANGUINE_REV=HEAD ./scripts/render.sh` in `prototypes/` before building the HTML.
