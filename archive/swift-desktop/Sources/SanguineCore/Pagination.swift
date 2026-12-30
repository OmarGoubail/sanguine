import Foundation

/// All seven settings a page count depends on. Every `paginate` request sends all of them, and counts made under
/// one layout are never shown under another.
public struct PageLayout: Hashable, Sendable {
    public var width: Int
    public var height: Int
    public var size: Double
    public var margin: Double
    /// "serif" (Literata) or "sans" (Fira Sans).
    public var family: String
    /// Line distance as a multiple of the type size, 1.2 to 2.0.
    public var leading: Double
    public var justify: Bool

    /// The layout of a reader's pages, typography included, so a count always matches the page on screen.
    public init(_ s: PageSettings) {
        width = s.width
        height = s.height
        size = s.size
        margin = s.margin
        family = s.family
        leading = s.leading
        justify = s.justify
    }

    var fields: [String: Any] { settings.fields }

    var settings: PageSettings {
        PageSettings(width: width, height: height, size: size, margin: margin, family: family, leading: leading, justify: justify)
    }
}

/// A contents heading placed in the chapter text. `offset` is nil when the engine could not place it, for
/// example when `desk` has no `locate` and the heading names an element inside its spine entry.
public struct PlacedHeading: Equatable, Sendable {
    public let label: String
    public let spine: Int
    public let offset: Int?

    public init(label: String, spine: Int, offset: Int?) { self.label = label; self.spine = spine; self.offset = offset }
}

/// Page starts of every spine entry under one layout, and the contents headings placed in the same text.
public struct PageMap: Sendable {
    public let layout: PageLayout
    /// `starts[spine]` are the chapter text byte offsets that begin each page, in order.
    public let starts: [[Int]]
    public let headings: [PlacedHeading]
    /// Pages in the whole book.
    public let total: Int
    private let before: [Int]

    public init(layout: PageLayout, starts: [[Int]], headings: [PlacedHeading]) {
        self.layout = layout
        self.starts = starts
        self.headings = headings
        var b: [Int] = [], n = 0
        for s in starts { b.append(n); n += s.count }
        before = b
        total = n
    }

    public var spineCount: Int { starts.count }

    /// The same counts with headings placed now. Heading offsets come from the chapter text, so they do not
    /// depend on the layout; the reader finds them once and every count shares them.
    public func placing(_ headings: [PlacedHeading]) -> PageMap {
        PageMap(layout: layout, starts: starts, headings: headings)
    }

    /// The same counts with the book's contents placed from located starts. Only a heading without a fragment
    /// starts its section; one that names an element has no place until it is located, so no chapter end is
    /// guessed around it.
    public func placing(_ contents: [ContentsItem], located: [Int: Position.Point]) -> PageMap {
        placing(contents.filter { $0.enabled && $0.spine >= 0 }.map { it in
            if let at = located[it.index] { return PlacedHeading(label: it.label, spine: at.spine, offset: at.offset) }
            return PlacedHeading(label: it.label, spine: it.spine, offset: it.fragment.isEmpty ? 0 : nil)
        })
    }

    /// The zero-based page of the book that holds a byte: the last canonical page starting at or before it. A
    /// resumed reader can turn pages that start between canonical starts, so equality is never required. A byte
    /// before the first start, such as a skipped blank line, belongs to the entry's first page.
    /// Nil for a spine entry outside the book or one with no pages.
    public func page(spine: Int, offset: Int) -> Int? {
        guard spine >= 0, spine < starts.count, !starts[spine].isEmpty, offset >= 0 else { return nil }
        let s = starts[spine]
        var lo = 0, hi = s.count - 1
        if offset < s[0] { return before[spine] }
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if s[mid] <= offset { lo = mid } else { hi = mid - 1 }
        }
        return before[spine] + lo
    }

    /// The page of a progress string, when it is a `sanguine:1` position.
    public func page(progress: String) -> Int? {
        Position.parse(progress).flatMap { page(spine: $0.spine, offset: $0.offset) }
    }

    /// Pages after `lastVisible` before the next heading that starts after a point. Only page counts come from
    /// here: which chapter the point is in is `Headings.index`'s decision, and the caller asks only when it named
    /// one. Nil when a heading with no known place could lie between the point and that next heading.
    public func pagesLeft(spine: Int, offset: Int, lastVisible: Int) -> Int? {
        let here = (spine, offset)
        var next: (Int, Int)?
        for h in headings where h.spine >= 0 && h.spine < starts.count {
            guard let o = h.offset, (h.spine, o) > here else { continue }
            if next == nil || (h.spine, o) < next! { next = (h.spine, o) }
        }
        let last = next?.0 ?? starts.count - 1
        if headings.contains(where: { $0.offset == nil && $0.spine >= spine && $0.spine <= last }) { return nil }
        var end = total - 1
        if let n = next {
            guard let p = page(spine: n.0, offset: n.1) else { return nil }
            // A heading at or above the top of a page starts that page; one lower down shares it with this chapter.
            end = n.1 <= starts[n.0][p - before[n.0]] ? p - 1 : p
        }
        return max(0, end - lastVisible)
    }
}

