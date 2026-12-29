# Sanguine on Callisto

This package runs the Sanguine server privately on Callisto, beside the old Reader service and separate from it. Tailnet devices reach it at `https://callisto.tail6e45bd.ts.net:9443`. Nothing listens publicly. It shares no files, volumes, network or credentials with `/opt/reader`, and it has no Calibre mounts.

```text
phone / Mac (tailnet, trusts the private CA once)
   │  TLS 1.3, CA-verified certificate and pinned P-256 key
   ▼
tailscale serve --tcp=9443 --proxy-protocol=2      (tailnet only, no Funnel)
   │  raw TCP + PROXY v2 header
   ▼
127.0.0.1:18443  caddy  ── terminates TLS, strips forwarding headers,
   │                       adds X-Sanguine-Proxy (secret) and X-Sanguine-Client-IP
   ▼  shared network namespace, never published
127.0.0.1:8080   sanguine-server serve (private HTTPS mode)
   │
/opt/sanguine/data/library-<time>
```

| Piece | Why |
| --- | --- |
| Raw TCP forwarding | Tailscale's HTTPS serve adds `X-Forwarded-*` headers and cannot add the proxy secret. Its certificate key also changes at every renewal, which would break the pin. |
| Caddy holds the key | The pin is the SHA-256 of Caddy's key. `renew-cert` reissues the certificate with the same key, so the pin does not change. |
| Private CA | A stock Mac or iPhone app accepts the certificate only through a trusted chain. Each device trusts `ca.pem` once. The CA's critical name constraint permits only `callisto.tail6e45bd.ts.net` and excludes its subdomains and every IPv4 and IPv6 address. Security tested this on macOS and the iPhone Simulator: the exact host is trusted; subdomains, other names, IP certificates and certificates with an extra name are refused. Keep `ca.key` root-only on Callisto. |
| External Host kept | A server image without private HTTPS mode refuses new routes with `tls_required`. It does not treat tailnet requests as local. |
| No HTTP bootstrap | Approve the first owner at the Callisto terminal with `approve-owner`. No setup code, token or `READER_*` credential is set. |

## Files on Callisto

| Path | Mode, owner | Holds |
| --- | --- | --- |
| `/opt/sanguine/deploy/` | root | This directory: `compose.yaml`, `Caddyfile`, `Dockerfile`, `sanguinectl` |
| `/opt/sanguine/sanguine.env` | 600 root | Image, active library, origin, pin. No secrets. |
| `/opt/sanguine/secrets/proxy-secret` | 600, uid 10001 | 64 hex characters shared by Caddy and the server |
| `/opt/sanguine/tls/key.pem`, `cert.pem` | 400 / 444, uid 10001 | TLS key and the server certificate (397 days, serverAuth, one DNS name) |
| `/opt/sanguine/ca/ca.key`, `ca.pem` | 400 root / 444 | Private CA (10 years, P-256). The key is never mounted into a container. |
| `/opt/sanguine/data/library-*` | 700, uid 10001 | One directory per library. A restore makes a new one. |
| `/opt/sanguine/backups/backup-*` | 700, uid 10001 | Verified backups from `sanguine-server backup` |

All three containers (net holder, server, Caddy) have a read-only root, drop all capabilities, run with `no-new-privileges` as uid 10001, and have memory and process limits. Caddy accepts TLS 1.3 only and request bodies up to the server's own limit (64 MiB + 64 KiB). It logs only startup and configuration messages. Request, proxy-error and access loggers are excluded, because they carry paths and headers.

## Build or rebuild

Run this after any change under `server/`, such as new sync code. Use a disposable machine or Callisto.

```sh
deploy/callisto/sanguinectl build /path/to/sanguine     # prints sanguine-server:<server tree id>
NO_CACHE=1 deploy/callisto/sanguinectl build /path/to/sanguine   # clean rebuild
```

The tag is the Git tree ID of `server/`, or a hash of its files when there are uncommitted changes. Pinned inputs: the Debian base image digest, Clang 19.1.7, the Blood 0.0.23 tarball SHA-256, `server/package.lock` and the Caddy image digest. The build log prints the binary's SHA-256. Copy an image to Callisto with `docker save IMAGE | ssh root@callisto docker load`.

## First start (needs approval: live change)

