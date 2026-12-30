"""Exercise the actual HTTP listener and terminal with disposable credentials only."""
import contextlib
import http.client
import json
import os
import pathlib
import pty
import re
import secrets
import select
import socket
import sqlite3
import subprocess
import sys
import tempfile
import time
import urllib.parse
import uuid


binary = pathlib.Path(sys.argv[1]).resolve()
fixtures = pathlib.Path(__file__).resolve().parents[2]
legacy = secrets.token_hex(32)
client = "sanguine-desktop"


def run(*args):
    return subprocess.run([binary, *args], env=env, check=True, capture_output=True, timeout=20).stdout


def request(path, token=None, body=None, status=200, method=None, headers=None):
    headers = dict(headers or {})
    if token:
        headers["Authorization"] = "Bearer " + token
    if isinstance(body, dict):
        headers["Content-Type"] = "application/json"
        body = json.dumps(body)
    elif isinstance(body, str):
        headers["Content-Type"] = "application/x-www-form-urlencoded"
    with contextlib.closing(http.client.HTTPConnection("127.0.0.1", port, timeout=8)) as conn:
        conn.request(method or ("POST" if body is not None else "GET"), path, body, headers)
        response = conn.getresponse()
        data = response.read(2**20)
        assert response.status == status, (path.split('?')[0], response.status, status)
        if data and response.getheader("content-type", "").startswith("application/json"):
            return json.loads(data)
        return data


@contextlib.contextmanager
def serve(*args, setup=False):
    global port
    with socket.socket() as sock:
        sock.bind((env.get("SANGUINE_ADDR", "127.0.0.1"), 0))
        port = sock.getsockname()[1]
    env["SANGUINE_PORT"] = str(port)
    master, slave = pty.openpty()
    with tempfile.TemporaryFile() as log:
        server = subprocess.Popen([binary, "serve", *args], env=env, stdout=slave if setup else log, stderr=log)
        os.close(slave)
        try:
            for _ in range(100):
                if server.poll() is not None:
                    log.seek(0)
                    raise RuntimeError("startup failed", server.returncode, log.read(500))
                try:
                    request("/healthz", status=403 if "SANGUINE_PROXY_SECRET_FILE" in env else 200)
                    break
                except ConnectionRefusedError:
                    time.sleep(.05)
            else:
                raise TimeoutError("no listener")
            code = None
            if setup:
                assert select.select([master], [], [], 2)[0]
                code = re.search(rb"Owner setup code: ([A-Z]{4}-[A-Z]{4})", os.read(master, 512))[1].decode()
            yield code
        finally:
            os.close(master)
            server.terminate()
            server.wait(timeout=5)
            log.seek(0)
            text = log.read(8192)
            assert b"sgd_" not in text and b"sga_" not in text and b"setup code:" not in text
            if b"database error" in text:
                print(text[:500], file=sys.stderr)


def ask():
    return request("/oauth/device_authorization", body=urllib.parse.urlencode(dict(client_id=client, device_name="Laptop", device_model="Test")))


def poll(pair, status=200):
    return request("/oauth/token", body=dict(client_id=client, device_code=pair["device_code"],
                                           grant_type="urn:ietf:params:oauth:grant-type:device_code"), status=status)


def owner(code):
    pair = ask()
    data = dict(setup_code=code.lower(), user_code=pair["user_code"])
    request("/v1/setup", body=data)
    request("/v1/setup", body=data, status=403)
    reply = poll(pair)
    assert reply["sanguine"]["role"] == "owner"
    return reply["access_token"]


def review(pair, auth):
    info = request("/v1/pairings?code=" + pair["user_code"].replace("-", "").lower(), auth)
    assert info["via"] == "lan" and info["model"] == "Test"
    return "/v1/pairings/" + info["id"]


def change_clock(sql):
    # Shift timestamps, never bypass authentication or edit tokens.
    with contextlib.closing(sqlite3.connect(data / "library.db")) as db:
        db.execute(sql)
        db.commit()


