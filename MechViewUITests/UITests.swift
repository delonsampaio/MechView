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

        // Pickers, steppers and the thinking control carry identifiers (Gemini 4 default: a level picker).
        for id in ["playground.fpsStepper", "playground.pass1Thinking", "playground.pass2Thinking",
                   "playground.mediaResolution", "playground.concurrency"] {
            let element = app.descendants(matching: .any).matching(identifier: id).firstMatch
            nudgeUntil(app, element.exists)
            XCTAssertTrue(element.exists, "\(id) should be on screen")
        }

        let rerun = app.descendants(matching: .any).matching(identifier: "playground.rerun").firstMatch
        scrollUntil(app, rerun.exists)
        XCTAssertTrue(rerun.exists, "Re-run Pass 1 is offered")

        let findings = app.descendants(matching: .any).matching(identifier: "playground.findingCount").firstMatch
        scrollUntil(app, findings.exists && findings.isHittable)
        XCTAssertTrue(findings.exists, "The fixture run's last Pass 1 result is shown")
        capture("playground-result")

        // Reset all settings asks first; Cancel changes nothing.
        let resetAll = app.buttons["playground.resetAll"]
        scrollUntil(app, resetAll.exists && resetAll.isHittable)
        XCTAssertTrue(resetAll.exists, "Reset all settings is offered")
        resetAll.tap()
        let confirm = app.descendants(matching: .any).matching(identifier: "playground.resetAllConfirm").firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "A confirmation is shown before resetting")
        // Newer iOS shows it as a popover (dismissed by tapping outside), older as a sheet with Cancel.
        let cancel = app.buttons["Cancel"]
        if cancel.exists {
            cancel.tap()
        } else {
            app.otherElements["PopoverDismissRegion"].firstMatch.tap()
        }
        XCTAssertFalse(confirm.waitForExistence(timeout: 2), "Dismissing the confirmation resets nothing")
        XCTAssertTrue(resetAll.waitForExistence(timeout: 5), "Still in the Playground after Cancel")

        app.buttons["playground.done"].tap()
        XCTAssertTrue(
            app.descendants(matching: .any).matching(identifier: "home.runRow").firstMatch.waitForExistence(timeout: 5),
            "Done returns to Home")
    }

    func testHomeListShowsFixtureRun() {
        let app = launch(fixture: "report-mixed")
        let rows = app.buttons.matching(identifier: "home.runRow")
        let row = rows.firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "The fixture run should be listed")
        XCTAssertEqual(rows.count, 1, "Exactly one fixture run")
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
        XCTAssertTrue(first.buttons["Open photo of Front brake pads"].waitForExistence(timeout: 10),
                      "The red card shows its annotated frame")
        XCTAssertTrue(
            app.descendants(matching: .any).matching(identifier: "report.header").firstMatch.exists,
            "The counts header is shown")
        XCTAssertTrue(
            app.descendants(matching: .any).matching(identifier: "report.date").firstMatch.exists,
            "The inspection date is shown")
        XCTAssertTrue(first.staticTexts["Measured: 2 mm"].exists, "A spoken measurement is shown")

        // The words the mechanic said open and close in place.
        let words = first.buttons["Mechanic's words"]
        XCTAssertTrue(words.exists, "Each card has a Mechanic's words disclosure")
        XCTAssertTrue(
            app.descendants(matching: .any).matching(identifier: "report.transcript").firstMatch.exists,
            "The disclosure has an identifier")
        let transcript = app.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Front pads are down to about two")).firstMatch
        XCTAssertFalse(transcript.exists, "Collapsed by default")
        words.tap()
        XCTAssertTrue(transcript.waitForExistence(timeout: 5), "Tapping shows the transcript")
        capture("report-top")

        // The yellow card has no measured value and a very long summary.
        let longSummary = app.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Both rear tires")).firstMatch
        scrollUntil(app, longSummary.exists || cards.count == 3)
        let yellow = cards.containing(.staticText, identifier: "Rear tires").firstMatch
        XCTAssertTrue(yellow.waitForExistence(timeout: 5), "The yellow card should exist")
        XCTAssertTrue(yellow.staticTexts["Monitor"].exists)
        XCTAssertFalse(
            yellow.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Measured")).firstMatch.exists,
            "A nil measured value omits the line")
        XCTAssertTrue(longSummary.exists, "The long customer summary should be on screen")

        // Scroll to the end: the last card is the green one, and the screen stays up.
        scrollUntil(app, cards.count == 3 && cards.element(boundBy: 2).staticTexts["Good"].exists)
        XCTAssertEqual(cards.count, 3)
        let last = cards.element(boundBy: 2)
        XCTAssertTrue(last.staticTexts["Good"].exists, "The last card must be the green one")
        XCTAssertTrue(last.staticTexts["Battery"].exists)
        XCTAssertTrue(last.staticTexts["Photo shown without an arrow."].exists, "hasArrow == false shows the note")
        XCTAssertFalse(first.staticTexts["Photo shown without an arrow."].exists, "The red card has an arrow")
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
        XCTAssertTrue(empty.label.contains("No findings were recorded from this video"), "Got: \(empty.label)")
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
            NSPredicate(format: "label CONTAINS %@", "The report service is busy right now")).firstMatch
        XCTAssertTrue(message.exists, "The readable failure message should be on screen")
        let retry = app.buttons["processing.retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        XCTAssertTrue(retry.isHittable, "Try again must be tappable")
        XCTAssertFalse(app.buttons["processing.openReport"].exists, "A failed run with no report has nothing to open")
        capture("failed")

        retry.tap()
        let moved = expectation(
            for: NSPredicate(format: "label != %@", "Something went wrong"), evaluatedWith: status)
        wait(for: [moved], timeout: 10)
        XCTAssertEqual(status.label, "Writing up your notes\u{2026}", "Try again resumes from the upload stage")
        XCTAssertFalse(app.buttons["processing.retry"].exists, "The failure card goes away once the run restarts")
        capture("failed-after-retry")
    }

    func testPartialRunShowsRetryBanner() {
        let app = launch(fixture: "run-partial")
        let row = app.descendants(matching: .any).matching(identifier: "home.runRow").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        XCTAssertTrue(row.label.contains("Partial"), "A partly failed run is marked Partial, got: \(row.label)")
        row.tap()

        let status = app.staticTexts["processing.status"]
        XCTAssertTrue(status.waitForExistence(timeout: 10))
        XCTAssertEqual(status.label, "Report ready (some arrows missing)", "A report exists: no red \"Something went wrong\"")
        let banner = app.staticTexts["You can open the report now, or try again to place the missing arrows."]
        XCTAssertTrue(banner.waitForExistence(timeout: 10), "The partial banner should be shown")
        XCTAssertTrue(app.buttons["processing.retry"].isHittable, "Try again must be tappable")
        let openReport = app.buttons["processing.openReport"]
        XCTAssertTrue(openReport.exists, "The partial report can still be opened")
        XCTAssertLessThan(
            openReport.frame.minY, app.buttons["processing.retry"].frame.minY, "Reading the report comes first")
        XCTAssertGreaterThan(openReport.frame.minY, app.frame.midY, "Within thumb reach")
        capture("partial")

        openReport.tap()
        XCTAssertTrue(
            app.descendants(matching: .any).matching(identifier: "report.header").firstMatch.waitForExistence(timeout: 10),
            "Open report shows the partial run's report")
        XCTAssertEqual(
            app.descendants(matching: .any).matching(identifier: "report.card").count, 2,
            "The partial fixture's report has two findings")
    }

    func testBrokenReportShowsAnError() {
        let app = launch(fixture: "report-broken")
        openFirstRun(in: app)
        XCTAssertTrue(
            app.descendants(matching: .any).matching(identifier: "report.error").firstMatch.waitForExistence(timeout: 10),
            "A report that cannot be read shows an error, not a blank screen")
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "report.card").count, 0)
    }

    func testMissingKeyShowsBannerAndDisablesImport() {
        let app = launch(fixture: "key-missing")
        let banner = app.descendants(matching: .any).matching(identifier: "home.keyBanner").firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 10), "The missing-key banner is shown")
        XCTAssertTrue(banner.label.contains("API key"), "Got: \(banner.label)")
        let newInspection = app.descendants(matching: .any).matching(identifier: "home.newInspection").firstMatch
        XCTAssertTrue(newInspection.exists)
        XCTAssertFalse(newInspection.isEnabled, "Importing is disabled without a key")
        capture("key-banner")
    }

    func testVehicleSheetLooksUpAndShowsRecalls() {
        let app = launch(fixture: "vehicle-ready")
        openFirstRun(in: app)

        let add = app.buttons["report.addVehicle"]
        XCTAssertTrue(add.waitForExistence(timeout: 10), "The report should offer to add a vehicle")
        add.tap()

        let field = app.textFields["vehicle.vinField"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), "The vehicle sheet should show the VIN field")
        field.tap()
        field.typeText("1HGCM82633A004352")

        let lookUp = app.buttons["vehicle.lookUp"]
        XCTAssertTrue(lookUp.waitForExistence(timeout: 5))
        XCTAssertEqual(lookUp.label, "Look up vehicle", "A full valid VIN uses the normal look-up")
        lookUp.tap()

        let card = app.descendants(matching: .any).matching(identifier: "vehicle.card").firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10), "A decoded vehicle should show its card")
        XCTAssertTrue(card.staticTexts["Vehicle 2011 BMW X3"].exists, "The card is headed by year, make and model")
        XCTAssertTrue(carVIN(in: app, "1HGCM82633A004352").exists, "The card shows the VIN")
        XCTAssertFalse(field.exists, "The entry controls are put away once the car is looked up")
        XCTAssertFalse(app.buttons["vehicle.lookUp"].exists, "No look-up button for the car just looked up")

        // Edit swaps the car card and recalls for the entry controls; Cancel brings them back.
        let edit = app.buttons["vehicle.change"]
        XCTAssertTrue(edit.exists && edit.isHittable, "Edit is on the card, without scrolling")
        XCTAssertEqual(edit.label, "Edit vehicle")
        XCTAssertGreaterThan(edit.frame.width, card.frame.width * 0.8, "A full-width button")
        capture("vehicle-card")
        edit.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let recalls = app.descendants(matching: .any).matching(identifier: "vehicle.recallsHeader").firstMatch
        XCTAssertFalse(recalls.exists, "No recalls while editing")
        XCTAssertFalse(card.exists, "The full card is put away")
        XCTAssertTrue(app.staticTexts["vehicle.current"].exists, "One line says which car is being edited")
        XCTAssertFalse(app.buttons["vehicle.lookUp"].exists, "Nothing to look up until the VIN changes")

        // Both buttons stay in view above the keyboard.
        field.tap()
        field.typeText(XCUIKeyboardKey.delete.rawValue)
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        for id in ["vehicle.lookUp", "vehicle.override"] {
            let button = app.buttons[id]
            XCTAssertTrue(button.waitForExistence(timeout: 5) && button.isHittable, "\(id) can be tapped")
            XCTAssertLessThanOrEqual(button.frame.maxY, keyboard.frame.minY, "\(id) is above the keyboard")
        }
        capture("vehicle-change")
        app.buttons["vehicle.changeCancel"].tap()
        XCTAssertFalse(field.waitForExistence(timeout: 2), "Cancel closes the entry controls")
        XCTAssertTrue(carVIN(in: app, "1HGCM82633A004352").exists, "Cancel keeps the car")

        let note = "Recalls NHTSA lists for this model year (not confirmed for this specific vehicle). "
            + "Check the VIN at nhtsa.gov/recalls."
        let noteText = app.staticTexts.containing(NSPredicate(format: "label == %@", note)).firstMatch
        scrollUntil(app, noteText.exists && noteText.isHittable)
        XCTAssertTrue(noteText.waitForExistence(timeout: 5), "The recalls note should be shown verbatim")

        let rows = app.descendants(matching: .any).matching(identifier: "vehicle.recallRow")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(rows.count, 2, "The fixture lists two recalls")
        let parkOutside = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@", "Park outside")).firstMatch
        XCTAssertTrue(parkOutside.exists, "Park outside shows in the collapsed row, not only in the disclosure")
        scrollUntil(app, rows.element(boundBy: 1).frame.maxY < app.frame.maxY - 40)
        capture("vehicle-recalls")

        // The Home list now says which car the report is for.
        app.buttons["vehicle.done"].tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let named = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == %@ AND label CONTAINS %@", "home.runRow", "2011 BMW X3")).firstMatch
        XCTAssertTrue(named.waitForExistence(timeout: 10), "The list row names the car")
        capture("home-vehicle")
    }

    // MARK: VIN scan

    func testFindVINInVideoFillsTheField() {
        let app = launch(fixture: "vin-scan-ready")
        openFirstRun(in: app)
        openVehicleSheet(in: app)
        capture("scan-sheet")

        chooseScanItem("vehicle.scanFindInVideo", label: "Find VIN in video", in: app)
        let candidates = app.descendants(matching: .any).matching(identifier: "vehicle.scanCandidate")
        XCTAssertTrue(candidates.firstMatch.waitForExistence(timeout: 10), "The search offers candidates")
        XCTAssertEqual(candidates.count, 2, "The fixture finds two VINs")
        XCTAssertEqual(
            app.descendants(matching: .any).matching(identifier: "vehicle.scanVerifyBadge").count, 1,
            "Only the swapped read asks for a check")
        capture("scan-candidates")

        XCTAssertEqual(app.buttons.matching(identifier: "vehicle.scanUse").count, 1, "Only the clean read has Use")
        app.buttons["vehicle.scanUse"].tap()
        let card = app.descendants(matching: .any).matching(identifier: "vehicle.card").firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10), "One tap looks a clean VIN up")
        XCTAssertFalse(candidates.firstMatch.exists, "The list closes after a pick")
        XCTAssertFalse(app.buttons["vehicle.lookUp"].exists, "Nothing left to look up")
        XCTAssertTrue(carVIN(in: app, "1HGCM82633A004352").exists, "The picked VIN is the car's")
        XCTAssertFalse(
            app.descendants(matching: .any)["vehicle.scanVerifyNote"].exists, "A barcode read needs no check note")
        capture("scan-picked")
    }

    func testFoundVINLineOpensTheSheetWithCandidates() {
        let app = launch(fixture: "vin-scan-ready")
        openFirstRun(in: app)
        openVehicleSheet(in: app)
        chooseScanItem("vehicle.scanFindInVideo", label: "Find VIN in video", in: app)
        let candidates = app.descendants(matching: .any).matching(identifier: "vehicle.scanCandidate")
        XCTAssertTrue(candidates.element(boundBy: 1).waitForExistence(timeout: 10), "The search offers candidates")

        // Closing the sheet keeps the results in memory: the report's card says so and reopens them.
        app.buttons["vehicle.done"].tap()
        let line = app.descendants(matching: .any)["report.vinSearchStatus"]
        XCTAssertTrue(line.waitForExistence(timeout: 10), "The card announces the VIN found in the video")
        XCTAssertTrue(line.label.contains("VIN found in video"), "The line says what was found")
        capture("auto-vin-found")

        line.tap()
        XCTAssertTrue(app.textFields["vehicle.vinField"].waitForExistence(timeout: 10), "The line opens the sheet")
        XCTAssertTrue(candidates.element(boundBy: 1).waitForExistence(timeout: 5), "The candidates are still listed")
    }

    func testAFinishedRunSearchesItsVideoWhenTheReportOpens() {
        let app = launch(fixture: "run-finishes")
        openFirstRun(in: app)
        let retry = app.buttons["processing.retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        retry.tap()

        // The run finishes on the Processing screen and the report opens by itself; its card then says what
        // the background search found.
        XCTAssertTrue(app.buttons["report.addVehicle"].waitForExistence(timeout: 20), "The report opens by itself")
        let line = app.descendants(matching: .any)["report.vinSearchStatus"]
        XCTAssertTrue(line.waitForExistence(timeout: 20), "A run that just finished searches its video")
        XCTAssertTrue(line.label.contains("VIN found in video"), "The line says what was found")
        capture("finished-run-found")

        // The same report opened from Home again does not search.
        app.navigationBars.buttons.element(boundBy: 0).tap()
        openFirstRun(in: app)
        XCTAssertTrue(app.buttons["report.addVehicle"].waitForExistence(timeout: 10))
        XCTAssertFalse(
            app.descendants(matching: .any)["report.vinSearchStatus"].waitForExistence(timeout: 3),
            "A report opened from Home does not start a search")
    }

    func testAFinishedRunLoadsOneCleanVINByItself() {
        let app = launch(fixture: "run-finishes-clean")
        openFirstRun(in: app)
        let retry = app.buttons["processing.retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        retry.tap()

        // The clean VIN is looked up as if typed: the card shows the vehicle and says where the VIN came from.
        let note = app.descendants(matching: .any)["report.vinSearchStatus"]
        XCTAssertTrue(note.waitForExistence(timeout: 20), "The card says the VIN was read from the video")
        XCTAssertTrue(note.label.contains("VIN read from the video"))
        let vehicle = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "BMW")).firstMatch
        XCTAssertTrue(vehicle.waitForExistence(timeout: 10), "The vehicle was looked up without a tap")
        capture("finished-run-loaded")

        // The VIN is on the report now, so there are no "possible VINs" left to choose from.
        app.buttons["report.addVehicle"].tap()
        let edit = app.buttons["vehicle.change"]
        XCTAssertTrue(edit.waitForExistence(timeout: 10))
        edit.tap()
        XCTAssertTrue(app.textFields["vehicle.vinField"].waitForExistence(timeout: 5))
        XCTAssertFalse(
            app.descendants(matching: .any)["vehicle.scanCandidate"].exists, "The automatic list is gone")
        app.buttons["vehicle.done"].tap()
        XCTAssertTrue(note.waitForExistence(timeout: 5), "The card still says where the VIN came from")
    }

    func testAFinishedRunWithAVINThatNeedsCheckingSaysSo() {
        let app = launch(fixture: "run-finishes-check")
        openFirstRun(in: app)
        let retry = app.buttons["processing.retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        retry.tap()

        let line = app.descendants(matching: .any)["report.vinSearchStatus"]
        XCTAssertTrue(line.waitForExistence(timeout: 20), "A read that needs checking is mentioned")
        XCTAssertTrue(line.label.contains("needs checking"), "The line says it needs checking")
        XCTAssertFalse(
            app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "BMW")).firstMatch.exists,
            "Nothing is looked up until the mechanic reviews it")
        capture("finished-run-needs-checking")
    }

    func testADoubtfulVINIsConfirmedOnce() {
        let app = launch(fixture: "vin-scan-ready")
        openFirstRun(in: app)
        openVehicleSheet(in: app)
        chooseScanItem("vehicle.scanFindInVideo", label: "Find VIN in video", in: app)
        let candidates = app.descendants(matching: .any).matching(identifier: "vehicle.scanCandidate")
        XCTAssertTrue(candidates.element(boundBy: 1).waitForExistence(timeout: 10))
        XCTAssertTrue(
            candidates.element(boundBy: 1).descendants(matching: .any)["vehicle.scanVerifyBadge"].exists,
            "The second row carries the Verify characters badge")

        // A doubtful read is confirmed once: one button checks it and looks it up.
        let confirm = app.buttons["vehicle.scanConfirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "The doubtful row offers It matches")
        XCTAssertEqual(app.buttons.matching(identifier: "vehicle.scanConfirm").count, 1, "Clean reads don't")
        capture("scan-confirm")
        candidates.element(boundBy: 1).coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.15)).tap()
        sleep(1)
        XCTAssertTrue(confirm.exists, "A tap beside the buttons confirms nothing")
        XCTAssertFalse(spokenFree(app.textFields["vehicle.vinField"].value).contains("1M8"), "Nothing filled")
        confirm.tap()
        XCTAssertFalse(candidates.firstMatch.waitForExistence(timeout: 2), "The list closes")
        XCTAssertTrue(carVIN(in: app, "1M8GDM9AXKP042788").waitForExistence(timeout: 10), "Looked up")
        XCTAssertFalse(app.descendants(matching: .any)["vehicle.scanVerifyNote"].exists, "No second warning")
        app.buttons["vehicle.done"].tap()
        let open = app.buttons["report.addVehicle"]
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        XCTAssertEqual(open.label, "View or edit vehicle", "The VIN was saved without another tap")

        // Found again once it is on the report: nothing left to check or confirm.
        open.tap()
        app.buttons["vehicle.change"].tap()
        chooseScanItem("vehicle.scanFindInVideo", label: "Find VIN in video", in: app)
        XCTAssertTrue(
            app.descendants(matching: .any)["vehicle.scanSaved"].waitForExistence(timeout: 10),
            "The saved VIN says it is already on the report")
        XCTAssertFalse(app.buttons["vehicle.scanConfirm"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["vehicle.scanVerifyBadge"].exists)
        XCTAssertFalse(app.buttons["vehicle.scanFix"].exists)
        XCTAssertEqual(candidates.element(boundBy: 1).buttons.count, 0, "The saved row can't be tapped")
        XCTAssertFalse(app.buttons["vehicle.lookUp"].exists, "A saved car has nothing to look up")
        capture("scan-already-saved")
    }

    func testFixItPutsADoubtfulVINInTheFieldWithoutLookingItUp() {
        let app = launch(fixture: "vin-scan-ready")
        openFirstRun(in: app)
        openVehicleSheet(in: app)
        chooseScanItem("vehicle.scanFindInVideo", label: "Find VIN in video", in: app)
        let fix = app.buttons["vehicle.scanFix"]
        XCTAssertTrue(fix.waitForExistence(timeout: 10), "A doubtful read can be corrected")
        fix.tap()
        XCTAssertEqual(spokenFree(app.textFields["vehicle.vinField"].value), "1M8GDM9AXKP042788")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "Ready to type")
        XCTAssertTrue(app.descendants(matching: .any)["vehicle.scanVerifyNote"].exists)
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "vehicle.card").firstMatch.exists)
    }

    func testNoCameraOptionInSimulator() {
        let app = launch(fixture: "vin-scan-ready")
        openFirstRun(in: app)
        openVehicleSheet(in: app)
        XCTAssertTrue(app.buttons["vehicle.scanChoosePhoto"].waitForExistence(timeout: 10), "Choose photo is offered")
        XCTAssertTrue(app.buttons["vehicle.scanFindInVideo"].waitForExistence(timeout: 5), "Find in video is offered")
        XCTAssertFalse(app.buttons["vehicle.scanTakePhoto"].exists, "Take photo is hidden when there is no camera")
        capture("scan-buttons")
    }

    func testEmptyScanShowsTheMessage() {
        let app = launch(fixture: "vin-scan-empty")
        openFirstRun(in: app)
        openVehicleSheet(in: app)
        chooseScanItem("vehicle.scanFindInVideo", label: "Find VIN in video", in: app)
        let empty = app.descendants(matching: .any)["vehicle.scanEmpty"]
        XCTAssertTrue(empty.waitForExistence(timeout: 10), "An empty search says so")
        XCTAssertEqual(
            empty.label, "Couldn't read a VIN. The door-jamb sticker works best: take a close photo, or type it.")
        XCTAssertFalse(app.descendants(matching: .any)["vehicle.scanCandidate"].exists)
        capture("scan-empty")
    }

    func testEmptyReportStillOffersTheVehicleCard() {
        let app = launch(fixture: "report-empty")
        openFirstRun(in: app)

        let card = app.descendants(matching: .any).matching(identifier: "report.vehicleCard").firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10), "An empty report still shows the vehicle card")
        XCTAssertTrue(app.buttons["report.addVehicle"].exists, "and the way to add a vehicle")
    }

    func testAccessibilityTextSizeReflowsHomeAndReport() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-UITestFixture", "report-mixed",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL",
        ]
        app.launch()
        let row = app.descendants(matching: .any).matching(identifier: "home.runRow").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "The fixture run should be listed")
        XCTAssertTrue(row.label.contains("Ready"), "The status chip is still part of the row, got: \(row.label)")
        capture("home-ax")
        row.tap()
        XCTAssertTrue(
            app.descendants(matching: .any).matching(identifier: "report.header").firstMatch.waitForExistence(timeout: 10),
            "The counts header is shown at accessibility sizes")
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "report.card").firstMatch.exists)
        capture("report-ax-top")
    }

    // MARK: Helpers

    func testAReportPhotoOpensTogglesTheArrowAndSwipes() {
        let app = launch(fixture: "report-mixed")
        openFirstRun(in: app)

        let photo = app.buttons.matching(identifier: "report.photo").firstMatch
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "report.header").firstMatch
            .waitForExistence(timeout: 10))
        scrollUntil(app, photo.exists && photo.isHittable)
        photo.tap()

        let counter = app.staticTexts.matching(identifier: "viewer.counter").firstMatch
        XCTAssertTrue(counter.waitForExistence(timeout: 10), "The viewer should open")
        XCTAssertTrue(counter.label.hasPrefix("1 of "), counter.label)
        let arrow = app.buttons.matching(identifier: "viewer.arrow").firstMatch
        XCTAssertEqual(arrow.label, "Hide arrow")
        XCTAssertGreaterThan(
            app.buttons["viewer.close"].frame.midY, app.frame.midY, "Close is at the bottom")
        capture("viewer-arrow-on")
        arrow.tap()
        XCTAssertEqual(arrow.label, "Show arrow")
        capture("viewer-arrow-off")

        app.swipeLeft()
        XCTAssertTrue(counter.label.hasPrefix("2 of "), counter.label)

        app.buttons.matching(identifier: "viewer.close").firstMatch.tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 5) || counter.waitForNonExistence(timeout: 5))
        XCTAssertFalse(counter.exists, "The viewer should be closed")
    }

    func testEditingRemovingAndRestoringAFinding() {
        let app = launch(fixture: "report-mixed")
        openFirstRun(in: app)
        func element(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
        XCTAssertTrue(element("report.header").waitForExistence(timeout: 10))

        let edit = app.buttons.matching(identifier: "report.edit").firstMatch
        scrollUntil(app, edit.exists && edit.isHittable)
        edit.tap()
        let summary = element("edit.summary")
        XCTAssertTrue(summary.waitForExistence(timeout: 10), "The editor should open")
        // Lift the box clear of the pinned Save button before tapping it.
        scrollUntil(app, summary.frame.maxY < app.buttons["edit.save"].frame.minY)
        summary.tap()
        summary.typeText(" Checked by hand.")
        capture("edit-sheet")
        app.buttons["edit.save"].tap()

        let edited = element("report.edited")
        XCTAssertTrue(edited.waitForExistence(timeout: 10), "The card should be marked Edited")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Checked by hand.'")).firstMatch.exists)
        capture("report-edited")

        scrollUntil(app, edit.exists && edit.isHittable)
        edit.tap()
        let remove = element("edit.remove")
        scrollUntil(app, remove.exists && remove.isHittable)
        remove.tap()

        let removed = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Removed (1)'")).firstMatch
        scrollUntil(app, removed.exists && removed.isHittable)
        removed.tap()
        let restore = app.buttons.matching(identifier: "report.restore").firstMatch
        scrollUntil(app, restore.exists && restore.isHittable)
        restore.tap()
        XCTAssertTrue(restore.waitForNonExistence(timeout: 10), "Restore should bring the finding back")
    }

    func testReportKeepsEditByTheNameAndCountsJumpToTheirSection() {
        let app = launch(fixture: "report-mixed")
        openFirstRun(in: app)
        let card = app.descendants(matching: .any).matching(identifier: "report.card").firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        let edit = card.buttons["report.edit"]
        let summary = card.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Your front brake pads")).firstMatch
        XCTAssertTrue(edit.exists && summary.exists)
        XCTAssertLessThan(edit.frame.midY, summary.frame.minY, "Edit sits in the band, above the summary")

        let good = app.buttons["report.count.green"]
        XCTAssertTrue(good.waitForExistence(timeout: 5), "A non-zero tile is a button")
        good.tap()
        let header = app.staticTexts["report.section.green"]
        XCTAssertTrue(header.waitForExistence(timeout: 5))
        XCTAssertTrue(header.isHittable, "Tapping the tile brings that section on screen")
    }

    func testEditSheetAsksBeforeDiscardingAndSavesFromTheBottom() {
        let app = launch(fixture: "report-mixed")
        openFirstRun(in: app)
        let edit = app.buttons.matching(identifier: "report.edit").firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 10))
        scrollUntil(app, edit.isHittable)
        edit.tap()
        XCTAssertTrue(
            app.descendants(matching: .any).matching(identifier: "edit.words").firstMatch.waitForExistence(timeout: 10),
            "The mechanic's words are on the sheet")
        let save = app.buttons["edit.save"]
        XCTAssertFalse(save.isEnabled, "Nothing to save yet")
        app.buttons["edit.severity.yellow"].tap()
        XCTAssertTrue(save.isEnabled)
        XCTAssertGreaterThan(save.frame.midY, app.frame.midY, "Save is within thumb reach")

        app.buttons["edit.cancel"].tap()
        let discard = app.buttons["Discard changes"]
        XCTAssertTrue(discard.waitForExistence(timeout: 5), "Cancel asks before throwing changes away")
        discard.tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 5), "The sheet closes")
        XCTAssertFalse(app.descendants(matching: .any)["report.edited"].exists)
    }

    func testAdjustingTheSquareAndSaving() {
        let app = launch(fixture: "report-mixed")
        openFirstRun(in: app)
        let edit = app.buttons.matching(identifier: "report.edit").firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 10))
        edit.tap()
        let adjust = app.buttons["edit.adjust"]
        XCTAssertTrue(adjust.waitForExistence(timeout: 10), "The sheet offers the adjuster")
        adjust.tap()
        let photo = app.descendants(matching: .any)["adjust.photo"]
        XCTAssertTrue(photo.waitForExistence(timeout: 10))
        capture("adjuster")
        app.buttons["adjust.remove"].tap()
        app.buttons["adjust.add"].tap()
        let middle = photo.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        middle.press(forDuration: 0.1, thenDragTo: photo.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.3)))
        capture("adjuster-moved")
        app.buttons["adjust.done"].tap()

        let save = app.buttons["edit.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        XCTAssertTrue(save.isEnabled, "A moved square is a change to save")
        capture("edit-after-adjust")
        save.tap()
        XCTAssertTrue(
            app.descendants(matching: .any)["report.edited"].waitForExistence(timeout: 10),
            "The card is marked Edited")
        capture("report-after-adjust")
    }

    private func launch(fixture: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestFixture", fixture]
        app.launch()
        return app
    }

    /// The VIN field's value is spelled out for VoiceOver ("1 H G ..."); this drops the spaces.
    private func spokenFree(_ value: Any?) -> String {
        (value as? String)?.replacingOccurrences(of: " ", with: "") ?? ""
    }

    // MARK: Shop copy

    func testSharingAReportAsAPDF() {
        let app = launch(fixture: "report-mixed")
        openFirstRun(in: app)
        let share = app.buttons["report.share"]
        XCTAssertTrue(share.waitForExistence(timeout: 10), "The report offers Share PDF")
        share.tap()
        let ro = app.textFields["share.repairOrder"]
        XCTAssertTrue(ro.waitForExistence(timeout: 5))
        XCTAssertTrue(app.textFields["share.odometer"].exists)
        // Saved names fold into one line with Edit; otherwise both boxes show.
        XCTAssertTrue(app.textFields["share.shopName"].exists || app.buttons["share.editNames"].exists)
        ro.tap()
        ro.typeText("10482")
        capture("share-sheet")
        let send = app.buttons["share.send"]
        XCTAssertTrue(send.isHittable, "Above the keyboard")
        send.tap()
        let activity = app.otherElements["ActivityListView"]
        XCTAssertTrue(activity.waitForExistence(timeout: 15), "The system share sheet opens")
        capture("share-activity")
    }

    // MARK: Bay camera

    func testRecordingOffersDoneOnlyOncePaused() {
        let app = launch(fixture: "camera-ready")
        let record = app.buttons["home.record"]
        XCTAssertTrue(record.waitForExistence(timeout: 10), "Record inspection is the main button")
        XCTAssertTrue(app.buttons["home.newInspection"].exists, "Choose video stays")
        capture("home-record")
        record.tap()
        let start = app.buttons["camera.record"]
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["camera.close"].exists)
        capture("camera-ready")
        start.tap()

        let pause = app.buttons["camera.pause"]
        XCTAssertTrue(pause.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["camera.done"].exists, "A mis-tap can't end a recording")
        XCTAssertFalse(app.buttons["camera.close"].exists, "Nor discard it")
        XCTAssertGreaterThanOrEqual(pause.frame.height, 56)
        capture("camera-recording")
        let pauseFrame = pause.frame
        pause.tap()

        XCTAssertTrue(app.buttons["camera.done"].waitForExistence(timeout: 5))
        let resume = app.buttons["camera.resume"]
        XCTAssertTrue(resume.exists)
        XCTAssertLessThan(app.buttons["camera.done"].frame.maxY, resume.frame.minY, "Done is on its own row above")
        XCTAssertEqual(resume.frame.midY, pauseFrame.midY, accuracy: 4, "A second tap lands on Resume")
        XCTAssertTrue(resume.frame.contains(CGPoint(x: pauseFrame.midX, y: pauseFrame.midY)))
        capture("camera-paused")
        app.buttons["camera.close"].tap()
        let discard = app.buttons["Discard"]
        XCTAssertTrue(discard.waitForExistence(timeout: 5), "Closing asks first")
        discard.tap()
        XCTAssertTrue(app.buttons["home.record"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["home.pendingRecording"].exists)
    }

    func testALeftoverRecordingIsOfferedFromHome() {
        let app = launch(fixture: "camera-leftover")
        let row = app.buttons["home.pendingRecording"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(app.buttons["camera.analyze"].waitForExistence(timeout: 10))
        capture("camera-recover")
        XCTAssertTrue(app.staticTexts["camera.recordingInfo"].exists, "Says which recording this is")
        app.buttons["camera.delete"].tap()
        let confirm = app.buttons["Delete recording"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Deleting asks first")
        XCTAssertFalse(app.buttons["camera.record"].exists)
        confirm.tap()
        XCTAssertTrue(app.buttons["camera.record"].waitForExistence(timeout: 5), "Ready for a new one")
        app.buttons["camera.close"].tap()
        XCTAssertFalse(app.buttons["home.pendingRecording"].waitForExistence(timeout: 2))
    }

    /// The VIN line on the car card (read out one character at a time).
    private func carVIN(in app: XCUIApplication, _ vin: String) -> XCUIElement {
        let spelled = "VIN " + vin.map(String.init).joined(separator: " ")
        return app.staticTexts.matching(NSPredicate(format: "label == %@", spelled)).firstMatch
    }

    private func openVehicleSheet(in app: XCUIApplication) {
        let add = app.buttons["report.addVehicle"]
        XCTAssertTrue(add.waitForExistence(timeout: 10), "The report should offer to add a vehicle")
        add.tap()
        XCTAssertTrue(app.textFields["vehicle.vinField"].waitForExistence(timeout: 10), "The vehicle sheet opens")
    }

    private func chooseScanItem(_ id: String, label: String, in app: XCUIApplication) {
        let button = app.buttons[id]
        XCTAssertTrue(button.waitForExistence(timeout: 10), "The sheet offers \(label)")
        button.tap()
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

    /// Drags up by about a third of the screen (at most 20 times) until `condition` holds. A full swipe
    /// jumps over rows of a lazily built `Form`, so rows deep in the Playground are found in small steps.
    private func nudgeUntil(_ app: XCUIApplication, _ condition: @autoclosure () -> Bool) {
        var nudges = 0
        while !condition() && nudges < 20 {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
            start.press(forDuration: 0.05, thenDragTo: end)
            nudges += 1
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
