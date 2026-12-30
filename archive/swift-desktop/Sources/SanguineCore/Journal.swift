import Foundation

/// A calendar day as `YYYY-MM-DD`, in the reader's own time zone. Exports print it as `2 Dec 2026`.
public enum Day {
    public static func today(_ now: Date = Date(), calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: now)
        return String(format: "%04d-%02d-%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1)
    }

    public static func isValid(_ s: String) -> Bool { date(s) != nil }

    public static func date(_ s: String, calendar: Calendar = .current) -> Date? {
        let p = s.split(separator: "-").compactMap { Int($0) }
        guard s.count == 10, p.count == 3, (1...12).contains(p[1]), (1...31).contains(p[2]) else { return nil }
        return calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
    }

    static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    /// `2026-12-02` becomes `2 Dec 2026`: day and month cannot be mixed up between regions.
    public static func display(_ s: String) -> String {
        let p = s.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3, (1...12).contains(p[1]) else { return s }
        return "\(p[2]) \(months[p[1] - 1]) \(p[0])"
    }
}

public enum ReadStatus: String, Codable, CaseIterable, Sendable {
    case reading, paused, finished, stopped

    public var label: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
    /// The label of the end date. Reading has none.
    public var endLabel: String? { self == .reading ? nil : label }
    public var isOpen: Bool { self == .reading || self == .paused }
}

/// One read of a book. A reread is a new read; earlier reads keep their own dates, rating and entries.
public struct JournalRead: Codable, Equatable, Sendable {
    public var n: Int
    public var status: ReadStatus
    public var started: String
    public var ended: String
    /// 1 to 5. 0 means no rating, which an export leaves out instead of printing a zero.
    public var rating: Int
    public var liked: String
    public var disliked: String
    public var review: String
    public var reviewPrivate: Bool

    public init(n: Int, status: ReadStatus = .reading, started: String, ended: String = "", rating: Int = 0,
                liked: String = "", disliked: String = "", review: String = "", reviewPrivate: Bool = false) {
        self.n = n; self.status = status; self.started = started; self.ended = ended; self.rating = rating
        self.liked = liked; self.disliked = disliked; self.review = review; self.reviewPrivate = reviewPrivate
    }

    public var hasReview: Bool { rating > 0 || !review.isEmpty || !liked.isEmpty || !disliked.isEmpty }
    /// An end date before the start date blocks Save.
    public var datesInvalid: Bool { status != .reading && !started.isEmpty && !ended.isEmpty && ended < started }
}

/// A thought the reader wrote at the end of a chapter.
public struct ChapterThought: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var read: Int
    /// The reader's own chapter label, used in exports, such as `Chapter 3 · The Spouter-Inn`.
    public var chapter: String
    /// The spine entry of the chapter, for ordering and for opening it. Nil when written outside the reader.
    public var spine: Int?
    /// A version 1 Sanguine position at the chapter's end, when the reader supplied one.
    public var position: String?
    public var date: String
    public var text: String
    public var isPrivate: Bool

    public init(id: String = UUID().uuidString.lowercased(), read: Int, chapter: String, spine: Int? = nil,
                position: String? = nil, date: String, text: String, isPrivate: Bool = false) {
        self.id = id; self.read = read; self.chapter = chapter; self.spine = spine; self.position = position
        self.date = date; self.text = text; self.isPrivate = isPrivate
    }
}

/// A contents heading at an exact place in one spine entry, as the engine's `locate` reported it.
public struct ChapterHeading: Codable, Equatable, Sendable {
    public var offset: Int
    public var label: String
    public init(offset: Int, label: String) { self.offset = offset; self.label = label }
}

/// One reader's private journal for one edition. Nothing in it is sent to a server.
public struct BookJournal: Codable, Equatable, Sendable {
    public var reads: [JournalRead] = []
    public var thoughts: [ChapterThought] = []
    /// Highlight IDs the reader marked private. Highlights stay in the highlight store.
    public var privateHighlights: Set<String> = []
    /// Chapter labels by spine entry, as the reader's contents named them. Exports use them as locations.
    public var chapters: [String: String] = [:]
    /// The read each highlight belongs to, fixed once known. A reread or a date edit never moves it.
    public var highlightReads: [String: Int] = [:]
    /// Located headings by spine entry, in offset order. Kept only for entries whose every heading was located.
    public var headings: [String: [ChapterHeading]] = [:]

