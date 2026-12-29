import Foundation

/// The server's current annotation, as the change log last reported it. `data` is the entity's JSON.
public struct AnnotationHead: Codable, Equatable, Sendable {
    public var revision: Int
    public var edition: String
    public var data: Data
    public var deleted: Bool
    public var device: String?

    public var object: [String: Any] { (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:] }
}

/// A local change not yet sent. Coalesced until it gets an operation ID.
public struct QueuedAnnotation: Codable, Equatable, Sendable {
    public var action: String
    public var edition: String
    public var patch: Data?
    public init(action: String, edition: String, patch: Data?) { self.action = action; self.edition = edition; self.patch = patch }
}

/// A sent change. Retried byte for byte with the same operation ID until the server answers.
public struct PendingAnnotation: Codable, Equatable, Sendable {
    public var operationID: String
    public var action: String
    public var edition: String
    public var patch: Data?
    public var body: Data
    public init(operationID: String, action: String, edition: String, patch: Data?, body: Data) {
        self.operationID = operationID; self.action = action; self.edition = edition; self.patch = patch; self.body = body
    }
}

/// A local change the server kept for review because the highlight changed elsewhere first.
public struct AnnotationConflict: Codable, Equatable, Sendable {
    public var action: String
    public var edition: String
    public var patch: Data?
}

extension SyncClient {
    /// Records a local highlight change for the server. A delete of a highlight the server never had sends nothing.
    public func queueAnnotation(id: String, edition: String, action: String, patch: [String: Any]?) throws {
        let body = try patch.map { try JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]) }
        try mutateState(keepLocalIntent: true) { s in
            let e = id.lowercased()
            // In review: the newest intent replaces what the review would send if this Mac's version is kept.
            if s.annConflicts[e] != nil {
                s.annConflicts[e] = AnnotationConflict(action: action, edition: edition, patch: action == "delete" ? nil : body)
                return
            }
            if action == "delete", s.annBase[e] == nil, s.annInflight[e] == nil {
                s.annQueued[e] = nil
                s.annConflicts[e] = nil
                return
            }
            s.annQueued[e] = QueuedAnnotation(action: action, edition: edition, patch: action == "delete" ? nil : body)
        }
    }

    /// `keepMine` sends this Mac's version against the current head. Otherwise the server's version stands.
    public func resolveAnnotation(id: String, keepMine: Bool) throws {
        try mutateState(keepLocalIntent: true) { s in
            guard let c = s.annConflicts[id] else { return }
            s.annConflicts[id] = nil
            if let head = s.annotations[id] { s.annBase[id] = head.revision }
            if keepMine {
                let deletingNothing = c.action == "delete" && (s.annotations[id]?.deleted ?? true)
                if !deletingNothing { s.annQueued[id] = QueuedAnnotation(action: c.action, edition: c.edition, patch: c.patch) }
            } else {
                s.annQueued[id] = nil
                s.noteChanged(id)
            }
        }
    }

    /// Takes the list of annotation entities whose server version changed, for the app to apply.
    public func drainAnnotationChanges() throws -> [String] {
        var out: [String] = []
        try mutateState { s in out = s.annChanged; s.annChanged = [] }
        return out
    }

    /// Whether this Mac has an unsent, unconfirmed or disputed change for the entity.
    public func annotationBusy(_ id: String) -> Bool {
        let s = snapshot()
        return s.annQueued[id] != nil || s.annInflight[id] != nil || s.annConflicts[id] != nil
    }

    func pushAnnotations() async throws {
        let snap = snapshot()
        for id in Set(snap.annInflight.keys).union(snap.annQueued.keys).sorted() {
            try await pushAnnotation(id)
        }
    }

    private func pushAnnotation(_ id: String) async throws {
        var op = snapshot().annInflight[id]
        if op == nil {
            let s = snapshot()
            // A backup may predate the book. Keep its edits locally until that edition returns.
            guard s.annConflicts[id] == nil, let q = s.annQueued[id],
                  s.books.values.contains(where: { $0.edition == q.edition && !$0.trashed }) else { return }
            let opID = UUID().uuidString.lowercased()
            var body: [String: Any] = ["operationID": opID, "deviceID": s.deviceID, "entityID": id,
                                       "baseRevision": s.annBase[id] ?? 0, "kind": "annotation", "action": q.action,
                                       "edition": q.edition]
            if let p = q.patch, let obj = try? JSONSerialization.jsonObject(with: p) { body["patch"] = obj }
            let data = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
            let fresh = PendingAnnotation(operationID: opID, action: q.action, edition: q.edition, patch: q.patch, body: data)
            // Saved before sending: a lost reply is retried with the same ID and body. Claimed under the outbox
            // lock: an edit a newer pairing decided about (see `OutboxTransfer`) stays queued here, unsent.
            let root = statePath.deletingLastPathComponent()
            try OutboxTransfer.locked(root) {
                guard !OutboxTransfer.taken(root: root, file: statePath, kind: "annQueued", id: id, value: q) else { return }
                try mutateState { s in
                    guard s.annQueued[id] == q, s.annInflight[id] == nil, s.annConflicts[id] == nil else { return }
                    s.annInflight[id] = fresh
                    s.annQueued[id] = nil
                }
            }
            guard snapshot().annInflight[id] == fresh else { return }
            op = fresh
        }
        guard let op else { return }
        let (code, data) = try await request("POST", "v1/operations", body: op.body)
        if code == 200 || code == 201 {
            guard let r = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let revision = r["revision"] as? Int else { throw SyncError.malformed("receipt") }
            let review = (r["conflictOnly"] as? Bool ?? false) || (r["status"] as? String) == "needsReview"
            try mutateState { s in
                guard s.annInflight[id]?.operationID == op.operationID else { return }
                s.annInflight[id] = nil
                if review {
                    s.noteReviewed(op.operationID)
                    s.holdForReview(id, sent: AnnotationConflict(action: op.action, edition: op.edition, patch: op.patch))
                } else {
                    s.annBase[id] = revision
                    s.noteChanged(id)
                    if (s.annotations[id]?.revision ?? 0) < revision, let rd = r["data"] {
                        let d = (try? JSONSerialization.data(withJSONObject: rd, options: [.sortedKeys])) ?? Data("{}".utf8)
                        s.annotations[id] = AnnotationHead(revision: revision, edition: op.edition, data: d,
                                                           deleted: r["deleted"] as? Bool ?? (op.action == "delete"), device: s.deviceID)
                    }
                }
            }
            return
        }
        if code == 0 { throw SyncError.offline("no reply") }
        // Busy or failing server: keep the request and its ID for the next attempt.
        if SyncError.transient(code) { throw SyncError.offline("server \(code)") }
        // Refused outright: drop this request so later changes can go, keep the local highlight.
        try mutateState { s in if s.annInflight[id]?.operationID == op.operationID { s.annInflight[id] = nil } }
        throw SyncError.http(code, Self.message(data))
    }
}

