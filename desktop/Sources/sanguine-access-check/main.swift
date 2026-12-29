import Foundation
import SanguineCore

// sanguine-access-check [--cert CERT.der PIN] [--tls FIXTURE_DIR] [--setup URL SETUP_CODE_FILE]
//                       [--server URL OWNER_TOKEN_FILE [--agents] [--sync] [--integrity] [--owner-rule]]
// --collections URL SETUP_CODE_FILE checks paired owner and reader collection rules on a fresh disposable server.
// --integrity runs the re-pair transfer cases with two real pairings; --owner-rule checks owner screens never use
// the legacy token once this Mac paired or disconnected.
// --setup makes this Mac the first owner of a fresh disposable server, with the setup code its terminal printed.
// --tls runs against scripts/access-fixture.py (a test double); use scripts/access-tls-check.sh to set it up.
// Offline checks of codes, QR payloads, pins and the private access file. With --server, pairs and removes
// devices on a disposable loopback library, using its legacy owner token. --agents also creates and revokes a grant.
// Prints one line per check. Never prints a token, a device code or a connect code.

setvbuf(stdout, nil, _IOLBF, 0)
let args = CommandLine.arguments
var failures = 0
var printed = ""

func say(_ s: String) { printed += s + "\n"; print(s) }
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    say("\(ok ? "PASS" : "FAIL")  \(name)\(detail.isEmpty ? "" : "  — \(detail)")")
    if !ok { failures += 1 }
}
func arg(after flag: String, _ n: Int = 1) -> String? {
    guard let i = args.firstIndex(of: flag), i + n < args.count else { return nil }
    return args[i + n]
}

// Codes: RFC 8628 alphabet, case and hyphen ignored.
check("code accepts lower case and a hyphen", UserCode.normalize("wdjb-mjht") == "WDJBMJHT")
check("code refuses vowels, digits and wrong length", UserCode.normalize("WDJB-MJHA") == nil && UserCode.normalize("WDJB-MJH1") == nil && UserCode.normalize("WDJBMJH") == nil)
check("code shows as XXXX-XXXX", UserCode.display("wdjbmjht") == "WDJB-MJHT")

// Addresses: HTTPS, or plain HTTP on loopback only.
check("bare name becomes HTTPS", LibraryOrigin.parse("books.example.org")?.absoluteString == "https://books.example.org")
check("path and query are dropped", LibraryOrigin.parse("https://nas.local:8443/x?y=1")?.absoluteString == "https://nas.local:8443")
check("plain HTTP on loopback is allowed", LibraryOrigin.parse("http://127.0.0.1:8090") != nil && LibraryOrigin.parse("http://localhost:1") != nil)
check("plain HTTP on the network is refused", LibraryOrigin.parse("http://192.168.1.20:8080") == nil && LibraryOrigin.parse("http://nas.local") == nil)
check("credentials in the address are refused", LibraryOrigin.parse("https://u:p@books.example.org") == nil)
for h in ["127.attacker.example", "127.0.0.1.nip.io", "localhost.evil", "127.1", "0127.0.0.1x", "128.0.0.1"] {
    check("plain HTTP refused for \(h)", LibraryOrigin.parse("http://\(h):8080") == nil && !LibraryOrigin.isLoopback(h))
}
for h in ["127.0.0.1", "127.255.255.254", "[::1]", "localhost"] {
    check("plain HTTP allowed for \(h)", LibraryOrigin.parse("http://\(h):8080") != nil)
}

// Pins: sha256 over SubjectPublicKeyInfo, base64url, 43 characters.
let zero = LibraryPin(spki: Data())
check("pin text is sha256: plus 43 characters", zero.text.hasPrefix("sha256:") && zero.text.count == 7 + 43, zero.text)
check("pin reads base64 and base64url alike", LibraryPin(zero.text) == zero && LibraryPin("sha256/" + zero.digest.base64EncodedString()) == zero)
check("short pin is refused", LibraryPin("sha256:abcd") == nil)

// Library links from the server operator: origin and pin, no secret.
let linkPin = LibraryPin(spki: Data("test-double-key".utf8))
let goodLink = "sanguine://library?v=1&o=https://callisto-test-double.tail0000.ts.net:9443&pin=\(linkPin.text)"
check("a library link gives its origin and pin", LibraryOrigin.link(goodLink).map { $0.origin.absoluteString == "https://callisto-test-double.tail0000.ts.net:9443" && $0.pin == linkPin } == true)
check("a pair link without a code works the same", LibraryOrigin.link("sanguine://pair?v=1&o=https%3A%2F%2Fbooks.example.org&pin=\(linkPin.text)")?.origin.absoluteString == "https://books.example.org")
check("a pair link with a code ignores the code", LibraryOrigin.link("sanguine://pair?v=1&o=https://books.example.org&pin=\(linkPin.text)&code=WDJBMJHT")?.pin == linkPin)
for (why, bad) in [("a setup link (it holds a setup code)", "sanguine://setup?v=1&o=https://books.example.org&pin=\(linkPin.text)&code=KCVBTQZM"),
                   ("a link without a pin", "sanguine://library?v=1&o=https://books.example.org"),
                   ("a link with two origins", "sanguine://library?v=1&o=https://a.example.org&o=https://b.example.org&pin=\(linkPin.text)"),
                   ("a link with two pins", "sanguine://library?v=1&o=https://books.example.org&pin=\(linkPin.text)&pin=\(zero.text)"),
                   ("a plain HTTP origin on the network", "sanguine://library?v=1&o=http://callisto.tail0000.ts.net&pin=\(linkPin.text)"),
                   ("another version", "sanguine://library?v=2&o=https://books.example.org&pin=\(linkPin.text)"),
                   ("a short pin", "sanguine://library?v=1&o=https://books.example.org&pin=sha256:abcd"),
                   ("an https link that is not sanguine:", "https://books.example.org/?v=1&o=https://books.example.org&pin=\(linkPin.text)")] {
    check("link refused: \(why)", LibraryOrigin.link(bad) == nil)
}
check("a typed address is not a link", LibraryOrigin.link("books.example.org") == nil)
for h in ["127.0.0.1", "localhost", "nas.local", "10.0.0.5", "172.16.0.1", "172.31.255.1", "192.168.1.20"] {
    check("first-use key allowed for \(h)", LibraryOrigin.allowsFirstUseKey(h))
}
for h in ["callisto.tail6e45bd.ts.net", "100.64.0.1", "100.127.1.1", "172.32.0.1", "192.169.0.1", "books.example.org", "8.8.8.8", "nas.local.evil.example"] {
    check("first-use key refused for \(h): it needs the link", !LibraryOrigin.allowsFirstUseKey(h))
}

// Waiting requests: only `lan` skips "I am holding this device". A labeled TEST DOUBLE transport answers lookups.
struct ViaDouble: AccessTransport {
    let via: String?
    func send(_ request: AccessRequest, to origin: URL) async throws -> AccessResponse {
        var o: [String: Any] = ["id": "test-double-pairing", "user_code": "WDJBMJHT", "device_name": "Test double", "client_id": "sanguine-phone", "ip": "192.0.2.1"]
        if let via { o["via"] = via }
        return AccessResponse(status: 200, body: try JSONSerialization.data(withJSONObject: o))
    }
}
for (via, internet) in [("lan", false), ("public", true), ("remote", true), (nil, true)] as [(String?, Bool)] {
    var got: Bool?
    runAsync { got = try? await AccessClient(origin: URL(string: "https://books.example.org")!, token: Secret("sgd_test-double-not-a-token"), transport: ViaDouble(via: via)).lookup(code: "WDJBMJHT").fromInternet }
    check("via \(via ?? "missing") \(internet ? "needs" : "does not need") the owner to hold the device", got == internet, "\(String(describing: got))")
}
if let path = arg(after: "--cert"), let expect = arg(after: "--cert", 2) {
    let der = (try? Data(contentsOf: URL(fileURLWithPath: path))) ?? Data()
    let got = LibraryPin.of(certificateDER: der)
    check("pin of a real certificate matches openssl", got != nil && got == LibraryPin(expect), "\(got?.text ?? "none") vs \(expect)")
    check("pin of a cut certificate is nil", LibraryPin.of(certificateDER: der.prefix(der.count / 2)) == nil)
}

// QR payload: direct mode, no secret, under 300 bytes.
let qr = PairingQR.payload(origin: URL(string: "https://192.168.1.20:8443")!, pin: zero, code: "wdjb-mjht")
let qrc = URLComponents(string: qr)
check("QR payload is sanguine://pair v=1 with origin, pin and code",
      qrc?.scheme == "sanguine" && qrc?.host == "pair" && qrc?.queryItems?.map(\.name) == ["v", "o", "pin", "code"]
      && qrc?.queryItems?.last?.value == "WDJBMJHT", qr)
