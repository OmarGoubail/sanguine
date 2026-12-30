import Foundation
import SanguineCore

/// Page counts: the seam rules on a hand-made map, then a real count against real turns, a mid-page resume,
/// one heading sweep per book, stale and cancelled counts, and a busy helper that must stop when cancelled.
/// Then the footer the reader shows, with counts on and off. Needs a `desk` with `paginate` and `locate`.
func pageChecks(desk: URL, fonts: String, epub: URL, home: String) throws {
    try footerChecks(desk: desk, fonts: fonts)
    // Hand-made map: entry 0 has pages at 0, 100, 200; entry 1 at 10 (a blank line first) and 50.
    // A starts page 0, B starts in the middle of page 1, C starts entry 1 above its first start.
    let s = PageSettings(width: 600, height: 800, size: 24, margin: 32)
    let m = PageMap(layout: PageLayout(s), starts: [[0, 100, 200], [10, 50]], headings: [
        PlacedHeading(label: "A", spine: 0, offset: 0), PlacedHeading(label: "B", spine: 0, offset: 150),
        PlacedHeading(label: "C", spine: 1, offset: 0)])
    check("page is the last start at or before a byte", m.page(spine: 0, offset: 99) == 0 && m.page(spine: 0, offset: 250) == 2
          && m.page(spine: 1, offset: 49) == 3 && m.page(spine: 1, offset: 5) == 3 && m.page(spine: 2, offset: 0) == nil && m.total == 5)
    check("pages left run to the next heading, sharing a page it starts lower down",
          m.pagesLeft(spine: 0, offset: 0, lastVisible: 0) == 1 && m.pagesLeft(spine: 0, offset: 100, lastVisible: 1) == 0)
    check("a heading above an entry's first start begins that page",
          m.pagesLeft(spine: 0, offset: 200, lastVisible: 2) == 0 && m.pagesLeft(spine: 1, offset: 10, lastVisible: 3) == 1)
    let unsure = m.placing(m.headings + [PlacedHeading(label: "?", spine: 1, offset: nil)])
    check("an unplaced heading hides the pages left it could shorten",
          unsure.pagesLeft(spine: 0, offset: 200, lastVisible: 2) == nil && unsure.pagesLeft(spine: 1, offset: 50, lastVisible: 4) == nil)

    // A real count, delivered on the main queue, against real turns in a separate process. The desk is wrapped
    // in a shim that logs requests, to count `locate` across layouts.
    let logDir = URL(fileURLWithPath: home).appendingPathComponent("desk-log")
    try FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
    let log = logDir.appendingPathComponent("requests"), shim = logDir.appendingPathComponent("desk")
    try "#!/bin/sh\ntee -a '\(log.path)' | '\(desk.path)' \"$@\"\n".write(to: shim, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shim.path)
    let locates = { ((try? String(contentsOf: log, encoding: .utf8)) ?? "").components(separatedBy: "\"op\":\"locate\"").count - 1 }

    let counter = PageCounter(desk: shim, epub: epub, fontPrefix: fonts)
    var got: [(PageMap?, [Int: Position.Point])] = []
    counter.start(PageLayout(PageSettings(width: 320, height: 400, size: 20, margin: 20)), known: [:]) { got.append(($0, $1)) }
    counter.start(PageLayout(s), known: [:]) { got.append(($0, $1)) }
    spin(until: Date().addingTimeInterval(60)) { !got.isEmpty }
    spin(until: Date().addingTimeInterval(1)) { false }
    guard got.count == 1, let map = got[0].0 else { check("count delivered once, for the latest layout", false, "\(got.count) results"); return }
    check("count delivered once, for the latest layout", map.layout == PageLayout(s), "\(map.total) pages in \(map.spineCount) entries")

    // The first count located every heading with a fragment, skipping the known ones; a later layout asks for none.
    let ec = try DeskEngine(executable: desk, epub: epub, fontPrefix: fonts)
    _ = try ec.open(s, progress: "")
    let named = try ec.contents().filter { $0.enabled && !$0.fragment.isEmpty }
    ec.close()
    let found = got[0].1, firstSweep = locates()
    var again: (PageMap?, [Int: Position.Point])?
    counter.start(PageLayout(PageSettings(width: 500, height: 700, size: 22, margin: 30)), known: [:]) { again = ($0, $1) }
    spin(until: Date().addingTimeInterval(60)) { again != nil }
    check("headings are located once per book, not per layout",
          again?.0 != nil && again?.1 == found && locates() == firstSweep && firstSweep <= named.count && found.count <= named.count,
          "\(firstSweep) locate requests for \(named.count) named headings, then \(locates() - firstSweep)")
    if let skip = named.first {
        let k = PageCounter(desk: shim, epub: epub, fontPrefix: fonts)
        var kfound: [Int: Position.Point]?
        let before = locates()
        k.start(PageLayout(s), known: [skip.index: Position.Point(spine: skip.spine, offset: 0, hash: "")]) { _, f in kfound = f }
        spin(until: Date().addingTimeInterval(60)) { kfound != nil }
        check("headings the reader already knows are not asked for again",
              kfound?[skip.index] == nil && locates() - before == firstSweep - 1, "\(locates() - before) locate requests")
    }

    let e = try DeskEngine(executable: desk, epub: epub, fontPrefix: fonts)
    defer { e.close() }
    var pages = [try e.open(s, progress: "")]
    while pages.count < 300 {
        let p = try e.next()
        if p.progress == pages.last!.progress { break }
        pages.append(p)
    }
    let mapped = pages.map { map.page(progress: $0.progress) }
    check("turned pages are counted pages in order", mapped == pages.indices.map { Optional($0) } && map.total >= pages.count,
          "\(pages.count) turns")

    if map.total >= 6 {
        let sp = Spread(engine: try DeskEngine(executable: desk, epub: epub, fontPrefix: fonts))
        defer { sp.engine.close() }
        try sp.open(s, progress: "", twoUp: true)
        try sp.next(); try sp.next()
        let l = sp.left.flatMap { map.page(progress: $0.progress) }, r = sp.right.flatMap { map.page(progress: $0.progress) }
        check("a spread shows two consecutive pages", l == 4 && r == 5, "\(l ?? -1)–\(r ?? -1)")
    }

    // Resume in the middle of a page: neither visible page starts at a counted start.
    if let k = pages.indices.dropFirst(4).first(where: { $0 + 2 < pages.count && pages[$0].spine == pages[$0 + 2].spine && pages[$0].cells.count > 40 }),
       let at = Position.parse(pages[k].progress) {
        let mid = pages[k].cells[pages[k].cells.count / 2].start
        let resumed = try e.open(s, progress: Position.make(spine: at.spine, offset: mid, hash: at.hash))
        let after = try e.next()
        check("a mid-page resume maps both pages by the last start before them",
              map.page(progress: resumed.progress) == k && map.page(progress: after.progress) == k + 1
              && !map.starts[at.spine].contains(Position.parse(after.progress)!.offset), "page \(k + 1)")
    }

    var late = false
    counter.start(PageLayout(s), known: [:]) { _, _ in late = true }
    counter.cancel()
    spin(until: Date().addingTimeInterval(2)) { late }
    check("a cancelled count is never delivered", !late)

    // Test double: a stand-in desk that never answers. Cancelling must stop it in the middle of its first request.
    let dir = URL(fileURLWithPath: home).appendingPathComponent("stuck-desk")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let script = dir.appendingPathComponent("desk"), started = dir.appendingPathComponent("started"), stopped = dir.appendingPathComponent("stopped")
    try "#!/bin/sh\ntrap 'touch \(stopped.path); exit 0' TERM\ntouch \(started.path)\nsleep 30 & wait\n".write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    let stuck = PageCounter(desk: script, epub: epub, fontPrefix: fonts)
    var stuckResult = false
    stuck.start(PageLayout(s), known: [:]) { _, _ in stuckResult = true }
    spin(until: Date().addingTimeInterval(5)) { FileManager.default.fileExists(atPath: started.path) }
    stuck.cancel()
    spin(until: Date().addingTimeInterval(2)) { FileManager.default.fileExists(atPath: stopped.path) }
    check("cancel stops a busy counting process", FileManager.default.fileExists(atPath: stopped.path) && !stuckResult)
}

