import XCTest

/// Drives highlights and notes in the Simulator with the real engine. SANGUINE_UI_HOME must hold a library with
/// unicode.epub (see the patch notes); SANGUINE_UI_SHOTS keeps screenshots.
final class HighlightFlowUITests: XCTestCase {
    private var env: [String: String] { ProcessInfo.processInfo.environment }
    private var shots: String { env["SANGUINE_UI_SHOTS"] ?? "" }

    override func setUp() { continueAfterFailure = false }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["SANGUINE_HOME"] = env["SANGUINE_UI_HOME"] ?? ""
        app.launch()
        return app
    }

    private func shot(_ name: String) {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        let a = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        a.name = name; a.lifetime = .keepAlways; add(a)
        if !shots.isEmpty {
            try? FileManager.default.createDirectory(atPath: shots, withIntermediateDirectories: true)
            try? png.write(to: URL(fileURLWithPath: shots).appendingPathComponent("\(name).png"))
        }
    }

    private func page(_ app: XCUIApplication) -> XCUIElement { app.descendants(matching: .any)["page"].firstMatch }
    private func el(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    private func openBook(_ app: XCUIApplication) {
        if !page(app).waitForExistence(timeout: 3) {
            let resume = app.buttons["Continue reading"].firstMatch
            let book = resume.waitForExistence(timeout: 3) ? resume : app.staticTexts["Unicode Passages"].firstMatch
            XCTAssertTrue(book.waitForExistence(timeout: 10))
            book.tap()
        }
        XCTAssertTrue(page(app).waitForExistence(timeout: 20))
        _ = XCTWaiter.wait(for: [expectation(for: NSPredicate(format: "label CONTAINS 'Café'"), evaluatedWith: page(app))], timeout: 20)
        sleep(1)
    }

    /// The first paragraph sits just below the chapter heading.
    private func passage(_ app: XCUIApplication) -> XCUICoordinate {
        page(app).coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.14))
    }

    func testHighlightNoteFindEditDeleteAndRelaunch() throws {
        var app = launch()
        openBook(app)
        shot("h01-page")

        // A tap still turns: the right third moves on and the left third comes back.
        let before = page(app).label
        page(app).coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        _ = XCTWaiter.wait(for: [expectation(for: NSPredicate(format: "label != %@", before), evaluatedWith: page(app))], timeout: 5)
        XCTAssertNotEqual(page(app).label, before, "a tap still turns")
        page(app).coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).tap()
        _ = XCTWaiter.wait(for: [expectation(for: NSPredicate(format: "label == %@", before), evaluatedWith: page(app))], timeout: 5)

        // Press and hold selects the sentence; the bar offers colours.
        passage(app).press(forDuration: 0.9)
        XCTAssertTrue(el(app, "highlight-bar").waitForExistence(timeout: 5))
        shot("h02-selection")
        // Turns wait while a selection is open.
        let held = page(app).label
        page(app).coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.9)).tap()
        XCTAssertFalse(el(app, "highlight-bar").waitForExistence(timeout: 1), "a tap closes the selection")
        XCTAssertEqual(page(app).label, held, "and does not turn")

        passage(app).press(forDuration: 0.9)
        XCTAssertTrue(el(app, "hl-yellow").waitForExistence(timeout: 5))
        el(app, "hl-yellow").tap()
        XCTAssertTrue(app.staticTexts["Highlighted."].waitForExistence(timeout: 5))
        shot("h03-highlighted")

        // Press and hold the highlight: note.
        sleep(1)
        passage(app).press(forDuration: 0.9)
        XCTAssertTrue(el(app, "hl-delete").waitForExistence(timeout: 5), "the highlight's bar")
        el(app, "hl-note").tap()
        let field = el(app, "hl-note-text")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("Twice the same café, once decomposed")
        shot("h04-note")
        el(app, "hl-note-save").tap()
        XCTAssertTrue(app.staticTexts["Note saved."].waitForExistence(timeout: 5))

        // Change the colour.
        sleep(3)
        passage(app).press(forDuration: 0.9)
        XCTAssertTrue(el(app, "hl-green").waitForExistence(timeout: 5))
        el(app, "hl-green").tap()

        // A second highlight, found in the list by an accent-free query.
        page(app).coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.42)).press(forDuration: 0.9)
        XCTAssertTrue(el(app, "hl-purple").waitForExistence(timeout: 5))
        el(app, "hl-purple").tap()
        sleep(1)
        shot("h05-two-marks")

        // Reflow: rotate; marks follow the new lines.
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)
        shot("h06-landscape")
        XCUIDevice.shared.orientation = .portrait
        sleep(3)

        // Relaunch: marks and note are still there.
        app.terminate()
        app = launch()
        openBook(app)
        shot("h07-relaunch")

        page(app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(el(app, "highlights").waitForExistence(timeout: 5))
        el(app, "highlights").tap()
        XCTAssertTrue(el(app, "hl-count").waitForExistence(timeout: 5))
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "hl-row").count, 2)
        shot("h08-list")
        let find = el(app, "hl-find")
        find.tap()
        find.typeText("decomposed")
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "hl-row").count, 1, "find matches the note")
        shot("h09-find")
        app.buttons["Clear"].tap()
        find.typeText("cafe")
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "hl-row").count, 1, "find ignores the accent")

        // Delete from the list, then undo, then delete again.
        let row = el(app, "hl-row")
        row.swipeLeft()
        app.buttons["Delete"].firstMatch.tap()
        XCTAssertTrue(el(app, "hl-undo").waitForExistence(timeout: 5))
        shot("h10-deleted")
        el(app, "hl-undo").tap()
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "hl-row").count, 1, "undo restores it")
        el(app, "hl-row").swipeLeft()
        app.buttons["Delete"].firstMatch.tap()
        app.buttons["Clear"].tap()
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "hl-row").count, 1)

        // Open the remaining highlight's passage.
        el(app, "hl-row").tap()
        XCTAssertTrue(page(app).waitForExistence(timeout: 10))
        sleep(2)
        shot("h11-opened")
    }
}