check("QR payload is under 300 bytes", qr.utf8.count < 300, "\(qr.utf8.count) bytes")

// Secrets never print.
let secret = Secret("sgd_7f3a_abcdefghijklmnopqrstuvwxyz012345")
var dumped = ""
dump(secret, to: &dumped)
check("a token prints only its kind", "\(secret)" == "sgd_…" && String(reflecting: secret) == "sgd_…" && !dumped.contains("abcdefgh"), "\(secret)")

// Pairing is one-way across restarts: after a Mac first pairs, no crash, failed write or disconnect brings back the
// legacy token. Disposable folders; the device.json files are TEST DOUBLES with a fake token.
do {
    let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("access-oneway-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: base) }
    let fm = FileManager.default
    func folder(_ n: String) throws -> URL {
        let r = base.appendingPathComponent(n)
        try fm.createDirectory(at: r, withIntermediateDirectories: true)
        let tokenFile = r.appendingPathComponent("test-double-legacy-token")
        try Data("test-double-legacy".utf8).write(to: tokenFile)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tokenFile.path)
        try JSONSerialization.data(withJSONObject: ["url": "http://127.0.0.1:9", "tokenFile": tokenFile.path]).write(to: r.appendingPathComponent("server.json"))
        return r
    }
    let device = base.appendingPathComponent("device-source")
    try fm.createDirectory(at: device, withIntermediateDirectories: true)
    let json = #"{"deviceID":"test-double-device","libraryName":"Test","name":"Test Mac","origins":["http://127.0.0.1:9"],"pairedAt":"2026-12-29T00:00:00Z","role":"reader","scopes":["books","sync"],"token":"sgd_test-double-not-a-token"}"#
    try Data(json.utf8).write(to: PairedDevice.fileURL(root: device))
    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: PairedDevice.fileURL(root: device).path)
    guard let td = try PairedDevice.load(root: device) else { throw AccessError.notFound }
    let legacyOn = { (r: URL) in AccessClient.legacyAllowed(root: r) && ((try? ServerConfig.load(root: r)) ?? nil)?.isPaired == false }
    let syncOff = { (r: URL) in ((try? ServerConfig.load(root: r)) ?? nil) == nil }

    // Control: never paired. The legacy token is this Mac's credential.
    let never = try folder("never-paired")
    check("one-way control: a never-paired Mac uses the legacy token", legacyOn(never))

    // Pair, disconnect, restart: sync off, no legacy owner.
    let normal = try folder("disconnected")
    try td.save(root: normal)
    check("one-way: a paired Mac syncs with its pairing", ((try? ServerConfig.load(root: normal)) ?? nil)?.isPaired == true && !AccessClient.legacyAllowed(root: normal))
    try PairedDevice.forget(root: normal)
    check("one-way: after disconnect, sync is off and the legacy token is refused", syncOff(normal) && !AccessClient.legacyAllowed(root: normal))

    // Interrupted first pairing: the record is on disk, device.json is not. Fails closed until the Mac pairs.
    let halfPaired = try folder("interrupted-pairing")
    try td.save(root: halfPaired)
    try fm.removeItem(at: PairedDevice.fileURL(root: halfPaired))   // As if the crash hit before device.json landed.
    check("one-way: an interrupted first pairing refuses the legacy token", syncOff(halfPaired) && !AccessClient.legacyAllowed(root: halfPaired))

    // Interrupted disconnect: device.json is still there. Still paired, never legacy.
    let halfGone = try folder("interrupted-disconnect")
    try td.save(root: halfGone)
    check("one-way: an interrupted disconnect stays paired", ((try? ServerConfig.load(root: halfGone)) ?? nil)?.deviceID == "test-double-device" && !AccessClient.legacyAllowed(root: halfGone))

    // The record cannot be written when pairing: nothing is saved, pairing reports the error, the Mac stays never-paired.
    let noRecord = try folder("record-blocked")
    try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: noRecord.path)
    var threw = false, recordWhy = ""
    do { try td.save(root: noRecord) } catch { threw = true; recordWhy = "\(error)" }
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: noRecord.path)
    check("one-way: a failed record write saves no pairing and reports it", threw && !fm.fileExists(atPath: PairedDevice.fileURL(root: noRecord).path) && legacyOn(noRecord))
    // The message names the folder and the real failure, not a file mode the user cannot act on.
    check("one-way: the failure names the folder and the reason, not chmod 600",
          recordWhy.contains(noRecord.path) && recordWhy.contains("Permission denied") && !recordWhy.contains("chmod"), recordWhy)

    // A record that cannot be written at disconnect (here, a dangling link from an older install): device.json stays.
    let linked = try folder("dangling-link")
    try Data(json.utf8).write(to: PairedDevice.fileURL(root: linked))
    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: PairedDevice.fileURL(root: linked).path)
    try fm.createSymbolicLink(atPath: linked.appendingPathComponent("paired-before").path, withDestinationPath: "/nonexistent/test-double")
    try PairedDevice.forget(root: linked)
    check("one-way: a dangling link at the record still counts as paired", syncOff(linked) && !AccessClient.legacyAllowed(root: linked))

    // Security's ACL probe: deletes allowed, creating files denied, on a pairing from an earlier build (no record).
    // Disconnect must not lose the pairing without leaving the record.
    let acl = try folder("acl-deny-create")
    try Data(json.utf8).write(to: PairedDevice.fileURL(root: acl))
    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: PairedDevice.fileURL(root: acl).path)
    func chmod(_ args: [String]) throws {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/chmod"); p.arguments = args + [acl.path]
        try p.run(); p.waitUntilExit()
    }
    try chmod(["+a", "\(NSUserName()) deny add_file"])
    var aclThrew = false, aclWhy = ""
    do { try PairedDevice.forget(root: acl) } catch { aclThrew = true; aclWhy = "\(error)" }
    try chmod(["-N"])
    check("one-way: an ACL that denies creating files cannot make disconnect lose the pairing",
          aclThrew && fm.fileExists(atPath: PairedDevice.fileURL(root: acl).path) && !AccessClient.legacyAllowed(root: acl), "threw \(aclThrew)")
    check("one-way: the ACL failure names the folder, not chmod 600", aclWhy.contains(acl.path) && !aclWhy.contains("chmod"), aclWhy)
    // The same earlier-build pairing, loaded once by this build, gets its record before any disconnect.
    let upgraded = try folder("earlier-build")
    try Data(json.utf8).write(to: PairedDevice.fileURL(root: upgraded))
    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: PairedDevice.fileURL(root: upgraded).path)
    _ = try PairedDevice.load(root: upgraded)
    try fm.removeItem(at: PairedDevice.fileURL(root: upgraded))   // Then, say, a crash mid-disconnect.
    check("one-way: an earlier-build pairing gets its record on first load", syncOff(upgraded) && !AccessClient.legacyAllowed(root: upgraded))

    // Re-pair after a disconnect: the pairing wins, and a later disconnect is off again.
    try td.save(root: normal)
    check("one-way: re-pairing syncs with the new pairing", ((try? ServerConfig.load(root: normal)) ?? nil)?.isPaired == true)
    try PairedDevice.forget(root: normal)
    check("one-way: disconnecting again is off, not legacy", syncOff(normal) && !AccessClient.legacyAllowed(root: normal))

    // Security's probe state: previously paired, no device.json, no record. The app never produces it (the record is
    // written first and never removed), so it is the same as a never-paired folder. Every folder above kept its record.
    let all = ["disconnected", "interrupted-pairing", "interrupted-disconnect", "dangling-link", "earlier-build"].map { base.appendingPathComponent($0) }
    check("one-way: every folder that paired keeps its record", all.allSatisfy { PairedDevice.pairedBefore(root: $0) })
} catch { check("one-way checks ran", false, "\(error)") }

// TLS: redirects, pins and trust against the loopback fixture.
func runAsync(_ f: @escaping () async -> Void) {
    let sem = DispatchSemaphore(value: 0)
    Task { await f(); sem.signal() }
    sem.wait()
}

