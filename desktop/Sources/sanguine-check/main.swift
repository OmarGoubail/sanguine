import CryptoKit
import Foundation
import SanguineCore

// sanguine-check DESK FONT_PREFIX EPUB [--server] [--pages]
// Exercises the desk protocol, the spread logic, the library store and, with --server, sync against the server
// named by SANGUINE_SERVER_CONFIG. --pages checks page counts and needs a desk with `paginate`. Uses SANGUINE_HOME (required) for all library state. Prints one line per check.

signal(SIGPIPE, SIG_IGN)
let args = CommandLine.arguments
guard args.count >= 4, let home = ProcessInfo.processInfo.environment["SANGUINE_HOME"] else {
    FileHandle.standardError.write("usage: SANGUINE_HOME=DIR sanguine-check DESK FONT_PREFIX EPUB [--server]\n".data(using: .utf8)!)
    exit(2)
}
let desk = URL(fileURLWithPath: args[1]), fonts = args[2], epub = URL(fileURLWithPath: args[3])
let withServer = args.contains("--server")
var failures = 0

func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    print("\(ok ? "PASS" : "FAIL")  \(name)\(detail.isEmpty ? "" : "  — \(detail)")")
    if !ok { failures += 1 }
}

func hash(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

let s600 = PageSettings(width: 600, height: 800, size: 24, margin: 32)

// Library: immutable copy keyed by digest, deduplicated, verified.
let store = try LibraryStore(root: URL(fileURLWithPath: home))
let rec = try store.admit(epub)
let again = try store.admit(epub)
let digest = try LibraryStore.sha256(epub)
check("library copy is named by SHA-256", rec.digest == digest && FileManager.default.fileExists(atPath: store.fileURL(digest).path))
check("same bytes admitted twice keep one record", again.digest == rec.digest && store.books.filter { $0.digest == digest }.count == 1)
let mode = (try FileManager.default.attributesOfItem(atPath: store.fileURL(digest).path)[.posixPermissions] as? Int) ?? 0
check("stored copy is read-only", mode & 0o222 == 0, String(mode, radix: 8))
check("metadata read from the package", !rec.title.isEmpty, "\(rec.title) / \(rec.author)")
do {
    _ = try store.admit(epub, expected: String(repeating: "0", count: 64))
    check("wrong expected digest refused", false)
} catch { check("wrong expected digest refused", "\(error)".contains("fingerprint")) }
check("verify passes on the stored copy", (try? store.verify(digest)) != nil)

// Engine protocol.
let e = try DeskEngine(executable: desk, epub: store.fileURL(digest), fontPrefix: fonts)
let first = try e.open(s600, progress: "")
check("open draws 600 × 800 grayscale", first.width == 600 && first.height == 800 && first.pixels.count == 480_000)
let inked = first.pixels.filter { $0 < 128 }.count
check("first page has ink on white", inked > 500 && first.pixels.filter { $0 == 255 }.count > 200_000, "\(inked) dark pixels")
let atStart = try e.back()
check("back at the start returns the same page", atStart.progress == first.progress && atStart.pixels == first.pixels)
let p2 = try e.next()
check("next moves", p2.progress != first.progress, p2.progress)
let p3 = try e.next()
let p2b = try e.back()
check("back returns the same pixels", p2b.pixels == p2.pixels && p2b.progress == p2.progress)
_ = p3
let noteMiss = try e.note(x: 1, y: 1)
check("note at an empty corner is empty", noteMiss.text.isEmpty && !noteMiss.link)
let small = PageSettings(width: 480, height: 640, size: 30, margin: 28)
let r1 = try e.resize(small)
check("resize answers at the new size", r1.width == 480 && r1.height == 640 && r1.pixels.count == 480 * 640)
let back600 = try e.resize(s600)
check("resize back keeps the passage", back600.spine == p2.spine, "\(back600.progress)")
do { _ = try e.open(s600, progress: "sanguine:1:0:0:" + String(repeating: "f", count: 64)); check("a wrong chapter fingerprint is refused", false) }
catch let err as EngineError { check("a wrong chapter fingerprint is refused", err.isRefusal, "\(err)") }
do { _ = try e.open(s600, progress: "/body/DocFragment[3]"); check("a foreign locator is refused", false) }
catch let err as EngineError { check("a foreign locator is refused", err.isRefusal, "\(err)") }
let bigStart = Date()
let big = try e.resize(PageSettings(width: 1872, height: 2530, size: 40, margin: 64))
let bigMs = Int(Date().timeIntervalSince(bigStart) * 1000)
check("a 1872 × 2530 page arrives quickly", big.pixels.count == 1872 * 2530 && bigMs < 300, "\(bigMs) ms")
e.close()
check("EOF ends the engine", !e.isRunning)
// Legacy server.json: plain HTTP only to this Mac. A labeled test-double token, in a temporary folder.
do {
    let saved = ProcessInfo.processInfo.environment["SANGUINE_SERVER_CONFIG"]
    unsetenv("SANGUINE_SERVER_CONFIG")
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("legacy-http-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let tokenFile = dir.appendingPathComponent("token")
    try Data("test-double-not-a-token".utf8).write(to: tokenFile)
    chmod(tokenFile.path, 0o600)
    func loads(_ url: String) -> Bool {
        try? JSONSerialization.data(withJSONObject: ["url": url, "tokenFile": tokenFile.path]).write(to: dir.appendingPathComponent("server.json"))
        return ((try? ServerConfig.loadLegacy(root: dir)) ?? nil) != nil
    }
    check("legacy plain HTTP works on loopback", loads("http://127.0.0.1:8080") && loads("http://localhost:8080"))
    let refused = ["http://100.87.43.63:8080", "http://callisto.tail6e45bd.ts.net:9443", "http://192.168.1.20:8080", "http://nas.local:8080", "http://example.com"].filter(loads)
    check("legacy plain HTTP is refused for Tailscale, private and public hosts", refused.isEmpty, refused.joined(separator: " "))
    check("legacy HTTPS to a Tailscale host still loads", loads("https://callisto.tail6e45bd.ts.net:9443"))
    try? FileManager.default.removeItem(at: dir)
    if let saved { setenv("SANGUINE_SERVER_CONFIG", saved, 1) }
} catch { check("legacy HTTP checks ran", false, "\(error)") }

// Spread: two facing pages, deliberate turns, resize around the left page.
let e2 = try DeskEngine(executable: desk, epub: store.fileURL(digest), fontPrefix: fonts)
let sp = Spread(engine: e2)
try sp.open(s600, progress: "", twoUp: true)
check("spread opens two pages", sp.left?.progress == first.progress && sp.right?.progress == p2.progress)
var turns = 0
var seen = Set<String>()
while try sp.next() { turns += 1; seen.insert(sp.left!.progress); if turns > 400 { break } }
let movedPastEnd = try sp.next()
check("spread reaches the end and stops", turns > 0 && turns < 400 && !movedPastEnd, "\(turns) turns")
var backs = 0
while try sp.back() { backs += 1; if backs > 400 { break } }
check("spread returns to the first page", sp.left?.progress == first.progress, "\(backs) turns back")
try sp.next()
let leftBefore = sp.left!.progress
try sp.resize(PageSettings(width: 500, height: 700, size: 26, margin: 30), twoUp: false)
check("single-page resize anchors the left page", sp.right == nil && sp.left!.width == 500 && sp.left!.spine == spineOf(leftBefore))
e2.close()

// Reflow keeps the exact left position. A chosen point inside the top line, such as a resumed or synced position,
// must survive the right-page lookahead, a left-page lookup, a resize and a cancelled preview. The control is one
// open and one resize in a fresh process, which the protocol promises keeps the point.
do {
    let wide = PageSettings(width: 520, height: 720, size: 20, margin: 36)
    let narrow = PageSettings(width: 350, height: 473, size: 20, margin: 28)
    let probe = try DeskEngine(executable: desk, epub: store.fileURL(digest), fontPrefix: fonts)
    var page = try probe.open(wide, progress: "")
    var target: String?
    for _ in 0..<12 {
        // A cell on the top line that does not start it: the open places its line at the top.
        let top = page.cells.filter { $0.row == page.cells.first?.row }
        if let pt = Position.parse(page.progress), !pt.hash.isEmpty,
           let c = top.first(where: { $0.start >= pt.offset + 8 }) {
            target = Position.make(spine: pt.spine, offset: c.start, hash: pt.hash)
            break
        }
        page = try probe.next()
    }
    probe.close()
    guard let target else { throw EngineError.malformed("no page with a top line to anchor inside") }
    let control = try DeskEngine(executable: desk, epub: store.fileURL(digest), fontPrefix: fonts)
    let opened = try control.open(wide, progress: target)
    let lookahead = try control.next()
    _ = try control.open(wide, progress: target)
    let ref = try control.resize(narrow)
    control.close()

    let e6 = try DeskEngine(executable: desk, epub: store.fileURL(digest), fontPrefix: fonts)
    let anchored = Spread(engine: e6)
    try anchored.open(wide, progress: target, twoUp: true)
    check("spread keeps a point inside the top line", anchored.left?.progress == target && anchored.right?.progress == lookahead.progress,
          "\(target.split(separator: ":")[3]) → \(anchored.left.map { $0.progress.split(separator: ":")[3] } ?? "-")")
    _ = try anchored.quote(start: Position.parse(target)!.offset, end: Position.parse(target)!.offset + 1, onRight: false)
    _ = try anchored.note(x: 1, y: 1, onRight: false)
    _ = try anchored.note(x: 1, y: 1, onRight: true)
    check("lookups on either page keep both pages", anchored.left?.progress == target && anchored.left?.pixels == opened.pixels
          && anchored.right?.pixels == lookahead.pixels)
    try anchored.resize(narrow, twoUp: false)
    check("spread resize keeps the exact left point", anchored.left?.progress == target && anchored.left?.pixels == ref.pixels,
          "left \(anchored.left?.progress.split(separator: ":")[3] ?? "-"), control \(ref.progress.split(separator: ":")[3])")
    try anchored.resize(wide, twoUp: true)
    check("cancelled preview restores both pages", anchored.left?.progress == target && anchored.left?.pixels == opened.pixels
          && anchored.right?.progress == lookahead.progress && anchored.right?.pixels == lookahead.pixels)
    check("next after a lookup turns from the right page", try anchored.next() && anchored.left?.progress != lookahead.progress
          && anchored.left?.progress != target)
    e6.close()
} catch { check("spread anchor checks ran", false, "\(error)") }

// Restart: a saved position reopens the same page in a fresh process.
let e3 = try DeskEngine(executable: desk, epub: store.fileURL(digest), fontPrefix: fonts)
_ = try e3.open(s600, progress: "")
_ = try e3.next(); let saved = try e3.next()
e3.close()
var r = store.record(digest)!
r.progress = saved.progress; r.percentage = saved.percentage
store.update(r)
let store2 = try LibraryStore(root: URL(fileURLWithPath: home))
let restored = store2.record(digest)!.progress!
_ = try store2.verify(digest)
let e4 = try DeskEngine(executable: desk, epub: store2.fileURL(digest), fontPrefix: fonts)
let resumed = try e4.open(s600, progress: restored)
check("restart resumes the same page", resumed.progress == saved.progress && hash(resumed.pixels) == hash(saved.pixels), restored)
e4.close()

func spineOf(_ p: String) -> Int { Int(p.split(separator: ":")[2]) ?? -1 }

// Search and return, with the engine's `search` request. `--search Q` names a phrase the book repeats,
// `--overlap Q` one whose copies overlap, `--miss Q` one the book lacks.
func flag(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}
func folded(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
func shows(_ p: EnginePage, _ offset: Int) -> Bool { p.cells.contains { $0.start <= offset && offset < $0.end } }
func ordered(_ hs: [SearchHit]) -> Bool { zip(hs, hs.dropFirst()).allSatisfy { ($0.spine, $0.start) < ($1.spine, $1.start) } }

if let q = flag("--search") {
    let es = try DeskEngine(executable: desk, epub: store.fileURL(digest), fontPrefix: fonts)
    _ = try es.open(s600, progress: "")
    _ = try es.next()
    let origin = try es.next()
    var requests = 0
    let found = try BookSearch.collect { requests += 1; return try es.search(q, limit: $1, cursor: $0) }
    let hs = found.hits
    check("search lists each copy of a repeated phrase", hs.count >= 2, "\(hs.count)\(found.more ? "+" : "") hits in \(requests) requests for \"\(q)\"")
    check("copies are distinct ranges in reading order", ordered(hs) && Set(hs.map(\.id)).count == hs.count)
    check("each hit's bytes are its quote", hs.allSatisfy { $0.end - $0.start == $0.quote.utf8.count && folded($0.quote) == folded(q) })
    let still = try es.resize(s600)
    check("searching moves nothing", still.progress == origin.progress && hash(still.pixels) == hash(origin.pixels))
    // Open the second copy, not the first: the page must show that copy's bytes.
    let pick = hs[1]
    let opened = try es.open(s600, progress: pick.target)
    let at = Position.parse(pick.target)!.offset
    check("opening the second copy shows its own bytes", opened.progress == pick.target && opened.spine == pick.spine && shows(opened, at) && at >= pick.start && at < pick.end,
          "\(pick.spine):\(pick.start)-\(pick.end) vs first \(hs[0].spine):\(hs[0].start)")
    if hs[0].spine == pick.spine, hs[0].start != pick.start {
        check("the first copy is a different place", hs[0].progress != pick.progress)
    }
    // Further turns, then a resize and a type change: the return point is the original passage, not a page.
    _ = try es.next(); _ = try es.next()
    let narrow = PageSettings(width: 420, height: 620, size: 30, margin: 24)
    _ = try es.resize(narrow)
    let off = Position.parse(origin.progress)!.offset
    let back = try es.open(narrow, progress: origin.progress)
    check("return after turns and a resize shows the original passage", back.progress == origin.progress && shows(back, off) && back.width == 420)
    let same = try es.open(s600, progress: origin.progress)
    check("return at the original settings is the original page", hash(same.pixels) == hash(origin.pixels))
    // A restart is a new engine process with only the saved string.
    es.close()
    let er = try DeskEngine(executable: desk, epub: store.fileURL(digest), fontPrefix: fonts)
    let restarted = try er.open(PageSettings(width: 520, height: 700, size: 22, margin: 30), progress: pick.target)
    check("a saved result reopens after a restart at another size", restarted.progress == pick.target && shows(restarted, at))
    er.close()
}
if let q = flag("--overlap") {
    let eo = try DeskEngine(executable: desk, epub: store.fileURL(digest), fontPrefix: fonts)
    _ = try eo.open(s600, progress: "")
    let hs = try BookSearch.collect { try eo.search(q, limit: $1, cursor: $0) }.hits
    let overlaps = zip(hs, hs.dropFirst()).filter { $0.spine == $1.spine && $1.start < $0.end }
    check("overlapping copies are separate hits", !overlaps.isEmpty, overlaps.first.map { "\($0.0.start)-\($0.0.end) and \($0.1.start)-\($0.1.end)" } ?? "none")
    if let o = overlaps.first {
        let (a, b) = o
        let pa = try eo.open(s600, progress: a.target), pb = try eo.open(s600, progress: b.target)
        check("both overlapping copies open", shows(pa, Position.parse(a.target)!.offset) && shows(pb, Position.parse(b.target)!.offset))
    }
    eo.close()
}
if let q = flag("--accent") {
    // Accents are ignored unless exact: an unaccented query finds the accented spelling and keeps its bytes.
    let ea = try DeskEngine(executable: desk, epub: store.fileURL(digest), fontPrefix: fonts)
    _ = try ea.open(s600, progress: "")
    let r = try BookSearch.collect { try ea.search(q, limit: $1, cursor: $0) }
    let accented = r.hits.filter { $0.quote != q && folded($0.quote) == folded(q) }
    check("an unaccented query finds accented copies", !accented.isEmpty && r.hits.allSatisfy { folded($0.quote) == folded(q) },
          "\(r.hits.count)\(r.more ? "+" : "") hits, first \"\(accented.first?.quote ?? "-")\"")
    if let h = accented.first {
        let p = try ea.open(s600, progress: h.target)
        check("an accented copy opens at its bytes", shows(p, Position.parse(h.target)!.offset) && h.end - h.start == h.quote.utf8.count)
    }
    let exact = try ea.search(q, exact: true)
    check("exact search keeps the accent spelling", exact.hits.allSatisfy { $0.quote == q }, "\(exact.hits.count) exact hits")
    ea.close()
}
if let q = flag("--lead") {
    // A match that starts with a space: where a line break swallows it, only openProgress opens.
    let el = try DeskEngine(executable: desk, epub: store.fileURL(digest), fontPrefix: fonts)
    _ = try el.open(s600, progress: "")
    let hs = try BookSearch.collect { try el.search(q, limit: $1, cursor: $0) }.hits
    var needed: SearchHit?
    var tried = 0
    for h in hs where h.openProgress != nil && h.openProgress != h.progress {
        tried += 1
        if (try? el.open(s600, progress: h.progress)) == nil { needed = h; break }
    }
    check("some hit opens only through openProgress", needed != nil, "\(tried) hits with a different openProgress tried")
    if let h = needed {
        let p = try el.open(s600, progress: h.target)
        let at = Position.parse(h.target)!.offset
        check("openProgress opens the hit's first visible character", shows(p, at) && at > h.start && at < h.end, "\(h.spine):\(h.start)-\(h.end) opens at \(at)")
    }
    el.close()
}
if let q = flag("--skipped") {
    // A book with a chapter over the engine's limit: coverage is partial, and later hits are still found.
    let ek = try DeskEngine(executable: desk, epub: store.fileURL(digest), fontPrefix: fonts)
    _ = try ek.open(s600, progress: "")
    let r = try BookSearch.collect { try ek.search(q, limit: $1, cursor: $0) }
    let last = r.skipped.max() ?? Int.max
    let later = r.hits.first { $0.spine > last }
    check("a skipped chapter is reported and the search goes past it", !r.skipped.isEmpty && !r.complete && later != nil,
          "skipped \(r.skipped), hits \(r.hits.map { "\($0.spine):\($0.start)" })")
    if let h = later {
        let p = try ek.open(s600, progress: h.target)
        check("a hit after the skipped chapter opens", shows(p, Position.parse(h.target)!.offset))
    }
    ek.close()
}
if flag("--headings") != nil {
    // Every contents heading, located with the real engine. `--headings x --expect …` then checks chosen points.
    let eh = try DeskEngine(executable: desk, epub: store.fileURL(digest), fontPrefix: fonts)
    _ = try eh.open(s600, progress: "")
    let items = try eh.contents()
    var at: [Int: Position.Point] = [:]
    var refused: [String] = []
    for it in items where it.enabled && !it.fragment.isEmpty {
        do { at[it.index] = try eh.locate(spine: it.spine, fragment: it.fragment) } catch { refused.append("\(it.label)#\(it.fragment)") }
    }
    let name = { (s: Int, o: Int) in Headings.index(of: (s, o), in: items, located: at).map { items[$0].label } ?? "neutral" }
    // `--expect "S:O=Label;S:O="`: the chapter each point must show, written by hand from the book; an empty
    // label means neutral. Checked with every heading located (counts on) and with only the lookups the reader
    // makes on a direct jump to that section (counts off).
    if let spec = flag("--expect") {
        var wrong: [String] = []
        for case let pair in spec.split(separator: ";") {
            let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let so = kv[0].split(separator: ":").compactMap { Int($0) }
            guard so.count == 2 else { continue }
            let want = kv.count > 1 ? String(kv[1]) : ""
            let d = Headings.deciding(so[0], in: items)
            let lazy = at.filter { k, _ in items[k].spine == d }
            for (mode, map) in [("on", at), ("off", lazy)] {
                let got = Headings.index(of: (so[0], so[1]), in: items, located: map).map { items[$0].label } ?? ""
                if got != want { wrong.append("\(kv[0]) counts \(mode): \"\(got)\" not \"\(want)\"") }
            }
        }
        check("each point shows its expected chapter with counts on and off", wrong.isEmpty, wrong.prefix(4).joined(separator: "; "))
    }
    if let bad = items.first(where: { $0.enabled && !$0.fragment.isEmpty && at[$0.index] == nil }) {
        check("a missing fragment is refused and its section stays neutral", name(bad.spine, 0) == "neutral" && name(bad.spine, 1) == "neutral",
              "refused \(refused)")
    }
    eh.close()
}
if let q = flag("--miss") {
    let em = try DeskEngine(executable: desk, epub: store.fileURL(digest), fontPrefix: fonts)
    _ = try em.open(s600, progress: "")
    var batches: [SearchBatch] = []
    let r = try BookSearch.collect { let b = try em.search(q, limit: $1, cursor: $0); batches.append(b); return b }
    let emptyMore = batches.filter { $0.hits.isEmpty && $0.more }.count
    check("a miss follows the cursor through empty batches", r.hits.isEmpty && !r.more && r.stopped == nil && emptyMore >= 2,
          "\(batches.count) requests, \(emptyMore) empty with more")
    em.close()
}
// Paging rules with scripted batches (a stand-in for the engine, not engine output).
let fakeHit = SearchHit(spine: 2, start: 5, end: 9, progress: "p", endProgress: "e", before: "", quote: "abcd", after: "")
var script: [SearchBatch] = [SearchBatch(hits: [], more: true, cursor: "1:0"), SearchBatch(hits: [], more: true, cursor: "3:0", skipped: [2]),
                             SearchBatch(hits: [fakeHit], more: false, cursor: "", skipped: [2, 7])]
let paged = try BookSearch.collect { _, _ in script.removeFirst() }
check("paging continues through empty batches and gathers skipped entries", paged.hits.count == 1 && paged.skipped == [2, 7] && !paged.complete)
var asked = 0
let stuck = try BookSearch.collect { _, _ in asked += 1; return SearchBatch(hits: [], more: true, cursor: "4:0") }
check("a repeated cursor stops the search as incomplete", asked == 2 && stuck.stopped != nil && !stuck.complete, "\(asked) requests")
var asks: [Int] = []
var early: [Int] = []
var feed: [SearchBatch] = [SearchBatch(hits: [fakeHit], more: true, cursor: "2:9"), SearchBatch(hits: [], more: true, cursor: "5:0"),
                           SearchBatch(hits: [fakeHit], more: false, cursor: "")]
let streamed = try BookSearch.collect(first: 12, { _, n in asks.append(n); return feed.removeFirst() }, progress: { early.append($0.hits.count) })
check("the first request asks for few hits and rows arrive before the search ends", asks == [12, 59, 59] && early == [1] && streamed.hits.count == 2,
      "asked \(asks), early \(early)")
let heads = [ContentsItem(index: 0, label: "Book", depth: 0, spine: 1, fragment: ""), ContentsItem(index: 1, label: "Ch 2", depth: 1, spine: 1, fragment: "c2")]
let at0 = Headings.index(of: (1, 500), in: heads, located: [0: Position.Point(spine: 1, offset: 0, hash: ""), 1: Position.Point(spine: 1, offset: 900, hash: "")])
check("a located heading after the point is not named", at0 == 0)
let tied = [ContentsItem(index: 0, label: "Part One", depth: 0, spine: 1, fragment: "late"), ContentsItem(index: 1, label: "Introduction", depth: 1, spine: 1, fragment: "late")]
let tiedAt = [0: Position.Point(spine: 1, offset: 40, hash: ""), 1: Position.Point(spine: 1, offset: 40, hash: "")]
check("of headings at one place, the later in contents order names it", Headings.index(of: (1, 40), in: tied, located: tiedAt) == 1)
check("an unlocated heading among several names nothing in its file or after it", Headings.index(of: (1, 500), in: heads, located: [:]) == nil
      && Headings.index(of: (2, 5), in: heads, located: [:]) == nil
      && Headings.index(of: (2, 5), in: heads, located: [1: Position.Point(spine: 1, offset: 900, hash: "")]) == 1)
let lone = [ContentsItem(index: 0, label: "One", depth: 0, spine: 1, fragment: "c1"), ContentsItem(index: 1, label: "Two", depth: 0, spine: 2, fragment: "c2")]
let loneAt = [0: Position.Point(spine: 1, offset: 0, hash: ""), 1: Position.Point(spine: 2, offset: 300, hash: "")]
check("a preamble before a section's only heading is neutral", Headings.index(of: (2, 40), in: lone, located: loneAt) == nil
      && Headings.index(of: (2, 300), in: lone, located: loneAt) == 1 && Headings.index(of: (2, 900), in: lone, located: loneAt) == 1)
check("an unresolved lone heading is neutral", Headings.index(of: (2, 400), in: lone, located: [0: loneAt[0]!]) == nil)
check("a section without headings keeps the previous chapter", Headings.index(of: (3, 10), in: lone, located: loneAt) == 1)
let skippedSection = [ContentsItem(index: 0, label: "Four", depth: 0, spine: 4, fragment: "c4"), ContentsItem(index: 1, label: "Five A", depth: 0, spine: 5, fragment: "a"),
                      ContentsItem(index: 2, label: "Five B", depth: 0, spine: 5, fragment: "b")]
let fourAndFiveA = [0: Position.Point(spine: 4, offset: 20, hash: ""), 1: Position.Point(spine: 5, offset: 900, hash: "")]
check("an unresolved heading in the nearest earlier section leaves a later section neutral",
      Headings.index(of: (6, 10), in: skippedSection, located: fourAndFiveA) == nil)
var allFive = fourAndFiveA
allFive[2] = Position.Point(spine: 5, offset: 1400, hash: "")
check("once that section is placed, its last heading names the later section", Headings.index(of: (6, 10), in: skippedSection, located: allFive) == 2)
let ctx = BookSearch.context(before: "end.\nthe old man ", after: " went on and on\nnext", atStart: false)
check("search context keeps the match's paragraph and its spaces", ctx.0 == "the old man " && ctx.1 == " went on and on", "\(ctx)")
let cut = BookSearch.context(before: "ading of the ", after: " sea and the whale", atStart: false)
check("search context cuts partial words", cut.0 == "…of the " && cut.1 == " sea and the…", "\(cut)")
check("a query is cut at 200 Unicode scalars", BookSearch.query(String(repeating: "é", count: 300))?.unicodeScalars.count == 200
      && BookSearch.query(" a ") == nil)

// Hostile metadata is cleaned before display.
check("metadata cleaning strips controls and overrides", EPUBMetadata.clean("A\u{202E}b\u{0007}c\n\n  d") == "Abc d")
check("metadata cleaning caps length", EPUBMetadata.clean(String(repeating: "x", count: 5000)).count == 200)

if args.contains("--pages") { try pageChecks(desk: desk, fonts: fonts, epub: store.fileURL(digest), home: home) }

if withServer {
    let sema = DispatchSemaphore(value: 0)
    Task {
        defer { sema.signal() }
        do {
            guard let config = try ServerConfig.load(root: store.root) else { check("server configured", false); return }
            let client = SyncClient(config: config, root: store.root)
            try await client.refreshCatalog()
            let books = client.snapshot().books.values.sorted { $0.id < $1.id }
            check("server lists books", !books.isEmpty, books.map { $0.title }.joined(separator: " | "))
            try await client.pull()
            check("change log pulled to a cursor", client.snapshot().cursor != nil)
            guard let book = books.first(where: { $0.digest == digest }) ?? books.first else { return }
            let tmp = try await client.download(book, into: store.root)
            let admitted = try store.admit(tmp, expected: book.digest, serverID: book.id, title: book.title, author: book.authors)
            try? FileManager.default.removeItem(at: tmp)
            check("download admitted only with the server digest", admitted.digest == book.digest)
            try await collectionChecks(client, book)
            // Choose a position and push it; the receipt confirms it.
            let e5 = try DeskEngine(executable: desk, epub: store.fileURL(book.digest), fontPrefix: fonts)
            _ = try e5.open(s600, progress: "")
            let chosen = try e5.next()
            e5.close()
            try client.choose(book, progress: chosen.progress, percentage: chosen.percentage)
            try await client.push()
            let head = client.snapshot().heads[book.progressID]
            check("pushed choice is confirmed", head?.progress == chosen.progress && client.snapshot().inflight.isEmpty, "revision \(head?.revision ?? -1)")
            // Exact retry of the same operation returns the same receipt and writes nothing.
            // Then a stale choice (old base revision) must come back for review, not overwrite.
            var s = client.snapshot()
            let staleID = UUID().uuidString.lowercased()
            let stale = PendingOperation(operationID: staleID, progress: first.progress, percentage: 0,
                                         baseRevision: 0, body: try JSONSerialization.data(withJSONObject: [
                                            "operationID": staleID, "deviceID": s.deviceID, "entityID": book.progressID,
                                            "baseRevision": 0, "kind": "progress", "action": "upsert", "edition": book.edition,
                                            "patch": ["percentage": 0, "progress": first.progress]], options: [.sortedKeys]))
            if (head?.revision ?? 0) > 0 {
                try client.mutateForCheck { $0.inflight[book.progressID] = stale }
                let later = Position.make(spine: 1, offset: 60, hash: String(repeating: "a", count: 64))
                try client.choose(book, progress: later, percentage: 0.6)
                try await client.push()
                s = SyncClient(config: config, root: store.root).snapshot()
                check("review offers the newest turn, not the stale request", s.conflicts[book.progressID]?.mine == later
                      && s.conflicts[book.progressID]?.theirs == chosen.progress && s.inflight.isEmpty && s.queued.isEmpty)
                try client.resolve(book, keepMine: false)
                try await client.pull()
                check("resolving keeps the confirmed position", client.snapshot().heads[book.progressID]?.progress == chosen.progress && client.snapshot().conflicts.isEmpty)
            }
            try await annotationChecks(client, book)
            try await busyChecks(book)
        } catch {
            check("server round trip", false, "\(error)")
        }
    }
    sema.wait()
}

/// Server collections are cached with the catalog. Browsing a saved copy needs no requests.
func collectionChecks(_ client: SyncClient, _ book: ServerBook) async throws {
    let books = client.snapshot().books
    let name = "Sea \(UUID().uuidString)"
    if client.collectionsRequireUpdate {
        do {
            try await client.createCollection(name: name)
            check("legacy server refuses collection edits", false)
        } catch SyncError.collectionUpdateRequired {
            check("legacy server allows only browsing collections", !client.collectionsEditable && client.snapshot().books == books)
        }
        return
    }
    let created = try await client.createCollection(name: name)
    check("create an empty collection", created.name == name && created.books.isEmpty && client.snapshot().collections.contains(created))
    let added = try await client.setMembership(collectionID: created.id, bookID: book.id, member: true)
    let retry = try await client.setMembership(collectionID: created.id, bookID: book.id, member: true)
    check("adding twice keeps one member and one revision", added.books == [book.id] && retry == added)
    let saved = client.snapshot()
    do {
        try await client.createCollection(name: name.uppercased())
        check("duplicate collection refused", false)
    } catch SyncError.http(409, _) {
        check("refused edit keeps the catalog", client.snapshot() == saved)
    }
    let offline = SyncClient(config: client.config, root: store.root)
    let reopened = offline.snapshot()
    check("offline cache alone grants no collection edits", !offline.collectionsEditable)
    let local = try LibraryStore(root: store.root)
    check("reopen cached membership and one verified copy without fetching", reopened.collections.contains(added)
          && reopened.books == books && local.books.filter { $0.digest == book.digest }.count == 1
          && (try? local.verify(book.digest)) != nil)

    let otherRoot = store.root.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: otherRoot, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: otherRoot) }
    let other = SyncClient(config: client.config, root: otherRoot)
    try await other.refreshCatalog()
    check("another Mac sees the member", other.snapshot().collections.contains(added))
    let removed = try await other.setMembership(collectionID: created.id, bookID: book.id, member: false)
    try await client.refreshCatalog()
    check("refresh removes membership without removing the book", removed.books.isEmpty
          && client.snapshot().collections.filter { $0.id == created.id } == [removed] && client.snapshot().books == books)

    // Block only this disposable client's state file. No remote cursor can advance until the queue is safe.
    let fm = FileManager.default
    let backup = otherRoot.appendingPathComponent("prior")
    try fm.moveItem(at: other.statePath, to: backup)
    try fm.createDirectory(at: other.statePath, withIntermediateDirectories: false)
    let mark = UUID().uuidString.lowercased()
    do { try other.choose(book, progress: first.progress, percentage: 0.4); check("turn save failure reported", false) }
    catch is CocoaError {}
    do { try other.queueAnnotation(id: mark, edition: book.edition, action: "upsert", patch: ["quote": "test"]); check("mark save failure reported", false) }
    catch is CocoaError {}
    do { try await other.pull(); check("cursor save failure reported", false) } catch is CocoaError {}
    check("failed save keeps both intents but not the new cursor", other.snapshot().cursor == nil
          && other.snapshot().queued[book.progressID]?.progress == first.progress && other.snapshot().annQueued[mark] != nil)
    try fm.removeItem(at: other.statePath)
    try fm.moveItem(at: backup, to: other.statePath)
    let afterQuit = SyncClient(config: client.config, root: otherRoot)
    check("quitting before another save preserves the turn and mark", afterQuit.snapshot().queued[book.progressID]?.progress == first.progress
          && afterQuit.snapshot().annQueued[mark] != nil && afterQuit.snapshot().cursor == nil)
    try await afterQuit.refreshCatalog()
    let recovered = SyncClient(config: client.config, root: otherRoot).snapshot()
    check("next successful save persists both intents", recovered.queued[book.progressID]?.progress == first.progress
          && recovered.annQueued[mark] != nil)

    // Model the old file: a linked book, a cursor, an unsent turn and no connection fingerprint.
    var legacy = SyncState()
    legacy.cursor = client.snapshot().cursor
    legacy.books = books
    legacy.queued = recovered.queued
    try JSONEncoder().encode(legacy).write(to: other.statePath, options: .atomic)
    let upgrade = SyncClient(config: client.config, root: otherRoot)
    guard let record = store.record(book.digest), let linked = upgrade.bookForLocalEdit(record) else {
        check("offline upgrade retains the link for edits", false)
        return
    }
    try upgrade.choose(linked, progress: p2.progress, percentage: 0.6)
    try upgrade.queueAnnotation(id: mark, edition: linked.edition, action: "upsert", patch: ["quote": "new"])
    let restarted = SyncClient(config: client.config, root: otherRoot)
    check("unverified catalog stays hidden after offline edits", restarted.snapshot().books.isEmpty && !restarted.collectionsEditable)
    try await restarted.refreshCatalog()
    let pending = restarted.snapshot()
    check("upgrade preserves the newer turn and mark for the original library", pending.queued[book.progressID]?.progress == p2.progress
          && pending.annQueued[mark]?.edition == book.edition)
}

/// Highlight sync against the live server. Writes only to the disposable test server.
func annotationChecks(_ client: SyncClient, _ book: ServerBook) async throws {
    let hash = "704f0fb0dd187d67c6b8b2ef75a175bc9cce2fc9417d5f46d0b69998fcfbf98c"
    let hs = HighlightStore(libraryRoot: store.root)
    let h = Highlight(id: UUID().uuidString.lowercased(), start: Position.make(spine: 1, offset: 0, hash: hash),
                      end: Position.make(spine: 1, offset: 40, hash: hash), quote: "Should you ask me, whence these stories?",
                      spine: 1, color: "yellow", created: Date(), updated: Date(), extra: nil)
    check("highlight satisfies the contract", h.isValid && h.quote.utf8.count == 40)
    try hs.put(book.digest, h)
    check("highlight persists by digest", HighlightStore(libraryRoot: store.root).get(book.digest, h.id)?.sameContent(h) == true)
    let bad = Highlight(id: "x", start: h.start, end: Position.make(spine: 2, offset: 4, hash: hash), quote: "q", spine: 1,
                        color: "pink", created: Date(), updated: Date(), extra: nil)
    check("cross-chapter or unknown-color highlight refused", !bad.isValid)

    try client.queueAnnotation(id: h.id, edition: book.edition, action: "upsert", patch: h.patch)
    try await client.push()
    var s = client.snapshot()
    let rev1 = s.annBase[h.id] ?? -1
    check("highlight upsert confirmed", rev1 > 0 && s.annInflight.isEmpty && s.annQueued.isEmpty, "revision \(rev1)")
    let head = s.annotations[h.id]?.object ?? [:]
    let loc = head["locator"] as? [String: Any]
    check("server stores quote, spine, color and locator", head["quote"] as? String == h.quote && (head["spine"] as? Int) == 1
          && head["color"] as? String == "yellow" && loc?["start"] as? String == h.start && loc?["end"] as? String == h.end)

    // A lost reply: the same request again must give the same receipt and write nothing new.
    var recolored = h
    recolored.color = "green"
    try client.queueAnnotation(id: h.id, edition: book.edition, action: "upsert", patch: recolored.patch)
    try await client.push()
    let rev2 = client.snapshot().annBase[h.id] ?? -1
    check("recolor confirmed on a newer revision", rev2 > rev1, "\(rev1) → \(rev2)")

    // Another device changes the color; this Mac then sends a stale color change from revision rev2's base.
    let other = try await otherDevice(client, entity: h.id, edition: book.edition, base: rev2, patch: ["color": "blue"])
    try client.mutateForCheck { s in s.annQueued[h.id] = QueuedAnnotation(action: "upsert", edition: book.edition,
        patch: try? JSONSerialization.data(withJSONObject: ["quote": h.quote, "spine": 1, "color": "red", "locator": h.locator], options: [.sortedKeys])) }
    try await client.push()
    s = client.snapshot()
    check("stale color change kept for review, not applied", s.annConflicts[h.id] != nil, "other device revision \(other)")
    try await client.pull()
    s = client.snapshot()
    let serverColor = s.annotations[h.id]?.object["color"] as? String
    check("server still holds the other device's color", serverColor == "blue", serverColor ?? "-")
    try client.resolveAnnotation(id: h.id, keepMine: false)
    let changed = try client.drainAnnotationChanges()
    check("choosing the other version marks it for the app", changed.contains(h.id) && client.snapshot().annConflicts.isEmpty)

    // Exact retry with the same operation ID returns the original receipt.
    let opID = UUID().uuidString.lowercased()
    let body = try JSONSerialization.data(withJSONObject: ["operationID": opID, "deviceID": s.deviceID, "entityID": h.id,
        "baseRevision": s.annotations[h.id]?.revision ?? 0, "kind": "annotation", "action": "upsert", "edition": book.edition,
        "patch": ["color": "purple"]], options: [.sortedKeys])
    try client.mutateForCheck { $0.annInflight[h.id] = PendingAnnotation(operationID: opID, action: "upsert", edition: book.edition, patch: nil, body: body) }
    try await client.push()
    let first = client.snapshot().annBase[h.id]
    try client.mutateForCheck { $0.annInflight[h.id] = PendingAnnotation(operationID: opID, action: "upsert", edition: book.edition, patch: nil, body: body) }
    try await client.push()
    check("retry of a sent change reuses its receipt", client.snapshot().annBase[h.id] == first && first != nil, "\(first ?? -1)")

    // A Calibre-style annotation from elsewhere is listed but never changed.
    let foreignID = UUID().uuidString.lowercased()
    _ = try await otherDevice(client, entity: foreignID, edition: book.edition, base: 0,
                              patch: ["quote": "Foreign quote", "spine": 1, "color": "yellow", "locator": ["cfi": "epubcfi(/6/4!/4/2)"]])
    try await client.pull()
    s = client.snapshot()
    check("foreign annotation is not a Sanguine highlight", s.annotations[foreignID] != nil
          && Highlight.fromServer(id: foreignID, data: s.annotations[foreignID]!.object) == nil)
    check("nothing queued for the foreign annotation", s.annQueued[foreignID] == nil && s.annInflight[foreignID] == nil)

    // Delete.
    try client.queueAnnotation(id: h.id, edition: book.edition, action: "delete", patch: nil)
    try await client.push()
    try await client.pull()
    check("delete reaches the server", client.snapshot().annotations[h.id]?.deleted == true)
    // A never-synced highlight deleted locally sends nothing.
    let local = UUID().uuidString.lowercased()
    try client.queueAnnotation(id: local, edition: book.edition, action: "upsert", patch: h.patch)
    try client.queueAnnotation(id: local, edition: book.edition, action: "delete", patch: nil)
    check("unsent highlight deleted locally sends nothing", client.snapshot().annQueued[local] == nil)

    let h2 = Highlight(id: UUID().uuidString.lowercased(), start: h.start, end: h.end, quote: h.quote, spine: 1, color: "yellow",
                       created: Date(), updated: Date(), extra: nil)
    func full(_ color: String) -> [String: Any] { var p = h2.patch; p["color"] = color; return p }
    // The newest local intent survives a review: an edit made while a stale write is in flight, or while it waits for review.
    func plantStale(_ id: String, color: String, base: Int, send: Bool) async throws -> String {
        let op = UUID().uuidString.lowercased()
        let body = try JSONSerialization.data(withJSONObject: ["operationID": op, "deviceID": client.snapshot().deviceID, "entityID": id,
            "baseRevision": base, "kind": "annotation", "action": "upsert", "edition": book.edition, "patch": full(color)], options: [.sortedKeys])
        try client.mutateForCheck { $0.annInflight[id] = PendingAnnotation(operationID: op, action: "upsert", edition: book.edition,
            patch: try? JSONSerialization.data(withJSONObject: full(color), options: [.sortedKeys]), body: body) }
        if send { _ = try await client.request("POST", "v1/operations", body: body) }  // sent, reply lost
        return op
    }
    func serverHead(_ id: String) async throws -> AnnotationHead? { try await client.pull(); return client.snapshot().annotations[id] }
    func conflictColor(_ id: String) -> String? {
        client.snapshot().annConflicts[id]?.patch.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["color"] as? String
    }
    try client.queueAnnotation(id: h2.id, edition: book.edition, action: "upsert", patch: h2.patch)
    try await client.push()
    var cur = try await serverHead(h2.id)?.revision ?? 0
    _ = try await otherDevice(client, entity: h2.id, edition: book.edition, base: cur, patch: ["color": "blue"])
    _ = try await plantStale(h2.id, color: "red", base: cur, send: false)
    try client.queueAnnotation(id: h2.id, edition: book.edition, action: "upsert", patch: full("green"))
    try await client.push()
    check("edit made while a stale write was in flight is the one under review", conflictColor(h2.id) == "green"
          && client.snapshot().annQueued[h2.id] == nil, conflictColor(h2.id) ?? "-")
    try client.queueAnnotation(id: h2.id, edition: book.edition, action: "upsert", patch: full("purple"))
    try await client.push()
    let stillBlue = try await serverHead(h2.id)?.object["color"] as? String
    check("edit made during review replaces the reviewed version and sends nothing", conflictColor(h2.id) == "purple"
          && client.snapshot().annQueued[h2.id] == nil && stillBlue == "blue", stillBlue ?? "-")
    try client.resolveAnnotation(id: h2.id, keepMine: true)
    try await client.push()
    let kept = try await serverHead(h2.id)?.object["color"] as? String
    check("keeping this Mac's sends the newest edit", kept == "purple", kept ?? "-")

    // Lost reply found on replay, with a later edit queued meanwhile.
    cur = try await serverHead(h2.id)?.revision ?? 0
    _ = try await otherDevice(client, entity: h2.id, edition: book.edition, base: cur, patch: ["color": "blue"])
    _ = try await plantStale(h2.id, color: "red", base: cur, send: true)
    try client.queueAnnotation(id: h2.id, edition: book.edition, action: "upsert", patch: full("yellow"))
    try await client.pull()
    let replayed = client.snapshot()
    check("replayed review keeps the later edit", conflictColor(h2.id) == "yellow" && replayed.annInflight[h2.id] == nil
          && replayed.annQueued[h2.id] == nil, conflictColor(h2.id) ?? "-")

    // Delete during review, then keep this Mac's: the delete wins, not the older color.
    try client.queueAnnotation(id: h2.id, edition: book.edition, action: "delete", patch: nil)
    check("delete during review becomes the reviewed version", client.snapshot().annConflicts[h2.id]?.action == "delete")
    try client.resolveAnnotation(id: h2.id, keepMine: true)
    try await client.push()
    let gone = try await serverHead(h2.id)?.deleted
    check("keeping this Mac's after a delete deletes on the server", gone == true)
}

/// A busy server (SANGUINE_CHECK_BUSY_URL answers every request with 503 or 429): sent requests keep their operation IDs.
func busyChecks(_ book: ServerBook) async throws {
    guard let url = ProcessInfo.processInfo.environment["SANGUINE_CHECK_BUSY_URL"] else { return }
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("sanguine-busy-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let tokenPath = dir.appendingPathComponent("token").path
    FileManager.default.createFile(atPath: tokenPath, contents: Data("busy-test".utf8), attributes: [.posixPermissions: 0o600])
    try JSONSerialization.data(withJSONObject: ["url": url, "tokenFile": tokenPath]).write(to: dir.appendingPathComponent("server.json"))
    let saved = ProcessInfo.processInfo.environment["SANGUINE_SERVER_CONFIG"]
    unsetenv("SANGUINE_SERVER_CONFIG")
    defer { if let saved { setenv("SANGUINE_SERVER_CONFIG", saved, 1) } }
    guard let config = try ServerConfig.load(root: dir) else { check("busy server configured", false); return }
    let busy = SyncClient(config: config, root: dir)
    try busy.mutateForCheck { $0.books[book.id] = book; $0.annBase["busy"] = 1 }

    try busy.queueAnnotation(id: "busy", edition: book.edition, action: "upsert", patch: ["color": "red"])
    var codes: [String] = []
    for _ in 0..<2 { do { try await busy.push() } catch { codes.append("\(error)") } }
    let a1 = busy.snapshot().annInflight["busy"]
    check("annotation request kept across 503 and 429", a1 != nil && codes.count == 2 && codes.allSatisfy { $0.hasPrefix("Offline") }, codes.joined(separator: "; "))
    try busy.mutateForCheck { $0.annInflight = [:] }

    try busy.choose(book, progress: Position.make(spine: 1, offset: 0, hash: String(repeating: "a", count: 64)), percentage: 0.1)
    do { try await busy.push() } catch {}
    let p1 = busy.snapshot().inflight[book.progressID]?.operationID
    do { try await busy.push() } catch {}
    let p2 = busy.snapshot().inflight[book.progressID]?.operationID
    check("progress request keeps its operation ID across busy replies", p1 != nil && p1 == p2)
}

/// A second client: one annotation operation with its own device ID. Returns the receipt revision.
func otherDevice(_ client: SyncClient, entity: String, edition: String, base: Int, patch: [String: Any]) async throws -> Int {
    let body = try JSONSerialization.data(withJSONObject: ["operationID": UUID().uuidString.lowercased(), "deviceID": "europa-test-client",
        "entityID": entity, "baseRevision": base, "kind": "annotation", "action": "upsert", "edition": edition, "patch": patch], options: [.sortedKeys])
    let (code, data) = try await client.request("POST", "v1/operations", body: body)
    guard code == 200 || code == 201, let r = try JSONSerialization.jsonObject(with: data) as? [String: Any], let rev = r["revision"] as? Int else {
        throw SyncError.http(code, SyncClient.message(data))
    }
    return rev
}

print(failures == 0 ? "ALL PASS" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
