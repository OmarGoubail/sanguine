"""Run `python3 /path/to/transport_test.py` from a private stage.sh ui/ directory.

Only the fixtures run in Python. The native Blood test uses the staged app's transport.
"""

import base64
import hashlib
import os
import socket
import ssl
import subprocess
import threading
import time
from contextlib import ExitStack
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from tempfile import TemporaryDirectory


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        assert self.path == "/v1/books/1/epub"
        self.send_response(200)
        self.send_header("Content-Length", "3145728")
        self.end_headers()
        for _ in range(12):
            time.sleep(1.8)
            self.wfile.write(bytes(262144))

    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"]))
        self.server.requests.append((self.path, self.headers.get("Authorization"), body))
        redirect = self.path == "/redirect"
        self.send_response(307 if redirect else 200)
        if redirect:
            self.send_header("Location", "/must-not-follow")
        data = self.path.encode()
        if self.path.endswith("/collections"):
            data = b'{"id":1,"name":"Travel","revision":1,"books":[],"trashed":false}'
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


class Server(HTTPServer):
    context = None
    rejected = 0
    accepted = 0

    def get_request(self):
        conn, addr = super().get_request()
        conn.settimeout(5)
        if self.context:
            try:
                conn = self.context.wrap_socket(conn, server_side=True)
            except OSError:
                self.rejected += 1
                raise
        self.accepted += 1
        return conn, addr


class IPv6Server(Server):
    address_family = socket.AF_INET6


def fixtures(root, stack):
    def openssl(*args):
        return subprocess.check_output(["openssl", *args], cwd=root)

    key = ["-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256", "-nodes"]
    openssl("req", "-x509", *key, "-subj", "/CN=Local CA", "-days", "1",
            "-keyout", "ca.key", "-out", "ca.pem", "-addext", "basicConstraints=critical,CA:TRUE")
    (root / "leaf.ext").write_text("basicConstraints=critical,CA:FALSE\n"
                                   "subjectAltName=IP:127.0.0.1\nextendedKeyUsage=serverAuth\n")
    servers = {}
    for name in ["trusted", "private", "clear", "ipv6"]:
        host = "[::1]" if name == "ipv6" else "127.0.0.1"
        server = IPv6Server(("::1", 0), Handler) if name == "ipv6" else Server((host, 0), Handler)
        stack.enter_context(server)
        servers[name] = server
        server.requests = []
        if name in ("trusted", "private"):
            openssl("req", "-new", *key, "-subj", "/CN=library", "-keyout", f"{name}.key", "-out", "leaf.csr")
            issuer = ["-CA", "ca.pem", "-CAkey", "ca.key"] if name == "trusted" else ["-signkey", "private.key"]
            openssl("x509", "-req", "-in", "leaf.csr", *issuer, "-days", "1", "-set_serial", "2",
                    "-extfile", "leaf.ext", "-out", f"{name}.pem")
            der = openssl("pkey", "-in", f"{name}.key", "-pubout", "-outform", "DER")
            pin = base64.urlsafe_b64encode(hashlib.sha256(der).digest()).decode().rstrip("=")
            (root / f"{name}.pin").write_text("sha256:" + pin)
            server.context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            server.context.load_cert_chain(root / f"{name}.pem", root / f"{name}.key")
        scheme = "https" if server.context else "http"
        if name == "clear":
            host = "localhost"
        (root / f"{name}.url").write_text(f"{scheme}://{host}:{server.server_port}")
        threading.Thread(target=server.serve_forever, daemon=True).start()
        stack.callback(server.shutdown)
    return servers


if __name__ == "__main__":
    with TemporaryDirectory() as tmp, ExitStack() as stack:
        servers = fixtures(Path(tmp), stack)
        test = Path("tools/ink/transport_tests.blood")
        with test.open("xb") as out:
            stack.callback(test.unlink)
            out.write(Path(__file__).with_name(test.name).read_bytes())
        env = dict(os.environ, TRANSPORT_FIXTURE=tmp, BLOOD_NO_VERDICT_CACHE="1")
        lib = str(Path("tools/ink/lib").resolve())
        env["LD_LIBRARY_PATH"] = os.pathsep.join(filter(None, [lib, env.get("LD_LIBRARY_PATH")]))
        subprocess.run(["blood", "test", "tools/ink", "-k", "transport: authenticate", "--engine", "native"],
                       env=env, check=True)
        collection = "/v1/libraries/11111111-1111-1111-1111-111111111111/collections"
        for name, paths, rejected in [("trusted", ["/trusted", "/redirect", collection], 2), ("private", ["/pinned"], 2),
                                      ("clear", ["/local", "/literal"], 0), ("ipv6", ["/ipv6"], 0)]:
            s = servers[name]
            print(name, s.accepted, "accepted,", s.rejected, "refused, requests:", [r[0] for r in s.requests])
            assert s.rejected == rejected and s.accepted == len(paths) + (name == "clear")
            assert s.requests == [(path, "Bearer fixture-token", b'{"name":"Travel"}' if path == collection else b"{}") for path in paths]
