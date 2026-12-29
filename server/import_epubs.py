"""Build a fresh library from an offline copy, or verify a previous import. Python 3.11+."""
import argparse
import hashlib
import http.client
import json
import os
from contextlib import closing
from pathlib import Path
import posixpath
import secrets
import socket
import sqlite3
import stat
import subprocess
import sys
import tempfile
import time
from urllib.parse import unquote, urlsplit
import xml.etree.ElementTree as ET
import zipfile
import zlib


def check_epub(path):
    # The server reads package metadata but can accept a spine whose chapters are missing.
    if path.stat().st_size > 64 * 1024 * 1024:
        raise ValueError("EPUB is larger than 64 MiB")
    with zipfile.ZipFile(path) as archive:
        if archive.read("mimetype") != b"application/epub+zip":
            raise ValueError("Invalid EPUB mimetype")
        container = ET.fromstring(archive.read("META-INF/container.xml"))
        opf = container.findall(".//{*}rootfile")[0].attrib["full-path"]
        package = ET.fromstring(archive.read(opf))
        items = {item.attrib["id"]: item.attrib["href"] for item in package.findall("{*}manifest/{*}item")}
        refs = package.findall("{*}spine/{*}itemref")
        if not refs:
            raise ValueError("Empty spine")
        for ref in refs:
            href = urlsplit(items[ref.attrib["idref"]])
            name = posixpath.normpath(posixpath.join(posixpath.dirname(opf), unquote(href.path)))
            if href.scheme or href.netloc or not archive.getinfo(name).file_size:
                raise ValueError(f"Invalid spine resource: {name}")
        bad = archive.testzip()
        if bad:
            raise ValueError(f"Damaged entry: {bad}")


def inventory(root):
    editions = {}

    def visit(directory):
        # Unlike glob, iterdir raises if we cannot list a subtree.
        for path in sorted(directory.iterdir()):
            mode = path.lstat().st_mode
            if stat.S_ISLNK(mode):
                raise ValueError(f"Stage real files and directories, not links: {path}")
            if stat.S_ISDIR(mode):
                visit(path)
            elif path.name.lower().endswith(".epub"):
                if not stat.S_ISREG(mode):
                    raise ValueError(f"Not a regular file: {path}")
                with path.open("rb") as stream:
                    digest = hashlib.file_digest(stream, "sha256").hexdigest()
                editions.setdefault(digest, []).append(str(path.relative_to(root)))

    visit(root)
    if not editions:
        raise ValueError("No .epub files in source")
    return editions


def compare(expected, actual):
    if actual != expected:
        raise ValueError(f"Missing: {sorted(expected - actual)}; extra: {sorted(actual - expected)}")


def check_library(binary, data, editions):
    if not (data / "library.db").is_file():
        raise ValueError(f"No library.db in existing destination: {data}")
    result = subprocess.run([binary, "check"], env={"SANGUINE_DATA": data}, capture_output=True)
    if result.returncode or json.loads(result.stdout)["notes"]:
        raise ValueError(f"Library check failed: {result.stderr or result.stdout!r}")
    with closing(sqlite3.connect((data / "library.db").as_uri() + "?mode=ro", uri=True)) as db:
        compare(editions.keys(), {row[0] for row in db.execute("SELECT epub FROM books")})
        # A new file import produces one history row and one sync edition per book.
        for table, condition in {
            "books": "source != 'file' OR calibre_id IS NOT NULL OR trashed_at IS NOT NULL OR revision != 1",
            "history": "action != 'import'",
            "changes": "kind != 'edition'",
            "heads": "kind != 'edition'",
            "blobs": "sha256 NOT IN (SELECT epub FROM books UNION SELECT cover FROM books WHERE cover IS NOT NULL)",
        }.items():
            if db.execute(f"SELECT 1 FROM {table} WHERE {condition} LIMIT 1").fetchone():
                raise ValueError(f"Unexpected records in {table}")
        for table in ("collections", "memberships", "aliases", "unmatched", "receipts", "principals",
                      "devices", "agents", "agent_editions", "pairings", "drafts", "activity", "jackets",
                      "decisions", "decision_items", "contents_cache", "connect_codes", "attempts"):
            if db.execute(f"SELECT 1 FROM {table} LIMIT 1").fetchone():
                raise ValueError(f"Unexpected records in {table}")


