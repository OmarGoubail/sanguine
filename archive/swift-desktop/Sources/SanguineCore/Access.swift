import CryptoKit
import Foundation
import Security

// Device pairing and agent grants, from docs/device-pairing.md and docs/agent-access.md.
// No UI. Tokens live in `Secret`, which never prints, and in a private file. Codes are not credentials.

/// A bearer token. Printing, interpolating or dumping it shows only its prefix.
public struct Secret: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    let value: String
    public init(_ value: String) { self.value = value }
    public init(from decoder: Decoder) throws { value = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws { var c = encoder.singleValueContainer(); try c.encode(value) }
    /// `sgd_…` or `sga_…`: the kind, never the principal or the secret.
    public var description: String { (value.split(separator: "_").first.map(String.init) ?? "token") + "_…" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: []) }
    /// The last four characters, which owners use to tell grants apart.
    public var last4: String { String(value.suffix(4)) }
}

/// RFC 8628 §6.1 user codes: 8 letters from 20 consonants, shown as WDJB-MJHT. Case and the hyphen do not matter.
public enum UserCode {
    public static let alphabet = Set("BCDFGHJKLMNPQRSTVWXZ")

    /// The 8 code letters, or nil when the text is not a code.
    public static func normalize(_ text: String) -> String? {
        let letters = text.uppercased().filter { !($0 == "-" || $0 == " ") }
        guard letters.count == 8, letters.allSatisfy({ alphabet.contains($0) }) else { return nil }
        return letters
    }

    public static func display(_ code: String) -> String {
        guard let c = normalize(code) else { return code }
        return String(c.prefix(4)) + "-" + String(c.suffix(4))
    }
}

/// SHA-256 of a certificate's SubjectPublicKeyInfo, written `sha256:` plus 43 base64url characters.
public struct LibraryPin: Codable, Equatable, Hashable, Sendable, CustomStringConvertible {
    public let digest: Data

    public init(spki: Data) { digest = Data(SHA256.hash(data: spki)) }

    /// Accepts base64url or base64, with or without padding, after `sha256:` or `sha256/`.
    public init?(_ text: String) {
        var t = text.trimmingCharacters(in: .whitespaces)
        for p in ["sha256:", "sha256/"] where t.lowercased().hasPrefix(p) { t = String(t.dropFirst(p.count)) }
        t = t.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while t.count % 4 != 0 { t += "=" }
        guard let d = Data(base64Encoded: t), d.count == 32 else { return nil }
        digest = d
    }

    public init(from decoder: Decoder) throws {
        let s = try decoder.singleValueContainer().decode(String.self)
        guard let p = LibraryPin(s) else { throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "not a pin")) }
        self = p
    }

    public func encode(to encoder: Encoder) throws { var c = encoder.singleValueContainer(); try c.encode(text) }

    public var text: String {
        "sha256:" + digest.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    public var description: String { text }

    /// Groups of four hex digits, for a person to compare with another screen.
    public var grouped: String {
        let hex = digest.map { String(format: "%02X", $0) }.joined()
        return stride(from: 0, to: hex.count, by: 4).map { i in
            let a = hex.index(hex.startIndex, offsetBy: i)
            return String(hex[a..<hex.index(a, offsetBy: 4)])
        }.joined(separator: " ")
    }

    /// The pin of a DER certificate: the SubjectPublicKeyInfo element of its TBSCertificate, hashed as is.
    public static func of(certificateDER der: Data) -> LibraryPin? {
        guard let cert = DER.children(of: [UInt8](der))?.first, cert.tag == 0x30,
              let tbs = DER.children(of: cert.content)?.first, tbs.tag == 0x30,
              var items = DER.children(of: tbs.content) else { return nil }
        if items.first?.tag == 0xA0 { items.removeFirst() }   // optional [0] version
        // serialNumber, signature, issuer, validity, subject, subjectPublicKeyInfo
        guard items.count >= 6, items[5].tag == 0x30 else { return nil }
        return LibraryPin(spki: Data(items[5].whole))
    }

    public static func of(certificate: SecCertificate) -> LibraryPin? {
        of(certificateDER: SecCertificateCopyData(certificate) as Data)
    }
}

/// Just enough DER to find one element: definite lengths only.
enum DER {
    struct Node { let tag: UInt8; let content: [UInt8]; let whole: [UInt8] }

    static func children(of bytes: [UInt8]) -> [Node]? {
        var out: [Node] = [], i = 0
        while i < bytes.count {
            guard i + 2 <= bytes.count else { return nil }
            let tag = bytes[i], start = i
            var len = Int(bytes[i + 1]); i += 2
            if len & 0x80 != 0 {
                let n = len & 0x7F
                guard n >= 1, n <= 4, i + n <= bytes.count else { return nil }
                len = 0
                for _ in 0..<n { len = len << 8 | Int(bytes[i]); i += 1 }
            }
            guard len >= 0, i + len <= bytes.count else { return nil }
            out.append(Node(tag: tag, content: Array(bytes[i..<i + len]), whole: Array(bytes[start..<i + len])))
            i += len
        }
        return out
    }
}

/// Where a library answers. Pairing refuses plain HTTP except on loopback.
public enum LibraryOrigin {
    /// `localhost`, `::1`, or a dotted IPv4 address in 127.0.0.0/8. Names such as `127.example.org` are not loopback.
    public static func isLoopback(_ host: String) -> Bool {
        let h = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if h == "localhost" || h == "::1" { return true }
        let parts = h.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4, parts.allSatisfy({ !$0.isEmpty && $0.count <= 3 && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }) else { return false }
        let n = parts.compactMap { Int($0) }
        return n.count == 4 && n.allSatisfy { (0...255).contains($0) } && n[0] == 127
    }

