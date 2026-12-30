import Foundation

/// One or two facing pages over a single engine reader. The left page is the reading position, and its progress
/// string is kept exactly: a resize, a lookup on either page or a cancelled preview never moves it. Pages are told
/// apart by their progress string: at either end of the book the engine answers with the same page.
///
/// The engine's cursor rests on the right page after it is drawn. A turn sets the engine's position to the start
/// of the new top line, so turning back from the right page would replace a point inside the top line, such as a
/// resumed position, with the start of a page laid out backwards. The cursor returns to the left page by opening
/// its exact progress instead, which the protocol promises draws the same page.
public final class Spread {
    public let engine: DeskEngine
    public private(set) var left: EnginePage?
    public private(set) var right: EnginePage?
    public private(set) var settings: PageSettings?
    public private(set) var twoUp = false
    /// The engine's cursor is on the right page. Otherwise it is on the left page, at the left page's progress.
    private var onRightPage = false

    public init(engine: DeskEngine) { self.engine = engine }

    /// Opens at a saved point. A refusal keeps the current pages.
    public func open(_ s: PageSettings, progress: String, twoUp: Bool) throws {
        let l = try engine.open(s, progress: progress)
        settings = s
        self.twoUp = twoUp
        show(l)
    }

    /// Moves one spread forward. False at the end of the book.
    @discardableResult
    public func next() throws -> Bool {
        guard let l = left else { return false }
        if !twoUp {
            let p = try engine.next()
            if p.progress == l.progress { return false }
            show(p)
            return true
        }
        guard let r = right else { return false }
        try toRight()
        let a = try engine.next()
        if a.progress == r.progress { return false }
        show(a)
        return true
    }

    /// Moves one spread back. False at the start of the book.
    @discardableResult
    public func back() throws -> Bool {
        guard let l = left else { return false }
        try toLeft()
        let p = try engine.back()
        if p.progress == l.progress { return false }
        if !twoUp {
            show(p)
            return true
        }
        let q = try engine.back()
        // When `p` is the first page, it pairs with the old left page.
        show(q.progress == p.progress ? p : q)
        return true
    }

    /// Lays the book out again with the left page's exact point at the top.
    public func resize(_ s: PageSettings, twoUp: Bool) throws {
        try toLeft()
        let l = try engine.resize(s)
        settings = s
        self.twoUp = twoUp
        show(l)
    }

    /// The note at a point of the left or right page, without moving either.
    public func note(x: Double, y: Double, onRight: Bool) throws -> NoteHit {
        try onPage(onRight)
        return try engine.note(x: x, y: y)
    }

    /// The exact text of a selection on one page.
    public func quote(start: Int, end: Int, onRight: Bool) throws -> String {
        try onPage(onRight)
        return try engine.quote(start: start, end: end)
    }

    /// Follows the link at a point; the destination becomes the left page. A refusal leaves the spread as it was.
    public func follow(x: Double, y: Double, onRight: Bool) throws {
        try onPage(onRight)
        show(try engine.follow(x: x, y: y))
    }

    /// Opens a contents entry as the left page.
    public func jump(spine: Int, fragment: String) throws {
        show(try engine.jump(spine: spine, fragment: fragment))
    }

    public func contents() throws -> [ContentsItem] { try engine.contents() }

    private func onPage(_ onRight: Bool) throws {
        if onRight && right != nil { try toRight() } else { try toLeft() }
    }

    /// Puts the cursor on the left page without changing its point.
    private func toLeft() throws {
        guard onRightPage, let l = left, let s = settings else { return }
        left = try engine.open(s, progress: l.progress)
        onRightPage = false
    }

    private func toRight() throws {
        guard !onRightPage, right != nil else { return }
        right = try engine.next()
        onRightPage = true
    }

    /// Shows `l`, where the cursor is now, as the left page and fills the right page when there is room.
    private func show(_ l: EnginePage) {
        left = l
        right = nil
        onRightPage = false
        guard twoUp else { return }
        do {
            let r = try engine.next()
            if r.progress != l.progress {
                right = r
                onRightPage = true
            }
        } catch {
            // A refused lookahead leaves the cursor on the left page; show it alone.
        }
    }
}
