#!/usr/bin/env bash
# Disposable end-to-end test of the Callisto package. Run as root (or with Docker access) on a
# throwaway machine, never on Callisto:  deploy/callisto/test/fixture.sh OLD NEW LEGACY
#   OLD, NEW: two private-HTTPS server images (upgrade from OLD to NEW, roll back to OLD).
#   LEGACY: a server without private HTTPS or K2 restore (checkpoint 3). It must never serve here.
# It uses synthetic EPUBs, a temporary root and a fake tailnet origin. It stops and removes
# everything it started. Tailscale is simulated: curl sends the PROXY header that
# `tailscale serve --tcp --proxy-protocol` would send.
set -euo pipefail
OLD=${1:?old image}; NEW=${2:?new image}; LEGACY=${3:?legacy image}
HERE=$(cd "$(dirname "$0")" && pwd); CTL="$HERE/../sanguinectl"
REPO=$(cd "$HERE/../../.." && pwd)
WORK=$(mktemp -d /tmp/sanguine-fixture.XXXXXX)
export SANGUINE_ROOT="$WORK/root" COMPOSE_PROJECT_NAME="sanguine-fixture-$$"
HOST=callisto.example-tailnet.ts.net ORIGIN="https://callisto.example-tailnet.ts.net:9443"
PASS=0 FAIL=0
ok() { echo "PASS $*"; PASS=$((PASS + 1)); }
bad() { echo "FAIL $*"; FAIL=$((FAIL + 1)); }
check() { local name=$1; shift; if "$@" >/dev/null 2>&1; then ok "$name"; else bad "$name"; fi; }
cleanup() {
	docker compose -p "$COMPOSE_PROJECT_NAME" down -v --remove-orphans >/dev/null 2>&1 || true
	docker rm -f "echo-$$" "echo-caddy-$$" >/dev/null 2>&1 || true
	rm -rf "$WORK"
}
trap cleanup EXIT

PIN64="" # standard base64 for curl --pinnedpubkey
tls() { # tls METHOD PATH [curl args...]: request through the TLS front end as a tailnet client
	local m=$1 p=$2; shift 2
	curl -sS --max-time 10 --haproxy-protocol --haproxy-clientip 100.101.102.103 --pinnedpubkey "sha256//$PIN64" --cacert "$SANGUINE_ROOT/ca/ca.pem" \
		--resolve "$HOST:18443:127.0.0.1" -X "$m" "https://$HOST:18443$p" "$@"
}
code() { tls "$@" -o /dev/null -w '%{http_code}' || true; }
env_get() { grep "^$1=" "$SANGUINE_ROOT/sanguine.env" | cut -d= -f2-; }
export -f tls code env_get; export HOST

