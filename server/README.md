# Sanguine server

A self-hosted EPUB library server written in Blood. It is meant to replace Calibre in the Sanguine reading setup later. **Calibre stays authoritative** until a separate cutover is approved: run this server only on copies.

The server keeps each original EPUB exactly as received, named by its SHA-256. Edits change the database, never the file. KOReader therefore sees the same document ID (partial MD5) as the file it downloaded.

## Build and test

Blood 0.0.23 and Clang 16 or later build the server. The tests also need curl, jq, python3, sqlite3 and unzip. `calibredb` and `calibre-debug` add the Calibre import checks when they are installed.

```sh
blood pkg fetch
blood check && blood test
blood build sanguine_server.main -o build/sanguine-server
test/e2e.sh build/sanguine-server
python3 -I test/access.py build/sanguine-server
```

`model_tests.blood` simulates two devices that edit the same annotations offline and talk to the real server code over an unreliable link: reordered sends, lost responses, server crashes before commit, duplicate requests, deletes and devices that forget their state and replay the log. After every run it checks that both devices and a fresh one converge on the server's state, that each committed operation appears exactly once, that a stale edit never overwrites a field changed since its base, and that a conflict keeps the exact request. `blood test` runs 8 seeds; `blood test -k "two devices" --seeds 0:200` runs more. `test/mutants.sh` plants five sync bugs one at a time and checks that the model catches each.

`test/e2e.sh` makes synthetic EPUBs and, with Calibre installed, a throwaway Calibre library. It starts the server in a temporary directory with generated credentials, checks the HTTP contract and deletes everything.

`test/access.py` uses a pseudo-terminal, a disposable library and the repository's controlled Hiawatha and Moby Dick EPUBs. It exercises HTTP pairing, recovery, grants and owner review. It shifts timestamps in the test database for expiry and retry tests.

## Run

```sh
export SANGUINE_DATA=/path/to/library-dir      # created owner-only
# Optional: SANGUINE_TOKEN is the legacy owner credential (32 characters or more).
build/sanguine-server import book.epub ...     # refused while a server runs on the same directory
build/sanguine-server serve                    # 127.0.0.1:8080; SANGUINE_PORT and SANGUINE_ADDR=0.0.0.0 change it
build/sanguine-server import-calibre COPY      # imports a copy of a Calibre library; see below
build/sanguine-server check                    # rereads every file and compares it with the database
build/sanguine-server backup NEW_DIR           # consistent copy, safe while the server runs
build/sanguine-server verify-backup DIR        # rehashes the copy against its manifest
build/sanguine-server restore DIR NEW_DATA_DIR # verified restore into a new directory
```

A running server holds a lock on the data directory, so a second server or an import on the same directory stops with exit status 2. `serve` refuses to start when a recorded file is missing or has the wrong size.

## Pair directly on loopback

By default, pair directly at `127.0.0.1` or `localhost` on the configured port. Never forward this listener. A proxy that rewrites headers can make a remote request look local. Public binds allow only the original routes with legacy credentials. Use the separate private HTTPS mode below for remote access.

1. Start `serve` in a terminal without `SANGUINE_TOKEN`. With no owner, the terminal shows one setup code. It lasts 15 minutes. Five wrong attempts lock it until restart. Use `serve --add-owner` for recovery or migration from the legacy token.
2. Send `POST /oauth/device_authorization` with `client_id=sanguine-desktop` or `sanguine-phone`. Optional `device_name` and `device_model` take up to 64 bytes. OAuth routes accept form data or JSON. Other new routes use JSON.
3. Send `POST /v1/setup` with `setup_code` and the returned `user_code`. Only this step can create an owner.
4. Poll `POST /oauth/token` with `client_id`, `device_code` and `grant_type=urn:ietf:params:oauth:grant-type:device_code`. Wait five seconds between polls. Add five seconds on `slow_down`. Save `access_token` and `sanguine.device_id`. A retry within 120 seconds replaces the token for the same device.

For another reader, step 2 also accepts `sanguine-reader`. Replace step 3 with the owner's `GET /v1/pairings?code=…`, then `POST /v1/pairings/{id}/approve` with `name` and `scopes`, or `POST …/deny`. Requests expire after ten minutes. Owners list, rename and revoke devices with `GET /v1/devices`, `PATCH /v1/devices/{id}` and `DELETE /v1/devices/{id}`. Self-revocation uses `POST /oauth/revoke` with `token`. The last paired owner cannot revoke itself.

| Credential | Access |
| --- | --- |
| Legacy token | Owner access during migration. Its sync device ID is unbound. |
| Paired owner | Library, sync, devices, grants and review. New operations must use its device ID. |
| Paired reader | Books and files. `sync` permits changes and operations with its device ID. `import` permits EPUB uploads. Default: `books`, `sync`. |
| Agent | Only granted operations on `/v1/agent/*`. Never sync, EPUBs, covers or owner actions. |
| KOReader | Original KOSync routes only. |

