import Foundation

// Reading paths from docs/reading-paths.md and agent path proposals from docs/agent-access.md.
// An agent names places by the book's own contents. Only the owner's client resolves them to ranges, with its
// local engine, and only verified places join a path. Accepting writes a new path revision. It never sets a
// learning mark and never moves a reading position.

/// A contents entry as the engine reports it.
public struct PathPlace: Codable, Equatable, Hashable, Sendable {
    public let label: String
    public let spine: Int
    public let fragment: String
    public init(label: String, spine: Int, fragment: String) { self.label = label; self.spine = spine; self.fragment = fragment }
}

public struct PathCandidate: Codable, Equatable, Sendable {
    public let title: String
    public let authors: [String]
    public let identifiers: [String]
}

public struct PathRequirement: Codable, Equatable, Sendable {
    public let id: String
    public let reason: String
}

/// A half-open range of version 1 positions in one edition.
public struct PathRange: Codable, Equatable, Sendable {
    public let start: String
    public let end: String
    public init(start: String, end: String) { self.start = start; self.end = end }
}

/// One step of an agent's draft, as sent.
public struct PathDraftStep: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let kind: String
    public let label: String?
    public let parent: String?
    public let requires: [PathRequirement]
    public let edition: String?
    public let place: PathPlace?
    public let end: PathPlace?
    public let quote: String?
    public let note: String?
    public let candidate: PathCandidate?

    public var needsCheck: Bool { kind == "reading" && edition != nil }
}

public struct PathDraft: Codable, Equatable, Identifiable, Sendable {
    public var id: String { reviewID }
    public let reviewID: String
    /// The local inbox folder, or `server:` and the agent's principal. It scopes the draft ID and is never shown.
    public let inbox: String
    /// The agent's name from a server grant, or nil for a local file, which no grant stands behind.
    public let serverAgent: String?
    public var from: String { serverAgent.map { "agent \u{201C}\($0)\u{201D}" } ?? AgentInbox.unverified }
    public let draftID: String
    public let body: String
    /// The path this draft adds to, or nil for a new path.
    public let tree: String?
    public let baseRevision: Int
    public let title: String
    public let steps: [PathDraftStep]
    public var status: String
    public var acceptedSteps: [String]
    public let received: Date
}

/// What the owner's client found for a place. Only the owner sees it.
public struct PlaceCheck: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable { case checking, verified, notInLibrary, unresolved, changed }
    public let state: State
    public let reason: String
    public let contents: [PathPlace]
    public let range: PathRange?

    public init(_ state: State, _ reason: String, contents: [PathPlace] = [], range: PathRange? = nil) {
        self.state = state; self.reason = reason; self.contents = contents; self.range = range
    }

    public static let checking = PlaceCheck(.checking, "Checking on this Mac…")
}

/// One node of an accepted path, in the `path` patch format.
public struct PathNode: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var parent: String?
    public let kind: String
    public var title: String
    public var edition: String?
    public var contents: [PathPlace]?
    public var range: PathRange?
    public var startQuote: String?
    public var candidate: PathCandidate?
    public var requires: [PathRequirement]?
    public var note: String?
}

public struct ReadingPath: Codable, Equatable, Sendable {
    public var format = "sanguine-path/1"
    public var title: String
    public var goal: String?
    public var state = "active"
    public var next: String?
    public var agentDrafts = "allowed"
    public var nodes: [PathNode]
}

public struct PathMark: Codable, Equatable, Sendable {
    public static let values = ["none", "learning", "understood", "skipped"]
    public let mark: String
    public let on: Date
}

/// One path on disk: the current revision, earlier revisions for undo, and the reader's marks, saved together.
public struct PathFile: Codable, Equatable, Identifiable, Sendable {
    public struct Revision: Codable, Equatable, Sendable {
        public let revision: Int
        public let at: Date
        public let note: String
        public let path: ReadingPath
    }
    public let id: String
    public var revision: Int
    public var path: ReadingPath
    public var history: [Revision]
    public var marks: [String: PathMark]

    public func mark(_ node: String) -> String { marks[node]?.mark ?? "none" }
}

public struct PathDecision: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let at: Date
    public let label: String
    public let reviewID: String
    public let previousStatus: String
    public let previousAccepted: [String]
    /// The path and revision an accept wrote; nil for a decline.
    public let pathID: String?
    public let madeRevision: Int?
    public let created: Bool
    public var undone: Bool
    /// Parents and prerequisites the accept left out because their steps were not accepted.
    public var dropped: [String]? = nil
}