    /// `books.example.org`, `https://nas.local:8443` or `http://127.0.0.1:8080`, reduced to scheme, host and port.
    public static func parse(_ typed: String) -> URL? {
        var t = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !t.contains(" ") else { return nil }
        if !t.contains("://") { t = "https://" + t }
        guard let c = URLComponents(string: t), let scheme = c.scheme?.lowercased(), let host = c.host, !host.isEmpty,
              c.user == nil, c.password == nil else { return nil }
        guard scheme == "https" || (scheme == "http" && isLoopback(host)) else { return nil }
        var o = URLComponents()
        o.scheme = scheme; o.host = host; o.port = c.port
        return o.url
    }

    /// Where a typed address may learn a self-signed key from its first answer, then compare it with the server
    /// terminal: loopback, `.local` and RFC 1918 only. Tailscale names and 100.64.0.0/10 reach a library from
    /// anywhere, so they need the operator's library link.
    public static func allowsFirstUseKey(_ host: String) -> Bool {
        let h = host.lowercased()
        if isLoopback(h) || h.hasSuffix(".local") { return true }
        let n = h.split(separator: ".", omittingEmptySubsequences: false).compactMap { Int($0) }
        guard n.count == 4, n.allSatisfy({ (0...255).contains($0) }) else { return false }
        return n[0] == 10 || (n[0] == 172 && (16...31).contains(n[1])) || (n[0] == 192 && n[1] == 168)
    }

    /// A library link from the server operator: `sanguine://library?v=1&o=<origin>&pin=sha256:<pin>`, or the same
    /// fields as `sanguine://pair` (any `code` is ignored). It carries no secret. The pin is checked from the first
    /// request, so a link needs one. `sanguine://setup` links hold a setup code and are refused.
    public static func link(_ typed: String) -> (origin: URL, pin: LibraryPin)? {
        guard let c = URLComponents(string: typed.trimmingCharacters(in: .whitespacesAndNewlines)),
              c.scheme?.lowercased() == "sanguine", ["library", "pair"].contains(c.host?.lowercased() ?? "") else { return nil }
        func one(_ name: String) -> String? {
            let v = (c.queryItems ?? []).filter { $0.name == name }.compactMap(\.value)
            return v.count == 1 ? v[0] : nil
        }
        guard one("v") == "1", let o = one("o"), !o.contains("://") || o.lowercased().hasPrefix("https://") || o.lowercased().hasPrefix("http://"),
              let origin = parse(o), let pin = one("pin").flatMap(LibraryPin.init) else { return nil }
        return (origin, pin)
    }
}

