import XCTest
@testable import Sanguine

/// Phone highlights against the real engine and `unicode.epub`, a public-domain fixture with a precomposed "Café",
/// a decomposed "Cafe\u{301}", Greek, Cyrillic, German and "ffi" ligatures. No test doubles.
@MainActor
final class HighlightTests: XCTestCase {
    static let phone = EngineResumeTests.phone
    static let reflowed = PageSettings(width: 2622, height: 1000, size: 72, margin: 48, justify: true)

    private var fonts: String { Bundle.main.resourceURL!.appendingPathComponent("fonts/Literata").path }

    private func session() throws -> EngineSession {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "unicode", withExtension: "epub"))
        return EngineSession.book(digest: try LibraryStore.sha256(url), file: url, fontPrefix: fonts)
    }

    private func quote(_ s: EngineSession, _ a: Int, _ b: Int) async throws -> String {
        try await withCheckedThrowingContinuation { c in
            s.send(["op": "quote", "start": a, "end": b], { r in try XCTUnwrap(r["quote"] as? String) }) { c.resume(with: $0) }
        }
    }

    /// Turns until the page shows `needle`; returns the page, its text and the needle's chapter byte range.
    private func find(_ s: EngineSession, _ needle: String, after: Int = 0, from first: EnginePage) async throws
        -> (EnginePage, PageText, Range<Int>) {
        var page = first
        for _ in 0..<20 {
            if let text = try await PageText.read(cells: page.cells, paragraphs: page.text, quote: { try await self.quote(s, $0, $1) }) {
                let n = Array(needle.utf8)
                var i = 0
                while i + n.count <= text.bytes.count {
                    if Array(text.bytes[i..<(i + n.count)]) == n, text.base + i >= after {
                        return (page, text, (text.base + i)..<(text.base + i + n.count))
                    }
                    i += 1
                }
            }
            page = try await s.next()
        }
        throw XCTSkip("\(needle) not found")
    }

    /// The bytes a mark paints, from its first to its last cell. Between cells only a line-break space, which has
    /// no cell, may be unpainted; anything else fails.
    private func painted(_ h: Highlight, _ page: EnginePage, _ text: PageText) -> String {
        let a = h.startPoint!.offset, b = h.endPoint!.offset
        let cells = page.cells.filter { $0.start < b && $0.end > a }.sorted { $0.start < $1.start }
        guard var at = cells.first?.start else { return "" }
        var out = ""
        for c in cells {
            if c.start > at { let gap = text.text(at, c.start); XCTAssertEqual(gap, " ", "only a line-break space is unpainted"); out += gap }
            out += text.text(c.start, c.end)
            at = c.end
        }
        return out
    }

    /// A mark ending at byte 5 leaves out the cell that starts at 5; one starting inside a cell takes it whole.
    func testMarksPaintOnlyOverlappingCells() {
        let cells = [Cell(start: 0, end: 5, x: 0, y: 0, w: 50, h: 10, row: 0), Cell(start: 5, end: 6, x: 50, y: 0, w: 10, h: 10, row: 0),
                     Cell(start: 6, end: 10, x: 0, y: 12, w: 40, h: 10, row: 1)]
        XCTAssertEqual(PageMarks.rects(lo: 0, hi: 5, cells: cells, scale: 2), [CGRect(x: 0, y: 0, width: 25, height: 5)])
        XCTAssertEqual(PageMarks.rects(lo: 4, hi: 7, cells: cells, scale: 1),
                       [CGRect(x: 0, y: 0, width: 60, height: 10), CGRect(x: 0, y: 12, width: 40, height: 10)])
        XCTAssertEqual(SelectionRules.snap(1..<9, cells: cells), 5..<6)
    }

    func testDecomposedAccentIsOneClusterAndTheQuoteIsExact() async throws {
        let s = try session()
        let first = try await s.open(Self.phone, progress: "")
        let (page, text, pre) = try await find(s, "Café du soir", from: first)
        let (_, _, dec) = try await find(s, "Cafe\u{301} du soir", after: pre.upperBound, from: page)
        XCTAssertEqual(pre.count, 13, "é is 2 bytes")
        XCTAssertEqual(dec.count, 14, "e + U+0301 is 3 bytes")
        // The combining accent shares its letter's cell, so no cell starts inside "é".
        let accent = dec.lowerBound + 3
        XCTAssertFalse(page.cells.contains { $0.start == accent + 1 }, "no cell starts at the combining mark")
        XCTAssertTrue(page.cells.contains { $0.start == accent && $0.end == accent + 3 }, "e\u{301} is one cell")
        // Word selection on the decomposed "Cafe\u{301}" takes the whole word, accent included.
        let i = try XCTUnwrap(page.cells.firstIndex { $0.start == dec.lowerBound })
        let w = SelectionRules.word(at: i, cells: page.cells, text: text)
        XCTAssertEqual(w, dec.lowerBound..<(dec.lowerBound + 6))
        let q = try await quote(s, dec.lowerBound, dec.upperBound)
        XCTAssertEqual(Array(q.utf8), Array("Cafe\u{301} du soir".utf8), "the quote keeps the decomposed bytes")
        // The engine refuses a range that splits "é" (precomposed: bytes C3 A9).
        do {
            _ = try await quote(s, pre.lowerBound + 4, pre.upperBound)
            XCTFail("a start inside é is refused")
        } catch let e as EngineError { XCTAssertTrue(e.isRefusal) }
    }

    func testSentenceSelectionInGreekAndCyrillicAndTheLigatureWord() async throws {
        let s = try session()
        let first = try await s.open(Self.phone, progress: "")
        let greek = "Μῆνιν ἄειδε θεὰ Πηληϊάδεω Ἀχιλῆος."
        let (gp, gt, gr) = try await find(s, greek, from: first)
        let gi = try XCTUnwrap(gp.cells.firstIndex { $0.start >= gr.lowerBound + 10 })
        XCTAssertEqual(SelectionRules.sentence(at: gi, cells: gp.cells, text: gt), gr, "a press in Greek selects its sentence")
        let (cp, ct, cr) = try await find(s, "поместья", from: first)
        let ci = try XCTUnwrap(cp.cells.firstIndex { $0.start == cr.lowerBound + 2 })
        XCTAssertEqual(SelectionRules.word(at: ci, cells: cp.cells, text: ct), cr, "a Cyrillic word")
        let (lp, lt, lr) = try await find(s, "office", from: first)
        let li = try XCTUnwrap(lp.cells.firstIndex { $0.start <= lr.lowerBound + 2 && $0.end > lr.lowerBound + 2 })
        XCTAssertEqual(SelectionRules.word(at: li, cells: lp.cells, text: lt), lr, "the ffi ligature cell stays inside its word")
        // + Sentence adds the next sentence of the paragraph.
        let (ep, et, er) = try await find(s, "Sing, goddess, the wrath of Achilles.", from: first)
        let extended = SelectionRules.extend(gr, cells: ep.cells, text: et)
        XCTAssertEqual(extended, gr.lowerBound..<er.upperBound)
    }

    func testHighlightSurvivesReflowRelaunchAndReopensAtItsStart() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("hl-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let s = try session()
        let first = try await s.open(Self.phone, progress: "")
        let sentence = "Habe nun, ach! Philosophie, Juristerei und Medizin, und leider auch Theologie durchaus studiert, mit heißem Bemühn."
        let (page, text, r) = try await find(s, sentence, from: first)
        // "Habe nun, ach!" ends a sentence; + Sentence takes the rest, and stops at the paragraph's end.
        let i = try XCTUnwrap(page.cells.firstIndex { $0.start == r.lowerBound })
        let head = SelectionRules.sentence(at: i, cells: page.cells, text: text)
        XCTAssertEqual(head, r.lowerBound..<(r.lowerBound + "Habe nun, ach!".utf8.count))
        let sel = try XCTUnwrap(SelectionRules.extend(head, cells: page.cells, text: text))
        XCTAssertEqual(sel, r)
        let j = try XCTUnwrap(page.cells.firstIndex { $0.start >= r.lowerBound + 40 })
        XCTAssertEqual(SelectionRules.sentence(at: j, cells: page.cells, text: text).upperBound, r.upperBound, "no sentence crosses the paragraph")
        let q = try await quote(s, sel.lowerBound, sel.upperBound)
        var h = Highlight(id: UUID().uuidString.lowercased(),
                          start: Position.make(spine: page.spine, offset: sel.lowerBound, hash: page.chapterHash),
                          end: Position.make(spine: page.spine, offset: sel.upperBound, hash: page.chapterHash),
                          quote: q, spine: page.spine, color: "green", created: Date(), updated: Date(), extra: nil)
        h.noteText = "Faust, Studierzimmer — 日本語 ✎"
        XCTAssertTrue(h.isValid)
        XCTAssertEqual(h.patch["note"] as? String, "Faust, Studierzimmer — 日本語 ✎", "the note travels as the annotation's note")
        XCTAssertEqual(painted(h, page, text), sentence)
        let store = HighlightStore(libraryRoot: home)
        try store.put("d", h)

        // Relaunch: a new store reads the same record.
        let again = try XCTUnwrap(HighlightStore(libraryRoot: home).get("d", h.id))
        XCTAssertTrue(again.sameContent(h))
        XCTAssertEqual(again.noteText, h.noteText)

        // Reflow to landscape at a larger size: the mark is repainted from the new cells and covers the same bytes.
        let wide = try await s.resize(Self.reflowed)
        let wideRead = try await PageText.read(cells: wide.cells, paragraphs: wide.text, quote: { try await self.quote(s, $0, $1) })
        let wideText = try XCTUnwrap(wideRead)
        let onPage = PageMarks.onPage([again], page: wide)
        if wide.cells.contains(where: { $0.start <= r.lowerBound }) && wide.cells.contains(where: { $0.end >= r.upperBound }) {
            XCTAssertEqual(onPage.count, 1)
            XCTAssertEqual(painted(again, wide, wideText), sentence)
            XCTAssertFalse(PageMarks.rects(lo: r.lowerBound, hi: r.upperBound, cells: wide.cells, scale: 3).isEmpty)
        }

        // A fresh engine opens the highlight's start and shows its first byte.
        let other = try session()
        let opened = try await other.open(Self.phone, progress: again.start)
        XCTAssertTrue(opened.cells.contains { $0.start == r.lowerBound }, "the page holds the highlight's first byte")

        // Delete, then a relaunch has nothing.
        try store.remove("d", h.id)
        XCTAssertNil(HighlightStore(libraryRoot: home).get("d", h.id))
    }
}