def guarded_collections(reader, book, generation):
    with contextlib.closing(http.client.HTTPConnection("127.0.0.1", port, timeout=8)) as conn:
        conn.request("GET", "/v1/collections", headers={"Authorization": "Bearer " + legacy})
        response = conn.getresponse()
        assert response.status == 200 and response.getheader("X-Sanguine-Collection-Generation") == generation
        assert json.loads(response.read(65536)) == []
    route = f"/v1/libraries/{generation}/collections"
    cid = request(route, legacy, {"name": "Guarded"})["id"]
    member = f"/{cid}/books/{book}"
    stale = f"/v1/libraries/{uuid.uuid4()}/collections"
    request(stale + member, legacy, status=412, method="PUT")
    assert request("/v1/collections", legacy)[0]["books"] == []
    current = request(route + member, legacy, method="PUT")
    assert current["books"] == [book]
    for wrong in (stale, "/v1/libraries/malformed/collections"):
        request(wrong, legacy, {"name": "Wrong library"}, 412)
        request(wrong + member, legacy, status=412, method="DELETE")
        request(wrong + member, reader, status=403, method="DELETE")
        assert request("/v1/collections", legacy) == [current]
    assert request(route + member, legacy, method="DELETE")["books"] == []


def pairing():
    pair = ask()
    assert poll(pair, 400)["error"] == "authorization_pending"
    assert poll(pair, 400)["error"] == "slow_down"
    path = review(pair, legacy)
    allow = dict(name="Ink", scopes=["books", "sync"])
    request(path + "/approve", legacy, dict(name="Ink", scopes=["devices"]), 422)
    request(path + "/approve", legacy, allow)
    request(path + "/approve", legacy, allow)
    request(path + "/deny", legacy, {}, 409)
    assert not request("/v1/devices", legacy)["devices"]
    change_clock("UPDATE pairings SET polled_at=polled_at-12")
    first = poll(pair)
    change_clock("UPDATE pairings SET polled_at=polled_at-12")
    second = poll(pair)
    assert first["sanguine"] == second["sanguine"]
    request("/v1/books", first["access_token"], status=401)
    change_clock("UPDATE pairings SET issued_at=issued_at-120")
    assert poll(pair, 400)["error"] == "invalid_grant"
    reader = second["access_token"]
    device = second["sanguine"]["device_id"]
    request("/v1/devices/" + device, legacy, {"name": "Renamed"}, method="PATCH")
    assert request("/v1/devices", legacy)["devices"][0]["name"] == "Renamed"
    book = request("/v1/books", reader)["items"][0]
    cursor = request("/v1/changes?limit=1", reader)["cursor"]
    assert cursor.split(":")[0] == request("/v1/status", legacy)["generation"]
    guarded_collections(reader, book["id"], cursor.split(":")[0])
    for route in ("devices", "agents", "pairings", "collections", "status", "unmatched", "books/1/history", "books/1/jacket.svg"):
        assert request("/v1/" + route, reader, status=403)["code"] == "owner_only"
    request("/v1/imports", reader, b"bad", 403)
    request("/v1/agent/books", reader, status=401)
    request("/v1/agent/books", legacy, status=401)
    op = dict(operationID=str(uuid.uuid4()), entityID=book["progressID"], edition=book["edition"], deviceID="other", kind="progress",
              action="upsert", baseRevision=0, patch=dict(percentage=.2, progress="point"))
    guarded = "/v1/libraries/" + cursor.split(":")[0] + "/operations"
    request(guarded, None, op, 401)
    assert request("/v1/operations", reader, op, 403)["code"] == "device_mismatch"
    assert request(guarded, reader, op, 403)["code"] == "device_mismatch"
    op["deviceID"] = device
    receipt = request(guarded, reader, op)
    assert request("/v1/operations", reader, op) == receipt
    assert request(guarded, legacy, op) == receipt
    request("/v1/devices/" + device, legacy, status=204, method="DELETE")
    request("/v1/devices/" + device, legacy, status=204, method="DELETE")
    request("/v1/books", reader, status=401)
    other = ask()
    request(review(other, legacy) + "/approve", legacy, allow)
    token = poll(other)["access_token"]
    assert request("/v1/operations", token, op) == receipt
    request("/oauth/revoke", body="token=" + token)
    request("/v1/books", token, status=401)
    change_clock("UPDATE pairings SET polled_at=polled_at-6")
    assert poll(other, 400)["error"] == "invalid_grant"
    upload = ask()
    request(review(upload, legacy) + "/approve", legacy, dict(name="Uploader", scopes=["import"]))
    uploader = poll(upload)["access_token"]
    request("/v1/changes?limit=1", uploader, status=403)
    request("/v1/operations", uploader, op, 403)
    request(guarded, uploader, op, 403)
    request("/v1/imports", uploader, (fixtures / "engine/bench/controlled/hiawatha.epub").read_bytes())
    request("/v1/imports/" + book["digest"], uploader, status=403)
    denied = ask()
    request(review(denied, legacy) + "/deny", legacy, {})
    assert poll(denied, 400)["error"] == "access_denied"
    ended = ask()
    path = review(ended, legacy)
    change_clock("UPDATE pairings SET expires_at=expires_at-601")
    assert poll(ended, 400)["error"] == "expired_token"
    request(path + "/deny", legacy, {}, 410)
    for _ in range(5):
        request("/v1/pairings?code=wrong", legacy, status=404)
    request("/v1/pairings?code=wrong", legacy, status=429)
    for _ in range(5):
        ask()
    request("/oauth/device_authorization", body=dict(client_id=client), status=429)
    print("pairing, rotation, scopes, outbox replay, revocation and limits passed")