/// The direct-mode QR payload: origin, pin and code. No durable secret.
/// This Mac has a keyboard, so it opens no handoff listener and sends no `r`, `rpin` or `n`.
public enum PairingQR {
    public static func payload(origin: URL, pin: LibraryPin?, code: String) -> String {
        var c = URLComponents()
        c.scheme = "sanguine"; c.host = "pair"
        var q = [URLQueryItem(name: "v", value: "1"), URLQueryItem(name: "o", value: origin.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")))]
        if let pin { q.append(URLQueryItem(name: "pin", value: pin.text)) }
        q.append(URLQueryItem(name: "code", value: UserCode.normalize(code) ?? code))
        c.queryItems = q
        return c.string ?? ""
    }
}

// MARK: - Transport

public struct AccessRequest: Sendable {
    public var method: String
    public var path: String
    public var query: [URLQueryItem] = []
    public var form: [(String, String)]? = nil
    public var json: Data? = nil
    public var token: Secret? = nil

    public init(method: String, path: String, query: [URLQueryItem] = [], form: [(String, String)]? = nil, json: Data? = nil, token: Secret? = nil) {
        self.method = method; self.path = path; self.query = query; self.form = form; self.json = json; self.token = token
    }
}

public struct AccessResponse: Sendable {
    public var status: Int
    public var body: Data
    /// The pin of the TLS key that answered, when the system did not trust it on its own.
    public var selfSignedPin: LibraryPin?
    /// The pin of the TLS key that answered, trusted or not. Nil over plain HTTP.
    public var serverPin: LibraryPin?

    public init(status: Int, body: Data, selfSignedPin: LibraryPin? = nil, serverPin: LibraryPin? = nil) {
        self.status = status; self.body = body; self.selfSignedPin = selfSignedPin; self.serverPin = serverPin
    }
}

/// One HTTP exchange. The app uses `PinnedTransport`; checks may use a labeled double.
public protocol AccessTransport: Sendable {
    func send(_ request: AccessRequest, to origin: URL) async throws -> AccessResponse
}

/// URLSession with certificate pinning and no redirects.
/// With a pin, the server's key must match it, even when the system trusts the chain.
/// Without a pin, require system trust. Only Mac discovery opts in to report a key for comparison.
public final class PinnedTransport: NSObject, AccessTransport, URLSessionTaskDelegate, @unchecked Sendable {
    private let pin: LibraryPin?
    private let allowSelfSigned: Bool
    private let lock = NSLock()
    private var seen: [String: LibraryPin] = [:]
    private var leaf: [String: LibraryPin] = [:]
    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 20
        c.httpCookieStorage = nil
        c.urlCache = nil
        return URLSession(configuration: c, delegate: self, delegateQueue: nil)
    }()

    public init(pin: LibraryPin?, allowSelfSigned: Bool = false) {
        self.pin = pin
        self.allowSelfSigned = allowSelfSigned
    }

    /// 8 MiB, the cap of the owner transport this replaced.
    public static let maxReply = 8 << 20

    public func send(_ r: AccessRequest, to origin: URL) async throws -> AccessResponse {
        var c = URLComponents(url: origin, resolvingAgainstBaseURL: false)!
        c.path = "/" + r.path
        c.queryItems = r.query.isEmpty ? nil : r.query
        var req = URLRequest(url: c.url!)
        req.httpMethod = r.method
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let t = r.token { req.setValue("Bearer \(t.value)", forHTTPHeaderField: "Authorization") }
        if let form = r.form {
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.httpBody = AccessClient.formBody(form)
        } else if let json = r.json {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = json
        }
        // Access replies are small JSON. Stop reading past the cap instead of buffering whatever a server sends.
        let host = origin.host ?? ""
        let bytes: URLSession.AsyncBytes, resp: URLResponse
        do { (bytes, resp) = try await session.bytes(for: req) }
        catch let e as URLError where e.code == .cancelled {
            // This transport cancelled the TLS handshake: say which key rule refused it.
            let got: LibraryPin? = { lock.lock(); defer { lock.unlock() }; return leaf[host] }()
            if let got { throw pin == nil ? AccessError.untrustedKey : AccessError.keyMismatch(expected: pin!, got: got) }
            throw e
        } catch let e as URLError where e.code == .secureConnectionFailed {
            // The key matched the pin, yet macOS closed the connection: App Transport Security needs a chain the system
            // trusts on a name it does not exempt (it exempts IP addresses and .local), such as the library's private CA.
            let got: LibraryPin? = { lock.lock(); defer { lock.unlock() }; return leaf[host] }()
            if let pin, got == pin { throw AccessError.appRefusesKey(host) }
            throw e
        }
        if resp.expectedContentLength > Self.maxReply { bytes.task.cancel(); throw AccessError.replyTooLarge }
        var data = Data()
        for try await b in bytes {
            data.append(b)
            if data.count > Self.maxReply { bytes.task.cancel(); throw AccessError.replyTooLarge }
        }
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        // Redirects are refused below, so a 3xx arrives here. Never follow it: the next host is not pinned.
        if (300..<400).contains(status) { throw AccessError.redirected }
        let (seenPin, leafPin): (LibraryPin?, LibraryPin?) = { lock.lock(); defer { lock.unlock() }; return (seen[host], leaf[host]) }()
        return AccessResponse(status: status, body: data, selfSignedPin: seenPin, serverPin: leafPin)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    public func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                           completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let host = challenge.protectionSpace.host
        let (d, c) = Self.decide(challenge, pin: pin, allowSelfSigned: allowSelfSigned,
                                 sawLeaf: { got in lock.lock(); leaf[host] = got; lock.unlock() }) { got in lock.lock(); seen[host] = got; lock.unlock() }
        completionHandler(d, c)
    }

    /// Streamed requests ask the task, not the session. Same decision.
    public func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                           completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        urlSession(session, didReceive: challenge, completionHandler: completionHandler)
    }

    /// The trust decision, shared with sync. A saved pin always wins over system trust.
    public static func decide(_ challenge: URLAuthenticationChallenge, pin: LibraryPin?, allowSelfSigned: Bool = false,
                              sawLeaf: (LibraryPin) -> Void = { _ in }, sawSelfSigned: (LibraryPin) -> Void = { _ in })
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else { return (.performDefaultHandling, nil) }
        guard let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first,
              let got = LibraryPin.of(certificate: leaf) else { return (.cancelAuthenticationChallenge, nil) }
        sawLeaf(got)
        if let pin { return pin == got ? (.useCredential, URLCredential(trust: trust)) : (.cancelAuthenticationChallenge, nil) }
        if SecTrustEvaluateWithError(trust, nil) { return (.useCredential, URLCredential(trust: trust)) }
        guard allowSelfSigned else { return (.cancelAuthenticationChallenge, nil) }
        sawSelfSigned(got)
        return (.useCredential, URLCredential(trust: trust))
    }
}

/// A URLSession delegate for sync: the same pin rule and no redirects.
public final class PinnedSessionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let pin: LibraryPin?
    public init(pin: LibraryPin?) { self.pin = pin }
    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
    public func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                           completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        // Sync never trusts a new self-signed key: without a pin it needs a chain the system trusts.
        let (d, c) = PinnedTransport.decide(challenge, pin: pin, allowSelfSigned: false)
        completionHandler(d, c)
    }
    public func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                           completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        urlSession(session, didReceive: challenge, completionHandler: completionHandler)
    }
}

// MARK: - Model

public enum DeviceScope: String, CaseIterable, Codable, Sendable {
    case books, sync, `import`
    public var label: String {
        switch self {
        case .books: return "Read and download books"
        case .sync: return "Sync positions and highlights"
        case .import: return "Add books to the library"
        }
    }
}

