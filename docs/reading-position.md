# Resume the same passage

Sanguine clients use version 1. The [desktop reader process](../engine/tools/desk/README.md) calls `Book.resume` to check a saved position.

**Resume only when the same edition contains the saved point in the same chapter text.** Keep an unresolved position intact. Never guess from a percentage.

| Connection | What crosses it | When |
| --- | --- | --- |
| Reader or local CLI → engine | Local calls with a book, settings and a `Location` | Open, turn, resize, preview a note. No network. |
| Client → [library HTTP API](../server/README.md) | Bearer-authenticated JSON requests and responses. EPUBs and covers travel as bytes. | Download once, then sync changes when connected. |
| Another client → library | Pull changes by cursor, then use its own local engine | Resume with different fonts and page dimensions. |

Keep the engine and server builds independent. No shared memory layout, native binding or remote rendering protocol is required. Use loopback for tests. Protect remote traffic with HTTPS; the current listener does not provide TLS.

## One position, one representation

Read `GET /v1/books/{id}`. Store `edition`, `digest` and `progressID` with the cached file. Verify its SHA-256 against `digest` before admitting it to the cache. Never pair a position with another edition, even if the titles match.

Pull `GET /v1/changes` and verify the library ID. Use the generation before the colon in the verified cursor. On `412 generation_mismatch`, keep the edit, verify the library again and reconcile the new state. Never retry through legacy `POST /v1/operations`.

Send `POST /v1/libraries/{generation}/operations` with `kind: progress`, `action: upsert`, the exact `edition`, and `entityID` set to `progressID`. Use the current confirmed progress revision as `baseRevision`, or zero if none exists. The book's metadata revision is unrelated. Include `deviceID` and a fresh UUID `operationID`.

Example `patch` from the controlled Hiawatha trial. The percentage is illustrative.

```json
{
  "percentage": 0.4,
  "progress": "sanguine:1:1:206:704f0fb0dd187d67c6b8b2ef75a175bc9cce2fc9417d5f46d0b69998fcfbf98c"
}
```

Use the required `progress` string alone for the point. Do not duplicate it in the optional `locator` object. The server stores it without interpreting it. The prefix keeps it distinct from KOReader paths and Calibre CFIs.

| Field, in order | Rule |
| --- | --- |
| `sanguine:1` | Exact format and coordinate version. Change the version if coordinate semantics change. |
| `1` | Zero-based EPUB spine index, including repeated references. |
| `206` | Zero-based UTF-8 byte offset in the engine's `Chapter.text`. Never count XHTML bytes, characters or glyphs. |
| Last field | Lowercase SHA-256 hex of the exact normalized chapter text bytes, with no further conversion. |

Require exactly five colon-separated fields. Both integers use unsigned decimal `u64`, no leading zeros except `0`. Reject overflow, signs, spaces and extra fields. The maximum length is 117 ASCII bytes. Preserve unknown versions and foreign formats without interpreting them.

Verify the EPUB once at download. Compute the chapter fingerprint lazily once per loaded text, outside drawing. A parser change can move text inside an unchanged EPUB. The fingerprint catches that at the cost of reading one normalized chapter in memory. Measure that cost on long chapters before adoption.

## The client owns the decision to resume

1. Save `Reader.bookmark()` after deliberate navigation. Keep the original point across reflow, restart and note previews. Opening a synced position must not publish a new one.
2. Check `edition`, `progressID` and the verified file association before opening the spine entry. Parse the chapter once. Check its fingerprint before trusting the offset.
3. Require an in-range UTF-8 boundary and a point the engine can display. In `Aé中`, byte 3 starts `中`; byte 2 splits `é`. Treat empty text or an unmappable point as unresolved in v1.
4. Lay out the candidate locally. Require the same spine and `Reader.contains(offset)` before replacing the current reader. The top line may differ. A successful `read_at` alone does not prove the position exists.
5. On failure, keep the current page and saved record. Explain the mismatch. Let the reader choose another position explicitly. Never send an automatic correction.

Keep `percentage` in [0, 1] for display and existing KOSync comparisons. A cheap estimate is `(spine + offset / chapterBytes) / spineCount` for nonempty text. Do not paginate the whole book. This estimate weights each spine entry equally and can differ from other readers.