def grants():
    books = request("/v1/books", legacy)["items"]
    book, other = sorted(books, key=lambda b: b["id"])
    edition = book["digest"]
    create = dict(name="Art", operations=["books.details"], editions=[edition], expires_in=3600)
    request("/v1/agents", legacy, dict(create, expires_in=2592001), 422)
    request("/v1/agents", legacy, dict(create, operations=["sync"]), 422)
    request("/v1/agents", legacy, dict(create, editions=["0" * 64]), 422)
    empty = request("/v1/collections", legacy, dict(name="Empty"))["id"]
    for cid in (empty, empty + 100):
        request("/v1/agents", legacy, dict(name="Art", collection=cid), 422)
    issued = request("/v1/agents", legacy, create, 201)
    connect = dict(code=issued["code"].lower().replace("-", ""))
    agent = request("/v1/agent/connect", body=connect, status=201)["token"]
    request("/v1/agent/connect", body=connect, status=409)
    grant = "/v1/agents/" + issued["grant"]["id"]
    assert request("/v1/agents", legacy)["agents"][0]["last4"] == agent[-4:]
    for route in ("/v1/agents", "/v1/devices", "/v1/pairings", "/v1/books", "/v1/changes", "/v1/books/1/epub",
                  "/v1/books/1/cover", "/v1/jackets/drafts", "/v1/paths/drafts", grant + "/activity"):
        request(route, agent, status=403)
    for route in ("/oauth/device_authorization", "/oauth/token", "/oauth/revoke", "/v1/setup", "/v1/operations",
                  "/v1/imports", "/v1/jackets/decisions", "/v1/pairings/id/approve", "/v1/agents"):
        request(route, agent, {}, 403)
    details = request("/v1/agent/books", agent)["books"]
    assert len(details) == 1 and details[0]["edition"] == edition
    assert set(details[0]) == {"id", "edition", "title", "revision", "series", "authors", "language", "collections"}
    jackets = "/v1/agent/jackets/drafts"
    paths = "/v1/agent/paths/drafts"
    for route in (jackets, paths):
        assert request(route, agent, b"invalid", 403)["code"] == "operation_not_granted"
    request("/v1/agent/books/1/contents", agent, status=403)
    all_ops = ["books.contents", "jackets.draft", "paths.draft"]
    request(grant, legacy, dict(operations=all_ops), method="PATCH")
    request("/v1/agent/books", agent, status=403)
    unknown = request("/v1/agent/books/987/contents", agent, status=404)
    assert unknown == request("/v1/agent/books/2/contents", agent, status=404)
    contents = request("/v1/agent/books/1/contents", agent)["contents"]
    assert contents == [dict(label=label, spine=i, fragment="") for i, label in enumerate(["Before", "Introduction", "After"])]
    step = dict(id="r1", kind="reading", edition=edition, **contents[1])
    path = dict(format="sanguine-path/1", tree=None, baseRevision=0, title="Intro", steps=[step])
    proposal = dict(draftID=str(uuid.uuid4()), path=path)
    for digest in (other["digest"], "0" * 64):
        step["edition"] = digest
        assert request(paths, agent, proposal, 422) == {"code": "unknown_edition", "pointer": "/steps/0/edition"}
    step["edition"] = edition
    request(paths, agent, proposal, 201)
    assert request("/v1/paths/drafts", legacy)["drafts"][0]["path"] == path
    shape = dict(kind="circle", cx=32, cy=42, r=18, fill="accent")
    spec = dict(format="sanguine-jacket/1", edition=edition, seenRevision=1, ground="paper", title="ink", shapes=[shape])
    draft = dict(draftID=str(uuid.uuid4()), book=1, spec=spec)
    request(jackets, agent, b" " * 16385, 413)
    assert request(jackets, agent, dict(draft, book=2), 404) == unknown
    assert request(jackets, agent, dict(draft, spec=dict(spec, href="x")), 422)["pointer"] == "/href"
    receipt = request(jackets, agent, draft, 201)
    assert receipt == request(jackets, agent, draft)
    request(jackets, agent, dict(draft, spec=dict(spec, title="accent")), 409)
    second = request("/v1/agents", legacy, dict(create, operations=all_ops), 201)
    token = request("/v1/agent/connect", body=dict(code=second["code"]), status=201)["token"]
    status = jackets + "/" + draft["draftID"]
    request(status, token, status=404)
    request(jackets, token, draft, 201)
    pending = request("/v1/jackets/drafts", legacy)["drafts"]
    assert len(pending) == 2 and pending[0]["id"] != pending[1]["id"]
    decision = dict(decisionID=str(uuid.uuid4()), items=[dict(draft=pending[0]["id"], action="accept")])
    route = "/v1/jackets/decisions"
    svg = "/v1/books/1/jacket.svg"
    request(svg, legacy, status=404)
    request(route, legacy, dict(decision, items=decision["items"] * 2), 409)
    assert request(status, agent)["status"] == "pending"
    first = request(route, legacy, decision)
    assert first == request(route, legacy, decision)
    assert request(status, agent)["status"] == "accepted" and request(status, token)["status"] == "pending"
    assert b"<svg" in request(svg, legacy) and request(svg, legacy) != request(svg + "?theme=Night", legacy)
    undo = route + "/" + decision["decisionID"] + "/undo"
    assert request(undo, legacy, {})["changed"][0]["book"] == 1
    request(svg, legacy, status=404)
    decision["decisionID"] = str(uuid.uuid4())
    request(route, legacy, decision)
    request("/v1/books/1/jacket", legacy, {"draft": None}, method="PUT")
    assert request(route + "/" + decision["decisionID"] + "/undo", legacy, {})["untouched"] == [1]
    request(grant, legacy, dict(editions=[other["digest"]]), method="PATCH")
    request(status, agent, status=404)
    request(paths + "/" + proposal["draftID"], agent, status=404)
    assert unknown == request("/v1/agent/books/1/contents", agent, status=404)
    request(paths, agent, proposal, 404)
    assert request(paths, agent, dict(proposal, draftID=str(uuid.uuid4())), 422)["code"] == "unknown_edition"
    assert len(request("/v1/agent/books/2/contents", agent)["contents"]) > 100
    request("/v1/books/2", legacy, method="DELETE")
    assert unknown == request("/v1/agent/books/2/contents", agent, status=404)
    step["edition"] = other["digest"]
    assert request(paths, agent, dict(proposal, draftID=str(uuid.uuid4())), 422)["code"] == "unknown_edition"
    change_clock("UPDATE agents SET expires_at=expires_at-3601")
    assert request(status, agent, status=401)["code"] == "grant_expired"
    request(grant, legacy, dict(expires_in=2592000), method="PATCH")
    request(status, agent, status=404)
    activity = request(grant + "/activity", legacy)["activity"]
    assert all(set(item) <= {"name", "operation", "book", "status", "at"} for item in activity)
    assert any(item["operation"] == "jackets.draft" and item["status"] == 201 and item["book"] == 1 for item in activity)
    request(grant, legacy, status=204, method="DELETE")
    request(grant, legacy, status=204, method="DELETE")
    request(grant, legacy, dict(expires_in=3600), 409, "PATCH")
    assert request(jackets, agent, draft, 401)["code"] == "grant_revoked"
    forged = agent[:-64] + secrets.token_hex(32)
    assert request(jackets, forged, draft, 401) == request(jackets, "sga_" + str(uuid.uuid4()) + "_" + secrets.token_hex(32), draft, 401)
    request("/v1/agents/" + second["grant"]["id"] + "?discardDrafts=1", legacy, status=204, method="DELETE")
    assert len(request("/v1/jackets/drafts?status=discarded", legacy)["drafts"]) == 1
    fresh = request("/v1/agents", legacy, dict(name="Rate test", all=True), 201)
    limited = request("/v1/agent/connect", body=dict(code=fresh["code"]), status=201)["token"]
    for _ in range(60):
        request("/v1/agent/books", limited)
    request("/v1/agent/books", limited, status=429)
    for _ in range(4):
        change_clock("UPDATE activity SET at=at-61")
        for _ in range(50):
            last = dict(draft, draftID=str(uuid.uuid4()))
            receipt = request(jackets, limited, last, 201)
    change_clock("UPDATE drafts SET created_at=created_at-86401")
    # The daily budget reset, but all 200 proposals still await review.
    assert request(jackets, limited, last) == receipt
    assert request(jackets, limited, draft, 429)["code"] == "rate_limited"
    pending = request("/v1/jackets/drafts", legacy)["drafts"]
    request(route, legacy, dict(decisionID=str(uuid.uuid4()), items=[dict(draft=pending[0]["id"], action="skip")]))
    request(jackets, limited, draft, 201)
    # One reused code above and four unknown codes exhaust the address budget.
    for _ in range(4):
        request("/v1/agent/connect", body=dict(code="wrong"), status=409)
    request("/v1/agent/connect", body=dict(code="wrong"), status=429)
    run("backup", work / "drafts")
    run("verify-backup", work / "drafts")
    with contextlib.closing(sqlite3.connect(work / "drafts/library.db")) as db:
        db.execute("UPDATE drafts SET body='{}'")
        db.commit()
    assert subprocess.run([binary, "verify-backup", work / "drafts"], env=env, capture_output=True, timeout=20).returncode == 1
    print("grant scope, real contents, validator pointers, isolation, atomic decisions, undo and backup tamper checks passed")


