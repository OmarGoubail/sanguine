import AppKit
import SwiftUI
import SanguineCore

/// Owner review of agent drafts: jackets and reading paths. Drafts arrive in the local inbox; places are checked by
/// a private engine on a background queue, so the open book and its saved position never move. Every decision can
/// be undone from the bar that follows it.
@MainActor
final class AgentReviewModel: ObservableObject {
    struct UndoOffer: Identifiable, Equatable {
        let id = UUID()
        let message: String
        let decision: String?
        let kind: String
        static func == (a: UndoOffer, b: UndoOffer) -> Bool { a.id == b.id }
    }

    unowned let app: AppModel
    let jackets: JacketReviewStore
    let paths: PathStore
    let root: URL
    private let queue = DispatchQueue(label: "sanguine.places", qos: .userInitiated)
    /// Bumped on every change, so the library sidebar's counts and covers redraw too.
    @Published private(set) var version = 0 { didSet { app.objectWillChange.send() } }
    @Published var offer: UndoOffer?
    @Published var jacketFilter = "pending" { didSet { if jacketSource == "library" { refreshServerJackets() } } }
    /// Where the Jackets screen reviews: "library" (the server, as owner) or "local" (drafts on this Mac).
    @Published var jacketSource = "local" { didSet { if jacketSource == "library" { refreshServerJackets() } } }
    @Published private(set) var server = ServerState.none
    @Published private(set) var serverDrafts: [ServerJacketDraft] = []
    @Published private(set) var serverBooks: [Int: JacketBook] = [:]
    /// Jacket drafts waiting on the library, from the last pending list.
    @Published private(set) var serverPending = 0 { didSet { if serverPending != oldValue { app.objectWillChange.send() } } }
    @Published var selectedPath: String? { didSet { if selectedPath != oldValue { clearOffer() } } }
    @Published var pathMode = "outline"
    @Published var selectedNode: String?
    /// Steps the owner unticked in a draft, by review ID.
    @Published var leftOut: [String: Set<String>] = [:]
    /// Place checks by draft review ID or path ID, then by step or node ID.
    @Published private(set) var checks: [String: [String: PlaceCheck]] = [:]
    private var covers: [String: NSImage?] = [:]
    private var offerTask: Task<Void, Never>?
    /// Bumped when this Mac pairs, re-pairs or disconnects. A server reply from an earlier library is dropped.
    private var library = 0

    /// The owner's view of the library server's jackets.
    enum ServerState: Equatable {
        /// No library, or no paired device.
        case none
        /// Paired as a reader: the library refuses owner review, so the Mac does not ask.
        case reader
        case loading
        case ready
        case refused(String)
    }

    init(app: AppModel, root: URL) {
        self.app = app
        self.root = root
        jackets = JacketReviewStore(libraryRoot: root)
        paths = PathStore(libraryRoot: root)
        take()
        if hasLibrary { jacketSource = "library"; refreshServerJackets() }
    }

    // MARK: Books as agents name them

    var agentBooks: [AgentBook] {
        app.books.map { b in
            let s = app.server(for: b)
            return AgentBook(digest: b.digest, ids: Set([b.digest] + (s.map { ["\($0.id)"] } ?? [])),
                             editions: Set([b.digest] + (s.map { [$0.edition] } ?? [])), title: b.title,
                             authors: b.author.isEmpty ? [] : [b.author], revision: 0)
        }
    }

    func book(_ digestOrEdition: String) -> BookRecord? {
        app.books.first { $0.digest == digestOrEdition } ?? app.books.first { app.server(for: $0)?.edition == digestOrEdition }
    }

    func cover(_ digest: String) -> NSImage? {
        if let c = covers[digest] { return c }
        let img = app.store.flatMap { try? $0.verify(digest) }.flatMap(EPUBCover.read).flatMap(NSImage.init(data:))
        covers[digest] = img
        return img
    }

    /// Takes new drafts from the inbox and checks new path drafts.
    func take() {
        let sum = AgentInbox.take(libraryRoot: root, jackets: jackets, paths: paths, books: agentBooks)
        version += 1
        if sum.jackets + sum.paths + sum.rejected > 0 {
            var parts: [String] = []
            if sum.jackets > 0 { parts.append("\(sum.jackets) jacket\(sum.jackets == 1 ? "" : "s")") }
            if sum.paths > 0 { parts.append("\(sum.paths) path draft\(sum.paths == 1 ? "" : "s")") }
            if sum.rejected > 0 { parts.append("\(sum.rejected) refused") }
            app.showToast("New from agents: " + parts.joined(separator: ", "))
        }
        for d in paths.pending where checks[d.reviewID] == nil { checkDraft(d) }
        takeFromServer()
    }

