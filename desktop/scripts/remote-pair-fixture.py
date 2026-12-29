"""TEST DOUBLE: a remote HTTPS library for pairing checks. Not a Sanguine server, and it holds no real data or token.

  python3 -I remote-pair-fixture.py DIR HOST
Models the planned private deployment: one configured HTTPS origin, a stable self-signed P-256 key, terminal-only
owner approval, and `local_only` refusals for setup and owner changes over the remote path.
DIR holds self.pem/self.key (self-signed for HOST) and self.pin; with trusted CA, also leaf.pem/leaf.key.
Every listener binds 127.0.0.1 (HOST must resolve there) and is written to DIR/ports.json. GOOD_PORT in the environment
fixes the port of `good`, so a library link with a real port (such as 9443) works.
  good       self.pem. Advertises https://HOST:<its port> and self.pin. Approves as owner after DIR/approve-<code> exists,
             or on the second poll when DIR/auto exists.
  badpin     self.pem. Advertises a pin of another key.
  badorigin  self.pem. Advertises https://other.HOST:<port>.
  trustedbad leaf.pem (when present). A chain macOS trusts that advertises self.pin, so the leaf differs from it.
The access token is a labeled test value. hits.log records the path and whether Authorization was present, never values.
Exits after 600 seconds.
"""
import http.server
import json
import pathlib
import ssl
import sys
import threading
import urllib.parse

d = pathlib.Path(sys.argv[1])
host = sys.argv[2]
pin = (d / "self.pin").read_text().strip()
other_pin = "sha256:" + "A" * 43
lock = threading.Lock()
polls = {}
TOKEN = "sgd_test-double-not-a-token"  # labeled test value, never a credential


def handler(name):
    class H(http.server.BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass

        def reply(self, code, obj):
            out = json.dumps(obj).encode()
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(out)))
            self.end_headers()
            self.wfile.write(out)

        def handle_one(self):
            n = int(self.headers.get("Content-Length") or 0)
            body = self.rfile.read(min(n, 65536)) if n else b""
            path = self.path.split("?")[0]
            with lock, open(d / "hits.log", "a") as f:
                f.write(json.dumps({"server": name, "path": path, "auth": "Authorization" in self.headers}) + "\n")
            port = self.server.server_address[1]
            origin = f"https://{host}:{port}"
            if path == "/oauth/device_authorization":
                return self.reply(200, {"device_code": f"dc-test-double-{name}", "user_code": "WDJBMJHT", "expires_in": 600,
                                        "interval": 1, "verification_uri": f"{origin}/pair"})
            if path == "/oauth/token":
                form = urllib.parse.parse_qs(body.decode())
                dc = form.get("device_code", [""])[0]
                with lock:
                    polls[dc] = polls.get(dc, 0) + 1
                    count = polls[dc]
                approved = (d / "approve-WDJBMJHT").exists() or ((d / "auto").exists() and count >= 2)
                if not approved:
                    return self.reply(400, {"error": "authorization_pending"})
                lib = {"name": "Test double library", "origins": [origin], "pin": pin}
                if name == "badpin":
                    lib["pin"] = other_pin
                if name == "badorigin":
                    lib["origins"] = [f"https://other.{host}:{port}"]
                return self.reply(200, {"access_token": TOKEN, "token_type": "Bearer",
                                        "sanguine": {"device_id": "test-double-device", "name": "Test double Mac", "role": "owner",
                                                     "scopes": ["books", "sync"], "library": lib}})
            if path == "/v1/setup":
                return self.reply(403, {"error": "local_only", "message": "Owner setup works only on the server terminal."})
            if path in ("/v1/devices", "/v1/agents"):
                return self.reply(200, {"devices": [], "agents": []})
            return self.reply(503, {"error": "test_double", "message": "This test double only pairs."})

        do_GET = do_POST = do_DELETE = do_PATCH = handle_one
    return H


def serve(name, cert, key, port=0):
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    ctx.load_cert_chain(d / cert, d / key)
    srv = http.server.ThreadingHTTPServer(("127.0.0.1", port), handler(name))
    srv.socket = ctx.wrap_socket(srv.socket, server_side=True)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return srv.server_address[1]


import os
ports = {n: serve(n, "self.pem", "self.key", int(os.environ.get("GOOD_PORT", "0")) if n == "good" else 0) for n in ("good", "badpin", "badorigin")}
if (d / "leaf.pem").exists():
    ports["trustedbad"] = serve("trustedbad", "leaf.pem", "leaf.key")
(d / "ports.json").write_text(json.dumps(ports))
threading.Event().wait(600)
