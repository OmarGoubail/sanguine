"""TEST DOUBLE: loopback HTTPS endpoints for sanguine-access-check --tls. Not a Sanguine server.

  python3 -I access-fixture.py DIR
DIR holds ca.pem, leaf.pem/leaf.key (signed by ca, for 127.0.0.1 and localhost) and self.pem/self.key
(self-signed). Starts three listeners on 127.0.0.1 and writes DIR/ports.json:
  trusted   leaf.pem. /ok answers 200; /302/x, /307/x and /308/x redirect to `sink`.
  sink      leaf.pem. Records every hit in DIR/sink.log and answers 200.
  selfsigned  self.pem. /ok answers 200.
Every listener appends {"server","path","auth","token_in_body"} to DIR/hits.log. Booleans only, never values.
Exits after 120 seconds.
"""
import http.server
import json
import pathlib
import ssl
import sys
import threading

d = pathlib.Path(sys.argv[1])
lock = threading.Lock()


def handler(name, sink_port):
    class H(http.server.BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass

        def handle_one(self):
            n = int(self.headers.get("Content-Length") or 0)
            body = self.rfile.read(min(n, 65536)) if n else b""
            hit = {"server": name, "path": self.path.split("?")[0], "auth": "Authorization" in self.headers,
                   "token_in_body": b"token=" in body or b'"token"' in body}
            with lock:
                with open(d / "hits.log", "a") as f:
                    f.write(json.dumps(hit) + "\n")
                if name == "sink":
                    with open(d / "sink.log", "a") as f:
                        f.write(json.dumps(hit) + "\n")
            parts = self.path.split("/")
            if name == "trusted" and len(parts) > 2 and parts[1] in ("301", "302", "303", "307", "308"):
                self.send_response(int(parts[1]))
                self.send_header("Location", f"https://127.0.0.1:{sink_port}/hit")
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            if self.path.startswith("/big"):
                # A reply over the client's 8 MiB cap: declared up front, or streamed without a length.
                size = 9 << 20
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                if self.path.startswith("/big-declared"):
                    self.send_header("Content-Length", str(size))
                self.end_headers()
                try:
                    for _ in range(size // 65536):
                        self.wfile.write(b" " * 65536)
                except (BrokenPipeError, ConnectionResetError, ssl.SSLError):
                    pass
                self.close_connection = True
                return
            out = b'{"ok":true}'
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(out)))
            self.end_headers()
            self.wfile.write(out)

        do_GET = do_POST = do_DELETE = do_PATCH = handle_one
    return H


def serve(name, cert, key, sink_port=0):
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(d / cert, d / key)
    srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler(name, sink_port))
    srv.socket = ctx.wrap_socket(srv.socket, server_side=True)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return srv.server_address[1]


sink = serve("sink", "leaf.pem", "leaf.key")
ports = {"sink": sink, "trusted": serve("trusted", "leaf.pem", "leaf.key", sink), "selfsigned": serve("selfsigned", "self.pem", "self.key")}
(d / "ports.json").write_text(json.dumps(ports))
threading.Event().wait(120)
