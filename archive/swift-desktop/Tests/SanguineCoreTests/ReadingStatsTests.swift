import XCTest
@testable import SanguineCore

/// Reading time: the idle limit, stops, jumps, local midnight, and the private store across relaunches.
final class ReadingStatsTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Africa/Cairo")!
        return c
    }()

    /// A wall time in the calendar's zone and an uptime in seconds.
    func at(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int, _ s: Int, up: TimeInterval) -> ReadingInstant {
        ReadingInstant(wall: cal.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi, second: s))!, uptime: up)
    }

    func total(_ c: [ReadingCredit]) -> Double { c.reduce(0) { $0 + $1.seconds } }

    func testIntervalAtTheLimitCountsAndOneSecondMoreCountsNothing() {
        var clock = ReadingClock(idleLimit: 120)
        clock.start(at(2026, 12, 29, 10, 0, 0, up: 1000))
        XCTAssertEqual(total(clock.input(at(2026, 12, 29, 10, 2, 0, up: 1120), calendar: cal)), 120)
        XCTAssertEqual(total(clock.input(at(2026, 12, 29, 10, 4, 1, up: 1241), calendar: cal)), 0)
        // The clock keeps running after a dropped gap: the next page counts again.
        XCTAssertEqual(total(clock.input(at(2026, 12, 29, 10, 4, 31, up: 1271), calendar: cal)), 30)
    }

    func testStopsEndTheIntervalAndSleepDoesNotCount() {
        var clock = ReadingClock(idleLimit: 120)
        var got: [ReadingCredit] = []
        clock.start(at(2026, 12, 29, 10, 0, 0, up: 50))
        got += clock.stop(at(2026, 12, 29, 10, 0, 20, up: 70), calendar: cal)   // a menu or sleep: 20 s
        // Input while stopped counts nothing and does not start the clock.
        XCTAssertEqual(clock.input(at(2026, 12, 29, 10, 0, 40, up: 90), calendar: cal), [])
        XCTAssertFalse(clock.isRunning)
        // An hour of wall time passed asleep; uptime moved 5 s. Only the 15 s of reading after wake count.
        clock.start(at(2026, 12, 29, 11, 0, 25, up: 95))
        got += clock.input(at(2026, 12, 29, 11, 0, 40, up: 110), calendar: cal)
        XCTAssertEqual(total(got), 35)
        XCTAssertEqual(Set(got.map(\.day)), ["2026-12-29"])
    }

    func testMissedSleepNoticeStillCountsOnlyAwakeTime() {
        // The wall clock moved 8 hours, uptime 40 s: the interval is 40 s, dated at the end.
        var clock = ReadingClock(idleLimit: 120)
        clock.start(at(2026, 12, 28, 23, 0, 0, up: 10))
        XCTAssertEqual(clock.input(at(2026, 12, 29, 7, 0, 0, up: 50), calendar: cal), [ReadingCredit(day: "2026-12-29", seconds: 40)])
    }

    func testJumpRestartsWithoutCountingBrowsing() {
        var clock = ReadingClock(idleLimit: 120)
        clock.start(at(2026, 12, 29, 9, 0, 0, up: 0))
        clock.restart(at(2026, 12, 29, 9, 1, 30, up: 90))   // 90 s browsing Contents, then the jump lands
        XCTAssertEqual(total(clock.input(at(2026, 12, 29, 9, 2, 0, up: 120), calendar: cal)), 30)
    }

    func testMidnightSplitsByLocalDay() {
        var clock = ReadingClock(idleLimit: 120)
        clock.start(at(2026, 12, 28, 23, 59, 50, up: 500))
        let got = clock.input(at(2026, 12, 29, 0, 0, 20, up: 530), calendar: cal)
        XCTAssertEqual(got, [ReadingCredit(day: "2026-12-28", seconds: 10), ReadingCredit(day: "2026-12-29", seconds: 20)])
    }

    func testWeekCoversSevenCalendarDaysAcrossDaylightSaving() {
        var ny = Calendar(identifier: .gregorian)
        ny.timeZone = TimeZone(identifier: "America/New_York")!
        var s = ReadingStats()
        s.add("a", [ReadingCredit(day: "2026-03-05", seconds: 60), ReadingCredit(day: "2026-03-11", seconds: 30)])
        // 11 March, a few minutes after midnight; daylight saving started on 8 March.
        let now = ny.date(from: DateComponents(year: 2026, month: 3, day: 11, hour: 0, minute: 5))!
        let week = s.lastDays(7, today: now, calendar: ny)
        XCTAssertEqual(week.map(\.day), ["2026-03-05", "2026-03-06", "2026-03-07", "2026-03-08", "2026-03-09", "2026-03-10", "2026-03-11"])
        XCTAssertEqual(week.map(\.seconds), [60, 0, 0, 0, 0, 0, 30])
    }

    func testRereadingAddsTimeAndBooksSortByLastDay() {
        var s = ReadingStats()
        s.add("moby", [ReadingCredit(day: "2026-12-20", seconds: 600)])
        s.add("war", [ReadingCredit(day: "2026-12-27", seconds: 60)])
        s.add("moby", [ReadingCredit(day: "2026-12-20", seconds: 300)])   // the same pages again
        XCTAssertEqual(s.seconds(digest: "moby"), 900)
        XCTAssertEqual(s.books.map(\.digest), ["war", "moby"])
        XCTAssertEqual(s.books.last?.days, 1)
    }

    func testStoreSurvivesRelaunchWithoutDuplicatesAndClearKeepsPause() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("stats-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = StatsStore(libraryRoot: root)
        a.add("book", [ReadingCredit(day: "2026-12-29", seconds: 42)], uptime: 0)
        a.flush(); a.flush()
        var b = StatsStore(libraryRoot: root)
        XCTAssertEqual(b.stats.seconds(day: "2026-12-29"), 42)
        b.add("book", [ReadingCredit(day: "2026-12-29", seconds: 8)], uptime: 1)
        b.flush()
        b = StatsStore(libraryRoot: root)
        XCTAssertEqual(b.stats.seconds(digest: "book"), 50)
        let mode = try FileManager.default.attributesOfItem(atPath: b.url.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)

        b.setCounting(false)
        b.add("book", [ReadingCredit(day: "2026-12-29", seconds: 100)], uptime: 2)
        XCTAssertEqual(b.stats.total, 50)
        b.clear()
        let c = StatsStore(libraryRoot: root)
        XCTAssertTrue(c.stats.isEmpty)
        XCTAssertFalse(c.stats.counting)
    }

    func testDaylightSavingDayEndsAtItsRealMidnight() {
        // Cairo skipped from 24 April 00:00 to 01:00 on 25 April 2026: 30 real seconds from 23:59:50 end at 01:00:20.
        let start = cal.date(from: DateComponents(year: 2026, month: 4, day: 24, hour: 23, minute: 59, second: 50))!
        let got = ReadingClock.split(end: start.addingTimeInterval(30), seconds: 30, calendar: cal)
        XCTAssertEqual(got, [ReadingCredit(day: "2026-04-24", seconds: 10), ReadingCredit(day: "2026-04-25", seconds: 20)])
    }

    func root() throws -> URL {
        let r = FileManager.default.temporaryDirectory.appendingPathComponent("stats-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: r, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: r.path)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: r.appendingPathComponent("stats.json").path)
            try? FileManager.default.removeItem(at: r)
        }
        return r
    }

    func saved(_ root: URL, seconds: Double = 42, counting: Bool = true) throws -> Data {
        var s = ReadingStats()
        s.counting = counting
        s.add("book", [ReadingCredit(day: "2026-12-29", seconds: seconds)])
        let d = try JSONEncoder().encode(s)
        try d.write(to: root.appendingPathComponent("stats.json"))
        return d
    }

    func chmod(_ url: URL, _ mode: Int) throws { try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path) }

    func testUnreadableFileIsNeverReplacedAndNothingCounts() throws {
        let r = try root()
        let original = try saved(r)
        let file = r.appendingPathComponent("stats.json")
        try chmod(file, 0o000)
        let s = StatsStore(libraryRoot: r)
        XCTAssertTrue(s.readOnly)
        XCTAssertFalse(s.stats.counting)
        XCTAssertNotNil(s.problem)
        s.add("book", [ReadingCredit(day: "2026-12-29", seconds: 5)], uptime: 1000)
        XCTAssertFalse(s.setCounting(true))
        XCTAssertFalse(s.clear())
        XCTAssertEqual(s.stats.total, 0)
        try chmod(file, 0o600)
        XCTAssertEqual(try Data(contentsOf: file), original)
    }

    func testDamagedFileThatCannotBeSetAsideStaysUntouched() throws {
        let r = try root()
        let file = r.appendingPathComponent("stats.json")
        try Data("{not json".utf8).write(to: file)
        try chmod(r, 0o500)
        let s = StatsStore(libraryRoot: r)
        XCTAssertTrue(s.readOnly)
        XCTAssertFalse(s.stats.counting)
        XCTAssertFalse(s.clear())
        try chmod(r, 0o700)
        XCTAssertEqual(try Data(contentsOf: file), Data("{not json".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: r.path), ["stats.json"])
    }

    func testDamagedFileIsKeptAsideAndCountingStartsPaused() throws {
        let r = try root()
        try Data("{not json".utf8).write(to: r.appendingPathComponent("stats.json"))
        let s = StatsStore(libraryRoot: r)
        XCTAssertFalse(s.readOnly)
        XCTAssertFalse(s.stats.counting)
        XCTAssertNotNil(s.problem)
        let names = try FileManager.default.contentsOfDirectory(atPath: r.path)
        let aside = try XCTUnwrap(names.first { $0.hasPrefix("stats-unreadable-") })
        XCTAssertEqual(try Data(contentsOf: r.appendingPathComponent(aside)), Data("{not json".utf8))
        XCTAssertFalse(StatsStore(libraryRoot: r).stats.counting, "the pause is saved, so a relaunch stays paused")
        XCTAssertTrue(s.problem?.contains("paused") == true)
        XCTAssertTrue(s.setCounting(true))
        XCTAssertTrue(StatsStore(libraryRoot: r).stats.counting)
        XCTAssertTrue(s.problem?.contains(aside) == true)
        XCTAssertFalse(s.problem?.contains("paused") == true, "the notice no longer says counting is paused")
    }

    func testNewLibraryCountsFromTheStart() throws {
        let r = try root()
        let s = StatsStore(libraryRoot: r)
        XCTAssertTrue(s.stats.counting)
        XCTAssertNil(s.problem)
        s.add("book", [ReadingCredit(day: "2026-12-29", seconds: 7)], uptime: 1000)
        XCTAssertEqual(StatsStore(libraryRoot: r).stats.total, 7)
    }

    func testInterruptedRecoveryStaysPausedUntilResume() throws {
        // Only a recovery copy is left: an earlier recovery stopped before its paused stats.json was written.
        let r = try root()
        try Data("{not json".utf8).write(to: r.appendingPathComponent("stats-unreadable-1-abc.json"))
        for _ in 0..<2 {
            let s = StatsStore(libraryRoot: r)
            XCTAssertFalse(s.stats.counting)
            XCTAssertTrue(s.problem?.contains("stats-unreadable-1-abc.json") == true)
            s.add("book", [ReadingCredit(day: "2026-12-29", seconds: 7)], uptime: 1000)
            s.flush()
            XCTAssertEqual(s.stats.total, 0)
        }
        XCTAssertTrue(StatsStore(libraryRoot: r).setCounting(true))
        let resumed = StatsStore(libraryRoot: r)
        XCTAssertTrue(resumed.stats.counting)
        XCTAssertNil(resumed.problem)
    }

    func testFailedReplacementKeepsOriginalAndRelaunchStaysPaused() throws {
        let r = try root()
        let file = r.appendingPathComponent("stats.json")
        let damaged = Data("{not json".utf8)      // 9 bytes; the paused replacement is about 40
        try damaged.write(to: file)
        signal(SIGXFSZ, SIG_IGN)
        var lim = rlimit()
        getrlimit(RLIMIT_FSIZE, &lim)
        var small = lim
        small.rlim_cur = 20                         // the copy fits, the replacement does not
        setrlimit(RLIMIT_FSIZE, &small)
        let s = StatsStore(libraryRoot: r)
        setrlimit(RLIMIT_FSIZE, &lim)
        XCTAssertFalse(s.stats.counting)
        XCTAssertNotNil(s.lastError)
        XCTAssertEqual(try Data(contentsOf: file), damaged, "the original stays until its replacement is written")
        let copies = try FileManager.default.contentsOfDirectory(atPath: r.path).filter { $0.hasPrefix("stats-unreadable-") }
        XCTAssertEqual(copies.count, 1)
        XCTAssertEqual(try Data(contentsOf: r.appendingPathComponent(copies[0])), damaged)
        let again = StatsStore(libraryRoot: r)
        XCTAssertFalse(again.stats.counting, "a relaunch after the failed replacement is still paused")
        XCTAssertNil(again.lastError)
        XCTAssertFalse(StatsStore(libraryRoot: r).stats.counting)
    }

    func testNewerFormatIsLeftUnchangedAndNothingCounts() throws {
        for json in [#"{"version":9,"counting":true,"days":{},"extra":1}"#, #"{"version":9,"days":[1,2,3]}"#] {
            let r = try root()
            let file = r.appendingPathComponent("stats.json")
            try Data(json.utf8).write(to: file)
            let s = StatsStore(libraryRoot: r)
            XCTAssertTrue(s.readOnly)
            XCTAssertFalse(s.stats.counting)
            XCTAssertTrue(s.problem?.contains("format 9") == true)
            s.add("book", [ReadingCredit(day: "2026-12-29", seconds: 7)], uptime: 1000)
            XCTAssertFalse(s.setCounting(true))
            XCTAssertFalse(s.clear())
            s.flush()
            XCTAssertEqual(try Data(contentsOf: file), Data(json.utf8))
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: r.path), ["stats.json"])
        }
    }

    func testImpossibleSecondsAreTreatedAsDamaged() throws {
        for bad in ["1e30", "-5", "90001"] {
            let r = try root()
            let json = #"{"version":1,"counting":true,"days":{"2026-12-29":{"fixture":"# + bad + "}}}"
            try Data(json.utf8).write(to: r.appendingPathComponent("stats.json"))
            let s = StatsStore(libraryRoot: r)
            XCTAssertEqual(s.stats.total, 0, bad)
            XCTAssertFalse(s.stats.counting, bad)
            XCTAssertEqual(ReadingStats.format(s.stats.total), "0 min")
            let copies = try FileManager.default.contentsOfDirectory(atPath: r.path).filter { $0.hasPrefix("stats-unreadable-") }
            XCTAssertEqual(copies.count, 1, bad)
        }
        // A whole 25-hour day is still valid.
        let r = try root()
        try Data(#"{"version":1,"counting":true,"days":{"2026-10-25":{"b":90000}}}"#.utf8).write(to: r.appendingPathComponent("stats.json"))
        XCTAssertEqual(StatsStore(libraryRoot: r).stats.total, 90000)
    }

    func testPauseAndClearReportFailedWrites() throws {
        let r = try root()
        _ = try saved(r)
        let s = StatsStore(libraryRoot: r)
        try chmod(r, 0o500)
        XCTAssertFalse(s.clear())
        XCTAssertEqual(s.stats.total, 42, "a clear that cannot be saved removes nothing")
        XCTAssertNotNil(s.lastError)
        XCTAssertFalse(s.setCounting(false))
        XCTAssertFalse(s.stats.counting, "a pause holds for the session even when it cannot be saved")
        XCTAssertTrue(s.pauseUnsaved)
        s.add("book", [ReadingCredit(day: "2026-12-29", seconds: 5)], uptime: 1000)
        XCTAssertEqual(s.stats.total, 42)
        XCTAssertFalse(s.setCounting(true))
        XCTAssertFalse(s.stats.counting, "a resume that cannot be saved is undone")
        try chmod(r, 0o700)
        let back = StatsStore(libraryRoot: r)
        XCTAssertEqual(back.stats.total, 42)
        XCTAssertTrue(back.stats.counting)
        XCTAssertTrue(s.setCounting(false))
        XCTAssertNil(s.lastError)
        XCTAssertFalse(s.pauseUnsaved)
        XCTAssertFalse(StatsStore(libraryRoot: r).stats.counting)
    }

    func testWritesAreBatchedUntilTheIntervalOrAFlush() throws {
        let r = try root()
        let s = StatsStore(libraryRoot: r)
        s.add("book", [ReadingCredit(day: "2026-12-29", seconds: 10)], uptime: 100)
        s.add("book", [ReadingCredit(day: "2026-12-29", seconds: 20)], uptime: 129)
        XCTAssertEqual(StatsStore(libraryRoot: r).stats.total, 10)
        s.add("book", [ReadingCredit(day: "2026-12-29", seconds: 5)], uptime: 130)
        XCTAssertEqual(StatsStore(libraryRoot: r).stats.total, 35)
        s.add("book", [ReadingCredit(day: "2026-12-29", seconds: 1)], uptime: 131)
        XCTAssertTrue(s.flush())
        XCTAssertEqual(StatsStore(libraryRoot: r).stats.total, 36)
    }

    func testFormat() {
        XCTAssertEqual(ReadingStats.format(0), "0 min")
        XCTAssertEqual(ReadingStats.format(59), "under 1 min")
        XCTAssertEqual(ReadingStats.format(60 * 12 + 59), "12 min")
        XCTAssertEqual(ReadingStats.format(3600 + 300), "1 h 05 min")
        // Never traps, whatever reaches it.
        XCTAssertEqual(ReadingStats.format(1e30), "277777 h 46 min")
        XCTAssertEqual(ReadingStats.format(.infinity), "0 min")
        XCTAssertEqual(ReadingStats.format(.nan), "0 min")
        XCTAssertEqual(ReadingStats.format(-60), "0 min")
    }
}