// MARK: - Intake

public enum PathDraftChecker {
    /// The whole local request, and the path inside it as the server's validator v3 limits it.
    public static let bodyLimit = 64 * 1024, pathLimit = 16 * 1024
    static let maxSteps = 20, maxTitle = 80, maxLabel = 120, maxNote = 280, maxQuote = 200, maxReason = 120, maxDepth = 6, maxItems = 10

    /// Checks a `{draftID, path}` body. `knownEdition` says whether an edition is in the library.
    /// `existing` is the path the draft names, when it names one.
    public static func check(_ o: AgentJSON, knownEdition: (String) -> Bool, existing: (String) -> PathFile?)
        -> Result<(draftID: String, tree: String?, base: Int, title: String, steps: [PathDraftStep]), AgentInputError> {
        do {
            try JacketCompiler.keys(o, "", ["draftID", "path"])
            guard let draftID = o["draftID"]?.string, AgentIDs.isUUID(draftID) else {
                throw AgentInputError("/draftID", "must be a lowercase UUID", code: "invalid_draft_id")
            }
            let p = o["path"] ?? .null
            if p.text.utf8.count > pathLimit { throw AgentInputError("/path", "is larger than 16 KiB", code: "too_large", status: 413) }
            try JacketCompiler.keys(p, "/path", ["format", "tree", "baseRevision", "title", "steps"])
            guard p["format"]?.string == "sanguine-path/1" else { throw AgentInputError("/path/format", "must be sanguine-path/1") }
            var tree: String?
            var base: PathFile?
            switch p["tree"] {
            case .null?: tree = nil
            case .string(let t)?:
                guard let f = existing(t) else { throw AgentInputError("/path/tree", "names no path", code: "unknown_tree") }
                if f.path.agentDrafts == "locked" { throw AgentInputError("/path/tree", "does not take drafts", code: "path_locked", status: 409) }
                tree = t; base = f
            default: throw AgentInputError("/path/tree", "must be null or a path ID")
            }
            let baseRevision = try JacketCompiler.int(p["baseRevision"], "/path/baseRevision", 0, 1 << 30, code: nil)
            if tree == nil && baseRevision != 0 { throw AgentInputError("/path/baseRevision", "must be 0 for a new path") }
            let title = try text(p["title"], "/path/title", maxTitle)
            guard let list = p["steps"]?.array, !list.isEmpty else { throw AgentInputError("/path/steps", "must hold at least one step") }
            if list.count > maxSteps { throw AgentInputError("/path/steps", "holds more than \(maxSteps) steps", code: "too_many_steps") }
            var steps: [PathDraftStep] = []
            for (i, s) in list.enumerated() { steps.append(try step(s, "/path/steps/\(i)", knownEdition: knownEdition)) }
            try checkTree(steps, existing: base?.path.nodes ?? [])
            return .success((draftID, tree, baseRevision, title, steps))
        } catch let e as AgentInputError {
            return .failure(e)
        } catch {
            return .failure(AgentInputError("/", "\(error)"))
        }
    }

    /// Plain text as the server's validator v3 checks it: at most `max` Unicode scalars, something visible, and no
    /// Unicode 15.1 Cc or Cf character, line or paragraph separator, `<` or `>`. ZWNJ and ZWJ are allowed because they
    /// shape Persian, Indic scripts and emoji without changing reading order, but they never count as visible.
    static func text(_ v: AgentJSON?, _ ptr: String, _ max: Int) throws -> String {
        guard let s = v?.string else { throw AgentInputError(ptr, "must be a string") }
        if s.unicodeScalars.count > max { throw AgentInputError(ptr, "is longer than \(max) characters", code: "invalid_text") }
        var visible = false
        for c in s.unicodeScalars {
            if c.value == 0x200C || c.value == 0x200D { continue }
            if !c.properties.isWhitespace { visible = true }
            if hidden(c.value) { throw AgentInputError(ptr, "holds a control or direction character", code: "invalid_text") }
        }
        if !visible { throw AgentInputError(ptr, "has nothing visible", code: "invalid_text") }
        return s
    }

