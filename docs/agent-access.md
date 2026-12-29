# Agent access

**An agent gets a named grant that can only read book details and send drafts. Only the owner applies a draft.** Each grant lists its operations, its books and its end time. The owner can revoke it at any time. Jackets are typed drawings that Sanguine compiles to safe SVG. Ink always draws the title and author. The original cover never changes.

This is a design. It changes no route and no credential today. The [server](../server/README.md) has one broad app token. Never give that token to an agent. The interactive study is [`prototypes/studio/agents.html`](../prototypes/studio/agents.html). It simulates every request. Open it at `#jackets` or `#paths`, or send it `{goal: 'jackets'}` with `postMessage`.

```
 Owner (app token)                 Server                          Agent (grant token)
 ┌─────────────────┐  create  ┌───────────────────────┐ connect  ┌──────────────────┐
 │ Name, can-do,   │────────▶│ Grant: ops, editions,  │◀─────────│ CLI, HTTP or MCP │
 │ books, end time │  code    │ expiry, token hash     │  token   │ adapter          │
 └─────────────────┘          └───────────────────────┘          └──────────────────┘
          ▲                         │  /v1/agent/* only                  │
          │ accept, skip, undo      ▼                                    │ drafts
 ┌─────────────────┐  pending ┌───────────────────────┐   POST           │
 │ Review in Ink   │◀─────────│ Drafts (jackets,       │◀────────────────┘
 └─────────────────┘          │ paths), never applied  │
                              └───────────────────────┘
```

## Current and future

| Area | Today | Future (this design) |
| --- | --- | --- |
| Credentials | One `SANGUINE_TOKEN` with full access | Grants with operations, editions and expiry. Hash stored, token shown once. |
| Agent routes | None | `/v1/agent/*`. Agent tokens fail on every other route. |
| Jackets | Ink draws sample SVGs in the prototype. `/cover` serves the original. | Stored jacket specs, compiled per theme. Original cover stays. |
| Review | None | Accept, skip, bulk accept, undo, choose original |
| Learning paths | None | Path proposals that the owner's client checks and accepts ([reading paths](reading-paths.md)) |
| CLI | Server admin commands only | `sanguine agent …` and `sanguine jacket …` |
| Adapters | None | Optional MCP adapter that maps one tool to one HTTP operation |
| Device pairing | None | RFC 8628 device grant approved on the owner's phone; shares code format, token hashing and the principal table. See [device pairing](device-pairing.md). |
| Collection proposals | None | Deferred. No agent operation proposes collections or membership in this version. |

## Operations

Grant the smallest set. A new grant starts with `books.details` and `jackets.draft`.

| Operation | The agent gets | Route |
| --- | --- | --- |
| `books.details` | Title, authors, series, language, description and collection names of books in scope | `GET /v1/agent/books` |
| `books.contents` | Contents labels, spine indexes and fragments. No chapter text. | `GET /v1/agent/books/{id}/contents` |
| `jackets.draft` | Permission to send jacket drafts and read their status | `POST /v1/agent/jackets/drafts` |
| `paths.draft` | Permission to send learning path proposals | `POST /v1/agent/paths/drafts` |

No agent grant can include these operations. They stay with the owner or a paired reader device.

| Never granted to an agent | Reason |
| --- | --- |
| Book text, EPUB bytes, original covers | Books are private data. A jacket does not need them. |
| Highlights, notes, vocabulary, reviews | Private reading data |
| Reading positions, furthest progress, learning marks | Private reading data. Also prevents surprise jumps. |
| Edit, trash or import books | The owner makes library changes |
| Accept a draft, change an accepted path, manage grants | An agent cannot approve its own work |

## Scope

A grant names editions. The owner picks a collection, single books or the whole library. **The server resolves the choice to a fixed list of editions when it creates the grant.** A book added to the collection later is not in scope. The owner edits the grant to add it. A book that leaves scope or goes to the trash is out of scope at once.