```sh
sanguinectl init https://callisto.tail6e45bd.ts.net:9443   # prints the pin
sanguinectl use sanguine-server:<id>
sanguinectl up                                   # waits for /healthz through the TLS front end
sanguinectl restore backup-<time>                # seed: the offline import's verified backup (see Seed)
sanguinectl expose                               # tailscale serve --tcp=9443 --proxy-protocol=2 (tailnet only)
sanguinectl link                                 # sanguine://library?v=1&o=<origin>&pin=sha256:<43>
```

Trust the CA once on each device before pairing:

| Device | Steps |
| --- | --- |
| Mac (Io) | Copy `ca.pem`. Check its SHA-256 fingerprint against `openssl x509 -in /opt/sanguine/ca/ca.pem -noout -fingerprint -sha256` on Callisto. Run `security add-trusted-cert -r trustRoot -p ssl -s callisto.tail6e45bd.ts.net ca.pem` as the user, in a logged-in desktop session (login keychain). macOS asks for the user's password; the command fails over SSH or without a session. This trusts the CA for SSL to that exact host only. |
| iPhone | Check the CA's SHA-256 fingerprint first, as for the Mac. AirDrop or mail `ca.pem`, install the profile in Settings, then turn on full trust in Settings → General → About → Certificate Trust Settings. Full trust is required. It applies to all apps on the phone, but the CA can only vouch for the exact host. |

To remove trust: on the Mac, run `security remove-trusted-cert ca.pem`, then delete the certificate from the login keychain in Keychain Access. On the iPhone, delete the profile in Settings → General → VPN & Device Management. Remove trust before retiring the server or when `ca.key` may have leaked. A device without trust cannot reach the library.

Open the link on the first Mac or phone. It starts pairing and shows a code. At Callisto, run `sanguinectl approve-owner`, enter the code, check the device name and type `yes`. The owner approves later devices in the app.

## Seed the first library

Seed from the offline EPUB-only import's verified backup, not by direct import. Do this before `expose` and before pairing.

1. Make a backup of the current (empty) library: `sanguinectl backup`.
2. Copy the offline backup to `/opt/sanguine/backups/backup-<time>/`. Set owner uid 10001 and mode 0700 on the folder.
3. Run `sanguinectl restore backup-<time>`. It verifies the manifest, restores with the current K2-aware image into a new library and serves it.
4. Compare the book count and digests with the import owner's list.

`sanguinectl import FILE.epub...` is for later, incremental additions. It stops the server, stages each file under a distinct name (`1.epub`, `2.epub`, …; the mapping prints to stderr), imports, removes the staged copies and starts the server again, also after a failure or interrupt. It accepts any letter case of `.epub`. Each book commits on its own. A damaged file fails alone, earlier books stay added, and the exit status is 1.

## Run

| Task | Command |
| --- | --- |
| Status, logs | `sanguinectl status`, `sanguinectl logs` |
| Restart | `sanguinectl restart`. Containers also restart after a crash or reboot. |
| Check files | `sanguinectl check` |
| Back up | `sanguinectl backup`. Runs while serving, then verifies the copy. Never copy `data/` by hand: a raw copy keeps live credentials. |
| Restore | `sanguinectl restore backup-<time>`. Verifies, restores with the current image into a new library, then serves it. The old library stays. |
| Upgrade | `sanguinectl upgrade sanguine-server:<new>`. Backs up with the running image, then starts the new one. |
| Roll back | `sanguinectl rollback`. Restores the pre-upgrade backup **with the current K2-aware image**, then serves it with the previous image. |
| Renew certificate | `sanguinectl renew-cert`. Same CA, same key, same pin. Devices do nothing. The certificate lasts 397 days. `up` warns 30 days before expiry. |
| Stop tailnet access | `sanguinectl unexpose` |

Only a new TLS key (a new `init`) changes the pin, and then every device must pair again. A new CA (after 10 years, or if `ca.key` leaks) needs each device to trust the new `ca.pem`. `up` refuses to start when the pin, key, certificate, CA or host name disagree.

Restore and rollback refuse an image whose restore does not rotate the sync generation.

**After any restore or rollback, every device and agent must pair again.** Restore revokes all credentials and rotates the sync generation. Approve a new owner with `approve-owner`, pair each device again and reissue agent grants. Clients rebuild from the start of `/v1/changes` and keep their outbox.

## Test

`test/fixture.sh OLD_IMAGE NEW_IMAGE` runs the whole package with synthetic EPUBs, a temporary root and a simulated tailnet client. It covers headers, pinning, hardening, pairing, restart, backup, restore and rollback. Run it as root on a throwaway machine, never on Callisto.
