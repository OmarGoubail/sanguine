import CryptoKit
import Foundation

/// A new pairing has a new token, so sync gives it a new, empty state: a fresh cursor and no confirmed heads, books or
/// annotations. Older state files keep their outboxes, unchanged. An entry moves only onto a book or highlight the new
/// state knows nothing about yet: once it has a server head there, the older entry could replace a newer position
/// without review, so it is held. Its first pull then turns a moved entry into a conflict when the server has history. This copies only changes that never left this Mac
/// (queued choices and queued highlight edits) and only when both states name the same stable library, checked
/// against the server with the new token. In-flight operations, open conflicts, entries this pairing already has a
/// newer change for, and interrupted moves stay held: replaying them could duplicate a write or put an older position
/// back, so a person decides. Nothing is imported twice, and an older client never sends an entry that was moved.
public enum OutboxTransfer {
    public struct Report: Equatable, Sendable {
        /// Entries now in this pairing's outbox.
        public var moved = 0
        /// Entries left unsent in older state files, and why.
        public var held = 0
        public var reasons: [String] = []
    }

    static func waiting(_ s: SyncState) -> Int {
        s.queued.count + s.inflight.count + s.annQueued.count + s.annInflight.count + s.conflicts.count + s.annConflicts.count
    }

    /// Older pairings also identify confirmed positions and marks that a restore may have removed.
    static func sources(root: URL, except current: URL) -> [(URL, SyncState)] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        let names = Set(files.map { $0.hasSuffix(".recovery") ? String($0.dropLast(".recovery".count)) : $0 })
            .filter { $0 == "sync.json" || ($0.hasPrefix("sync-") && $0.hasSuffix(".json")) }.sorted()
        return names.map { root.appendingPathComponent($0) }
            .filter { $0.standardizedFileURL != current.standardizedFileURL }
            .compactMap { url in SyncState.load(url).map { (url, $0) } }
    }

    /// Decisions about older entries, in `outbox-transfers.json`: "moving" is written before the new state commits,
    /// "moved" after it, "kept" for an entry this pairing already has a newer change for. An entry with any decision is
    /// never imported again. One left at "moving" by a crash is ambiguous, so it is held, not sent.
    struct Ledger {
        let url: URL
        var entries: [String: String]
        init(root: URL) throws {
            url = root.appendingPathComponent("outbox-transfers.json")
            // An unreadable ledger is not an empty one: refuse to move anything rather than import twice.
            entries = FileManager.default.fileExists(atPath: url.path) ? try JSONDecoder().decode([String: String].self, from: Data(contentsOf: url)) : [:]
        }
        func save() throws {
            let enc = JSONEncoder(); enc.outputFormatting = .sortedKeys
            try enc.encode(entries).write(to: url, options: [.atomic])
        }
        static func key<T: Encodable>(_ file: URL, _ kind: String, _ id: String, _ v: T) -> String {
            let body = (try? JSONEncoder.sanguine.encode(v)) ?? Data()
            return SHA256.hash(data: Data("\(file.lastPathComponent)\0\(kind)\0\(id)\0".utf8) + body).map { String(format: "%02x", $0) }.joined()
        }
    }

    /// Serializes claims and transfers across clients and processes that share a library folder.
    /// Never take a client lock while holding this one: claims take this first, then the client's.
    static func locked<T>(_ root: URL, _ f: () throws -> T) throws -> T {
        let fd = open(root.appendingPathComponent(".outbox.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw CocoaError(.fileLocking) }
        return try f()
    }

    /// Whether a newer pairing decided about this entry. Its client must not send it. Called under `locked`.
    /// An unreadable ledger counts as decided, so nothing is sent while ownership is unknown.
    static func taken<T: Encodable>(root: URL, file: URL, kind: String, id: String, value: T) -> Bool {
        guard let ledger = try? Ledger(root: root) else { return true }
        return ledger.entries[Ledger.key(file, kind, id, value)] != nil
    }

    /// The library generation an older file belongs to: its saved generation, else the one in its change cursor.
    static func generation(_ s: SyncState) -> UUID? {
        if let g = s.generation { return g }
        guard let c = s.cursor, let head = c.split(separator: ":").first else { return nil }
        return UUID(uuidString: String(head))
    }

    /// Entries in older files that are not in this pairing: held for a person, kept in their files.
    public static func pending(root: URL, except current: URL) -> Int {
        let ledger = try? Ledger(root: root)
        return sources(root: root, except: current).reduce(0) { n, src in
            let (url, s) = src
            func open(_ kind: String, _ id: String, _ v: some Encodable) -> Bool {
                guard let ledger else { return true }
                return ledger.entries[Ledger.key(url, kind, id, v)] != "moved"
            }
            return n + s.queued.filter { open("queued", $0.key, $0.value) }.count + s.annQueued.filter { open("annQueued", $0.key, $0.value) }.count
                + s.inflight.count + s.annInflight.count + s.conflicts.count + s.annConflicts.count
        }
    }

    /// Call after a paired client exists and before it pushes. Throws when the server cannot be asked or the ledger
    /// cannot be read or saved; nothing moves then. Older files are never rewritten: their data stays as it was.
    public static func run(root: URL, into client: SyncClient) async throws -> Report {
        guard client.config.isPaired else { return Report() }
        _ = try Ledger(root: root)
        let current = try await client.libraryGeneration()
        let library = client.snapshot().libraryID ?? current
        // Read after the network call, so a send by an older client meanwhile is seen.
        let found = sources(root: root, except: client.statePath)
        var report = Report()
        for (url, source) in found where waiting(source) > 0 {
            let dest = client.snapshot()
            // 1. Under the outbox lock: read the source fresh, decide, and record "moving" before anything commits.
            //    An older client claims entries under the same lock, so it either sent an entry first (now in flight,
            //    held here) or finds it decided and leaves it.
            let plan = try locked(root) { () -> Plan? in
                guard let src = SyncState.load(url) else { return nil }
                var ledger = try Ledger(root: root)
                var plan = Plan(file: url.lastPathComponent)
                guard (src.libraryID ?? generation(src)) == library, !src.awaitingVerification else {
                    plan.held = waiting(src)
                    plan.reason = generation(src) == nil || src.awaitingVerification ? "library not verified" : "another library"
                    return plan
                }
                plan.held = src.inflight.count + src.annInflight.count + src.conflicts.count + src.annConflicts.count
                for (pid, q) in src.queued {
                    let k = Ledger.key(url, "queued", pid, q)
                    switch ledger.entries[k] {
                    case "moved": continue
                    case .some: plan.held += 1
                    case nil where dest.queued[pid] != nil || dest.inflight[pid] != nil || dest.conflicts[pid] != nil || dest.heads[pid] != nil:
                        ledger.entries[k] = "kept"; plan.held += 1
                    case nil: ledger.entries[k] = "moving"; plan.choices[pid] = (q, k)
                    }
                }
                for (id, q) in src.annQueued {
                    let k = Ledger.key(url, "annQueued", id, q)
                    switch ledger.entries[k] {
                    case "moved": continue
                    case .some: plan.held += 1
                    case nil where dest.annQueued[id] != nil || dest.annInflight[id] != nil || dest.annConflicts[id] != nil
                                   || dest.annotations[id] != nil || dest.annBase[id] != nil:
                        ledger.entries[k] = "kept"; plan.held += 1
                    case nil: ledger.entries[k] = "moving"; plan.edits[id] = (q, k)
                    }
                }
                try ledger.save()
                if plan.held > 0 { plan.reason = "sent before this pairing, newer here, or still to resolve" }
                return plan
            }
            guard var plan else { continue }
            // 2. Commit to the new state, outside the outbox lock. An entry the new state gained meanwhile stays held.
            if !plan.choices.isEmpty || !plan.edits.isEmpty {
                // Not kept in memory on a failed save: "moving" then means not committed, and stays held.
                try client.mutateState { s in
                    for (pid, (q, k)) in plan.choices {
                        if s.queued[pid] == nil && s.inflight[pid] == nil && s.conflicts[pid] == nil && s.heads[pid] == nil { s.queued[pid] = q; plan.moved.append(k) }
                    }
                    for (id, (q, k)) in plan.edits {
                        if s.annQueued[id] == nil && s.annInflight[id] == nil && s.annConflicts[id] == nil && s.annotations[id] == nil && s.annBase[id] == nil {
                            s.annQueued[id] = q; plan.moved.append(k)
                        }
                    }
                }
                // 3. Record "moved". A crash before this leaves "moving": held, never sent twice.
                try locked(root) {
                    var ledger = try Ledger(root: root)
                    for k in plan.moved { ledger.entries[k] = "moved" }
                    try ledger.save()
                }
                plan.held += plan.choices.count + plan.edits.count - plan.moved.count
            }
            report.moved += plan.moved.count
            report.held += plan.held
            if plan.held > 0 { report.reasons.append("\(plan.file): \(plan.reason)") }
        }
        // A restore revokes the old token. The new pairing starts without heads, so it needs the old
        // entity IDs to recognize deletions. Never copy the old confirmed values or credentials.
        if client.snapshot().cursor == nil {
            let prior = found.map(\.1).filter {
                !$0.awaitingVerification && ($0.libraryID ?? generation($0)) == library && generation($0) != current
            }
            if !prior.isEmpty { try await client.verifyLibrary(replaying: prior) }
        }
        return report
    }

    struct Plan {
        var file: String
        var held = 0
        var reason = ""
        var choices: [String: (SyncState.QueuedChoice, String)] = [:]
        var edits: [String: (QueuedAnnotation, String)] = [:]
        var moved: [String] = []
    }
}
