import Foundation

/// One match of an in-book search: chapter text bytes `start..<end` of spine entry `spine`, with the
/// `sanguine:1` strings for both ends and some text around it. Offsets are normalized UTF-8 bytes, the same
/// bytes as page cells and progress offsets, so each copy of a repeated phrase is a different hit.
public struct SearchHit: Equatable, Sendable, Identifiable {
    public let spine: Int
    public let start: Int
    public let end: Int
    public let progress: String
    public let endProgress: String
    public let before: String
    public let quote: String
    public let after: String
    /// Where opening the hit starts: its first visible character, which a laid-out line holds. A match can begin
    /// with a space that a line break swallows, so `progress` itself may not open. Older engines omit it.
    public let openProgress: String?
    public var id: String { progress + "-" + String(end) }
    /// The string to send to `open` when the reader picks this hit.
    public var target: String { openProgress ?? progress }

    public init(spine: Int, start: Int, end: Int, progress: String, endProgress: String, before: String, quote: String, after: String,
                openProgress: String? = nil) {
        self.spine = spine; self.start = start; self.end = end
        self.progress = progress; self.endProgress = endProgress
        self.before = before; self.quote = quote; self.after = after
        self.openProgress = openProgress
    }

    /// The chapter fingerprint shared by both ends.
    public var chapterHash: String { Position.parse(progress)?.hash ?? "" }
}

/// One reply of the `search` request. Ask again with `cursor` while `more` is true, even after an empty batch.
public struct SearchBatch: Equatable, Sendable {
    public let hits: [SearchHit]
    public let more: Bool
    public let cursor: String
    /// Spine entries the engine passed over because they exceed its chapter limit. Their matches are unknown.
    public let skipped: [Int]

    public init(hits: [SearchHit], more: Bool, cursor: String, skipped: [Int] = []) {
        self.hits = hits; self.more = more; self.cursor = cursor; self.skipped = skipped
    }
}

/// The reader's search rules, shared by the panel and the checks.
public enum BookSearch {
    /// Results the panel shows. The engine gives at most this many per request.
    public static let limit = 60
    /// A bound on requests per search. Each request scans at most 32 spine entries, so this covers any real book;
    /// a cursor that stops advancing ends the search earlier.
    public static let maxRequests = 1000
    /// Longest query the engine takes, in Unicode scalars.
    public static let maxQueryScalars = 200

    /// The text to send, or nil while the query is shorter than two letters.
    public static func query(_ typed: String) -> String? {
        let q = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2 else { return nil }
        var v = String.UnicodeScalarView()
        v.append(contentsOf: q.unicodeScalars.prefix(maxQueryScalars))
        return String(v)
    }

    public struct Collected: Equatable, Sendable {
        public let hits: [SearchHit]
        /// The book holds matches after these.
        public let more: Bool
        /// Why the search stopped before the end of the book. The hits found before it stay.
        public let stopped: String?
        /// Spine entries that were not searched, in book order.
        public let skipped: [Int]
        /// Every spine entry up to the last hit, or to the end of the book, was searched.
        public var complete: Bool { stopped == nil && skipped.isEmpty }
    }

    /// Hits the first request asks for, so the first rows arrive before the engine fills a whole batch.
    public static let firstLimit = 12

    /// Collects up to `limit` hits, asking again with the cursor while `more` is true, also after empty batches.
    /// `fetch` gets the cursor and how many hits to ask for. `progress` sees the hits so far after every batch
    /// that adds some, before the search ends. A refusal after the first request keeps the hits found so far and
    /// reports the refusal.
    public static func collect(limit: Int = limit, first: Int? = nil, _ fetch: (String?, Int) throws -> SearchBatch,
                               progress: ((Collected) -> Void)? = nil) throws -> Collected {
        var hits: [SearchHit] = []
        var skipped: [Int] = []
        var cursor: String?
        func done(more: Bool, _ stopped: String?) -> Collected {
            Collected(hits: Array(hits.prefix(limit)), more: more, stopped: stopped, skipped: Array(Set(skipped)).sorted())
        }
        for _ in 0..<maxRequests {
            let b: SearchBatch
            let ask = cursor == nil ? min(first ?? limit, limit) : limit - hits.count
            do { b = try fetch(cursor, max(ask, 1)) } catch let e as EngineError where e.isRefusal && cursor != nil {
                return done(more: false, "\(e)")
            }
            hits += b.hits
            skipped += b.skipped
            if hits.count >= limit { return done(more: b.more || hits.count > limit, nil) }
            guard b.more else { return done(more: false, nil) }
            guard !b.cursor.isEmpty, b.cursor != cursor else { return done(more: false, "the engine repeated its search cursor") }
            if !b.hits.isEmpty { progress?(done(more: true, nil)) }
            cursor = b.cursor
        }
        return done(more: false, "the search took more than \(maxRequests) requests")
    }