## Pair through a private HTTPS front end

Use a dedicated loopback backend in the TLS front end's private network namespace. Never publish its port. `serve` selects this mode when any setting below is present. All three are required. Leave `SANGUINE_ADDR` unset or set it to `127.0.0.1`. Unset `SANGUINE_TOKEN`, `READER_KEY` and `READER_USER`. Do not use `--add-owner`.

| Setting | Required value |
| --- | --- |
| `SANGUINE_HTTPS_ORIGIN` | Canonical HTTPS origin, such as `https://library.example:9443`, without a path or trailing slash. |
| `SANGUINE_HTTPS_PIN` | `sha256:` plus the leaf certificate's SHA-256 SPKI digest in unpadded base64url. |
| `SANGUINE_PROXY_SECRET_FILE` | Regular file owned by the service user, mode `0600`, containing 32 random bytes in lowercase hex. One final newline is optional. |

The front end must verify the pin against its certificate before accepting clients. Use TLS 1.3. Remove incoming forwarding and `X-Sanguine-*` headers. Set `X-Sanguine-Proxy` from the secret file and `X-Sanguine-Client-IP` from the trusted connection. Never log headers, codes, request targets or bodies. The backend requires both headers even on `/healthz`. The address serves only for display and limits. The configured origin and pin appear in the pairing reply, regardless of the request host.

1. Run `sanguine-server library-link` inside the service. Transfer that public link to the Mac through a trusted channel. The Mac must pin from its first request.
2. Start pairing on the Mac. Run `sanguine-server approve-owner` in the service terminal while `serve` runs. Enter the short code from the Mac. Check the code, device, model and address. Type `yes` only for that device. The Mac collects its owner token through `/oauth/token`.
3. Use the trusted library link from the paired Mac to start pairing on the phone. Approve the phone's code on the Mac. This needs no terminal. Every proxied pairing shows `via: public`. Approval requires `held: true`. The default reader scopes are `books` and `sync`.

Each client address can hold two of the five open pairing slots. An approval holds its slot until collection or expiry. If unanswered requests fill the queue, run `sanguine-server approve-owner --clear-pending` in the service terminal. Type `yes` to deny all unanswered private requests. This preserves approvals, paired devices and hourly limits.

The backend refuses `/v1/setup` and KOSync. Paired owners can manage devices and agent grants. Agent tokens can use `/v1/agent/*`. Switching between direct and proxy mode closes pending exchanges. To recover an owner, repeat terminal approval for a new request. To rotate the proxy secret, stop both services, replace the file and restart both. To rotate the TLS key, replace its certificate and configured pin together. Distribute the new trusted link and pair devices again. Remove old device credentials separately: changing a pin does not revoke a token.

## Grant an agent access

An owner sends `POST /v1/agents` with `name`, `operations`, `expires_in` in seconds and one selection. Select `editions` (an array of 64-character `digest` values), `collection` (numeric ID) or `all: true`. The server fixes that selection at creation. The allowed durations are 3600, 86400 (default), 604800 and 2592000. The default operations are `books.details` and `jackets.draft`. `books.contents` and `paths.draft` need explicit permission.

The response contains `grant` and a single-use `code`. Exchange `{code}` at `POST /v1/agent/connect` within ten minutes. Save the returned `token` securely. Never put codes or credentials in URLs, logs or command arguments. The owner can list grants, inspect `GET /v1/agents/{id}/activity`, `PATCH /v1/agents/{id}` to renew or narrow, and `DELETE /v1/agents/{id}?discardDrafts=1` to revoke and discard pending drafts. Omit the query to keep drafts. Revocation is final.

`GET /v1/agent/books` returns scoped metadata without descriptions. Agent `edition` means the EPUB digest. App sync still uses the full edition key. `GET /v1/agent/books/{id}/contents` returns `edition` and ordered `contents` from EPUB navigation links. Both draft envelopes in [agent access](../docs/agent-access.md) use UUID `draftID` values and a 16 KiB limit. Use numeric book IDs. Retries must preserve the inner JSON. Each grant has its own draft IDs. Poll the same route with `/{draftID}` appended.

Each grant allows 60 requests per minute and 200 new drafts per 24 hours. At 200 pending drafts, new drafts get `429` until the owner reviews some. Exact retries still return their first receipt. A collection grant requires at least one active book.

