import Foundation

/// A moment for the reading clock: the wall time names the day, and the uptime measures how long passed.
/// `ProcessInfo.systemUptime` stops while the Mac sleeps and never jumps when the clock or time zone changes.
public struct ReadingInstant: Equatable, Sendable {
    public var wall: Date
    public var uptime: TimeInterval
    public init(wall: Date, uptime: TimeInterval) { self.wall = wall; self.uptime = uptime }
    public static func now() -> ReadingInstant { ReadingInstant(wall: Date(), uptime: ProcessInfo.processInfo.systemUptime) }
}

/// Seconds of reading on one calendar day.
public struct ReadingCredit: Equatable, Sendable {
    public var day: String
    public var seconds: Double
    public init(day: String, seconds: Double) { self.day = day; self.seconds = seconds }
}

/// Estimates active reading time from real input while text is on screen.
///
/// The clock runs only while the app says text is visible. Each interval ends at the reader's next input or when
/// the text leaves the screen. An interval longer than `idleLimit` counts nothing at all: the reader was probably
/// away, so no part of it is guessed. A jump restarts the interval without counting the time before it, so
/// browsing Contents or Search is not reading. Layout changes and redraws are not input.
public struct ReadingClock: Sendable {
    public static let defaultIdleLimit: TimeInterval = 120
    public let idleLimit: TimeInterval
    public private(set) var mark: ReadingInstant?
    public var isRunning: Bool { mark != nil }

    public init(idleLimit: TimeInterval = ReadingClock.defaultIdleLimit) { self.idleLimit = idleLimit }

    /// Text came on screen. Starting twice keeps the first start.
    public mutating func start(_ now: ReadingInstant) { if mark == nil { mark = now } }

    /// Real input from the reader: a turn, a scroll, a click or a selection on the page.
    public mutating func input(_ now: ReadingInstant, calendar: Calendar = .autoupdatingCurrent) -> [ReadingCredit] {
        guard let m = mark else { return [] }
        mark = now
        return credit(from: m, to: now, calendar: calendar)
    }

    /// The text left the screen: background, a covering panel, sleep, lock or closing the book.
    public mutating func stop(_ now: ReadingInstant, calendar: Calendar = .autoupdatingCurrent) -> [ReadingCredit] {
        guard let m = mark else { return [] }
        mark = nil
        return credit(from: m, to: now, calendar: calendar)
    }

    /// A jump lands on new text. The time before it is not counted.
    public mutating func restart(_ now: ReadingInstant) { if mark != nil { mark = now } }

    func credit(from a: ReadingInstant, to b: ReadingInstant, calendar: Calendar) -> [ReadingCredit] {
        let d = b.uptime - a.uptime
        guard d > 0, d <= idleLimit else { return [] }
        return Self.split(end: b.wall, seconds: d, calendar: calendar)
    }

    /// Splits `seconds` that ended at `end` over the local days they cover.
    public static func split(end: Date, seconds: Double, calendar: Calendar = .autoupdatingCurrent) -> [ReadingCredit] {
        var out: [ReadingCredit] = []
        var at = end.addingTimeInterval(-seconds)
        while at < end {
            // The day's real end: on a daylight-saving day it is not midnight plus 24 hours.
            let next = calendar.dateInterval(of: .day, for: at)?.end ?? end
            let to = min(next, end)
            out.append(ReadingCredit(day: Day.today(at, calendar: calendar), seconds: to.timeIntervalSince(at)))
            at = to
        }
        return out
    }
}

/// The reader's private reading time on this Mac: seconds by day and edition. Never sent to a server.
public struct ReadingStats: Codable, Equatable, Sendable {
    public var version = 1
    /// Off: nothing is counted. What is already stored stays until the reader clears it.
    public var counting = true
    /// `YYYY-MM-DD` → edition digest → seconds.
    public var days: [String: [String: Double]] = [:]

    public init() {}

    public var isEmpty: Bool { days.isEmpty }

    public static let currentVersion = 1