    /// The server's list, character for character.
    static func hidden(_ c: UInt32) -> Bool {
        c < 0x20 || c == 0x3C || c == 0x3E || (0x7F...0x9F).contains(c) || c == 0xAD
            || (0x600...0x605).contains(c) || c == 0x61C || c == 0x6DD || c == 0x70F
            || c == 0x890 || c == 0x891 || c == 0x8E2 || c == 0x180E
            || (0x200B...0x200F).contains(c) || (0x2028...0x202E).contains(c)
            || (0x2060...0x2064).contains(c) || (0x2066...0x206F).contains(c)
            || c == 0xFEFF || (0xFFF9...0xFFFB).contains(c) || c == 0x110BD || c == 0x110CD
            || (0x13430...0x1343F).contains(c) || (0x1BCA0...0x1BCA3).contains(c)
            || (0x1D173...0x1D17A).contains(c) || c == 0xE0001 || (0xE0020...0xE007F).contains(c)
    }

    static func place(_ o: AgentJSON, _ ptr: String) throws -> PathPlace {
        try JacketCompiler.keys(o, ptr, ["label", "spine", "fragment"])
        let label = try text(o["label"], "\(ptr)/label", maxLabel)
        let spine = try JacketCompiler.int(o["spine"], "\(ptr)/spine", 0, 100_000, code: nil)
        guard let frag = o["fragment"]?.string, frag.utf8.count <= 200,
              frag.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value != 0x7F }) else {
            throw AgentInputError("\(ptr)/fragment", "must be the fragment from the book's contents, at most 200 bytes")
        }
        return PathPlace(label: label, spine: spine, fragment: frag)
    }

    static func step(_ o: AgentJSON, _ ptr: String, knownEdition: (String) -> Bool) throws -> PathDraftStep {
        guard o.isObject else { throw AgentInputError(ptr, "must be an object") }
        // Step IDs follow validator v3: plain text of at most 120 scalars. They stay opaque data: JSON keys and
        // values only, never part of a file name, a URL or a command.
        let id = try text(o["id"], "\(ptr)/id", maxLabel)
        let kind = o["kind"]?.string ?? ""
        let common = ["id", "kind", "parent", "requires"]
        switch kind {
        case "reading":
            if o["candidate"] != nil {
                try JacketCompiler.keys(o, ptr, common.prefix(2) + ["candidate"], ["parent", "requires", "label", "note"])
                let c = o["candidate"]!
                try JacketCompiler.keys(c, "\(ptr)/candidate", ["title", "authors"], ["identifiers"])
                let t = try text(c["title"], "\(ptr)/candidate/title", maxTitle)
                guard let a = c["authors"]?.array else { throw AgentInputError("\(ptr)/candidate/authors", "must be a list") }
                if a.count > maxItems { throw AgentInputError("\(ptr)/candidate/authors", "must list at most \(maxItems) authors", code: "too_many_items") }
                let authors = try a.enumerated().map { try text($1, "\(ptr)/candidate/authors/\($0)", maxLabel) }
                let idsList = c["identifiers"]?.array ?? []
                if idsList.count > maxItems { throw AgentInputError("\(ptr)/candidate/identifiers", "must list at most \(maxItems) identifiers", code: "too_many_items") }
                let ids = try idsList.enumerated().map { try text($1, "\(ptr)/candidate/identifiers/\($0)", maxLabel) }
                return PathDraftStep(id: id, kind: kind, label: try optionalText(o["label"], "\(ptr)/label", maxLabel), parent: try parent(o, ptr), requires: try requires(o, ptr),
                                     edition: nil, place: nil, end: nil, quote: nil, note: try optionalText(o["note"], "\(ptr)/note", maxNote),
                                     candidate: PathCandidate(title: t, authors: authors, identifiers: ids))
            }
            try JacketCompiler.keys(o, ptr, ["id", "kind", "edition", "label", "spine", "fragment"], ["parent", "requires", "quote", "end", "note"])
            guard let ed = o["edition"]?.string, JacketCompiler.isEdition(ed) else { throw AgentInputError("\(ptr)/edition", "must be 64 lowercase hex characters") }
            guard knownEdition(ed) else { throw AgentInputError("\(ptr)/edition", "is not a known edition", code: "unknown_edition") }
            let pl = try place(.object([("label", o["label"]!), ("spine", o["spine"]!), ("fragment", o["fragment"]!)]), ptr)
            let end = try o["end"].map { try place($0, "\(ptr)/end") }
            return PathDraftStep(id: id, kind: kind, label: pl.label, parent: try parent(o, ptr), requires: try requires(o, ptr),
                                 edition: ed, place: pl, end: end, quote: try optionalText(o["quote"], "\(ptr)/quote", maxQuote),
                                 note: try optionalText(o["note"], "\(ptr)/note", maxNote), candidate: nil)
        case "branch", "choice", "step":
            try JacketCompiler.keys(o, ptr, ["id", "kind", "label"], ["parent", "requires"])
            return PathDraftStep(id: id, kind: kind, label: try text(o["label"], "\(ptr)/label", maxLabel), parent: try parent(o, ptr),
                                 requires: try requires(o, ptr), edition: nil, place: nil, end: nil, quote: nil,
                                 note: nil, candidate: nil)
        default:
            throw AgentInputError("\(ptr)/kind", "must be reading, branch, choice or step")
        }
    }

    static func optionalText(_ v: AgentJSON?, _ ptr: String, _ max: Int) throws -> String? {
        guard let v else { return nil }
        return try text(v, ptr, max)
    }

    static func parent(_ o: AgentJSON, _ ptr: String) throws -> String? {
        guard let v = o["parent"], v != .null else { return nil }
        guard let s = v.string else { throw AgentInputError("\(ptr)/parent", "must be a step ID") }
        return s
    }

    static func requires(_ o: AgentJSON, _ ptr: String) throws -> [PathRequirement] {
        guard let v = o["requires"] else { return [] }
        guard let list = v.array, list.count <= 8 else { throw AgentInputError("\(ptr)/requires", "must list at most 8 steps") }
        return try list.enumerated().map { i, r in
            let p = "\(ptr)/requires/\(i)"
            try JacketCompiler.keys(r, p, ["id", "reason"])
            guard let id = r["id"]?.string else { throw AgentInputError("\(p)/id", "must be a step ID") }
            return PathRequirement(id: id, reason: try text(r["reason"], "\(p)/reason", maxReason))
        }
    }

    /// IDs are unique, parents are branches or choices, the tree is at most 6 deep and `requires` has no cycle.
    /// A draft against a path may name that path's nodes as parents and requirements.
    static func checkTree(_ steps: [PathDraftStep], existing: [PathNode]) throws {
        var kinds: [String: String] = Dictionary(uniqueKeysWithValues: existing.map { ($0.id, $0.kind) })
        var parents: [String: String?] = Dictionary(uniqueKeysWithValues: existing.map { ($0.id, $0.parent) })
        var reqs: [String: [String]] = Dictionary(uniqueKeysWithValues: existing.map { ($0.id, ($0.requires ?? []).map(\.id)) })
        for (i, s) in steps.enumerated() {
            if kinds[s.id] != nil { throw AgentInputError("/path/steps/\(i)/id", "is used twice", code: "duplicate_id") }
            kinds[s.id] = s.kind
        }
        for (i, s) in steps.enumerated() {
            parents[s.id] = s.parent
            reqs[s.id] = s.requires.map(\.id)
            if let p = s.parent {
                guard let k = kinds[p] else { throw AgentInputError("/path/steps/\(i)/parent", "names no step") }
                guard k == "branch" || k == "choice" else { throw AgentInputError("/path/steps/\(i)/parent", "must name a branch or a choice") }
            }
            for (j, r) in s.requires.enumerated() {
                guard kinds[r.id] != nil, r.id != s.id else { throw AgentInputError("/path/steps/\(i)/requires/\(j)/id", "names no other step") }
            }
        }
        for (i, s) in steps.enumerated() {
            var depth = 1, cur = s.parent
            var seen: Set<String> = [s.id]
            while let p = cur {
                if !seen.insert(p).inserted { throw AgentInputError("/path/steps/\(i)/parent", "makes a loop") }
                depth += 1
                if depth > maxDepth { throw AgentInputError("/path/steps/\(i)/parent", "is deeper than \(maxDepth) levels") }
                cur = parents[p] ?? nil
            }
        }
        // Depth-first search for a cycle in `requires`.
        var state: [String: Int] = [:]
        func visit(_ id: String) -> Bool {
            if state[id] == 1 { return false }
            if state[id] == 2 { return true }
            state[id] = 1
            for r in reqs[id] ?? [] where !visit(r) { return false }
            state[id] = 2
            return true
        }
        for (i, s) in steps.enumerated() where !visit(s.id) {
            throw AgentInputError("/path/steps/\(i)/requires", "makes a cycle")
        }
    }
}

