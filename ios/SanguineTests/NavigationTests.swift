import ImageIO
import SwiftUI
import XCTest
@testable import Sanguine

/// Search, Contents and Return with the real engine and real EPUBs at iPhone size. No test doubles.
@MainActor
final class NavigationTests: XCTestCase {
    private var saves: [String] = []
    private var fonts: String { Bundle.main.resourceURL!.appendingPathComponent("fonts/Literata").path }

    private func copy(_ name: String) throws -> (digest: String, url: URL) {
        let src = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "epub"), "\(name).epub is bundled")
        return (try LibraryStore.sha256(src), src)
    }

    private func reader(_ name: String, saved: String? = nil) throws -> (ReaderModel, SearchSession) {
        let book = try copy(name)
        let session = EngineSession.book(digest: book.digest, file: book.url, fontPrefix: fonts)
        let model = ReaderModel(digest: book.digest, title: name, saved: saved, session: session) { [unowned self] p, _ in saves.append(p) }
        return (model, SearchSession.book(digest: book.digest, file: book.url, fontPrefix: fonts))
    }

    /// Waits for a condition with a longer limit than `until`, for whole-book searches.
    private func wait(_ seconds: Double = 30, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > deadline { XCTFail("timed out", file: file, line: line); throw CancellationError() }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    /// The finished outcome of one search, and seconds until its first delivery and its end.
    private func search(_ s: SearchSession, _ query: String) async throws -> (SearchOutcome, first: Double, total: Double) {
        var last: SearchOutcome?
        var first: Double?
        let t0 = Date()
        s.run(query) { o in
            if first == nil { first = Date().timeIntervalSince(t0) }
            last = o
        }
        try await wait(60) { last?.searching == false }
        return (last!, first!, Date().timeIntervalSince(t0))
    }

    private func open(_ model: ReaderModel, _ s: PageSettings = EngineResumeTests.phone) async throws {
        model.layout(s)
        try await wait { model.page != nil }
    }

    private func turn(_ model: ReaderModel, forward: Bool = true) async throws {
        let before = model.page?.progress
        model.turn(forward: forward)
        try await wait { model.page?.progress != before }
    }

    // MARK: Repeated phrase, reflow and Return

    func testRepeatedPhraseOpensTheChosenCopyAndReturnReopensThePassage() async throws {
        let (model, searcher) = try reader("moby")
        defer { searcher.close(); model.close() }
        try await open(model)
        for _ in 0..<3 { try await turn(model) }
        let left = try XCTUnwrap(model.page)
        XCTAssertEqual(saves.count, 3, "three turns saved")

        let (found, first, total) = try await search(searcher, "white whale")
        print("SEARCH moby 'white whale' cold: \(found.matches.count) matches, first delivery \(Int(first * 1000)) ms, all \(Int(total * 1000)) ms")
        XCTAssertNil(found.stopped)
        XCTAssertEqual(found.skipped, [])
        XCTAssertGreaterThanOrEqual(found.matches.count, 10, "the phrase repeats through the book")
        XCTAssertEqual(Set(found.matches.map { $0.quote.lowercased() }), ["white whale"])
        XCTAssertEqual(saves.count, 3, "searching saves nothing")
        XCTAssertEqual(model.page?.progress, left.progress, "searching moves nothing")

        // Pick a copy in a later chapter, not the first one.
        let firstCopy = found.matches[0]
        let hit = try XCTUnwrap(found.matches.first { $0.spine > firstCopy.spine + 2 })
        XCTAssertNotEqual(hit.progress, firstCopy.progress)
        model.jump(.match(hit))
        try await wait { model.page?.progress != left.progress }
        let landed = try XCTUnwrap(model.page)
        let marked = hit.range.cells(on: landed)
        XCTAssertFalse(marked.isEmpty, "the page shows the chosen copy")
        XCTAssertLessThanOrEqual(marked.map(\.start).min()!, hit.start)
        XCTAssertGreaterThanOrEqual(marked.map(\.end).max()!, hit.end)
        XCTAssertEqual(firstCopy.range.cells(on: landed), [], "the page does not show the first copy instead")
        XCTAssertEqual(model.mark, hit.range)
        XCTAssertEqual(saves.last, landed.progress, "a deliberate jump saves")
        XCTAssertEqual(saves.count, 4)
        XCTAssertEqual(model.returnPassage?.progress, left.progress, "the way back is the page left")
        let label = try XCTUnwrap(model.returnPassage?.label)
        XCTAssertFalse(label.isEmpty)
        try await wait { !model.chapter.isEmpty }
        XCTAssertTrue(hit.place.hasPrefix("CHAPTER"), hit.place)
        XCTAssertEqual(model.chapter, hit.place, "the result row names the chapter the reader lands in")
        try proof(landed, "moby-hit")
        print("JUMP to copy \(found.matches.firstIndex(of: hit)! + 1) of \(found.matches.count): \(hit.progress.prefix(24))… page \(landed.progress.prefix(24))… cells \(marked.count)")

        // Turns keep the way back and save; a reflow keeps it and saves nothing.
        try await turn(model)
        try await turn(model)
        XCTAssertEqual(saves.count, 6)
        XCTAssertEqual(model.returnPassage?.progress, left.progress, "turns keep the way back")
        model.layout(EngineResumeTests.landscape)
        try await wait { model.page?.width == EngineResumeTests.landscape.width }
        XCTAssertEqual(saves.count, 6, "a reflow saves nothing")
        XCTAssertEqual(model.returnPassage?.progress, left.progress, "a reflow keeps the way back")

        // Return reopens the exact passage in the current layout, saves it and clears the way back.
        model.returnToPassage()
        try await wait { model.returnPassage == nil }
        XCTAssertEqual(model.page?.progress, left.progress, "Return finds the same words")
        XCTAssertEqual(model.page?.width, EngineResumeTests.landscape.width, "with the current settings")
        XCTAssertEqual(saves.last, left.progress, "Return saves")
        XCTAssertEqual(saves.count, 7)
        XCTAssertNil(model.mark)
        model.layout(EngineResumeTests.phone)
        try await wait { model.page?.width == EngineResumeTests.phone.width }
        XCTAssertEqual(model.page?.pixels, left.pixels, "back in the first layout, the passage is the same page pixel for pixel")
        XCTAssertEqual(saves.count, 7)
    }

    // MARK: Contents

    func testContentsJumpSavesNamesTheChapterAndKeepsOneWayBack() async throws {
        let (model, searcher) = try reader("warpeace")
        defer { searcher.close(); model.close() }
        try await open(model)
        try await wait { !model.contents.isEmpty }
        let start = try XCTUnwrap(model.page)
        // This edition's contents are flat. CHAPTER I shares its section with BOOK ONE, so it has a real offset.
        let chapters = model.contents.filter { $0.enabled && $0.label.hasPrefix("CHAPTER") }
        XCTAssertGreaterThan(chapters.count, 10)
        let a = chapters[0], b = chapters[9]
        XCTAssertEqual(a.label, "CHAPTER I")

        model.jump(.contents(a))
        try await wait { model.page?.spine == a.spine && model.chapterIndex == a.index }
        let atA = try XCTUnwrap(model.page)
        XCTAssertTrue(model.chapter.hasSuffix(a.label), "\(model.chapter) names \(a.label)")
        XCTAssertEqual(saves, [atA.progress], "the jump saved")
        XCTAssertEqual(model.returnPassage?.progress, start.progress)
        XCTAssertNil(model.mark, "a contents jump marks nothing")

        // A second jump replaces the way back with the page it left.
        try await turn(model)
        let leftA = try XCTUnwrap(model.page)
        model.jump(.contents(b))
        try await wait { model.chapterIndex == b.index }
        XCTAssertEqual(model.returnPassage?.progress, leftA.progress, "one way back: the page before the latest jump")
        model.returnToPassage()
        try await wait { model.returnPassage == nil }
        XCTAssertEqual(model.page?.progress, leftA.progress)
        XCTAssertEqual(saves.last, leftA.progress)
        XCTAssertEqual(saves.count, 4, "jump, turn, jump and Return each saved once")
    }

    // MARK: Refusals

    func testARefusedJumpKeepsThePageTheSavedPlaceAndTheWayBack() async throws {
        let (model, searcher) = try reader("moby")
        defer { searcher.close(); model.close() }
        try await open(model)
        try await wait { !model.contents.isEmpty }
        let target = try XCTUnwrap(model.contents.filter(\.enabled).dropFirst(5).first)
        model.jump(.contents(target))
        try await wait { model.returnPassage != nil }
        let here = try XCTUnwrap(model.page)
        let back = model.returnPassage
        XCTAssertEqual(saves.count, 1)

        let p = try XCTUnwrap(Position.parse(here.progress))
        model.jump(.progress(Position.make(spine: p.spine, offset: p.offset, hash: String(repeating: "0", count: 64))))
        try await wait { model.jumpRefused != nil }
        XCTAssertEqual(model.page?.progress, here.progress)
        XCTAssertEqual(model.returnPassage, back)
        XCTAssertEqual(saves.count, 1, "a refused jump saves nothing")
        XCTAssertNil(model.problem, "a refused jump is not a reading failure")

        model.jump(.contents(ContentsItem(index: 9999, label: "Nowhere", depth: 0, spine: 9999, fragment: "")))
        try await wait { model.jumpRefused != nil }
        XCTAssertEqual(model.page?.progress, here.progress)
        XCTAssertEqual(model.returnPassage, back)
        XCTAssertEqual(saves.count, 1)

        // The engine kept its page: the next turn moves on from it.
        try await turn(model)
        XCTAssertNil(model.jumpRefused)
        XCTAssertEqual(saves.count, 2)
        let moved = try XCTUnwrap(Position.parse(model.page!.progress))
        XCTAssertTrue((moved.spine, moved.offset) > (p.spine, p.offset), "the turn went on from the kept page")
    }

    // MARK: Offline restart

    func testARestartWithoutNetworkReopensTheJumpedPlace() async throws {
        let (model, searcher) = try reader("warpeace")
        let (found, _, _) = try await search(searcher, "Natasha")
        XCTAssertFalse(found.matches.isEmpty)
        XCTAssertTrue(found.matches.contains { $0.quote == "Natásha" }, "accents are ignored by default")
        try await open(model)
        let hit = found.matches[found.matches.count / 2]
        model.jump(.match(hit))
        try await wait { model.mark != nil }
        let jumped = try XCTUnwrap(model.page)
        XCTAssertEqual(saves, [jumped.progress])
        searcher.close()
        model.close()

        // A new engine and model, as after a relaunch with no network, from the saved string only.
        let (again, searcher2) = try reader("warpeace", saved: saves.last)
        defer { searcher2.close(); again.close() }
        try await open(again)
        XCTAssertEqual(again.page?.progress, jumped.progress)
        XCTAssertEqual(again.page?.pixels, jumped.pixels, "the jumped page comes back pixel for pixel")
        XCTAssertEqual(saves.count, 1, "reopening saves nothing")
        XCTAssertNil(again.returnPassage, "the way back lasts for one reading session")
        XCTAssertFalse(hit.range.cells(on: again.page!).isEmpty, "the match is on the reopened page")
    }

    // MARK: Search beside turns

    /// Two engine handles at once: whole-book searches on the search queue while the reader turns pages.
    func testSearchRunsBesideTurnsWithoutHoldingThemUp() async throws {
        let (model, searcher) = try reader("warpeace")
        defer { searcher.close(); model.close() }
        try await open(model)
        try await wait { !model.contents.isEmpty }

        func turns(_ n: Int) async throws -> [Double] {
            var times: [Double] = []
            for _ in 0..<n {
                let t = Date()
                try await turn(model)
                times.append(Date().timeIntervalSince(t))
            }
            return times
        }
        let quiet = try await turns(15)

        // Queries with few or no matches scan the whole book: the longest searches. They run back to back
        // for as long as the reader turns.
        var outcomes: [SearchOutcome] = []
        let queries = ["Nawadaha", "zxqv", "Borodinó", "phlogiston", "Pierre wept"]
        var turning = true
        func go() {
            let q = queries[outcomes.count % queries.count]
            searcher.run(q) { o in
                guard !o.searching else { return }
                outcomes.append(o)
                if turning { go() }
            }
        }
        go()
        let busy = try await turns(40)
        turning = false
        let during = outcomes.count
        try await wait(120) { outcomes.count == during + 1 }
        print("STRESS \(outcomes.count) whole-book searches finished, \(during) of them while 40 turns ran")
        XCTAssertGreaterThanOrEqual(during, 2, "searches ran beside the turns")

        let order = saves.map { Position.parse($0)! }.map { [$0.spine, $0.offset] }
        XCTAssertEqual(order, order.sorted { $0.lexicographicallyPrecedes($1) }, "every turn moved forward in order")
        XCTAssertEqual(saves.count, 55, "only turns saved")
        XCTAssertTrue(outcomes.filter { $0.query == "zxqv" }.allSatisfy { $0.matches.isEmpty })
        XCTAssertTrue(outcomes.filter { $0.query == "Borodinó" }.allSatisfy { !$0.matches.isEmpty }, "each search found its matches")
        XCTAssertTrue(outcomes.allSatisfy { $0.stopped == nil }, "\(outcomes.compactMap(\.stopped))")
        let median = { (a: [Double]) in a.sorted()[a.count / 2] }
        print("TURNS quiet median \(Int(median(quiet) * 1000)) ms max \(Int(quiet.max()! * 1000)) ms; during search median \(Int(median(busy) * 1000)) ms max \(Int(busy.max()! * 1000)) ms")
        XCTAssertLessThan(busy.max()!, 0.5, "a search never holds up a turn")
    }

    func testANewerQueryReplacesTheOlderOne() async throws {
        let (_, searcher) = try reader("warpeace")
        defer { searcher.close() }
        var seen: [String] = []
        searcher.run("zxqv") { seen.append($0.query) }
        searcher.run("Natasha") { seen.append($0.query) }
        let (done, first, total) = try await search(searcher, "Moscow")
        print("SEARCH warpeace Moscow warm: first delivery \(Int(first * 1000)) ms, all \(Int(total * 1000)) ms, \(done.matches.count) matches more \(done.more)")
        XCTAssertEqual(seen, [], "superseded searches deliver nothing")
        XCTAssertEqual(done.matches.count, SearchRules.limit)
        XCTAssertTrue(done.more)
    }

    // MARK: Typing to rows

    /// Rapid typing into the search sheet on screen, on the longest book: time from the last edit to the first row of
    /// the right query, or to its "no matches" status. Rows for older text must never appear.
    func testTypingShowsTheRightRowsSoonAfterTheLastEdit() async throws {
        let (_, searcher) = try reader("warpeace")
        defer { searcher.close() }
        let model = SearchModel(session: searcher)
        var events: [(query: String, at: ContinuousClock.Instant, current: Bool)] = []
        let sheet = SearchSheet(model: model, pick: { _ in }, close: {}, shown: { q in
            events.append((q, .now, q == SearchRules.query(model.text)))
        })
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: sheet)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        let words = ["Natasha", "Pierre", "Borodino", "Kutuzov", "Prince Andrew", "Rostov", "Denisov", "Napoleon",
                     "zxqv", "Nawadaha", "phlogiston", "Ahab", "Pierre wept", "Sonya", "Moscow"]
        var hit: [Double] = [], miss: [Double] = []
        var cold: Double?
        for round in 0..<3 {
            for word in words {
                model.text = ""
                XCTAssertNil(model.outcome, "clearing removes the rows in the same update")
                try await Task.sleep(for: .milliseconds(40))
                var typed = ""
                var last = ContinuousClock.now
                for ch in word {
                    typed.append(ch)
                    model.text = typed
                    last = .now
                    try await Task.sleep(for: .milliseconds(40))
                }
                let q = SearchRules.query(word)!
                try await wait(10) { events.contains { $0.query == q && $0.at >= last } }
                let first = events.first { $0.query == q && $0.at >= last }!
                let ms = (first.at - last) / .milliseconds(1)
                let found = model.outcome?.matches.isEmpty == false
                if round == 0 && word == words[0] { cold = ms } else if found { hit.append(ms) } else { miss.append(ms) }
                try await wait(10) { model.outcome?.searching == false }
            }
        }
        XCTAssertTrue(events.allSatisfy(\.current), "a row appeared for older text: \(events.filter { !$0.current }.map(\.query))")

        // Rows of older text cannot be picked, even when the same match comes back for the newer text.
        model.text = "Pierre"
        try await wait { model.outcome?.searching == false && model.outcome?.query == "Pierre" }
        let old = try XCTUnwrap(model.outcome?.matches.first)
        XCTAssertTrue(model.isCurrent(old))
        model.text = "Pierr"
        XCTAssertFalse(model.isCurrent(old), "an edit retires the rows at once")
        model.text = "zxqv"
        try await wait { model.outcome?.searching == false }
        XCTAssertFalse(model.isCurrent(old))

        func stats(_ a: [Double]) -> String {
            let s = a.sorted()
            return "n=\(s.count) median \(Int(s[s.count / 2])) ms p95 \(Int(s[min(s.count - 1, Int(Double(s.count) * 0.95))])) ms max \(Int(s.last!)) ms"
        }
        print("LATENCY last edit to first row (rows, warm): \(stats(hit)); to no-matches (whole book): \(stats(miss)); cold first query \(Int(cold!)) ms")
        let all = (hit + miss).sorted()
        XCTAssertLessThan(all[Int(Double(all.count) * 0.95)], 100, "95% of edits show their rows within 100 ms")
    }

    /// Writes the engine's own page as PNG. Set SANGUINE_PROOF_DIR to keep them.
    private func proof(_ page: EnginePage, _ name: String) throws {
        guard let dir = ProcessInfo.processInfo.environment["SANGUINE_PROOF_DIR"], !dir.isEmpty, let image = page.image() else { return }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let url = URL(fileURLWithPath: dir).appendingPathComponent("\(name).png")
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }
}