    /// This format, real days and plausible seconds: none negative, infinite, or more than a 25-hour day.
    public var isValid: Bool {
        version == Self.currentVersion && days.allSatisfy { day, books in
            Day.isValid(day) && books.values.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 90_000 }
        }
    }

    public mutating func add(_ digest: String, _ credits: [ReadingCredit]) {
        for c in credits where c.seconds > 0 { days[c.day, default: [:]][digest, default: 0] += c.seconds }
    }

    public func seconds(day: String) -> Double { days[day]?.values.reduce(0, +) ?? 0 }
    public func seconds(digest: String) -> Double { days.values.reduce(0) { $0 + ($1[digest] ?? 0) } }
    public var total: Double { days.values.reduce(0) { $0 + $1.values.reduce(0, +) } }

    /// The `n` days ending with `today`, oldest first, including days without reading.
    public func lastDays(_ n: Int, today: Date = Date(), calendar: Calendar = .autoupdatingCurrent) -> [(day: String, seconds: Double)] {
        let start = calendar.startOfDay(for: today)
        return (0..<n).reversed().map { i in
            let d = calendar.date(byAdding: .day, value: -i, to: start) ?? start
            let key = Day.today(d, calendar: calendar)
            return (key, seconds(day: key))
        }
    }

    public struct BookTotal: Equatable, Sendable {
        public var digest: String
        public var seconds: Double
        public var days: Int
        public var last: String
    }

    /// Every edition with time, most recently read first.
    public var books: [BookTotal] {
        var by: [String: BookTotal] = [:]
        for (day, m) in days {
            for (d, s) in m where s > 0 {
                var b = by[d] ?? BookTotal(digest: d, seconds: 0, days: 0, last: day)
                b.seconds += s; b.days += 1; b.last = max(b.last, day)
                by[d] = b
            }
        }
        return by.values.sorted { $0.last != $1.last ? $0.last > $1.last : $0.seconds > $1.seconds }
    }

    /// Seconds that convert to `Int` without trapping: not a number or negative is 0, and the most is 10⁹.
    public static func safe(_ seconds: Double) -> Double { seconds.isFinite ? min(max(seconds, 0), 1e9) : 0 }

    /// Whole minutes, as people say them: `under 1 min`, `12 min`, `1 h 05 min`.
    public static func format(_ seconds: Double) -> String {
        let sec = safe(seconds)
        let m = Int((sec / 60).rounded(.down))
        if m < 1 { return sec > 0 ? "under 1 min" : "0 min" }
        if m < 60 { return "\(m) min" }
        return String(format: "%d h %02d min", m / 60, m % 60)
    }
}

/// `stats.json` in the library folder: replaced atomically, mode 600. Writes are batched: at most every
/// `interval` seconds while reading, and at once when the reader stops, pauses, clears or quits.
///
/// Existing data is never overwritten unless it was read. A file that exists but cannot be read leaves the store
/// read-only and paused for this session. A file that cannot be decoded is copied aside, then replaced atomically by a
/// paused file, so `stats.json` is never missing during recovery; if the copy fails the store is read-only, and if the
/// replacement fails the damaged file stays and the next launch recovers again. A missing `stats.json` next to a
/// recovery copy means an earlier recovery was interrupted, so the store starts paused. Only a library with neither
/// counts from the start.
public final class StatsStore {
    public let url: URL
    public private(set) var stats: ReadingStats
    /// The file exists but could not be read or set aside. Nothing is counted or written this session.
    public private(set) var readOnly = false
    /// A problem found when the file was opened. It stays for the session.
    public var problem: String? {
        guard let aside else { return loadProblem }
        return "Reading statistics were damaged. The old file is kept as \(aside)." + (stats.counting ? "" : " Counting is paused until you resume it.")
    }
    private var loadProblem: String?
    private var aside: String?
    /// The last write that failed. Cleared by the next successful write.
    public private(set) var lastError: String?
    /// Paused in memory, but the pause is not saved yet, so a relaunch would count again.
    public private(set) var pauseUnsaved = false
    private var failure = ""
    private var dirty = false
    private var lastWrite: TimeInterval = 0
    /// Seconds between batched writes while reading.
    public var interval: TimeInterval = 30