Books outside the scope do not exist for the agent. Every route answers `404 not_in_scope` for them, the same as for an unknown ID.

Expiry is required. Choices are 1 hour, 1 day (default), 7 days and 30 days. No grant lasts longer than 30 days. Renewal sets a new end time and keeps the token.

The UI tells the owner that the agent can send book details to its model provider. Book details are private data too.

## Connect

1. The owner creates the grant in Ink. The server returns a one-time code, for example `KQMV-TZPB`. Ink shows it once, next to the grant.
2. The owner enters the code at the CLI’s hidden prompt. Never put the code or token in a model conversation.
3. The agent exchanges the code once for a token. Ink shows "Connected" with the last four characters of the token.

The code never appears in a command line. The CLI reads it from a hidden prompt or from standard input, so it is not in shell history or the process list.

```sh
sanguine agent connect --server https://books.home.arpa
# Connect code: ········· (hidden)
# Connected as "Jacket helper". Can: books.details, jackets.draft. 3 books. Ends 30 Dec 16:31.
# Token saved to ~/.config/sanguine/agent.json (mode 600). It is not printed.
```

A script that cannot prompt pipes the code in: `sanguine agent connect --server … --code-stdin`.

```http
POST /v1/agent/connect
Content-Type: application/json

{"code": "KQMV-TZPB"}

201
{"token": "sga_g7f2_Q3K9…", "grant": {"id": "g7f2", "name": "Jacket helper",
 "operations": ["books.details", "jackets.draft"], "editions": 3, "expires": "2026-12-30T14:31:00Z"}}
```

| Code rule | Value |
| --- | --- |
| Format | 8 characters shown as `XXXX-XXXX`. Case and hyphen are ignored. |
| Alphabet | `BCDFGHJKLMNPQRSTVWXZ`: no digits and no vowels, the same as device pairing |
| Life | 10 minutes, one use. An unused code ends with no grant connected. |
| Wrong codes | After 5 wrong codes from one client address, block exchanges from that address for 10 minutes. An unknown code identifies no grant. |
| Rate | 10 exchange attempts a minute for each client address, 30 a minute for the server. More gives `429 rate_limited`. |
| Logs | The server logs the grant ID and the result. It never logs the code or the token. |

The token has the form `sga_<grant>_<secret>`. The secret has 32 random bytes. The server stores only its SHA-256 and compares in constant time. It returns the token once.

### Agents and devices are separate principals

