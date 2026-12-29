import Foundation
import Observation

/// What happened to one picked file. Each file is reported once.
struct ImportResult: Identifiable, Equatable {
    enum Outcome: Equatable {
        case added
        case alreadyHere
        case notEPUB
        case damaged
        case tooLarge
    }

    let id = UUID()
    let filename: String
    let outcome: Outcome
    let digest: String?
}

@Observable @MainActor
final class AppModel {
    private let store: LibraryStore?
    private(set) var books: [BookRecord] = []
    /// The book on screen, or nil for the library. Restored after a relaunch.
    var openDigest: String?
    var importResults: [ImportResult]?
    let storeError: String?
    /// The private library server link. It shares this store and works offline; signed out, it does nothing.
    let connection: PhoneConnection?
    /// How every book looks. Lives beside library.json.
    let appearance: AppearanceStore

    init(root: URL = LibraryStore.defaultRoot()) {
        do {
            store = try LibraryStore(root: root)
            storeError = nil
        } catch {
            store = nil
            storeError = "The library folder could not be opened. \(error.localizedDescription)"
        }
        connection = store.map { PhoneConnection(store: $0) }
        books = store?.books ?? []
        appearance = AppearanceStore(root: root)
        connection?.onChange = { [weak self] in self?.reload() }
    }

    /// Rereads the store after the connection adopted a position, changed highlights or downloaded a book.
    func reload() {
        books = store?.books ?? []
        syncRevision += 1
    }

    /// Counts sync changes, so views of the highlight files, which are not observable, redraw.
    private(set) var syncRevision = 0

    /// Highlights live in the connection's cached store so sync and the reader see the same files.
    var highlights: HighlightStore? { connection?.highlights }

    /// Server books with no copy on this phone yet.
    var remoteOnly: [ServerBook] {
        let here = Set(books.map(\.digest))
        return (connection?.books ?? []).filter { !$0.trashed && !here.contains($0.digest) }
    }

    /// Downloads a server book, verified against its digest, and adds it to the library.
    func download(_ book: ServerBook) async -> BookRecord? {
        let rec = await connection?.download(book)
        reload()
        return rec
    }

    /// The book to continue: the one opened most recently.
    var continueBook: BookRecord? {
        books.filter { $0.opened != nil }.max { $0.opened! < $1.opened! }
    }

    /// Every other book, most recent first.
    var otherBooks: [BookRecord] {
        let current = continueBook?.digest
        return books.filter { $0.digest != current }
            .sorted { ($0.opened ?? $0.added) > ($1.opened ?? $1.added) }
    }

    func record(_ digest: String) -> BookRecord? { books.first { $0.digest == digest } }

    func session(for book: BookRecord) -> EngineSession? {
        guard let store else { return nil }
        return EngineSession.book(digest: book.digest, file: store.fileURL(book.digest), fontPrefix: Self.fonts)
    }

    /// A second engine for the same copy, for search only. It starts on the first query.
    func searchSession(for book: BookRecord) -> SearchSession? {
        guard let store else { return nil }
        return SearchSession.book(digest: book.digest, file: store.fileURL(book.digest), fontPrefix: Self.fonts)
    }

    private static var fonts: String { Bundle.main.resourceURL!.appendingPathComponent("fonts/Literata").path }

    // MARK: Import

    /// Copies picked files into the library. Security-scoped URLs from Files are opened only for the copy.
    func importFiles(_ urls: [URL]) {
        guard let store else { return }
        var results: [ImportResult] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let name = EPUBMetadata.clean(url.lastPathComponent, limit: 120)
            let known = Set(store.books.map(\.digest))
            do {
                let rec = try store.admit(url)
                results.append(ImportResult(filename: name, outcome: known.contains(rec.digest) ? .alreadyHere : .added,
                                            digest: rec.digest))
            } catch LibraryError.tooLarge {
                results.append(ImportResult(filename: name, outcome: .tooLarge, digest: nil))
            } catch {
                let epub = url.pathExtension.lowercased() == "epub"
                results.append(ImportResult(filename: name, outcome: epub ? .damaged : .notEPUB, digest: nil))
            }
        }
        books = store.books
        importResults = results
        if results.contains(where: { $0.outcome == .added }), let connection { Task { await connection.sync() } }
    }

    // MARK: Reading position

    /// Opening a book orders the library. It does not change the chosen position.
    func markOpened(_ digest: String) {
        guard let store, var rec = store.record(digest) else { return }
        rec.opened = Date()
        store.update(rec)
        books = store.books
    }

    /// Saves the position after a deliberate turn. Opening, resizing and restoring never call this.
    func saveProgress(_ digest: String, progress: String, percentage: Double) {
        guard let store, var rec = store.record(digest), Position.isStorable(progress) else { return }
        rec.progress = progress
        rec.percentage = percentage
        rec.opened = Date()
        store.update(rec)
        books = store.books
        connection?.queueProgress(rec)
    }
}
