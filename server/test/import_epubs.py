"""Run with python3 -I test/import_epubs.py build/sanguine-server. Only generated books."""
from contextlib import closing
import hashlib
import json
import os
from pathlib import Path
import runpy
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import zipfile


here = Path(__file__).resolve().parent
epub = runpy.run_path(str(here / "make_fixtures.py"))["epub"]
binary = Path(sys.argv[1]).resolve()


def run(dest, *args, reject=None):
    cmd = [sys.executable, "-I", here.parent / "import_epubs.py", binary, source, dest, *args]
    result = subprocess.run(cmd, capture_output=True, text=True, timeout=60)
    if reject:
        assert result.returncode and reject in result.stderr and not result.stdout, result
        return result.stderr
    assert result.returncode == 0, result.stderr
    return json.loads(result.stdout)


with tempfile.TemporaryDirectory() as tmp:
    work = Path(tmp)
    source = work / "Original copies"
    nested = source / "أدب français"
    nested.mkdir(parents=True)
    data, backup, restore = work / "new library", work / "backup", work / "restored"
    first, second = nested / "أول جزء.ePuB", source / "-second.EPUB"
    epub(first, "Same title", ["Author"], "same-id", cover=(50, 60, 70))
    # Keep a real OPF rating and custom field, plus Calibre's embedded bookmark file.
    with zipfile.ZipFile(first) as original, zipfile.ZipFile(second, "w") as amended:
        for entry in original.infolist():
            body = original.read(entry)
            if entry.filename.endswith(".opf"):
                body = body.replace(b"</metadata>", b'<meta name="calibre:rating" content="8"/>'
                                    b'<meta name="calibre:user_metadata:#private" content="private-marker"/></metadata>')
            amended.writestr(entry, body)
        amended.writestr("META-INF/calibre_bookmarks.txt", "bookmark-marker^1#0.5\n")
    a, b = (hashlib.sha256(p.read_bytes()).hexdigest() for p in (first, second))
    approved = work / "hashes"
    approved.write_text(f"{a}\n{b}\n")
    shutil.copyfile(first, source / f"{a}.epub")
    for name in ("metadata.db", "book.pdf", "state.json", "book.epub.bak", "0" * 64):
        (source / name).write_bytes(b"excluded")

    invalid = source / "malformed.epub"
    invalid.write_bytes(b"%PDF-1.4")
    missing = source / "missing.epub"
    with zipfile.ZipFile(first) as original, zipfile.ZipFile(missing, "w") as broken:
        for name in original.namelist():
            if not name.endswith("c1.xhtml"):
                broken.writestr(name, original.read(name))
    long_title = source / "server rejection.epub"
    epub(long_title, "a" * 1025, [], "other")
    errors = run(data, reject="Rejected EPUBs")
    assert all(s in errors for s in (invalid.name, "c1.xhtml", "Title is too long")), errors
    assert not data.exists()
    for path in (invalid, missing, long_title):
        path.unlink()
    if os.geteuid() != 0:
        for path in (first, nested):
            mode = path.stat().st_mode
            path.chmod(0)
            try:
                run(data, reject=path.name)
                assert not data.exists()
            finally:
                path.chmod(mode)

    report = run(data, "--expected", approved)
    assert (report["mode"], report["files"], report["distinct"], report["duplicates"]) == ("import", 3, 2, 1)
    verified = report["verified_sha256"]
    assert set(verified) == {a, b} and set(verified[a]["paths"]) == {f"{a}.epub", str(first.relative_to(source))}
    assert (data / "blobs" / b[:2] / b).read_bytes() == second.read_bytes()
    again = run(data)
    assert again == dict(report, mode="verify")
    with closing(sqlite3.connect(data / "library.db")) as db:
        assert list(db.execute("SELECT action, count(*) FROM history GROUP BY action")) == [("import", 2)]
        assert list(db.execute("SELECT kind, count(*) FROM changes GROUP BY kind")) == [("edition", 2)]
        assert not any("-marker" in line for line in db.iterdump())
        for table in ("principals", "devices", "collections", "memberships", "receipts", "unmatched"):
            assert db.execute(f"SELECT count(*) FROM {table}").fetchone() == (0,)

    second.rename(work / "held")
    run(data, reject=f"extra: ['{b}']")
    rewritten = source / "rewritten.epub"
    epub(rewritten, "Same title", ["Author"], "same-id", publisher="Rewritten")
    c = hashlib.sha256(rewritten.read_bytes()).hexdigest()
    run(restore, "--expected", approved, reject=f"Missing: ['{b}']; extra: ['{c}']")
    assert not restore.exists()
    run(data, reject=f"Missing: ['{c}']; extra: ['{b}']")
    rewritten.unlink()
    (work / "held").rename(second)
    for args in (("backup", backup), ("verify-backup", backup), ("restore", backup, restore)):
        assert json.loads(subprocess.check_output([binary, *args], env={"SANGUINE_DATA": data}))["ok"]
    assert run(restore) == again
    (restore / "blobs" / b[:2] / b).write_bytes(first.read_bytes())
    run(restore, reject="content changed")
    print("EPUB-only import, rejection, reconciliation, rerun, backup and restore passed")