public enum AgentOperation: String, CaseIterable, Codable, Sendable {
    case booksDetails = "books.details", booksContents = "books.contents", jacketsDraft = "jackets.draft", pathsDraft = "paths.draft"
    public var title: String {
        switch self {
        case .booksDetails: return "Read book details"
        case .booksContents: return "Read chapter titles"
        case .jacketsDraft: return "Draft jackets"
        case .pathsDraft: return "Draft learning paths"
        }
    }
    public var detail: String {
        switch self {
        case .booksDetails: return "Title, authors, series, language, description and collection names."
        case .booksContents: return "The contents list. Never the chapter text."
        case .jacketsDraft: return "Send jacket drawings for you to accept or skip."
        case .pathsDraft: return "Propose reading paths. Your device checks every step."
        }
    }
    /// What leaves the library: the first two send book details to the agent, and so to its model provider.
    public var sends: Bool { self == .booksDetails || self == .booksContents }
}

/// The grant lengths the design allows. No grant lasts longer than 30 days.
public enum GrantLength: Int, CaseIterable, Sendable {
    case hour = 3600, day = 86400, week = 604800, month = 2_592_000
    public var label: String { [.hour: "1 hour", .day: "1 day", .week: "7 days", .month: "30 days"][self]! }
}

/// This Mac's own pairing, kept in `device.json` (mode 600) beside the library.
public struct PairedDevice: Codable, Equatable, Sendable {
    public var origins: [URL]
    public var pin: LibraryPin?
    public var libraryName: String
    public var deviceID: String
    public var name: String
    public var role: String
    public var scopes: [String]
    public var pairedAt: Date
    var token: Secret
    public var isOwner: Bool { role == "owner" }

    public static func fileURL(root: URL) -> URL { root.appendingPathComponent("device.json") }

    public static func load(root: URL) throws -> PairedDevice? {
        let url = fileURL(root: root)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let mode = (try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int) ?? 0o777
        guard mode & 0o077 == 0 else { throw AccessError.filePermissions(url.path) }
        // A pairing saved by an earlier build has no paired-before record yet. Write it now, before any disconnect.
        try? recordPaired(root: root)
        return try JSONDecoder.access.decode(PairedDevice.self, from: Data(contentsOf: url))
    }

    /// Writes a private temporary file, then renames it, so the token is never readable by others. The paired-before
    /// record is on disk first: if it cannot be written, nothing is saved and pairing reports the error.
    public func save(root: URL) throws {
        try Self.recordPaired(root: root)
        let url = Self.fileURL(root: root)
        let tmp = root.appendingPathComponent(".device-\(UUID().uuidString).json")
        let data = try JSONEncoder.access.encode(self)
        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw AccessError.filePermissions(tmp.path) }
        let ok = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) } == data.count && fsync(fd) == 0
        close(fd)
        guard ok else { try? FileManager.default.removeItem(at: tmp); throw AccessError.filePermissions(tmp.path) }
        guard rename(tmp.path, url.path) == 0 else { try? FileManager.default.removeItem(at: tmp); throw AccessError.filePermissions(url.path) }
        _ = Self.syncDirectory(root)
    }

    /// Deletes the pairing after revoking it. The paired-before record stays, so sync is off and owner screens never
    /// go back to the legacy token. It is checked first: if it is missing and cannot be written, nothing is deleted.
    public static func forget(root: URL) throws {
        try recordPaired(root: root)
        let url = fileURL(root: root)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        _ = syncDirectory(root)
    }

    /// One-way: written before the first device.json and never removed by the app. Its presence in any form, even a
    /// dangling link, counts, so no crash or failed write can turn a paired Mac back into a never-paired one.
    static func recordPaired(root: URL) throws {
        let marker = markerURL(root: root)
        if pairedBefore(root: root) { return }
        func failure() -> AccessError { .pairingRecord(folder: root.path, reason: String(cString: strerror(errno))) }
        let fd = open(marker.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw failure() }
        guard fsync(fd) == 0 else { let e = failure(); close(fd); throw e }
        close(fd)
        guard syncDirectory(root) else { throw failure() }
    }

    static func syncDirectory(_ root: URL) -> Bool {
        let dir = open(root.path, O_RDONLY)
        guard dir >= 0 else { return false }
        defer { close(dir) }
        return fsync(dir) == 0
    }

    static func markerURL(root: URL) -> URL { root.appendingPathComponent("paired-before") }
    /// Whether this Mac ever paired with a library from this folder.
    public static func pairedBefore(root: URL) -> Bool {
        var st = stat()
        return lstat(markerURL(root: root).path, &st) == 0
    }
}

extension ServerConfig {
    /// The sync credential of a paired device. Refuses a pairing without the sync scope.
    public static func paired(_ d: PairedDevice) throws -> ServerConfig {
        guard d.scopes.contains("sync") else {
            throw Problem.unreadable("This Mac is paired without sync. Ask an owner to remove it and pair it again with sync.")
        }
        return ServerConfig(url: d.origins[0], token: d.token.value, deviceID: d.deviceID, pin: d.pin)
    }
}

public struct PairingStart: Sendable, Equatable {
    /// RFC 8628 device code. Kept in memory for polling only; it is never shown.
    let deviceCode: Secret
    public let userCode: String
    public let expires: Date
    public var interval: Int
    /// The key the QR carries: from the operator's library link, else the self-signed key that answered.
    /// Nil when the system trusted the server and no link named a key.
    public let pin: LibraryPin?
    public let origin: URL
    /// The pin came from the operator's library link and the library answered with that key.
    public var pinFromLink = false
    public var qr: String { PairingQR.payload(origin: origin, pin: pin, code: userCode) }
}

public enum PollResult: Sendable, Equatable {
    case pending, slowDown, denied, expired
    case paired(PairedDevice)
}