extension SyncState {
    mutating func noteChanged(_ id: String) {
        if !annChanged.contains(id) { annChanged.append(id) }
    }

    /// Puts a reviewed change up for the reader. An edit made after it was sent is newer, so the review carries that edit.
    mutating func holdForReview(_ id: String, sent: AnnotationConflict) {
        annConflicts[id] = annQueued[id].map { AnnotationConflict(action: $0.action, edition: $0.edition, patch: $0.patch) } ?? sent
        annQueued[id] = nil
    }
}

extension SyncClient {
    /// Applies one annotation record from the change log.
    static func applyAnnotation(_ c: [String: Any], entity: String, revision: Int, to s: inout SyncState) {
        let data = c["data"] as? [String: Any] ?? [:]
        if c["conflictOnly"] as? Bool ?? false {
            // Our own change kept for review, found on a replay after a lost reply.
            let op = c["operationID"] as? String ?? ""
            if (c["device"] as? String) == s.deviceID, s.annConflicts[entity] == nil, !op.isEmpty, !s.reviewed.contains(op),
               let cand = data["candidate"] as? [String: Any] {
                let patch = (cand["patch"] as? [String: Any]).flatMap { try? JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]) }
                s.holdForReview(entity, sent: AnnotationConflict(action: cand["action"] as? String ?? "upsert",
                                                                 edition: cand["edition"] as? String ?? "", patch: patch))
                if s.annInflight[entity]?.operationID == op { s.annInflight[entity] = nil }
                s.noteReviewed(op)
            }
            return
        }
        if let old = s.annotations[entity], old.revision >= revision { return }
        let d = (try? JSONSerialization.data(withJSONObject: data, options: [.sortedKeys])) ?? Data("{}".utf8)
        s.annotations[entity] = AnnotationHead(revision: revision, edition: c["edition"] as? String ?? "", data: d,
                                               deleted: c["deleted"] as? Bool ?? false, device: c["device"] as? String)
        // Our own confirmed change, found on a replay after a lost reply.
        if let op = c["operationID"] as? String, s.annInflight[entity]?.operationID == op {
            s.annInflight[entity] = nil
            s.annBase[entity] = revision
            if s.annQueued[entity] == nil { s.noteChanged(entity) }
            return
        }
        let pending = s.annQueued[entity] != nil || s.annInflight[entity] != nil || s.annConflicts[entity] != nil
        if !pending {
            s.annBase[entity] = revision
            s.noteChanged(entity)
        }
    }
}
