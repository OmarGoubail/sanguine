import XCTest
@testable import SanguineCore

/// The journal export contract from docs/reading-journal.md. Expected text is copied from that document,
/// not produced by this code.
final class JournalTests: XCTestCase {
    static let docMarkdown = """
# Moby-Dick

by Herman Melville

- **Status:** Reading
- **Read:** 2nd time
- **Started:** 2 Dec 2026

## Chapter thoughts

### Chapter 1 · Loomings

*3 Dec 2026*

Funnier than I remembered. He sounds like a man talking himself into a bad idea.

## Highlights and notes

> Better sleep with a sober cannibal than a drunken Christian.

Chapter 3 · The Spouter-Inn, paragraph 70 · 28 Dec 2026

**Note:** Fear turns to friendship in one line.

## Previous reads

### Read 1: 12 Mar 2019 to 30 Apr 2019

- **Status:** Finished
- **Started:** 12 Mar 2019
- **Finished:** 30 Apr 2019
- **Rating:** 3 of 5
- **Liked:** Ishmael’s voice. The Spouter-Inn.
- **Disliked:** The whale anatomy chapters.

#### Review

Read it for a class. I skimmed the cetology and rushed the ending.

#### Highlights and notes

> I love to sail forbidden seas, and land on barbarous coasts.

Chapter 1 · Loomings, paragraph 14 · 13 Mar 2019

*Exported from Sanguine on 29 Dec 2026.*

"""

    /// The Moby-Dick journal from the document: read 2 in progress, read 1 finished, one private highlight.
    static func moby(privateHighlight: Bool = true) -> ExportBook {
        var hs = [
            ExportHighlight(read: 1, location: "Chapter 1 · Loomings, paragraph 14", date: "2019-03-13",
                            quote: "I love to sail forbidden seas, and land on barbarous coasts."),
            ExportHighlight(read: 2, location: "Chapter 3 · The Spouter-Inn, paragraph 70", date: "2026-12-28",
                            quote: "Better sleep with a sober cannibal than a drunken Christian.", note: "Fear turns to friendship in one line."),
        ]
        if privateHighlight {
            hs.insert(ExportHighlight(read: 2, location: "Chapter 2 · The Carpet-Bag, paragraph 12", date: "2026-12-10",
                                      quote: "Let us scrape the ice from our frosted feet.", note: "Read this the night the heating broke.",
                                      isPrivate: true), at: 1)
        }
        return ExportBook(title: "Moby-Dick", author: "Herman Melville", reads: [
            JournalRead(n: 1, status: .finished, started: "2019-03-12", ended: "2019-04-30", rating: 3,
                        liked: "Ishmael’s voice. The Spouter-Inn.", disliked: "The whale anatomy chapters.",
                        review: "Read it for a class. I skimmed the cetology and rushed the ending."),
            JournalRead(n: 2, started: "2026-12-02"),
        ], thoughts: [
            ChapterThought(read: 2, chapter: "Chapter 1 · Loomings", date: "2026-12-03",
                           text: "Funnier than I remembered. He sounds like a man talking himself into a bad idea."),
        ], highlights: hs)
    }

    static func anna() -> ExportBook {
        ExportBook(title: "Anna Karenina", author: "Leo Tolstoy", reads: [
            JournalRead(n: 1, status: .stopped, started: "2026-06-01", ended: "2026-07-10",
                        review: "Stopped in Part Two. Not the right summer for it.", reviewPrivate: true),
        ], thoughts: [ChapterThought(read: 1, chapter: "Part One · Chapter 1", date: "2026-06-02", text: "Happy families.", isPrivate: true)],
           highlights: [])
    }

    func testMarkdownMatchesTheDocumentByteForByte() {
        let f = JournalExport.make([Self.moby()], format: .markdown, today: "2026-12-29")
        XCTAssertEqual(f.text, Self.docMarkdown)
        XCTAssertEqual(f.data.count, 961)
        XCTAssertEqual(f.name, "moby-dick-journal-2026-12-29.md")
        XCTAssertEqual(f.omitted, 1)
        XCTAssertFalse(f.data.starts(with: [0xEF, 0xBB, 0xBF]))
        XCTAssertFalse(f.text.contains("\r"))
    }