    public init() {}

    enum CodingKeys: String, CodingKey { case reads, thoughts, privateHighlights, chapters, highlightReads, headings }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        reads = try c.decodeIfPresent([JournalRead].self, forKey: .reads) ?? []
        thoughts = try c.decodeIfPresent([ChapterThought].self, forKey: .thoughts) ?? []
        privateHighlights = try c.decodeIfPresent(Set<String>.self, forKey: .privateHighlights) ?? []
        chapters = try c.decodeIfPresent([String: String].self, forKey: .chapters) ?? [:]
        highlightReads = try c.decodeIfPresent([String: Int].self, forKey: .highlightReads) ?? [:]
        headings = try c.decodeIfPresent([String: [ChapterHeading]].self, forKey: .headings) ?? [:]
    }

    public var current: JournalRead? { reads.last }
    public var isEmpty: Bool { reads.isEmpty && thoughts.isEmpty && privateHighlights.isEmpty }

    /// Starts read 1 on the given day if the book has no read yet.
    public mutating func ensureRead(today: String) {
        if reads.isEmpty { reads.append(JournalRead(n: 1, started: today)) }
    }

    /// Read again: a new read starts today and the earlier one stays as it is.
    public mutating func readAgain(today: String) {
        reads.append(JournalRead(n: (reads.last?.n ?? 0) + 1, started: today))
    }

    /// The read whose dates contain `day`: started on or before it, and not ended before it. An open read has no end.
    /// Nil when no read contains the day, such as a highlight made before the first read: it is never guessed.
    public func read(containing day: String) -> Int? {
        reads.last { r in
            !r.started.isEmpty && r.started <= day && (r.status.isOpen || r.ended.isEmpty || day <= r.ended)
        }?.n
    }

    /// The read a highlight belongs to: its fixed assignment, else the read containing its day.
    public func read(highlight id: String, day: String) -> Int? {
        if let n = highlightReads[id], reads.contains(where: { $0.n == n }) { return n }
        return read(containing: day)
    }

    /// Fixes the current assignment of each highlight before reads change, so a reread or new dates keep them in place.
    public mutating func freezeHighlights(_ highlights: [(id: String, day: String)]) {
        for h in highlights where highlightReads[h.id] == nil {
            if let n = read(containing: h.day) { highlightReads[h.id] = n }
        }
    }

    public func chapterLabel(spine: Int) -> String? { chapters[String(spine)] }

    /// The chapter a passage is in. With located headings: the last one at or before the offset, and nil before the
    /// first. Without them: the label of an entry that one heading names. Nil means the caller says "Section N".
    public func chapter(spine: Int, offset: Int?) -> String? {
        if let list = headings[String(spine)] {
            guard let offset else { return list.count == 1 && list[0].offset == 0 ? list[0].label : nil }
            return list.last { $0.offset <= offset }?.label
        }
        return chapterLabel(spine: spine)
    }
}

/// Journals on disk, one file per edition: `journal/<sha256>.json`, replaced atomically, private to this user.
public final class JournalStore {
    public let root: URL
    private var cache: [String: BookJournal] = [:]