    /// Path drafts the library server holds for this owner. A reader Mac, or one without a server, has no owner
    /// client and skips this. The server cannot record path decisions yet, so they stay on this Mac.
    private func takeFromServer() {
        guard let owner else { return }
        let editions = Set(agentBooks.flatMap(\.editions))
        let asked = library
        Task { [weak self] in
            guard let listed = try? await ServerPathReview.list(client: owner), let self, self.library == asked else { return }
            let sum = ServerPathReview.take(listed, store: self.paths, knownEdition: { editions.contains($0) })
            guard sum.received + sum.refused > 0 else { return }
            self.version += 1
            if sum.received > 0 { self.app.showToast("New from agents: \(sum.received) path draft\(sum.received == 1 ? "" : "s")") }
            for d in self.paths.pending where self.checks[d.reviewID] == nil { self.checkDraft(d) }
        }
    }

    var pendingCount: Int { jackets.pending.count + paths.pending.count }

    /// The credential changed. Drafts, books and undo offers from the earlier library leave the screen, and replies
    /// still on the way from it are dropped, so nothing seen on one library is decided on another.
    func libraryChanged() {
        library += 1
        serverDrafts = []
        serverBooks = [:]
        serverPending = 0
        if offer?.kind == "serverJacket" { clearOffer() }
        server = .none
        if jacketSource == "library" { refreshServerJackets() }
        takeFromServer()
    }

    // MARK: Jackets on the library server

    /// The same owner entry point as Devices: an owner pairing, else the legacy token only on a Mac that never paired.
    var owner: AccessClient? { AccessClient.owner(root: root) }
    var isReaderMac: Bool { owner == nil && (try? PairedDevice.load(root: root)) != nil }
    var hasLibrary: Bool { owner != nil || isReaderMac }
    /// Why there is no owner client when this Mac is not a reader: a pairing file it cannot read, or none at all.
    var noOwnerReason: String {
        FileManager.default.fileExists(atPath: PairedDevice.fileURL(root: root).path)
            ? "This Mac's pairing file cannot be read, so it sends nothing to the library. Pair this Mac again in Devices and agents."
            : "This Mac has no owner pairing. Pair it as an owner in Devices and agents to review the library's jackets."
    }

    func serverBook(_ id: Int) -> JacketBook? { serverBooks[id] }

    /// Local copy of a server book, by digest or edition, for its original cover.
    func localBook(_ b: JacketBook) -> BookRecord? { app.books.first { $0.digest == b.digest } ?? book(b.edition) }