// MARK: - Reading a path

public enum PathLayout {
    /// The outline, depth first in node order, numbered 1, 1.1, 1.2, 2 …
    public struct Row: Equatable, Sendable { public let node: PathNode; public let number: String; public let depth: Int }

    public static func outline(_ nodes: [PathNode]) -> [Row] {
        var rows: [Row] = []
        let ids = Set(nodes.map(\.id))
        func walk(_ parent: String?, _ prefix: String, _ depth: Int) {
            let kids = nodes.filter { ($0.parent.flatMap { ids.contains($0) ? $0 : nil }) == parent }
            for (i, n) in kids.enumerated() {
                let number = prefix.isEmpty ? "\(i + 1)" : "\(prefix).\(i + 1)"
                rows.append(Row(node: n, number: number, depth: depth))
                if n.kind == "branch" || n.kind == "choice" { walk(n.id, number, depth + 1) }
            }
        }
        walk(nil, "", 0)
        return rows
    }

    /// Prerequisites of a node: its own and its choice's.
    public static func prerequisites(_ n: PathNode, in nodes: [PathNode]) -> [PathRequirement] {
        var out = n.requires ?? []
        if let p = n.parent, let parent = nodes.first(where: { $0.id == p }), parent.kind == "choice" { out += parent.requires ?? [] }
        return out
    }