    /// Display text around a match: the match's own paragraph, cut at whole words, with "…" where text continues.
    /// `atStart` is true when `before` begins at the start of the chapter text.
    public static func context(before: String, after: String, atStart: Bool) -> (String, String) {
        var b = Substring(before), a = Substring(after)
        var cutB = !atStart, cutA = true
        if let nl = b.lastIndex(where: { $0.isNewline }) { b = b[b.index(after: nl)...]; cutB = false }
        if let nl = a.firstIndex(where: { $0.isNewline }) { a = a[..<nl]; cutA = false }
        if cutB, let sp = b.firstIndex(where: { $0.isWhitespace }) { b = "…" + b[b.index(after: sp)...] }
        if cutA, let sp = a.lastIndex(where: { $0.isWhitespace }), sp != a.startIndex { a = a[..<sp] + "…" }
        return (visible(String(b)), visible(String(a)))
    }

    /// Removes control and direction characters and keeps spaces at either end, which separate the match.
    static func visible(_ s: String, limit: Int = 160) -> String {
        let banned: Set<UInt32> = [0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069, 0xFEFF]
        var out = String.UnicodeScalarView()
        for u in s.unicodeScalars.prefix(limit) {
            if CharacterSet.whitespacesAndNewlines.contains(u) { out.append(" "); continue }
            if CharacterSet.controlCharacters.contains(u) || banned.contains(u.value) { continue }
            out.append(u)
        }
        return String(out)
    }
}

extension DeskEngine {
    /// Finds `query` in the book without moving the page or the position. Case-insensitive unless `exact`.
    public func search(_ query: String, limit: Int = BookSearch.limit, spine: Int? = nil, exact: Bool = false, cursor: String? = nil) throws -> SearchBatch {
        var body: [String: Any] = ["op": "search", "query": query, "limit": min(max(limit, 1), BookSearch.limit)]
        if let spine { body["spine"] = spine }
        if exact { body["exact"] = true }
        if let cursor { body["cursor"] = cursor }
        let reply = try request(body)
        guard let raw = reply["hits"] as? [[String: Any]] else { throw EngineError.malformed("search reply without hits") }
        var hits: [SearchHit] = []
        var skipped: [Int] = []
        if let s = reply["skipped"] {
            guard let list = s as? [Int], list.allSatisfy({ $0 >= 0 }) else { throw EngineError.malformed("search skipped is not a list of spine entries") }
            skipped = Array(list.prefix(10_000))
        }
        for h in raw.prefix(BookSearch.limit) {
            guard let spine = h["spine"] as? Int, let start = h["start"] as? Int, let end = h["end"] as? Int,
                  spine >= 0, start >= 0, end > start,
                  let progress = h["progress"] as? String, let endProgress = h["endProgress"] as? String,
                  let a = Position.parse(progress), let b = Position.parse(endProgress),
                  a.spine == spine, b.spine == spine, a.offset == start, b.offset == end, a.hash == b.hash
            else { throw EngineError.malformed("search hit with inconsistent positions") }
            var open: String?
            if let o = h["openProgress"] {
                // It must name the same chapter text, inside the match.
                guard let os = o as? String, let p = Position.parse(os), p.spine == spine, p.hash == a.hash, p.offset >= start, p.offset < end
                else { throw EngineError.malformed("search hit with an openProgress outside its match") }
                open = os
            }
            let rawBefore = h["before"] as? String ?? ""
            let (before, after) = BookSearch.context(before: rawBefore, after: h["after"] as? String ?? "",
                                                     atStart: rawBefore.utf8.count >= start)
            hits.append(SearchHit(spine: spine, start: start, end: end, progress: progress, endProgress: endProgress,
                                  before: before, quote: BookSearch.visible(h["quote"] as? String ?? "", limit: 400), after: after,
                                  openProgress: open))
        }
        return SearchBatch(hits: hits, more: (reply["more"] as? Bool) ?? false, cursor: (reply["cursor"] as? String) ?? "", skipped: skipped)
    }
}

