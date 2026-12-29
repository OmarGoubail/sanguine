import XCTest
@testable import Sanguine

/// TEST DOUBLE: a scripted desk transport with a ten-page book of blank pixels.
/// It checks the app's position rules only. It renders nothing and says nothing about the engine.
final class FixtureEngine: DeskTransport {
    static let hash = String(repeating: "a", count: 64)
    var offset = 0
    var refuse: Set<String> = []
    /// Refuses `refuse` places only on pages narrower than this, as a place can fail to show at one width.
    var refuseBelow = Int.max
    /// Throws once for this op, as a broken binding would, after moving the page.
    var throwOn: String?
    /// Contents reply for this double. Headings at offsets set in `headingOffsets` by fragment.
    var contents = #"{"ok":true,"items":[{"label":"Fixture","depth":0,"spine":0,"fragment":""}]}"#
    var headingOffsets: [String: Int] = [:]
    private(set) var ops: [String] = []
    /// The typography fields of the last open or resize.
    private(set) var layout: [String: Any] = [:]

    struct Broken: Error {}
    private(set) var closed = false
    func close() { closed = true }

    func request(_ json: Data) throws -> Data {
        let req = try JSONSerialization.jsonObject(with: json) as! [String: Any]
        let op = req["op"] as! String
        ops.append(op)
        if op == "open" || op == "resize" { layout = req.filter { ["family", "leading", "justify"].contains($0.key) } }
        if op == throwOn {
            throwOn = nil
            offset += 100
            throw Broken()
        }
        switch op {
        case "open":
            let p = req["progress"] as! String
            if refuse.contains(p) && (req["width"] as? Int ?? 0) < refuseBelow { return Data(#"{"ok":false,"error":"fixture refuses this place"}"#.utf8) }
            offset = Position.parse(p)?.offset ?? 0
        case "next": offset = min(offset + 100, 900)
        case "back": offset = max(offset - 100, 0)
        case "contents": return Data(contents.utf8)
        case "locate":
            let fragment = req["fragment"] as? String ?? ""
            guard let at = fragment.isEmpty ? 0 : headingOffsets[fragment] else {
                return Data(#"{"ok":false,"error":"no such fragment"}"#.utf8)
            }
            let reply: [String: Any] = ["ok": true, "spine": 0, "offset": at, "chapterBytes": 1000,
                                        "progress": Position.make(spine: 0, offset: at, hash: Self.hash)]
            return try JSONSerialization.data(withJSONObject: reply)
        case "paginate":
            return Data(#"{"ok":true,"spine":0,"spineCount":1,"starts":[0,100,200,300,400,500,600,700,800,900]}"#.utf8)
        default: break
        }
        let reply: [String: Any] = ["ok": true, "width": 2, "height": 2, "pixels": Data([255, 255, 255, 255]).base64EncodedString(),
                                    "progress": Position.make(spine: 0, offset: offset, hash: Self.hash),
                                    "percentage": Double(offset) / 1000, "text": "fixture page \(offset)", "spine": 0]
        return try JSONSerialization.data(withJSONObject: reply)
    }
}

@MainActor
final class ReaderPositionTests: XCTestCase {
    private var saves: [String] = []
    private let settings = PageSettings(width: 600, height: 800, size: 20, margin: 4, justify: false)

    private func reader(_ engine: FixtureEngine, saved: String?) -> ReaderModel {
        ReaderModel(digest: "d", title: "Fixture", saved: saved, session: EngineSession { engine }) { [unowned self] p, _ in
            saves.append(p)
        }
    }

    func testOnlyTurnsThatMoveSave() async throws {
        let engine = FixtureEngine()
        let start = Position.make(spine: 0, offset: 300, hash: FixtureEngine.hash)
        let model = reader(engine, saved: start)
        model.layout(settings)
        try await until { model.page?.progress == start }
        XCTAssertEqual(saves, [], "opening at the saved place saves nothing")
        XCTAssertEqual(engine.layout["justify"] as? Bool, false, "all seven settings are sent")
        XCTAssertEqual(engine.layout["family"] as? String, "serif")
        XCTAssertEqual(engine.layout["leading"] as? Double, 1.5)

        model.turn(forward: true)
        try await until { saves.count == 1 }
        XCTAssertEqual(saves.last, Position.make(spine: 0, offset: 400, hash: FixtureEngine.hash))

        model.layout(PageSettings(width: 800, height: 600, size: 20, margin: 4, justify: false))
        try await until { engine.ops.contains("resize") && model.page != nil }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(saves.count, 1, "reflow saves nothing")

        for _ in 0..<7 { model.turn(forward: true) }
        try await until { model.atEdge == .end }
        XCTAssertEqual(saves.last, Position.make(spine: 0, offset: 900, hash: FixtureEngine.hash))
        XCTAssertEqual(saves.count, 6, "five moving turns save; the turn at the end of the book does not")
    }

    func testRefusedSavedPlaceStaysSaved() async throws {
        let engine = FixtureEngine()
        let foreign = Position.make(spine: 0, offset: 500, hash: String(repeating: "b", count: 64))
        engine.refuse = [foreign]
        let model = reader(engine, saved: foreign)
        model.layout(settings)
        try await until { model.problem != nil }
        XCTAssertEqual(model.problem, .savedPlaceRefused(foreign))
        XCTAssertNil(model.page)

        model.startOver()
        try await until { model.page != nil }
        XCTAssertEqual(saves, [], "starting over saves nothing until a turn, so the refused place stays saved")
    }

    func testAReplacedOpenCannotReportARefusal() async throws {
        let engine = FixtureEngine()
        let place = Position.make(spine: 0, offset: 300, hash: FixtureEngine.hash)
        engine.refuse = [place]
        engine.refuseBelow = 700
        let model = reader(engine, saved: place)
        // Both opens are queued before either reply: the narrow one is refused, the wide one opens.
        model.layout(settings)
        model.layout(PageSettings(width: 800, height: 600, size: 20, margin: 4, justify: false))
        try await until { engine.ops.filter { $0 == "open" }.count == 2 && model.page != nil }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(model.problem, "the replaced open's refusal is ignored")
        XCTAssertEqual(model.page?.progress, place)
        model.turn(forward: true)
        try await until { saves.count == 1 }
    }

        func testATransportFailureRecoversAtTheLastConfirmedPage() async throws {
        var made = 0
        let engine = FixtureEngine()
        let model = ReaderModel(digest: "d", title: "Fixture", saved: nil, session: EngineSession { made += 1; return engine }) { [unowned self] p, _ in
            saves.append(p)
        }
        model.layout(settings)
        try await until { model.page != nil }
        model.turn(forward: true)
        try await until { saves.count == 1 }
        let confirmed = try XCTUnwrap(model.page?.progress)

        engine.throwOn = "next"
        model.turn(forward: true)
        model.turn(forward: true)
        model.turn(forward: true)
        try await until { model.problem != nil }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(engine.ops.filter { $0 == "next" }.count, 2, "turns queued behind the failure never reach an engine")
        XCTAssertEqual(saves.count, 1, "nothing unconfirmed is saved")
        XCTAssertEqual(model.page?.progress, confirmed, "the last confirmed page stays on screen, with the problem shown")
        guard case .failed = model.problem else { return XCTFail("a failed exchange is reported, not silently reset") }

        model.retry()
        try await until { model.problem == nil && engine.ops.last != "next" && model.page?.progress == confirmed }
        XCTAssertEqual(made, 2, "a new transport replaces the broken one")
        XCTAssertEqual(engine.ops.filter { ["next", "back"].contains($0) }.count, 2, "no turn is repeated after recovery")
    }

    func testClosedSessionsDeliverNothing() async throws {
        let engine = FixtureEngine()
        let session = EngineSession { engine }
        var delivered = 0
        session.send(EngineSession.openRequest(settings, progress: ""), DeskReply.page) { _ in delivered += 1 }
        session.close()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(delivered, 0)
        XCTAssertTrue(engine.closed, "the engine is closed after the queued request")
    }

    func testPageSizesStayWithinTheBindingLimits() async throws {
        // iPhone 17 Pro Max landscape keeps full resolution.
        let phone = try XCTUnwrap(PageSettings.fitting(CGSize(width: 956, height: 380), screenScale: 3, typeSize: 19, margin: 24))
        XCTAssertEqual(phone.1, 3)
        XCTAssertEqual(phone.0.width, 2868)
        // A view past 4096 px per side, and one past 8,388,608 pixels, draw at a lower scale.
        for points in [CGSize(width: 1400, height: 300), CGSize(width: 1200, height: 1100)] {
            let (s, scale) = try XCTUnwrap(PageSettings.fitting(points, screenScale: 3, typeSize: 19, margin: 24))
            XCTAssertLessThan(scale, 3)
            XCTAssertLessThanOrEqual(max(s.width, s.height), 4096)
            XCTAssertLessThanOrEqual(s.width * s.height, 8_388_608)
            XCTAssertNil(EngineSession.refusal(EngineSession.resizeRequest(s)))
        }
        // Too small for two lines inside the margins: nothing is asked of the engine.
        XCTAssertNil(PageSettings.fitting(CGSize(width: 60, height: 400), screenScale: 3, typeSize: 19, margin: 24))
        XCTAssertNil(PageSettings.fitting(CGSize(width: 400, height: 100), screenScale: 3, typeSize: 19, margin: 24))

        let engine = FixtureEngine()
        let model = reader(engine, saved: nil)
        model.layout(PageSettings(width: 4097, height: 100, size: 20, margin: 4))
        try await until { model.problem != nil }
        XCTAssertEqual(engine.ops, [], "an oversized page is refused before the engine sees it")
    }

    func testHeadingsComeFromLocatedOffsetsAndNameTheirPart() async throws {
        let engine = FixtureEngine()
        engine.contents = #"{"ok":true,"items":[{"label":"Book One","depth":0,"spine":0,"fragment":"b1"},{"label":"Chapter I","depth":1,"spine":0,"fragment":"c1"},{"label":"Chapter II","depth":1,"spine":0,"fragment":"c2"}]}"#
        engine.headingOffsets = ["b1": 200, "c1": 250, "c2": 600]
        let model = reader(engine, saved: nil)
        model.layout(settings)
        try await until { model.page != nil && engine.ops.contains("locate") }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(model.chapter, "", "front matter before the first heading has no label")
        XCTAssertNil(model.pagesLeft, "front matter shows no count")
        for _ in 0..<3 { model.turn(forward: true) }
        try await until { model.page?.progress == Position.make(spine: 0, offset: 300, hash: FixtureEngine.hash) }
        XCTAssertEqual(model.chapter, "Book One · Chapter I")
        XCTAssertEqual(model.pagesLeft, 2, "the count stops at the next heading in the entry, Chapter II at 600")
        for _ in 0..<3 { model.turn(forward: true) }
        try await until { model.page?.progress == Position.make(spine: 0, offset: 600, hash: FixtureEngine.hash) }
        XCTAssertEqual(model.chapter, "Book One · Chapter II", "a heading at the page's first byte is at or before it")
    }

    func testPagesLeftIsHiddenOffTheCountedStarts() async throws {
        let engine = FixtureEngine()
        let model = reader(engine, saved: Position.make(spine: 0, offset: 350, hash: FixtureEngine.hash))
        model.layout(settings)
        try await until { model.page != nil && engine.ops.contains("paginate") }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(model.pagesLeft, "a page that starts between counted starts shows no count")
    }

    func testOtherFormatsAreNotSentToTheEngine() async throws {
        let engine = FixtureEngine()
        let model = reader(engine, saved: "/body/DocFragment[3]/body/p[2]/text().0")
        model.layout(settings)
        try await until { model.problem != nil }
        XCTAssertEqual(engine.ops, [])
    }
}

/// Waits up to five seconds for a condition set by the reader's tasks.
@MainActor
func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
    let deadline = Date().addingTimeInterval(5)
    while !condition() {
        if Date() > deadline { XCTFail("timed out", file: file, line: line); throw CancellationError() }
        try await Task.sleep(for: .milliseconds(10))
    }
}
