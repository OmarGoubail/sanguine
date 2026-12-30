import Foundation

/// A window of consecutive pages over the single engine cursor, for continuous scrolling in one column.
/// The window holds at most `limit` pages. Adding a page at one end drops a page at the other, so memory and
/// engine work stay bounded however far the reader scrolls. `cursor` is the index of the page the engine is on;
/// reaching another page of the window costs one turn per page between them.
public final class Column {
    public let engine: DeskEngine
    public let limit: Int
    public private(set) var pages: [EnginePage] = []
    public private(set) var cursor = 0
    public private(set) var settings: PageSettings?
    /// The page the window last started at, by an open, a jump or a link.
    public private(set) var start: EnginePage?
    /// The window reaches the first or the last page of the book.
    public private(set) var atStart = false
    public private(set) var atEnd = false

    public init(engine: DeskEngine, limit: Int = 8) {
        self.engine = engine
        self.limit = max(3, limit)
    }

    /// Starts the window at a saved point. A refusal leaves the window as it was.
    public func open(_ s: PageSettings, progress: String) throws {
        let p = try engine.open(s, progress: progress)
        settings = s
        reset(p)
    }

    /// Starts the window at a contents entry.
    public func jump(spine: Int, fragment: String) throws {
        reset(try engine.jump(spine: spine, fragment: fragment))
    }

    /// Follows the link at a point of page `i`; the target starts the window.
    public func follow(page i: Int, x: Double, y: Double) throws {
        try moveCursor(to: i)
        reset(try engine.follow(x: x, y: y))
    }

    public func note(page i: Int, x: Double, y: Double) throws -> NoteHit {
        try moveCursor(to: i)
        return try engine.note(x: x, y: y)
    }

    public func quote(page i: Int, start: Int, end: Int) throws -> String {
        try moveCursor(to: i)
        return try engine.quote(start: start, end: end)
    }

    public func contents() throws -> [ContentsItem] { try engine.contents() }

    /// Adds the page after the window. False at the end of the book.
    @discardableResult
    public func extendDown() throws -> Bool {
        guard let last = pages.last, !atEnd else { return false }
        try moveCursor(to: pages.count - 1)
        let p = try engine.next()
        if p.progress == last.progress { atEnd = true; return false }
        pages.append(p)
        cursor = pages.count - 1
        if pages.count > limit { pages.removeFirst(); cursor -= 1; atStart = false }
        return true
    }

    /// Adds the page before the window. False at the start of the book.
    @discardableResult
    public func extendUp() throws -> Bool {
        guard let first = pages.first, !atStart else { return false }
        try moveCursor(to: 0)
        let p = try engine.back()
        if p.progress == first.progress { atStart = true; return false }
        pages.insert(p, at: 0)
        cursor = 0
        if pages.count > limit { pages.removeLast(); atEnd = false }
        return true
    }

    private func reset(_ p: EnginePage) {
        start = p
        pages = [p]
        cursor = 0
        atStart = false
        atEnd = false
    }

    private func moveCursor(to i: Int) throws {
        precondition(i >= 0 && i < pages.count, "page outside the window")
        while cursor < i { _ = try engine.next(); cursor += 1 }
        while cursor > i { _ = try engine.back(); cursor -= 1 }
    }
}