    func testPlainTextMatchesTheDocument() {
        let f = JournalExport.make([Self.moby()], format: .text, today: "2026-12-29")
        XCTAssertEqual(f.name, "moby-dick-journal-2026-12-29.txt")
        XCTAssertTrue(f.text.hasPrefix("MOBY-DICK\n=========\nby Herman Melville\n\n"))
        XCTAssertTrue(f.text.contains("""
        HIGHLIGHTS AND NOTES
        --------------------

        Chapter 3 · The Spouter-Inn, paragraph 70 (28 Dec 2026)
            Better sleep with a sober cannibal than a drunken Christian.
            Note: Fear turns to friendship in one line.

        """))
        XCTAssertTrue(f.text.hasSuffix("\nExported from Sanguine on 29 Dec 2026.\n"))
        for mark in ["**", "> ", "## "] { XCTAssertFalse(f.text.contains(mark), mark) }
    }

    /// A shared file must not show that private entries exist: it equals a file made without them.
    func testLeftOutEntriesLeaveNoTrace() {
        for format in [ExportFormat.markdown, .text] {
            let with = JournalExport.make([Self.moby()], format: format, today: "2026-12-29")
            let without = JournalExport.make([Self.moby(privateHighlight: false)], format: format, today: "2026-12-29")
            XCTAssertEqual(with.data, without.data)
            XCTAssertEqual(without.omitted, 0)
            XCTAssertFalse(with.text.lowercased().contains("private"))
            XCTAssertFalse(with.text.contains("Carpet-Bag"))
            XCTAssertFalse(with.text.contains("heating"))

            var anna = Self.anna()
            let batch = JournalExport.make([Self.moby(), anna], format: format, today: "2026-12-29")
            anna.reads[0].review = ""; anna.thoughts = []
            let clean = JournalExport.make([Self.moby(privateHighlight: false), anna], format: format, today: "2026-12-29")
            XCTAssertEqual(batch.data, clean.data)
            XCTAssertEqual(batch.omitted, 3)
            XCTAssertFalse(batch.text.lowercased().contains("private"))
            XCTAssertFalse(batch.text.contains("summer"))
            XCTAssertFalse(batch.text.contains("Happy families"))
        }
    }

    func testIncludePrivateIsExplicit() {
        let f = JournalExport.make([Self.moby(), Self.anna()], format: .markdown, includePrivate: true, today: "2026-12-29")
        XCTAssertEqual(f.omitted, 0)
        for s in ["Carpet-Bag", "heating", "summer", "Happy families"] { XCTAssertTrue(f.text.contains(s), s) }
    }

    func testBatchHasOnlySelectedBooks() {
        let f = JournalExport.make([Self.anna(), Self.moby()], format: .markdown, today: "2026-12-29")
        XCTAssertEqual(f.name, "reading-journal-2026-12-29.md")
        XCTAssertTrue(f.text.hasPrefix("# Reading journal\n\n2 books, exported from Sanguine on 29 Dec 2026.\n\n## Anna Karenina\n"))
        XCTAssertEqual(f.text.components(separatedBy: "\n## ").count - 1, 2)
        XCTAssertTrue(f.text.contains("\n### Previous reads\n"))
        XCTAssertFalse(f.text.contains("Exported from Sanguine on 29 Dec 2026.*"))
        let one = JournalExport.make([Self.anna()], format: .markdown, today: "2026-12-29")
        XCTAssertFalse(one.text.contains("Moby"))
    }

    func testSkippedRatingAndEmptyFieldsHaveNoLine() {
        let b = ExportBook(title: "Pride and Prejudice", author: "Jane Austen",
                           reads: [JournalRead(n: 1, status: .finished, started: "2025-04-02", ended: "2025-04-19")], thoughts: [], highlights: [])
        let f = JournalExport.make([b], format: .markdown, today: "2026-12-29")
        XCTAssertEqual(f.text, "# Pride and Prejudice\n\nby Jane Austen\n\n- **Status:** Finished\n- **Started:** 2 Apr 2025\n- **Finished:** 19 Apr 2025\n\n*Exported from Sanguine on 29 Dec 2026.*\n")
        var none = ExportFields()
        for (k, _) in ExportFields.all { none[keyPath: k] = false }
        let bare = JournalExport.make([Self.moby()], format: .markdown, fields: none, today: "2026-12-29")
        XCTAssertEqual(bare.text, "# Moby-Dick\n\nby Herman Melville\n\n*Exported from Sanguine on 29 Dec 2026.*\n")
    }

