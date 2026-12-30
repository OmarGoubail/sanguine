import Foundation

/// A jacket draft as the server lists it for the owner. `id` is the server's review ID, unique across grants;
/// `draftID` is the agent's own name. The spec is checked again on this Mac before it can be accepted.
public struct ServerJacketDraft: Equatable, Identifiable, Sendable {
    public let id: String
    public let draftID: String
    public let agentName: String
    public let status: String
    public let book: Int
    public let spec: AgentJSON
    /// The local compiler's result, or the reason it refused the spec.
    public let checked: Result<CheckedJacket, AgentInputError>

    public static func == (a: ServerJacketDraft, b: ServerJacketDraft) -> Bool { a.id == b.id && a.status == b.status && a.spec == b.spec }
}

public struct ServerJacketDecision: Equatable, Sendable {
    public struct Change: Equatable, Sendable {
        public let book: Int; public let from: String?; public let to: String?
        public init(book: Int, from: String?, to: String?) { self.book = book; self.from = from; self.to = to }
    }
    public let decisionID: String
    public let changed: [Change]
    public let untouched: [Int]
}

public enum ServerReviewError: Error, Equatable, CustomStringConvertible {
    case refused(Int, String)
    case unreadable
    case notChecked(String)

    public var description: String {
        switch self {
        case .refused(_, "owner_only"): return "Only an owner device can review jackets on the library. This Mac is not one."
        case .refused(401, _): return "The library no longer accepts this Mac's access. Pair it again."
        case .refused(let s, let c): return "The library refused this (\(s) \(c))."
        case .unreadable: return "The server sent an unreadable reply."
        case .notChecked(let why): return "This Mac refused the drawing: \(why)"
        }
    }
}

/// A book as the library server lists it, with its raw title and authors: the server sets jacket text from these.
public struct JacketBook: Equatable, Sendable {
    public let id: Int
    public let digest: String
    public let edition: String
    public let title: String
    public let authors: [String]
    public var editions: Set<String> { Set([digest, edition].filter { !$0.isEmpty }) }
}

/// Owner review of jacket drafts held by the library server: list, decide as one batch, undo, original cover.
/// Requests go through the shared `AccessClient` (owner pairing, or the legacy token during migration), so this
/// file never holds a token.
public final class ServerJacketReview: @unchecked Sendable {
    let client: AccessClient
    public init(client: AccessClient) { self.client = client }

    /// Drafts with one status. `editions` gives the editions of a server book, or nil when this Mac does not know it;
    /// such a draft stays listed but fails the local check.
    public func list(status: String = "pending", editions: @Sendable (Int) -> Set<String>?) async throws -> [ServerJacketDraft] {
        let (code, body) = try await client.send("GET", "v1/jackets/drafts", query: [URLQueryItem(name: "status", value: status)])
        guard code == 200 else { throw ServerReviewError.refused(code, Self.code(body)) }
        guard let o = AgentJSON.parse(body), let list = o["drafts"]?.array else { throw ServerReviewError.unreadable }
        return list.compactMap { d in
            guard let id = d["id"]?.string, let book = d["book"]?.number, let spec = d["spec"] else { return nil }
            let checked: Result<CheckedJacket, AgentInputError> = editions(Int(book)).map { JacketCompiler.check(spec, editions: $0, prefix: "/spec") }
                ?? .failure(AgentInputError("/book", "is not a book on this Mac", code: "not_in_scope", status: 404))
            return ServerJacketDraft(id: id, draftID: d["draftID"]?.string ?? "", agentName: d["agentName"]?.string ?? "",
                                     status: d["status"]?.string ?? "", book: Int(book), spec: spec, checked: checked)
        }
    }

    /// Accepts or skips as one decision. Pass the same `decisionID` to retry after a lost reply; the server answers
    /// with the first receipt. Accepting a draft this Mac refused is not sent.
    public func decide(_ items: [(draft: ServerJacketDraft, accept: Bool)], decisionID: String = UUID().uuidString.lowercased()) async throws -> ServerJacketDecision {
        for (d, accept) in items where accept {
            if case .failure(let e) = d.checked { throw ServerReviewError.notChecked("\(e)") }
        }
        let body = AgentJSON.object([("decisionID", .string(decisionID)),
                                     ("items", .array(items.map { .object([("draft", .string($0.draft.id)), ("action", .string($0.accept ? "accept" : "skip"))]) }))])
        let (code, reply) = try await client.send("POST", "v1/jackets/decisions", json: Data(body.text.utf8))
        guard code == 200 else { throw ServerReviewError.refused(code, Self.code(reply)) }
        return try Self.decision(reply)
    }

    /// Restores the jackets a decision set. The server reports books whose jacket changed since as untouched.
    public func undo(_ decisionID: String) async throws -> ServerJacketDecision {
        let (code, reply) = try await client.send("POST", "v1/jackets/decisions/\(decisionID)/undo", json: Data("{}".utf8))
        guard code == 200 else { throw ServerReviewError.refused(code, Self.code(reply)) }
        return try Self.decision(reply)
    }

