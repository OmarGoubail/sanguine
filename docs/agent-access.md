# Agent access

**An agent gets a named grant that can only read book details and send drafts. Only the owner applies a draft.** Each grant lists its operations, its books and its end time. The owner can revoke it at any time. Jackets are typed drawings that Sanguine compiles to safe SVG. Ink always draws the title and author. The original cover never changes.

Use [agent grants](../server/README.md#grant-an-agent-access) on loopback or through private HTTPS. In the Blood app, **Agents → Grant access → Grant and connect** shows the library URL, the agent token and an MCP config once. Give those to the agent's [MCP server](../mcp/README.md). Never share a device token or `SANGUINE_TOKEN` with an agent. The [interactive study](../prototypes/studio/agents.html) simulates requests.

```
 Owner (device token)              Server                          Agent (grant token)
 ┌─────────────────┐  create  ┌───────────────────────┐ connect  ┌──────────────────┐
 │ Name, can-do,   │────────▶│ Grant: ops, editions,  │◀─────────│ HTTP client      │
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

| Area | Available now | Limit |
| --- | --- | --- |
| Credentials | Owners issue, edit and revoke scoped grants. | Grants expire after at most 30 days. |
| HTTP | Agents use `/v1/agent/*` on loopback or through private HTTPS. | No general CLI. |
| MCP | [`sanguine-mcp`](../mcp/README.md) wraps every agent route as a stdio tool. | One grant per server process |
| Jackets | Blood owners review, accept, skip and undo. The server stores drawings separately. | Agents cannot apply drafts. |
| [Reading paths](reading-paths.md) | Agents submit drafts. Blood checks ranges and records decisions locally. | The server does not sync accepted paths or marks. |
| [Pairing](device-pairing.md) | Owners approve reader devices. | Device tokens cannot act as agent tokens. |
| Collections | Owners can select a collection for a grant. | Agents cannot propose membership changes. |

## Operations

Grant the smallest set. A new grant starts with `books.details` and `jackets.draft`.

| Operation | The agent gets | Route |
| --- | --- | --- |
| `books.details` | Title, authors, series, language and collection names of books in scope | `GET /v1/agent/books` |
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

1. The owner creates the grant in Ink. The server returns a one-time code, for example `KQMV-TZPB`.
2. The Blood app exchanges the code at once, without its owner token, and shows the library URL, the returned token and an MCP config. If the exchange fails, it shows the code instead.
3. The owner copies those settings into the agent's MCP config. Keep codes and tokens out of command arguments, logs and model conversations. Another HTTP client can exchange a code itself.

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
| Wrong codes | Five failed exchanges in 10 minutes block exchanges from that client address for 10 minutes. Loopback counts as one address. |
| Rate | 10 exchanges per minute from one address and 60 across the server. More gives `429 rate_limited`. |
| Logs | The server logs the grant ID and the result. It never logs the code or the token. |

The token has the form `sga_<grant>_<secret>`. The secret has 32 random bytes. The server stores only its SHA-256 and compares in constant time. It returns the token once.

### Agents and devices are separate principals

Device pairing reverses the flow. The reader asks and an owner approves. Both kinds share one principal table, the code format and token hashing. For device writes, use the generation from the verified changes cursor. On `412 generation_mismatch`, retain edits and verify the library again. Never retry through the legacy route.

| | Agent | Device |
| --- | --- | --- |
| Starts with | Owner creates a grant | Reader asks at `POST /oauth/device_authorization` |
| Code | Owner gives it to the agent | Reader shows it, owner approves `POST /v1/pairings/{id}/approve` |
| Token | `sga_<grant>_<secret>`, ends with the grant | `sgd_<device>_<secret>`, until revoked |
| Routes | `/v1/agent/*` only | Reader role: books, files, `/v1/changes`, `/v1/libraries/{generation}/operations`. Owner role: all owner routes. |
| Never | `/oauth/*`, `/v1/pairings*`, `/v1/devices*`, owner routes | `/v1/agent/*` |

The owner is a paired device with the owner role. The legacy `SANGUINE_TOKEN` counts as the owner only during migration.

## Agent requests

Every request sends `Authorization: Bearer sga_…`. The server checks the grant in this order: token known, not revoked, not expired, operation granted, book in scope. Then it validates the body.

```http
GET /v1/agent/books

200
{"books": [{"id": 12, "edition": "9c1e…", "revision": 4, "title": "War and Peace",
 "authors": ["Leo Tolstoy"], "language": "en", "collections": ["Russians"], "series": ""}]}
```

```http
POST /v1/agent/jackets/drafts
Content-Type: application/json

{"draftID": "6f0b…", "book": 12, "spec": {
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

These routes take an owner credential. They reject an agent token and a reader device with `403 owner_only`. For jacket decisions, use each server row's `id` as `draft`. The agent's `draftID` is separate. The examples abbreviate UUIDs and digests.

| Route | Does |
| --- | --- |
| `POST /v1/agents` | Creates a grant and returns its connect code |
| `GET /v1/agents`, `GET /v1/agents/{id}/activity` | Lists grants and their requests |
| `PATCH /v1/agents/{id}` | Changes operations, editions or end time. The token stays. |
| `DELETE /v1/agents/{id}?discardDrafts=1` | Revokes at once. Optionally discards its pending drafts. |
| `GET /v1/jackets/drafts?status=pending` | Drafts to review |
| `GET /v1/paths/drafts?status=pending` | Path proposals to review locally |
| `POST /v1/jackets/decisions` | Accepts or skips one or more drafts as one batch |
| `POST /v1/jackets/decisions/{id}/undo` | Restores every jacket that the batch changed |
| `PUT /v1/books/{id}/jacket` | `{"draft": null}` uses the original cover again |
| `GET /v1/books/{id}/jacket.svg?theme=Blood` | The compiled jacket in theme colours |

```http
POST /v1/jackets/decisions
{"decisionID": "d41c…", "items": [{"draft": "6f0b…", "action": "accept"},
                                  {"draft": "77aa…", "action": "skip"}]}

200
{"decisionID": "d41c…", "changed": [{"book": 12, "from": null, "to": "6f0b…"}], "untouched": []}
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
| Agent status | Local decisions leave the server draft pending. The agent cannot read check states, ranges, coverage or marks. |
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
| Code used twice | `409 code_used`. The exchange limits above also apply. |
| Grant revoked during a request | The commit checks the grant in the same transaction. A revoked grant gives `401 grant_revoked` and stores nothing. |
| Grant expired | `401 grant_expired`. Pending drafts stay for review. |
| Operation not granted | `403 operation_not_granted` |
| Book outside scope or trashed | `404 not_in_scope` |
| Book edited after the agent read it | The draft stays valid. Review shows "Details changed". |
| Too many requests | `429 rate_limited`: 60 requests a minute, 200 new drafts per 24 hours and 200 pending drafts per grant |
| Undo after a later change | The undo restores only books whose jacket is still the one that the batch set. It reports the others. |

Revoke stops new requests at once. Pending drafts from a revoked agent stay labeled until the owner discards them. The activity log keeps the grant name, the operation, the book ID, the status and the time. It never keeps tokens or request bodies.

## MCP adapter

[`sanguine-mcp`](../mcp/README.md) maps each tool to one route. It adds a draft ID when the agent sends none.

| MCP tool | HTTP |
| --- | --- |
| `list_books` | `GET /v1/agent/books` |
| `get_contents` | `GET /v1/agent/books/{id}/contents` |
| `draft_jacket`, `jacket_status` | `POST /v1/agent/jackets/drafts`, `GET …/{draftID}` |
| `draft_path`, `path_status` | `POST /v1/agent/paths/drafts`, `GET …/{draftID}` |

## Test plan

| Area | Test |
| --- | --- |
| Compiler golden files | One spec for each shape and theme gives fixed bytes |
| Compiler hostile input | `<script>`, `href`, `style`, `__proto__`, `NaN`, `1e309`, 25 repeats, 401 shapes, lowercase path commands, `e` notation, a 17 KiB body. Each fails with its pointer. |
| Compiler fuzz | Random JSON fails with a pointer or gives SVG that an allowlist parser accepts |
| Permission matrix | Each route × operation granted or not × book in or out of scope × live, expired or revoked |
| Boundary | An agent token on every owner, `/oauth/*`, pairing and device route gives 403. A device or app token on `/v1/agent/*` gives 401. |
| Connect | Used and expired codes give `409`. The code and token never reach a log line. Exchange limits and lockouts give `429`. |
| Replay | The server model tests add lost responses and repeated draft IDs |
| Revoke race | A revoke between validation and commit stores nothing |
| Review | Bulk accept, then undo, restores every earlier jacket. A later manual change survives the undo. |
| End to end | `server/test/access.py` connects a grant over HTTP, drafts, accepts and revokes against a disposable server |

## Limits

Collection proposals require a new operation and review screen. Grants use a fixed selection of editions. `books.details` excludes descriptions.