/// Counts pages in a separate, background-priority `desk` process, so the reader never waits for it.
/// One count runs at a time. Starting another or cancelling ends the running process at once, even inside a
/// long request, and its result is never delivered. A refused chapter gives no map. Counting saves nothing and
/// never moves the reader.
///
/// The first count of a book also locates the contents headings the reader does not know yet, for chapter ends
/// and ticks beyond the sections the reader entered. Heading offsets come from the chapter text, not the layout,
/// so later counts send no `locate` and return the same headings.
public final class PageCounter {
    private let desk: URL
    private let epub: URL
    private let fontPrefix: String
    private let queue = DispatchQueue(label: "sanguine.pages", qos: .background)
    private let lock = NSLock()
    private var job = 0
    private var running: DeskEngine?
    /// Headings this counter located, by contents index, once the first sweep finished. Used only on `queue`.
    private var located: [Int: Position.Point]?

    /// Replies above these limits are malformed. `desk` refuses an entry with more than 32,768 pages.
    static let maxSpine = 100_000
    static let maxPagesPerEntry = 32_768

    public init(desk: URL, epub: URL, fontPrefix: String) {
        self.desk = desk
        self.epub = epub
        self.fontPrefix = fontPrefix
    }

    deinit { cancel() }

    /// Counts the book under `layout`. `known` holds heading starts the reader already located, by contents
    /// index; they are not asked for again. `done` runs on the main queue with the map, or nil when the engine
    /// cannot count it, and the headings this counter located (none were placed on the map). A heading whose
    /// fragment the engine refuses is left out. `done` never runs after `cancel` or a later `start`.
    public func start(_ layout: PageLayout, known: [Int: Position.Point],
                      done: @escaping (PageMap?, [Int: Position.Point]) -> Void) {
        let id = bump()
        queue.async { [weak self] in
            guard let self, self.isCurrent(id) else { return }
            let e = self.launch(id)
            let live = { self.isCurrent(id) }
            let map = e.flatMap { e in try? PageCounter.count(e, layout: layout, live: live) }
            if let e, map != nil, self.located == nil { self.located = try? PageCounter.locate(e, layout.settings, known: known, live: live) }
            let found = self.located ?? [:]
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isCurrent(id) else { return }
                done(map, found)
            }
            // Deliver first: the process can take a moment to exit.
            guard let e else { return }
            self.lock.lock()
            if self.running === e { self.running = nil }
            self.lock.unlock()
            e.close()
        }
    }

    public func cancel() { _ = bump() }

    /// A new job number. Ends the running process, so a request in progress fails at once.
    private func bump() -> Int {
        lock.lock()
        job += 1
        let id = job, old = running
        running = nil
        lock.unlock()
        old?.terminate()
        return id
    }

    private func isCurrent(_ id: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return job == id
    }

    struct Cancelled: Error {}

    /// Starts the counting process for job `id`, or nil when it cannot start or the job is no longer current.
    private func launch(_ id: Int) -> DeskEngine? {
        guard let e = try? DeskEngine(executable: desk, epub: epub, fontPrefix: fontPrefix, background: true) else { return nil }
        lock.lock()
        let current = job == id
        if current { running = e }
        lock.unlock()
        if !current { e.close() }
        return current ? e : nil
    }

    /// Runs one count on an engine of its own. `live` is checked before every request.
    static func count(_ e: DeskEngine, layout: PageLayout, live: () -> Bool) throws -> PageMap {
        let first = try e.paginate(layout, spine: 0)
        let n = first.spineCount
        var starts = [first.starts]
        for s in 1..<max(n, 1) {
            guard live() else { throw Cancelled() }
            let r = try e.paginate(layout, spine: s)
            guard r.spineCount == n else { throw EngineError.malformed("spineCount changed from \(n) to \(r.spineCount)") }
            starts.append(r.starts)
        }
        return PageMap(layout: layout, starts: starts, headings: [])
    }

    /// Locates every contents heading with a fragment that `known` lacks. `locate` needs an open book.
    static func locate(_ e: DeskEngine, _ s: PageSettings, known: [Int: Position.Point], live: () -> Bool) throws -> [Int: Position.Point] {
        guard live() else { throw Cancelled() }
        _ = try e.open(s, progress: "")
        var found: [Int: Position.Point] = [:]
        for it in try e.contents() where it.enabled && !it.fragment.isEmpty && known[it.index] == nil {
            guard live() else { throw Cancelled() }
            if let p = try? e.locate(spine: it.spine, fragment: it.fragment) { found[it.index] = p }
        }
        return found
    }
}

/// One `paginate` reply.
struct PageStarts {
    let spineCount: Int
    let starts: [Int]
}

extension DeskEngine {
    /// The page starts of one spine entry. Does not touch the open session.
    func paginate(_ layout: PageLayout, spine: Int) throws -> PageStarts {
        var body = layout.fields
        body["op"] = "paginate"
        body["spine"] = spine
        let r = try request(body)
        guard r["spine"] as? Int == spine, let n = r["spineCount"] as? Int, n > spine, n <= PageCounter.maxSpine,
              let raw = r["starts"] as? [Any], raw.count <= PageCounter.maxPagesPerEntry
        else { throw EngineError.malformed("paginate reply for spine \(spine)") }
        var starts: [Int] = []
        starts.reserveCapacity(raw.count)
        for v in raw {
            guard let o = v as? Int, o >= 0, o > (starts.last ?? -1) else { throw EngineError.malformed("page starts out of order") }
            starts.append(o)
        }
        return PageStarts(spineCount: n, starts: starts)
    }
}
