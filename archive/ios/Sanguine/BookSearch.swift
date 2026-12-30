import Foundation
import Observation
import SanguineMobile

/// One match of an in-book search: normalized chapter bytes `start..<end` of spine entry `spine`, with the
/// `sanguine:1` strings for both ends. Each copy of a repeated phrase is its own match with its own bytes.
struct SearchMatch: Equatable, Identifiable, Sendable {
    let spine: Int
    let start: Int
    let end: Int
    let progress: String
    let endProgress: String
    /// The first visible character of the match, which a laid-out line holds. Older engines omit it.
    let openProgress: String?
    let before: String
    let quote: String
    let after: String
    /// The contents heading the match is under, or its section number when no heading names it for certain.
    var place = ""

    var id: String { "\(progress)-\(end)" }
    /// The string `open` gets when the reader picks this match.
    var target: String { openProgress ?? progress }
    /// The chapter fingerprint shared by both ends.
    var hash: String { Position.parse(progress)?.hash ?? "" }
    var range: MarkRange { MarkRange(spine: spine, start: start, end: end, hash: hash) }
}

/// Bytes `start..<end` of one chapter text, drawn over the page cells that hold them.
struct MarkRange: Equatable, Sendable {
    let spine: Int
    let start: Int
    let end: Int
    let hash: String

    /// The cells of `page` inside the range. Empty when the page shows other text, including another copy.
    func cells(on page: EnginePage) -> [Cell] {
        guard page.spine == spine, page.chapterHash == hash else { return [] }
        return page.cells.filter { $0.start < end && $0.end > start }
    }
}

/// One `search` reply. Ask again with `cursor` while `more` is true, even after an empty batch.
struct SearchBatch: Equatable, Sendable {
    let matches: [SearchMatch]
    let more: Bool
    let cursor: String
    let skipped: [Int]
}

/// What the search sheet shows for one query.
struct SearchOutcome: Equatable, Sendable {
    let query: String
    var matches: [SearchMatch] = []
    /// Still asking the engine.
    var searching = true
    /// The book holds matches after the ones shown.
    var more = false
    /// Spine entries the engine could not search completely, in book order.
    var skipped: [Int] = []
    /// Why the search ended before the end of the book. The matches found before it stay.
    var stopped: String?
}

/// The search rules, shared by the sheet and the tests. Same contract as the desktop reader.
enum SearchRules {
    /// Matches one search shows.
    static let limit = 60
    /// The first request asks for fewer, so the first rows arrive before the engine fills a whole batch.
    static let firstLimit = 12
    /// A bound on requests per search. A cursor that stops advancing ends the search earlier.
    static let maxRequests = 1000
    static let maxQueryScalars = 200

    /// The text to send, or nil while the query is shorter than two characters.
    static func query(_ typed: String) -> String? {
        let q = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2 else { return nil }
        var v = String.UnicodeScalarView()
        v.append(contentsOf: q.unicodeScalars.prefix(maxQueryScalars))
        return String(v)
    }

    static func request(_ query: String, limit: Int, cursor: String?) -> [String: Any] {
        var body: [String: Any] = ["op": "search", "query": query, "limit": min(max(limit, 1), Self.limit)]
        if let cursor { body["cursor"] = cursor }
        return body
    }

    /// Checks every match before the sheet shows it: both ends in one chapter text, and `openProgress` inside the match.
    static func batch(_ reply: [String: Any]) throws -> SearchBatch {
        guard let raw = reply["hits"] as? [[String: Any]] else { throw EngineError.malformed("search reply without hits") }
        var skipped: [Int] = []
        if let s = reply["skipped"] {
            guard let list = s as? [Int], list.allSatisfy({ $0 >= 0 }) else { throw EngineError.malformed("search skipped is not a list of spine entries") }
            skipped = Array(list.prefix(10_000))
        }
        var matches: [SearchMatch] = []
        for h in raw.prefix(limit) {
            guard let spine = h["spine"] as? Int, let start = h["start"] as? Int, let end = h["end"] as? Int,
                  spine >= 0, start >= 0, end > start,
                  let progress = h["progress"] as? String, let endProgress = h["endProgress"] as? String,
                  let a = Position.parse(progress), let b = Position.parse(endProgress),
                  a.spine == spine, b.spine == spine, a.offset == start, b.offset == end, a.hash == b.hash
            else { throw EngineError.malformed("search hit with inconsistent positions") }
            var open: String?
            if let o = h["openProgress"] {
                guard let os = o as? String, let p = Position.parse(os), p.spine == spine, p.hash == a.hash, p.offset >= start, p.offset < end
                else { throw EngineError.malformed("search hit with an openProgress outside its match") }
                open = os
            }
            let rawBefore = h["before"] as? String ?? ""
            let (before, after) = context(before: rawBefore, after: h["after"] as? String ?? "", atStart: rawBefore.utf8.count >= start)
            matches.append(SearchMatch(spine: spine, start: start, end: end, progress: progress, endProgress: endProgress,
                                       openProgress: open, before: before, quote: visible(h["quote"] as? String ?? "", limit: 400), after: after))
        }
        return SearchBatch(matches: matches, more: reply["more"] as? Bool ?? false, cursor: reply["cursor"] as? String ?? "", skipped: skipped)
    }