    func refreshServerJackets() {
        guard let owner else { server = isReaderMac ? .reader : .none; serverDrafts = []; return }
        let status = jacketFilter == "skipped" ? "skipped" : jacketFilter
        if server != .ready { server = .loading }
        let asked = library
        Task { [weak self] in
            let review = ServerJacketReview(client: owner)
            do {
                let books = try await review.books()
                let byID = Dictionary(books.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                let drafts = try await review.list(status: status, editions: { byID[$0]?.editions })
                guard let self, self.library == asked else { return }
                self.serverBooks = byID
                self.serverDrafts = drafts
                if status == "pending" { self.serverPending = drafts.count }
                self.server = .ready
            } catch {
                guard let self, self.library == asked else { return }
                self.server = .refused("\(error)")
                self.serverDrafts = []
            }
        }
    }

    /// Accepts or skips on the library as one decision. A draft this Mac refused is never sent as accepted.
    func decideOnServer(_ items: [(ServerJacketDraft, Bool)], message: String) {
        guard let owner else { return }
        let asked = library
        Task { [weak self] in
            do {
                let d = try await ServerJacketReview(client: owner).decide(items.map { (draft: $0.0, accept: $0.1) })
                guard self?.library == asked else { return }
                self?.show(UndoOffer(message: message + " on the library.", decision: d.decisionID, kind: "serverJacket"))
            } catch { self?.show(UndoOffer(message: "\(error)", decision: nil, kind: "info")) }
            self?.refreshServerJackets()
        }
    }

    func useOriginalOnServer(_ book: Int) {
        guard let owner else { return }
        let title = serverBooks[book]?.title ?? "The book"
        Task { [weak self] in
            do {
                try await ServerJacketReview(client: owner).useOriginal(book: book)
                self?.show(UndoOffer(message: "\(title) uses its original cover on the library.", decision: nil, kind: "info"))
            } catch { self?.show(UndoOffer(message: "\(error)", decision: nil, kind: "info")) }
            self?.refreshServerJackets()
        }
    }

    private func undoOnServer(_ id: String) {
        guard let owner else { return }
        Task { [weak self] in
            do {
                let r = try await ServerJacketReview(client: owner).undo(id)
                let kept = r.untouched.count
                self?.show(UndoOffer(message: kept > 0 ? "Undone on the library. \(kept) book changed later and kept its jacket." : "Undone on the library.",
                                     decision: nil, kind: "info"))
            } catch { self?.show(UndoOffer(message: "\(error)", decision: nil, kind: "info")) }
            self?.refreshServerJackets()
        }
    }

    // MARK: Jackets

    func jacket(for digest: String) -> JacketDraft? {
        _ = version
        return jackets.jacket(for: digest)
    }

    func decide(_ items: [(String, Bool)], message: String) {
        do {
            let d = try jackets.decide(items.map { (reviewID: $0.0, accept: $0.1) }, label: message)
            show(UndoOffer(message: message, decision: d.id, kind: "jacket"))
        } catch { app.showToast("\(error)") }
        version += 1
    }

    func useOriginal(_ digest: String) {
        let title = book(digest)?.title ?? "This book"
        do {
            let d = try jackets.useOriginal(digest, label: "original")
            show(UndoOffer(message: "\(title) uses its original cover", decision: d.id, kind: "jacket"))
        } catch { app.showToast("\(error)") }
        version += 1
    }

    func undo(_ o: UndoOffer) {
        guard let id = o.decision else { return }
        do {
            if o.kind == "serverJacket" {
                offer = nil
                undoOnServer(id)
                return
            } else if o.kind == "jacket" {
                let kept = try jackets.undo(id)
                show(UndoOffer(message: kept > 0 ? "Undone. \(kept) book changed later and kept its jacket." : "Undone", decision: nil, kind: "info"))
            } else if o.kind == "mark" {
                let parts = id.split(separator: "\n").map(String.init)
                if parts.count == 3 { try paths.setMark(parts[0], node: parts[1], mark: parts[2]) }
                show(UndoOffer(message: "Mark restored", decision: nil, kind: "info"))
            } else {
                try paths.undo(id)
                if let p = selectedPath, paths.path(p) == nil, let d = paths.decisions.first(where: { $0.id == id }) { selectedPath = "draft:" + d.reviewID }
                show(UndoOffer(message: "Undone on this Mac. The draft is waiting again.", decision: nil, kind: "info"))
            }
        } catch { show(UndoOffer(message: "\(error)", decision: nil, kind: "info")) }
        version += 1
    }

    /// Navigation clears the undo bar, so it never sits over another screen's content.
    func clearOffer() { offer = nil; offerTask?.cancel() }

    private func show(_ o: UndoOffer) {
        offer = o
        offerTask?.cancel()
        offerTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: o.decision == nil ? 4_000_000_000 : 9_000_000_000)
            if !Task.isCancelled, offer == o { offer = nil }
        }
    }

    // MARK: Paths

    /// A resolver over a snapshot of the library: edition to the verified copy. `verify` hashes the file again.
    private var resolver: PlaceResolver {
        var digests: [String: String] = [:]
        for b in agentBooks { for e in b.editions { digests[e] = b.digest } }
        let store = app.store
        return PlaceResolver(desk: app.deskURL, fontPrefix: app.fontPrefix) { edition in
            digests[edition].flatMap { try? store?.verify($0) }
        }
    }

    func checkDraft(_ d: PathDraft) {
        let key = d.reviewID, steps = d.steps, resolver = self.resolver
        checks[key] = Dictionary(uniqueKeysWithValues: steps.filter { $0.kind == "reading" }.map { ($0.id, PlaceCheck.checking) })
        queue.async {
            let found = resolver.check(steps)
            Task { @MainActor in self.checks[key] = found }
        }
    }

    func recheck(_ f: PathFile) {
        let key = f.id, nodes = f.path.nodes, resolver = self.resolver
        if checks[key] == nil {
            checks[key] = Dictionary(uniqueKeysWithValues: nodes.filter { $0.kind == "reading" }.map { ($0.id, PlaceCheck.checking) })
        }
        queue.async {
            let found = resolver.recheck(nodes)
            Task { @MainActor in self.checks[key] = found }
        }
    }

    func keep(_ d: PathDraft) -> Set<String> {
        PathStore.acceptable(d, checks: checks[d.reviewID] ?? [:]).subtracting(leftOut[d.reviewID] ?? [])
    }

    func toggle(_ d: PathDraft, _ step: String) {
        var s = leftOut[d.reviewID] ?? []
        if s.contains(step) { s.remove(step) } else { s.insert(step) }
        leftOut[d.reviewID] = s
    }

    /// Accepts the ticked, verified steps. A draft written for an earlier revision needs `confirmStale`, which the
    /// review offers only after it shows the current path and what changed.
    func accept(_ d: PathDraft, confirmStale: Bool = false) {
        do {
            let dec = try paths.accept(d.reviewID, keep: keep(d), checks: checks[d.reviewID] ?? [:], confirmStale: confirmStale)
            if let pid = dec.pathID {
                selectedPath = pid
                checks[pid] = nil
                if let f = paths.path(pid) { recheck(f) }
            }
            let left = (dec.dropped?.count ?? 0) > 0 ? " \(dec.dropped!.count) link\(dec.dropped!.count == 1 ? "" : "s") to left-out steps removed." : ""
            show(UndoOffer(message: dec.label + " on this Mac only." + left + " " + Self.localNote(d), decision: dec.id, kind: "path"))
        } catch { app.showToast("\(error)") }
        version += 1
    }

    func decline(_ d: PathDraft) {
        do {
            let dec = try paths.decline(d.reviewID)
            show(UndoOffer(message: "Declined on this Mac only. " + Self.localNote(d), decision: dec.id, kind: "path"))
        } catch { app.showToast("\(error)") }
        version += 1
    }

    func setMark(_ pathID: String, _ node: String, _ mark: String) {
        guard let old = try? paths.setMark(pathID, node: node, mark: mark) else { return }
        show(UndoOffer(message: "Marked \(PathsLabels.mark(mark).lowercased()). Reading progress does not set this.",
                       decision: [pathID, node, old].joined(separator: "\n"), kind: "mark"))
        version += 1
    }

    /// What a path decision did not reach. Nothing is sent: the library has no path decision route.
    static func localNote(_ d: PathDraft) -> String {
        d.serverAgent == nil ? "No one else was told." : "The library still lists this proposal as pending, and the agent was not told."
    }

    /// Opens the book at the node's range: at the chosen position when it is inside the range, else at its start.
    /// Opening saves nothing; only a deliberate page turn does. A place this Mac has not verified never opens:
    /// unchecked, unresolved or changed ranges could point anywhere.
    func open(_ n: PathNode, check: PlaceCheck?) {
        guard check?.state == .verified else {
            app.showToast("This place is not verified on this Mac, so Sanguine will not open it.")
            return
        }
        guard let ed = n.edition, let r = n.range, let rec = book(ed) else { return }
        var at = r.start
        if let p = rec.progress, let c = Position.parse(p), let a = Position.parse(r.start), let b = Position.parse(r.end),
           (c.spine, c.offset) >= (a.spine, a.offset), (c.spine, c.offset) < (b.spine, b.offset),
           c.spine != a.spine || c.hash == a.hash, c.spine != b.spine || c.hash == b.hash { at = p }
        app.open(rec, progressOverride: at)
    }
}

enum PathsLabels {
    static func mark(_ m: String) -> String {
        switch m { case "learning": return "Learning"; case "understood": return "Understood"; case "skipped": return "Skipped"; default: return "Not started" }
    }

    static func state(_ c: PlaceCheck?) -> String {
        switch c?.state {
        case .verified?: return "Verified"
        case .notInLibrary?: return "Not in library"
        case .unresolved?: return "Unresolved"
        case .changed?: return "Changed"
        case .checking?: return "Checking…"
        case nil: return ""
        }
    }
}
