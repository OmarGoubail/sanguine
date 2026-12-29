# Pair devices

**A new reader shows a QR code. An owner's phone scans it, and the owner allows or denies the reader. The reader then holds its own token, which the owner can revoke at any time.** Nobody types a URL, a password or a key. The server sends no traffic through a public service.

This is a design. It changes no route and no credential today. The [server](../server/README.md) has one broad `SANGUINE_TOKEN`, a KOReader user and key, and no TLS. The interactive study is [`prototypes/studio/devices.html`](../prototypes/studio/devices.html). It simulates every scan and request, and it logs each message. Open it at `#pair`, or send it `{goal: 'pair'}` with `postMessage`, to start a pairing.

Agent access is a separate design: [agent access](agent-access.md). The two designs share a code format, token storage and one principal table (see [Agents stay separate](#agents-stay-separate)).

## Established standards only

| Need | Standard | Note |
| --- | --- | --- |
| A device without a keyboard asks. A person approves on another device. | OAuth 2.0 Device Authorization Grant, [RFC 8628](https://www.rfc-editor.org/rfc/rfc8628) | The reader starts the request. The code names a waiting request. The code is never a credential. |
| Code alphabet | RFC 8628 §6.1 | 8 letters from `BCDFGHJKLMNPQRSTVWXZ`, shown as `WDJB-MJHT`. Case and the hyphen do not matter. |
| Encrypted transport | TLS 1.3, [RFC 8446](https://www.rfc-editor.org/rfc/rfc8446) | Pairing refuses plain HTTP except on loopback. |
| Trust a self-signed server | SHA-256 of the certificate's SubjectPublicKeyInfo, the pin format of [RFC 7469](https://www.rfc-editor.org/rfc/rfc7469) | The pin travels in a QR code: an optical channel that an attacker on the network cannot change. A server behind a proxy with a public certificate uses normal certificate checks. The pin is then optional. |
| Find a library on the local network | mDNS [RFC 6762](https://www.rfc-editor.org/rfc/rfc6762) and DNS-SD [RFC 6763](https://www.rfc-editor.org/rfc/rfc6763), service `_sanguine._tcp` | Only a hint. The phone checks the pin. |
| A device revokes its own token | OAuth 2.0 Token Revocation, [RFC 7009](https://www.rfc-editor.org/rfc/rfc7009) | |
| Store tokens | SHA-256 of the token, compared in constant time | The server already has `same_secret`. |

There is no new cryptography: no password-authenticated key exchange, no custom signatures, no own key derivation.

## Roles

| Role | Holds | Can |
| --- | --- | --- |
| Server console | The terminal that runs `sanguine-server serve` | Print a one-time setup code that creates an owner. Console access is the root of trust. It already means full access to the data directory. |
| Owner device | A phone or desktop app with `role: owner` and an `sgd_` token | Approve, deny, rename and remove devices. Create agent grants. Use the whole library. |
| Reader device | An e-reader or app with `role: reader` and an `sgd_` token | Read and download books. Sync positions and highlights, if granted. Add books, if granted. Revoke its own token. |
| KOReader | Its existing KOSync user and key | KOSync routes only. Unchanged by this design. |
| Legacy token | `SANGUINE_TOKEN` | Counts as owner during migration. Remove it once each app is paired. |
| Agent | An `sga_` grant token | Only `/v1/agent/*`. See [agent access](agent-access.md). |

## Start a new server

1. `sanguine-server serve` starts with no owner. It prints a QR code and a setup code such as `KCVB-TQZM` on its terminal. It never writes them to the log file. The code works once, for 15 minutes. Five wrong codes lock it.
2. The phone scans the terminal. The QR holds the server's addresses, its pin and the setup code: `sanguine://setup?v=1&o=https://192.168.1.20:8443&o=https://books.example.org&pin=sha256:<43 chars>&code=KCVBTQZM`.
3. The phone sends `POST /oauth/device_authorization` with `client_id=sanguine-phone`. It sends `POST /v1/setup {setup_code, user_code}`. The server approves that request as owner and spends the setup code. The phone polls `POST /oauth/token` and gets its token.
4. The terminal prints `owner "Omar's iPhone" added`. The operator sees every owner that the code created.

**A phone without a camera** finds the library with mDNS. Discovery alone cannot prove its identity. Show the full TLS public key fingerprint in groups on the phone and server terminal. Require the owner to confirm the match before sending the setup code. Pin that key for the exchange and future connections. Stop on a mismatch. The demo uses a shortened example fingerprint.

**A lost owner phone:** another owner removes it. If no other owner exists, restart with `sanguine-server serve --add-owner`. The server prints a new setup code. The server refuses to remove the last owner (`409 last_owner`).

The setup code lives only in the server process. A restart replaces it.

## Find the library

The reader tries these steps in order. It stops at the first that works.

| Step | When | Result | Limit |
| --- | --- | --- | --- |
| 1. Saved addresses | The reader paired before | Sync. No pairing. | None |
| 2. mDNS browse, 3 seconds | Exactly one library answers | **Direct mode.** The reader asks that library for a code. | Works only inside one local network segment. Guest Wi-Fi, client isolation, many mesh systems, VLANs and office networks block it. A cloud or VPN-only library never answers. |
| 3. Phone handoff | No library or several libraries answer | **Handoff mode.** The phone tells the reader where the library is. | The phone must reach the reader directly: the same Wi-Fi without isolation, or the phone's hotspot. iOS needs the Local Network permission. Hotspot traffic often bypasses a VPN on the phone. |
| 4. Type a short name | The reader has a keyboard | Direct mode at that name, for example `books.example.org` | The name must resolve from the reader's network. The phone still checks the pin. |

**The reader must reach the library over some network path.** Sanguine runs no relay. Away from home, the library needs an address that answers there: a TLS proxy with a public name, or a VPN that the reader joins. Otherwise, pair at home. After pairing, the reader keeps every address it received and uses whichever answers. Captive portals must be cleared before pairing.

```
                 ┌──────────────┐  one answer   ┌──────────────┐
 reader start ──▶│ mDNS 3 s     │──────────────▶│ direct mode  │──▶ QR + code
                 └──────┬───────┘               └──────────────┘
                        │ none or several              ▲
                        ▼                              │ keyboard: type name
                 ┌──────────────┐  phone posts   ┌─────┴────────┐
                 │ handoff QR   │──────────────▶ │ reader asks  │──▶ code to phone
                 └──────────────┘  addresses+pin │ the library  │
                                                 └──────────────┘
```

## QR codes

| Mode | Payload | Secret? |
| --- | --- | --- |
| Direct | `sanguine://pair?v=1&o=<origin>&pin=sha256:<pin>&code=WDJBMJHT&r=192.168.1.44:47123&rpin=sha256:<reader pin>&n=<nonce>` | No durable secret. `code` lasts 10 minutes and needs an owner to approve. `n` is 128 random bits, single use, 5 minutes. |
| Handoff | `sanguine://pair?v=1&r=<reader address:port>&rpin=sha256:<reader pin>&n=<nonce>` | Same |
| Setup | `sanguine://setup?v=1&o=<origin>&pin=…&code=<setup code>` | The setup code is single use, 15 minutes, terminal only |

Both reader QR codes carry the handoff fields. So the phone can redirect a reader that found the wrong server. Keep each payload under 300 bytes. Draw at least 4 screen pixels per QR module, with error correction level M. Show the 8-letter code as text under the QR code.

The reader makes a new self-signed key for each handoff listener. It opens the listener only while it shows the QR code. The phone pins `rpin` from the QR code, so a network attacker cannot read or change the handoff.

## Message sequence

### Direct mode

```
Reader                          Server                         Phone (owner)
  │ mDNS _sanguine._tcp ───────▶ │                                │
  │ POST /oauth/device_authorization  (TLS, pin from mDNS hint)   │
  │   client_id, device_name, device_model                        │
  │ ◀── device_code, user_code, expires_in 600, interval 5 ───────│
  │ show QR (origin, pin, code, handoff fields)                   │
  │ POST /oauth/token every 5 s ─▶ 400 authorization_pending      │
  │                                │ ◀──── scan QR ─────────────── │
  │                                │   phone compares pin with its saved pin
  │                                │ ◀── GET /v1/pairings?code=… ─ │ (owner token)
  │                                │ ── name, model, network, age ▶│
  │                                │ ◀── POST …/approve {name, scopes} or …/deny
  │ POST /oauth/token ───────────▶ │                                │
  │ ◀── 200 access_token sgd_<device>_<secret>, library {name, origins, pin}
```

### Handoff mode

1. The reader opens its one-time TLS listener and shows the handoff QR code.
2. The phone scans it. It connects to `r` over TLS with `rpin` pinned. It sends `POST /pair/handoff {n, origins, pin}`.
3. The reader tries each origin with the pin. It sends `POST /oauth/device_authorization` to the first that answers.
4. The reader answers the phone with `{user_code}`, or with `502 {error: "library_unreachable", tried: [...]}`.
5. The phone opens the same review screen with that code. The reader shows the same code. The rest is direct mode.

If the pin does not match its saved pin, the phone shows **Don't pair with this server**. It offers to send the reader its own library through the handoff fields from the same scan.

## HTTP contract

| Route | Caller | Does |
| --- | --- | --- |
| `POST /oauth/device_authorization` | Anyone, rate limited | RFC 8628 request. `client_id` is `sanguine-reader`, `sanguine-phone` or `sanguine-desktop`. `device_name` and `device_model` are at most 64 bytes. `verification_uri` is `https://<host>/pair`, a static page that says "Open Sanguine on your phone". `403 setup_required` while no owner exists. |
| `POST /oauth/token` | The device | `grant_type=urn:ietf:params:oauth:grant-type:device_code`. RFC 8628 errors. Success returns `access_token`, `token_type: Bearer` and `sanguine: {device_id, name, scopes, library: {name, origins, pin}}`. No `expires_in`. No refresh token. |
| `GET /v1/pairings?code=` | Owner | The waiting request: id, user code, name, model, client, IP, `via` (`lan` or `public`), age, end time. `404` if none waits. `410` if it ended. |
| `POST /v1/pairings/{id}/approve` | Owner | `{name, scopes, held}`. A request with `via: public` needs `held: true`, otherwise `422`. |
| `POST /v1/pairings/{id}/deny` | Owner | Ends the request. The next poll gets `access_denied`. |
| `POST /v1/setup` | Anyone with the setup code | `{setup_code, user_code}`. Approves that request as owner. |
| `GET /v1/devices` | Owner | Devices with role, scopes, approver, last seen time and network |
| `PATCH /v1/devices/{id}` | Owner | `{name}` |
| `DELETE /v1/devices/{id}` | Owner | Revoke. Deletes the token hash in the same transaction. `409 last_owner` for the only owner. |
| `POST /oauth/revoke` | The device | RFC 7009 with its own token. Removes itself. |
| `POST /pair/handoff` | Phone, on the reader's listener | See handoff mode |

The server decides `via`: `lan` for a private source address that reached the server directly, `public` for anything that came through the proxy. The proxy must set the forwarded address. The server trusts that header only from the configured proxy address.

The token is `sgd_<device id>_<secret>`, with 32 random bytes of secret. The server keeps only its SHA-256. Every request looks up the hash and the device's `revoked_at`. So a revoke takes effect on the next request, with no token expiry to wait for.

## Data

| Table | Columns |
| --- | --- |
| `principals` (shared with agents) | `id`, `kind` (`device` or `agent`), `name`, `token_hash`, `created_at`, `revoked_at`, `revoked_by` |
| `devices` | `principal_id`, `client_id`, `model`, `role` (`owner` or `reader`), `scopes` (JSON), `approved_by`, `last_seen_at`, `last_seen_via` |
| `pairings` | `id`, `device_code_hash` (unique), `user_code`, `client_id`, `name`, `model`, `ip`, `via`, `created_at`, `expires_at`, `state` (`pending`, `approved`, `denied`, `issued`, `expired`), `decided_by`, `grant` (JSON), `issued_at` |

The server creates the device row when the reader collects its token. An approved request that nobody collects expires and leaves no device. A user code is unique among open requests. The server deletes ended pairings after 24 hours.

## Access boundaries

| Routes | Owner | Reader | Agent | KOReader key | Legacy token |
| --- | --- | --- | --- | --- | --- |
| `GET /v1/books*`, EPUB, cover | Yes | Yes | No | No | Yes |
| `GET /v1/changes`, `POST /v1/operations` | Yes | With `sync`. `deviceID` must be its own ID. | No | No | Yes |
| `POST /v1/imports` | Yes | With `import` | No | No | Yes |
| Edit, trash and restore books, collections, history, unmatched | Yes | No | No | No | Yes |
| `/v1/pairings*`, `/v1/devices*`, `/v1/agents*` | Yes | No (`403 owner_only`) | No | No | Yes |
| `POST /oauth/revoke` (own token) | Yes | Yes | No | No | No |
| `/v1/agent/*` | No | No | Its grant only | No | No |
| `/users/auth`, `/syncs/*` | No | No | No | Yes | No |

Readers can never approve or remove devices or manage agents. That holds even if a reader is granted every scope. An `sga_` token fails on `/oauth/*`, `/v1/pairings*` and `/v1/devices*`. An `sgd_` token fails on `/v1/agent/*`.

## Threats

| Threat | Defence | What remains |
| --- | --- | --- |
| A look-alike server answers mDNS | The phone compares the pin in the QR code with its saved pin and refuses. It can redirect the reader through the handoff. | Nothing for scanned pairings |
| Device-code phishing: someone sends the owner a code from their own device | Only the in-app scanner and code entry accept codes. The review screen shows the network, the IP and the age. Requests from the internet need "I am holding this reader". | An owner who ignores the warnings |
| An attacker reads or changes the handoff | TLS pinned to `rpin` from the QR code. The nonce is single use. | None found |
| Guessing a user code | Only an owner can look one up: 5 failures per owner device per 10 minutes. Codes last 10 minutes. 20^8 is about 2.6 × 10^10 codes. | None found |
| Flooding `device_authorization` | At most 5 open requests per server and 10 per IP per hour. `slow_down` on fast polling. | A flood can delay a real pairing for 10 minutes |
| Someone photographs the reader screen | The code needs an owner. The nonce is single use and lasts 5 minutes. | None |
| A stolen reader | The owner removes it. The next request gets `401`. | Books already downloaded stay readable. The server cannot wipe an offline device. |
| A token copied from a reader | Revoke it. `last_seen` shows its network. | No automatic theft detection, because there is no refresh rotation. That is a trade for a simpler server and an always-offline e-reader. |
| A reader writes as another device | The server rejects `deviceID` that is not the token's device (`403 device_mismatch`) | None |
| The setup code leaks | Terminal only, single use, 15 minutes. The terminal prints every new owner. | Someone who reads the terminal within 15 minutes |
| Typed setup without a camera | Compare the TLS fingerprint with the terminal before sending the code | The owner can overlook a mismatch. Prefer the scan. |
| An agent pretends to be a reader | The review shows the client and the network. A person must hold the device. Agent work uses its own grant path. | An owner who approves a device they do not hold |
| Lost owner phone | Another owner removes it, or `serve --add-owner` | None |

## Retry and offline

| Case | Rule |
| --- | --- |
| Polling | Every `interval` seconds, 5 by default. Add 5 seconds on `slow_down`. Back off up to 60 seconds after network errors. Stop at `expires_in`. |
| The token response is lost | Poll again with the same `device_code` within 120 seconds of issue. The server makes a new secret for the same device and replaces the hash. Only one secret is ever valid. After 120 seconds, `invalid_grant`: pair again. |
| The reader cancels | It stops polling. RFC 8628 has no cancel call. The request expires on the server. |
| Approve or deny twice | The same decision returns the same result. The other decision gets `409`. After the end time, `410`. |
| The handoff repeats | The first valid nonce wins. The same body gets the stored reply. Another body gets `409`. |
| A revoke repeats | `DELETE` returns `204` again |
| The reader is offline during pairing | Pairing needs a network. The reader explains this. A request approved while the reader is offline waits until it ends. |
| The reader is offline when revoked | Revocation applies at its next request. The phone says so. |
| Writes after a revoke | The reader keeps its outbox and shows how many changes did not reach the library. After a new pairing, it first resends unacknowledged operations unchanged. A known operation ID returns its receipt. On `403 device_mismatch`, the operation never committed. Only then does the reader ask the person, and send it again with the new device ID and a new operation ID. |

## Tests

Add these tests to `server_tests.blood` and `test/e2e.sh` when the routes exist.

1. Full direct pairing: device_authorization, pending, approve, token, `GET /v1/books` with the new token.
2. Deny gives `access_denied`. Expiry gives `expired_token`. A decision after expiry gives `410`.
3. A lost token response: a second poll within 120 seconds returns a new secret. The first secret then fails. A poll after 120 seconds fails.
4. Approve and deny races: two approvals with the same body give one device. Approve then deny gives `409`.
5. Scope boundaries: a reader token gets `403 owner_only` on every owner route. A reader with `sync` cannot write with another `deviceID`.
6. Revoke: the next request gets `401`. Revoking the last owner gets `409`. RFC 7009 self-revoke removes the device.
7. Limits: the sixth open request gets `429`. The sixth failed code lookup by one owner gets `429`. The sixth wrong setup code locks setup.
8. Setup: no owner gives `403 setup_required`. One setup code makes exactly one owner. A restart with `--add-owner` makes a new code.
9. `via`: a proxied request is `public` and needs `held: true`. A spoofed forwarded header from a non-proxy address is ignored.
10. Storage: the database holds no token, device code or setup code in plain text. A backup and restore keeps devices and drops open pairings.
11. Client tests, in the app repository: the phone refuses a pin mismatch. Handoff rejects a wrong `rpin` and a reused nonce. Discovery gives up after 3 seconds.
12. Prototype check: every flow in `devices.html` at 390 px and at desktop width.

## Agents stay separate

| Shared with [agent access](agent-access.md) | Different |
| --- | --- |
| 8-letter code format and alphabet. 10-minute codes. | Devices: the device asks and the owner approves. Agents: the owner creates the grant and gives the code to the agent. |
| Opaque tokens `<prefix>_<principal>_<secret>`, SHA-256 at rest, constant-time compare, revoke checked in the commit transaction | Prefixes `sgd_` and `sga_` |
| One `principals` table | Devices use `/oauth/*` and app routes. Agents use `/v1/agent/connect` and `/v1/agent/*`. |
| `403 owner_only` for every owner route | Agent grants expire after 30 days or less. Device tokens last until revoked. |

The Ink Devices screen links to Agents. It never lists agent grants. Embedded, it sends `parent.postMessage({ink: 'agents'}, '*')`. Standalone, it opens `agents.html`.

## Open decisions

- **Built-in TLS or a proxy only.** Pairing needs TLS on the local network too. The server package already grants `tls`. A self-signed key made at first run, plus the pin in the QR code, avoids a public certificate at home.
- **Default reader scopes.** The study gives `books` and `sync`. It leaves `import` off.
- **Per-device KOReader keys.** This design leaves the one KOSync key unchanged.