    /// Text around a match: its own paragraph, cut at whole words, with "…" where the text continues.
    static func context(before: String, after: String, atStart: Bool) -> (String, String) {
        var b = Substring(before), a = Substring(after)
        var cutB = !atStart, cutA = true
        if let nl = b.lastIndex(where: { $0.isNewline }) { b = b[b.index(after: nl)...]; cutB = false }
        if let nl = a.firstIndex(where: { $0.isNewline }) { a = a[..<nl]; cutA = false }
        if cutB, let sp = b.firstIndex(where: { $0.isWhitespace }) { b = "…" + b[b.index(after: sp)...] }
        if cutA, let sp = a.lastIndex(where: { $0.isWhitespace }), sp != a.startIndex { a = a[..<sp] + "…" }
        return (visible(String(b)), visible(String(a)))
    }

    /// Removes control and direction characters. Keeps spaces at either end, which separate the match.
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

/// A second engine for the same verified copy, used only for search, on its own serial queue.
///
/// - Page turns on the reader's queue never wait behind a search batch. The binding allows two handles at once
///   when each one serializes its own calls, which `MobileReader` does.
/// - The engine starts on the first valid query, not when the book opens.
/// - A newer query or `cancel()` stops the older search between batches; its results are never delivered.
/// - It never lays out the reader's pages and never moves or saves the reader's position.
final class SearchSession: @unchecked Sendable {
    private let queue = DispatchQueue(label: "dev.sanguine.search", qos: .userInitiated)
    private let make: () throws -> DeskTransport
    // Touched only on `queue`.
    private var transport: DeskTransport?
    private var contents: [ContentsItem]?
    /// Located heading offsets per section, by contents index. A heading that could not be placed is absent.
    private var starts: [Int: [Int: Int]] = [:]
    // Written on the main queue, read on both.
    private let lock = NSLock()
    private var ticket = 0
    private var closed = false

    /// The engine needs an open book before it searches. This small page is never shown.
    static let openRequest: [String: Any] = EngineSession.openRequest(PageSettings(width: 320, height: 480, size: 16, margin: 16), progress: "")

    init(make: @escaping () throws -> DeskTransport) { self.make = make }

    /// The real engine for a library copy. Checks the copy's SHA-256 against its name, as the reader's engine does.
    static func book(digest: String, file: URL, fontPrefix: String) -> SearchSession {
        SearchSession {
            guard FileManager.default.fileExists(atPath: file.path) else { throw LibraryError.missingCopy }
            let actual = try LibraryStore.sha256(file)
            guard actual == digest else { throw LibraryError.digestMismatch(expected: digest, actual: actual) }
            return try MobileReader(path: file.path, fontPrefix: fontPrefix)
        }
    }

    private func current(_ t: Int) -> Bool { lock.withLock { ticket == t && !closed } }

    /// Finds `query` and reports on the main queue after each batch that adds matches, and once at the end.
    @MainActor
    func run(_ query: String, update: @escaping @MainActor (SearchOutcome) -> Void) {
        let t = lock.withLock { ticket += 1; return ticket }
        queue.async { [self] in
            var out = SearchOutcome(query: query)
            var cursor: String?
            func deliver(_ o: SearchOutcome) {
                DispatchQueue.main.async { MainActor.assumeIsolated { if self.current(t) { update(o) } } }
            }
            func finish(_ stopped: String? = nil) {
                out.searching = false
                out.stopped = stopped
                deliver(out)
            }
            for _ in 0..<SearchRules.maxRequests {
                guard current(t) else { return }
                let ask = cursor == nil ? SearchRules.firstLimit : SearchRules.limit - out.matches.count
                let batch: SearchBatch
                do {
                    batch = try SearchRules.batch(DeskReply.object(request(SearchRules.request(query, limit: ask, cursor: cursor))))
                } catch {
                    return finish(String(describing: error))
                }
                out.matches += batch.matches.map { m in
                    var m = m
                    m.place = place(m)
                    return m
                }
                out.skipped = Array(Set(out.skipped + batch.skipped)).sorted()
                if out.matches.count >= SearchRules.limit {
                    out.more = batch.more || out.matches.count > SearchRules.limit
                    out.matches = Array(out.matches.prefix(SearchRules.limit))
                    return finish()
                }
                guard batch.more else { return finish() }
                guard !batch.cursor.isEmpty, batch.cursor != cursor else { return finish("the engine repeated its search cursor") }
                if !batch.matches.isEmpty { deliver(out) }
                cursor = batch.cursor
            }
            finish("the search took more than \(SearchRules.maxRequests) requests")
        }
    }

