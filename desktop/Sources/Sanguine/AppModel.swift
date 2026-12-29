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
    @Published var syncStatus = "Local only"
    @Published var reader: ReaderModel?
    @Published var notice: Notice?
    @Published var toast: String?
    @Published var busy: String?
    /// A book waiting for the reader to choose between two positions before it opens.
    @Published var choosing: BookRecord?

    /// Reading settings, kept in `settings.json` beside the library.
    struct Settings: Codable, Equatable {
        var theme = "Blood"
        var softContrast = false
        var fineRules = false
        var roundedCorners = true
        var typeSize = 20.0
        var pages = "Auto"
        var libraryView = "home"
    }

    @Published var settings = Settings() { didSet { if settings != oldValue { saveSettings() } } }
    var themeName: String { get { settings.theme } set { settings.theme = newValue } }
    var softContrast: Bool { get { settings.softContrast } set { settings.softContrast = newValue } }
    var fineRules: Bool { get { settings.fineRules } set { settings.fineRules = newValue } }
    var roundedCorners: Bool { get { settings.roundedCorners } set { settings.roundedCorners = newValue } }
    var typeSize: Double { get { settings.typeSize } set { settings.typeSize = newValue } }
    var pagesMode: String { get { settings.pages } set { settings.pages = newValue } }
    var libraryView: String { get { settings.libraryView } set { settings.libraryView = newValue } }

    private func saveSettings() {
        guard let store, let d = try? JSONEncoder.sanguineSettings.encode(settings) else { return }
        try? d.write(to: store.root.appendingPathComponent("settings.json"), options: [.atomic])
    }

    let store: LibraryStore?
    let client: SyncClient?
    let deskURL: URL
    let fontPrefix: String
    private var syncing = false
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
            settings.typeSize = min(max(settings.typeSize, 12), 40)
        }
        books = store?.books ?? []
        sync = client?.snapshot()
        if let problem { notice = Notice(title: "Sanguine", message: problem) }
        if client != nil {
            syncStatus = "Connecting…"
            Task { await syncNow(catalog: true) }
            timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
                Task { @MainActor in await self?.syncNow(catalog: false) }
            }
        }
    }

    // MARK: Library

    var items: [LibraryItem] {
        var out: [LibraryItem] = []
        let serverBooks = (sync?.books.values.map { $0 } ?? []).filter { !$0.trashed }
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
        reader?.close()
        reader = ReaderModel(app: self, record: r, file: url, progress: progressOverride ?? r.progress ?? "")
    }

    func closeReader() {
        reader?.close()
        reader = nil
    }

    func server(for rec: BookRecord) -> ServerBook? {
        sync?.books.values.first { $0.digest == rec.digest && !$0.trashed }
    }

    /// The reader moved deliberately: save it here and queue it for the server.
    func record(_ digest: String, progress: String, percentage: Double) {
        guard let store, var r = store.record(digest) else { return }
        r.progress = progress
        r.percentage = percentage
        store.update(r)
        books = store.books
        if let client, let s = server(for: r) {
            try? client.choose(s, progress: progress, percentage: percentage)
            sync = client.snapshot()
            scheduleSync()
        }
    }

    func resolve(_ rec: BookRecord, keepMine: Bool) {
        guard let client, let store, let s = server(for: rec), let c = client.snapshot().conflicts[s.progressID] else { return }
        try? client.resolve(s, keepMine: keepMine)
        var r = store.record(rec.digest) ?? rec
        if keepMine {
            r.progress = c.mine
            r.percentage = c.minePercentage
        } else if let theirs = c.theirs {
            r.progress = theirs
            r.percentage = c.theirsPercentage
        }
        store.update(r)
        books = store.books
        sync = client.snapshot()
        choosing = nil
        scheduleSync()
        open(r, progressOverride: r.progress ?? "")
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
            do {
                if catalog || client.snapshot().books.isEmpty { try await client.refreshCatalog() }
                let moved = try await client.pull()
                sync = client.snapshot()
                linkLocalCopies()
                try await client.push()
                sync = client.snapshot()
                adoptServerPositions(moved)
                syncStatus = "Synced " + Self.time.string(from: Date())
            } catch {
                debug("sync: \(error)")
                sync = client.snapshot()
                let waiting = (sync?.inflight.count ?? 0) + (sync?.queued.count ?? 0)
                syncStatus = (error is SyncError && "\(error)".hasPrefix("Offline") ? "Offline" : "Sync failed") + (waiting > 0 ? " · \(waiting) waiting" : "")
                if case SyncError.http = error { notice = Notice(title: "Sync", message: "\(error)") }
            }
        } while syncAgain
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
            try? client.link(s, localProgress: r.progress, percentage: r.percentage)
        }
        books = store.books
        sync = client.snapshot()
    }

    /// Takes the server's chosen position for books this Mac is not reading and has no unsent choice for.
    /// An open book only gets an offer; the visible page never changes by itself.
    private func adoptServerPositions(_ moved: Set<String>) {
        guard let client, let store else { return }
        let s = client.snapshot()
        for pid in moved {
            guard let head = s.heads[pid], let p = head.progress, Position.isSanguine(p),
                  s.conflicts[pid] == nil, s.queued[pid] == nil, s.inflight[pid] == nil,
                  let book = s.books.values.first(where: { $0.progressID == pid }),
                  var rec = store.record(book.digest), rec.progress != p else { continue }
            if let reader, reader.record.digest == rec.digest {
                reader.offerRemote(head)
                continue
            }
            rec.progress = p
            rec.percentage = head.percentage
            store.update(rec)
        }
        // A book downloaded after its head arrived.
        for book in s.books.values {
            guard let head = s.heads[book.progressID], let p = head.progress, Position.isSanguine(p),
                  var rec = store.record(book.digest), rec.progress == nil, s.conflicts[book.progressID] == nil else { continue }
            rec.progress = p
            rec.percentage = head.percentage
            store.update(rec)
        }
        books = store.books
    }
}
