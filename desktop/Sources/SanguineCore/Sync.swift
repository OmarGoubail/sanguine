import Foundation

/// Where the library server is. Read from a private file outside the app, never bundled:
/// `SANGUINE_SERVER_CONFIG`, else `<library root>/server.json`:
///   {"url": "http://host:port", "tokenFile": "/absolute/path/to/token"}
/// The token file must not be readable by group or others.
public struct ServerConfig: Sendable {
    public let url: URL
    let token: String

    /// Loopback, RFC 1918, Tailscale (100.64.0.0/10, *.ts.net) and .local hosts.
    public static func isPrivateHost(_ host: String) -> Bool {
        let h = host.lowercased()
        if h == "localhost" || h.hasSuffix(".ts.net") || h.hasSuffix(".local") { return true }
        let parts = h.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4, parts.allSatisfy({ (0...255).contains($0) }) else { return false }
        switch (parts[0], parts[1]) {
        case (127, _), (10, _), (192, 168): return true
        case (172, 16...31): return true
        case (100, 64...127): return true
        default: return false
        }
    }

    public enum Problem: Error, CustomStringConvertible {
        case unreadable(String)
        case tokenPermissions(String)

        public var description: String {
            switch self {
            case .unreadable(let why): return why
            case .tokenPermissions(let path): return "The token file \(path) must be private (chmod 600)."
            }
        }
    }

    /// Nil when no configuration exists: the app then works only with local files.
    public static func load(root: URL) throws -> ServerConfig? {
        let env = ProcessInfo.processInfo.environment["SANGUINE_SERVER_CONFIG"]
        let path = (env?.isEmpty == false) ? URL(fileURLWithPath: env!) : root.appendingPathComponent("server.json")
        guard FileManager.default.fileExists(atPath: path.path) else { return nil }
        guard let data = try? Data(contentsOf: path),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let urlText = obj["url"] as? String, let url = URL(string: urlText),
              url.scheme == "http" || url.scheme == "https", url.host != nil,
              let tokenPath = obj["tokenFile"] as? String, tokenPath.hasPrefix("/")
        else { throw Problem.unreadable("The server configuration at \(path.path) is not valid.") }
        if url.scheme == "http" && !isPrivateHost(url.host!) {
            throw Problem.unreadable("Plain HTTP is allowed only for loopback, private or Tailscale addresses. Use HTTPS for \(url.host!).")
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: tokenPath)
        guard let mode = attrs?[.posixPermissions] as? Int else { throw Problem.unreadable("The token file is missing.") }
        if mode & 0o077 != 0 { throw Problem.tokenPermissions(tokenPath) }
        guard let raw = try? String(contentsOfFile: tokenPath, encoding: .utf8) else { throw Problem.unreadable("The token file is unreadable.") }
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, !token.contains(where: { $0.isNewline || $0 == " " }) else { throw Problem.unreadable("The token file is empty.") }
        return ServerConfig(url: url, token: token)
    }
}

/// A book the server lists. Display text is cleaned: the server passes on untrusted EPUB metadata.
public struct ServerBook: Codable, Equatable, Sendable, Identifiable {
    public let id: Int
    public var uuid: String
    public var title: String
    public var authors: String
    public var digest: String
    public var edition: String
    public var progressID: String
    public var size: Int
    public var trashed: Bool
}

/// The confirmed progress head the server last reported for an edition.
public struct ProgressHead: Codable, Equatable, Sendable {
    public var revision: Int
    public var progress: String?
    public var percentage: Double?
    public var device: String?
}

/// One progress choice waiting for the server. `body` is sent byte for byte on every retry.
public struct PendingOperation: Codable, Equatable, Sendable {
    public var operationID: String
    public var progress: String
    public var percentage: Double
    public var baseRevision: Int
    public var body: Data

    public init(operationID: String, progress: String, percentage: Double, baseRevision: Int, body: Data) {
        self.operationID = operationID
        self.progress = progress
        self.percentage = percentage
        self.baseRevision = baseRevision
        self.body = body
    }
}

/// Two positions for one edition that the reader must choose between. Nothing is overwritten until then.
public struct PositionConflict: Codable, Equatable, Sendable {
    public var mine: String
    public var minePercentage: Double
    public var theirs: String?
    public var theirsPercentage: Double?
    public var theirsDevice: String?
}