def recovery():
    global data
    with serve(setup=True) as code:
        request("/oauth/device_authorization", body=dict(client_id="sanguine-reader"), status=403)
        for _ in range(5):
            request("/v1/setup", body=dict(setup_code="wrong", user_code="wrong"), status=403)
        request("/v1/setup", body=dict(setup_code=code, user_code="wrong"), status=429)
    with serve(setup=True) as code:
        old = owner(code)
        assert request("/oauth/revoke", old, "token=" + old, 409)["code"] == "last_owner"
    with serve("--add-owner", setup=True) as code:
        new = owner(code)
        assert len(request("/v1/devices", old)["devices"]) == 2
        waiting = ask()
        grant = request("/v1/agents", new, dict(name="Before restore", all=True), 201)
        agent = request("/v1/agent/connect", body=dict(code=grant["code"]), status=201)["token"]
        pending = request("/v1/agents", new, dict(name="Waiting", all=True), 201)
        with contextlib.closing(sqlite3.connect(data / "library.db")) as db:
            stored = "\n".join(db.iterdump())
        for secret in (new, agent, waiting["device_code"], code, pending["code"]):
            assert secret not in stored and secret.replace("-", "") not in stored
        request("/v1/imports", new, (fixtures / "engine/bench/controlled/hiawatha.epub").read_bytes())
        book = request("/v1/books", new)["items"][0]
        annotation = dict(operationID=str(uuid.uuid4()), entityID=str(uuid.uuid4()), edition=book["edition"],
                          deviceID=new.split("_")[1], kind="annotation", action="upsert", baseRevision=0,
                          patch=dict(quote="song", spine=0, note="at backup"))
        saved = request("/v1/operations", new, annotation)
        before = request("/v1/changes", new)
        run("backup", work / "snapshot")
        request("/v1/devices/" + old.split("_")[1], new, status=204, method="DELETE")
        request("/v1/agents/" + grant["grant"]["id"], new, status=204, method="DELETE")
        request("/v1/books", old, status=401)
        request("/v1/agent/books", agent, status=401)
        edit = dict(annotation, operationID=str(uuid.uuid4()), baseRevision=saved["revision"], patch=dict(note="after backup"))
        sent = request("/v1/operations", new, edit)
        stale = request("/v1/changes", new)["cursor"]
        offline = dict(edit, operationID=str(uuid.uuid4()), baseRevision=sent["revision"], patch=dict(note="offline"))
    run("verify-backup", work / "snapshot")
    data = work / "restored"
    run("restore", work / "snapshot", data)
    env["SANGUINE_DATA"] = str(data)
    with serve(setup=True) as code:
        request("/v1/books", old, status=401)
        request("/v1/books", new, status=401)
        request("/v1/agent/books", agent, status=401)
        request("/v1/agent/connect", body=dict(code=pending["code"]), status=409)
        assert poll(waiting, 400)["error"] == "invalid_grant"
        recovered = owner(code)
        restored = request("/v1/agents", recovered)["agents"]
        assert len(restored) == 2 and all(g["revoked"] for g in restored)
        request("/v1/changes?after=" + stale, recovered, status=410)
        assert request("/v1/operations", recovered, annotation) == saved
        assert request("/v1/operations", recovered, offline, 403)["code"] == "device_mismatch"
        # Reuse the old revision number for a different edit, on the very same annotation.
        competing = dict(edit, operationID=str(uuid.uuid4()), deviceID=recovered.split("_")[1], patch=dict(note="after restore"))
        current = request("/v1/operations", recovered, competing)
        assert current["revision"] == sent["revision"] and current["data"] != sent["data"]
        request("/v1/changes?after=" + stale, recovered, status=410)
        request("/v1/changes?after=" + before["cursor"], recovered, status=410)
        replay = request("/v1/changes", recovered)
        original = stale.split(":")[0]
        assert replay["libraryID"] == before["libraryID"] == original
        assert replay["items"] == before["items"] + [current]
        request(f"/v1/libraries/{original}/collections", recovered, dict(name="Old"), 412)
        chosen = dict(offline, deviceID=competing["deviceID"], baseRevision=current["revision"])
        # Both base revisions are numerically equal. Only the generation distinguishes them.
        stale_route = f"/v1/libraries/{original}/operations"
        assert request(stale_route, recovered, chosen, 412)["code"] == "generation_mismatch"
        request(stale_route, recovered, annotation, 412)
        assert request("/v1/changes", recovered) == replay
        # After reviewing the replay, submit the local note under the fresh pairing and current head.
        route = "/v1/libraries/" + replay["cursor"].split(":")[0] + "/operations"
        confirmed = request(route, recovered, chosen)
        assert confirmed["data"]["note"] == "offline" and confirmed["status"] == "confirmed"
        assert request(route, recovered, chosen) == confirmed
    with serve():
        assert len(request("/v1/devices", recovered)["devices"]) == 1
        request("/v1/books", new, status=401)
        page = request("/v1/changes?after=" + replay["cursor"], recovered)
        assert page["libraryID"] == original and page["items"] == [confirmed]
        run("backup", work / "second")
    data = work / "twice"
    run("restore", work / "second", data)
    env["SANGUINE_DATA"] = str(data)
    with serve(setup=True) as code:
        token = owner(code)
        request("/v1/changes?after=" + page["cursor"], token, status=410)
        again = request("/v1/changes", token)
        assert again["libraryID"] == original and again["items"][-1] == confirmed
        assert len({c.split(":")[0] for c in (stale, page["cursor"], again["cursor"])}) == 3
    print("terminal setup, lockout, add-owner, restore and restart without legacy token passed")


