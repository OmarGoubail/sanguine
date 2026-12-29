# Sanguine server

A self-hosted EPUB library server written in Blood. It is meant to replace Calibre in the Sanguine reading setup later. **Calibre stays authoritative** until a separate cutover is approved: run this server only on copies.

The server keeps each original EPUB exactly as received, named by its SHA-256. Edits change the database, never the file. KOReader therefore sees the same document ID (partial MD5) as the file it downloaded.

## Build and test

Blood 0.0.23 and Clang 16 or later build the server. The tests also need curl, jq, python3, sqlite3 and unzip. `calibredb` and `calibre-debug` add the Calibre import checks when they are installed.

```sh
blood check && blood test
blood build sanguine_server.main -o build/sanguine-server
test/e2e.sh build/sanguine-server
```

`model_tests.blood` simulates two devices that edit the same annotations offline and talk to the real server code over an unreliable link: reordered sends, lost responses, server crashes before commit, duplicate requests, deletes and devices that forget their state and replay the log. After every run it checks that both devices and a fresh one converge on the server's state, that each committed operation appears exactly once, that a stale edit never overwrites a field changed since its base, and that a conflict keeps the exact request. `blood test` runs 8 seeds; `blood test -k "two devices" --seeds 0:200` runs more. `test/mutants.sh` plants five sync bugs one at a time and checks that the model catches each.

`test/e2e.sh` makes synthetic EPUBs and, with Calibre installed, a throwaway Calibre library. It starts the server in a temporary directory with generated credentials, checks the HTTP contract and deletes everything.

## Run

```sh
export SANGUINE_DATA=/path/to/library-dir      # created owner-only
export SANGUINE_TOKEN=...                      # app Bearer token, 32 characters or more
build/sanguine-server import book.epub ...     # refused while a server runs on the same directory
build/sanguine-server serve                    # 127.0.0.1:8080; SANGUINE_PORT and SANGUINE_ADDR=0.0.0.0 change it
build/sanguine-server import-calibre COPY      # imports a copy of a Calibre library; see below
build/sanguine-server check                    # rereads every file and compares it with the database
build/sanguine-server backup NEW_DIR           # consistent copy, safe while the server runs
build/sanguine-server verify-backup DIR        # rehashes the copy against its manifest
build/sanguine-server restore DIR NEW_DATA_DIR # verified restore into a new directory
```

A running server holds a lock on the data directory, so a second server or an import on the same directory stops with exit status 2. `serve` refuses to start when a recorded file is missing or has the wrong size.

## Import from Calibre

`import-calibre` takes the path of a **copy** of a Calibre library. It copies `metadata.db` into the data directory, reads it there and leaves the library unchanged. For each book with an EPUB it keeps Calibre's UUID, book ID, title, authors, series, language, publisher, publication date (as Calibre shows it in local time), comments, identifiers and cover. It stores the EPUB file exactly as Calibre holds it.

Tags become collections. Highlights become annotations with their quote, note, colour and CFI. Bookmarks become annotations with `locator.bookmark` set. Last read positions join each book's progress as per-device alternatives; the furthest one is chosen. A second run skips books whose UUID is already present, so it only adds new books. It does not pull later edits made in Calibre.

## Backup and restore

`backup` reads the database in one snapshot, so a running server keeps serving. It copies every row, then every stored file, hashing each file on the way, and writes `manifest.json` with each table's row count and a SHA-256 over its values, the record counts and a digest of all file names. It then checks the copy against the manifest. Stored files never change once written, so files added after the snapshot are simply not part of it.

`verify-backup` and `restore` recompute all of that. `restore` refuses a backup that does not match its manifest and refuses to write into an existing directory, so it never replaces a live library. The restored directory is owner-only, and `check` reports a data directory that other users can open.

## Data

| Path | Holds |
| --- | --- |
| `library.db` | Books, collections, history of edits, the change log for devices, receipts |
| `blobs/ab/abcd…` | Original EPUBs and covers, named by SHA-256, written with flush and rename |

## API

All `/v1` routes need `Authorization: Bearer $SANGUINE_TOKEN`. Errors are `{"code", "message"}` with status 400, 401, 404, 409, 413 or 422.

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
| `POST /v1/operations` | One device change (see below). Returns its receipt. |
| `GET /v1/unmatched`, `PUT /v1/documents/{md5}?book={id}` | KOSync documents that match no stored file, and binding one to a book, which replays its positions |
| `GET /v1/status`, `GET /healthz` | Counts; liveness without credentials |

## Reading data and sync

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
- No TLS and no rate limit on failed logins: keep it on a private network behind a TLS proxy, as with the hub pilot.
- No `/v1/events` stream, dictionary, tutor routes or Kindle clippings from the hub pilot.
- CFIs and KOReader XPointers are not translated into each other.
- `import-calibre` adds new books only. It does not apply later Calibre edits or deletions to books already imported.
- Nothing purges the trash; trashed books keep their files.
