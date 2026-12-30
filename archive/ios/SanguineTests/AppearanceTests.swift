import XCTest
@testable import Sanguine

/// The phone's Aa settings: what is saved, and that previews reflow the real engine without moving or saving the place.
@MainActor
final class AppearanceTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("appearance-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private var file: URL { root.appendingPathComponent("appearance.json") }

    func testOnlySaveWritesAndARelaunchReadsIt() throws {
        let store = AppearanceStore(root: root)
        XCTAssertEqual(store.current, .standard)
        store.current.typeSize = 24
        store.current.theme = .night
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "changing current is a preview")
        XCTAssertEqual(AppearanceStore(root: root).current, .standard)

        store.save()
        let relaunched = AppearanceStore(root: root).current
        XCTAssertEqual(relaunched.typeSize, 24)
        XCTAssertEqual(relaunched.theme, .night)
        XCTAssertTrue(relaunched.isDark)
    }

    func testADamagedFileKeepsWhatItCanAndDefaultsTheRest() throws {
        try Data(#"{"theme":"plaid","family":"comic","leading":9,"typeSize":20.4,"margin":"wide","justify":true}"#.utf8).write(to: file)
        let read = AppearanceStore(root: root).current
        XCTAssertEqual(read.theme, .blood)
        XCTAssertEqual(read.family, "serif")
        XCTAssertEqual(read.leading, 2.0, "clamped to the binding's range, not reset")
        XCTAssertEqual(read.typeSize, 20)
        XCTAssertEqual(read.margin, 24)
        XCTAssertTrue(read.justify)

        try Data("not json".utf8).write(to: file)
        XCTAssertEqual(AppearanceStore(root: root).current, .standard)
    }

    /// Previews, a rotation in the middle of one, and Cancel: the page reflows each time, the place never moves,
    /// nothing is saved, and the original settings return the original page pixel for pixel.
    func testPreviewAndRotationKeepThePlaceAndSaveNothing() async throws {
        let src = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "warpeace", withExtension: "epub"))
        let digest = try LibraryStore.sha256(src)
        let fonts = Bundle.main.resourceURL!.appendingPathComponent("fonts/Literata").path
        var saves = 0
        let model = ReaderModel(digest: digest, title: "War and Peace", saved: nil,
                                session: EngineSession.book(digest: digest, file: src, fontPrefix: fonts)) { _, _ in saves += 1 }
        defer { model.close() }

        let portrait = CGSize(width: 402, height: 760), landscape = CGSize(width: 874, height: 340)
        func settings(_ a: Appearance, _ size: CGSize) throws -> PageSettings {
            try XCTUnwrap(PageSettings.fitting(size, screenScale: 3, typeSize: a.typeSize, margin: a.margin,
                                               family: a.family, leading: a.leading, justify: a.justify)?.0)
        }
        func show(_ s: PageSettings) async throws {
            let before = model.page?.pixels
            model.layout(s)
            try await until { model.page?.width == s.width && model.page?.height == s.height && model.page?.pixels != before }
        }

        let original = Appearance.standard
        try await show(try settings(original, portrait))
        // Into the prose of Book One, Chapter I.
        while (Position.parse(model.page!.progress)?.spine ?? 0) < 4 || saves < 12 {
            let before = model.page?.progress
            model.turn(forward: true)
            try await until { model.page?.progress != before }
        }
        let place = try XCTUnwrap(model.page?.progress)
        let pixels = try XCTUnwrap(model.page?.pixels)
        saves = 0

        var draft = original
        var steps: [(Appearance, CGSize)] = []
        draft.typeSize = 26; steps.append((draft, portrait))
        draft.leading = 1.8; steps.append((draft, portrait))
        steps.append((draft, landscape))                       // rotation while the sheet is open
        draft.margin = 38; draft.justify = true; steps.append((draft, landscape))
        if Appearance.sansAvailable { draft.family = "sans"; steps.append((draft, landscape)) }
        draft.typeSize = 13; steps.append((draft, portrait))   // rotation back
        var seen: Set<Data> = [pixels]
        for (look, size) in steps {
            try await show(try settings(look, size))
            XCTAssertEqual(model.page?.progress, place, "a preview never moves the place: \(look)")
            XCTAssertTrue(seen.insert(model.page!.pixels).inserted, "each preview draws a new page: \(look)")
        }

        // Cancel.
        try await show(try settings(original, portrait))
        XCTAssertEqual(model.page?.progress, place)
        XCTAssertEqual(model.page?.pixels, pixels, "Cancel returns the same page")
        XCTAssertEqual(saves, 0, "previews, rotation and Cancel save no position")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testThemesRecolorThePageWithoutAReflow() throws {
        let gray = EnginePage(width: 2, height: 1, pixels: Data([0, 255]), progress: "", percentage: 0, text: "", spine: 0, cells: [])
        for theme in Appearance.Theme.allCases {
            var a = Appearance.standard
            a.theme = theme
            let image = try XCTUnwrap(gray.image(paper: a.paperRGB, ink: a.inkRGB))
            let ctx = try XCTUnwrap(CGContext(data: nil, width: 2, height: 1, bitsPerComponent: 8, bytesPerRow: 8,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: 2, height: 1))
            let px = Array(UnsafeBufferPointer(start: ctx.data!.assumingMemoryBound(to: UInt8.self), count: 8))
            XCTAssertEqual([px[0], px[1], px[2]], [a.inkRGB.0, a.inkRGB.1, a.inkRGB.2], "\(theme) ink")
            XCTAssertEqual([px[4], px[5], px[6]], [a.paperRGB.0, a.paperRGB.1, a.paperRGB.2], "\(theme) paper")
            XCTAssertEqual(a.isDark, theme == .ember || theme == .night)
        }
    }
}