def downloads(binary, data, editions):
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    token = secrets.token_hex(32)
    env = {"SANGUINE_DATA": data, "SANGUINE_ADDR": "127.0.0.1", "SANGUINE_PORT": str(port), "SANGUINE_TOKEN": token}

    def get(path):
        with closing(http.client.HTTPConnection("127.0.0.1", port, timeout=60)) as conn:
            conn.request("GET", path, headers={"Authorization": "Bearer " + token})
            response = conn.getresponse()
            if response.status != 200:
                raise ValueError(f"{path}: HTTP {response.status}")
            return response.read()

    server = subprocess.Popen([binary, "serve"], env=env, stdout=subprocess.DEVNULL)
    try:
        deadline = time.monotonic() + 60
        while server.poll() is None and time.monotonic() < deadline:
            try:
                get("/healthz")
                break
            except ConnectionRefusedError:
                time.sleep(.05)
        else:
            raise ValueError("Local verification server did not start")
        verified = {}
        while len(verified) < len(editions):
            page = json.loads(get(f"/v1/books?limit=100&offset={len(verified)}"))
            if page["total"] != len(editions) or not page["items"]:
                raise ValueError("Incomplete or unexpected catalog")
            for book in page["items"]:
                digest = book["digest"]
                if digest not in editions or digest in verified:
                    raise ValueError(f"Unexpected or repeated catalog digest: {digest}")
                body = get(f"/v1/books/{book['id']}/epub")
                if hashlib.sha256(body).hexdigest() != digest:
                    raise ValueError(f"Download mismatch: {digest}")
                verified[digest] = {"book": book["id"], "paths": editions[digest]}
        return verified
    finally:
        server.terminate()
        server.wait(timeout=15)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    parser.add_argument("source", type=Path)
    parser.add_argument("destination", type=Path)
    parser.add_argument("--expected", type=Path, help="Approved original SHA-256 values, one lowercase digest per line")
    args = parser.parse_args()
    binary = args.binary.resolve(strict=True)
    if args.source.is_symlink() or args.destination.is_symlink():
        raise ValueError("Use real source and destination directories")
    root = args.source.resolve(strict=True)
    dest = args.destination.resolve()
    if root.is_relative_to(dest) or dest.is_relative_to(root):
        raise ValueError("Source and destination must be separate trees")
    editions = inventory(root)
    if args.expected:
        compare(set(args.expected.read_text(encoding="ascii").splitlines()), editions.keys())
    fresh = not dest.exists()
    with tempfile.TemporaryDirectory(dir=dest.parent, prefix=".epub-import-") as work:
        data = Path(work) / "library"
        rejected = []
        for digest, paths in editions.items():
            path = root / paths[0]
            try:
                check_epub(path)
                if fresh:
                    run = subprocess.run([binary, "import", path], env={"SANGUINE_DATA": data}, capture_output=True)
                    if run.returncode:
                        raise ValueError(run.stderr.decode(errors="replace").strip() or f"import failed: {run.returncode}")
            except (ValueError, KeyError, IndexError, RuntimeError, ET.ParseError, zipfile.BadZipFile, zlib.error) as error:
                rejected.append({"sha256": digest, "paths": paths, "error": str(error)})
        if rejected:
            raise ValueError("Rejected EPUBs: " + json.dumps(rejected))
        if not fresh:
            # Serving initializes tables and clears setup attempts. Never serve an existing destination.
            check_library(binary, dest, editions)
            subprocess.run([binary, "backup", data], env={"SANGUINE_DATA": dest}, check=True, stdout=subprocess.DEVNULL)
        check_library(binary, data, editions)
        verified = downloads(binary, data, editions)
        if inventory(root) != editions:
            raise ValueError("Source changed during verification")
        if fresh:
            if os.path.lexists(dest):
                raise ValueError("Destination appeared during import")
            data.rename(dest)
    count = sum(map(len, editions.values()))
    print(json.dumps({"mode": "import" if fresh else "verify", "files": count, "distinct": len(editions),
                      "duplicates": count - len(editions), "verified_sha256": verified}, sort_keys=True))


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, sqlite3.Error, subprocess.SubprocessError, http.client.HTTPException) as error:
        sys.exit(str(error))
