import CryptoKit
import Foundation

/// A library book as an agent may name it: by its digest or its server ID, with the editions it answers to.
public struct AgentBook: Equatable, Sendable {
    public let digest: String
    /// Names the agent may use for the book: the digest and, when linked, the server book ID.
    public let ids: Set<String>
    /// The SHA-256 digest and, when linked, the server edition.
    public let editions: Set<String>
    public let title: String
    public let authors: [String]
    /// The metadata revision on the server, or 0 for a local copy.
    public let revision: Int

    public init(digest: String, ids: Set<String>, editions: Set<String>, title: String, authors: [String], revision: Int) {
        self.digest = digest; self.ids = ids; self.editions = editions; self.title = title; self.authors = authors; self.revision = revision
    }
}

/// One jacket draft as the owner reviews it. `reviewID` is unique across grants; `draftID` is the agent's own
/// name and only unique within its source.
public struct JacketDraft: Codable, Equatable, Identifiable, Sendable {
    public var id: String { reviewID }
    public let reviewID: String
    /// The inbox folder the file came from. It scopes the draft ID only: any local process can name a folder, so it
    /// is never a grant and the app never shows it.
    public let inbox: String
    /// Who the owner is told sent it. A local file has no grant behind it.
    public var from: String { AgentInbox.unverified }
    public let draftID: String
    /// The book's digest.
    public let book: String
    /// The spec as the agent sent it, in JSON normal form. `checked` derives the normalized spec from it.
    public let spec: String
    public let specHash: String
    public let shapes: Int
    public let seenRevision: Int
    /// The request body in normal form, to tell a replay from a reused draft ID.
    public let body: String
    public var status: String
    public let received: Date

    public var checked: CheckedJacket? {
        guard case .success(let c) = JacketCompiler.check(Data(spec.utf8)) else { return nil }
        return c
    }
}

public struct AgentReceipt: Equatable, Sendable {
    public let draftID: String
    public let reviewID: String
    public let status: String
    /// The first receipt for a replayed request.
    public let replay: Bool
}

/// A refused draft, kept so the owner can see why. The body is not kept.
public struct AgentRejection: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(inbox)/\(file)/\(at.timeIntervalSince1970)" }
    /// The inbox folder, never shown (see `JacketDraft.inbox`).
    public let inbox: String
    public var from: String { inbox.hasPrefix("server:") ? "a server grant" : AgentInbox.unverified }
    public let file: String
    public let draftID: String?
    public let status: Int
    public let code: String
    public let pointer: String
    public let message: String
    public let at: Date
}

/// One owner decision: every jacket and draft status it changed, so undo can restore them.
public struct JacketDecision: Codable, Equatable, Identifiable, Sendable {
    public struct Change: Codable, Equatable, Sendable {
        public var reviewID: String?
        public var previousStatus: String?
        /// Set when the decision changed a book's jacket. `from` and `to` are review IDs; nil is the original cover.
        public var book: String?
        public var from: String?
        public var to: String?
    }
    public let id: String
    public let at: Date
    public let label: String
    public var changes: [Change]
    public var undone: Bool
}

public enum ReviewError: Error, CustomStringConvertible, Equatable {
    case notPending(String)
    case unknown(String)
    case nothingToDo
    case undone
    case changedSince(String)
    /// A path draft written against an earlier revision of its path.
    case stale(seen: Int, now: Int)
    /// Accepting would break the path: a step ID already used, a parent that is not a group, a loop or a cycle.
    case conflict(String)

    public var description: String {
        switch self {
        case .notPending: return "That draft is no longer waiting."
        case .unknown: return "That draft is not in this library."
        case .nothingToDo: return "Nothing to change."
        case .undone: return "That change was already undone."
        case .changedSince(let why): return why
        case .stale(let seen, let now): return "This draft was written for revision \(seen). The path is at revision \(now) now. Nothing changed."
        case .conflict(let why): return why
        }
    }
}