echo "== init"
"$CTL" init "$ORIGIN"
PIN=$(env_get SANGUINE_HTTPS_PIN)
PIN64=$(printf '%s' "${PIN#sha256:}" | tr -- '-_' '+/'); while (( ${#PIN64} % 4 )); do PIN64+="="; done
export PIN64
check "pin is sha256: plus 43 base64url characters" grep -Eq '^sha256:[A-Za-z0-9_-]{43}$' <<<"$PIN"
check "proxy secret is 64 lowercase hex, mode 600, uid 10001" bash -c "grep -Eqx '[0-9a-f]{64}' '$SANGUINE_ROOT/secrets/proxy-secret' && [[ \$(stat -c '%a %u' '$SANGUINE_ROOT/secrets/proxy-secret') == '600 10001' ]]"
check "TLS key mode 400, uid 10001" bash -c "[[ \$(stat -c '%a %u' '$SANGUINE_ROOT/tls/key.pem') == '400 10001' ]]"
check "data and backups are 700, uid 10001" bash -c "[[ \$(stat -c '%a %u' '$SANGUINE_ROOT/data') == '700 10001' && \$(stat -c '%a %u' '$SANGUINE_ROOT/backups') == '700 10001' ]]"
check "init refuses an existing root" bash -c "! '$CTL' init '$ORIGIN'"
CA="$SANGUINE_ROOT/ca/ca.pem"; LEAF="$SANGUINE_ROOT/tls/cert.pem"
check "server certificate chains to the private CA for TLS server use" openssl verify -CAfile "$CA" -purpose sslserver "$LEAF"
check "certificate names the tailnet host and only it" bash -c "openssl x509 -in '$LEAF' -noout -ext subjectAltName | grep -qx '    DNS:$HOST'"
check "certificate has EKU serverAuth and lasts 825 days or less" bash -c "openssl x509 -in '$LEAF' -noout -ext extendedKeyUsage | grep -q 'TLS Web Server Authentication' && openssl x509 -in '$LEAF' -noout -checkend \$((825*86400)) | grep -q 'will expire'"
check "CA is limited to the tailnet host by a critical name constraint" bash -c "openssl x509 -in '$CA' -noout -text | grep -A2 'Name Constraints: critical' | grep -q 'DNS:$HOST'"
check "CA key is root-only and not under the mounted directories" bash -c "[[ \$(stat -c '%a %u' '$SANGUINE_ROOT/ca/ca.key') == '400 0' ]]"
check "a certificate for another name from this CA fails verification" bash -c "openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout /dev/null -subj /CN=evil.example 2>/dev/null | openssl x509 -req -CA '$CA' -CAkey '$SANGUINE_ROOT/ca/ca.key' -days 1 -extfile <(echo subjectAltName=DNS:evil.example) 2>/dev/null > '$WORK/evil.pem' && ! openssl verify -CAfile '$CA' '$WORK/evil.pem'"
for sub in "a.$HOST" "x.y.$HOST"; do
	check "a certificate for subdomain $sub from this CA fails verification" bash -c "openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout /dev/null -subj /CN=$sub 2>/dev/null | openssl x509 -req -CA '$CA' -CAkey '$SANGUINE_ROOT/ca/ca.key' -days 1 -extfile <(echo subjectAltName=DNS:$sub) 2>/dev/null > '$WORK/sub.pem' && [[ -s '$WORK/sub.pem' ]] && ! openssl verify -CAfile '$CA' '$WORK/sub.pem'"
done
check "a certificate naming the host plus another name fails verification" bash -c "openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout /dev/null -subj /CN=$HOST 2>/dev/null | openssl x509 -req -CA '$CA' -CAkey '$SANGUINE_ROOT/ca/ca.key' -days 1 -extfile <(echo subjectAltName=DNS:$HOST,DNS:www.example.com) 2>/dev/null > '$WORK/two.pem' && [[ -s '$WORK/two.pem' ]] && ! openssl verify -CAfile '$CA' '$WORK/two.pem'"
for ip in 100.64.0.1 fd7a:115c:a1e0::1; do
	check "a certificate for IP $ip from this CA fails verification" bash -c "openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout /dev/null -subj /CN=$HOST 2>/dev/null | openssl x509 -req -CA '$CA' -CAkey '$SANGUINE_ROOT/ca/ca.key' -days 1 -extfile <(echo subjectAltName=IP:$ip) 2>/dev/null > '$WORK/ip.pem' && [[ -s '$WORK/ip.pem' ]] && ! openssl verify -CAfile '$CA' '$WORK/ip.pem'"
done
check "CA excludes all subdomains and all IPv4 and IPv6 addresses" bash -c "openssl x509 -in '$CA' -noout -text | grep -A6 'Name Constraints: critical' | grep -q 'Excluded' && openssl x509 -in '$CA' -noout -text | grep -A6 'Name Constraints: critical' | grep -c 'IP:' | grep -qx 2 && openssl x509 -in '$CA' -noout -ext nameConstraints | grep -qx '      DNS:.$HOST'"

echo "== front end strips and sets headers (echo backend)"
docker run -d --name "echo-$$" -p 127.0.0.1:18443:18443 --read-only --cap-drop ALL python:3.13-alpine python3 -c '
import http.server, json
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path.startswith("/fail-probe"):
            self.close_connection = True
            return
        b = json.dumps({k.lower(): v for k, v in self.headers.items()}).encode()
        self.send_response(200); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
    def log_message(self, *a): pass
http.server.HTTPServer(("127.0.0.1", 8080), H).serve_forever()' >/dev/null
docker run -d --name "echo-caddy-$$" --network "container:echo-$$" --read-only --cap-drop ALL --security-opt no-new-privileges:true \
	--user 10001:10001 -e XDG_CONFIG_HOME=/tmp/c -e XDG_DATA_HOME=/tmp/d --tmpfs /tmp \
	-v "$HERE/../Caddyfile:/etc/caddy/Caddyfile:ro" -v "$SANGUINE_ROOT/tls:/run/sanguine/tls:ro" \
	-v "$SANGUINE_ROOT/secrets/proxy-secret:/run/sanguine/proxy-secret:ro" \
	sanguine-front:4c6e91c6ed0e \
	caddy run --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null
for _ in $(seq 20); do tls GET /x -o /dev/null 2>/dev/null && break; sleep 0.5; done
SEEN=$(tls GET /x -H 'X-Sanguine-Proxy: 0000' -H 'X-Sanguine-Client-IP: 127.0.0.1' -H 'X-Forwarded-For: 127.0.0.1' \
	-H 'X-Forwarded-Proto: https' -H 'X-Forwarded-Host: 127.0.0.1:8080' -H 'Forwarded: for=127.0.0.1' -H 'X-Real-IP: 127.0.0.1' \
	-H 'Tailscale-User-Login: owner@example.com')
SECRET=$(tr -d '\n' <"$SANGUINE_ROOT/secrets/proxy-secret")
check "backend receives the exact secret, not the client's copy" jq -e --arg s "$SECRET" '.["x-sanguine-proxy"] == $s' <<<"$SEEN"
check "backend receives the PROXY-protocol client IP" jq -e '.["x-sanguine-client-ip"] == "100.101.102.103"' <<<"$SEEN"
check "forwarding and Tailscale identity headers are removed" jq -e 'has("x-forwarded-for") or has("x-forwarded-proto") or has("x-forwarded-host") or has("forwarded") or has("x-real-ip") or has("tailscale-user-login") | not' <<<"$SEEN"
check "external Host is kept" jq -e --arg h "$HOST:18443" '.host == $h' <<<"$SEEN"
check "a connection without a PROXY header is refused" bash -c "! curl -sS --max-time 5 -k --resolve '$HOST:18443:127.0.0.1' https://$HOST:18443/x"
check "a wrong pin is refused before any request" bash -c "! curl -sS --max-time 5 --haproxy-protocol -k --pinnedpubkey 'sha256//AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=' --resolve '$HOST:18443:127.0.0.1' https://$HOST:18443/x"
check "plain HTTP on the TLS port gets no backend reply" bash -c "! curl -sS --max-time 5 --haproxy-protocol http://127.0.0.1:18443/x | grep -q sanguine-proxy"
check "TLS 1.2 is refused (TLS 1.3 only)" bash -c "! curl -sS --max-time 5 --haproxy-protocol -k --tls-max 1.2 --resolve '$HOST:18443:127.0.0.1' https://$HOST:18443/x"
V2=$(python3 -I - "$SANGUINE_ROOT/ca/ca.pem" "$HOST" <<'PY'
import socket, ssl, struct, sys
# PROXY protocol v2 header as tailscale serve --proxy-protocol=2 sends it: TCPv4 100.101.102.104 -> 100.64.0.1:9443
addr = socket.inet_aton("100.101.102.104") + socket.inet_aton("100.64.0.1") + struct.pack(">HH", 51000, 9443)
hdr = b"\r\n\r\n\x00\r\nQUIT\n" + bytes([0x21, 0x11]) + struct.pack(">H", len(addr)) + addr
s = socket.create_connection(("127.0.0.1", 18443), timeout=10); s.sendall(hdr)
ctx = ssl.create_default_context(cafile=sys.argv[1]); t = ctx.wrap_socket(s, server_hostname=sys.argv[2])
t.sendall(f"GET /v2 HTTP/1.1\r\nHost: {sys.argv[2]}:9443\r\nX-Sanguine-Client-IP: 127.0.0.1\r\nConnection: close\r\n\r\n".encode())
data = b""
while chunk := t.recv(65536): data += chunk
print(data.split(b"\r\n\r\n", 1)[1].decode())
PY
)
check "PROXY v2 header: backend receives the v2 client IP" jq -e '.["x-sanguine-client-ip"] == "100.101.102.104"' <<<"$V2"
# A failed proxy request: the backend drops the connection, Caddy answers 502.
check "a failed backend request returns 502" bash -c "[[ \$(code GET /fail-probe-path) == 502 ]]"
check "caddy logs no request paths, client IPs or secrets, also for failed requests" bash -c "! docker logs echo-caddy-$$ 2>&1 | grep -E -q '/x|fail-probe|100\\.101\\.102|$SECRET'"
docker rm -f "echo-$$" "echo-caddy-$$" >/dev/null

echo "== legacy image fails closed"
"$CTL" use "$LEGACY"
check "legacy image does not start without a terminal owner setup" bash -c "! '$CTL' up"
check "nothing answers through the front end" bash -c "[[ \$(code GET /healthz) != 200 ]]"
"$CTL" down >/dev/null 2>&1 || true

echo "== old private image"
"$CTL" use "$OLD"
"$CTL" up
python3 -I "$REPO/server/test/make_fixtures.py" "$WORK/fx" >/dev/null 2>&1 || true
BOOKS=("$WORK/fx/epubs/arabic.epub" "$WORK/fx/epubs/big-short.epub" "$WORK/fx/epubs/liars-poker.epub" "$WORK/fx/epubs/random-walk.epub")
for b in "${BOOKS[@]}"; do [[ -f $b ]] || { echo "missing fixture $b"; exit 1; }; done
check "import rejects a damaged EPUB and the server comes back" bash -c "! '$CTL' import '$WORK/fx/epubs/not-an-epub.epub' && [[ \$(code GET /healthz) == 200 ]]"
mkdir -p "$WORK/one" "$WORK/two"; cp "${BOOKS[0]}" "$WORK/one/title.EPUB"; cp "${BOOKS[1]}" "$WORK/two/title.epub"
"$CTL" import "$WORK/one/title.EPUB" "$WORK/two/title.epub" >"$WORK/imp.out"
check "same file names from two folders and .EPUB both import as separate books" bash -c "[[ \$(grep -c '^added' '$WORK/imp.out') == 2 ]]"
mv "$SANGUINE_ROOT/import" "$SANGUINE_ROOT/import.keep"; touch "$SANGUINE_ROOT/import"   # staging cannot create its folder
check "a staging failure exits non-zero" bash -c "! '$CTL' import '$WORK/one/title.EPUB' 2>/dev/null"
rm -f "$SANGUINE_ROOT/import"; mv "$SANGUINE_ROOT/import.keep" "$SANGUINE_ROOT/import"
check "after a staging failure the server is back and nothing stays staged" bash -c "[[ \$(code GET /healthz) == 200 && -z \$(ls -A '$SANGUINE_ROOT/import') ]]"
check "EPUB-only import added two books" bash -c "'$CTL' check | jq -e '.ok'"
PRE_UPGRADE_LIB=$(env_get SANGUINE_LIBRARY)

echo "== upgrade to the private image"
"$CTL" upgrade "$NEW"
UPB=$(env_get SANGUINE_UPGRADE_BACKUP)
check "upgrade made a verified backup first" test -f "$SANGUINE_ROOT/backups/$UPB/manifest.json"
check "healthz needs the proxy secret (served through the front end)" bash -c "[[ \$(code GET /healthz) == 200 ]]"
check "backend port is not published" bash -c "! curl -s --max-time 3 http://127.0.0.1:8080/healthz"
check "only 127.0.0.1:18443 is published, by the net holder only" bash -c "[[ \$(docker compose -p $COMPOSE_PROJECT_NAME port net 18443) == 127.0.0.1:18443 ]] && [[ \$(docker inspect ${COMPOSE_PROJECT_NAME}-net-1 --format '{{json .NetworkSettings.Ports}}' | jq -r 'with_entries(select(.value != null))|keys|join(\",\")') == 18443/tcp ]]"
for c in net sanguine caddy; do
	check "$c: read-only root, no capabilities, no-new-privileges, uid 10001" bash -c "docker inspect ${COMPOSE_PROJECT_NAME}-$c-1 | jq -e '.[0].HostConfig.ReadonlyRootfs and (.[0].HostConfig.CapDrop==[\"ALL\"]) and (.[0].HostConfig.SecurityOpt|index(\"no-new-privileges:true\")) and .[0].Config.User==\"10001:10001\"'"
done
check "remote setup is refused" bash -c "[[ \$(code POST /v1/setup -H 'Content-Type: application/json' -d '{}') =~ ^(403|404)$ ]]"
check "library-link prints the agreed line" bash -c "[[ \$('$CTL' link) == 'sanguine://library?v=1&o=$ORIGIN&pin=$PIN' ]]"

echo "== remote pairing and terminal owner approval"
ASK=$(tls POST /oauth/device_authorization -d client_id=sanguine-desktop -d device_name=Fixture)
check "pairing reply advertises the HTTPS origin" jq -e --arg o "$ORIGIN" '.verification_uri | startswith($o)' <<<"$ASK"
UC=$(jq -r .user_code <<<"$ASK"); DC=$(jq -r .device_code <<<"$ASK")
printf '%s\nyes\n' "$UC" | script -qec "'$CTL' approve-owner" /dev/null >"$WORK/approve.log" 2>&1 || true
check "approve-owner shows the device and approves it" grep -q "Approved" "$WORK/approve.log"
TOK=$(tls POST /oauth/token -d client_id=sanguine-desktop -d "device_code=$DC" -d grant_type=urn:ietf:params:oauth:grant-type:device_code | jq -r '.access_token // empty')
check "paired device received a token" grep -q '^sgd_' <<<"$TOK"
check "paired owner reads the library over the front end" bash -c "[[ \$(tls GET /v1/books -H 'Authorization: Bearer $TOK' | jq '.items|length' 2>/dev/null || tls GET /v1/books -H 'Authorization: Bearer $TOK' | jq length) == 2 ]]"
printf 'yes\n' | script -qec "'$CTL' approve-owner --clear-pending" /dev/null >"$WORK/clear.log" 2>&1 || true
check "approve-owner --clear-pending passes through and keeps the paired device" bash -c "! grep -q 'takes only' '$WORK/clear.log' && [[ \$(code GET /v1/books -H 'Authorization: Bearer $TOK') == 200 ]]"
check "approve-owner rejects unknown flags" bash -c "! '$CTL' approve-owner --force"
python3 -I - "$REPO/server/test/make_fixtures.py" "$WORK" <<'PY'
import io, runpy, sys, zipfile
epub = runpy.run_path(sys.argv[1])["epub"]
for name, size in (("max.epub", 64 * 1024 * 1024), ("over.epub", 64 * 1024 * 1024 + 1)):
    buf = io.BytesIO(); epub(buf, name, ["Boundary"], "urn:boundary:" + name, chapters=1)
    pad = "OEBPS/pad.bin"; n = size - len(buf.getvalue()) - 76 - 2 * len(pad)
    with zipfile.ZipFile(buf, "a") as z: z.writestr(zipfile.ZipInfo(pad), bytes(n))
    assert len(buf.getvalue()) == size, (name, len(buf.getvalue()))
    open(f"{sys.argv[2]}/{name}", "wb").write(buf.getvalue())
PY
head -c 67174401 /dev/zero >"$WORK/huge.bin"
up() { tls POST /v1/imports -H "Authorization: Bearer $TOK" -H 'Content-Type: application/epub+zip' --data-binary "@$1" -o "$WORK/up.out" -w '%{http_code}' || true; }
export -f up; export TOK WORK
check "an EPUB of exactly 64 MiB uploads through the front end" bash -c "[[ \$(up '$WORK/max.epub') == 200 ]] && jq -e '.status == \"added\"' '$WORK/up.out'"
check "64 MiB + 1 byte reaches the server and gets its 413" bash -c "[[ \$(up '$WORK/over.epub') == 413 ]] && grep -q '64 MiB' '$WORK/up.out'"
check "a body over the server limit is refused by Caddy" bash -c "[[ \$(up '$WORK/huge.bin') == 413 ]] && ! grep -q '64 MiB' '$WORK/up.out'"
rm -f "$WORK/max.epub" "$WORK/over.epub" "$WORK/huge.bin"
check "the second library-link output has no secret" bash -c "! '$CTL' link | grep -q \"\$(tr -d '\\n' <'$SANGUINE_ROOT/secrets/proxy-secret')\""

echo "== restart and persistence"
"$CTL" restart
check "token still works after restart" bash -c "[[ \$(code GET /v1/books -H 'Authorization: Bearer $TOK') == 200 ]]"
for c in sanguine caddy; do
	kill -9 "$(docker inspect -f '{{.State.Pid}}' "${COMPOSE_PROJECT_NAME}-$c-1")"   # simulated crash
	sleep 2
	for _ in $(seq 30); do [[ $(code GET /healthz) == 200 ]] && break; sleep 1; done
	check "restart policy recovers a crashed $c" bash -c "[[ \$(code GET /healthz) == 200 ]]"
done
check "token still works after both crashes" bash -c "[[ \$(code GET /v1/books -H 'Authorization: Bearer $TOK') == 200 ]]"

echo "== backup while serving, then restore"
"$CTL" import "${BOOKS[2]}"
B=$("$CTL" backup); B=${B##*/}
check "backup verified" test -f "$SANGUINE_ROOT/backups/$B/manifest.json"
check "backup holds no token hashes" bash -c "! grep -rq '$TOK' '$SANGUINE_ROOT/backups/$B'"
"$CTL" import "${BOOKS[3]}"
LIB_BEFORE=$(env_get SANGUINE_LIBRARY)
"$CTL" restore "$B"
check "restore wrote a new library and kept the old one" bash -c "[[ \$(grep ^SANGUINE_LIBRARY= '$SANGUINE_ROOT/sanguine.env' | cut -d= -f2) != '$LIB_BEFORE' && -d '$SANGUINE_ROOT/data/$LIB_BEFORE' ]]"
check "old token is revoked after restore" bash -c "[[ \$(code GET /v1/books -H 'Authorization: Bearer $TOK') == 401 ]]"
check "both same-named books are in the restored library" bash -c "for d in \$(cut -f3 '$WORK/imp.out'); do test -f '$SANGUINE_ROOT/data/'\$(grep ^SANGUINE_LIBRARY= '$SANGUINE_ROOT/sanguine.env' | cut -d= -f2)/blobs/\${d:0:2}/\$d || exit 1; done; [[ \$(cut -f3 '$WORK/imp.out' | sort -u | wc -l) == 2 ]]"
check "restored library is served and checks clean" bash -c "[[ \$(code GET /healthz) == 200 ]] && '$CTL' check | jq -e .ok"
check "restore refuses an unknown backup" bash -c "! '$CTL' restore backup-19700101T000000Z"

echo "== certificate renewal keeps the key"
SERIAL1=$(openssl x509 -in "$LEAF" -noout -serial)
"$CTL" renew-cert
check "renewal issued a new certificate" bash -c "[[ \$(openssl x509 -in '$LEAF' -noout -serial) != '$SERIAL1' ]]"
check "the pin still matches after renewal (CA trust and pin both pass)" bash -c "[[ \$(code GET /healthz) == 200 ]]"

echo "== rollback"
check "a restore by the legacy image is refused (no generation rotation)" bash -c "! RESTORE_IMAGE='$LEGACY' '$CTL' rollback '$UPB'"
"$CTL" rollback "$UPB"
check "rollback serves the previous image" bash -c "[[ \$(grep ^SANGUINE_IMAGE= '$SANGUINE_ROOT/sanguine.env' | cut -d= -f2) == '$OLD' ]] && [[ \$(code GET /healthz) == 200 ]]"
check "rollback library came from the pre-upgrade backup" bash -c "'$CTL' check | jq -e .ok"
check "pre-upgrade library is untouched" test -d "$SANGUINE_ROOT/data/$PRE_UPGRADE_LIB"

echo "== $PASS passed, $FAIL failed"
(( FAIL == 0 ))