    func testMarkdownEscapesOnlyStructure() {
        let text = "# not a heading\r\n> nor a quote\n- nor a list\n1. nor this\n*stars* <b> [link](x) a\\b\n\n\n\n\nend   "
        XCTAssertEqual(JournalExport.escape(text),
                       "\\# not a heading\n\\> nor a quote\n\\- nor a list\n1\\. nor this\n\\*stars\\* \\<b> \\[link\\](x) a\\\\b\n\nend")
        let two = JournalExport.make([ExportBook(title: "T", author: "A", reads: [JournalRead(n: 1, status: .finished, started: "2026-01-01",
            ended: "2026-01-02", review: "First.\n\nSecond.")], thoughts: [], highlights: [])], format: .text, today: "2026-12-29")
        XCTAssertTrue(two.text.contains("REVIEW\n------\n\nFirst.\n\nSecond.\n"))
    }

    func testDatesAndNames() {
        XCTAssertEqual(Day.display("2026-12-02"), "2 Dec 2026")
        XCTAssertEqual(JournalExport.ordinal(2), "2nd")
        XCTAssertEqual(JournalExport.ordinal(11), "11th")
        XCTAssertEqual(JournalExport.ordinal(23), "23rd")
        XCTAssertEqual(JournalExport.slug("War and Peace: Vólume I"), "war-and-peace-volume-i")
        XCTAssertTrue(JournalRead(n: 1, status: .finished, started: "2026-02-01", ended: "2026-01-01").datesInvalid)
    }

    /// Read 1: 12 Mar to 30 Apr 2019. Read 2: from 2 Dec 2026, open.
    func testHighlightsBelongToTheReadThatContainsThem() {
        var j = BookJournal()
        j.reads = [JournalRead(n: 1, status: .finished, started: "2019-03-12", ended: "2019-04-30", rating: 3),
                   JournalRead(n: 2, started: "2026-12-02")]
        XCTAssertEqual(j.read(containing: "2019-03-13"), 1)
        XCTAssertEqual(j.read(containing: "2019-04-30"), 1)
        XCTAssertEqual(j.read(containing: "2026-12-28"), 2)
        XCTAssertNil(j.read(containing: "2019-01-01"), "before the first read: not guessed")
        XCTAssertNil(j.read(containing: "2021-06-01"), "between reads: not guessed")

        // A highlight made during read 2 stays in read 2 after read 2 ends and read 3 starts the same day.
        j.freezeHighlights([(id: "h2", day: "2026-12-28"), (id: "old", day: "2018-05-05")])
        j.reads[1].status = .finished; j.reads[1].ended = "2026-12-29"
        j.readAgain(today: "2026-12-29")
        XCTAssertEqual(j.read(highlight: "h2", day: "2026-12-28"), 2)
        XCTAssertNil(j.read(highlight: "old", day: "2018-05-05"))
        // An edit that moves read 2's start after the highlight keeps the fixed assignment.
        j.reads[1].started = "2026-12-29"
        XCTAssertEqual(j.read(highlight: "h2", day: "2026-12-28"), 2)
        XCTAssertNil(j.highlightReads["old"])
    }

    func testHighlightsOutsideAnyReadAreExportedSeparately() {
        var b = Self.moby(privateHighlight: false)
        b.highlights.append(ExportHighlight(read: nil, location: "Section 4", date: "2018-05-05", quote: "Call me Ishmael."))
        let md = JournalExport.make([b], format: .markdown, today: "2026-12-29").text
        XCTAssertTrue(md.contains("\n## Other highlights and notes\n\n> Call me Ishmael.\n\nSection 4 · 5 May 2018\n"))
        let txt = JournalExport.make([b], format: .text, today: "2026-12-29").text
        XCTAssertTrue(txt.contains("OTHER HIGHLIGHTS AND NOTES\n--------------------------\n\nSection 4 (5 May 2018)\n    Call me Ishmael.\n"))
        b.highlights[b.highlights.count - 1].isPrivate = true
        XCTAssertEqual(JournalExport.make([b], format: .markdown, today: "2026-12-29").data,
                       JournalExport.make([Self.moby(privateHighlight: false)], format: .markdown, today: "2026-12-29").data)
    }