/// Everything sync keeps between launches, written atomically with the change cursor.
public struct SyncState: Codable, Equatable, Sendable {
    public var deviceID = "mac-" + UUID().uuidString.lowercased()
    public var cursor: String?
    public var books: [Int: ServerBook] = [:]
    /// By progressID.
    public var heads: [String: ProgressHead] = [:]
    /// Sent but unconfirmed, by progressID. Retried with the same operation ID.
    public var inflight: [String: PendingOperation] = [:]
    /// The latest unsent choice, by progressID. Coalesced until it gets an operation ID.
    public var queued: [String: QueuedChoice] = [:]
    public var conflicts: [String: PositionConflict] = [:]
    /// Operation IDs whose review records already became conflicts, so a replay does not raise them again.
    public var reviewed: [String] = []
    /// Annotation heads from the change log, including other readers' formats, by entity ID.
    public var annotations: [String: AnnotationHead] = [:]
    /// The server revision each local highlight reflects. Sent as `baseRevision`.
    public var annBase: [String: Int] = [:]
    public var annQueued: [String: QueuedAnnotation] = [:]
    public var annInflight: [String: PendingAnnotation] = [:]
    public var annConflicts: [String: AnnotationConflict] = [:]
    /// Entities whose head moved since the app last looked.
    public var annChanged: [String] = []
    public var lastSync: Date?

    public struct QueuedChoice: Codable, Equatable, Sendable {
        public var progress: String
        public var percentage: Double
    }

    public init() {}

    enum CodingKeys: String, CodingKey { case deviceID, cursor, books, heads, inflight, queued, conflicts, reviewed, lastSync,
                                                annotations, annBase, annQueued, annInflight, annConflicts, annChanged }

    /// Missing keys take their defaults, so older state files still load.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        deviceID = try c.decodeIfPresent(String.self, forKey: .deviceID) ?? deviceID
        cursor = try c.decodeIfPresent(String.self, forKey: .cursor)
        books = try c.decodeIfPresent([Int: ServerBook].self, forKey: .books) ?? [:]
        heads = try c.decodeIfPresent([String: ProgressHead].self, forKey: .heads) ?? [:]
        inflight = try c.decodeIfPresent([String: PendingOperation].self, forKey: .inflight) ?? [:]
        queued = try c.decodeIfPresent([String: QueuedChoice].self, forKey: .queued) ?? [:]
        conflicts = try c.decodeIfPresent([String: PositionConflict].self, forKey: .conflicts) ?? [:]
        reviewed = try c.decodeIfPresent([String].self, forKey: .reviewed) ?? []
        lastSync = try c.decodeIfPresent(Date.self, forKey: .lastSync)
        annotations = try c.decodeIfPresent([String: AnnotationHead].self, forKey: .annotations) ?? [:]
        annBase = try c.decodeIfPresent([String: Int].self, forKey: .annBase) ?? [:]
        annQueued = try c.decodeIfPresent([String: QueuedAnnotation].self, forKey: .annQueued) ?? [:]
        annInflight = try c.decodeIfPresent([String: PendingAnnotation].self, forKey: .annInflight) ?? [:]
        annConflicts = try c.decodeIfPresent([String: AnnotationConflict].self, forKey: .annConflicts) ?? [:]
        annChanged = try c.decodeIfPresent([String].self, forKey: .annChanged) ?? []
    }

    mutating func noteReviewed(_ id: String) {
        guard !id.isEmpty else { return }
        reviewed.append(id)
        if reviewed.count > 500 { reviewed.removeFirst(reviewed.count - 500) }
    }
}

public enum SyncError: Error, CustomStringConvertible {
    case offline(String)
    case http(Int, String)
    case malformed(String)

    public var description: String {
        switch self {
        case .offline(let why): return "Offline: \(why)"
        case .http(let code, let message): return "Server \(code): \(message)"
        case .malformed(let why): return "Unreadable server reply: \(why)"
        }
    }

    /// Codes worth retrying with the same operation ID: rate limits and server failures.
    public static func transient(_ code: Int) -> Bool { code == 429 || code >= 500 }
}