extension DeskEngine {
    /// The exact chapter point of a contents target, without laying out a page or moving anything.
    public func locate(spine: Int, fragment: String) throws -> Position.Point {
        try locateRange(spine: spine, fragment: fragment).start
    }

    /// The exact point of a contents target and the end of its spine entry, from one `locate` reply. `end` is
    /// nil when the engine does not report it.
    public func locateRange(spine: Int, fragment: String) throws -> LocatedRange {
        let reply = try request(["op": "locate", "spine": spine, "fragment": fragment])
        guard let p = (reply["progress"] as? String).flatMap(Position.parse) else { throw EngineError.malformed("locate reply without progress") }
        return LocatedRange(start: p, end: (reply["endProgress"] as? String).flatMap(Position.parse))
    }
}

/// Where a located target starts, and where its spine entry ends.
public struct LocatedRange: Equatable, Sendable {
    public let start: Position.Point
    public let end: Position.Point?

    public init(start: Position.Point, end: Position.Point?) { self.start = start; self.end = end }
}

/// Which contents heading a point belongs to: the last heading at or before it. A heading starts at its located
/// offset, or at byte 0 of its entry only when it names no fragment; a fragment is never assumed to start anywhere.
/// The point's own spine entry decides when it has headings; otherwise the nearest earlier entry with headings
/// does, through its last heading. The answer is nil, a neutral label, whenever the deciding entry has a heading
/// with an unknown start, or the point comes before every heading of its own entry, such as a preamble. Of
/// headings at the same place, the later one in contents order names it.
public enum Headings {
    public static func index(of point: (spine: Int, offset: Int), in items: [ContentsItem], located: [Int: Position.Point]) -> Int? {
        func start(_ it: ContentsItem) -> (Int, Int)? {
            if let p = located[it.index] { return (p.spine, p.offset) }
            return it.fragment.isEmpty ? (it.spine, 0) : nil
        }
        guard let spine = deciding(point.spine, in: items) else { return nil }
        let entry = items.filter { $0.enabled && $0.spine == spine }
        guard entry.allSatisfy({ start($0) != nil }) else { return nil }
        let p = spine == point.spine ? (point.spine, point.offset) : (point.spine, 0)
        // Headings at the same place: the later one in contents order, the more specific, names it.
        return entry.filter { start($0)! <= p }.max { (start($0)!.0, start($0)!.1, $0.index) < (start($1)!.0, start($1)!.1, $1.index) }?.index
    }

    /// The spine entry whose headings name a point in `spine`: that entry when it has headings, otherwise the
    /// nearest earlier one that has.
    public static func deciding(_ spine: Int, in items: [ContentsItem]) -> Int? {
        items.filter { $0.enabled && $0.spine <= spine }.map(\.spine).max()
    }
}

/// The passage before a jump. Returning opens `progress` with the current settings, so it finds the same words
/// after page turns, a resize or a type change, not the old page.
public struct ReturnPoint: Equatable, Sendable {
    public let progress: String
    /// What the reader sees on the bar: the heading of the passage, or its section.
    public let label: String
    /// The first words of the page the reader left.
    public let excerpt: String

    public init(progress: String, label: String, pageText: String) {
        self.progress = progress
        self.label = label
        excerpt = ReturnPoint.firstWords(pageText, 9)
    }

    public static func firstWords(_ text: String, _ n: Int) -> String {
        let words = text.split(whereSeparator: { $0.isWhitespace }).prefix(n + 1)
        let shown = words.prefix(n).joined(separator: " ")
        return EPUBMetadata.clean(words.count > n ? shown + "…" : shown, limit: 90)
    }
}