    public init(libraryRoot: URL) {
        root = libraryRoot.appendingPathComponent("journal", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    private func url(_ digest: String) -> URL { root.appendingPathComponent("\(digest).json") }

    public func get(_ digest: String) -> BookJournal {
        if let c = cache[digest] { return c }
        let j = (try? JSONDecoder.sanguine.decode(BookJournal.self, from: Data(contentsOf: url(digest)))) ?? BookJournal()
        cache[digest] = j
        return j
    }

    public func put(_ digest: String, _ j: BookJournal) throws {
        let u = url(digest)
        try JSONEncoder.sanguine.encode(j).write(to: u, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: u.path)
        cache[digest] = j
    }

    /// Changes one journal and saves it.
    @discardableResult
    public func edit(_ digest: String, _ f: (inout BookJournal) -> Void) throws -> BookJournal {
        var j = get(digest)
        f(&j)
        try put(digest, j)
        return j
    }
}

// MARK: Export

/// What a reader can choose to include. Notes depend on highlights.
public struct ExportFields: Equatable, Sendable {
    public var status = true, rating = true, liked = true, review = true
    public var thoughts = true, highlights = true, notes = true, previous = true
    public init() {}

    public static let all: [(WritableKeyPath<ExportFields, Bool>, String)] = [
        (\.status, "Status and dates"), (\.rating, "Rating"), (\.liked, "Liked and disliked"), (\.review, "Review"),
        (\.thoughts, "Chapter thoughts"), (\.highlights, "Highlights"), (\.notes, "Notes on highlights"), (\.previous, "Previous reads"),
    ]
}

public enum ExportFormat: String, Sendable { case markdown = "md", text = "txt" }

/// A highlight as the journal exports it: a location people can find, not the engine's locator.
public struct ExportHighlight: Equatable, Sendable {
    /// Nil for a highlight that no read contains. It is exported under Other highlights and notes.
    public var read: Int?
    public var location: String
    public var date: String
    public var quote: String
    public var note: String
    public var isPrivate: Bool

    public init(read: Int?, location: String, date: String, quote: String, note: String = "", isPrivate: Bool = false) {
        self.read = read; self.location = location; self.date = date; self.quote = quote; self.note = note; self.isPrivate = isPrivate
    }
}

/// One book's journal ready for export. Thoughts and highlights are in reading order.
public struct ExportBook: Equatable, Sendable {
    public var title: String
    public var author: String
    public var reads: [JournalRead]
    public var thoughts: [ChapterThought]
    public var highlights: [ExportHighlight]

    public init(title: String, author: String, reads: [JournalRead], thoughts: [ChapterThought], highlights: [ExportHighlight]) {
        self.title = title; self.author = author; self.reads = reads; self.thoughts = thoughts; self.highlights = highlights
    }
}

/// One UTF-8 file with `\n` line endings and no byte order mark.
public struct JournalFile: Equatable, Sendable {
    public let text: String
    public let name: String
    /// Private entries left out. The app shows the count; the file never mentions them.
    public let omitted: Int
    public var data: Data { Data(text.utf8) }
}

/// Builds the export text from the selected books only, as `docs/reading-journal.md` specifies.
public enum JournalExport {
    public static func make(_ books: [ExportBook], format: ExportFormat, fields: ExportFields = ExportFields(),
                            includePrivate: Bool = false, today: String) -> JournalFile {
        var omitted = 0
        let models = books.map { b -> BookModel in
            let reads = b.reads.map { readModel(b, $0, fields, includePrivate, &omitted) }
            var other: [ExportHighlight] = []
            if fields.highlights {
                for h in b.highlights where h.read == nil || !b.reads.contains(where: { $0.n == h.read }) {
                    if h.isPrivate && !includePrivate { omitted += 1; continue }
                    var h = h
                    if !fields.notes { h.note = "" }
                    other.append(h)
                }
            }
            return BookModel(title: b.title, author: b.author, total: b.reads.count, now: reads.last,
                             prev: fields.previous ? Array(reads.dropLast().reversed()) : [], other: other)
        }
        let batch = books.count > 1
        let text = format == .markdown ? markdown(models, batch: batch, today: today) : plain(models, batch: batch, today: today)
        let base = batch ? "reading-journal" : slug(books.first?.title ?? "journal") + "-journal"
        return JournalFile(text: text, name: "\(base)-\(today).\(format.rawValue)", omitted: omitted)
    }

    struct ReadModel {
        var n: Int
        var status: ReadStatus
        var facts: [(String, String)] = []
        var review = ""
        var thoughts: [ChapterThought] = []
        var highlights: [ExportHighlight] = []
    }

    struct BookModel {
        var title: String, author: String, total: Int
        var now: ReadModel?
        var prev: [ReadModel]
        /// Highlights no read contains.
        var other: [ExportHighlight] = []
    }

    static func readModel(_ b: ExportBook, _ r: JournalRead, _ f: ExportFields, _ priv: Bool, _ omitted: inout Int) -> ReadModel {
        var m = ReadModel(n: r.n, status: r.status)
        if f.status {
            m.facts.append(("Status", r.status.label))
            if !r.started.isEmpty { m.facts.append(("Started", Day.display(r.started))) }
            if !r.ended.isEmpty, let end = r.status.endLabel { m.facts.append((end, Day.display(r.ended))) }
        }
        if f.rating, r.rating > 0 { m.facts.append(("Rating", "\(r.rating) of 5")) }
        if f.liked {
            if !r.liked.trimmed.isEmpty { m.facts.append(("Liked", r.liked)) }
            if !r.disliked.trimmed.isEmpty { m.facts.append(("Disliked", r.disliked)) }
        }
        if f.review, !r.review.trimmed.isEmpty {
            if r.reviewPrivate && !priv { omitted += 1 } else { m.review = r.review }
        }
        if f.thoughts {
            for t in b.thoughts where t.read == r.n {
                if t.isPrivate && !priv { omitted += 1; continue }
                m.thoughts.append(t)
            }
        }
        if f.highlights {
            for h in b.highlights where h.read == r.n {
                if h.isPrivate && !priv { omitted += 1; continue }
                var h = h
                if !f.notes { h.note = "" }
                m.highlights.append(h)
            }
        }
        return m
    }

    static func span(_ r: ReadModel) -> String {
        let a = r.facts.first { $0.0 == "Started" }?.1
        let z = r.status.endLabel.flatMap { e in r.facts.first { $0.0 == e }?.1 }
        if let a, let z { return "\(a) to \(z)" }
        if let a { return "from \(a)" }
        return r.status.label
    }

    static func withReadCount(_ r: ReadModel, _ b: BookModel, top: Bool) -> [(String, String)] {
        var facts = r.facts
        if top, b.total > 1, facts.first?.0 == "Status" { facts.insert(("Read", "\(ordinal(r.n)) time"), at: 1) }
        return facts
    }

    static func markdown(_ books: [BookModel], batch: Bool, today: String) -> String {
        var out: [String] = []
        let shift = batch ? 1 : 0
        func h(_ n: Int, _ t: String) { out += [String(repeating: "#", count: n + shift) + " " + t, ""] }
        if batch { out += ["# Reading journal", "", "\(books.count) books, exported from Sanguine on \(Day.display(today)).", ""] }
        func read(_ r: ReadModel, _ lvl: Int, _ b: BookModel) {
            let facts = withReadCount(r, b, top: lvl == 2)
            if !facts.isEmpty { for (k, v) in facts { out.append("- **\(k):** \(escape(v))") }; out.append("") }
            if !r.review.isEmpty { h(lvl, "Review"); out += [escape(r.review), ""] }
            if !r.thoughts.isEmpty {
                h(lvl, "Chapter thoughts")
                for t in r.thoughts { h(lvl + 1, escape(t.chapter)); out += ["*\(Day.display(t.date))*", "", escape(t.text), ""] }
            }
            if !r.highlights.isEmpty { h(lvl, "Highlights and notes"); quotes(r.highlights) }
        }
        func quotes(_ list: [ExportHighlight]) {
            for e in list {
                out.append(escape(e.quote).split(separator: "\n", omittingEmptySubsequences: false).map { $0.isEmpty ? ">" : "> " + $0 }.joined(separator: "\n"))
                out += ["", "\(escape(e.location)) · \(Day.display(e.date))", ""]
                if !e.note.trimmed.isEmpty { out += ["**Note:** \(escape(e.note))", ""] }
            }
        }
        for b in books {
            h(1, escape(b.title))
            if !b.author.trimmed.isEmpty { out += ["by \(escape(b.author))", ""] }
            if let now = b.now { read(now, 2, b) }
            if !b.prev.isEmpty {
                h(2, "Previous reads")
                for r in b.prev { h(3, "Read \(r.n): \(span(r))"); read(r, 4, b) }
            }
            if !b.other.isEmpty { h(2, "Other highlights and notes"); quotes(b.other) }
        }
        if !batch { out += ["*Exported from Sanguine on \(Day.display(today)).*", ""] }
        return finish(out.joined(separator: "\n"), maxBlank: 1)
    }

    static func plain(_ books: [BookModel], batch: Bool, today: String) -> String {
        var out: [String] = []
        func under(_ t: String, _ c: Character) { out += [t, String(repeating: c, count: min(60, t.unicodeScalars.count)), ""] }
        func indent(_ s: String) -> String { clean(s).split(separator: "\n", omittingEmptySubsequences: false).map { $0.isEmpty ? "" : "    " + $0 }.joined(separator: "\n") }
        if batch { under("READING JOURNAL", "#"); out += ["\(books.count) books, exported from Sanguine on \(Day.display(today)).", "", ""] }
        func read(_ r: ReadModel, top: Bool, _ b: BookModel) {
            let facts = withReadCount(r, b, top: top)
            if !facts.isEmpty { for (k, v) in facts { out.append("\(k): \(clean(v))") }; out.append("") }
            func head(_ t: String) { if top { under(t.uppercased(), "-") } else { out += [t + ":", ""] } }
            if !r.review.isEmpty { head("Review"); out += [clean(r.review), ""] }
            if !r.thoughts.isEmpty {
                head("Chapter thoughts")
                for t in r.thoughts { out += ["\(clean(t.chapter)) (\(Day.display(t.date)))", indent(t.text), ""] }
            }
            if !r.highlights.isEmpty { head("Highlights and notes"); quotes(r.highlights) }
        }
        func quotes(_ list: [ExportHighlight]) {
            for e in list {
                out += ["\(clean(e.location)) (\(Day.display(e.date)))", indent(e.quote)]
                if !e.note.trimmed.isEmpty { out.append("    Note: " + clean(e.note).replacingOccurrences(of: "\n", with: "\n          ")) }
                out.append("")
            }
        }
        for b in books {
            under(clean(b.title).uppercased(), "=")
            if !b.author.trimmed.isEmpty { out.insert("by " + clean(b.author), at: out.count - 1) }
            if let now = b.now { read(now, top: true, b) }
            if !b.prev.isEmpty {
                under("PREVIOUS READS", "-")
                for r in b.prev { under("Read \(r.n): \(span(r))", "."); read(r, top: false, b) }
            }
            if !b.other.isEmpty { under("OTHER HIGHLIGHTS AND NOTES", "-"); quotes(b.other) }
            if batch { out.append("") }
        }
        if !batch { out += ["Exported from Sanguine on \(Day.display(today)).", ""] }
        return finish(out.joined(separator: "\n"), maxBlank: 2)
    }

    /// Collapses runs of blank lines and ends with exactly one newline.
    static func finish(_ s: String, maxBlank: Int) -> String {
        var t = collapse(s, keep: maxBlank + 1)
        while let last = t.last, last.isWhitespace { t.removeLast() }
        return t + "\n"
    }

    static func collapse(_ s: String, keep: Int) -> String {
        let pattern = "\n{\(keep + 1),}"
        return s.replacingOccurrences(of: pattern, with: String(repeating: "\n", count: keep), options: .regularExpression)
    }

    /// Normalizes line ends, trims each line's end, collapses three or more blank lines, trims the text.
    public static func clean(_ s: String) -> String {
        let lines = s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false).map { trimEnd(String($0)) }
        return collapse(lines.joined(separator: "\n"), keep: 2).trimmed
    }

    /// Escapes only Markdown structure, so the raw file stays readable and user text renders as text.
    public static func escape(_ s: String) -> String {
        let lines = s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false).map { raw -> String in
                var l = ""
                for ch in trimEnd(String(raw)) {
                    if "\\`*_[]<".contains(ch) { l.append("\\") }
                    l.append(ch)
                }
                l = l.replacingOccurrences(of: #"^(\s*)([#>+=|-])"#, with: "$1\\\\$2", options: .regularExpression)
                l = l.replacingOccurrences(of: #"^(\s*\d+)([.)])"#, with: "$1\\\\$2", options: .regularExpression)
                return l
            }
        return collapse(lines.joined(separator: "\n"), keep: 2).trimmed
    }

    static func trimEnd(_ s: String) -> String {
        var t = Substring(s)
        while let last = t.last, last.isWhitespace { t = t.dropLast() }
        return String(t)
    }

    public static func ordinal(_ n: Int) -> String {
        let s = ["th", "st", "nd", "rd"], v = n % 100
        if v >= 20, (v - 20) % 10 < 4 { return "\(n)\(s[(v - 20) % 10])" }
        if v < 4 { return "\(n)\(s[v])" }
        return "\(n)th"
    }

    public static func slug(_ s: String) -> String {
        let folded = s.decomposedStringWithCompatibilityMapping.unicodeScalars
            .filter { !(0x0300...0x036F).contains($0.value) }
        let lower = String(String.UnicodeScalarView(folded)).lowercased()
        var out = "", dash = false
        for ch in lower {
            if ch.isASCII, ch.isLetter || ch.isNumber { out.append(ch); dash = false }
            else if !dash { out.append("-"); dash = true }
        }
        return out.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
