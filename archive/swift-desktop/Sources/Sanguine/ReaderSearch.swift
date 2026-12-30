import Foundation
import SanguineCore

/// The Search panel's query and results. Search runs in its own read-only engine process on its own queue, so
/// typing never waits behind page turns and turns never wait behind a search. Nothing here moves the page or
/// saves a position; only opening a result does.
@MainActor
final class ReaderSearch: ObservableObject {
    enum State: Equatable {
        /// Fewer than two letters.
        case idle
        /// Batches are still coming. `hits` holds the ones found so far.
        case searching
        case done
        case failed(String)
    }

    @Published var query = ""
    @Published private(set) var hits: [SearchHit] = []
    /// The book holds more matches than the panel shows.
    @Published private(set) var more = false
    @Published private(set) var state: State = .idle
    /// The query the hits belong to.
    @Published private(set) var searched = ""
    /// Why the search ended before the end of the book. The hits before that point stay.
    @Published private(set) var stopped: String?
    /// Spine entries the engine could not search completely.
    @Published private(set) var skipped: [Int] = []

    private let engine: SearchEngine
    private var ticket: Ticket?

    init(executable: URL, epub: URL, fontPrefix: String) {
        engine = SearchEngine(executable: executable, epub: epub, fontPrefix: fontPrefix)
    }

    /// Lets queued engine work and late replies recognize that the reader replaced or closed this request.
    final class Ticket: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        func cancel() { lock.lock(); stopped = true; lock.unlock() }
        var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
    }

    struct Cancelled: Error {}

    /// The query changed. Starts at once; the previous search stops at its next batch, and its rows disappear
    /// so they cannot be opened under the new query.
    func changed() {
        guard let q = BookSearch.query(query) else {
            ticket?.cancel()
            ticket = nil
            show([], more: false, stopped: nil, skipped: [], state: .idle, for: "")
            return
        }
        // Typing a trailing space keeps the same search running.
        if q == searched, state == .searching || state == .done { return }
        ticket?.cancel()
        let t = Ticket()
        ticket = t
        show([], more: false, stopped: nil, skipped: [], state: .searching, for: q)
        let e = engine
        e.queue.async { [weak self] in
            guard !t.cancelled else { return }
            let deliver: (BookSearch.Collected, State) -> Void = { r, st in
                DispatchQueue.main.async {
                    guard let self, self.ticket === t, !t.cancelled else { return }
                    self.show(r.hits, more: r.more, stopped: r.stopped, skipped: r.skipped, state: st, for: q)
                }
            }
            do {
                let desk = try e.ready()
                let r = try BookSearch.collect(first: BookSearch.firstLimit, { cursor, limit in
                    if t.cancelled { throw Cancelled() }
                    return try desk.search(q, limit: limit, cursor: cursor)
                }, progress: { deliver($0, .searching) })
                deliver(r, .done)
            } catch is Cancelled {
            } catch {
                let why = "\(error)"
                DispatchQueue.main.async {
                    guard let self, self.ticket === t, !t.cancelled else { return }
                    self.show([], more: false, stopped: nil, skipped: [], state: .failed(why), for: q)
                }
            }
        }
    }

    private func show(_ h: [SearchHit], more m: Bool, stopped s: String?, skipped k: [Int], state st: State, for q: String) {
        hits = h; more = m; stopped = s; skipped = k; state = st; searched = q
    }

    /// The reader closed or reopened the book: queued work and late replies are dropped, the engine process
    /// ends, and an unfinished search shows nothing until `changed()` runs it again. The query stays.
    func close() {
        ticket?.cancel()
        ticket = nil
        if state == .searching { show([], more: false, stopped: nil, skipped: [], state: .idle, for: "") }
        let e = engine
        e.queue.async { e.close() }
    }
}

/// The search engine process. Used only on `queue`.
final class SearchEngine: @unchecked Sendable {
    let queue = DispatchQueue(label: "sanguine.search", qos: .userInitiated)
    private let executable: URL, epub: URL, fontPrefix: String
    private var desk: DeskEngine?

    init(executable: URL, epub: URL, fontPrefix: String) {
        self.executable = executable; self.epub = epub; self.fontPrefix = fontPrefix
    }

    /// An open engine. Search needs an open book but no particular page, so it opens a small first page.
    func ready() throws -> DeskEngine {
        if let d = desk, d.isRunning { return d }
        let d = try DeskEngine(executable: executable, epub: epub, fontPrefix: fontPrefix)
        _ = try d.open(PageSettings(width: 320, height: 480, size: 16, margin: 16), progress: "")
        desk = d
        return d
    }

    func close() { desk?.close(); desk = nil }
}
