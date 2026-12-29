import XCTest

/// Drives the installed app in the Simulator with the real engine and real EPUBs:
/// import from Files, read with tap turns, reflow, return to the library, relaunch and resume.
/// Needs these files in Files › On My iPhone: war-and-peace.epub, moby-dick.epub, hiawatha.epub, notes.pdf, broken.epub
/// (see ios/README.md). SANGUINE_UI_HOME isolates the library; SANGUINE_UI_SHOTS keeps screenshots.
final class ReadingFlowUITests: XCTestCase {
    private var shots: String { ProcessInfo.processInfo.environment["SANGUINE_UI_SHOTS"] ?? "" }
    private var home: String { ProcessInfo.processInfo.environment["SANGUINE_UI_HOME"] ?? NSTemporaryDirectory() + "sanguine-ui" }

    override func setUp() { continueAfterFailure = false }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["SANGUINE_HOME"] = home
        app.launch()
        return app
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        // The whole screen, so landscape captures keep their orientation.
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

    private func page(_ app: XCUIApplication) -> XCUIElement { app.descendants(matching: .any)["page"].firstMatch }
    private func progress(_ app: XCUIApplication) -> XCUIElement { app.descendants(matching: .any)["progress"].firstMatch }

    /// Taps a third of the page and waits for the page text to change, or for the edge note.
    private func tap(_ app: XCUIApplication, x: CGFloat) {
        let before = page(app).label
        page(app).coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.5)).tap()
        let changed = NSPredicate(format: "label != %@", before)
        _ = XCTWaiter.wait(for: [expectation(for: changed, evaluatedWith: page(app))], timeout: 5)
    }

    private func pick(_ app: XCUIApplication, _ names: [String]) {
        app.buttons["add"].firstMatch.tap()
        let browse = app.buttons["Browse"].firstMatch
        XCTAssertTrue(browse.waitForExistence(timeout: 10))
        browse.tap()
        let phone = app.staticTexts["On My iPhone"].firstMatch
        if phone.waitForExistence(timeout: 3) && !app.navigationBars.staticTexts["On My iPhone"].exists { phone.tap() }
        for name in names {
            let file = app.cells.containing(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
            XCTAssertTrue(file.waitForExistence(timeout: 10), name)
            file.tap()
        }
        app.buttons["Open"].firstMatch.tap()
    }

    func testImportReadTurnAndResumeAfterRelaunch() throws {
        try? FileManager.default.removeItem(atPath: home)
        var app = launch()
        XCTAssertTrue(app.staticTexts["NO BOOKS YET"].waitForExistence(timeout: 10))
        shot(app, "01-library-empty")

        // Import: two books, one PDF, one damaged file. Each file is reported once.
        pick(app, ["war-and-peace", "moby-dick", "hiawatha", "notes", "broken"])
        XCTAssertTrue(app.staticTexts["Added 3 of 5 files"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["Not an EPUB"].exists)
        XCTAssertTrue(app.staticTexts["Damaged"].exists)
        shot(app, "02-import-summary")
        app.buttons["Done"].tap()

        // Open War and Peace from the library list.
        let book = app.buttons.containing(NSPredicate(format: "label CONTAINS 'War and Peace'")).firstMatch
        XCTAssertTrue(book.waitForExistence(timeout: 5))
        shot(app, "03-library-two-books")
        book.tap()
        XCTAssertTrue(page(app).waitForExistence(timeout: 20))
        XCTAssertTrue(progress(app).waitForExistence(timeout: 20))
        _ = XCTWaiter.wait(for: [expectation(for: NSPredicate(format: "label != 'Page'"), evaluatedWith: page(app))], timeout: 20)
        let first = page(app).label
        shot(app, "04-reader-first-page")

        // Back at the first page, the left third stays put and says so.
        tap(app, x: 0.15)
        XCTAssertEqual(page(app).label, first)
        XCTAssertTrue((progress(app).value as? String ?? "").contains("Start of book"), "\(String(describing: progress(app).value))")

        // Turn into the novel with the right third, then one back with the left third.
        for _ in 0..<30 { tap(app, x: 0.85) }
        let ahead = page(app).label
        tap(app, x: 0.15)
        let reading = page(app).label
        XCTAssertNotEqual(reading, ahead)
        XCTAssertNotEqual(reading, first)
        let percent = progress(app).value as? String ?? ""
        XCTAssertTrue(percent.contains("percent read"), percent)
        XCTAssertTrue(percent.lowercased().contains("chapter"), "the chapter is spoken with the progress: \(percent)")
        shot(app, "05-reader-after-turns")

        // Reflow: landscape and back shows the same page. Reflow saves nothing.
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(5)
        shot(app, "06-reader-landscape")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        _ = XCTWaiter.wait(for: [expectation(for: NSPredicate(format: "label == %@", reading), evaluatedWith: page(app))], timeout: 10)
        XCTAssertEqual(page(app).label, reading, "returning to portrait shows the same page")

        // The middle third shows the controls; Library goes back home with War and Peace to continue.
        page(app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["library"].waitForExistence(timeout: 5))
        shot(app, "07-reader-controls")
        app.buttons["library"].tap()
        XCTAssertTrue(app.buttons["continue"].waitForExistence(timeout: 5))
        shot(app, "08-library-continue")

        // Relaunch with nothing but the local copy: the same page comes back.
        app.terminate()
        app = launch()
        if !page(app).waitForExistence(timeout: 5) {
            XCTAssertTrue(app.buttons["continue"].waitForExistence(timeout: 10))
            app.buttons["continue"].tap()
        }
        _ = XCTWaiter.wait(for: [expectation(for: NSPredicate(format: "label == %@", reading), evaluatedWith: page(app))], timeout: 20)
        XCTAssertEqual(page(app).label, reading, "relaunch resumes at the last turned page")
        XCTAssertEqual(progress(app).value as? String, percent)
        shot(app, "09-reader-resumed")

        // Verse: Hiawatha keeps its lines, left aligned.
        page(app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["library"].waitForExistence(timeout: 5))
        app.buttons["library"].tap()
        let poem = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Hiawatha'")).firstMatch
        XCTAssertTrue(poem.waitForExistence(timeout: 5))
        poem.tap()
        XCTAssertTrue(page(app).waitForExistence(timeout: 20))
        _ = XCTWaiter.wait(for: [expectation(for: NSPredicate(format: "label != 'Page'"), evaluatedWith: page(app))], timeout: 20)
        tap(app, x: 0.85)
        tap(app, x: 0.85)
        XCTAssertTrue(page(app).label.contains("Nawadaha"), page(app).label)
        shot(app, "10-reader-verse")
    }
}