The owner reads `GET /v1/jackets/drafts` or `GET /v1/paths/drafts` with `status` (default `pending`) and `offset` (100 per page). Jacket decisions use each row's server `id` in `items[].draft`, and a UUID `decisionID`. Decisions, undo, choosing the original and reading `jacket.svg` require owner access. Readers can still see the original cover. Path proposals remain pending for client review. This trial does not implement accepted path sync, learning marks, journal storage, QR generation, discovery or handoff.

## Import from Calibre

`import-calibre` takes the path of a **copy** of a Calibre library. It copies `metadata.db` into the data directory, reads it there and leaves the library unchanged. For each book with an EPUB it keeps Calibre's UUID, book ID, title, authors, series, language, publisher, publication date (as Calibre shows it in local time), comments, identifiers and cover. It stores the EPUB file exactly as Calibre holds it.

Tags become collections. Highlights become annotations with their quote, note, colour and CFI. Bookmarks become annotations with `locator.bookmark` set. Last read positions join each book's progress as per-device alternatives; the furthest one is chosen. A second run skips books whose UUID is already present, so it only adds new books. It does not pull later edits made in Calibre.

## Backup and restore

`backup` reads the database in one snapshot, so a running server keeps serving. It copies durable records and stored files. `manifest.json` lists each table's row count and SHA-256, record counts and a digest of file names. The server checks the copy against that manifest. Files added after the snapshot stay outside it.

**Every paired device must pair again after `backup` and `restore`.** The backup keeps the roster, grants, activity, drafts and decisions. It removes token hashes and marks active principals revoked. It excludes pairings, connect codes, rate counters and the EPUB contents cache. Set up a fresh owner at the terminal and issue new grants.

**A raw copy of the data directory keeps live credentials.** Restoring such a copy can undo later revocations. Use the server commands for recovery. Neither method rotates `SANGUINE_TOKEN`, `READER_USER` or `READER_KEY`. These come from the environment. Remove or rotate them separately to end legacy and KOReader access.

Every `/v1/changes` page gives the stable `libraryID` and a `generation:revision` cursor. The initial generation identifies the library, including for older backups. On first opening a library without `libraryID`, the server keeps the old generation as its ID and rotates the generation once. This forces a replay even if an older server already restored the library. Each `restore` keeps the ID and creates a new generation. Every earlier cursor returns `410`, even if the restored log has reused the same revision. Restarting the server keeps both IDs.

After a `410`, fetch the first page without a cursor. Stop if the library ID differs. For the same library, rebuild confirmed state from the start before sending edits. Preserve the outbox. Do not reuse an old base revision just because the number matches. Compare pending edits with the replayed state and ask about conflicts. A known operation can recover its receipt unchanged. A new write with the old device ID fails with `403 device_mismatch`. Ask before sending it under a new ID.

`verify-backup` and `restore` recompute all of that. `restore` refuses a backup that does not match its manifest and refuses to write into an existing directory, so it never replaces a live library. The restored directory is owner-only, and `check` reports a data directory that other users can open.

## Data

| Path | Holds |
| --- | --- |
| `library.db` | Books, collections, history of edits, the change log for devices, receipts |
| `blobs/ab/abcd…` | Original EPUBs and covers, named by SHA-256, written with flush and rename |

## API

Use `Authorization: Bearer <token>` for protected routes. The following library routes retain their original owner contract. New access errors include a string `code` and `error`. Validator errors contain `code` and `pointer` relative to the inner spec or path.

| Route | Does |
| --- | --- |
| `GET /v1/books?q=&collection=&order=title\|author\|added\|updated&offset=&limit=&trashed=1` | Lists and searches. Every word must match the title, authors, series, publisher, identifiers or description. |
| `GET /v1/books/{id}` | One book, with `digest` (SHA-256), `document` (KOReader partial MD5), `edition`, `progressID` and `revision` |
| `PATCH /v1/books/{id}` | Edits title, authors, series, seriesIndex, language, publisher, published, description or identifiers (`scheme:value`). Send the current `revision`; an old one gives 409. |
| `DELETE /v1/books/{id}`, `POST /v1/books/{id}/restore` | Trash and restore. The file, collections and reading data stay. |
| `GET /v1/books/{id}/history`, `POST /v1/books/{id}/revert` | Edit history; `{"seq", "revision"}` puts back the description from before that entry |
| `GET /v1/books/{id}/epub`, `/cover` (`/thumb`) | The original bytes, checked against their SHA-256 before sending |
| `POST /v1/imports`, `GET /v1/imports/{sha256}` | Upload an EPUB up to 64 MiB. Returns `added` or `duplicate` with the book. |
| `GET/POST /v1/collections`, `PATCH/DELETE /v1/collections/{id}`, `POST …/restore` | Collections with case-insensitive unique names and revisions; trash keeps memberships |
| `PUT/DELETE /v1/collections/{id}/books/{book}` | Membership |
| `GET /v1/changes?after=&limit=` | The append-only change log. Each book publishes an `edition` record; trashing it publishes a tombstone. |
| `POST /v1/libraries/{generation}/operations`, `POST /v1/operations` | One device change (see below). Returns its receipt. |
| `GET /v1/unmatched`, `PUT /v1/documents/{md5}?book={id}` | KOSync documents that match no stored file, and binding one to a book, which replays its positions |
| `GET /v1/status`, `GET /healthz` | Counts; liveness without credentials |