    /// As in Studio: a private review hides the review only. The Rating field choice controls the rating.
    func testRatingIsIndependentOfAPrivateReview() {
        let b = ExportBook(title: "Anna Karenina", author: "Leo Tolstoy", reads: [JournalRead(n: 1, status: .finished, started: "2026-06-01",
            ended: "2026-07-10", rating: 4, review: "Secret.", reviewPrivate: true)], thoughts: [], highlights: [])
        let f = JournalExport.make([b], format: .markdown, today: "2026-12-29")
        XCTAssertTrue(f.text.contains("- **Rating:** 4 of 5\n"))
        XCTAssertFalse(f.text.contains("Secret"))
        XCTAssertEqual(f.omitted, 1)
        var noRating = ExportFields(); noRating.rating = false
        XCTAssertFalse(JournalExport.make([b], format: .markdown, fields: noRating, today: "2026-12-29").text.contains("Rating"))
    }

    /// Moby-Dick's second file holds several chapters. Only located headings name a chapter there.
    func testChapterComesFromLocatedHeadingsOrStaysNeutral() {
        var j = BookJournal()
        j.chapters = ["12": "THE FULL PROJECT GUTENBERG™ LICENSE"]
        XCTAssertNil(j.chapter(spine: 1, offset: 5000), "several chapters, nothing located: Section N")
        XCTAssertEqual(j.chapter(spine: 12, offset: 40), "THE FULL PROJECT GUTENBERG™ LICENSE")
        j.headings["1"] = [ChapterHeading(offset: 900, label: "CHAPTER 1. Loomings."), ChapterHeading(offset: 15000, label: "CHAPTER 2. The Carpet-Bag.")]
        XCTAssertNil(j.chapter(spine: 1, offset: 827), "before the first heading: not guessed")
        XCTAssertEqual(j.chapter(spine: 1, offset: 900), "CHAPTER 1. Loomings.")
        XCTAssertEqual(j.chapter(spine: 1, offset: 14999), "CHAPTER 1. Loomings.")
        XCTAssertEqual(j.chapter(spine: 1, offset: 15000), "CHAPTER 2. The Carpet-Bag.")
        XCTAssertNil(j.chapter(spine: 1, offset: nil), "no offset in a file with several chapters")
    }

    func testJournalPersistsPrivatelyAcrossStores() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("journal-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let digest = String(repeating: "ab", count: 32)
        let a = JournalStore(libraryRoot: root)
        try a.edit(digest) { j in
            j.ensureRead(today: "2026-12-02")
            j.thoughts.append(ChapterThought(read: 1, chapter: "Chapter 1 · Loomings", spine: 3, date: "2026-12-03", text: "Funny.", isPrivate: true))
            j.privateHighlights.insert("h-1")
            j.highlightReads["h-1"] = 1
            j.chapters["3"] = "Chapter 1 · Loomings"
            j.reads[0].status = .finished; j.reads[0].ended = "2026-12-20"; j.reads[0].rating = 4
            j.readAgain(today: "2026-12-29")
        }
        let b = JournalStore(libraryRoot: root).get(digest)
        XCTAssertEqual(b, a.get(digest))
        XCTAssertEqual(b.reads.map(\.n), [1, 2])
        XCTAssertEqual(b.reads[0].rating, 4)
        XCTAssertEqual(b.read(containing: "2026-12-10"), 1)
        XCTAssertEqual(b.read(containing: "2026-12-29"), 2)
        XCTAssertEqual(b.thoughts.first?.isPrivate, true)
        XCTAssertEqual(b.highlightReads["h-1"], 1)
        let path = root.appendingPathComponent("journal/\(digest).json").path
        let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        // Nothing journal-specific reaches the server state.
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("sync.json").path))
    }
}
