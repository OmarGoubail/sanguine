import CryptoKit
import Foundation

/// Where the library server is. Read from a private file outside the app, never bundled:
/// `SANGUINE_SERVER_CONFIG`, else `<library root>/server.json`:
///   {"url": "http://host:port", "tokenFile": "/absolute/path/to/token"}
/// The token file must not be readable by group or others.
public struct ServerConfig: Sendable {
    public let url: URL
    let token: String
    /// Set for a paired device: the issued device ID that every write must carry, and the library's TLS pin.
    public let deviceID: String?
    public let pin: LibraryPin?
    public var isPaired: Bool { deviceID != nil }

    init(url: URL, token: String, deviceID: String? = nil, pin: LibraryPin? = nil) {
        self.url = url; self.token = token; self.deviceID = deviceID; self.pin = pin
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

    /// The sync credential. A pairing in device.json always wins and fails closed: an unreadable or revoked pairing
    /// never falls back to the legacy token, and neither does a Mac that paired before. Nil means local files only.
    public static func load(root: URL) throws -> ServerConfig? {
        if let device = try PairedDevice.load(root: root) { return try paired(device) }
        if PairedDevice.pairedBefore(root: root) { return nil }
        return try loadLegacy(root: root)
    }

    /// The legacy `SANGUINE_TOKEN` configuration in server.json, for owner screens and unpaired Macs.
    public static func loadLegacy(root: URL) throws -> ServerConfig? {
        let env = ProcessInfo.processInfo.environment["SANGUINE_SERVER_CONFIG"]
        let path = (env?.isEmpty == false) ? URL(fileURLWithPath: env!) : root.appendingPathComponent("server.json")
        guard FileManager.default.fileExists(atPath: path.path) else { return nil }
        guard let data = try? Data(contentsOf: path),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let urlText = obj["url"] as? String, let url = URL(string: urlText),
              url.scheme == "http" || url.scheme == "https", url.host != nil,
              let tokenPath = obj["tokenFile"] as? String, tokenPath.hasPrefix("/")
        else { throw Problem.unreadable("The server configuration at \(path.path) is not valid.") }
        // Plain HTTP only to this Mac. A network address, Tailscale included, needs HTTPS: an app built with an ATS
        // exception for one host must still never send the token there in the clear.
        if url.scheme == "http" && !LibraryOrigin.isLoopback(url.host!) {
            throw Problem.unreadable("Plain HTTP works only for a library on this Mac (127.0.0.1 or localhost). Use HTTPS for \(url.host!).")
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

/// A live collection. Membership uses server book IDs, including books not downloaded yet.
public struct ServerCollection: Codable, Equatable, Sendable, Identifiable {
    public let id: Int
    public let name: String
    public let revision: Int
    public let books: Set<Int>
    private let trashed: Bool

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        let displayName = EPUBMetadata.clean(try c.decode(String.self, forKey: .name), limit: 256)
        name = displayName.isEmpty ? "Collection \(id)" : displayName
        revision = try c.decode(Int.self, forKey: .revision)
        books = try c.decode(Set<Int>.self, forKey: .books)
        trashed = try c.decode(Bool.self, forKey: .trashed)
        guard id > 0, revision > 0, !trashed, books.allSatisfy({ $0 > 0 }) else {
            throw SyncError.malformed("collection")
        }
    }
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
    fileprivate var connection: String?
    fileprivate var saveNumber: UInt64?
    public fileprivate(set) var libraryID: UUID?
    public fileprivate(set) var generation: UUID?
    fileprivate var needsVerification: Bool?
    /// True while this state waits for the server to prove its library. Read-only outside this file.
    public var awaitingVerification: Bool { needsVerification == true }
    public var cursor: String?
    public var books: [Int: ServerBook] = [:]
    public var collections: [ServerCollection] = []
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

    enum CodingKeys: String, CodingKey { case deviceID, connection, saveNumber, libraryID, generation, needsVerification, cursor, books, collections, heads, inflight, queued, conflicts, reviewed, lastSync,
                                                annotations, annBase, annQueued, annInflight, annConflicts, annChanged }

    /// Missing keys take their defaults, so older state files still load.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        deviceID = try c.decodeIfPresent(String.self, forKey: .deviceID) ?? deviceID
        connection = try c.decodeIfPresent(String.self, forKey: .connection)
        saveNumber = try c.decodeIfPresent(UInt64.self, forKey: .saveNumber)
        libraryID = try c.decodeIfPresent(UUID.self, forKey: .libraryID)
        generation = try c.decodeIfPresent(UUID.self, forKey: .generation)
        needsVerification = try c.decodeIfPresent(Bool.self, forKey: .needsVerification)
        cursor = try c.decodeIfPresent(String.self, forKey: .cursor)
        books = try c.decodeIfPresent([Int: ServerBook].self, forKey: .books) ?? [:]
        // Collections can be fetched again. A damaged cache must not discard unsent reading choices.
        collections = (try? c.decode([ServerCollection].self, forKey: .collections)) ?? []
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

    /// A crash between replacing the primary and removing its recovery copy must not restore an older queue.
    static func load(_ url: URL) -> SyncState? {
        func read(_ path: URL) -> SyncState? {
            try? JSONDecoder.sanguine.decode(SyncState.self, from: Data(contentsOf: path))
        }
        let primary = read(url)
        guard let recovery = read(url.appendingPathExtension("recovery")),
              (recovery.saveNumber ?? 0) > (primary?.saveNumber ?? 0) else { return primary }
        return recovery
    }

    /// Coalescing order is the same for a late receipt, a pulled review and a changed peer head.
    mutating func holdPosition(_ id: String) {
        let head = heads[id]
        let mine = queued[id] ?? conflicts[id].map { QueuedChoice(progress: $0.mine, percentage: $0.minePercentage) }
            ?? inflight[id].map { QueuedChoice(progress: $0.progress, percentage: $0.percentage) }
        guard let mine else { return }
        queued[id] = nil
        inflight[id] = nil
        conflicts[id] = mine.progress == head?.progress ? nil : PositionConflict(mine: mine.progress, minePercentage: mine.percentage,
            theirs: head?.progress, theirsPercentage: head?.percentage, theirsDevice: head?.device)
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
    case unidentifiedLibrary
    case collectionChanged
    case collectionUpdateRequired
    case collectionRestricted
    case collectionsUnavailable(Int?)

    public var description: String {
        switch self {
        case .offline(let why): return "Offline: \(why)"
        case .http(let code, let message): return "Server \(code): \(message)"
        case .malformed(let why): return "Unreadable server reply: \(why)"
        case .unidentifiedLibrary: return "Cannot verify this library. Check the server configuration before syncing."
        case .collectionChanged: return "The collection changed. Refresh the library and try again."
        case .collectionUpdateRequired: return "Update the server to edit collections."
        case .collectionRestricted: return "Only the local server owner can edit collections."
        case .collectionsUnavailable(let code?): return "Collections unavailable (server \(code))."
        case .collectionsUnavailable(nil): return "Collections unavailable (invalid collection list)."
        }
    }

    /// Codes worth retrying with the same operation ID: rate limits and server failures.
    public static func transient(_ code: Int) -> Bool { code == 429 || code >= 500 }
}

/// HTTP client for the Sanguine library server, following docs/reading-position.md.
public final class SyncClient: @unchecked Sendable {
    public let config: ServerConfig
    public let statePath: URL
    private let connection: String
    private var state: SyncState
    private var blocked = false
    private enum CollectionAccess: Equatable { case unavailable, legacy, restricted, editable(UUID) }
    private var catalogAccess = CollectionAccess.unavailable
    private let session: URLSession
    private let lock = NSLock()

    public init(config: ServerConfig, root: URL) {
        self.config = config
        // An offline launch can only trust the previously configured endpoint and credential.
        // Keep the first library at its original path. Never move or overwrite another library's outbox.
        connection = SHA256.hash(data: Data("\(config.url.absoluteString)\0\(config.token)".utf8)).hex
        let primary = root.appendingPathComponent("sync.json")
        var saved = SyncState.load(primary)
        // A paired device never adopts a file it did not write: an old file without a fingerprint carries
        // another device ID and possibly in-flight work. It stays an outbox source for `OutboxTransfer`.
        if let old = saved, old.connection != connection, old.connection != nil || config.isPaired {
            statePath = root.appendingPathComponent("sync-\(connection).json")
            saved = SyncState.load(statePath)
        } else {
            statePath = primary
        }
        state = saved ?? SyncState()
        // A paired device writes as its issued device ID. A new pairing has a new token, so its state starts empty.
        if saved == nil, let id = config.deviceID { state.deviceID = id }
        if saved == nil {
            blocked = FileManager.default.fileExists(atPath: statePath.path)
            state.connection = connection
        } else if let owner = state.connection {
            blocked = owner != connection
        } else {
            // Old files have no connection fingerprint. Only a matching change cursor can claim their data.
            var empty = SyncState()
            empty.deviceID = state.deviceID
            if state == empty { state.connection = connection }
            else { blocked = state.cursor == nil }
        }
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 20
        c.timeoutIntervalForResource = 600
        c.httpCookieStorage = nil
        c.urlCache = nil
        // No sync request follows a redirect, so a token never goes to another host. A paired device also pins the
        // library key; the legacy path keeps system trust.
        session = URLSession(configuration: c, delegate: PinnedSessionDelegate(pin: config.isPaired ? config.pin : nil), delegateQueue: nil)
        if !FileManager.default.fileExists(atPath: statePath.path) { try? save() }
    }

    private var verified: Bool { !blocked && state.connection == connection && state.needsVerification != true }

    public func snapshot() -> SyncState {
        lock.withLock { verified ? state : SyncState() }
    }

    /// A different library answered at this address. Keep the warning across offline restarts.
    public var libraryMismatch: Bool { lock.withLock { state.needsVerification == true } }

    /// An offline upgrade can queue changes for a previously linked copy without publishing
    /// the unverified catalog. Neither a numeric ID nor a digest alone proves the link.
    public func bookForLocalEdit(_ record: BookRecord) -> ServerBook? {
        lock.withLock {
            if verified { return state.books.values.first { $0.digest == record.digest && !$0.trashed } }
            guard !blocked, let id = record.serverID, let book = state.books[id],
                  book.digest == record.digest, !book.trashed else { return nil }
            return book
        }
    }

    public var collectionsEditable: Bool {
        lock.withLock {
            guard case .editable = catalogAccess else { return false }
            return verified
        }
    }

    public var collectionsRequireUpdate: Bool { lock.withLock { catalogAccess == .legacy } }
    public var collectionsRestricted: Bool { lock.withLock { catalogAccess == .restricted } }

    private func persist(_ next: SyncState) throws {
        let data = try JSONEncoder.sanguine.encode(next)
        try data.write(to: statePath, options: [.atomic])
        unlink(statePath.appendingPathExtension("recovery").path)
    }

    func mutateState(keepLocalIntent: Bool = false, _ f: (inout SyncState) throws -> Void) throws {
        lock.lock()
        defer { lock.unlock() }
        guard verified || (keepLocalIntent && !blocked) else { throw SyncError.unidentifiedLibrary }
        // A concurrent save must not put an older snapshot back on disk.
        var next = state
        try f(&next)
        next.saveNumber = (state.saveNumber ?? 0) + 1
        do {
            try persist(next)
        } catch {
            catalogAccess = .unavailable
            // Only local intent can use the fallback. Never advance a cursor or acknowledge a receipt on failure.
            if keepLocalIntent {
                state = next
                try JSONEncoder.sanguine.encode(next).write(to: statePath.appendingPathExtension("recovery"), options: .atomic)
            }
            throw error
        }
        state = next
    }

    private func save() throws { try mutateState { _ in } }

    /// Called under lock. Keep the original generation and queue, but hide them across restarts.
    private func rejectLibrary() throws -> Never {
        catalogAccess = .unavailable
        state.needsVerification = true
        try persist(state)
        throw SyncError.unidentifiedLibrary
    }

    private struct Changes {
        let libraryID: UUID?
        let generation: UUID
        let cursor: String
        let items: [[String: Any]]
        let more: Bool

        init(_ data: Data) throws {
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let items = obj["items"] as? [[String: Any]], let cursor = obj["cursor"] as? String,
                  let more = obj["more"] as? Bool else { throw SyncError.malformed("changes") }
            let parts = cursor.split(separator: ":", omittingEmptySubsequences: false)
            libraryID = (obj["libraryID"] as? String).flatMap(UUID.init(uuidString:))
            guard parts.count == 2, let generation = UUID(uuidString: String(parts[0])), UInt64(parts[1]) != nil,
                  obj["libraryID"] == nil || libraryID != nil else { throw SyncError.malformed("library cursor") }
            self.generation = generation
            self.cursor = cursor
            self.items = items
            self.more = more
        }
    }

    /// An older state knows the original generation as its library ID. Once the server supports guarded
    /// writes, a reply without a library ID must never switch this client back to unguarded writes.
    private func verify(_ page: Changes, replaying prior: [SyncState]? = nil) async throws -> Bool {
        let previous = try lock.withLock { () -> SyncState? in
            guard !blocked else { throw SyncError.unidentifiedLibrary }
            let generation = OutboxTransfer.generation(state)
            let known = state.libraryID ?? generation
            if let cursor = state.cursor {
                guard let generation, cursor.lowercased().hasPrefix(generation.uuidString.lowercased() + ":") else {
                    try rejectLibrary()
                }
            }
            guard known == nil || known == (page.libraryID ?? page.generation),
                  state.libraryID == nil || page.libraryID != nil else { try rejectLibrary() }
            if prior != nil || (generation != nil && generation != page.generation) {
                catalogAccess = .unavailable
                return state
            }
            state.libraryID = page.libraryID
            state.generation = page.generation
            state.connection = connection
            state.needsVerification = nil
            return nil
        }
        guard let previous else { return false }
        try await rebuild(previous, from: page, prior: prior ?? [])
        return true
    }

    /// Checks the server's generation against this state and returns it.
    public func libraryGeneration() async throws -> UUID {
        try await verifyLibrary()
        guard let g = lock.withLock({ state.generation }) else { throw SyncError.unidentifiedLibrary }
        return g
    }

    @discardableResult
    func verifyLibrary(replaying prior: [SyncState]? = nil) async throws -> Bool {
        let (code, data) = try await request("GET", "v1/changes", query: [.init(name: "limit", value: "1")])
        guard code == 200 else { throw SyncError.http(code, Self.message(data)) }
        return try await verify(Changes(data), replaying: prior)
    }

    // MARK: Requests

    public func request(_ method: String, _ path: String, query: [URLQueryItem] = [], body: Data? = nil) async throws -> (Int, Data) {
        var path = path
        if method == "POST", path == "v1/operations" {
            let before = snapshot().generation
            do {
                let rebuilt = try await verifyLibrary()
                let s = snapshot()
                guard !rebuilt, let generation = s.generation, before == nil || before == generation else {
                    throw SyncError.http(412, "Library restored. Sync again.")
                }
                if s.libraryID != nil { path = "v1/libraries/\(generation.uuidString.lowercased())/operations" }
            }
            catch SyncError.http(let code, _) where SyncError.transient(code) { throw SyncError.offline("server \(code)") }
        }
        let (response, data) = try await send(method, path, query: query, body: body)
        if path.hasSuffix("/operations"), [401, 403, 404, 412].contains(response.statusCode) {
            throw SyncError.http(response.statusCode, Self.message(data))
        }
        return (response.statusCode, data)
    }

    private func send(_ method: String, _ path: String, query: [URLQueryItem] = [], body: Data? = nil) async throws -> (HTTPURLResponse, Data) {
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
            guard let response = resp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            return (response, data)
        } catch {
            throw SyncError.offline(error.localizedDescription)
        }
    }

    public static func message(_ data: Data) -> String {
        ((try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String) ?? ""
    }

    // MARK: Catalog

    private struct BookPage: Decodable {
        let offset, total: Int
        let items: [Item]

        struct Item: Decodable {
            let id, size: Int
            let uuid, title, digest, edition, progressID: String
            let authors: [String]
            let trashed: Bool
        }
    }

    /// Commit only a complete catalog. A failed page or collection request leaves the offline copy intact.
    public func refreshCatalog() async throws {
        var refreshed = false
        defer { if !refreshed { lock.withLock { catalogAccess = .unavailable } } }
        if try await verifyLibrary() { refreshed = true; return }
        let previous = snapshot()
        let catalog = try await fetchCatalog(generation: previous.generation)
        try mutateState { s in
            // Discard a stale response if a newer edit or another refresh already committed.
            guard s.generation == previous.generation, s.books == previous.books, s.collections == previous.collections else {
                throw SyncError.collectionChanged
            }
            s.books = catalog.books
            s.collections = catalog.collections
            catalogAccess = catalog.access
        }
        refreshed = true
    }

    private func fetchCatalog(generation expected: UUID?) async throws -> (books: [Int: ServerBook], collections: [ServerCollection], access: CollectionAccess) {
        var found: [Int: ServerBook] = [:]
        var digests = Set<String>()
        var total: Int?
        while true {
            let (code, data) = try await request("GET", "v1/books", query: [.init(name: "limit", value: "100"), .init(name: "offset", value: "\(found.count)")])
            guard code == 200 else { throw SyncError.http(code, Self.message(data)) }
            guard let page = try? JSONDecoder().decode(BookPage.self, from: data), page.offset == found.count,
                  page.total <= 100_000, total == nil || total == page.total,
                  found.count + page.items.count <= page.total, !page.items.isEmpty || page.total == 0 else {
                throw SyncError.malformed("book list")
            }
            total = page.total
            for item in page.items {
                let digest = item.digest.lowercased()
                guard item.id > 0, found[item.id] == nil, !item.trashed, !item.edition.isEmpty, !item.progressID.isEmpty,
                      digest.utf8.count == 64, digest.allSatisfy({ $0.isHexDigit }), digests.insert(digest).inserted else {
                    throw SyncError.malformed("book")
                }
                found[item.id] = ServerBook(id: item.id, uuid: item.uuid, title: EPUBMetadata.clean(item.title),
                    authors: EPUBMetadata.clean(item.authors.prefix(8).joined(separator: ", ")), digest: digest,
                    edition: item.edition, progressID: item.progressID, size: item.size, trashed: false)
            }
            if found.count == page.total { break }
        }
        let (response, data) = try await send("GET", "v1/collections")
        let code = response.statusCode
        // Paired readers with sync access can read books without collection permission.
        guard code == 200 || code == 403 else { throw SyncError.collectionsUnavailable(code) }
        let generation = response.value(forHTTPHeaderField: "X-Sanguine-Collection-Generation")
        if let generation, UUID(uuidString: generation) != expected {
            try lock.withLock { try rejectLibrary() }
        }
        guard let collections = code == 403 ? [] : try? JSONDecoder().decode([ServerCollection].self, from: data),
              Set(collections.map(\.id)).count == collections.count,
              collections.allSatisfy({ $0.books.allSatisfy { found[$0] != nil } }) else {
            throw SyncError.collectionsUnavailable(nil)
        }
        // The guarded routes accept only these two hosts with an explicit port on a local listener.
        let access: CollectionAccess
        if code == 403 { access = .restricted }
        else if generation == nil { access = .legacy }
        else if config.url.port == nil || (config.url.host != "127.0.0.1" && config.url.host != "localhost") {
            access = .restricted
        } else { access = .editable(UUID()) }
        return (found, collections, access)
    }

    /// Require collection access in this session, not just a matching reading cursor.
    private func writeCollection(_ method: String, _ suffix: String, body: Data? = nil) async throws -> ServerCollection {
        if collectionsRequireUpdate { throw SyncError.collectionUpdateRequired }
        if collectionsRestricted { throw SyncError.collectionRestricted }
        guard collectionsEditable else { throw SyncError.unidentifiedLibrary }
        do {
            if try await verifyLibrary() { throw SyncError.collectionChanged }
            guard let generation = snapshot().generation, collectionsEditable else { throw SyncError.unidentifiedLibrary }
            let path = "v1/libraries/\(generation.uuidString.lowercased())/collections\(suffix)"
            let (code, data) = try await request(method, path, body: body)
            if code == 412 { try lock.withLock { try rejectLibrary() } }
            if code == 404 && Self.message(data) == "Not found" { throw SyncError.collectionUpdateRequired }
            guard code == 200 else { throw SyncError.http(code, Self.message(data)) }
            guard let collection = try? JSONDecoder().decode(ServerCollection.self, from: data) else {
                throw SyncError.malformed("collection")
            }
            return collection
        } catch {
            if case SyncError.http(let code, _) = error, code == 409 || code == 422 { throw error }
            if case SyncError.http(403, _) = error {
                lock.withLock { catalogAccess = .restricted }
                throw SyncError.collectionRestricted
            }
            if case SyncError.collectionUpdateRequired = error {
                lock.withLock { catalogAccess = .legacy }
                throw error
            }
            lock.withLock { catalogAccess = .unavailable }
            throw error
        }
    }

    @discardableResult
    public func createCollection(name: String) async throws -> ServerCollection {
        let body = try JSONEncoder().encode(["name": name])
        let access = lock.withLock { catalogAccess }
        let collection = try await writeCollection("POST", "", body: body)
        try mutateState { s in
            if let i = s.collections.firstIndex(where: { $0.id == collection.id }) {
                guard s.collections[i] == collection else { throw SyncError.collectionChanged }
            } else {
                // A refresh may already have seen a peer trash this newly created collection.
                guard case .editable = access, access == catalogAccess else { throw SyncError.collectionChanged }
                s.collections.append(collection)
                s.collections.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            }
        }
        return collection
    }

    @discardableResult
    public func setMembership(collectionID: Int, bookID: Int, member: Bool) async throws -> ServerCollection {
        let current = snapshot()
        guard current.books[bookID]?.trashed == false, current.collections.contains(where: { $0.id == collectionID }) else {
            throw SyncError.collectionChanged
        }
        let collection = try await writeCollection(member ? "PUT" : "DELETE", "/\(collectionID)/books/\(bookID)")
        guard collection.id == collectionID, collection.books.contains(bookID) == member else {
            throw SyncError.malformed("collection membership")
        }
        try mutateState { s in
            // A newer refresh can remove a trashed collection while this reply is in flight.
            guard let i = s.collections.firstIndex(where: { $0.id == collectionID }),
                  collection.revision >= s.collections[i].revision else {
                throw SyncError.collectionChanged
            }
            s.collections[i] = collection
        }
        return collection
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

    /// A restore may reuse every revision number. Stage a complete replay separately, then reconcile with
    /// the latest local edits under the lock. No partially rebuilt cursor or catalog can reach disk.
    private func rebuild(_ previous: SyncState, from first: Changes, prior: [SyncState]) async throws {
        var fresh = SyncState()
        var page = first
        var confirmed = Set<String>()
        let pending = Set(previous.inflight.values.map(\.operationID) + previous.annInflight.values.map(\.operationID))
        while true {
            guard page.libraryID == first.libraryID, page.generation == first.generation,
                  !page.more || (page.cursor != fresh.cursor && !page.items.isEmpty) else {
                throw SyncError.malformed("library replay")
            }
            for item in page.items where item["conflictOnly"] as? Bool != true {
                _ = Self.apply(item, to: &fresh)
                if item["device"] as? String == previous.deviceID, let id = item["operationID"] as? String,
                   pending.contains(id) { confirmed.insert(id) }
            }
            fresh.cursor = page.cursor
            if !page.more { break }
            let (code, data) = try await request("GET", "v1/changes", query: [.init(name: "limit", value: "100"), .init(name: "after", value: page.cursor)])
            guard code == 200 else { throw SyncError.http(code, Self.message(data)) }
            page = try Changes(data)
        }
        let catalog = try await fetchCatalog(generation: first.generation)
        try lock.withLock {
            guard state.cursor == previous.cursor, state.generation == previous.generation,
                  state.needsVerification == previous.needsVerification else { throw SyncError.collectionChanged }
            var next = state
            next.connection = connection
            next.needsVerification = nil
            next.libraryID = first.libraryID
            next.generation = first.generation
            next.cursor = fresh.cursor
            next.books = catalog.books
            next.collections = catalog.collections
            next.heads = fresh.heads
            next.annotations = fresh.annotations
            next.annBase = fresh.annBase
            next.lastSync = Date()
            // Keep explicit absences until every consumer can reconcile its own offline copy.
            for oldState in [state] + prior {
                for id in oldState.heads.keys where next.heads[id] == nil {
                    next.heads[id] = ProgressHead(revision: 0)
                }
                for (id, old) in oldState.annotations where next.annotations[id] == nil {
                    next.annotations[id] = AnnotationHead(revision: 0, edition: old.edition, data: Data(), deleted: true)
                }
            }
            next.annChanged = Array(next.annotations.keys)
            for id in Set(state.queued.keys).union(state.inflight.keys).union(state.conflicts.keys) {
                if let op = state.inflight[id], confirmed.contains(op.operationID) { next.inflight[id] = nil }
                if state.heads[id] != next.heads[id] || next.conflicts[id] != nil || next.inflight[id] != nil {
                    next.holdPosition(id)
                }
            }
            for id in Set(state.annQueued.keys).union(state.annInflight.keys) {
                if let op = next.annInflight.removeValue(forKey: id), !confirmed.contains(op.operationID) {
                    next.holdForReview(id, sent: .init(action: op.action, edition: op.edition, patch: op.patch))
                } else if let q = next.annQueued[id], state.annotations[id] != next.annotations[id] || state.annBase[id] != next.annBase[id] {
                    next.holdForReview(id, sent: .init(action: q.action, edition: q.edition, patch: q.patch))
                }
            }
            next.saveNumber = (state.saveNumber ?? 0) + 1
            try persist(next)
            state = next
            catalogAccess = catalog.access
        }
    }

    /// Pulls the change log to its end. Each page is applied and saved together with its cursor.
    /// Returns the progressIDs whose confirmed head moved because of another device.
    @discardableResult
    public func pull() async throws -> Set<String> {
        var moved = Set<String>()
        while true {
            var query = [URLQueryItem(name: "limit", value: "100")]
            let after = snapshot().cursor
            if let after { query.append(.init(name: "after", value: after)) }
            let (code, data) = try await request("GET", "v1/changes", query: query)
            if code == 410 {
                try await verifyLibrary(replaying: [])
                return Set(snapshot().heads.keys)
            }
            guard code == 200 else { throw SyncError.http(code, Self.message(data)) }
            let page = try Changes(data)
            if try await verify(page) { return Set(snapshot().heads.keys) }
            try mutateState { s in
                guard s.generation == page.generation, after == nil || after == s.cursor else { throw SyncError.collectionChanged }
                for item in page.items { if let id = Self.apply(item, to: &s) { moved.insert(id) } }
                s.cursor = page.cursor
                s.lastSync = Date()
            }
            if !page.more { break }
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
                // A replay for an already resolved operation must never reopen that review.
                if (c["device"] as? String) == s.deviceID, let op = c["operationID"] as? String,
                   s.inflight[entity]?.operationID == op {
                    s.holdPosition(entity)
                }
                return nil
            }
            let chosen = data["chosen"] as? [String: Any]
            let head = ProgressHead(revision: revision, progress: chosen?["progress"] as? String,
                                    percentage: (chosen?["percentage"] as? NSNumber)?.doubleValue,
                                    device: chosen?["device"] as? String)
            if let op = c["operationID"] as? String, s.inflight[entity]?.operationID == op { s.inflight[entity] = nil }
            if let old = s.heads[entity], old.revision >= revision { return nil }
            s.heads[entity] = head
            let ours = (c["device"] as? String) == s.deviceID
            if !ours || s.conflicts[entity] != nil { s.holdPosition(entity) }
            return ours ? nil : entity
        default:
            return nil
        }
    }

    // MARK: Choosing a position

    /// Records a deliberate reading position. Coalesces with any choice not yet sent.
    public func choose(_ book: ServerBook, progress: String, percentage: Double) throws {
        guard Position.isStorable(progress) else { return }
        try mutateState(keepLocalIntent: true) { s in
            if s.conflicts[book.progressID] != nil {
                s.conflicts[book.progressID]?.mine = progress
                s.conflicts[book.progressID]?.minePercentage = percentage
                return
            }
            s.queued[book.progressID] = .init(progress: progress, percentage: percentage)
        }
    }

    /// Resolves a conflict. `keepMine` sends this Mac's position against the current head; otherwise the other
    /// device's position stands and nothing is sent.
    public func resolve(_ book: ServerBook, keepMine: Bool) throws {
        try mutateState(keepLocalIntent: true) { s in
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
            guard let book = snapshot().books.values.first(where: { $0.progressID == pid && !$0.trashed }) else { continue }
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
            // Save before sending so a lost reply is retried with the same ID. Claim under the outbox lock: an entry
            // a newer pairing decided about (see `OutboxTransfer`) stays queued here, unsent.
            let root = statePath.deletingLastPathComponent()
            try OutboxTransfer.locked(root) {
                guard !OutboxTransfer.taken(root: root, file: statePath, kind: "queued", id: pid, value: q) else { return }
                try mutateState { s in
                    guard s.queued[pid] == q, s.inflight[pid] == nil, s.conflicts[pid] == nil,
                          (s.heads[pid]?.revision ?? 0) == base else { return }
                    s.inflight[pid] = fresh
                    s.queued[pid] = nil
                }
            }
            guard snapshot().inflight[pid] == fresh else { return }
            op = fresh
        }
        guard let op else { return }
        let (code, data) = try await request("POST", "v1/operations", body: op.body)
        if code == 200 || code == 201 {
            guard let receipt = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let revision = receipt["revision"] as? Int else { throw SyncError.malformed("receipt") }
            let review = (receipt["conflictOnly"] as? Bool ?? false) || (receipt["status"] as? String) == "needsReview"
            // Review receipts contain the candidate, not the peer's position. Pull before presenting a choice.
            if review { try await pull() }
            try mutateState { s in
                guard s.inflight[pid]?.operationID == op.operationID else { return }
                if review {
                    s.holdPosition(pid)
                    return
                }
                s.inflight[pid] = nil
                if (s.heads[pid]?.revision ?? 0) < revision {
                    s.heads[pid] = ProgressHead(revision: revision, progress: op.progress, percentage: op.percentage, device: s.deviceID)
                }
            }
            return
        }
        if code == 0 { throw SyncError.offline("no reply") }
        if SyncError.transient(code) { throw SyncError.offline("server \(code)") }
        // The server refused this exact request: drop it so it does not block later choices, keep the local position.
        try mutateState { s in if s.inflight[pid]?.operationID == op.operationID { s.inflight[pid] = nil } }
        throw SyncError.http(code, Self.message(data))
    }
}

extension SyncClient {
    /// For sanguine-check only: plant state such as a stale in-flight operation.
    public func mutateForCheck(_ f: (inout SyncState) -> Void) throws { try mutateState(f) }
}