public struct WaitingPairing: Sendable, Equatable, Identifiable {
    public let id: String
    public let userCode: String
    public let name: String
    public let model: String
    public let clientID: String
    public let ip: String
    /// `lan` or `public`. Any request not from the home network, or with no `via`, needs the owner to hold the device.
    public let via: String
    public let age: TimeInterval
    public let expires: Date?
    public var fromInternet: Bool { via != "lan" }
}

public struct DeviceInfo: Sendable, Equatable, Identifiable {
    public let id: String
    public var name: String
    public let role: String
    public let scopes: [String]
    public let model: String
    public let clientID: String
    public let approvedBy: String
    public let lastSeen: Date?
    public let lastSeenVia: String
    public var isOwner: Bool { role == "owner" }
    public var kind: String { Self.kind(clientID: clientID) }
    public static func kind(clientID: String) -> String {
        switch clientID {
        case "sanguine-phone": return "Phone"
        case "sanguine-desktop": return "Desktop app"
        case "sanguine-reader": return "E-reader"
        default: return clientID.isEmpty ? "Device" : clientID
        }
    }
}

public struct AgentGrant: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let operations: [String]
    public let editions: Int
    public let expires: Date?
    public let connected: Bool
    public let revoked: Bool
    public let last4: String?

    public enum State: String, Sendable { case waiting = "Waiting", connected = "Connected", ended = "Ended", revoked = "Revoked" }
    public func state(now: Date = Date()) -> State {
        if revoked { return .revoked }
        if let e = expires, e <= now { return .ended }
        return connected ? .connected : .waiting
    }
}

/// A connect code, shown once. Not a token: the agent exchanges it once within 10 minutes.
public struct ConnectCode: Sendable, Equatable {
    public let code: String
    public let shownAt: Date
    public var display: String { UserCode.display(code) }
    public var expires: Date { shownAt.addingTimeInterval(600) }
}

public enum AccessError: Error, Equatable, CustomStringConvertible {
    case badAddress, insecure, unreachable(String), pinChanged, filePermissions(String)
    case ownerOnly, unauthorized, notFound, ended, tooMany, lastOwner, setupRequired, heldRequired, conflict
    case server(Int, String)
    case redirected, badSetupCode, setupClosed, setupLocked, replyTooLarge
    /// The paired-before record could not be saved in this folder, for this reason. Nothing changed.
    case pairingRecord(folder: String, reason: String)
    /// The TLS key is not the expected one: the library link's, the saved one, or the one the library names.
    case keyMismatch(expected: LibraryPin, got: LibraryPin)
    /// A self-signed key on an address that is not local or private, with no library link to check it.
    case untrustedKey
    /// The library allows this only at the server itself (`local_only`), such as setup or owner changes.
    case localOnly
    /// The pinned key matched, but macOS does not trust the chain, so App Transport Security closed the connection.
    case appRefusesKey(String)
    /// The library's answer does not list the address of the library link.
    case originMismatch(String)

    public var description: String {
        switch self {
        case .badAddress: return "That is not a library address. Type a name such as books.example.org, or paste the library link from the server operator."
        case .insecure: return "Pairing needs HTTPS. Plain HTTP works only on this Mac (loopback)."
        case .unreachable(let why): return "No Sanguine library answered. \(why)"
        case .pinChanged: return "The library named another key than the one this Mac checked. Nothing was saved. Check the address and library link with the server operator, then pair again."
        case .filePermissions(let p): return "The access file \(p) must be private to you (chmod 600)."
        case .pairingRecord(let folder, let reason):
            return "This Mac could not save its pairing record in \(folder): \(reason). Nothing was changed. Make that folder writable for your user, then try again."
        case .keyMismatch(let want, let got):
            return "The library answered with another key than this Mac expects, so this Mac sent nothing more.\nExpected \(want.grouped.prefix(19))…\nIt answered with \(got.grouped.prefix(19))…\nCheck the address and library link with the server operator. If the library has a new key, pair again."
        case .untrustedKey:
            return "This address uses a key that macOS does not trust. Paste the library link from the server operator, which names the key."
        case .originMismatch(let o):
            return "The library does not list \(o) as its address. Nothing was saved. Check the library link with the server operator."
        case .appRefusesKey(let h):
            return "The library at \(h) answered with the expected key, but macOS does not trust its certificate, so Sanguine cannot connect. Ask the server operator for the library's certificate authority (ca.pem), trust it on this Mac, then try again."
        case .localOnly:
            return "This library allows that only at the server itself. The operator does it on the server terminal."
        case .ownerOnly: return "Only an owner device can do this. Readers can never approve or remove devices, or manage agents."
        case .unauthorized: return "The library no longer accepts this Mac's access. Pair it again."
        case .notFound: return "No device is waiting with that code."
        case .ended: return "That request is no longer open. Ask the device for a new code."
        case .tooMany: return "Too many tries. Wait, then try again. The library limits new requests for up to an hour."
        case .lastOwner: return "This is the only owner. Add another owner before you remove it."
        case .setupRequired: return "This library has no owner yet. Set it up from the server first."
        case .heldRequired: return "This request came over the internet. Confirm that you hold the device."
        case .conflict: return "Another decision was already made for this request."
        case .redirected: return "The library answered with a redirect. Sanguine does not follow redirects. Use the library's own address."
        case .replyTooLarge: return "The library sent a reply that is too large. Nothing was saved."
        case .badSetupCode: return "That is not the setup code on the server terminal."
        case .setupClosed: return "Setup is closed. It works once, for 15 minutes. Restart the server with --add-owner for a new code."
        case .setupLocked: return "Setup is locked after 5 wrong codes. Restart the server with --add-owner."
        case .server(let code, let msg): return msg.isEmpty ? "The library answered \(code)." : "The library answered \(code): \(msg)."
        }
    }
}