Device pairing is the reverse flow. A reader without a keyboard asks, and the owner approves on a phone with the [RFC 8628](https://www.rfc-editor.org/rfc/rfc8628) device grant. Both kinds share one principal table, the code format and token hashing. They share no route.

| | Agent | Device |
| --- | --- | --- |
| Starts with | Owner creates a grant | Reader asks at `POST /oauth/device_authorization` |
| Code | Owner gives it to the agent | Reader shows it, owner approves `POST /v1/pairings/{id}/approve` |
| Token | `sga_<grant>_<secret>`, ends with the grant | `sgd_<device>_<secret>`, until revoked |
| Routes | `/v1/agent/*` only | Reader role: books, files, `/v1/changes`, `/v1/operations`. Owner role: all owner routes. |
| Never | `/oauth/*`, `/v1/pairings*`, `/v1/devices*`, owner routes | `/v1/agent/*` |

The owner is a paired device with the owner role. The legacy `SANGUINE_TOKEN` counts as the owner only during migration.

## Agent requests

Every request sends `Authorization: Bearer sga_…`. The server checks the grant in this order: token known, not revoked, not expired, operation granted, book in scope. Then it validates the body.

```http
GET /v1/agent/books

200
{"books": [{"id": "b12", "edition": "9c1e…", "revision": 4, "title": "War and Peace",
 "authors": ["Leo Tolstoy"], "language": "en", "collections": ["Russians"],
 "description": "…"}]}
```

```http
POST /v1/agent/jackets/drafts
Content-Type: application/json

{"draftID": "6f0b…", "book": "b12", "spec": {
  "format": "sanguine-jacket/1", "edition": "9c1e…", "seenRevision": 4,
  "ground": "paper", "title": "accent",
  "shapes": [
    {"kind": "circle", "cx": 98, "cy": 36, "r": 22, "fill": "accent"},
    {"kind": "polygon", "points": [[0,112],[0,78],[30,66],[62,80],[96,62],[140,76],[140,112]], "fill": "ink"},
    {"kind": "repeat", "count": 7, "dx": 16, "shape":
      {"kind": "line", "x1": 14, "y1": 104, "x2": 30, "y2": 40, "stroke": "accent", "width": 2}}
  ]}}

201
{"draftID": "6f0b…", "status": "pending", "specHash": "a41d…", "shapes": 9}
```

The agent polls `GET /v1/agent/jackets/drafts/{draftID}` for `pending`, `accepted`, `skipped` or `discarded`.

## Owner requests

These routes take an owner credential. They reject an agent token and a reader device with `403 owner_only`.

| Route | Does |
| --- | --- |
| `POST /v1/agents` | Creates a grant and returns its connect code |
| `GET /v1/agents`, `GET /v1/agents/{id}/activity` | Lists grants and their requests |
| `PATCH /v1/agents/{id}` | Changes operations, editions or end time. The token stays. |
| `DELETE /v1/agents/{id}?discardDrafts=1` | Revokes at once. Optionally discards its pending drafts. |
| `GET /v1/jackets/drafts?status=pending` | Drafts to review |
| `POST /v1/jackets/decisions` | Accepts or skips one or more drafts as one batch |
| `POST /v1/jackets/decisions/{id}/undo` | Restores every jacket that the batch changed |
| `PUT /v1/books/{id}/jacket` | `{"draft": null}` uses the original cover again |
| `GET /v1/books/{id}/jacket.svg?theme=Blood` | The compiled jacket in theme colours |

```http
POST /v1/jackets/decisions
{"decisionID": "d41c…", "items": [{"draft": "6f0b…", "action": "accept"},
                                  {"draft": "77aa…", "action": "skip"}]}

200
{"decisionID": "d41c…", "changed": [{"book": "b12", "from": null, "to": "6f0b…"}]}
```

## Jackets are typed drawings

A jacket spec is JSON with a fixed schema. It has no markup. Sanguine compiles it to SVG from fixed templates. The art area is 140 × 112 units. Ink draws the rule, the title and the authors below it from the book's current metadata. The agent cannot send text.

| Field | Rule |
| --- | --- |
| `format` | Exactly `sanguine-jacket/1` |
| `edition` | The book's 64-hex edition. Another edition gives `409 edition_mismatch`. |
| `seenRevision` | The metadata revision that the agent read. A newer revision shows "Details changed" in review. It does not block. |
| `ground`, `title` | Colour roles `paper`, `ink` or `accent`. They must differ. |
| `shapes` | 1 to 48 shapes, drawn in order |

| Shape | Fields |
| --- | --- |
| `rect` | `x y w h` |
| `circle` | `cx cy r` |
| `ellipse` | `cx cy rx ry` |
| `line` | `x1 y1 x2 y2`, needs `stroke` |
| `polyline`, `polygon` | `points`: 2 to 64 pairs |
| `path` | `d` with absolute `M L H V Q C Z` only. One space separates every token. |
| `repeat` | `count` 2 to 24, `dx dy rotate cx cy`, and one `shape` that is not a repeat |

Every drawing shape takes `fill` and `stroke` (a role or `none`) and `width` (0.5 to 8). A shape that draws nothing is an error.

### Recolouring

Roles map to the reader's theme at render time. The same spec is red on cream in Blood and black on white in Ink. Export writes the current theme's colours into the file. The stored spec has no colours.

A two-colour theme, such as Ink or Night, shows `accent` as `ink`. A role that would get the ground's colour uses the other colour instead, so no shape or title disappears into the ground.

### Untrusted input limits

| Limit | Value | Error |
| --- | --- | --- |
| Request body | 16 KiB | 413 |
| Shapes after repeats | 400 | 422 `too_many_shapes` |
| Path data | 2048 characters, 128 commands | 422 |
| Numbers | Finite, -40 to 180, two decimals kept | 422 |
| Keys | Only the keys in the schema | 422 `not_allowed` at the key |
| Strings | Roles, kind, format, edition and `d` only | 422 |

The compiler rejects. It never cleans or clamps. Each error names a JSON pointer, for example `/shapes/3/d`. Unknown keys such as `href`, `style` or `__proto__` fail. A `d` that contains `<`, `url(` or `e` fails the character check.

The output uses a fixed list of elements: `svg`, `rect`, `circle`, `ellipse`, `line`, `polyline`, `polygon`, `path`, `g`, `text`. It has no `script`, `foreignObject`, `href`, `style`, event attribute, entity or external reference. Title text is XML-escaped. The same spec, metadata and theme give the same bytes. The spec hash is SHA-256 over the normalized spec.

### Titles are deterministic

Ink splits the title into at most three lines of 12 characters at 19 units. When a word is longer, it uses 15 characters at 15 units. It cuts the last line with "…". Authors use 8-unit monospace capitals, cut at 26 characters. A title edit changes the jacket text at the next render. The art stays.

### Review

The owner sees the original cover beside the draft in the current theme. Accept makes the draft the book's jacket. Skip hides it. Bulk accept makes one decision. Undo restores every jacket in that decision. "Use original cover" is always one tap away. Accepting never deletes an earlier jacket.

## Learning path proposals

The [reading paths](reading-paths.md) design owns trees, ranges and learning marks. This section sets only what an agent can send. The prototype entry is `#paths`. It hands off to the paths study with `parent.postMessage({ink: 'paths'}, '*')`, or opens `paths.html` when it runs alone.

An agent names places by the book's own contents. It never sends offsets or percentages.

```http
POST /v1/agent/paths/drafts
{"draftID": "1c9e…", "path": {"format": "sanguine-path/1", "tree": null, "baseRevision": 0,
 "title": "Into the Russian novel",
 "steps": [
  {"id": "s1", "kind": "reading", "edition": "3b7a…", "label": "Part One, Chapter 1",
   "spine": 2, "fragment": "", "quote": "Happy families are all alike",
   "note": "Start with one household in trouble."},
  {"id": "c1", "kind": "choice", "label": "Then read one",
   "requires": [{"id": "s1", "reason": "Meet the Oblonskys first."}]},
  {"id": "s2", "kind": "reading", "parent": "c1",
   "candidate": {"title": "Fathers and Sons", "authors": ["Ivan Turgenev"]}},
  {"id": "s3", "kind": "reading", "parent": "c1", "edition": "9c1e…",
   "label": "Book One, Part One", "spine": 3, "fragment": ""},
  {"id": "s4", "kind": "step", "label": "Write one paragraph on what the families share."}]}}

201
{"draftID": "1c9e…", "status": "pending"}
```

| Rule | Detail |
| --- | --- |
| Kinds | `reading` names a place or a candidate. `branch` and `choice` have only a label. A choice means "read one of its children". `step` is a task without a book. |
| Tree | `id` is local to the draft. `parent` names a branch or choice. `requires` lists `{id, reason}` with reasons of up to 120 characters, with no cycles. |
| Places | `{edition, label, spine, fragment}` from `books.contents`, an optional `end` entry and an optional quote |
| Scope | An edition outside the grant fails with `422 unknown_edition` at its pointer, the same as an edition that does not exist. The agent sends a `candidate` instead. |
| Resolution | The owner's client resolves places to `sanguine:1` ranges with its local engine. The agent cannot do this, because it never gets the text. |
| Check states | Verified, not in library, unresolved, changed. Only verified steps can start. Only the owner sees them. |
| Candidates | The agent never learns whether the owner has a candidate. Only the owner sees "You own this". |
| Agent status | `pending`, `accepted`, `declined` or `partlyAccepted` with the accepted step IDs. No check states, ranges, coverage or marks. |
| Limits | 20 steps in each draft. Title 80, label 120, note 280, quote 200 characters. Plain text only. A larger tree arrives as more drafts against the new revision. |
| Effect | Accepting creates a new tree revision. It never sets a learning mark or moves a reading position. |

If the owner narrows a grant after a draft arrives, the paths study shows "Outside this agent's scope" on those steps. The owner can still accept them, because the owner adds them.

Learning peers will share accepted paths through their own grants later. An agent grant never reaches a peer's data.

## Failure and replay

| Case | Result |
| --- | --- |
| Same `draftID`, same body | `200` with the first receipt. Nothing new is stored. |
| Same `draftID`, other body | `409 draft_id_reused` |
| Response lost | The agent sends the same request again. The first rule applies. |
| Code used twice | `409 code_used`. Five wrong codes end the code. |
| Grant revoked during a request | The commit checks the grant in the same transaction. A revoked grant gives `401 grant_revoked` and stores nothing. |
| Grant expired | `401 grant_expired`. Pending drafts stay for review. |
| Operation not granted | `403 operation_not_granted` |
| Book outside scope or trashed | `404 not_in_scope` |
| Book edited after the agent read it | The draft stays valid. Review shows "Details changed". |
| Too many requests | `429 rate_limited`: 60 requests a minute, 200 drafts a day for each grant |
| Undo after a later change | The undo restores only books whose jacket is still the one that the batch set. It reports the others. |

Revoke stops new requests at once. Pending drafts from a revoked agent stay labeled until the owner discards them. The activity log keeps the grant name, the operation, the book ID, the status and the time. It never keeps tokens or request bodies.

## Adapters

The CLI and the optional MCP adapter call the HTTP routes above. They keep no rules of their own. `sanguine jacket check` and `render` run the same compiler offline, with no token.

```sh
sanguine jacket check spec.json                       # prints errors with pointers
sanguine jacket render spec.json --book b12 --theme Ink -o war-and-peace.svg
sanguine jacket draft spec.json --book b12            # needs jackets.draft
```

| MCP tool | HTTP |
| --- | --- |
| `list_books` | `GET /v1/agent/books` |
| `check_jacket` | Local compiler |
| `draft_jacket` | `POST /v1/agent/jackets/drafts` |
| `draft_path` | `POST /v1/agent/paths/drafts` |

## Tests

| Area | Test |
| --- | --- |
| Compiler golden files | One spec for each shape and theme gives fixed bytes |
| Compiler hostile input | `<script>`, `href`, `style`, `__proto__`, `NaN`, `1e309`, 25 repeats, 401 shapes, lowercase path commands, `e` notation, a 17 KiB body. Each fails with its pointer. |
| Compiler fuzz | Random JSON fails with a pointer or gives SVG that an allowlist parser accepts |
| Permission matrix | Each route × operation granted or not × book in or out of scope × live, expired or revoked |
| Boundary | An agent token on every owner, `/oauth/*`, pairing and device route gives 403. A device or app token on `/v1/agent/*` gives 401. |
| Connect | A used, expired or locked code gives the same answer. The code and token never reach a log line. Exchange limits give 429. |
| Replay | The server model tests add lost responses and repeated draft IDs |
| Revoke race | A revoke between validation and commit stores nothing |
| Review | Bulk accept, then undo, restores every earlier jacket. A later manual change survives the undo. |
| End to end | `test/e2e.sh` connects a grant with the CLI, drafts, accepts and revokes against a disposable server |

## Not decided

- Collection proposals are deferred. The reading-position note lists "Sort books" as a future task. It needs its own operation and review screen.

- Whether `books.details` includes the description. It helps the art. It also sends more private text to a model.
- Whether a grant can follow a collection as it changes. This design says no.