## Collection writes for a verified library

`GET /v1/collections` returns the same array and an `X-Sanguine-Collection-Generation` header. Compare its value with the generation in the catalog's sync cursor. If the header is missing or differs, keep edits disabled. Older servers omit it.

Use `POST /v1/libraries/{generation}/collections` to create a collection. Use `PUT` or `DELETE /v1/libraries/{generation}/collections/{id}/books/{book}` to add or remove a book. These loopback routes use the existing owner permissions, request bodies and success responses. The server compares the exact generation in the write transaction. A different or malformed generation gives `412` before any change.

Keep pending work on rejection. Never retry through an unguarded route, even on `404` from an older server. The original routes remain available to existing clients. They cannot protect against a library change between requests. A raw directory copy keeps the same generation and cannot be distinguished by this check.

## Reading data and sync

Send operations to `/v1/libraries/{generation}/operations` with the generation from the verified cursor. Owners and readers with sync access use the same body and receipts as `/v1/operations`. The server checks the generation in the write transaction, before receipt lookup. On `412 generation_mismatch`, keep the edit and verify the library again. Never retry through the unguarded route.

Devices follow the Reader Hub contract (`openapi.yaml` in the hub pilot). Pull `GET /v1/changes` until `more` is false and keep the cursor with the applied page; a 410 means replay from the start without discarding the outbox. Push one `{operationID, deviceID, entityID, baseRevision, kind, action, edition, patch}` at a time for `annotation`, `progress`, `vocabulary` or `review`.

- The same operation ID with the same payload returns the original receipt. The same ID with another payload is 409.
- An operation on the current revision applies. A stale annotation or word edit still applies when none of its fields changed since its base; otherwise the server keeps it as a `conflictOnly` change with status `needsReview` and leaves the entity as it was.
- Progress belongs to the edition's `progressID`. An app choice may move backwards. A KOSync push behind the chosen position stays as that device's alternative.
- Annotations and progress need a live edition. Trashing a book refuses new writes to it; restoring it accepts them again.

### How the server chooses a position

The server keeps one confirmed progress revision per edition. A conflict adds a log entry but leaves that revision available for the next choice.

| Input | Decision | Effect on the confirmed position |
| --- | --- | --- |
| App choice at the current revision (zero for the first choice) | Confirm | Choose this point, even on a rewind. Keep the highest confirmed percentage separately. |
| App choice at a different revision | Review | Save the candidate for review. Keep the chosen point and highest percentage. |
| KOSync or Calibre report | Confirm | Save the device position. Choose it if it matches or exceeds the chosen percentage. |
| Report with identical resulting data | Unchanged | Write nothing. |
| Exact app retry | Replay the receipt before deciding | Write nothing, even if the current position has changed. |

`progress_step` needs no services. The request handler reads the clock and database. It saves the change and app receipt in one transaction. To choose after a conflict, send a new operation ID against the latest confirmed progress revision.

KOReader uses `/users/auth`, `PUT /syncs/progress` and `GET /syncs/progress/{document}` with `x-auth-user: $READER_USER` and `x-auth-key: $READER_KEY` (the MD5 hex KOReader sends). The server stores original files, so a document downloaded from it is recognised by its partial MD5. Other files wait in `/v1/unmatched` until linked. KOSync gets back only positions that are KOReader XPointers; a CFI chosen in the app is not translated.

## Limits

Measured on Europa with 2,000 synthetic books: CLI import 1.5 s in total, `check` 0.03 s, `backup` 0.15 s. Listing 100 books takes about 2 ms, a two-word search about 5 ms, one book or an EPUB download under 1 ms.

- One thread serves requests one at a time and opens the database per request. A slow client download holds up other requests.
- Downloads and uploads are read into memory; uploads stop at 64 MiB and other request bodies at 1 MiB.
- Search uses `LIKE`, which ignores case for ASCII letters only. There is no full-text index.
- No TLS. Never expose this trial listener. Pairing and connect limits share one loopback address. Legacy login attempts have no rate limit.
- No `/v1/events` stream, dictionary, tutor routes or Kindle clippings from the hub pilot.
- CFIs and KOReader XPointers are not translated into each other.
- `import-calibre` adds new books only. It does not apply later Calibre edits or deletions to books already imported.
- Nothing purges the trash; trashed books keep their files.