extension JSONDecoder {
    static var access: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }
}

extension JSONEncoder {
    static var access: JSONEncoder { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys, .prettyPrinted]; return e }
}

// MARK: - Client

/// Calls one library. Device calls need no token; owner calls need an owner device token or the legacy token.
public final class AccessClient: @unchecked Sendable {
    #if os(iOS)
    public static let clientID = "sanguine-phone"
    #else
    public static let clientID = "sanguine-desktop"
    #endif
    public let origin: URL
    let transport: AccessTransport
    let token: Secret?
    /// The key the operator's library link names. Pairing then trusts only that key, from the first request.
    let linkPin: LibraryPin?

    public init(origin: URL, token: Secret?, transport: AccessTransport, linkPin: LibraryPin? = nil) {
        self.origin = origin
        self.token = token
        self.transport = transport
        self.linkPin = linkPin
    }

    /// The owner client for this Mac's own pairing.
    public convenience init(device: PairedDevice, transport: AccessTransport? = nil) {
        self.init(origin: device.origins[0], token: device.token, transport: transport ?? PinnedTransport(pin: device.pin))
    }

    /// The owner client for the legacy `SANGUINE_TOKEN` in server.json, which counts as owner during migration.
    public convenience init(legacy config: ServerConfig, transport: AccessTransport? = nil) {
        self.init(origin: config.url, token: Secret(config.token), transport: transport ?? PinnedTransport(pin: nil))
    }

    /// The owner credential on this Mac: an owner pairing in device.json, else the legacy token in server.json.
    /// The legacy token counts only on a Mac that never paired (see `legacyAllowed`). Nil when this Mac is a reader,
    /// disconnected, or has neither. Other owner screens share this, so no caller handles a token.
    public static func owner(paired: PairedDevice?, legacy: ServerConfig?, root: URL, transport: ((LibraryPin?) -> AccessTransport)? = nil) -> AccessClient? {
        if let paired, paired.isOwner { return AccessClient(device: paired, transport: transport?(paired.pin)) }
        if let legacy, legacyAllowed(root: root) { return AccessClient(legacy: legacy, transport: transport?(nil)) }
        return nil
    }

    /// The owner client for this Mac's library folder. The one entry point for owner screens: it reads device.json and
    /// server.json itself and applies the rule above, including an unreadable device.json and a disconnected Mac.
    public static func owner(root: URL, transport: ((LibraryPin?) -> AccessTransport)? = nil) -> AccessClient? {
        owner(paired: try? PairedDevice.load(root: root), legacy: try? ServerConfig.loadLegacy(root: root), root: root, transport: transport)
    }

    /// Same rule as `ServerConfig.load`: once this Mac has paired (device.json exists, readable or not, or the
    /// paired-before record does), the legacy token is never sent again, not even for owner screens.
    public static func legacyAllowed(root: URL) -> Bool {
        !FileManager.default.fileExists(atPath: PairedDevice.fileURL(root: root).path) && !PairedDevice.pairedBefore(root: root)
    }

    /// One owner request with this client's token and pin. JSON in and out.
    public func send(_ method: String, _ path: String, query: [URLQueryItem] = [], json: Data? = nil) async throws -> (status: Int, body: Data) {
        var r = AccessRequest(method: method, path: path, query: query)
        r.json = json
        r.token = token
        do { let a = try await transport.send(r, to: origin); return (a.status, a.body) }
        catch let e as URLError { throw AccessError.unreachable(e.localizedDescription) }
    }

    static func formBody(_ pairs: [(String, String)]) -> Data {
        var allowed = CharacterSet.alphanumerics; allowed.insert(charactersIn: "-._~")
        return Data(pairs.map { "\($0.0)=\($0.1.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }.joined(separator: "&").utf8)
    }

    private func call(_ method: String, _ path: String, query: [URLQueryItem] = [], json: [String: Any]? = nil,
                      form: [(String, String)]? = nil, auth: Bool = true) async throws -> AccessResponse {
        var r = AccessRequest(method: method, path: path, query: query)
        r.form = form
        if let json { r.json = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]) }
        if auth { r.token = token }
        do { return try await transport.send(r, to: origin) }
        catch let e as URLError { throw AccessError.unreachable(e.code == .cancelled ? "Its key did not match the saved key." : e.localizedDescription) }
    }

    static func object(_ d: Data) -> [String: Any] { (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:] }

    /// Maps the documented error answers: OAuth routes send `error`, `/v1` routes send `code`.
    /// The message comes from those fields and `message` only.
    static func failure(_ r: AccessResponse) -> AccessError {
        let o = object(r.body), e = (o["error"] as? String) ?? (o["code"] as? String) ?? ""
        switch (r.status, e) {
        case (_, "local_only"): return .localOnly
        case (_, "owner_only"), (403, "forbidden"): return .ownerOnly
        case (_, "setup_required"): return .setupRequired
        case (_, "last_owner"): return .lastOwner
        case (401, _): return .unauthorized
        case (404, _): return .notFound
        case (410, _): return .ended
        case (429, _): return .tooMany
        case (422, let x) where x.contains("held"): return .heldRequired
        case (409, _): return .conflict
        default:
            let m = o["message"] as? String ?? ""
            let msg = m.isEmpty || m == e ? e : e.isEmpty ? m : "\(e), \(m)"
            return .server(r.status, String(msg.prefix(160)))
        }
    }