def private_pairing():
    # Act as the authenticated TLS front end on the backend socket. No TLS or real devices here.
    key = secrets.token_hex(32)
    pin = "sha256:" + secrets.token_urlsafe(32)
    origin = "https://library.example:9443"
    keyfile = work / "proxy-secret"
    keyfile.touch(mode=0o600)
    keyfile.write_text(key + "\n")
    env.update(SANGUINE_HTTPS_ORIGIN=origin, SANGUINE_HTTPS_PIN=pin, SANGUINE_PROXY_SECRET_FILE=str(keyfile))
    assert run("library-link").decode().strip() == f"sanguine://library?v=1&o={origin}&pin={pin}"

    def refused(**config):
        p = subprocess.run([binary, "serve"], env={**env, **config}, capture_output=True, timeout=4)
        assert p.returncode != 0 and key.encode() not in p.stderr + p.stdout

    run("import", fixtures / "engine/bench/controlled/hiawatha.epub")
    refused(SANGUINE_TOKEN=legacy)
    refused(READER_USER="legacy")
    refused(SANGUINE_ADDR="0.0.0.0")
    refused(SANGUINE_HTTPS_ORIGIN="http://library.example")
    refused(SANGUINE_HTTPS_ORIGIN=origin + "/pair")
    refused(SANGUINE_HTTPS_PIN="sha256:" + "#" * 43)
    keyfile.chmod(0o644)
    refused()
    keyfile.chmod(0o600)

    def front(path, *args, ip="192.0.2.10", **kwargs):
        return request(path, *args, headers={"Host": "other.example", "X-Sanguine-Proxy": key,
                       "X-Sanguine-Client-IP": ip, "X-Forwarded-For": "127.0.0.1"}, **kwargs)

    def collect(pair, app, status=200):
        return front("/oauth/token", body=dict(client_id=app, device_code=pair["device_code"],
                     grant_type="urn:ietf:params:oauth:grant-type:device_code"), status=status)

    def clear_pending():
        master, slave = pty.openpty()
        try:
            os.write(master, b"yes\n")
            subprocess.run([binary, "approve-owner", "--clear-pending"], env=env, stdin=slave,
                           stdout=slave, stderr=slave, timeout=5, check=True)
        finally:
            os.close(master)
            os.close(slave)

    with serve():
        front("/healthz")
        request("/healthz", headers={"X-Sanguine-Proxy": key}, status=403)
        request("/oauth/device_authorization", body=dict(client_id=client), status=403,
                headers={"X-Sanguine-Proxy": secrets.token_hex(32), "X-Sanguine-Client-IP": "127.0.0.1"})
        assert front("/v1/setup", body={}, status=403)["error"] == "local_only"
        # Agent connect is no longer local_only. An empty code counts as a wrong code.
        assert front("/v1/agent/connect", body={}, status=409)["error"] == "code_used"
        front("/users/auth", status=403)
        # One address cannot take all five slots, even before the first owner pairs.
        start = "/oauth/device_authorization"
        stale = front(start, body=dict(client_id=client))
        front(start, body=dict(client_id=client))
        front(start, body=dict(client_id=client), status=429)
        for ip in ("192.0.2.12", "192.0.2.13", "192.0.2.14"):
            front(start, body=dict(client_id=client), ip=ip)
        front(start, body=dict(client_id=client), ip="192.0.2.15", status=429)
        assert subprocess.run([binary, "approve-owner", "--clear-pending"], env=env,
                              input=b"yes\n", capture_output=True, timeout=5).returncode != 0
        front(start, body=dict(client_id=client), ip="192.0.2.15", status=429)
        clear_pending()
        assert collect(stale, client, 400)["error"] == "access_denied"
        mac = front("/oauth/device_authorization", body=dict(client_id=client, device_name="First Mac", device_model="Air"))
        assert mac["verification_uri"] == origin + "/pair"
        phone = front("/oauth/device_authorization", body=dict(client_id="sanguine-phone"), ip="192.0.2.11")
        # A later request must never replace the one the operator chose.
        master, slave = pty.openpty()
        proc = subprocess.Popen([binary, "approve-owner"], env=env, stdin=slave, stdout=slave, stderr=slave)
        os.close(slave)
        try:
            os.write(master, mac["user_code"].encode() + b"\n")
            screen = b""
            while b"Type yes" not in screen:
                assert len(screen) < 2048 and select.select([master], [], [], 3)[0]
                screen += os.read(master, 512)
            assert all(s in screen for s in (b"First Mac", b"Air", b"192.0.2.10", b"public"))
            assert phone["user_code"].encode() not in screen
            os.write(master, b"yes\n")
            assert proc.wait(timeout=5) == 0
        finally:
            os.close(master)
            if proc.poll() is None:
                proc.terminate()
                proc.wait(timeout=5)
        owner_reply = collect(mac, client)
        assert owner_reply["sanguine"]["role"] == "owner"
        adm = owner_reply["access_token"]
        request("/v1/devices", adm, status=403)
        request("/v1/agents", adm, status=403)
        # The owner grants and the agent connects through the front end, with the usual checks.
        edition = front("/v1/books", adm)["items"][0]["digest"]
        issued = front("/v1/agents", adm, dict(name="Helper", editions=[edition], expires_in=3600), 201)
        agent = front("/v1/agent/connect", body=dict(code=issued["code"]), status=201)["token"]
        front("/v1/agent/connect", body=dict(code=issued["code"]), status=409)
        assert [b["edition"] for b in front("/v1/agent/books", agent)["books"]] == [edition]
        front("/v1/agent/books/1/contents", agent, status=403)
        front("/v1/agents", agent, status=403)
        front("/v1/books", agent, status=403)
        front("/v1/agent/books", adm, status=401)
        assert front("/v1/agents", adm)["agents"][0]["connected"]
        # Wrong codes lock out only their own address, never another client's valid code.
        spare = front("/v1/agents", adm, dict(name="Second", editions=[edition], expires_in=3600), 201)
        for _ in range(5):
            front("/v1/agent/connect", body=dict(code="BBBB-BBBB"), ip="192.0.2.66", status=409)
        front("/v1/agent/connect", body=dict(code=spare["code"]), ip="192.0.2.66", status=429)
        front("/v1/agent/connect", body=dict(code=spare["code"]), ip="192.0.2.5", status=201)
        info = front("/v1/pairings?code=" + phone["user_code"], adm)
        assert info["via"] == "public" and info["ip"] == "192.0.2.11"
        path = "/v1/pairings/" + info["id"] + "/approve"
        assert front(path, adm, dict(name="Phone"), 422)["error"] == "held_required"
        front(path, adm, dict(name="Phone", held=True))
        # Clear only unanswered requests, leaving the approved phone and issued Mac intact.
        stale = front(start, body=dict(client_id=client), ip="192.0.2.11")
        front(start, body=dict(client_id=client), ip="192.0.2.11", status=429)
        clear_pending()
        assert collect(stale, client, 400)["error"] == "access_denied"
        reply = collect(phone, "sanguine-phone")
        assert reply["sanguine"]["role"] == "reader" and reply["sanguine"]["scopes"] == ["books", "sync"]
        for _ in range(5):
            front("/v1/pairings?code=NOPE", adm, status=404)
        front("/v1/pairings?code=NOPE", adm, ip="192.0.2.12", status=429)
        for device in (owner_reply, reply):
            library = device["sanguine"]["library"]
            assert library["origins"] == [origin] and library["pin"] == pin
        token = reply["access_token"]
        front("/v1/changes", token)
        front("/v1/devices", token, status=403)
        front("/v1/agents", token, status=403)
        assert all(d["last_seen_via"] == "public" for d in front("/v1/devices", adm)["devices"])
        front("/v1/devices/" + reply["sanguine"]["device_id"], adm, method="DELETE", status=204)
        front("/v1/books", token, status=401)
        front("/v1/devices/" + owner_reply["sanguine"]["device_id"], adm, method="DELETE", status=409)
    with serve():
        front("/v1/books", adm)
        front("/v1/books", token, status=401)
    print("private backend authentication, terminal owner selection, remote phone approval and revocation passed")