    /// Runs on `queue`. The last heading at or before the match in the section that decides it: the match's own
    /// section when it has headings, otherwise the nearest earlier one with headings. A heading with a fragment counts
    /// only at the offset `locate` gives; ties go to the later heading. Any unplaced heading in the deciding section,
    /// or a match before its first heading, gives the section number instead of a guess.
    private func place(_ m: SearchMatch) -> String {
        let section = "Section \(m.spine + 1)"
        if contents == nil { contents = (try? DeskReply.contents(DeskReply.object(request(["op": "contents"])))) ?? [] }
        let items = contents ?? []
        guard let deciding = items.filter({ $0.enabled && $0.spine <= m.spine }).map(\.spine).max() else { return section }
        let entry = items.filter { $0.enabled && $0.spine == deciding }
        if starts[deciding] == nil {
            var found: [Int: Int] = [:]
            for it in entry {
                if it.fragment.isEmpty { found[it.index] = 0; continue }
                let r = try? DeskReply.object(request(["op": "locate", "spine": it.spine, "fragment": it.fragment]))
                if let r, r["spine"] as? Int == deciding, let offset = r["offset"] as? Int { found[it.index] = offset }
            }
            starts[deciding] = found
        }
        let located = starts[deciding] ?? [:]
        let point = deciding == m.spine ? m.start : Int.max
        var best: (offset: Int, index: Int)?
        for it in entry {
            guard let offset = located[it.index] else { return section }
            if offset <= point, best.map({ offset >= $0.offset }) ?? true { best = (offset, it.index) }
        }
        guard let best else { return section }
        return items[best.index].label.isEmpty ? section : items[best.index].label
    }

    /// Stops the running search. Nothing it found is delivered.
    @MainActor func cancel() { lock.withLock { ticket += 1 } }

    /// Stops callbacks now and frees the engine after the batch in progress.
    @MainActor
    func close() {
        lock.withLock { closed = true; ticket += 1 }
        queue.async {
            self.transport?.close()
            self.transport = nil
        }
    }

    /// Runs on `queue`. Opens the engine on first use. After a thrown error, the next request starts a new engine.
    private func request(_ body: [String: Any]) throws -> Data {
        let engine: DeskTransport
        if let transport { engine = transport } else {
            engine = try make()
            do {
                _ = try DeskReply.object(engine.request(DeskReply.encode(Self.openRequest)))
            } catch {
                engine.close()
                throw error
            }
            transport = engine
        }
        do {
            return try engine.request(DeskReply.encode(body))
        } catch {
            transport = nil
            engine.close()
            throw EngineError.stopped(String(describing: error))
        }
    }
}

/// The search sheet's state: what was typed and what the engine found for it. Kept while the book is open,
/// so reopening the sheet shows the last results.
@Observable @MainActor
final class SearchModel {
    /// The field text. Every edit searches at once: the rows of the previous text go in the same update,
    /// and the older search stops at its next batch.
    var text = "" { didSet { if text != oldValue { start(text) } } }
    /// The rows for the field text as it is now, or nil while it is shorter than two characters.
    private(set) var outcome: SearchOutcome?
    private let session: SearchSession

    init(session: SearchSession) { self.session = session }

    /// Searches the field text, for the keyboard's Search key. Nothing new when the text has not changed.
    func submit() { start(text) }

    /// A match can be picked only while it is a row for the field text as it is now.
    func isCurrent(_ hit: SearchMatch) -> Bool {
        guard let o = outcome, o.query == SearchRules.query(text) else { return false }
        return o.matches.contains(hit)
    }

    private func start(_ typed: String) {
        guard let q = SearchRules.query(typed) else {
            session.cancel()
            outcome = nil
            return
        }
        if outcome?.query == q { return }
        outcome = SearchOutcome(query: q)
        session.run(q) { [weak self] o in
            guard let self, outcome?.query == o.query else { return }
            outcome = o
        }
    }

    /// Stops the search and frees its engine. Call when the book closes.
    func close() { session.close() }
}

/// The passage before a deliberate jump. Return opens `progress` with the current settings, so it finds the same
/// words after turns, rotation or a type change, not the old page.
struct ReturnPassage: Equatable, Sendable {
    let progress: String
    /// The heading of the passage, or how far into the book it is.
    let label: String
    /// The first words of the page the reader left.
    let excerpt: String

    init(progress: String, label: String, pageText: String) {
        self.progress = progress
        self.label = label
        excerpt = Self.firstWords(pageText, 9)
    }

    static func firstWords(_ text: String, _ n: Int) -> String {
        let words = text.split(whereSeparator: { $0.isWhitespace }).prefix(n + 1)
        let shown = words.prefix(n).joined(separator: " ")
        return EPUBMetadata.clean(words.count > n ? shown + "…" : shown, limit: 90)
    }
}

/// A deliberate move to another place in the book.
enum JumpTarget: Equatable {
    /// A contents heading, through the engine's `jump`.
    case contents(ContentsItem)
    /// One search match, opened at its first visible character and marked on the page.
    case match(SearchMatch)
    /// An exact `sanguine:1` string, such as a highlight's start.
    case progress(String)
}