    static func date(_ v: Any?) -> Date? {
        guard let s = v as? String else { return nil }
        let f = ISO8601DateFormatter()
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s)
    }

    static func flag(_ v: Any?) -> Bool {
        if let b = v as? Bool { return b }
        if let s = v as? String { return !s.isEmpty }
        if let n = v as? NSNumber { return n.intValue != 0 }
        return false
    }

    static func text(_ v: Any?, max: Int = 64) -> String {
        guard let s = v as? String else { return "" }
        let clean = s.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && !(0x202A...0x202E).contains($0.value) && !(0x2066...0x2069).contains($0.value) }
        return String(String(String.UnicodeScalarView(clean)).prefix(max))
    }

    // MARK: This Mac asks (RFC 8628)

    public func requestCode(name: String, model: String) async throws -> PairingStart {
        guard origin.scheme == "https" || LibraryOrigin.isLoopback(origin.host ?? "") else { throw AccessError.insecure }
        let r = try await call("POST", "oauth/device_authorization",
                               form: [("client_id", Self.clientID), ("device_name", String(name.prefix(64))), ("device_model", String(model.prefix(64)))],
                               auth: false)
        guard r.status == 200 else { throw Self.failure(r) }
        let o = Self.object(r.body)
        guard let dc = o["device_code"] as? String, let uc = o["user_code"] as? String, let code = UserCode.normalize(uc) else {
            throw AccessError.server(r.status, "the answer has no code")
        }
        let life = (o["expires_in"] as? NSNumber)?.doubleValue ?? 600
        // With a link, the transport refused any other key, so the key that answered is the link's.
        if let linkPin, let got = r.serverPin, got != linkPin { throw AccessError.keyMismatch(expected: linkPin, got: got) }
        var start = PairingStart(deviceCode: Secret(dc), userCode: code, expires: Date().addingTimeInterval(min(life, 600)),
                                 interval: max((o["interval"] as? NSNumber)?.intValue ?? 5, 1), pin: linkPin ?? r.selfSignedPin, origin: origin)
        start.pinFromLink = linkPin != nil
        return start
    }

    public func poll(_ start: PairingStart) async throws -> PollResult {
        if start.expires <= Date() { return .expired }
        let r = try await call("POST", "oauth/token", form: [("grant_type", "urn:ietf:params:oauth:grant-type:device_code"),
                                                             ("device_code", start.deviceCode.value), ("client_id", Self.clientID)], auth: false)
        let o = Self.object(r.body)
        if r.status != 200 {
            switch o["error"] as? String ?? "" {
            case "authorization_pending": return .pending
            case "slow_down": return .slowDown
            case "access_denied": return .denied
            case "expired_token", "invalid_grant": return .expired
            default: throw Self.failure(r)
            }
        }
        guard let tok = o["access_token"] as? String, tok.hasPrefix("sgd_"),
              let s = o["sanguine"] as? [String: Any], let id = s["device_id"] as? String else {
            throw AccessError.server(r.status, "the answer has no device token")
        }
        let lib = s["library"] as? [String: Any] ?? [:]
        let libPin = (lib["pin"] as? String).flatMap(LibraryPin.init)
        // A self-signed key must be the library's own key, the one the QR showed.
        if let seen = r.selfSignedPin ?? start.pin, seen != libPin { throw AccessError.pinChanged }
        // Sync pins the advertised key on every connection. A library that names a key other than the one it serves
        // (for example a proxy with its own certificate) would pair, then never sync. Refuse it now.
        if let libPin, let got = r.serverPin, got != libPin { throw AccessError.keyMismatch(expected: libPin, got: got) }
        let named = (lib["origins"] as? [String] ?? []).compactMap(LibraryOrigin.parse)
        // A link names the library's configured address. The library must name it too, or the link is for another one.
        if start.pinFromLink && !named.contains(origin) { throw AccessError.originMismatch(origin.absoluteString) }
        var origins = [origin]
        for u in named where !origins.contains(u) { origins.append(u) }
        return .paired(PairedDevice(origins: origins, pin: libPin, libraryName: Self.text(lib["name"]).isEmpty ? (origin.host ?? "Library") : Self.text(lib["name"]),
                                    deviceID: id, name: Self.text(s["name"]), role: s["role"] as? String ?? "reader",
                                    scopes: s["scopes"] as? [String] ?? [], pairedAt: Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down)),
                                    token: Secret(tok)))
    }

    /// Spends the server's one-time setup code on this Mac's waiting request, which makes it an owner.
    /// The caller then polls `start` as usual. The setup code is never stored.
    public func setup(code setupCode: String, for start: PairingStart) async throws {
        guard let sc = UserCode.normalize(setupCode) else { throw AccessError.badSetupCode }
        let r = try await call("POST", "v1/setup", json: ["setup_code": sc, "user_code": start.userCode], auth: false)
        guard r.status == 200 else {
            let e = (Self.object(r.body)["error"] as? String) ?? (Self.object(r.body)["code"] as? String) ?? ""
            switch (r.status, e) {
            case (403, "invalid_code"): throw AccessError.badSetupCode
            case (_, "local_only"): throw AccessError.localOnly
            case (403, _): throw AccessError.setupClosed
            case (429, _): throw AccessError.setupLocked
            default: throw Self.failure(r)
            }
        }
    }

    /// RFC 7009: this Mac removes itself. The caller then forgets the file.
    public func revokeSelf() async throws {
        guard let token else { return }
        let r = try await call("POST", "oauth/revoke", form: [("token", token.value), ("token_type_hint", "access_token"), ("client_id", Self.clientID)], auth: false)
        guard r.status == 200 || r.status == 204 else { throw Self.failure(r) }
    }

    // MARK: Owner: pairings and devices

    public func lookup(code: String) async throws -> WaitingPairing {
        guard let c = UserCode.normalize(code) else { throw AccessError.notFound }
        let r = try await call("GET", "v1/pairings", query: [URLQueryItem(name: "code", value: c)])
        guard r.status == 200 else { throw Self.failure(r) }
        let o = Self.object(r.body)
        guard let id = (o["id"] as? String) ?? (o["id"] as? NSNumber)?.stringValue else { throw AccessError.server(200, "the answer has no request") }
        return WaitingPairing(id: id, userCode: UserCode.normalize(o["user_code"] as? String ?? c) ?? c, name: Self.text(o["name"]),
                              model: Self.text(o["model"]), clientID: Self.text(o["client_id"]), ip: Self.text(o["ip"], max: 45),
                              via: o["via"] as? String ?? "", age: (o["age"] as? NSNumber)?.doubleValue ?? 0, expires: Self.date(o["expires_at"]))
    }

    public func approve(_ p: WaitingPairing, name: String, scopes: [DeviceScope], held: Bool) async throws {
        var s = scopes.map(\.rawValue)
        if !s.contains("books") { s.insert("books", at: 0) }
        let r = try await call("POST", "v1/pairings/\(p.id)/approve", json: ["name": String(name.prefix(64)), "scopes": s, "held": held])
        guard (200..<300).contains(r.status) else { throw Self.failure(r) }
    }

    public func deny(_ p: WaitingPairing) async throws {
        let r = try await call("POST", "v1/pairings/\(p.id)/deny", json: [:])
        guard (200..<300).contains(r.status) else { throw Self.failure(r) }
    }

    public func devices() async throws -> [DeviceInfo] {
        let r = try await call("GET", "v1/devices")
        guard r.status == 200 else { throw Self.failure(r) }
        return (Self.object(r.body)["devices"] as? [[String: Any]] ?? []).compactMap { d in
            guard let id = (d["id"] as? String) ?? (d["id"] as? NSNumber)?.stringValue else { return nil }
            return DeviceInfo(id: id, name: Self.text(d["name"]), role: d["role"] as? String ?? "reader", scopes: d["scopes"] as? [String] ?? [],
                              model: Self.text(d["model"]), clientID: Self.text(d["client_id"]), approvedBy: Self.text(d["approved_by"]),
                              lastSeen: Self.date(d["last_seen_at"]), lastSeenVia: Self.text(d["last_seen_via"]))
        }
    }

    public func rename(_ id: String, to name: String) async throws {
        let r = try await call("PATCH", "v1/devices/\(id)", json: ["name": String(name.prefix(64))])
        guard (200..<300).contains(r.status) else { throw Self.failure(r) }
    }

    /// Revokes a device. A repeat gets 204 again; the only owner gets `lastOwner`.
    public func remove(_ id: String) async throws {
        let r = try await call("DELETE", "v1/devices/\(id)")
        guard (200..<300).contains(r.status) || r.status == 404 else { throw Self.failure(r) }
    }

    // MARK: Owner: agent grants

    static func grant(_ g: [String: Any]) -> AgentGrant? {
        guard let id = (g["id"] as? String) ?? (g["id"] as? NSNumber)?.stringValue else { return nil }
        let eds = (g["editions"] as? NSNumber)?.intValue ?? (g["editions"] as? [Any])?.count ?? 0
        let tail = (g["last4"] as? String).map { String($0.suffix(4)) }
        return AgentGrant(id: id, name: text(g["name"], max: 40), operations: g["operations"] as? [String] ?? [], editions: eds,
                          expires: date(g["expires"]), connected: flag(g["connected"]), revoked: flag(g["revoked"]),
                          last4: tail?.isEmpty == false ? tail : nil)
    }

    public func agents() async throws -> [AgentGrant] {
        let r = try await call("GET", "v1/agents")
        guard r.status == 200 else { throw Self.failure(r) }
        return (Self.object(r.body)["agents"] as? [[String: Any]] ?? []).compactMap(Self.grant)
    }

    /// Creates a grant for a fixed list of editions (64-hex digests). The code comes back once.
    public func createGrant(name: String, operations: [AgentOperation], editions: [String], length: GrantLength) async throws -> (ConnectCode, AgentGrant?) {
        let r = try await call("POST", "v1/agents", json: ["name": String(name.prefix(40)), "operations": operations.map(\.rawValue),
                                                           "editions": editions, "expires_in": length.rawValue])
        guard r.status == 201 || r.status == 200 else { throw Self.failure(r) }
        let o = Self.object(r.body)
        guard let c = o["code"] as? String, let code = UserCode.normalize(c) else { throw AccessError.server(r.status, "the answer has no connect code") }
        return (ConnectCode(code: code, shownAt: Date()), (o["grant"] as? [String: Any]).flatMap(Self.grant))
    }

    public func revokeGrant(_ id: String, discardDrafts: Bool) async throws {
        let r = try await call("DELETE", "v1/agents/\(id)", query: discardDrafts ? [URLQueryItem(name: "discardDrafts", value: "1")] : [])
        guard (200..<300).contains(r.status) || r.status == 404 else { throw Self.failure(r) }
    }
}
