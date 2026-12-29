import CryptoKit
import XCTest

/// Drives search, Contents and Return in the installed app with the real engine and Moby-Dick.
/// SANGUINE_UI_NAV_BOOK is the path of prototypes/assets/books/moby.epub. The test makes a new library that holds
/// only that copy, then reads the library's saved place to check that only deliberate moves save.
/// SANGUINE_UI_SHOTS keeps screenshots.
final class NavigationUITests: XCTestCase {
    private var shots: String { ProcessInfo.processInfo.environment["SANGUINE_UI_SHOTS"] ?? "" }
    private let home = NSTemporaryDirectory() + "sanguine-ui-navigation"

    override func setUpWithError() throws {
        continueAfterFailure = false
        let book = ProcessInfo.processInfo.environment["SANGUINE_UI_NAV_BOOK"] ?? ""
        try XCTSkipIf(book.isEmpty, "set SANGUINE_UI_NAV_BOOK to moby.epub")
        let data = try Data(contentsOf: URL(fileURLWithPath: book))
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let fm = FileManager.default
        try? fm.removeItem(atPath: home)
        try fm.createDirectory(atPath: "\(home)/books/\(digest)", withIntermediateDirectories: true)
        try data.write(to: URL(fileURLWithPath: "\(home)/books/\(digest)/book.epub"))
        let record: [String: Any] = ["digest": digest, "title": "Moby-Dick", "author": "Herman Melville", "size": data.count,
                                     "added": ISO8601DateFormatter().string(from: Date())]
        try JSONSerialization.data(withJSONObject: [record]).write(to: URL(fileURLWithPath: home + "/library.json"))
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["SANGUINE_HOME"] = home
        app.launch()
        return app
    }

    private func shot(_ name: String) {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        let a = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        if !shots.isEmpty {
            try? FileManager.default.createDirectory(atPath: shots, withIntermediateDirectories: true)
            try? png.write(to: URL(fileURLWithPath: shots).appendingPathComponent("\(name).png"))
        }
    }

    /// The saved place of the only book, as the app wrote it.
    private func saved() -> String? {
        guard let data = FileManager.default.contents(atPath: home + "/library.json"),
              let books = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        return books.first?["progress"] as? String
    }

    private func page(_ app: XCUIApplication) -> XCUIElement { app.descendants(matching: .any)["page"].firstMatch }

    private func waitFor(_ format: String, _ args: [Any], _ element: XCUIElement, _ timeout: Double = 10) -> Bool {
        XCTWaiter.wait(for: [expectation(for: NSPredicate(format: format, argumentArray: args), evaluatedWith: element)], timeout: timeout) == .completed
    }