/// HTTP client for the Sanguine library server, following docs/reading-position.md.
public final class SyncClient: @unchecked Sendable {
    public let config: ServerConfig
    public let statePath: URL
    public private(set) var state: SyncState
    private let session: URLSession
    private let lock = NSLock()

    public init(config: ServerConfig, root: URL) {
        self.config = config
        statePath = root.appendingPathComponent("sync.json")
        state = (try? JSONDecoder.sanguine.decode(SyncState.self, from: Data(contentsOf: statePath))) ?? SyncState()
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 20
        c.timeoutIntervalForResource = 600
        c.httpCookieStorage = nil
        c.urlCache = nil
        session = URLSession(configuration: c)
        if !FileManager.default.fileExists(atPath: statePath.path) { try? save() }
    }

    public func snapshot() -> SyncState { lock.lock(); defer { lock.unlock() }; return state }

    func mutateState(_ f: (inout SyncState) -> Void) throws {
        lock.lock()
        f(&state)
        let copy = state
        lock.unlock()
        let data = try JSONEncoder.sanguine.encode(copy)
        try data.write(to: statePath, options: [.atomic])
    }

    private func save() throws { try mutateState { _ in } }

    // MARK: Requests

    public func request(_ method: String, _ path: String, query: [URLQueryItem] = [], body: Data? = nil) async throws -> (Int, Data) {
        var comps = URLComponents(url: config.url.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { comps.queryItems = query }
        var req = URLRequest(url: comps.url!)
        req.httpMethod = method
        req.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
        if let body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        do {
            let (data, resp) = try await session.data(for: req)
            return ((resp as? HTTPURLResponse)?.statusCode ?? 0, data)
        } catch {
            throw SyncError.offline(error.localizedDescription)
        }
    }

    public static func message(_ data: Data) -> String {
        ((try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String) ?? ""
    }

    // MARK: Catalog

    /// Lists every live book, page by page.
    public func refreshCatalog() async throws {
        var offset = 0
        var found: [Int: ServerBook] = [:]
        while true {
            let (code, data) = try await request("GET", "v1/books", query: [.init(name: "limit", value: "100"), .init(name: "offset", value: "\(offset)")])
            guard code == 200 else { throw SyncError.http(code, Self.message(data)) }
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let items = obj["items"] as? [[String: Any]] else { throw SyncError.malformed("book list") }
            for item in items { if let b = Self.book(item) { found[b.id] = b } }
            offset += items.count
            let total = obj["total"] as? Int ?? 0
            if items.isEmpty || offset >= total || offset > 100_000 { break }
        }
        try mutateState { $0.books = found }
    }

    static func book(_ j: [String: Any]) -> ServerBook? {
        guard let id = j["id"] as? Int, let digest = j["digest"] as? String, digest.count == 64,
              digest.allSatisfy({ $0.isHexDigit }),
              let edition = j["edition"] as? String, let pid = j["progressID"] as? String else { return nil }
        let authors = (j["authors"] as? [String] ?? []).prefix(8).joined(separator: ", ")
        return ServerBook(id: id, uuid: j["uuid"] as? String ?? "",
                          title: EPUBMetadata.clean(j["title"] as? String ?? "Untitled"),
                          authors: EPUBMetadata.clean(authors), digest: digest.lowercased(), edition: edition,
                          progressID: pid, size: j["size"] as? Int ?? 0, trashed: j["trashed"] as? Bool ?? false)
    }

    /// Downloads the original EPUB to a temporary file. The caller admits it to the library, which checks its digest.
    public func download(_ book: ServerBook, into dir: URL) async throws -> URL {
        var req = URLRequest(url: config.url.appendingPathComponent("v1/books/\(book.id)/epub"))
        req.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
        let tmp: URL, resp: URLResponse
        do { (tmp, resp) = try await session.download(for: req) } catch { throw SyncError.offline(error.localizedDescription) }
        let dest = dir.appendingPathComponent("download-\(UUID().uuidString).epub")
        try FileManager.default.moveItem(at: tmp, to: dest)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            try? FileManager.default.removeItem(at: dest)
            throw SyncError.http(code, "download failed")
        }
        return dest
    }

    // MARK: Changes

    /// Pulls the change log to its end. Each page is applied and saved together with its cursor.
    /// Returns the progressIDs whose confirmed head moved because of another device.
    @discardableResult
    public func pull() async throws -> Set<String> {
        var moved = Set<String>()
        var replays = 0
        while true {
            var query = [URLQueryItem(name: "limit", value: "100")]
            if let c = snapshot().cursor { query.append(.init(name: "after", value: c)) }
            let (code, data) = try await request("GET", "v1/changes", query: query)
            if code == 410 {
                // Replay from the start. Keep the queued and in-flight choices.
                replays += 1
                if replays > 2 { throw SyncError.http(410, "replay loop") }
                try mutateState { $0.cursor = nil }
                continue
            }
            guard code == 200 else { throw SyncError.http(code, Self.message(data)) }
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let items = obj["items"] as? [[String: Any]], let cursor = obj["cursor"] as? String else {
                throw SyncError.malformed("changes")
            }
            try mutateState { s in
                for item in items { if let id = Self.apply(item, to: &s) { moved.insert(id) } }
                s.cursor = cursor
                s.lastSync = Date()
            }
            if !(obj["more"] as? Bool ?? false) { break }
        }
        return moved
    }

    /// Applies one change. Returns a progressID when another device moved its chosen position.
    static func apply(_ c: [String: Any], to s: inout SyncState) -> String? {
        guard let kind = c["kind"] as? String, let revision = c["revision"] as? Int,
              let entity = c["entityID"] as? String else { return nil }
        let data = c["data"] as? [String: Any] ?? [:]
        switch kind {
        case "edition":
            let deleted = c["deleted"] as? Bool ?? false
            if let id = data["id"] as? Int {
                if deleted { s.books[id]?.trashed = true }
                else if var b = s.books[id] {
                    b.trashed = false
                    if let d = data["digest"] as? String { b.digest = d.lowercased() }
                    if let p = data["progressID"] as? String { b.progressID = p }
                    b.edition = (c["edition"] as? String) ?? b.edition
                    s.books[id] = b
                } else if let d = data["digest"] as? String, let p = data["progressID"] as? String {
                    s.books[id] = ServerBook(id: id, uuid: data["uuid"] as? String ?? "",
                                             title: EPUBMetadata.clean(data["title"] as? String ?? "Untitled"), authors: "",
                                             digest: d.lowercased(), edition: (c["edition"] as? String) ?? entity,
                                             progressID: p, size: 0, trashed: false)
                }
            }
            return nil
        case "annotation":
            applyAnnotation(c, entity: entity.lowercased(), revision: revision, to: &s)
            return nil
        case "progress":
            let conflictOnly = c["conflictOnly"] as? Bool ?? false
            if conflictOnly {
                // Our own stale choice kept for review: make it a visible conflict, never a silent loss.
                let op = c["operationID"] as? String ?? ""
                if (c["device"] as? String) == s.deviceID, s.conflicts[entity] == nil, !s.reviewed.contains(op),
                   let cand = (data["candidate"] as? [String: Any])?["patch"] as? [String: Any],
                   let p = cand["progress"] as? String {
                    let head = s.heads[entity]
                    s.conflicts[entity] = PositionConflict(mine: p, minePercentage: (cand["percentage"] as? NSNumber)?.doubleValue ?? 0,
                                                           theirs: head?.progress, theirsPercentage: head?.percentage, theirsDevice: head?.device)
                    s.noteReviewed(op)
                }
                return nil
            }
            let chosen = data["chosen"] as? [String: Any]
            let head = ProgressHead(revision: revision, progress: chosen?["progress"] as? String,
                                    percentage: (chosen?["percentage"] as? NSNumber)?.doubleValue,
                                    device: chosen?["device"] as? String)
            if let old = s.heads[entity], old.revision >= revision { return nil }
            s.heads[entity] = head
            let ours = (c["device"] as? String) == s.deviceID
            if ours { return nil }
            // Another device chose while this Mac has an unconfirmed choice: keep both for the reader.
            let pending = s.inflight[entity].map { ($0.progress, $0.percentage) } ?? s.queued[entity].map { ($0.progress, $0.percentage) }
            if let (p, pct) = pending, p != head.progress {
                s.conflicts[entity] = PositionConflict(mine: p, minePercentage: pct, theirs: head.progress,
                                                       theirsPercentage: head.percentage, theirsDevice: head.device)
                s.queued[entity] = nil
            }
            return entity
        default:
            return nil
        }
    }

    // MARK: Choosing a position

    /// Records a deliberate reading position. Coalesces with any choice not yet sent.
    public func choose(_ book: ServerBook, progress: String, percentage: Double) throws {
        guard Position.isStorable(progress) else { return }
        try mutateState { s in
            if s.conflicts[book.progressID] != nil { return }
            s.queued[book.progressID] = .init(progress: progress, percentage: percentage)
        }
    }

    /// Resolves a conflict. `keepMine` sends this Mac's position against the current head; otherwise the other
    /// device's position stands and nothing is sent.
    public func resolve(_ book: ServerBook, keepMine: Bool) throws {
        try mutateState { s in
            guard let c = s.conflicts[book.progressID] else { return }
            s.conflicts[book.progressID] = nil
            s.inflight[book.progressID] = nil
            s.queued[book.progressID] = keepMine ? .init(progress: c.mine, percentage: c.minePercentage) : nil
        }
    }

    /// Sends in-flight choices again, then queued ones. Stops at the first network failure.
    public func push() async throws {
        try await pushAnnotations()
        let snap = snapshot()
        for pid in Set(snap.inflight.keys).union(snap.queued.keys).sorted() {
            guard let book = snapshot().books.values.first(where: { $0.progressID == pid }) else { continue }
            try await pushOne(book)
        }
    }

    func pushOne(_ book: ServerBook) async throws {
        let pid = book.progressID
        var op = snapshot().inflight[pid]
        if op == nil {
            let s = snapshot()
            guard s.conflicts[pid] == nil, let q = s.queued[pid] else { return }
            let id = UUID().uuidString.lowercased()
            let base = s.heads[pid]?.revision ?? 0
            let body: [String: Any] = ["operationID": id, "deviceID": s.deviceID, "entityID": pid,
                                       "baseRevision": base, "kind": "progress", "action": "upsert",
                                       "edition": book.edition,
                                       "patch": ["percentage": q.percentage, "progress": q.progress]]
            let data = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
            let fresh = PendingOperation(operationID: id, progress: q.progress, percentage: q.percentage, baseRevision: base, body: data)
            // Save before sending so a lost reply is retried with the same ID.
            try mutateState { s in
                s.inflight[pid] = fresh
                if s.queued[pid] == q { s.queued[pid] = nil }
            }
            op = fresh
        }
        guard let op else { return }
        let (code, data) = try await request("POST", "v1/operations", body: op.body)
        if code == 200 || code == 201 {
            guard let receipt = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let revision = receipt["revision"] as? Int else { throw SyncError.malformed("receipt") }
            let review = (receipt["conflictOnly"] as? Bool ?? false) || (receipt["status"] as? String) == "needsReview"
            try mutateState { s in
                s.inflight[pid] = nil
                if review {
                    s.noteReviewed(op.operationID)
                    let head = s.heads[pid]
                    s.conflicts[pid] = PositionConflict(mine: op.progress, minePercentage: op.percentage, theirs: head?.progress,
                                                        theirsPercentage: head?.percentage, theirsDevice: head?.device)
                    s.queued[pid] = nil
                } else if (s.heads[pid]?.revision ?? 0) < revision {
                    s.heads[pid] = ProgressHead(revision: revision, progress: op.progress, percentage: op.percentage, device: s.deviceID)
                }
            }
            return
        }
        if code == 0 { throw SyncError.offline("no reply") }
        if SyncError.transient(code) { throw SyncError.offline("server \(code)") }
        // The server refused this exact request: drop it so it does not block later choices, keep the local position.
        try mutateState { s in s.inflight[pid] = nil }
        throw SyncError.http(code, Self.message(data))
    }
}

extension SyncClient {
    /// For sanguine-check only: plant state such as a stale in-flight operation.
    public func mutateForCheck(_ f: (inout SyncState) -> Void) throws { try mutateState(f) }
}