with tempfile.TemporaryDirectory() as tmp:
    work = pathlib.Path(tmp)
    data = work / "pairing"
    env = dict(SANGUINE_HOME=tmp, SANGUINE_DATA=str(data), SANGUINE_TOKEN=legacy)
    run("import", fixtures / "engine/bench/controlled/hiawatha.epub", fixtures / "prototypes/assets/books/moby.epub")
    # Pre-upgrade libraries and restores have only a generation, even after a fork.
    with contextlib.closing(sqlite3.connect(data / "library.db")) as db:
        old = db.execute("SELECT value FROM meta WHERE key='generation'").fetchone()[0]
        db.execute("DELETE FROM meta WHERE key='library_id'")
        db.commit()
    with serve():
        upgraded = request("/v1/changes", legacy)
        assert upgraded["libraryID"] == old
        request(f"/v1/changes?after={old}:1", legacy, status=410)
        request(f"/v1/libraries/{old}/operations", legacy, {}, 412)
    with serve():
        assert request("/v1/changes", legacy) == upgraded
        pairing()
        grants()
    env["SANGUINE_ADDR"] = "0.0.0.0"
    with serve():
        request("/oauth/device_authorization", body=dict(client_id=client), headers={"X-Forwarded-Proto": "https"}, status=403)
        request("/v1/agents", legacy, status=403)
        request("/v1/books", legacy)
    del env["SANGUINE_ADDR"], env["SANGUINE_TOKEN"]
    data = work / "recovery"
    env["SANGUINE_DATA"] = str(data)
    recovery()
    data = work / "private"
    env["SANGUINE_DATA"] = str(data)
    private_pairing()