if let dir = arg(after: "--tls") {
    let base = URL(fileURLWithPath: dir)
    func read(_ n: String) -> String { ((try? String(contentsOf: base.appendingPathComponent(n), encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    let ports = (try? JSONSerialization.jsonObject(with: Data(contentsOf: base.appendingPathComponent("ports.json")))) as? [String: Int] ?? [:]
    let leaf = LibraryPin(read("leaf.pin")), selfPin = LibraryPin(read("self.pin")), other = LibraryPin(read("other.pin"))
    let trusted = FileManager.default.fileExists(atPath: base.appendingPathComponent("trusted").path)
    let trustedURL = URL(string: "https://127.0.0.1:\(ports["trusted"] ?? 0)")!, selfURL = URL(string: "https://127.0.0.1:\(ports["selfsigned"] ?? 0)")!
    check("fixture is up with three listeners and pins", ports.count == 3 && leaf != nil && selfPin != nil && other != nil)
    // A token-shaped test value. Not a credential anywhere.
    let fake = Secret("sgd_check_fixture-not-a-real-token-0000000000")

    func ok(_ origin: URL, _ pin: LibraryPin?, discovery: Bool = false, path: String = "ok") async -> (Bool, LibraryPin?, String) {
        do {
            let transport = discovery ? PinnedTransport(pin: nil, allowSelfSigned: true) : PinnedTransport(pin: pin)
            let r = try await transport.send(AccessRequest(method: "GET", path: path), to: origin)
            return (r.status == 200, r.selfSignedPin, "\(r.status)")
        } catch { return (false, nil, "\(error)") }
    }
    func syncOK(_ origin: URL, _ pin: LibraryPin?) async -> (Bool, String) {
        let c = URLSessionConfiguration.ephemeral
        let session = URLSession(configuration: c, delegate: PinnedSessionDelegate(pin: pin), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (_, resp) = try await session.data(from: origin.appendingPathComponent("ok"))
            return ((resp as? HTTPURLResponse)?.statusCode == 200, "\((resp as? HTTPURLResponse)?.statusCode ?? 0)")
        } catch { return (false, (error as? URLError).map { "URLError \($0.code.rawValue)" } ?? "\(error)") }
    }

    runAsync {
        // 1. Redirects: refused for GET and for a POST that carries a token, with and without a body.
        for code in [302, 307, 308] {
            let t = PinnedTransport(pin: leaf)
            var r = AccessRequest(method: "POST", path: "\(code)/oauth/revoke")
            r.form = [("token", "sgd_check_fixture-not-a-real-token-0000000000"), ("client_id", "sanguine-desktop")]
            r.token = fake
            do { _ = try await t.send(r, to: trustedURL); check("\(code) on a POST with a token is an error", false) }
            catch { check("\(code) on a POST with a token is an error", error as? AccessError == .redirected, "\(error)") }
            do { _ = try await t.send(AccessRequest(method: "GET", path: "\(code)/v1/devices", token: fake), to: trustedURL); check("\(code) on a GET is an error", false) }
            catch { check("\(code) on a GET is an error", error as? AccessError == .redirected) }
        }
        do {
            _ = try await AccessClient(origin: trustedURL, token: fake, transport: PinnedTransport(pin: leaf)).send("GET", "302/v1/books")
            check("owner send refuses a redirect", false)
        } catch { check("owner send refuses a redirect", error as? AccessError == .redirected) }
        // Replies over 8 MiB stop the read, whether the length is declared or not.
        for path in ["big-declared/v1/devices", "big-streamed/v1/devices"] {
            do { _ = try await PinnedTransport(pin: leaf).send(AccessRequest(method: "GET", path: path, token: fake), to: trustedURL); check("\(path.prefix(12)) reply over 8 MiB is refused", false) }
            catch { check("\(path.prefix(12)) reply over 8 MiB is refused", error as? AccessError == .replyTooLarge, "\(error)") }
        }
        let sink = (try? String(contentsOf: base.appendingPathComponent("sink.log"), encoding: .utf8)) ?? ""
        check("the redirect target got no request", sink.isEmpty, "\(sink.split(separator: "\n").count) hits")
        let hits = ((try? String(contentsOf: base.appendingPathComponent("hits.log"), encoding: .utf8)) ?? "").split(separator: "\n")
            .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        let leaked = hits.filter { ($0["auth"] as? Bool == true || $0["token_in_body"] as? Bool == true) && $0["server"] as? String != "trusted" }
        check("Authorization and token bodies reached only the first endpoint", !hits.isEmpty && leaked.isEmpty, "\(hits.count) hits, \(leaked.count) elsewhere")

        // 2. Pins on a chain the system trusts.
        var (good, seen, why) = await ok(trustedURL, other)
        check("trusted chain with a different saved pin fails", !good, why)
        (good, seen, why) = await ok(trustedURL, leaf)
        check("trusted chain with its own saved pin works", good, why)
        let (sGood, sWhy) = await syncOK(trustedURL, other)
        check("sync: trusted chain with a different saved pin fails", !sGood, sWhy)
        if trusted {
            (good, seen, why) = await ok(trustedURL, nil)
            check("trusted chain without a pin uses system trust", good && seen == nil, why)
            let (g2, w2) = await syncOK(trustedURL, nil)
            check("sync: trusted chain without a pin uses system trust", g2, w2)
        } else {
            say("UNEXECUTED  trusted chain without a pin (the CA could not be trusted without a prompt)")
        }

        // 3. A self-signed library.
        (good, seen, why) = await ok(selfURL, nil)
        check("access refuses an unpinned self-signed key by default", !good, why)
        (good, seen, why) = await ok(selfURL, nil, discovery: true)
        check("first contact with a self-signed key reports its pin", good && seen == selfPin, seen?.text ?? why)
        (good, _, why) = await ok(selfURL, selfPin)
        check("self-signed key with its saved pin works", good, why)
        (good, _, why) = await ok(selfURL, other)
        check("self-signed key with a different saved pin fails", !good, why)
        let (n1, w1) = await syncOK(selfURL, nil)
        check("sync refuses an unpinned self-signed key", !n1, w1)
        let (n2, w2) = await syncOK(selfURL, selfPin)
        check("sync accepts the pinned self-signed key", n2, w2)
    }
}

// First-owner setup against a fresh disposable server with no owner. The setup code is read from a private file and never printed.
// Remote HTTPS pairing against scripts/remote-pair-fixture.py, a TEST DOUBLE of the planned private deployment:
// a configured origin, a stable self-signed key named by the operator's library link, and terminal-only owner setup.
//   --remote DIR HOST OTHERHOST   HOST is a .ts.net name and OTHERHOST a public-looking name; both resolve to 127.0.0.1.
if let dir = arg(after: "--remote"), let host = arg(after: "--remote", 2), let otherHost = arg(after: "--remote", 3) {
    let d = URL(fileURLWithPath: dir)
    let ports = (try? JSONSerialization.jsonObject(with: Data(contentsOf: d.appendingPathComponent("ports.json")))) as? [String: Int] ?? [:]
    let pinText = (try? String(contentsOf: d.appendingPathComponent("self.pin"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard let selfPin = LibraryPin(pinText), let good = ports["good"] else { say("FAIL  remote fixture is not running"); exit(1) }
    func url(_ h: String, _ name: String) -> URL { URL(string: "https://\(h):\(ports[name] ?? 0)")! }
    func link(_ h: String, _ name: String, _ p: LibraryPin) -> String { "sanguine://library?v=1&o=\(url(h, name).absoluteString)&pin=\(p.text)" }
    /// Pairs the way AccessModel does: a link pins from the first request; a typed address discovers only when local.
    func pair(_ text: String) async -> Result<PairedDevice, Error> {
        do {
            let client: AccessClient, start: PairingStart
            if let l = LibraryOrigin.link(text) {
                client = AccessClient(origin: l.origin, token: nil, transport: PinnedTransport(pin: l.pin), linkPin: l.pin)
                start = try await client.requestCode(name: "Test double Mac", model: "test-double")
                guard start.pinFromLink, start.pin == l.pin, start.qr.contains(l.pin.text) else { throw AccessError.server(0, "start does not carry the link pin") }
            } else {
                guard let o = LibraryOrigin.parse(text) else { throw AccessError.badAddress }
                let local = LibraryOrigin.allowsFirstUseKey(o.host ?? "")
                let found = try await AccessClient(origin: o, token: nil, transport: PinnedTransport(pin: nil, allowSelfSigned: local)).requestCode(name: "Test double Mac", model: "test-double")
                client = AccessClient(origin: o, token: nil, transport: PinnedTransport(pin: found.pin))
                start = found
            }
            for _ in 0..<6 {
                if case .paired(let p) = try await client.poll(start) { return .success(p) }
                try await Task.sleep(nanoseconds: 1_100_000_000)
            }
            throw AccessError.ended
        } catch { return .failure(error) }
    }
    func failed(_ r: Result<PairedDevice, Error>, _ match: (AccessError) -> Bool) -> (Bool, String) {
        switch r {
        case .success: return (false, "paired")
        case .failure(let e): return ((e as? AccessError).map(match) ?? false, "\(e)")
        }
    }
    FileManager.default.createFile(atPath: d.appendingPathComponent("auto").path, contents: nil)
    runAsync {
        // 1. The operator's link: pinned from the first request, owner after terminal approval.
        let r = await pair(link(host, "good", selfPin))
        if case .success(let p) = r {
            check("remote: a library link pairs with the self-signed P-256 key it names", p.pin == selfPin && p.origins.first == url(host, "good") && p.origins.count == 1, "\(p.origins)")
            check("remote: terminal approval makes this Mac an owner with sync", p.isOwner && p.scopes.contains("sync"))
            check("remote: the saved pairing syncs with the link's origin and pin", ((try? ServerConfig.paired(p)).map { $0.url == url(host, "good") && $0.pin == selfPin && $0.isPaired }) == true)
            check("remote: the token prints only its kind", "\(p)".contains("sgd_…") && !"\(p)".contains("not-a-token"))
        } else { check("remote: a library link pairs with the self-signed P-256 key it names", false, "\(r)") }

        // 2. Owner setup is local only on the remote path.
        do {
            let c = AccessClient(origin: url(host, "good"), token: nil, transport: PinnedTransport(pin: selfPin), linkPin: selfPin)
            let start = try await c.requestCode(name: "Test double Mac", model: "test-double")
            do { try await c.setup(code: "KCVBTQZM", for: start); check("remote: setup over the remote path says local only", false, "accepted") }
            catch { check("remote: setup over the remote path says local only", (error as? AccessError) == .localOnly, "\(error)") }
        } catch { check("remote: setup over the remote path says local only", false, "\(error)") }

        // 3. Refusals. Nothing is saved in any of them.
        let wrong = LibraryPin(spki: Data("test-double-other-key".utf8))
        var (ok, why) = failed(await pair(link(host, "good", wrong))) { if case .keyMismatch = $0 { return true }; return false }
        check("remote: a link with another key is refused before any request is sent", ok, why)
        (ok, why) = failed(await pair(link(host, "badpin", selfPin))) { $0 == .pinChanged }
        check("remote: a library that names another key than the link is refused", ok, why)
        (ok, why) = failed(await pair(link(host, "badorigin", selfPin))) { if case .originMismatch = $0 { return true }; return false }
        check("remote: a library that does not list the link's origin is refused", ok, why)
        (ok, why) = failed(await pair(url(otherHost, "good").absoluteString)) { $0 == .untrustedKey }
        check("remote: a typed public address with a self-signed key needs the link", ok, why)
        (ok, why) = failed(await pair(url(host, "good").absoluteString)) { $0 == .untrustedKey }
        check("remote: a typed .ts.net address with a self-signed key needs the link too", ok, why)
        if let port = ports["trustedbad"] {
            let trusted = URL(string: "https://\(host):\(port)")!.absoluteString
            (ok, why) = failed(await pair(trusted)) { if case .keyMismatch = $0 { return true }; return false }
            check("remote: a trusted chain whose leaf differs from the named key is refused at pairing", ok, why)
        } else { say("UNEXECUTED  remote: trusted chain with a different named key (no CA trust: needs passwordless sudo)") }
    }
    try? FileManager.default.removeItem(at: d.appendingPathComponent("auto"))
    let hits = (try? String(contentsOf: d.appendingPathComponent("hits.log"), encoding: .utf8)) ?? ""
    check("remote: no pairing request carried a token", !hits.isEmpty && !hits.contains("\"auth\": true"))
    say(failures == 0 ? "ok: remote checks passed" : "FAILED: \(failures)")
    exit(failures == 0 ? 0 : 1)
}

if let urlText = arg(after: "--setup"), let codeFile = arg(after: "--setup", 2), let origin = LibraryOrigin.parse(urlText) {
    runAsync {
        do {
            let offlineOutput = printed.count
            let setupCode = (try? String(contentsOfFile: codeFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let mac = AccessClient(origin: origin, token: nil, transport: PinnedTransport(pin: nil))
            let start = try await mac.requestCode(name: "Setup Mac", model: "check")
            check("setup: a request starts without a token", start.pin == nil, "plain HTTP on loopback, no pin")
            let wrong = UserCode.normalize(setupCode) == "KCVBTQZM" ? "WDJB-MJHT" : "KCVB-TQZM"
            do { try await mac.setup(code: wrong, for: start); check("setup: a wrong setup code is refused", false) }
            catch { check("setup: a wrong setup code is refused", (error as? AccessError) == .badSetupCode, "\(error)") }
            try await mac.setup(code: setupCode, for: start)
            check("setup: the server's setup code approves this Mac", true)
            var result = PollResult.pending
            for _ in 0..<8 where result == .pending {
                try await Task.sleep(nanoseconds: UInt64(start.interval) * 1_000_000_000)
                result = try await mac.poll(start)
            }
            guard case .paired(let device) = result else { check("setup: this Mac becomes an owner", false, "\(result)"); return }
            check("setup: this Mac becomes an owner", device.role == "owner", "\(device.role) \(device.scopes)")
            let me = AccessClient(device: device, transport: PinnedTransport(pin: nil))
            let list = try await me.devices()
            check("setup: the new owner lists itself with its own token", list.contains { $0.id == device.deviceID }, "\(list.count) device(s)")
            let again = try await mac.requestCode(name: "Second Setup", model: "check")
            do { try await mac.setup(code: setupCode, for: again); check("setup: the setup code works once", false) }
            catch { check("setup: the setup code works once", (error as? AccessError) == .setupClosed, "\(error)") }
            let shown = String(printed.dropFirst(offlineOutput))
            check("setup: output holds no token or setup code", !shown.contains("sgd_")
                  && (UserCode.normalize(setupCode).map { !shown.contains($0) && !shown.contains(UserCode.display($0)) } ?? true))
        } catch { check("setup checks ran", false, "\(error)") }
    }
    say(failures == 0 ? "ok: setup checks passed" : "\(failures) failed")
    exit(failures == 0 ? 0 : 1)
}

// Paired collections against a disposable server with books and no owner yet. The setup code makes this Mac's
// first pairing an owner. A TEST DOUBLE legacy server.json with a fake token sits beside each pairing.
if let urlText = arg(after: "--collections"), let codeFile = arg(after: "--collections", 2), let origin = LibraryOrigin.parse(urlText) {
    runAsync {
        do {
            let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("access-collections-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: base) }
            func home(_ name: String) throws -> URL {
                let r = base.appendingPathComponent(name)
                try FileManager.default.createDirectory(at: r, withIntermediateDirectories: true)
                let fake = r.appendingPathComponent("test-double-legacy-token")
                try Data("test-double-not-a-token".utf8).write(to: fake)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fake.path)
                try JSONSerialization.data(withJSONObject: ["url": origin.absoluteString, "tokenFile": fake.path]).write(to: r.appendingPathComponent("server.json"))
                return r
            }
            let setupCode = (try? String(contentsOfFile: codeFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let mac = AccessClient(origin: origin, token: nil, transport: PinnedTransport(pin: nil))
            let start = try await mac.requestCode(name: "Collections Owner", model: "check")
            try await mac.setup(code: setupCode, for: start)
            var result = PollResult.pending
            for _ in 0..<8 where result == .pending {
                try await Task.sleep(nanoseconds: UInt64(start.interval) * 1_000_000_000)
                result = try await mac.poll(start)
            }
            guard case .paired(let ownerDevice) = result, ownerDevice.role == "owner" else { check("collections: setup made an owner", false, "\(result)"); return }
            let ownerHome = try home("owner")
            try ownerDevice.save(root: ownerHome)
            guard let ownerConfig = try ServerConfig.load(root: ownerHome), ownerConfig.isPaired else { check("collections: owner sync uses its pairing", false); return }
            let ownerSync = SyncClient(config: ownerConfig, root: ownerHome)
            try await ownerSync.refreshCatalog()
            _ = try await ownerSync.pull()
            let books = ownerSync.snapshot().books.values.sorted { $0.id < $1.id }
            check("collections: the paired owner may edit on loopback", ownerSync.collectionsEditable && !ownerSync.collectionsRestricted, "\(books.count) books")
            guard let book = books.first else { check("collections: library has a book", false); return }
            let name = "Check shelf \(UUID().uuidString.prefix(6))"
            let made = try await ownerSync.createCollection(name: name)
            let added = try await ownerSync.setMembership(collectionID: made.id, bookID: book.id, member: true)
            check("collections: owner creates a collection and adds a book", added.books.contains(book.id))
            let removed = try await ownerSync.setMembership(collectionID: made.id, bookID: book.id, member: false)
            check("collections: owner removes the book; the book stays in the library", !removed.books.contains(book.id))
            let (_, raw) = try await AccessClient(device: ownerDevice).send("GET", "v1/books")
            check("collections: the server still lists the book", String(data: raw, encoding: .utf8)?.contains(book.digest) == true)

            // A reader the paired owner approves: browses collections, cannot edit them, still syncs reading.
            let readerMac = AccessClient(origin: origin, token: nil, transport: PinnedTransport(pin: nil))
            let rs = try await readerMac.requestCode(name: "Collections Reader", model: "check")
            let ownerAccess = AccessClient(device: ownerDevice)
            let waiting = try await ownerAccess.lookup(code: rs.userCode)
            try await ownerAccess.approve(waiting, name: "Collections Reader", scopes: [.sync], held: false)
            var rr = PollResult.pending
            for _ in 0..<8 where rr == .pending {
                try await Task.sleep(nanoseconds: UInt64(rs.interval) * 1_000_000_000)
                rr = try await readerMac.poll(rs)
            }
            guard case .paired(let reader) = rr else { check("collections: owner approved a reader", false, "\(rr)"); return }
            let readerHome = try home("reader")
            try reader.save(root: readerHome)
            let readerSync = SyncClient(config: try ServerConfig.load(root: readerHome)!, root: readerHome)
            try await readerSync.refreshCatalog()
            _ = try await readerSync.pull()
            check("collections: a paired reader is restricted", readerSync.collectionsRestricted && !readerSync.collectionsEditable)
            do { _ = try await readerSync.createCollection(name: "Reader shelf"); check("collections: a reader cannot create", false) }
            catch { check("collections: a reader cannot create", "\(error)" == "\(SyncError.collectionRestricted)", "\(error)") }
            do { _ = try await readerSync.setMembership(collectionID: made.id, bookID: book.id, member: true); check("collections: a reader cannot change membership", false) }
            catch {
                // A restricted reader holds no collection list, so the client refuses before any request.
                let refused = ["\(SyncError.collectionRestricted)", "\(SyncError.collectionChanged)"].contains("\(error)")
                try await ownerSync.refreshCatalog()
                let unchanged = ownerSync.snapshot().collections.first { $0.id == made.id }.map { !$0.books.contains(book.id) } ?? false
                check("collections: a reader cannot change membership", refused && unchanged, "\(error)")
            }
            let rbook = readerSync.snapshot().books.values.first { $0.digest == book.digest }
            if let rbook {
                try readerSync.choose(rbook, progress: "sanguine:1:2:42:" + String(repeating: "d", count: 64), percentage: 0.42)
                try await readerSync.push()
            }
            check("collections: the reader still syncs reading", rbook != nil && readerSync.snapshot().queued.isEmpty && readerSync.snapshot().inflight.isEmpty)

            // Revocation: the owner removes the reader. Nothing falls back to the legacy server.json.
            try await ownerAccess.remove(reader.deviceID)
            do { try await readerSync.refreshCatalog(); check("collections: a removed reader is refused", false) }
            catch { check("collections: a removed reader is refused", "\(error)".contains("401"), "\(error)") }
            let after = try ServerConfig.load(root: readerHome), legacy = try ServerConfig.loadLegacy(root: readerHome)
            check("collections: a removed reader never falls back to the legacy token", after?.deviceID == reader.deviceID && legacy != nil && AccessClient.owner(paired: reader, legacy: legacy, root: readerHome) == nil)
            let mineAfter = try await ownerSync.setMembership(collectionID: made.id, bookID: book.id, member: true)
            check("collections: the owner still edits after removing the reader", mineAfter.books.contains(book.id))
        } catch { check("collections checks ran", false, "\(error)") }
    }
    say(failures == 0 ? "ok: collections checks passed" : "\(failures) failed")
    exit(failures == 0 ? 0 : 1)
}

// Server checks.
guard let urlText = arg(after: "--server"), let ownerFile = arg(after: "--server", 2), let origin = LibraryOrigin.parse(urlText) else {
    say(failures == 0 ? "ok: offline checks passed" : "\(failures) failed")
    exit(failures == 0 ? 0 : 1)
}
let ownerToken = (try? String(contentsOfFile: ownerFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
let owner = AccessClient(origin: origin, token: Secret(ownerToken), transport: PinnedTransport(pin: nil))
let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("access-check-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: root) }

func pairOnce(_ name: String, decide: (WaitingPairing) async throws -> Void) async throws -> (PairingStart, PollResult) {
    let mac = AccessClient(origin: origin, token: nil, transport: PinnedTransport(pin: nil))
    let start = try await mac.requestCode(name: name, model: "check")
    let first = try await mac.poll(start)
    check("\(name): first poll is pending", first == .pending, "\(first)")
    let waiting = try await owner.lookup(code: String(start.userCode.prefix(4)).lowercased() + "-" + String(start.userCode.suffix(4)).lowercased())
    check("\(name): owner finds the request by code", waiting.name == name && waiting.userCode == start.userCode, "\(waiting.name) via \(waiting.via) from \(waiting.ip)")
    try await decide(waiting)
    var result = PollResult.pending
    var interval = start.interval
    for _ in 0..<8 {
        try await Task.sleep(nanoseconds: UInt64(interval) * 1_000_000_000)
        result = try await mac.poll(start)
        if result == .slowDown { interval += 5; continue }
        if result != .pending { break }
    }
    return (start, result)
}

func run() async throws {
    let before = try await owner.devices()
    check("legacy owner lists devices", true, "\(before.count) before")

    // Pair, approve with sync and without import.
    let (start, result) = try await pairOnce("Check Mac") { try await owner.approve($0, name: "Check Mac", scopes: [.sync], held: false) }
    check("QR from a real request has the code and no token", start.qr.contains("code=\(start.userCode)") && !start.qr.contains("sgd_"), start.qr)
    guard case .paired(let device) = result else { check("approved request issues a token", false, "\(result)"); return }
    check("approved request issues a reader token", device.role == "reader" && device.scopes.contains("books") && device.scopes.contains("sync") && !device.scopes.contains("import"),
          "\(device.role) \(device.scopes) id \(device.deviceID)")
    check("device ID is a UUID", UUID(uuidString: device.deviceID) != nil)

    // Private file.
    try device.save(root: root)
    let file = PairedDevice.fileURL(root: root)
    let mode = (try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int) ?? 0
    check("device.json is mode 600", mode == 0o600, String(mode, radix: 8))
    check("device.json loads back the same", (try? PairedDevice.load(root: root)) == device)
    check("no temporary file is left; the paired-before record is there", (try FileManager.default.contentsOfDirectory(atPath: root.path)).sorted() == ["device.json", "paired-before"])
    let raw = (try? JSONSerialization.jsonObject(with: Data(contentsOf: file))) as? [String: Any]
    let token = raw?["token"] as? String ?? ""
    check("the token is in the private file", token.hasPrefix("sgd_"), "sgd_…")
    chmod(file.path, 0o644)
    check("a readable device.json is refused", (try? PairedDevice.load(root: root)) == nil)
    chmod(file.path, 0o600)

    // Boundaries.
    let reader = AccessClient(device: device)
    do { _ = try await reader.devices(); check("reader token is refused on owner routes", false) }
    catch { check("reader token is refused on owner routes", error as? AccessError == .ownerOnly, "\(error)") }
    do { _ = try await reader.lookup(code: start.userCode); check("reader cannot look up pairings", false) }
    catch { check("reader cannot look up pairings", error as? AccessError == .ownerOnly || error as? AccessError == .notFound, "\(error)") }
    var listed = try await owner.devices()
    check("owner sees the new device", listed.contains { $0.id == device.deviceID && $0.name == "Check Mac" })
    try await owner.rename(device.deviceID, to: "Check Mac renamed")
    listed = try await owner.devices()
    check("owner renames it", listed.contains { $0.id == device.deviceID && $0.name == "Check Mac renamed" })

    // Approving twice with the same body is allowed; after issue the code is no longer open.
    do { _ = try await owner.lookup(code: start.userCode); check("a used code is no longer open", false) }
    catch { check("a used code is no longer open", [.notFound, .ended].contains(error as? AccessError), "\(error)") }

    // Deny.
    let (_, denied) = try await pairOnce("Check Denied") { try await owner.deny($0) }
    check("denied request gets access_denied", denied == .denied, "\(denied)")

    // Unknown code.
    do { _ = try await owner.lookup(code: "BBBB-BBBB"); check("unknown code is not found", false) }
    catch { check("unknown code is not found", error as? AccessError == .notFound, "\(error)") }

    // Remove: the next request fails at once.
    try await owner.remove(device.deviceID)
    do { _ = try await reader.devices(); check("removed device is refused at once", false) }
    catch { check("removed device is refused at once", error as? AccessError == .unauthorized, "\(error)") }
    try await owner.remove(device.deviceID)
    check("removing twice is fine", true)

    // Self revoke (RFC 7009).
    let (_, second) = try await pairOnce("Check Self") { try await owner.approve($0, name: "Check Self", scopes: [], held: false) }
    if case .paired(let d2) = second {
        check("books-only approval gives books", d2.scopes == ["books"], "\(d2.scopes)")
        let c2 = AccessClient(device: d2)
        try await c2.revokeSelf()
        do { _ = try await c2.devices(); check("self-revoked token is refused", false) }
        catch { check("self-revoked token is refused", error as? AccessError == .unauthorized, "\(error)") }
        check("self-revoked device is gone from the list", !(try await owner.devices()).contains { $0.id == d2.deviceID })
    } else { check("second pairing issues a token", false, "\(second)") }

    if args.contains("--agents") {
        let (_, list) = try await owner.send("GET", "v1/books")
        let items = (try? JSONSerialization.jsonObject(with: list) as? [String: Any])?["items"] as? [[String: Any]] ?? []
        guard let digest = items.first?["digest"] as? String else { check("library has a book to grant", false); return }
        do { _ = try await owner.createGrant(name: "Check unknown", operations: [.booksDetails], editions: [String(repeating: "ab", count: 32)], length: .hour)
             check("an unknown edition is refused", false) }
        catch { check("an unknown edition is refused", "\(error)".contains("unknown_edition"), "\(error)") }
        let agentName = "Check agent \(UUID().uuidString.prefix(6))"
        let (code, grant) = try await owner.createGrant(name: agentName, operations: [.booksDetails, .jacketsDraft], editions: [digest], length: .hour)
        check("grant returns a connect code once", UserCode.normalize(code.code) != nil)
        let grants = try await owner.agents()
        let mine = grants.first { $0.id == grant?.id || $0.name == agentName }
        check("grant is listed, waiting, with its operations", mine?.state() == .waiting && mine?.operations == ["books.details", "jackets.draft"] && mine?.editions == 1,
              mine.map { "\($0.state().rawValue) \($0.operations) \($0.editions)" } ?? "missing")
        if let mine {
            try await owner.revokeGrant(mine.id, discardDrafts: true)
            let after = try await owner.agents().first { $0.id == mine.id }
            check("revoked grant shows revoked", after == nil || after?.state() == .revoked, after?.state().rawValue ?? "gone")
        }
    }
    if args.contains("--sync") { try await syncChecks() }
    if args.contains("--integrity") { try await integrityChecks() }
    if args.contains("--owner-rule") { try await ownerFallbackChecks() }
    check("no token or device code was printed", !printed.contains(token.dropFirst(4)) && !printed.contains(ownerToken.isEmpty ? "\u{0}" : ownerToken))
}

/// Sync with a paired reader's own token: writes carry its device ID, removal stops it with no fallback,
/// and a re-pair moves only never-sent changes of the same library.
func syncChecks() async throws {
    let home = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("access-sync-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }
    // A legacy server.json with the owner token sits beside the pairing, to prove sync never falls back to it.
    try JSONSerialization.data(withJSONObject: ["url": origin.absoluteString, "tokenFile": ownerFile]).write(to: home.appendingPathComponent("server.json"))

    func pairReader(_ name: String) async throws -> PairedDevice {
        let (_, r) = try await pairOnce(name) { try await owner.approve($0, name: name, scopes: [.sync], held: false) }
        guard case .paired(let d) = r else { throw AccessError.server(0, "\(name) was not issued a token") }
        return d
    }
    func lastProgressDevice(_ pid: String) async throws -> String? {
        var after: String? = nil, device: String? = nil
        for _ in 0..<50 {
            var q = [URLQueryItem(name: "limit", value: "100")]
            if let a = after { q.append(URLQueryItem(name: "after", value: a)) }
            let (_, body) = try await owner.send("GET", "v1/changes", query: q)
            let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
            for c in o["items"] as? [[String: Any]] ?? [] where (c["entityID"] as? String) == pid { device = c["device"] as? String ?? device }
            after = o["cursor"] as? String
            if !(o["more"] as? Bool ?? false) { break }
        }
        return device
    }

    // 1. Pair A and sync with its own token.
    let a = try await pairReader("Sync Mac A")
    try a.save(root: home)
    let configA = try ServerConfig.load(root: home)
    check("paired device.json wins over server.json", configA?.isPaired == true && configA?.deviceID == a.deviceID)
    let syncA = SyncClient(config: configA!, root: home)
    check("a new pairing starts with its issued device ID", syncA.snapshot().deviceID == a.deviceID, a.deviceID)
    try await syncA.refreshCatalog()
    _ = try await syncA.pull()
    guard let book = syncA.snapshot().books.values.sorted(by: { $0.id < $1.id }).first else { check("paired reader sees the catalog", false); return }
    check("paired reader sees the catalog", true, "\(syncA.snapshot().books.count) books")
    let p1 = "sanguine:1:2:100:" + String(repeating: "a", count: 64)
    try syncA.choose(book, progress: p1, percentage: 0.1)
    try await syncA.push()
    let s1 = syncA.snapshot()
    check("A's choice is confirmed", s1.queued.isEmpty && s1.inflight.isEmpty && s1.heads[book.progressID]?.progress == p1)
    check("the server records A's device ID on the write", try await lastProgressDevice(book.progressID) == a.deviceID)

    // 2. The owner removes A. Sync stops, keeps the change, and does not fall back.
    let p2 = "sanguine:1:2:200:" + String(repeating: "b", count: 64)
    try syncA.choose(book, progress: p2, percentage: 0.2)
    try await owner.remove(a.deviceID)
    do { try await syncA.push(); check("removed pairing cannot push", false) }
    catch { check("removed pairing cannot push", "\(error)".contains("401"), "\(error)") }
    // A second book's change is chosen after the failed push, so it was never sent.
    let p3 = "sanguine:1:2:300:" + String(repeating: "c", count: 64)
    let other = syncA.snapshot().books.values.sorted(by: { $0.id < $1.id }).dropFirst().first
    if let other { try syncA.choose(other, progress: p3, percentage: 0.3) }
    let kept = syncA.snapshot()
    check("the unsent change stays queued", kept.queued[book.progressID]?.progress == p2 || kept.inflight[book.progressID]?.progress == p2)
    check("sync still loads the removed pairing, not the legacy token", (try? ServerConfig.load(root: home))??.deviceID == a.deviceID)

    // 3. Re-pair the same library as B: fresh cursor and caches, the never-sent change moves once.
    let b = try await pairReader("Sync Mac B")
    try b.save(root: home)
    let syncB = SyncClient(config: try ServerConfig.load(root: home)!, root: home)
    let fresh = syncB.snapshot()
    check("re-pair uses a new state file", syncB.statePath != syncA.statePath, syncB.statePath.lastPathComponent)
    check("re-pair starts from zero: no cursor, heads or books", fresh.cursor == nil && fresh.heads.isEmpty && fresh.books.isEmpty && fresh.deviceID == b.deviceID)
    let moved = try await OutboxTransfer.run(root: home, into: syncB)
    let wasInflight = kept.inflight[book.progressID] != nil
    let neverSent = (wasInflight ? 0 : 1) + (other == nil ? 0 : 1)
    check("same library: never-sent changes move, a sent one is held", moved.moved == neverSent && moved.held == (wasInflight ? 1 : 0),
          "moved \(moved.moved), held \(moved.held)")
    check("a never-sent change was exercised", neverSent > 0, other == nil ? "only one book" : "second book queued")
    let again = try await OutboxTransfer.run(root: home, into: syncB)
    check("running the transfer again imports nothing", again.moved == 0, "moved \(again.moved), held \(again.held)")
    try await syncB.refreshCatalog()
    _ = try await syncB.pull()
    try await syncB.push()
    let s2 = syncB.snapshot()
    if let other {
        check("B sends the never-sent change", s2.heads[other.progressID]?.progress == p3, s2.heads[other.progressID]?.progress ?? "none")
        check("the server records B's device ID on it", try await lastProgressDevice(other.progressID) == b.deviceID)
    }
    if !wasInflight {
        check("B sends the moved change", s2.queued.isEmpty && s2.inflight.isEmpty && s2.heads[book.progressID]?.progress == p2, s2.heads[book.progressID]?.progress ?? "none")
        check("the server records B's device ID", try await lastProgressDevice(book.progressID) == b.deviceID)
    }

    // 4. TEST DOUBLE state file: an outbox from another library generation, and an in-flight write. Neither moves.
    var otherJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(SyncState())) as! [String: Any]
    otherJSON["queued"] = ["other-library-pid": ["progress": p1, "percentage": 0.5]]
    otherJSON["generation"] = UUID().uuidString
    let otherURL = home.appendingPathComponent("sync-test-double-other-library.json")
    try JSONSerialization.data(withJSONObject: otherJSON).write(to: otherURL)
    let before = try Data(contentsOf: otherURL)
    let third = try await OutboxTransfer.run(root: home, into: syncB)
    check("another library's outbox is held, not moved", third.moved == 0 && third.held >= 1 && !syncB.snapshot().queued.keys.contains("other-library-pid"),
          third.reasons.joined(separator: "; "))
    check("the held file is untouched", (try Data(contentsOf: otherURL)) == before)

    // 5. Disconnect: sync goes local-only, never back to server.json.
    try await AccessClient(device: b).revokeSelf()
    try PairedDevice.forget(root: home)
    let afterSync = try ServerConfig.load(root: home), afterLegacy = try ServerConfig.loadLegacy(root: home)
    check("after disconnect sync is off, not legacy", afterSync == nil && afterLegacy != nil)
    check("after disconnect owner screens do not use the legacy token either", AccessClient.owner(paired: nil, legacy: afterLegacy, root: home) == nil)
}

/// Data-integrity cases for the re-pair transfer, with two real pairings: C (the older one, still able to send) and
/// D (the newer one). Every case reads state back through new client objects, as a restarted app would.
/// Files named sync-test-double-* are TEST DOUBLE outboxes written by this check.
func integrityChecks() async throws {
    let home = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("access-integrity-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }
    let ledgerURL = home.appendingPathComponent("outbox-transfers.json")
    func pair(_ name: String) async throws -> PairedDevice {
        let (_, r) = try await pairOnce(name) { try await owner.approve($0, name: name, scopes: [.sync], held: false) }
        guard case .paired(let d) = r else { throw AccessError.server(0, "\(name) was not issued a token") }
        return d
    }
    /// Server events whose data holds `value`, with the device that wrote each.
    func events(_ value: String) async throws -> [String] {
        var after: String? = nil, found: [String] = []
        for _ in 0..<100 {
            var q = [URLQueryItem(name: "limit", value: "100")]
            if let a = after { q.append(URLQueryItem(name: "after", value: a)) }
            let (_, body) = try await owner.send("GET", "v1/changes", query: q)
            let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
            for c in o["items"] as? [[String: Any]] ?? [] {
                let text = String(data: (try? JSONSerialization.data(withJSONObject: c)) ?? Data(), encoding: .utf8) ?? ""
                if text.contains(value) { found.append(c["device"] as? String ?? "?") }
            }
            after = o["cursor"] as? String
            if !(o["more"] as? Bool ?? false) { break }
        }
        return found
    }
    func value(_ tag: String) -> String { "sanguine:1:2:\(Int.random(in: 1000...999_999)):" + String(repeating: tag, count: 64) }
    /// The queued progress for `pid` in a state file, read as plain JSON.
    func queuedProgress(_ url: URL, _ pid: String) -> String? {
        let o = (try? JSONSerialization.jsonObject(with: Data(contentsOf: url))) as? [String: Any]
        return ((o?["queued"] as? [String: Any])?[pid] as? [String: Any])?["progress"] as? String
    }
    func fresh(_ device: PairedDevice) throws -> SyncClient {
        try device.save(root: home)
        return SyncClient(config: try ServerConfig.load(root: home)!, root: home)
    }

    // C is the older pairing. Its file stays, and its client stays able to send, through every case.
    let c = try await pair("Integrity Mac C")
    let syncC = try fresh(c)
    try await syncC.refreshCatalog()
    _ = try await syncC.pull()
    guard let book = syncC.snapshot().books.values.sorted(by: { $0.id < $1.id }).first else { check("integrity: library has a book", false); return }
    let fileC = syncC.statePath
    let d = try await pair("Integrity Mac D")

    // 1. An unreadable ledger stops the transfer before anything moves. After repair, the change moves once.
    let v1 = value("1")
    try syncC.choose(book, progress: v1, percentage: 0.11)
    try FileManager.default.createDirectory(at: ledgerURL, withIntermediateDirectories: false)
    var syncD = try fresh(d)
    do { _ = try await OutboxTransfer.run(root: home, into: syncD); check("integrity 1: unreadable ledger stops the transfer", false) }
    catch { check("integrity 1: unreadable ledger stops the transfer", syncD.snapshot().queued.isEmpty, "\(error)") }
    check("integrity 1: while stopped, the change counts as waiting", OutboxTransfer.pending(root: home, except: syncD.statePath) >= 1)
    try FileManager.default.removeItem(at: ledgerURL)
    syncD = try fresh(d)
    let r1 = try await OutboxTransfer.run(root: home, into: syncD)
    let r1b = try await OutboxTransfer.run(root: home, into: try fresh(d))
    check("integrity 1: after repair the change moves once", r1.moved == 1 && r1b.moved == 0, "moved \(r1.moved), then \(r1b.moved)")
    syncD = try fresh(d)
    try await syncD.refreshCatalog(); _ = try await syncD.pull(); try await syncD.push()
    // The library already has a head for this book from before, and the new pairing knows no base, so sync
    // keeps the moved change as a conflict for a person. Keeping it sends it once, from D.
    if syncD.snapshot().conflicts[book.progressID] != nil {
        check("integrity 1: the moved change waits for review, not sent blind", syncD.snapshot().conflicts[book.progressID]?.mine == v1)
        try syncD.resolve(book, keepMine: true)
        try await syncD.push()
    }
    try await syncC.push()   // The older client still holds the entry in memory and on disk.
    try await SyncClient(config: try ServerConfig.paired(c), root: home).push()   // And after a restart.
    let e1 = try await events(v1)
    let sD = syncD.snapshot()
    check("integrity 1: the server has the change once, from D, never from C", e1 == [d.deviceID],
          "\(e1.count) event(s); D queued \(sD.queued.count) inflight \(sD.inflight.count) conflicts \(sD.conflicts.count) books \(sD.books.count) head \(sD.heads[book.progressID]?.progress.map { String($0.prefix(24)) } ?? "none")")
    check("integrity 1: the older file keeps its data", queuedProgress(fileC, book.progressID) == v1)

    // 2. D already has a newer change for the book. C's older one is held, never sent, also on later launches.
    let v2old = value("2"), v2new = value("3")
    let syncC2 = SyncClient(config: try ServerConfig.paired(c), root: home)
    try syncC2.choose(book, progress: v2old, percentage: 0.4)
    syncD = try fresh(d)
    try await syncD.refreshCatalog(); _ = try await syncD.pull()
    try syncD.choose(book, progress: v2new, percentage: 0.6)
    let r2 = try await OutboxTransfer.run(root: home, into: syncD)
    try await syncD.push()
    let r2b = try await OutboxTransfer.run(root: home, into: try fresh(d))
    try await syncC2.push()
    let e2old = try await events(v2old), e2new = try await events(v2new)
    check("integrity 2: the older value is held, not moved", r2.moved == 0 && r2.held >= 1 && r2b.moved == 0, "moved \(r2.moved) held \(r2.held), then moved \(r2b.moved)")
    check("integrity 2: the server never gets the older value", e2old.isEmpty && e2new == [d.deviceID], "old \(e2old.count), new \(e2new.count)")
    check("integrity 2: a hold is shown for it", OutboxTransfer.pending(root: home, except: syncD.statePath) >= 1)

    // 3. A move interrupted after the ledger and before the new state saved: held on restart, never sent. E is a new
    //    pairing that has not pulled, so the entry is movable and the move reaches the save that fails.
    let v3 = value("4")
    let syncC3 = SyncClient(config: try ServerConfig.paired(c), root: home)
    try syncC3.choose(book, progress: v3, percentage: 0.3)
    let e = try await pair("Integrity Mac E")
    let syncE = try fresh(e)
    let pathE = syncE.statePath
    try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: pathE.path)   // The new state's save fails here.
    do { _ = try await OutboxTransfer.run(root: home, into: syncE); check("integrity 3: the interrupted move throws", false) }
    catch { check("integrity 3: the interrupted move throws", true, "\(error)") }
    try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: pathE.path)
    let restarted = try fresh(e)
    let r3 = try await OutboxTransfer.run(root: home, into: restarted)
    try await restarted.refreshCatalog(); _ = try await restarted.pull(); try await restarted.push()
    try await syncC3.push()
    let e3 = try await events(v3)
    check("integrity 3: after restart the interrupted entry is held, not sent", r3.moved == 0 && r3.held >= 1 && e3.isEmpty, "moved \(r3.moved) held \(r3.held), \(e3.count) event(s)")
    check("integrity 3: the older file still has it", queuedProgress(fileC, book.progressID) == v3)
    try await owner.remove(e.deviceID)

    // 4. TEST DOUBLE: a sync.json from before pairing existed, with no fingerprint, another device ID, a queued
    //    choice and an in-flight write whose reply was lost. The paired client never adopts it or replays the write.
    let v4q = value("5"), v4f = value("6")
    let generation = try await fresh(d).libraryGeneration()
    var old = try JSONSerialization.jsonObject(with: JSONEncoder().encode(SyncState())) as! [String: Any]
    old.removeValue(forKey: "connection"); old.removeValue(forKey: "generation")
    old["deviceID"] = "test-double-old-device"
    old["cursor"] = generation.uuidString.lowercased() + ":0"
    old["queued"] = [book.progressID: ["progress": v4q, "percentage": 0.5]]
    let flight = try JSONSerialization.data(withJSONObject: ["operationID": UUID().uuidString.lowercased(), "deviceID": "test-double-old-device", "entityID": book.progressID,
        "baseRevision": 0, "kind": "progress", "action": "upsert", "edition": book.edition, "patch": ["percentage": 0.7, "progress": v4f]], options: [.sortedKeys])
    old["inflight"] = [book.progressID: ["operationID": UUID().uuidString.lowercased(), "progress": v4f, "percentage": 0.7, "baseRevision": 0, "body": flight.base64EncodedString()]]
    let primary = home.appendingPathComponent("sync.json")
    let oldData = try JSONSerialization.data(withJSONObject: old)
    try oldData.write(to: primary)
    let adopt = try fresh(d)
    check("integrity 4: the paired client does not adopt an old sync.json", adopt.statePath != primary && adopt.snapshot().deviceID != "test-double-old-device",
          adopt.statePath.lastPathComponent)
    let r4 = try await OutboxTransfer.run(root: home, into: adopt)
    try await adopt.refreshCatalog(); _ = try await adopt.pull(); try await adopt.push()
    let e4f = try await events(v4f)
    check("integrity 4: its lost-reply write is held and never replayed", e4f.isEmpty && r4.held >= 1, "\(e4f.count) event(s), held \(r4.held)")
    check("integrity 4: the old file is unchanged", (try Data(contentsOf: primary)) == oldData)
    try FileManager.default.removeItem(at: primary)

    // 5. TEST DOUBLE: the library cannot be asked (nothing listens on port 9). Nothing moves; the hold is counted.
    let offRoot = home.appendingPathComponent("offline-test-double")
    try FileManager.default.createDirectory(at: offRoot, withIntermediateDirectories: true)
    var dj = try JSONSerialization.jsonObject(with: Data(contentsOf: PairedDevice.fileURL(root: home))) as! [String: Any]
    dj["origins"] = ["http://127.0.0.1:9"]
    let offDevice = PairedDevice.fileURL(root: offRoot)
    try JSONSerialization.data(withJSONObject: dj).write(to: offDevice)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: offDevice.path)
    var queuedDouble = try JSONSerialization.jsonObject(with: JSONEncoder().encode(SyncState())) as! [String: Any]
    queuedDouble["generation"] = generation.uuidString
    queuedDouble["queued"] = [book.progressID: ["progress": value("7"), "percentage": 0.2]]
    try JSONSerialization.data(withJSONObject: queuedDouble).write(to: offRoot.appendingPathComponent("sync-test-double-earlier.json"))
    if let offConfig = try ServerConfig.load(root: offRoot) {
        let off = SyncClient(config: offConfig, root: offRoot)
        do { _ = try await OutboxTransfer.run(root: offRoot, into: off); check("integrity 5: an unreachable library moves nothing", false) }
        catch { check("integrity 5: an unreachable library moves nothing", off.snapshot().queued.isEmpty, "\(error)") }
        check("integrity 5: the waiting change is counted for the hold notice", OutboxTransfer.pending(root: offRoot, except: off.statePath) == 1)
    } else { check("integrity 5: test double pairing loads", false) }

    // 6. Control: the older client sends first. Its entry is in flight in its own file, so nothing moves.
    let v6 = value("8")
    let syncC6 = SyncClient(config: try ServerConfig.paired(c), root: home)
    try await syncC6.refreshCatalog(); _ = try await syncC6.pull()
    try syncC6.choose(book, progress: v6, percentage: 0.8)
    try await syncC6.push()
    let r6 = try await OutboxTransfer.run(root: home, into: try fresh(d))
    let e6 = try await events(v6)
    check("integrity 6: a change the older pairing sent first is not moved", r6.moved == 0 && e6 == [c.deviceID], "moved \(r6.moved), \(e6.count) event(s)")

    // 7. D learned the server head before the transfer ran (as after a failed first transfer): D confirms 60, then
    //    C's unsent 40 must be held, on this run and on a later launch, and never replace 60.
    let v7old = value("9"), v7new = value("a")
    let syncC7 = SyncClient(config: try ServerConfig.paired(c), root: home)
    try syncC7.choose(book, progress: v7old, percentage: 0.4)
    let syncD7 = try fresh(d)
    try await syncD7.refreshCatalog(); _ = try await syncD7.pull()
    try syncD7.choose(book, progress: v7new, percentage: 0.6)
    try await syncD7.push()
    let r7 = try await OutboxTransfer.run(root: home, into: try fresh(d))
    let later = try fresh(d)
    let r7b = try await OutboxTransfer.run(root: home, into: later)
    try await later.refreshCatalog(); _ = try await later.pull(); try await later.push()
    try await syncC7.push()
    let e7old = try await events(v7old)
    check("integrity 7: an older change never moves onto a known head", r7.moved == 0 && r7b.moved == 0 && e7old.isEmpty && later.snapshot().heads[book.progressID]?.progress == v7new,
          "moved \(r7.moved)/\(r7b.moved), old events \(e7old.count)")

    try await owner.remove(c.deviceID)
    try await owner.remove(d.deviceID)
}

/// H1: owner screens never fall back to the legacy token once this Mac has paired or disconnected.
/// The TEST DOUBLE transport counts requests that carry the legacy token, so none can leave unnoticed.
final class LegacyCounter: AccessTransport, @unchecked Sendable {
    let inner = PinnedTransport(pin: nil)
    let legacy: String
    var sent = 0
    init(legacy: String) { self.legacy = legacy }
    func send(_ r: AccessRequest, to origin: URL) async throws -> AccessResponse {
        if r.token == Secret(legacy) { sent += 1 }
        return try await inner.send(r, to: origin)
    }
}

func ownerFallbackChecks() async throws {
    let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("access-owner-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: base) }
    func root(_ name: String) throws -> URL {
        let r = base.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: r, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["url": origin.absoluteString, "tokenFile": ownerFile]).write(to: r.appendingPathComponent("server.json"))
        return r
    }
    let counter = LegacyCounter(legacy: ownerToken)
    // The entry point every owner screen uses (Devices, Agents, Jackets, Paths).
    func ownerFor(_ r: URL) throws -> AccessClient? { AccessClient.owner(root: r, transport: { _ in counter }) }
    // Control: never paired, so the legacy token is this Mac's owner credential during migration.
    let never = try root("never-paired")
    let control = try ownerFor(never)
    check("H1 control: a never-paired Mac keeps the legacy owner", control != nil)
    if let control { _ = try await control.devices() }
    check("H1 control: its owner request used the legacy token", counter.sent == 1, "\(counter.sent)")
    counter.sent = 0

    // 1. A reader pairing beside a valid legacy server.json.
    let readerRoot = try root("reader")
    let (_, rr) = try await pairOnce("Owner Rule Reader") { try await owner.approve($0, name: "Owner Rule Reader", scopes: [.sync], held: false) }
    guard case .paired(let reader) = rr else { check("H1: reader paired", false); return }
    try reader.save(root: readerRoot)
    let readerOwner = try ownerFor(readerRoot)
    check("H1 1: a reader-paired Mac has no owner client", readerOwner == nil)
    _ = try? await readerOwner?.devices()

    // 2. A disconnected Mac, then a restart from the same folder.
    try await AccessClient(device: reader).revokeSelf()
    try PairedDevice.forget(root: readerRoot)
    check("H1 2: after disconnect there is no owner client", try ownerFor(readerRoot) == nil)
    check("H1 2: after a restart sync is off and there is no owner client",
          try ServerConfig.load(root: readerRoot) == nil && (try ownerFor(readerRoot)) == nil && FileManager.default.fileExists(atPath: readerRoot.appendingPathComponent("server.json").path))

    // An unreadable device.json also blocks the legacy token.
    let broken = try root("unreadable-pairing")
    try Data("{}".utf8).write(to: PairedDevice.fileURL(root: broken))
    check("H1: an unreadable device.json also blocks the legacy owner", try ownerFor(broken) == nil)
    check("H1: zero legacy-token requests from paired or disconnected Macs", counter.sent == 0, "\(counter.sent)")
}

let done = DispatchSemaphore(value: 0)
Task {
    do { try await run() } catch { check("server checks ran", false, "\(error)") }
    done.signal()
}
done.wait()
say(failures == 0 ? "ok: all checks passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