    /// Readings, choices and tasks in layers: a node sits one layer below the deepest step it requires.
    /// Branches are topics, not steps, and stay out of the map.
    public static func layers(_ nodes: [PathNode]) -> [[PathNode]] {
        let steps = nodes.filter { $0.kind != "branch" && !isChoiceChild($0, nodes) }
        var level: [String: Int] = [:]
        func depth(_ n: PathNode, _ guardSet: Set<String>) -> Int {
            if let l = level[n.id] { return l }
            var l = 0
            for r in prerequisites(n, in: nodes) where !guardSet.contains(r.id) {
                if let m = nodes.first(where: { $0.id == r.id }) {
                    let target = isChoiceChild(m, nodes) ? nodes.first { $0.id == m.parent } ?? m : m
                    l = max(l, depth(target, guardSet.union([n.id])) + 1)
                }
            }
            level[n.id] = l
            return l
        }
        for n in steps { _ = depth(n, []) }
        let top = steps.map { level[$0.id] ?? 0 }.max() ?? -1
        return top < 0 ? [] : (0...top).map { l in steps.filter { level[$0.id] == l } }
    }

    static func isChoiceChild(_ n: PathNode, _ nodes: [PathNode]) -> Bool {
        guard let p = n.parent else { return false }
        return nodes.first { $0.id == p }?.kind == "choice"
    }

    /// The one item to do next: the pinned node when it can start, otherwise the first reading or task in outline
    /// order that is not understood or skipped and can start. A choice counts as done when one of its readings is
    /// understood. Reading coverage never decides this; only the reader's marks do.
    public static func nextUp(_ file: PathFile, checks: [String: PlaceCheck]) -> PathNode? {
        let nodes = file.path.nodes
        func open(_ n: PathNode) -> Bool { !["understood", "skipped"].contains(file.mark(n.id)) }
        func startable(_ n: PathNode) -> Bool {
            switch n.kind {
            case "step": return true
            // Only a place this Mac checked and verified can start. Unchecked, unresolved or changed never can.
            case "reading": return n.range != nil && checks[n.id]?.state == .verified
            default: return false
            }
        }
        if let pin = file.path.next, let n = nodes.first(where: { $0.id == pin }), open(n), startable(n) { return n }
        for row in outline(nodes) {
            let n = row.node
            if let p = n.parent, let parent = nodes.first(where: { $0.id == p }), parent.kind == "choice",
               nodes.contains(where: { $0.parent == p && file.mark($0.id) == "understood" }) { continue }
            if open(n) && startable(n) { return n }
        }
        return nil
    }
}

// MARK: - Store

/// Path drafts and decisions in `agent/paths.json`; each accepted path in `paths/<id>.json`. Both replaced atomically.
public final class PathStore {
    struct State: Codable {
        var drafts: [PathDraft] = []
        var decisions: [PathDecision] = []
        var rejected: [AgentRejection] = []
    }

    public let root: URL
    let stateURL: URL
    private var state = State()
    public private(set) var paths: [PathFile] = []
    private let now: () -> Date

