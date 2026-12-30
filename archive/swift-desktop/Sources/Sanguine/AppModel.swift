import AppKit
import SwiftUI
import SanguineCore

/// A row in the library: a local copy, a server book not yet downloaded, or both.
struct LibraryItem: Identifiable, Equatable {
    var local: BookRecord?
    var server: ServerBook?
    var id: String { local?.digest ?? server.map { "server-\($0.id)" } ?? "" }
    var title: String { local?.title ?? server?.title ?? "Untitled" }
    var author: String {
        if let a = local?.author, !a.isEmpty { return a }
        return server?.authors ?? ""
    }
    var percentage: Double? { local?.percentage }
    var digest: String { local?.digest ?? server?.digest ?? "" }
}

struct Notice: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

/// Diagnostics on stderr when SANGUINE_DEBUG is set. Never pass secrets.
func debug(_ s: @autoclosure () -> String) {
    if ProcessInfo.processInfo.environment["SANGUINE_DEBUG"] != nil { FileHandle.standardError.write((s() + "\n").data(using: .utf8)!) }
}

extension JSONEncoder {
    static var sanguineSettings: JSONEncoder { let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; return e }
}

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var books: [BookRecord] = []
    @Published private(set) var sync: SyncState?
    var collectionsEditable: Bool { client?.collectionsEditable == true }
    var collectionsRequireUpdate: Bool { client?.collectionsRequireUpdate == true }
    var collectionsRestricted: Bool { client?.collectionsRestricted == true }
    @Published var syncStatus = "Local only"
    @Published var reader: ReaderModel?
    @Published var notice: Notice?
    @Published var toast: String?
    @Published var busy: String?
    /// A book waiting for the reader to choose between two positions before it opens.
    @Published var choosing: BookRecord?
    /// The private journal: the book shown beside the list, the open sheet, and a counter that redraws views.
    @Published var journalBook: String?
    @Published var journalSheet: JournalSheet?
    @Published private(set) var journalVersion = 0
    /// The server collection the library list is limited to.
    @Published var collectionFilter: Int?
    /// Devices and Agents, shown in place of the library while open.
    @Published var access: AccessModel?
    /// Owner review of agent drafts: jackets and reading paths.
    private(set) var agent: AgentReviewModel?
    /// Changes kept in older sync state after a re-pair, unsent until a person decides.
    @Published var heldChanges = 0

    @Published var settings = Settings() { didSet { if settings != oldValue { saveSettings() } } }
    var themeName: String { get { settings.theme } set { settings.theme = newValue } }
    var softContrast: Bool { get { settings.softContrast } set { settings.softContrast = newValue } }
    var fineRules: Bool { get { settings.fineRules } set { settings.fineRules = newValue } }
    var roundedCorners: Bool { get { settings.roundedCorners } set { settings.roundedCorners = newValue } }
    var libraryView: String { get { settings.libraryView } set { settings.libraryView = newValue } }
    /// While Appearance is open, changes show on the page but stay off the disk until Done.
    var previewing = false { didSet { if !previewing { saveSettings() } } }

    private func saveSettings() {
        guard !previewing, let store, let d = try? JSONEncoder.sanguineSettings.encode(settings) else { return }
        try? d.write(to: store.root.appendingPathComponent("settings.json"), options: [.atomic])
    }

    /// The bundled sans family is present, so the engine can draw it.
    var hasSans: Bool {
        FileManager.default.fileExists(atPath: URL(fileURLWithPath: fontPrefix).deletingLastPathComponent()
            .appendingPathComponent("FiraSans-Regular.ttf").path)
    }

    let store: LibraryStore?
    let highlightStore: HighlightStore?
    /// Local only: no journal field or privacy flag is sent to the server.
    let journalStore: JournalStore?
    /// Estimated reading time, private to this Mac. Never sent to a server.
    private(set) var meter: ReadingMeter?
    /// The day Statistics shows by book, as `YYYY-MM-DD`. Nil, or a day outside the last seven, shows today.
    @Published var statsDay: String?
    /// Bumped when highlights change, so views redraw overlays and lists.
    @Published private(set) var highlightsVersion = 0
    /// Replaced when this Mac pairs, re-pairs or disconnects. See `reconnect()`.
    private(set) var client: SyncClient?
    let deskURL: URL
    let fontPrefix: String
    private var syncing = false
    /// Whether this connection has looked at older outboxes. Each sync retries until it has.
    var transferChecked = false
    private var syncAgain = false
    private var timer: Timer?
    private var toastTask: Task<Void, Never>?

    var palette: Palette {
        Palette(theme: InkTheme.named(themeName), soft: softContrast, fine: fineRules, rounded: roundedCorners)
    }

    init() {
        let env = ProcessInfo.processInfo.environment
        let res = Bundle.main.resourceURL ?? URL(fileURLWithPath: ".")
        deskURL = URL(fileURLWithPath: env["SANGUINE_DESK"] ?? Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/desk").path)
        fontPrefix = env["SANGUINE_FONTS"] ?? res.appendingPathComponent("fonts/Literata").path
        Fonts.register(prefix: fontPrefix)
        var problem: String?
        var store: LibraryStore?
        do { store = try LibraryStore() } catch { problem = "The library folder cannot be opened: \(error.localizedDescription)" }
        self.store = store
        highlightStore = store.map { HighlightStore(libraryRoot: $0.root) }
        journalStore = store.map { JournalStore(libraryRoot: $0.root) }
        var client: SyncClient?
        if let store {
            do {
                if let config = try ServerConfig.load(root: store.root) { client = SyncClient(config: config, root: store.root) }
            } catch {
                problem = "Server connection is off. \(error)"
            }
        }
        self.client = client
        if let root = store?.root, let d = try? Data(contentsOf: root.appendingPathComponent("settings.json")),
           let saved = try? JSONDecoder().decode(Settings.self, from: d) {
            settings = saved
        }
        books = store?.books ?? []
        sync = client?.snapshot()
        if let store { meter = ReadingMeter(store: StatsStore(libraryRoot: store.root), app: self) }
        if let problem { notice = Notice(title: "Sanguine", message: problem) }
        agent = store.map { AgentReviewModel(app: self, root: $0.root) }
        if client != nil {
            syncStatus = "Connecting…"
            Task { await syncNow(catalog: true) }
            timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
                Task { @MainActor in await self?.syncNow(catalog: false) }
            }
        }
    }

    /// Rebuilds the sync client after the credential changed: a new pairing, a re-pair or a disconnect.
    func reconnect() {
        guard let store else { return }
        timer?.invalidate()
        timer = nil
        transferChecked = false
        // Collection IDs belong to one library. Close views that hold IDs from the old connection.
        collectionFilter = nil
        if case .newCollection = journalSheet { journalSheet = nil }
        do {
            client = try ServerConfig.load(root: store.root).map { SyncClient(config: $0, root: store.root) }
        } catch {
            client = nil
            notice = Notice(title: "Sanguine", message: "Server connection is off. \(error)")
        }
        sync = client?.snapshot()
        agent?.libraryChanged()
        guard client != nil else { syncStatus = "Local only"; return }
        syncStatus = "Connecting…"
        Task { await syncNow(catalog: true) }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.syncNow(catalog: false) }
        }
    }

    // MARK: Library

    var items: [LibraryItem] {
        var out: [LibraryItem] = []
        // Sorted: dictionary order changes per launch, and the Reading hero falls back to the first item.
        let serverBooks = (sync?.books.values.map { $0 } ?? []).filter { !$0.trashed }.sorted { $0.id < $1.id }
        for b in books {
            out.append(LibraryItem(local: b, server: serverBooks.first { $0.digest == b.digest }))
        }
        for s in serverBooks where !books.contains(where: { $0.digest == s.digest }) {
            out.append(LibraryItem(local: nil, server: s))
        }
        return out
    }

    var recent: [LibraryItem] {
        items.filter { $0.local?.opened != nil }.sorted { ($0.local?.opened ?? .distantPast) > ($1.local?.opened ?? .distantPast) }
    }

    func conflict(for item: LibraryItem) -> PositionConflict? {
        guard let s = item.server else { return nil }
        return sync?.conflicts[s.progressID]
    }

    func showToast(_ s: String) {
        toast = s
        toastTask?.cancel()
        toastTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            if !Task.isCancelled { toast = nil }
        }
    }

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.init(filenameExtension: "epub")!]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = "Choose EPUB files. Sanguine keeps its own copy of each."
        if panel.runModal() == .OK { importFiles(panel.urls, openFirst: true) }
    }

    /// Copies files into the library, then opens the first.
    func importFiles(_ urls: [URL], openFirst: Bool) {
        guard let store else { return }
        var first: BookRecord?
        for url in urls {
            do {
                let rec = try store.admit(url)
                if first == nil { first = rec }
            } catch {
                notice = Notice(title: "Cannot add \(EPUBMetadata.clean(url.lastPathComponent))", message: "\(error)")
            }
        }
        books = store.books
        linkLocalCopies()
        if openFirst, let first { open(first) }
    }

    func open(_ item: LibraryItem) {
        if let local = item.local { return open(local) }
        guard let server = item.server else { return }
        Task { await download(server, thenOpen: true) }
    }

    func download(_ book: ServerBook, thenOpen: Bool) async {
        guard let client, let store, busy == nil else { return }
        busy = "Downloading \(book.title)…"
        defer { busy = nil }
        do {
            let tmp = try await client.download(book, into: store.root)
            defer { try? FileManager.default.removeItem(at: tmp) }
            let rec = try store.admit(tmp, expected: book.digest, serverID: book.id, title: book.title, author: book.authors)
            books = store.books
            adoptServerPositions(Set([book.progressID]))
            if thenOpen, let r = store.record(rec.digest) { open(r) }
        } catch {
            notice = Notice(title: "Download failed", message: "\(error)\nNothing was added to the library.")
        }
    }

    func open(_ rec: BookRecord, progressOverride: String? = nil) {
        guard let store else { return }
        if let s = server(for: rec), sync?.conflicts[s.progressID] != nil, progressOverride == nil {
            choosing = rec
            return
        }
        let url: URL
        do { url = try store.verify(rec.digest) } catch {
            notice = Notice(title: "Cannot open \(rec.title)", message: "\(error)")
            return
        }
        var r = rec
        r.opened = Date()
        store.update(r)
        books = store.books
        // Opening a book starts its first read in the journal. Ink fills in the date.
        if journalStore?.get(r.digest).reads.isEmpty == true { editJournal(r.digest) { $0.ensureRead(today: Self.today) } }
        reader?.close()
        reader = ReaderModel(app: self, record: r, file: url, progress: progressOverride ?? r.progress ?? "")
        if let reader { meter?.attach(reader) }
    }

    func closeReader() {
        meter?.detach()
        reader?.close()
        reader = nil
    }

    func server(for rec: BookRecord) -> ServerBook? {
        sync?.books.values.first { $0.digest == rec.digest && !$0.trashed }
    }

    private func saveForSync(_ change: () throws -> Void) {
        do { try change() } catch {
            syncStatus = "Sync not saved"
            notice = Notice(title: syncStatus, message: "Keep Sanguine open and try Sync Now again.\n\(error)")
        }
    }

    /// The reader moved deliberately: save it here and queue it for the server.
    func record(_ digest: String, progress: String, percentage: Double) {
        guard let store, var r = store.record(digest) else { return }
        r.progress = progress
        r.percentage = percentage
        store.update(r)
        books = store.books
        if let client, let s = client.bookForLocalEdit(r) {
            saveForSync { try client.choose(s, progress: progress, percentage: percentage) }
            sync = client.snapshot()
            scheduleSync()
        }
    }

    func resolve(_ rec: BookRecord, keepMine: Bool) {
        guard let client, let store, let s = server(for: rec), let c = client.snapshot().conflicts[s.progressID] else { return }
        saveForSync { try client.resolve(s, keepMine: keepMine) }
        var r = store.record(rec.digest) ?? rec
        if keepMine {
            r.progress = c.mine
            r.percentage = c.minePercentage
        } else {
            r.progress = c.theirs
            r.percentage = c.theirsPercentage
        }
        store.update(r)
        books = store.books
        sync = client.snapshot()
        choosing = nil
        scheduleSync()
        open(r, progressOverride: r.progress ?? "")
    }

    // MARK: Journal

    /// Changes one book's journal on disk. A failed write keeps the old journal and says so.
    @discardableResult
    func editJournal(_ digest: String, _ f: (inout BookJournal) -> Void) -> Bool {
        guard let journalStore else { return false }
        do { try journalStore.edit(digest, f) } catch {
            notice = Notice(title: "Journal not saved", message: "\(error)")
            return false
        }
        journalVersion += 1
        return true
    }

    func journal(_ digest: String) -> BookJournal {
        _ = journalVersion
        return journalStore?.get(digest) ?? BookJournal()
    }

    /// Today as `YYYY-MM-DD`. `SANGUINE_TODAY` fixes it for repeatable checks.
    static var today: String {
        let env = ProcessInfo.processInfo.environment["SANGUINE_TODAY"] ?? ""
        return Day.isValid(env) ? env : Day.today()
    }

    // MARK: Collections (server)

    var collections: [ServerCollection] {
        (sync?.collections ?? []).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func collectionItems(_ c: ServerCollection) -> [LibraryItem] {
        items.filter { $0.server.map { c.books.contains($0.id) } ?? false }
    }

    /// Creates a collection on the server, then adds `bookID` when given. Nothing changes here until the server confirms.
    func createCollection(_ name: String, adding bookID: Int? = nil) async -> Bool {
        guard let client, collectionsEditable else { return false }
        let clean = EPUBMetadata.clean(name, limit: 256)
        guard !clean.isEmpty else { return false }
        do {
            let c = try await client.createCollection(name: clean)
            if let bookID { _ = try await client.setMembership(collectionID: c.id, bookID: bookID, member: true) }
            guard client === self.client else { return false }
            sync = client.snapshot()
            showToast("Collection \(c.name) created.")
            return true
        } catch {
            guard client === self.client else { return false }
            sync = client.snapshot()
            notice = Notice(title: "Collection not created", message: "\(error)" + collectionsConnectionHint)
            return false
        }
    }

    /// Added to a failed collection edit only when the cause can be the connection. A server that refused
    /// (restricted) or cannot take edits (needs an update) already says why; "connect" would contradict it.
    private var collectionsConnectionHint: String {
        collectionsRestricted || collectionsRequireUpdate ? "" : "\nCollections change only with a connection to the library server."
    }

    func setMembership(_ c: ServerCollection, item: LibraryItem, member: Bool) async {
        guard let client, collectionsEditable, let book = item.server else { return }
        // A menu drawn before a re-pair can hold the old library's IDs. Send only IDs the current connection shows.
        let now = client.snapshot()
        guard now.books[book.id]?.digest == book.digest, now.collections.contains(where: { $0.id == c.id && $0.name == c.name }) else {
            sync = now
            notice = Notice(title: "\(c.name) not changed", message: "The library connection changed. Open the menu again.")
            return
        }
        do {
            _ = try await client.setMembership(collectionID: c.id, bookID: book.id, member: member)
            guard client === self.client else { return }
            sync = client.snapshot()
            showToast(member ? "Added to \(c.name)." : "Removed from \(c.name). The book stays in the library.")
        } catch {
            guard client === self.client else { return }
            sync = client.snapshot()
            notice = Notice(title: "\(c.name) not changed", message: "\(error)" + collectionsConnectionHint)
        }
    }

    // MARK: Highlights

    func highlights(_ digest: String) -> [Highlight] {
        _ = highlightsVersion
        return highlightStore?.sorted(digest) ?? []
    }

    func saveHighlight(_ digest: String, _ h: Highlight) {
        guard let hs = highlightStore else { return }
        do { try hs.put(digest, h) } catch { notice = Notice(title: "Highlight not saved", message: "\(error)"); return }
        highlightsVersion += 1
        if let client, let rec = store?.record(digest), let s = client.bookForLocalEdit(rec) {
            saveForSync { try client.queueAnnotation(id: h.id, edition: s.edition, action: "upsert", patch: h.patch) }
            sync = client.snapshot()
            scheduleSync()
        }
    }

    func removeHighlight(_ digest: String, _ id: String) {
        guard let hs = highlightStore else { return }
        try? hs.remove(digest, id)
        highlightsVersion += 1
        if let client, let rec = store?.record(digest), let s = client.bookForLocalEdit(rec) {
            saveForSync { try client.queueAnnotation(id: id, edition: s.edition, action: "delete", patch: nil) }
            sync = client.snapshot()
            scheduleSync()
        }
    }

    /// Annotations on this edition in another reader's format, such as a Calibre CFI. Shown, never changed.
    func foreignAnnotations(_ rec: BookRecord) -> [(id: String, quote: String)] {
        guard let s = server(for: rec), let snap = sync else { return [] }
        return snap.annotations.compactMap { id, head in
            guard head.edition == s.edition, !head.deleted else { return nil }
            let obj = head.object
            if Highlight.fromServer(id: id, data: obj) != nil { return nil }
            return (id, EPUBMetadata.clean(obj["quote"] as? String ?? "", limit: 400))
        }.sorted { $0.quote < $1.quote }
    }

    /// Highlights whose change the server kept for review, by ID.
    func highlightConflicts(_ rec: BookRecord) -> [String] {
        guard let s = server(for: rec), let snap = sync else { return [] }
        return snap.annConflicts.filter { $0.value.edition == s.edition }.map(\.key).sorted()
    }

    func resolveHighlight(_ rec: BookRecord, id: String, keepMine: Bool) {
        guard let client else { return }
        saveForSync { try client.resolveAnnotation(id: id, keepMine: keepMine) }
        sync = client.snapshot()
        applyServerAnnotations()
        scheduleSync()
    }

    /// Brings local highlights up to date with server changes that this Mac has no pending edit for.
    private func applyServerAnnotations() {
        guard let client, let hs = highlightStore, let ids = try? client.drainAnnotationChanges(), !ids.isEmpty else { return }
        let snap = client.snapshot()
        var changed = false
        for id in ids {
            guard !client.annotationBusy(id), let head = snap.annotations[id],
                  let book = snap.books.values.first(where: { $0.edition == head.edition }) else { continue }
            let digest = book.digest
            if head.deleted {
                if hs.get(digest, id) != nil { try? hs.remove(digest, id); changed = true }
            } else if var h = Highlight.fromServer(id: id, data: head.object) {
                if let old = hs.get(digest, id) { h.created = old.created; if old.sameContent(h) { continue } }
                try? hs.put(digest, h)
                changed = true
            }
            // Another reader's annotation stays in sync.json only.
        }
        if changed { highlightsVersion += 1 }
        sync = client.snapshot()
    }

    // MARK: Sync

    private var pendingSync: Task<Void, Never>?

    func scheduleSync() {
        pendingSync?.cancel()
        pendingSync = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if !Task.isCancelled { await syncNow(catalog: false) }
        }
    }

    func syncNow(catalog: Bool) async {
        guard let client else { return }
        if syncing { syncAgain = true; return }
        syncing = true
        defer { syncing = false }
        repeat {
            syncAgain = false
            let previous = client.snapshot()
            var transferError: Error?
            if !transferChecked { transferError = await transferOutbox() }
            // A paired Mac neither pulls nor pushes until older outboxes are checked: a head it learned first would let
            // an older change move later and replace a newer position without review. Every failure keeps this gate;
            // a removed pairing says so, anything else (such as a 503) waits and retries on the next sync.
            if !transferChecked {
                if let transferError, Self.accessRemoved(transferError, client) { showAccessRemoved(client) }
                else { syncStatus = "Waiting · earlier changes not checked yet" }
                continue
            }
            do {
                var catalogError: SyncError?
                if catalog || client.snapshot().books.isEmpty {
                    do { try await client.refreshCatalog() }
                    catch SyncError.collectionsUnavailable(let code) { catalogError = .collectionsUnavailable(code) }
                }
                var moved = try await client.pull()
                sync = client.snapshot()
                linkLocalCopies()
                applyServerAnnotations()
                // A catalog check or re-pair can finish a restore before pull sees any new events.
                let current = client.snapshot()
                if previous.generation != current.generation || (catalog && current.libraryID != nil && current.libraryID != current.generation) {
                    moved.formUnion(current.heads.keys)
                }
                adoptServerPositions(moved)
                try await client.push()
                sync = client.snapshot()
                applyServerAnnotations()
                // A delayed review receipt can itself require a pull, including changes to other books.
                let changed = client.snapshot().heads.filter { current.heads[$0.key] != $0.value }
                if !changed.isEmpty { adoptServerPositions(Set(changed.keys)) }
                if let catalogError { syncStatus = catalogError.description }
                else if collectionsRestricted { syncStatus = SyncError.collectionRestricted.description }
                else if collectionsRequireUpdate { syncStatus = SyncError.collectionUpdateRequired.description }
                else { syncStatus = "Synced " + Self.time.string(from: Date()) }
            } catch {
                debug("sync: \(error)")
                applyServerAnnotations()
                sync = client.snapshot()
                let waiting = (sync?.inflight.count ?? 0) + (sync?.queued.count ?? 0)
                    + (sync?.annInflight.count ?? 0) + (sync?.annQueued.count ?? 0)
                syncStatus = (error is SyncError && "\(error)".hasPrefix("Offline") ? "Offline" : "Sync failed") + (waiting > 0 ? " · \(waiting) waiting" : "")
                if case SyncError.http = error { notice = Notice(title: "Sync", message: "\(error)") }
                if case SyncError.unidentifiedLibrary = error { notice = Notice(title: "Sync stopped", message: "\(error)") }
                if Self.accessRemoved(error, client) { showAccessRemoved(client) }
            }
        } while syncAgain
    }

    /// A 401 to a paired Mac: the library removed it. It never falls back to another credential.
    static func accessRemoved(_ error: Error, _ client: SyncClient) -> Bool {
        if case SyncError.http(401, _) = error { return client.config.isPaired }
        return false
    }

    /// Its own changes and those held from earlier pairings stay on this Mac.
    func showAccessRemoved(_ client: SyncClient) {
        let s = client.snapshot()
        let waiting = s.inflight.count + s.queued.count + s.annInflight.count + s.annQueued.count + heldChanges
        syncStatus = "Access removed" + (waiting > 0 ? " · \(waiting) waiting" : "")
        notice = Notice(title: "This Mac lost its access", message: "The library no longer accepts this Mac. Its unsent changes stay here. Pair it again in Devices.")
    }

    private static let time: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return f
    }()

    /// Matches local copies to server books by digest, once each.
    private func linkLocalCopies() {
        guard let client, let store else { return }
        for b in store.books where b.serverID == nil {
            guard let s = client.snapshot().books.values.first(where: { $0.digest == b.digest && !$0.trashed }) else { continue }
            var r = b
            r.serverID = s.id
            store.update(r)
            saveForSync { try client.link(s, localProgress: r.progress, percentage: r.percentage) }
            // Highlights made before the server knew this copy go up once.
            let snap = client.snapshot()
            for h in highlightStore?.all(b.digest) ?? [] where snap.annBase[h.id] == nil && !client.annotationBusy(h.id) {
                saveForSync { try client.queueAnnotation(id: h.id, edition: s.edition, action: "upsert", patch: h.patch) }
            }
        }
        books = store.books
        sync = client.snapshot()
    }

    /// Takes the server's chosen position for books this Mac is not reading and has no unsent choice for.
    /// An open book only gets an offer; the visible page never changes by itself.
    private func adoptServerPositions(_ moved: Set<String>) {
        guard let client, let store else { return }
        let s = client.snapshot()
        for book in s.books.values where !book.trashed {
            let pid = book.progressID
            guard let head = s.heads[pid], head.revision == 0 || head.progress.map(Position.isSanguine) == true,
                  s.conflicts[pid] == nil, s.queued[pid] == nil, s.inflight[pid] == nil,
                  var rec = store.record(book.digest), moved.contains(pid) || rec.progress == nil,
                  rec.progress != head.progress else { continue }
            if let reader, reader.record.digest == rec.digest, head.progress != nil {
                reader.offerRemote(head)
                continue
            }
            rec.progress = head.progress
            rec.percentage = head.percentage
            store.update(rec)
        }
        books = store.books
    }
}
