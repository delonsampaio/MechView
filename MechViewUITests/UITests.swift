import XCTest

/// Smoke tests for the report flow. Each test launches the app with a canned fixture
/// (`-UITestFixture <name>`), so nothing here touches the network, the key or the photo library.
@MainActor
final class UITests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    // MARK: Tests

    func testPlaygroundOpensOnLongPressOfHomeTitle() {
        let app = launch(fixture: "report-mixed")
        let title = app.descendants(matching: .any).matching(identifier: "home.title").firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 10), "The Home title should be on screen")
        title.press(forDuration: 1.5)

        let playground = app.descendants(matching: .any).matching(identifier: "playground.root").firstMatch
        XCTAssertTrue(playground.waitForExistence(timeout: 10), "A long press on the title opens the Playground")
        XCTAssertTrue(
            app.descendants(matching: .any).matching(identifier: "playground.instruction").firstMatch
                .waitForExistence(timeout: 5),
            "The system instruction editor is shown")
        capture("playground-top")

        let rerun = app.descendants(matching: .any).matching(identifier: "playground.rerun").firstMatch
        scrollUntil(app, rerun.exists)
        XCTAssertTrue(rerun.exists, "Re-run Pass 1 is offered")

        let findings = app.descendants(matching: .any).matching(identifier: "playground.findingCount").firstMatch
        scrollUntil(app, findings.exists && findings.isHittable)
        XCTAssertTrue(findings.exists, "The fixture run's last Pass 1 result is shown")
        capture("playground-result")

        app.buttons["playground.done"].tap()
        XCTAssertTrue(
            app.descendants(matching: .any).matching(identifier: "home.runRow").firstMatch.waitForExistence(timeout: 5),
            "Done returns to Home")
    }

    func testHomeListShowsFixtureRun() {
        let app = launch(fixture: "report-mixed")
        let row = app.descendants(matching: .any).matching(identifier: "home.runRow").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "The fixture run should be listed")
        XCTAssertEqual(
            app.descendants(matching: .any).matching(identifier: "home.runRow").count, 1,
            "Exactly one fixture run")
        XCTAssertTrue(row.label.contains("3 findings"), "Row should show the finding count, got: \(row.label)")
        XCTAssertTrue(row.label.contains("Urgent"), "Row should show the worst severity, got: \(row.label)")
        XCTAssertTrue(row.label.contains("Ready"), "A finished run is Ready, got: \(row.label)")
        // Fixture mode never shows the missing-key banner.
        XCTAssertFalse(app.descendants(matching: .any)["home.keyBanner"].exists)
        capture("home")
    }

    func testReportShowsCardsInSeverityOrder() {
        let app = launch(fixture: "report-mixed")
        openFirstRun(in: app)

        let cards = app.descendants(matching: .any).matching(identifier: "report.card")
        XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 10), "The report should show cards")
        let first = cards.element(boundBy: 0)
        XCTAssertTrue(first.staticTexts["Urgent"].exists, "The first card must be the red one")
        XCTAssertTrue(first.staticTexts["Front brake pads"].exists)
        XCTAssertTrue(first.images["Frame showing Front brake pads"].waitForExistence(timeout: 10),
                      "The red card shows its annotated frame")
        capture("report-top")

        // The yellow card has no measured value and a very long summary.
        let longSummary = app.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Both rear tires")).firstMatch
        scrollUntil(app, longSummary.exists || cards.count == 3)
        let yellow = cards.containing(.staticText, identifier: "Rear tires").firstMatch
        XCTAssertTrue(yellow.waitForExistence(timeout: 5), "The yellow card should exist")
        XCTAssertTrue(yellow.staticTexts["Monitor"].exists)
        XCTAssertTrue(yellow.staticTexts["Measured: \u{2014}"].exists, "A nil measured value shows a dash")
        XCTAssertTrue(longSummary.exists, "The long customer summary should be on screen")

        // Scroll to the end: the last card is the green one, and the screen stays up.
        scrollUntil(app, cards.count == 3 && cards.element(boundBy: 2).staticTexts["Good"].exists)
        XCTAssertEqual(cards.count, 3)
        let last = cards.element(boundBy: 2)
        XCTAssertTrue(last.staticTexts["Good"].exists, "The last card must be the green one")
        XCTAssertTrue(last.staticTexts["Battery"].exists)
        XCTAssertTrue(last.staticTexts["Arrow not placed"].exists, "hasArrow == false shows the note")
        XCTAssertFalse(first.staticTexts["Arrow not placed"].exists, "The red card has an arrow")
        XCTAssertEqual(app.state, .runningForeground, "The app survived scrolling the long report")
        app.swipeUp()
        app.swipeUp()
        capture("report-bottom")
    }

    func testEmptyReportShowsNoFindingsMessage() {
        let app = launch(fixture: "report-empty")
        openFirstRun(in: app)

        let empty = app.descendants(matching: .any).matching(identifier: "report.empty").firstMatch
        XCTAssertTrue(empty.waitForExistence(timeout: 10), "An empty report should say so")
        XCTAssertTrue(empty.label.contains("No findings were detected"), "Got: \(empty.label)")
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "report.card").count, 0)
        capture("empty")
    }

    func testFailedRunShowsReadableMessageAndRetryButton() {
        let app = launch(fixture: "run-failed")
        openFirstRun(in: app)

        let status = app.staticTexts["processing.status"]
        XCTAssertTrue(status.waitForExistence(timeout: 10))
        XCTAssertEqual(status.label, "Something went wrong")
        let message = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "The Gemini service is rate-limiting this key")).firstMatch
        XCTAssertTrue(message.exists, "The readable failure message should be on screen")
        let retry = app.buttons["processing.retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        XCTAssertTrue(retry.isHittable, "Retry must be tappable")
        XCTAssertFalse(app.buttons["processing.openReport"].exists, "A failed run with no report has nothing to open")
        capture("failed")

        retry.tap()
        let moved = expectation(
            for: NSPredicate(format: "label != %@", "Something went wrong"), evaluatedWith: status)
        wait(for: [moved], timeout: 10)
        XCTAssertEqual(status.label, "Analyzing the video\u{2026}", "Retry resumes from the upload stage")
        XCTAssertFalse(app.buttons["processing.retry"].exists, "The failure card goes away once the run restarts")
        capture("failed-after-retry")
    }

    func testPartialRunShowsRetryBanner() {
        let app = launch(fixture: "run-partial")
        let row = app.descendants(matching: .any).matching(identifier: "home.runRow").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        XCTAssertTrue(row.label.contains("Partial"), "A partly failed run is marked Partial, got: \(row.label)")
        row.tap()

        let banner = app.staticTexts["Some arrows couldn't be placed."]
        XCTAssertTrue(banner.waitForExistence(timeout: 10), "The partial banner should be shown")
        XCTAssertTrue(app.buttons["processing.retry"].isHittable, "Retry must be tappable")
        XCTAssertTrue(app.buttons["processing.openReport"].exists, "The partial report can still be opened")
        capture("partial")
    }

    // MARK: Helpers

    private func launch(fixture: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestFixture", fixture]
        app.launch()
        return app
    }

    private func openFirstRun(in app: XCUIApplication) {
        let row = app.descendants(matching: .any).matching(identifier: "home.runRow").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "The fixture run should be listed")
        row.tap()
    }

    /// Swipes up (at most 8 times) until `condition` holds. The condition is re-read after each swipe.
    private func scrollUntil(_ app: XCUIApplication, _ condition: @autoclosure () -> Bool) {
        var swipes = 0
        while !condition() && swipes < 8 {
            app.swipeUp()
            swipes += 1
        }
    }

    /// Attaches a screenshot to the result, and writes it as `<dir>/<test>-<label>.png` when
    /// `MECHVIEW_SCREENSHOT_DIR` is set.
    private func capture(_ label: String) {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = label
        attachment.lifetime = .keepAlways
        add(attachment)

        guard let dir = ProcessInfo.processInfo.environment["MECHVIEW_SCREENSHOT_DIR"], !dir.isEmpty else { return }
        let testName = name.split(separator: " ").last.map { String($0.dropLast()) } ?? "test"
        let folder = URL(fileURLWithPath: dir, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try shot.pngRepresentation.write(to: folder.appendingPathComponent("\(testName)-\(label).png"))
        } catch {
            XCTFail("Could not write the screenshot: \(error)")
        }
    }
}