## Highlights identify a range, not a page

Use `kind: annotation` and a stable UUID for each highlight. Keep it separate from the edition's `progressID`. The annotation has a `quote`, `spine`, `color` and `locator`.

| Locator field | Meaning |
| --- | --- |
| `sanguine` | Integer `1` identifies this range format. |
| `start` | A version 1 position at the first selected UTF-8 byte. |
| `end` | A version 1 position immediately after the selected bytes. This can be the chapter length. |

Both points must name the same spine entry and chapter fingerprint. The start must precede the end. Only the start is a resume point. Keep the exact selected text, up to 4096 UTF-8 bytes. Never relocate a mark by searching for a repeated quote.

Use the current page's text geometry to draw marks. Only paint cells that overlap the saved range. For example, a mark ending at byte 206 excludes the cell starting at 206. Recompute the overlay when text reflows. Keep unsupported annotations separate from Sanguine highlights.

Opening the contents, previewing a note or marking text does not move the reading position. A successful jump keeps a return point for the spread. Returning after a resize uses the original passage, not the old page dimensions.

## Offline changes must survive retries

Save the local position and pending write together. Coalesce unsent turns before assigning an operation ID. Once sent, retry the exact request with the same ID. Queue later turns separately. A confirmed rewind can lower the chosen position without lowering `furthest`.

Pull `GET /v1/changes` until `more` is false. Commit each page and cursor together. On 410, rebuild from the start and retain pending writes. Read `data.chosen.progress` from the confirmed progress head. Keep `conflictOnly` entries for review. Never use their revision as the head. A stale write requires a choice, then a new operation against the current head. Do not silently replace an active reading session.

## Blood boundary

Keep `Location` as the engine's small `Copy` value. Put the checked chapter operation beside [Reader](../engine/pkg/sanguine/reader.blood), which owns the private text. Borrow the text for hashing. Return owned data to the client. Never persist a view into a reader.

Use a pure decoder with typed `fails` for malformed or unsupported input. Use `std.num.parse_u64` and check canonical spelling. Keep `needs { Entries }` on book access. Keep network and storage in the client. Use exhaustive cases for a usable point, a foreign format and an unresolved point. Do not use a trapping refinement for untrusted input.

Blood 0.0.23 sources: [ownership rules](https://github.com/anomalyco/blood/blob/v0.0.23/docs/features/ownership-spec.md), [effects and failures](https://github.com/anomalyco/blood/blob/v0.0.23/docs/guide/effects.md), [bytes and text](https://github.com/anomalyco/blood/blob/v0.0.23/docs/guide/bytes.md). These rules guide the implementation. Sanguine owns the protocol.

## Automation uses the same operations

Give each user action a callable operation with structured inputs, results and errors. A CLI can expose local reading commands and call HTTP for library work. An optional MCP adapter can call those same operations. Keep business rules out of adapters.

| Task | Available today | Future boundary |
| --- | --- | --- |
| Sort books | Search `/v1/books`, create with `POST /v1/libraries/{generation}/collections`, then `PUT /v1/libraries/{generation}/collections/{id}/books/{book}` | Preview additions and removals. Grant collection access without permission to change reading history. |
| Create Ink jackets | The server stores bounded drawings separately from original covers. Owners review and undo jacket decisions in Blood. | A general CLI for jacket commands. |
| Inspect a passage | Local engine and render tool | Allow read-only preview without writing progress. Require a separate explicit command to move the chosen position. |

Never share owner or legacy tokens with an agent. Use [scoped grants on loopback](agent-access.md). A general CLI and MCP adapter remain proposals.

## Trial and remaining checks

Two local Blood processes and a disposable server exchanged the example above. The second process opened the downloaded EPUB offline at “With their frequent repetitions,” after resizing from 320 × 400 to 520 × 600 and changing type size from 20 to 26. An identical retry returned the same receipt. A stale write produced `needsReview`. An out-of-range offset in a separate fixture returned a reader without the requested point.

A separate trial marked the second “Café du soir” at bytes 66 to 79 (exclusive). The engine rejected a start inside `é`. A second process reopened the same occurrence at a narrower width and larger type size. Replaying the original save after deletion did not restore the mark.
