# Fresh EPUB import

Use an offline copy of the **original EPUBs**. Keep the source unchanged until verification finishes. Never use `import-calibre` for this procedure.

| Input | Result |
| --- | --- |
| Same SHA-256 at several paths | One book. The report lists all paths. |
| Different hashes, same title or identifier | One book per approved hash. |
| PDF, database, sidecar or extensionless file | The importer ignores it. |
| Unreadable directory, link, bad archive, missing chapter, server rejection or hash mismatch | The command fails. It does not publish a partial library. |

Use the original inventory to prepare a private text file with one lowercase SHA-256 per line. Keep it outside the source directory. `--expected` checks this list before import. Without it, the script can only compare against the files you supply.

Keep device downloads separate. A metadata rewrite changes the hash. Compare device hashes against the inventory before you classify them as new editions. For a known pending EPUB, verify its content and hash separately. Stage a copy as `<digest>.epub` only after approval. A filename alone proves nothing.

## Rehearse with generated books

Use Python 3.11 or later with SQLite. Run these commands in `server/` with the [server toolchain](README.md#build-and-test).

```sh
blood pkg fetch
blood build --dev sanguine_server.main -o build/sanguine-server
python3 -I test/import_epubs.py build/sanguine-server
```

## Check an approved offline copy

Use a private working directory outside the source. Set `SOURCE`, `HASHES` and `WORK` to absolute paths. Choose new paths for the library, backup and restore. Keep the reports private. They include filenames and hashes.

```sh
set -eu
umask 077
server=build/sanguine-server
export SANGUINE_DATA="$WORK/library"
python3 -I import_epubs.py "$server" "$SOURCE" "$SANGUINE_DATA" --expected "$HASHES" > "$WORK/import.json"
"$server" backup "$WORK/backup"
"$server" verify-backup "$WORK/backup"
"$server" restore "$WORK/backup" "$WORK/restored"
python3 -I import_epubs.py "$server" "$SOURCE" "$WORK/restored" --expected "$HASHES" > "$WORK/restore.json"
```

The script finds `.epub` files recursively, regardless of case. It checks ZIP integrity, the package and spine resources before plain file import. The server limits each file to 64 MiB. These checks cannot prove that every page renders.

The script checks the database and stored files. A temporary loopback server lists every book and returns every EPUB. Each `verified_sha256` key matches the source, catalog and download. Check that both reports list the same hashes and book IDs. Check `files`, `distinct` and `duplicates` against the inventory.

The script publishes the new directory only after verification. A rerun checks the existing library and serves a temporary backup. Allow space for this extra copy. The script never appends or repairs books. Stop on any error. Resolve discrepancies before you use another new directory.

Sanguine creates its own import history and edition records. It reads book descriptions and covers from each EPUB. Embedded bookmarks, ratings and custom fields remain in the original bytes. The file importer does not turn them into user records. Keep the library and backups private. This procedure does not pair users or start a permanent server.