/// The footer for points in two small books, through the same `FooterState` the reader draws, with counts off
/// (no map) and on (a real count). Expected names come from each book's structure, written by hand:
/// preamble.epub has Before (entry 0), a text line, then Introduction at byte 40 of entry 1 (#late), and After
/// (entry 2). tied.epub names #late twice: Part One, then Introduction.
func footerChecks(desk: URL, fonts: String) throws {
    let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Fixtures/headings").standardized
    let s = PageSettings(width: 600, height: 800, size: 24, margin: 32)
    let cases: [(String, [(Int, Int, String?)])] = [
        ("preamble.epub", [(0, 0, "Before"), (1, 0, nil), (1, 39, nil), (1, 40, "Introduction"), (2, 0, "After")]),
        ("tied.epub", [(1, 0, nil), (1, 40, "Introduction")]),
    ]
    for (book, points) in cases {
        let epub = dir.appendingPathComponent(book)
        let counter = PageCounter(desk: desk, epub: epub, fontPrefix: fonts)
        var result: (PageMap?, [Int: Position.Point])?
        counter.start(PageLayout(s), known: [:]) { result = ($0, $1) }
        spin(until: Date().addingTimeInterval(30)) { result != nil }
        let e = try DeskEngine(executable: desk, epub: epub, fontPrefix: fonts)
        defer { e.close() }
        _ = try e.open(s, progress: "")
        let items = try e.contents()
        guard let (count, located) = result, let count else { check("\(book): counted", false); continue }
        let pages = count.placing(items, located: located)
        var bad: [String] = []
        for (spine, offset, want) in points {
            let hash = Position.parse(try e.jump(spine: spine, fragment: "").progress)!.hash
            let page = try e.open(s, progress: Position.make(spine: spine, offset: offset, hash: hash))
            // The reader's decision, as ReaderModel.footerHeading makes it.
            let heading = Headings.index(of: (spine, offset), in: items, located: located).map { i in items.first { $0.index == i }!.label }
            let off = FooterState(left: page, right: nil, pages: nil, heading: heading)
            let on = FooterState(left: page, right: nil, pages: pages, heading: heading)
            let name = { (f: FooterState) in f.named ? f.chapterText : nil }
            let ok = name(off) == want && name(on) == want && on.pageText.hasPrefix("Page ")
                && on.chapterText == off.chapterText && on.chapterSpoken.hasPrefix(off.chapterSpoken)
                && (want != nil || off.chapterText == "Section \(spine + 1)")
                && (want == nil ? on.leftText == nil && off.leftText == nil : on.leftText != nil)
            if !ok { bad.append("\(spine):\(offset) want \(want ?? "neutral"), off \"\(off.chapterText)|\(off.leftText ?? "")\", on \"\(on.chapterText)|\(on.leftText ?? "")|\(on.pageText)\"") }
        }
        check("\(book): the footer names the same chapter with counts on and off", bad.isEmpty, bad.joined(separator: "; "))
    }
}

/// Runs the main queue until `done` or the deadline.
private func spin(until deadline: Date, _ done: () -> Bool) {
    while !done() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
}