    public init(libraryRoot: URL) {
        url = libraryRoot.appendingPathComponent("stats.json")
        stats = ReadingStats()
        let data: Data
        do { data = try Data(contentsOf: url) } catch {
            if Self.isMissing(error) {
                // A recovery copy without stats.json: an earlier recovery stopped before its paused file was written.
                let dir = url.deletingLastPathComponent()
                do {
                    let copies = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(Self.asidePrefix) }.sorted()
                    if let last = copies.last { stats.counting = false; aside = last }
                } catch {
                    stats.counting = false
                    loadProblem = "Sanguine could not check for earlier reading statistics (\(Self.reason(error))). Counting is paused until you resume it."
                }
                return
            }
            readOnly = true
            stats.counting = false
            loadProblem = "Reading statistics cannot be opened (\(Self.reason(error))). Nothing is counted or changed. Quit Sanguine, make stats.json in the Sanguine folder readable, then open Sanguine again."
            return
        }
        // A file from a newer format is not ours to change: leave it as it is and count nothing.
        if let v = (try? JSONDecoder().decode(Header.self, from: data))?.version, v != ReadingStats.currentVersion {
            readOnly = true
            stats.counting = false
            loadProblem = "Reading statistics were saved by a newer version of Sanguine (format \(v)). The file is left unchanged and nothing is counted."
            return
        }
        if let decoded = try? JSONDecoder().decode(ReadingStats.self, from: data), decoded.isValid {
            stats = decoded
            return
        }
        let asideURL = url.deletingLastPathComponent()
            .appendingPathComponent("\(Self.asidePrefix)\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(8)).json")
        // Copy, never move: the original stays in place until the paused replacement has been written over it.
        do {
            try data.write(to: asideURL, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: asideURL.path)
        } catch {
            try? FileManager.default.removeItem(at: asideURL)
            readOnly = true
            stats.counting = false
            loadProblem = "Reading statistics are damaged and could not be set aside (\(Self.reason(error))). Nothing is counted or changed. Move stats.json out of the Sanguine folder, then open Sanguine again."
            return
        }
        // The old pause choice is unknown, so counting stays off until the reader resumes it.
        stats.counting = false
        dirty = true
        aside = asideURL.lastPathComponent
        flush()
    }

    static let asidePrefix = "stats-unreadable-"
    private struct Header: Decodable { var version: Int? }

    static func isMissing(_ error: Error) -> Bool {
        let e = error as NSError
        if e.domain == NSCocoaErrorDomain && e.code == CocoaError.fileReadNoSuchFile.rawValue { return true }
        if e.domain == NSPOSIXErrorDomain && e.code == Int(ENOENT) { return true }
        if let u = e.userInfo[NSUnderlyingErrorKey] as? NSError, u.domain == NSPOSIXErrorDomain, u.code == Int(ENOENT) { return true }
        return false
    }

    static func reason(_ error: Error) -> String {
        let e = error as NSError
        if let u = e.userInfo[NSUnderlyingErrorKey] as? NSError, u.domain == NSPOSIXErrorDomain { return String(cString: strerror(Int32(u.code))) }
        if e.domain == NSPOSIXErrorDomain { return String(cString: strerror(Int32(e.code))) }
        return e.localizedDescription
    }

    public func add(_ digest: String, _ credits: [ReadingCredit], uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard stats.counting, !readOnly, !credits.isEmpty else { return }
        stats.add(digest, credits)
        dirty = true
        if uptime - lastWrite >= interval { flush(uptime: uptime) }
    }

    /// Pauses or resumes counting and saves the choice. A pause that cannot be saved still holds until the app quits.
    /// A resume that cannot be saved is undone, because nothing it counted could be kept.
    @discardableResult
    public func setCounting(_ on: Bool) -> Bool {
        guard !readOnly else { return false }
        let before = stats.counting
        stats.counting = on
        dirty = true
        if flush() { return true }
        if on {
            stats.counting = before
            lastError = "Counting could not be turned on (\(failure)). It stays paused."
        } else {
            pauseUnsaved = true
            lastError = "The pause could not be saved (\(failure)). It holds until Sanguine quits."
        }
        return false
    }

    /// Removes every stored day and saves at once. If the file cannot be written, nothing is removed.
    @discardableResult
    public func clear() -> Bool {
        guard !readOnly else { return false }
        let before = stats.days
        stats.days = [:]
        dirty = true
        if flush() { return true }
        stats.days = before
        lastError = "Statistics were not cleared (\(failure)). Nothing was removed."
        return false
    }

    /// Writes pending changes. False when a write was needed and failed; the changes stay in memory.
    @discardableResult
    public func flush(uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard dirty else { return true }
        guard !readOnly else { return false }
        do {
            let enc = JSONEncoder()
            enc.outputFormatting = [.sortedKeys]
            try enc.encode(stats).write(to: url, options: [.atomic])
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            dirty = false
            lastWrite = uptime
            lastError = nil
            pauseUnsaved = false
            return true
        } catch {
            failure = Self.reason(error)
            lastError = "Reading time could not be saved (\(failure)). It is kept while Sanguine stays open."
            return false
        }
    }
}