/// Jacket drafts, decisions and the jacket in use for each book. One file, `agent/jackets.json`, replaced atomically.
/// Accepting never deletes a draft or an earlier jacket, and nothing here touches the EPUB copies.
public final class JacketReviewStore {
    struct State: Codable {
        var drafts: [JacketDraft] = []
        var decisions: [JacketDecision] = []
        /// Book digest to the review ID of its jacket. A missing key is the original cover.
        var jackets: [String: String] = [:]
        var rejected: [AgentRejection] = []
    }

    public let url: URL
    private var state = State()
    private let now: () -> Date

    public init(libraryRoot: URL, now: @escaping () -> Date = Date.init) {
        let dir = libraryRoot.appendingPathComponent("agent", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        url = dir.appendingPathComponent("jackets.json")
        self.now = now
        if let d = try? Data(contentsOf: url), let s = try? JSONDecoder.sanguine.decode(State.self, from: d) { state = s }
    }

    public var drafts: [JacketDraft] { state.drafts }
    public var decisions: [JacketDecision] { state.decisions }
    public var rejected: [AgentRejection] { state.rejected }
    public var pending: [JacketDraft] { state.drafts.filter { $0.status == "pending" } }
    public func draft(_ reviewID: String) -> JacketDraft? { state.drafts.first { $0.reviewID == reviewID } }

    /// The accepted jacket for a book, or nil for its original cover.
    public func jacket(for digest: String) -> JacketDraft? { state.jackets[digest].flatMap(draft) }

    /// Takes one `POST /v1/agent/jackets/drafts` body from a local inbox folder. Same draft ID and body: the first receipt.
    public func receive(_ data: Data, inbox: String, books: [AgentBook]) -> Result<AgentReceipt, AgentInputError> {
        if data.count > JacketCompiler.bodyLimit {
            return .failure(AgentInputError("/", "is larger than 16 KiB", code: "too_large", status: 413))
        }
        guard let o = AgentJSON.parse(data) else { return .failure(AgentInputError("/", "is not valid JSON")) }
        do {
            try JacketCompiler.keys(o, "", ["draftID", "book", "spec"])
            guard let draftID = o["draftID"]?.string, AgentIDs.isUUID(draftID) else {
                throw AgentInputError("/draftID", "must be a lowercase UUID", code: "invalid_draft_id")
            }
            let canonical = o.text
            if let old = state.drafts.first(where: { $0.inbox == inbox && $0.draftID == draftID }) {
                guard old.body == canonical else { throw AgentInputError("/draftID", "was used for another draft", code: "draft_id_reused", status: 409) }
                return .success(AgentReceipt(draftID: draftID, reviewID: old.reviewID, status: old.status, replay: true))
            }
            guard let bookID = o["book"]?.string, let book = books.first(where: { $0.ids.contains(bookID) }) else {
                throw AgentInputError("/book", "is not in scope", code: "not_in_scope", status: 404)
            }
            let checked: CheckedJacket
            switch JacketCompiler.check(o["spec"] ?? .null, editions: book.editions, prefix: "/spec") {
            case .success(let c): checked = c
            case .failure(let e): throw e
            }
            let d = JacketDraft(reviewID: UUID().uuidString.lowercased(), inbox: inbox, draftID: draftID, book: book.digest,
                                spec: (o["spec"] ?? .null).text, specHash: checked.hash, shapes: checked.shapes,
                                seenRevision: checked.spec.seenRevision, body: canonical, status: "pending", received: now())
            state.drafts.append(d)
            try save()
            return .success(AgentReceipt(draftID: draftID, reviewID: d.reviewID, status: d.status, replay: false))
        } catch let e as AgentInputError {
            return .failure(e)
        } catch {
            return .failure(AgentInputError("/", "could not be stored: \(error)", code: "storage", status: 500))
        }
    }

    public func reject(_ e: AgentInputError, inbox: String, file: String, draftID: String?) {
        state.rejected.append(AgentRejection(inbox: inbox, file: file, draftID: draftID, status: e.status, code: e.code,
                                             pointer: e.pointer, message: e.message, at: now()))
        if state.rejected.count > 200 { state.rejected.removeFirst(state.rejected.count - 200) }
        try? save()
    }

    /// Accepts or skips pending drafts as one batch. Accepting two drafts for one book leaves the later one in use.
    @discardableResult
    public func decide(_ items: [(reviewID: String, accept: Bool)], label: String) throws -> JacketDecision {
        guard !items.isEmpty else { throw ReviewError.nothingToDo }
        for (rid, _) in items {
            guard let d = draft(rid) else { throw ReviewError.unknown(rid) }
            guard d.status == "pending" else { throw ReviewError.notPending(rid) }
        }
        var dec = JacketDecision(id: UUID().uuidString.lowercased(), at: now(), label: label, changes: [], undone: false)
        for (rid, accept) in items {
            guard let i = state.drafts.firstIndex(where: { $0.reviewID == rid }) else { continue }
            var c = JacketDecision.Change(reviewID: rid, previousStatus: state.drafts[i].status)
            if accept {
                let book = state.drafts[i].book
                c.book = book
                c.from = state.jackets[book]
                c.to = rid
                state.jackets[book] = rid
                state.drafts[i].status = "accepted"
            } else {
                state.drafts[i].status = "skipped"
            }
            dec.changes.append(c)
        }
        state.decisions.append(dec)
        try save()
        return dec
    }

    /// Shows the original cover again. The accepted draft stays stored.
    @discardableResult
    public func useOriginal(_ digest: String, label: String) throws -> JacketDecision {
        guard state.jackets[digest] != nil else { throw ReviewError.nothingToDo }
        let dec = JacketDecision(id: UUID().uuidString.lowercased(), at: now(), label: label,
                                 changes: [.init(book: digest, from: state.jackets[digest], to: nil)], undone: false)
        state.jackets[digest] = nil
        state.decisions.append(dec)
        try save()
        return dec
    }

    /// Restores every jacket and draft status that a decision changed. A book whose jacket changed later keeps it.
    /// Returns the number of books it kept.
    @discardableResult
    public func undo(_ decisionID: String) throws -> Int {
        guard let di = state.decisions.firstIndex(where: { $0.id == decisionID }) else { throw ReviewError.unknown(decisionID) }
        guard !state.decisions[di].undone else { throw ReviewError.undone }
        var kept = 0
        for c in state.decisions[di].changes.reversed() {
            if let book = c.book {
                if state.jackets[book] == c.to { state.jackets[book] = c.from } else { kept += 1 }
            }
            if let rid = c.reviewID, let prev = c.previousStatus, let i = state.drafts.firstIndex(where: { $0.reviewID == rid }) {
                state.drafts[i].status = prev
            }
        }
        state.decisions[di].undone = true
        try save()
        return kept
    }

    private func save() throws {
        try JSONEncoder.sanguine.encode(state).write(to: url, options: [.atomic])
    }
}

enum AgentIDs {
    /// A draft ID as the server takes it: a lowercase 8-4-4-4-12 UUID.
    static func isUUID(_ s: String) -> Bool {
        let parts = s.split(separator: "-", omittingEmptySubsequences: false)
        return parts.map(\.count) == [8, 4, 4, 4, 12] && parts.allSatisfy { $0.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) } }
    }

    static func valid(_ s: String) -> Bool {
        !s.isEmpty && s.utf8.count <= 80 && s.unicodeScalars.allSatisfy {
            ($0.value >= 0x30 && $0.value <= 0x39) || ($0.value >= 0x41 && $0.value <= 0x5A) || ($0.value >= 0x61 && $0.value <= 0x7A) || "-_.:".unicodeScalars.contains($0)
        }
    }
}