    private func turn(_ app: XCUIApplication) {
        let before = page(app).label
        page(app).coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)).tap()
        XCTAssertTrue(waitFor("label != %@", [before], page(app)))
    }

    private func controls(_ app: XCUIApplication) {
        page(app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["library"].waitForExistence(timeout: 5))
    }

    func testSearchContentsReturnAndRelaunch() throws {
        var app = launch()
        let book = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Moby'")).firstMatch
        if book.waitForExistence(timeout: 10) { book.tap() }
        XCTAssertTrue(page(app).waitForExistence(timeout: 20))
        // The first page is the cover, which has no text: wait for the footer instead.
        XCTAssertTrue(waitFor("value CONTAINS 'percent read'", [], app.descendants(matching: .any)["progress"], 20))
        for _ in 0..<3 { turn(app) }
        let place = try XCTUnwrap(saved(), "turns saved")
        let reading = page(app).label

        // Search: typing and reading results move nothing and save nothing.
        controls(app)
        shot("20-controls")
        app.buttons["search"].tap()
        let field = app.textFields["search-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("white whale")
        // The Simulator's one-time keyboard tip covers the results.
        let tip = app.buttons["Continue"]
        if tip.waitForExistence(timeout: 2) { tip.tap() }
        let status = app.staticTexts["search-status"]
        XCTAssertTrue(waitFor("label CONTAINS 'matches'", [], status, 15), status.label)
        XCTAssertTrue(app.buttons["search-hit-6"].waitForExistence(timeout: 5))
        shot("21-search-results")
        XCTAssertEqual(saved(), place, "searching saves nothing")

        // Clearing removes every row at once; typing again brings rows for the new text only.
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "white whale".count))
        XCTAssertFalse(app.buttons["search-hit-0"].exists, "no rows once the field is empty")
        XCTAssertTrue(waitFor("label == 'Type two or more letters.'", [], status, 2), status.label)
        field.typeText("white whale")
        XCTAssertTrue(waitFor("label CONTAINS 'matches'", [], status, 15), status.label)

        // Scroll the rows while the keyboard is up, then pick a lower copy of the phrase.
        let lower = app.buttons["search-hit-12"]
        // Drag on the rows above the keyboard; the middle of the list lies under the keyboard.
        for _ in 0..<8 where !lower.isHittable {
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
            from.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)))
        }
        XCTAssertTrue(lower.isHittable)
        shot("21b-search-scrolled")
        XCTAssertEqual(saved(), place, "scrolling saves nothing")
        lower.tap()
        let back = app.buttons["return"]
        XCTAssertTrue(back.waitForExistence(timeout: 10))
        XCTAssertTrue(waitFor("label CONTAINS[c] 'white whale'", [], page(app)))
        let jumped = try XCTUnwrap(saved())
        XCTAssertNotEqual(jumped, place, "picking a match saves")
        XCTAssertTrue(back.label.contains("Back to"), back.label)
        sleep(1)
        XCTAssertLessThanOrEqual(page(app).frame.maxY, back.frame.minY, "the way back sits below the page, not over it")
        XCTAssertEqual(saved(), jumped, "making room for the way back reflows and saves nothing")
        XCTAssertTrue(waitFor("label CONTAINS[c] 'white whale'", [], page(app)), "the match stays on the page after the reflow")
        shot("22-match-marked")

        // Turns and rotation keep the way back. Rotation saves nothing.
        turn(app)
        turn(app)
        let turned = saved()
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(4)
        XCTAssertTrue(back.exists, "the way back survives turns and reflow")
        XCTAssertLessThanOrEqual(page(app).frame.maxY, back.frame.minY)
        XCTAssertEqual(saved(), turned, "rotation saves nothing")
        shot("23-way-back-after-turns-and-reflow")

        // Return reopens the same passage in the current layout and saves it.
        back.tap()
        XCTAssertTrue(waitFor("exists == false", [], back))
        XCTAssertEqual(saved(), place, "Return saves the passage it reopens")
        shot("24-returned-landscape")
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(waitFor("label == %@", [reading], page(app)), "in portrait it is the page that was left")
        shot("25-returned-portrait")

        // Contents: opening the list moves nothing; picking a chapter jumps there and saves.
        controls(app)
        app.buttons["contents"].tap()
        let chapter = app.buttons["contents-14"]
        for _ in 0..<6 where !chapter.waitForExistence(timeout: 1) { app.swipeUp() }
        XCTAssertTrue(chapter.exists)
        shot("26-contents")
        XCTAssertEqual(saved(), place)
        chapter.tap()
        XCTAssertTrue(back.waitForExistence(timeout: 10))
        XCTAssertTrue(waitFor("label CONTAINS 'A Bosom Friend'", [], page(app)), page(app).label)
        let chapterPlace = try XCTUnwrap(saved())
        XCTAssertNotEqual(chapterPlace, place)
        shot("27-contents-jump")
        // Dismissing the way back gives its row to the page: the same passage stays at the top and nothing saves.
        let short = page(app).label
        app.buttons["return-drop"].tap()
        XCTAssertTrue(waitFor("exists == false", [], back))
        XCTAssertTrue(waitFor("label != %@", [short], page(app)), "the page grew into the strip's row")
        XCTAssertTrue(page(app).label.hasPrefix(String(short.prefix(80))), "the same passage stays at the top")
        XCTAssertEqual(saved(), chapterPlace, "dismissing the way back saves nothing")
        let chapterPage = page(app).label

        // Relaunch with only the local copy: the jumped place comes back. The way back lasts one session.
        app.terminate()
        app = launch()
        if !page(app).waitForExistence(timeout: 5) {
            XCTAssertTrue(app.buttons["continue"].waitForExistence(timeout: 10))
            app.buttons["continue"].tap()
        }
        XCTAssertTrue(waitFor("label == %@", [chapterPage], page(app), 20))
        XCTAssertEqual(saved(), chapterPlace, "reopening saves nothing")
        XCTAssertFalse(app.buttons["return"].exists)
        shot("28-relaunched")
    }
}
