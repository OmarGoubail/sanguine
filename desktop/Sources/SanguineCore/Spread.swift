import Foundation

/// One or two facing pages over a single engine reader. The engine's cursor sits on the right page when there is
/// one, otherwise on the left. The left page is the reading position. Pages are told apart by their progress
/// string: at either end of the book the engine answers with the same page.
public final class Spread {
    public let engine: DeskEngine
    public private(set) var left: EnginePage?
    public private(set) var right: EnginePage?
    public private(set) var settings: PageSettings?
    public private(set) var twoUp = false

    public init(engine: DeskEngine) { self.engine = engine }

    public func open(_ s: PageSettings, progress: String, twoUp: Bool) throws {
        settings = s
        self.twoUp = twoUp
        right = nil
        left = try engine.open(s, progress: progress)
        try fillRight()
    }

    /// Moves one spread forward. False at the end of the book.
    @discardableResult
    public func next() throws -> Bool {
        guard let l = left else { return false }
        if !twoUp {
            let p = try engine.next()
            if p.progress == l.progress { return false }
            left = p
            return true
        }
        guard let r = right else { return false }
        let a = try engine.next()
        if a.progress == r.progress { return false }
        left = a
        right = nil
        try fillRight()
        return true
    }

    /// Moves one spread back. False at the start of the book.
    @discardableResult
    public func back() throws -> Bool {
        guard let l = left else { return false }
        if right != nil { _ = try engine.back() }
        let p = try engine.back()
        if p.progress == l.progress {
            if right != nil { right = try engine.next() }
            return false
        }
        if !twoUp {
            left = p
            return true
        }
        let q = try engine.back()
        if q.progress == p.progress {
            // `p` is the first page: it pairs with the old left page.
            left = p
        } else {
            left = q
        }
        right = nil
        try fillRight()
        return true
    }

    /// Lays the book out again around the left page.
    public func resize(_ s: PageSettings, twoUp: Bool) throws {
        if right != nil { _ = try engine.back() }
        right = nil
        settings = s
        self.twoUp = twoUp
        left = try engine.resize(s)
        try fillRight()
    }

    /// The note at a point of the left (`onRight` false) or right page, without moving either.
    public func note(x: Double, y: Double, onRight: Bool) throws -> String {
        if onRight || right == nil { return try engine.note(x: x, y: y) }
        _ = try engine.back()
        defer { right = (try? engine.next()) ?? right }
        return try engine.note(x: x, y: y)
    }

    private func fillRight() throws {
        guard twoUp, let l = left else { return }
        let r = try engine.next()
        right = r.progress == l.progress ? nil : r
    }
}