    public func useOriginal(book: Int) async throws {
        let (code, reply) = try await client.send("PUT", "v1/books/\(book)/jacket", json: Data(#"{"draft":null}"#.utf8))
        guard code == 200 else { throw ServerReviewError.refused(code, Self.code(reply)) }
    }

    /// The server's compiled jacket, or nil when the book uses its original cover.
    public func svg(book: Int, theme: String) async throws -> Data? {
        let (code, reply) = try await client.send("GET", "v1/books/\(book)/jacket.svg", query: [URLQueryItem(name: "theme", value: theme)])
        if code == 404 { return nil }
        guard code == 200 else { throw ServerReviewError.refused(code, Self.code(reply)) }
        return reply
    }

    /// Every book on the server, 100 per page.
    public func books() async throws -> [JacketBook] {
        var out: [JacketBook] = []
        while true {
            let (code, body) = try await client.send("GET", "v1/books", query: [URLQueryItem(name: "limit", value: "100"),
                                                                             URLQueryItem(name: "offset", value: String(out.count))])
            guard code == 200 else { throw ServerReviewError.refused(code, Self.code(body)) }
            guard let o = AgentJSON.parse(body), let items = o["items"]?.array else { throw ServerReviewError.unreadable }
            for b in items {
                guard let id = b["id"]?.number, let digest = b["digest"]?.string else { throw ServerReviewError.unreadable }
                out.append(JacketBook(id: Int(id), digest: digest, edition: b["edition"]?.string ?? "", title: b["title"]?.string ?? "",
                                      authors: (b["authors"]?.array ?? []).compactMap(\.string)))
            }
            if items.isEmpty || out.count >= Int(o["total"]?.number ?? 0) { return out }
        }
    }

    static func code(_ body: Data) -> String { AgentJSON.parse(body)?["code"]?.string ?? AgentJSON.parse(body)?["error"]?.string ?? "" }

    static func decision(_ body: Data) throws -> ServerJacketDecision {
        guard let o = AgentJSON.parse(body), let id = o["decisionID"]?.string else { throw ServerReviewError.unreadable }
        let changed = (o["changed"]?.array ?? []).compactMap { c -> ServerJacketDecision.Change? in
            guard let b = c["book"]?.number else { return nil }
            return .init(book: Int(b), from: c["from"]?.string, to: c["to"]?.string)
        }
        return ServerJacketDecision(decisionID: id, changed: changed, untouched: (o["untouched"]?.array ?? []).compactMap { $0.number.map(Int.init) })
    }
}

/// Path drafts the server holds for the owner (`GET /v1/paths/drafts`). The server checks the format and that each
/// chapter is named exactly as in the book; this Mac still resolves every place with its own engine before anything
/// can be accepted. The server has no decision route for paths, so accept, decline and undo stay on this Mac, and
/// the agent keeps seeing `pending` until the server can record them.
public enum ServerPathReview {
    public struct Summary: Equatable, Sendable {
        public var received = 0, known = 0, refused = 0
    }

    /// One listed draft, as the request body an agent sent, keyed by the server's review ID.
    public struct Listed: Equatable, Sendable {
        public let reviewID: String
        public let draftID: String
        public let agent: String
        public let agentName: String
        public let body: Data
    }

    /// Every draft with `status`, 100 per page.
    public static func list(client: AccessClient, status: String = "pending") async throws -> [Listed] {
        var out: [Listed] = []
        while true {
            let (code, body) = try await client.send("GET", "v1/paths/drafts", query: [URLQueryItem(name: "status", value: status),
                                                                                    URLQueryItem(name: "offset", value: String(out.count))])
            guard code == 200 else { throw ServerReviewError.refused(code, ServerJacketReview.code(body)) }
            guard let o = AgentJSON.parse(body), let list = o["drafts"]?.array else { throw ServerReviewError.unreadable }
            for d in list {
                guard let id = d["id"]?.string, let draftID = d["draftID"]?.string, let agent = d["agent"]?.string, let path = d["path"]
                else { throw ServerReviewError.unreadable }
                let envelope = AgentJSON.object([("draftID", .string(draftID)), ("path", path)])
                out.append(Listed(reviewID: id, draftID: draftID, agent: agent, agentName: d["agentName"]?.string ?? "Agent",
                                  body: Data(envelope.text.utf8)))
            }
            if list.count < 100 { return out }
        }
    }

    /// Takes listed drafts into `store`. Taking again is harmless: a known draft gives its first receipt, and a
    /// refusal is recorded once. The draft gets the server's review ID and the agent's name from its grant.
    public static func take(_ listed: [Listed], store: PathStore, knownEdition: (String) -> Bool) -> Summary {
        var sum = Summary()
        for d in listed {
            let inbox = "server:" + d.agent
            switch store.receive(d.body, inbox: inbox, serverAgent: d.agentName, reviewID: d.reviewID, knownEdition: knownEdition) {
            case .success(let r): if r.replay { sum.known += 1 } else { sum.received += 1 }
            case .failure(let e):
                sum.refused += 1
                if !store.rejected.contains(where: { $0.inbox == inbox && $0.draftID == d.draftID }) {
                    store.reject(e, inbox: inbox, file: "server", draftID: d.draftID)
                }
            }
        }
        return sum
    }
}