    public init(libraryRoot: URL, now: @escaping () -> Date = Date.init) {
        let fm = FileManager.default
        let agent = libraryRoot.appendingPathComponent("agent", isDirectory: true)
        root = libraryRoot.appendingPathComponent("paths", isDirectory: true)
        for d in [agent, root] { try? fm.createDirectory(at: d, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
        stateURL = agent.appendingPathComponent("paths.json")
        self.now = now
        if let d = try? Data(contentsOf: stateURL), let s = try? JSONDecoder.sanguine.decode(State.self, from: d) { state = s }
        for f in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] where f.pathExtension == "json" {
            if let d = try? Data(contentsOf: f), let p = try? JSONDecoder.sanguine.decode(PathFile.self, from: d) { paths.append(p) }
        }
        paths.sort { ($0.history.first?.at ?? .distantPast) < ($1.history.first?.at ?? .distantPast) }
    }

    public var drafts: [PathDraft] { state.drafts }
    public var decisions: [PathDecision] { state.decisions }
    public var rejected: [AgentRejection] { state.rejected }
    public var pending: [PathDraft] { state.drafts.filter { $0.status == "pending" } }
    public func draft(_ reviewID: String) -> PathDraft? { state.drafts.first { $0.reviewID == reviewID } }
    public func path(_ id: String) -> PathFile? { paths.first { $0.id == id } }

    /// Takes one `POST /v1/agent/paths/drafts` body, from a local inbox folder or from the server's owner list (`serverAgent`).
    public func receive(_ data: Data, inbox: String, serverAgent: String? = nil, reviewID: String? = nil, knownEdition: (String) -> Bool) -> Result<AgentReceipt, AgentInputError> {
        if data.count > PathDraftChecker.bodyLimit { return .failure(AgentInputError("/", "is larger than 64 KiB", code: "too_large", status: 413)) }
        guard let o = AgentJSON.parse(data) else { return .failure(AgentInputError("/", "is not valid JSON")) }
        let canonical = o.text
        if let id = o["draftID"]?.string, let old = state.drafts.first(where: { $0.inbox == inbox && $0.draftID == id }) {
            guard old.body == canonical else { return .failure(AgentInputError("/draftID", "was used for another draft", code: "draft_id_reused", status: 409)) }
            return .success(AgentReceipt(draftID: id, reviewID: old.reviewID, status: old.status, replay: true))
        }
        switch PathDraftChecker.check(o, knownEdition: knownEdition, existing: path) {
        case .failure(let e): return .failure(e)
        case .success(let r):
            let d = PathDraft(reviewID: reviewID ?? UUID().uuidString.lowercased(), inbox: inbox, serverAgent: serverAgent, draftID: r.draftID, body: canonical, tree: r.tree,
                              baseRevision: r.base, title: r.title, steps: r.steps, status: "pending", acceptedSteps: [], received: now())
            state.drafts.append(d)
            do { try saveState() } catch { return .failure(AgentInputError("/", "could not be stored", code: "storage", status: 500)) }
            return .success(AgentReceipt(draftID: d.draftID, reviewID: d.reviewID, status: d.status, replay: false))
        }
    }

    public func reject(_ e: AgentInputError, inbox: String, file: String, draftID: String?) {
        state.rejected.append(AgentRejection(inbox: inbox, file: file, draftID: draftID, status: e.status, code: e.code,
                                             pointer: e.pointer, message: e.message, at: now()))
        if state.rejected.count > 200 { state.rejected.removeFirst(state.rejected.count - 200) }
        try? saveState()
    }

    /// Steps the owner can include: everything except a reading place that did not verify. An unresolved or changed
    /// chapter start is refused, never guessed. A step inside a refused branch or choice goes with it.
    public static func acceptable(_ draft: PathDraft, checks: [String: PlaceCheck]) -> Set<String> {
        var ok = Set(draft.steps.filter { !$0.needsCheck || checks[$0.id]?.state == .verified }.map(\.id))
        var changed = true
        while changed {
            changed = false
            for s in draft.steps where ok.contains(s.id) {
                if let p = s.parent, draft.steps.contains(where: { $0.id == p }), !ok.contains(p) { ok.remove(s.id); changed = true }
            }
        }
        return ok
    }

    /// The nodes that accepting `keep` would add, with checked ranges. Requirements on steps left out are dropped.
    public static func nodes(for draft: PathDraft, keep: Set<String>, checks: [String: PlaceCheck], existing: [PathNode]) -> [PathNode] {
        let kept = draft.steps.filter { keep.contains($0.id) }
        let known = Set(kept.map(\.id)).union(existing.map(\.id))
        return kept.map { s in
            let check = checks[s.id]
            return PathNode(id: s.id, parent: s.parent.flatMap { known.contains($0) ? $0 : nil }, kind: s.kind,
                            title: s.candidate?.title ?? s.label ?? "", edition: s.edition,
                            contents: s.needsCheck ? (check?.contents ?? []) : nil, range: check?.range,
                            startQuote: s.quote, candidate: s.candidate,
                            requires: { let r = s.requires.filter { known.contains($0.id) }; return r.isEmpty ? nil : r }(),
                            note: s.note)
        }
    }

    /// What accepting `keep` leaves out of the kept steps, in words the owner reads before accepting:
    /// a parent group or a prerequisite that was not kept and is not already in the path.
    public static func dropped(for draft: PathDraft, keep: Set<String>, existing: [PathNode]) -> [String] {
        let kept = draft.steps.filter { keep.contains($0.id) }
        let known = Set(kept.map(\.id)).union(existing.map(\.id))
        func name(_ id: String) -> String { "\u{201C}" + (draft.steps.first { $0.id == id }.flatMap { $0.candidate?.title ?? $0.label } ?? id) + "\u{201D}" }
        var out: [String] = []
        for s in kept {
            if let p = s.parent, !known.contains(p) { out.append("\(name(s.id)) moves to the top level: its group \(name(p)) is left out.") }
            for r in s.requires where !known.contains(r.id) { out.append("\(name(s.id)) no longer waits for \(name(r.id)), which is left out.") }
        }
        return out
    }

    /// The revision a draft against an existing path was written for, when the path has moved on since.
    public func staleness(_ draft: PathDraft) -> (seen: Int, now: Int)? {
        guard let t = draft.tree, let f = path(t), f.revision != draft.baseRevision else { return nil }
        return (draft.baseRevision, f.revision)
    }

    /// The whole path after an accept: IDs unique, parents are groups, at most 6 deep, no cycle in `requires`.
    /// The draft was checked against the path when it arrived; another accept may have changed the path since.
    static func validate(_ nodes: [PathNode], added: Set<String>) throws {
        var byID: [String: PathNode] = [:]
        for n in nodes {
            if byID[n.id] != nil { throw ReviewError.conflict("Step \u{201C}\(n.id)\u{201D} is already in this path. Nothing changed.") }
            byID[n.id] = n
        }
        for n in nodes where added.contains(n.id) {
            if let p = n.parent, !["branch", "choice"].contains(byID[p]?.kind ?? "") {
                throw ReviewError.conflict("\u{201C}\(n.title)\u{201D} would sit under a step that is not a group. Nothing changed.")
            }
            var depth = 1, cur = n.parent, seen: Set<String> = [n.id]
            while let p = cur {
                guard seen.insert(p).inserted else { throw ReviewError.conflict("The groups would form a loop. Nothing changed.") }
                depth += 1
                if depth > PathDraftChecker.maxDepth { throw ReviewError.conflict("The path would be more than \(PathDraftChecker.maxDepth) levels deep. Nothing changed.") }
                cur = byID[p]?.parent
            }
        }
        var state: [String: Int] = [:]
        func visit(_ id: String) -> Bool {
            if state[id] == 1 { return false }
            if state[id] == 2 { return true }
            state[id] = 1
            for r in byID[id]?.requires ?? [] where !visit(r.id) { return false }
            state[id] = 2
            return true
        }
        for n in nodes where !visit(n.id) { throw ReviewError.conflict("The prerequisites would form a cycle. Nothing changed.") }
    }

    /// A draft shown as path nodes before it is accepted, every step included.
    public static func preview(_ draft: PathDraft, checks: [String: PlaceCheck], existing: [PathNode]) -> [PathNode] {
        existing + nodes(for: draft, keep: Set(draft.steps.map(\.id)), checks: checks, existing: existing)
    }

    /// Accepts the kept steps as one new path revision. Only verified places join; others are refused.
    /// A draft written for an earlier revision is refused unless the owner confirms it after seeing the current
    /// path (`confirmStale`). Either way the result must still be a valid path, so a step ID that another accept
    /// already added is refused. A refusal writes nothing.
    @discardableResult
    public func accept(_ reviewID: String, keep: Set<String>, checks: [String: PlaceCheck], confirmStale: Bool = false) throws -> PathDecision {
        guard let di = state.drafts.firstIndex(where: { $0.reviewID == reviewID }) else { throw ReviewError.unknown(reviewID) }
        let draft = state.drafts[di]
        guard draft.status == "pending" else { throw ReviewError.notPending(reviewID) }
        let taken = keep.intersection(Self.acceptable(draft, checks: checks))
        guard !taken.isEmpty else { throw ReviewError.nothingToDo }
        var file: PathFile
        let created: Bool
        if let t = draft.tree {
            guard let f = path(t) else { throw ReviewError.changedSince("The path this draft adds to is gone.") }
            if f.revision != draft.baseRevision && !confirmStale { throw ReviewError.stale(seen: draft.baseRevision, now: f.revision) }
            file = f
            created = false
        } else {
            file = PathFile(id: UUID().uuidString.lowercased(), revision: 0,
                            path: ReadingPath(title: draft.title, goal: nil, next: nil, nodes: []), history: [], marks: [:])
            created = true
        }
        let added = Self.nodes(for: draft, keep: taken, checks: checks, existing: file.path.nodes)
        try Self.validate(file.path.nodes + added, added: Set(added.map(\.id)))
        let dropped = Self.dropped(for: draft, keep: taken, existing: file.path.nodes)
        file.path.nodes += added
        file.revision += 1
        let all = taken.count == draft.steps.count
        let note = "Accepted \(all ? "" : "\(taken.count) of ")\(draft.steps.count) step\(draft.steps.count == 1 ? "" : "s")"
        file.history.append(.init(revision: file.revision, at: now(), note: note, path: file.path))
        let dec = PathDecision(id: UUID().uuidString.lowercased(), at: now(), label: note, reviewID: reviewID,
                               previousStatus: draft.status, previousAccepted: draft.acceptedSteps,
                               pathID: file.id, madeRevision: file.revision, created: created, undone: false,
                               dropped: dropped.isEmpty ? nil : dropped)
        state.drafts[di].status = all ? "accepted" : "partlyAccepted"
        state.drafts[di].acceptedSteps = draft.steps.map(\.id).filter { taken.contains($0) }
        state.decisions.append(dec)
        try write(file)
        try saveState()
        return dec
    }

    @discardableResult
    public func decline(_ reviewID: String) throws -> PathDecision {
        guard let di = state.drafts.firstIndex(where: { $0.reviewID == reviewID }) else { throw ReviewError.unknown(reviewID) }
        guard state.drafts[di].status == "pending" else { throw ReviewError.notPending(reviewID) }
        let dec = PathDecision(id: UUID().uuidString.lowercased(), at: now(), label: "Declined the draft", reviewID: reviewID,
                               previousStatus: "pending", previousAccepted: [], pathID: nil, madeRevision: nil, created: false, undone: false)
        state.drafts[di].status = "declined"
        state.decisions.append(dec)
        try saveState()
        return dec
    }

    /// Restores the path revision before an accept, and the draft to waiting. Refuses when the path changed since.
    /// Marks stay: they belong to the reader, and a restored node finds its marks again.
    public func undo(_ decisionID: String) throws {
        guard let i = state.decisions.firstIndex(where: { $0.id == decisionID }) else { throw ReviewError.unknown(decisionID) }
        let dec = state.decisions[i]
        guard !dec.undone else { throw ReviewError.undone }
        if let pid = dec.pathID, let made = dec.madeRevision {
            guard var f = path(pid) else { throw ReviewError.changedSince("The path is gone.") }
            guard f.revision == made else { throw ReviewError.changedSince("The path changed after this. Nothing was undone.") }
            if dec.created {
                try? FileManager.default.removeItem(at: url(pid))
                paths.removeAll { $0.id == pid }
            } else {
                f.history.removeLast()
                guard let prev = f.history.last else { throw ReviewError.changedSince("No earlier revision.") }
                f.revision = prev.revision
                f.path = prev.path
                try write(f)
            }
        }
        if let di = state.drafts.firstIndex(where: { $0.reviewID == dec.reviewID }) {
            state.drafts[di].status = dec.previousStatus
            state.drafts[di].acceptedSteps = dec.previousAccepted
        }
        state.decisions[i].undone = true
        try saveState()
    }

    /// Sets the reader's learning mark. Returns the mark it replaced, for undo.
    @discardableResult
    public func setMark(_ pathID: String, node: String, mark: String) throws -> String {
        guard PathMark.values.contains(mark), var f = path(pathID), f.path.nodes.contains(where: { $0.id == node }) else { throw ReviewError.nothingToDo }
        let old = f.mark(node)
        f.marks[node] = mark == "none" ? nil : PathMark(mark: mark, on: now())
        try write(f)
        return old
    }

    func url(_ id: String) -> URL { root.appendingPathComponent("\(id).json") }

    private func write(_ f: PathFile) throws {
        try JSONEncoder.sanguine.encode(f).write(to: url(f.id), options: [.atomic])
        if let i = paths.firstIndex(where: { $0.id == f.id }) { paths[i] = f } else { paths.append(f) }
    }

    private func saveState() throws {
        try JSONEncoder.sanguine.encode(state).write(to: stateURL, options: [.atomic])
    }
}
