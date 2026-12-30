# Sanguine

> **Pre-alpha.** Sanguine is a personal project under heavy development. Data formats, sync and APIs change without notice. Expect rough edges, and keep your own copies of your books.

Sanguine is a fast, beautiful EPUB reader that you own end to end. It has its own typesetting engine, a desktop and iPhone app, and a small library server you run yourself. Your books, places, highlights and notes stay on your machines.

It is written in Blood and Blood UI, from the layout engine to the apps.

![Reading Moby Dick in the Sanguine desktop app](docs/images/desktop-chapter.jpg)

Read [VISION.md](VISION.md) for where it is going, and [BENCHMARKS.md](BENCHMARKS.md) for early speed comparisons with Kobalt and KOReader (initial findings, not facts yet).

## Screenshots

| Appearance | Search |
| --- | --- |
| ![Appearance panel beside the page](docs/images/desktop-options.jpg) | ![Search results in the sidebar](docs/images/desktop-hit.jpg) |
| **Reading log** | **Library** |
| ![Reading log with a thought and a highlight](docs/images/desktop-journal.jpg) | ![Library covers view](docs/images/desktop-covers.jpg) |

**iPhone:** a book cover, adding books from Files, and search.

![iPhone app: cover, Files picker and search](docs/images/iphone.jpg)

## What works today

- **Reader:** paged or scroll reading, one or two columns, hyphenation, Arabic and other right-to-left text, themes, search, highlights and thoughts.
- **Desktop app:** Linux and macOS, from one Blood UI codebase.
- **iPhone app:** the same codebase with phone layouts, installed from a Mac.
- **Library server:** pairs your devices, syncs your place and highlights, and lists server books in every library before you download them.
- **Reading journal:** a reading log, statistics and exports.
- **Agents:** an MCP server lets an AI agent read the books you allow and suggest jackets and reading paths. Nothing changes until you accept it.

## Repository

| Directory | Start here | What it runs |
| --- | --- | --- |
| [engine](engine/README.md) | `blood check && blood test` | Native layout, drawing, navigation and tests |
| [server](server/README.md) | `blood check && blood test` | Library and sync tests. Use disposable copies for imports. |
| [mcp](mcp/README.md) | `blood check && blood test` | Stdio MCP server that gives an agent one grant's routes |
| [blood-desktop](blood-desktop/README.md) | `blood-desktop/build.sh OUT_DIR` from the checkout root | Blood UI reader for Linux, macOS and iPhone, with local files, offline resume and optional server sync |
| [deploy/callisto](deploy/callisto/README.md) | Read first | Private, Tailscale-only server deployment |
| [docs](docs/) | Read first | Reading positions, pairing, agent access, journal and reading paths |
| [archive](archive/) | Historical reference only | Swift desktop, Swift iOS and Android clients |
| [prototypes](prototypes/README.md) | `./scripts/render.sh && python3 -I scripts/build.py` | Open `dist/ink.html` offline. The sample uses pre-rendered pages, not a live server. |

The engine and server use Blood 0.0.23 with separate dependency locks. Run commands in the indicated directory. The desktop app can open local EPUBs without a server.

Use a full Git clone for the prototype. Its renderer extracts a historical engine revision. To try the current engine, run `SANGUINE_REV=HEAD ./scripts/render.sh` in `prototypes/` before building the HTML.

## License

Sanguine is released under the [MIT License](LICENSE). Bundled fonts and third-party code keep their own licenses in [engine/licenses](engine/licenses/README.md).
