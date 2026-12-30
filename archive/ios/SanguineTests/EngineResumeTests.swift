import ImageIO
import UniformTypeIdentifiers
import SanguineMobile
import XCTest
@testable import Sanguine

/// Real engine, real EPUBs, in this Simulator process. No test doubles.
final class EngineResumeTests: XCTestCase {
    /// iPhone 17 Pro portrait at 3x, minus the status bar, header and footer: the app's own page settings.
    /// Studio's phone layout: left aligned.
    static let phone = PageSettings(width: 1206, height: 2280, size: 57, margin: 72, justify: false)
    static let landscape = PageSettings(width: 2622, height: 1000, size: 57, margin: 72, justify: false)

    private func copy(_ name: String) throws -> (digest: String, url: URL) {
        let src = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "epub"), "\(name).epub is bundled")
        return (try LibraryStore.sha256(src), src)
    }

    private var fonts: String { Bundle.main.resourceURL!.appendingPathComponent("fonts/Literata").path }

    func testResumeIsPixelExactInAFreshEngine() async throws {
        for name in ["hiawatha", "moby", "warpeace"] {
            let book = try copy(name)
            let first = EngineSession.book(digest: book.digest, file: book.url, fontPrefix: fonts)
            let opened = try await first.open(Self.phone, progress: "")
            _ = try await first.next()
            let turned = try await first.next()
            XCTAssertTrue(Position.parse(turned.progress) != nil, "\(name): \(turned.progress)")
            XCTAssertNotEqual(turned.progress, opened.progress, "\(name): two turns move")
            XCTAssertEqual(turned.width, Self.phone.width)
            XCTAssertTrue(turned.pixels.contains { $0 < 64 }, "\(name): the page has ink")
            try proof(turned, "\(name)-turned")

            // Reflow keeps the chosen position and returns to the same page pixel for pixel.
            let wide = try await first.resize(Self.landscape)
            XCTAssertEqual(wide.progress, turned.progress, "\(name): reflow keeps the position")
            let back = try await first.resize(Self.phone)
            XCTAssertEqual(back.pixels, turned.pixels, "\(name): returning to the same settings")

            // A new engine, as after a relaunch with no network, opens the saved string at the same page.
            let second = EngineSession.book(digest: book.digest, file: book.url, fontPrefix: fonts)
            let resumed = try await second.open(Self.phone, progress: turned.progress)
            XCTAssertEqual(resumed.progress, turned.progress, name)
            XCTAssertEqual(resumed.pixels, turned.pixels, "\(name): resume is pixel exact")
        }
    }

    func testLeftAlignmentReachesTheEngine() async throws {
        let book = try copy("warpeace")
        let session = EngineSession.book(digest: book.digest, file: book.url, fontPrefix: fonts)
        _ = try await session.open(Self.phone, progress: "")
        var left = try await session.next()
        // Turn into the prose of Book One, Chapter I, where justification changes word spacing.
        while (Position.parse(left.progress)?.spine ?? 0) < 4 { left = try await session.next() }
        for _ in 0..<2 { left = try await session.next() }
        var justified = Self.phone
        justified.justify = true
        let wide = try await session.resize(justified)
        XCTAssertEqual(wide.progress, left.progress, "alignment reflow keeps the position")
        XCTAssertNotEqual(wide.pixels, left.pixels, "justify false and true draw different pages")
        try proof(left, "warpeace-prose-left")
        try proof(wide, "warpeace-prose-justified")
        let back = try await session.resize(Self.phone)
        XCTAssertEqual(back.pixels, left.pixels, "returning to left alignment restores the page")

        let verse = try copy("hiawatha")
        let poem = EngineSession.book(digest: verse.digest, file: verse.url, fontPrefix: fonts)
        _ = try await poem.open(Self.phone, progress: "")
        _ = try await poem.next()
        try proof(try await poem.next(), "hiawatha-verse-left")
    }

    @MainActor
    func testChapterLabelAndPagesLeftComeFromTheEngine() async throws {
        let book = try copy("warpeace")
        let model = ReaderModel(digest: book.digest, title: "War and Peace", saved: nil,
                                session: EngineSession.book(digest: book.digest, file: book.url, fontPrefix: fonts)) { _, _ in }
        defer { model.close() }
        model.layout(Self.phone)
        try await until { model.page != nil }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(model.chapter, "", "the cover is front matter, before every heading")

        // Turn to the first page of Book One, Chapter I.
        var turns = 0
        while model.chapter != "CHAPTER I" && turns < 80 {
            let before = model.page?.progress
            model.turn(forward: true)
            try await until { model.page?.progress != before }
            try await Task.sleep(for: .milliseconds(30))
            turns += 1
        }
        // This edition's contents are flat (385 headings at depth 0), so no part is added.
        XCTAssertEqual(model.chapter, "CHAPTER I")
        let chapter = model.chapter

        // The count steps down with real turns and reaches the last page exactly where the chapter ends.
        try await until { model.pagesLeft != nil }
        var left = try XCTUnwrap(model.pagesLeft)
        XCTAssertGreaterThan(left, 0)
        while left > 0 {
            let before = model.page?.progress
            model.turn(forward: true)
            try await until { model.page?.progress != before && model.pagesLeft != nil }
            XCTAssertEqual(model.pagesLeft, left - 1)
            XCTAssertEqual(model.chapter, chapter)
            left -= 1
        }
        let last = model.page?.progress
        model.turn(forward: true)
        try await until { model.page?.progress != last }
        try await until { !model.chapter.isEmpty }
        XCTAssertNotEqual(model.chapter, chapter, "the next turn after the last page enters the next chapter")

        // A reflow keeps the position but its count would be a guess until the engine counts the new layout.
        var wide = Self.landscape
        wide.width = 1938
        model.layout(wide)
        try await until { model.page?.width == 1938 }
        if let n = model.pagesLeft {
            let starts = try await paginate(model, book, wide)
            let offset = try XCTUnwrap(Position.parse(model.page!.progress)).offset
            XCTAssertEqual(n, starts.count - 1 - (starts.firstIndex(of: offset) ?? -99))
        }
    }

    /// Counts one chapter in a separate engine, as a reference.
    @MainActor
    private func paginate(_ model: ReaderModel, _ book: (digest: String, url: URL), _ s: PageSettings) async throws -> [Int] {
        let spine = try XCTUnwrap(Position.parse(model.page!.progress)).spine
        let reader = try MobileReader(path: book.url.path, fontPrefix: fonts)
        let reply = try reader.request(DeskReply.encode(s.fields.merging(["op": "paginate", "spine": spine]) { a, _ in a }))
        return try XCTUnwrap(DeskReply.object(reply)["starts"] as? [Int])
    }

    func testCountingOneChapterIsQuick() throws {
        for name in ["moby", "warpeace"] {
            let book = try copy(name)
            let reader = try MobileReader(path: book.url.path, fontPrefix: fonts)
            var slowest = 0.0, spine = 0, chapters = 0
            while true {
                let started = Date()
                let obj = try DeskReply.object(reader.request(DeskReply.encode(Self.phone.fields.merging(["op": "paginate", "spine": spine]) { a, _ in a })))
                slowest = max(slowest, Date().timeIntervalSince(started))
                chapters += 1
                spine += 1
                if spine >= (obj["spineCount"] as? Int ?? 0) { break }
            }
            print("PAGINATE \(name): \(chapters) chapters, slowest \(Int(slowest * 1000)) ms")
            XCTAssertLessThan(slowest, 0.5, "\(name): one chapter count must not hold up turns")
        }
    }

    func testAPositionFromOtherTextIsRefused() async throws {
        let book = try copy("moby")
        let session = EngineSession.book(digest: book.digest, file: book.url, fontPrefix: fonts)
        let page = try await session.open(Self.phone, progress: "")
        let p = try XCTUnwrap(Position.parse(page.progress))
        let wrong = Position.make(spine: p.spine, offset: p.offset, hash: String(repeating: "0", count: 64))
        do {
            _ = try await session.open(Self.phone, progress: wrong)
            XCTFail("a wrong chapter fingerprint must not open")
        } catch let error as EngineError {
            XCTAssertTrue(error.isRefusal, "\(error)")
        }
        let still = try await session.next()
        XCTAssertNotEqual(still.progress, wrong, "the refusal kept the open session")
    }

    func testACopyThatNoLongerMatchesItsNameIsNotOpened() async throws {
        let book = try copy("hiawatha")
        let session = EngineSession.book(digest: String(repeating: "f", count: 64), file: book.url, fontPrefix: fonts)
        do {
            _ = try await session.open(Self.phone, progress: "")
            XCTFail("digest mismatch must refuse")
        } catch LibraryError.digestMismatch {}
    }

    /// Writes the engine's own page as PNG, kept apart from UI screenshots. Set SANGUINE_PROOF_DIR to keep them.
    private func proof(_ page: EnginePage, _ name: String) throws {
        guard let dir = ProcessInfo.processInfo.environment["SANGUINE_PROOF_DIR"], !dir.isEmpty,
              let image = page.image() else { return }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let url = URL(fileURLWithPath: dir).appendingPathComponent("\(name).png")
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }
}
