import XCTest

/// Edit times after the run (timers.md §3.8, content-display.md §3.2): a lap row opens the sheet
/// at its end, the steppers move a boundary and clamp at its neighbours, and the entries list and
/// the stop toast open it directly. Against the fake server (`-QuickrUITest`): `-QuickrSeedTimedTopic`
/// (Morning, one finished run: Shower 4:00, Dress 5:00, Breakfast 1:00, Teeth 3:00, 13:00 in all)
/// and `-QuickrSeedTikTok` (no questions, so Stop saves at once).
final class EditTimesUITests: XCTestCase {
    static let entryId = TimingUITests.entryId

    override func setUp() {
        continueAfterFailure = false
    }

    /// Dress's row opens the sheet at Dress's end; −10 s three times moves it 30 s earlier, Dress
    /// and Breakfast follow live, the total doesn't; saved, the entry and the Overview's Dress
    /// median show 4:30.
    @MainActor
    func testALapRowOpensItsEndAndTheSteppersMoveItThirtySecondsEarlier() throws {
        let app = launch(open: "quickr://t/morning", extra: ["-QuickrSeedTimedTopic"])
        let dressBar = element("overview.timing.step.dress", in: app)
        XCTAssertTrue(dressBar.waitForExistence(timeout: 20))
        XCTAssertTrue(dressBar.label.contains("median 5:00"), dressBar.label)
        openEntry(app)

        let dress = element("entry.timing.segment.1", in: app)
        XCTAssertTrue(dress.waitForExistence(timeout: 15))
        XCTAssertEqual(dress.label, "Dress, 5 minutes")
        dress.tap()

        let end = app.textFields["timing.segment1.end"]
        XCTAssertTrue(end.waitForExistence(timeout: 10))
        let minus10 = app.buttons["timing.segment1.end.step.-10"]
        XCTAssertTrue(minus10.waitForExistence(timeout: 5))
        XCTAssertEqual(minus10.label, "Segment 2 ended: 10 seconds earlier")
        // Opened at Dress's end: its steppers are on screen without scrolling.
        XCTAssertTrue(minus10.isHittable && app.frame.contains(minus10.frame), "scrolled to Dress's end")
        let shown = end.value as? String ?? ""
        for _ in 0..<3 { minus10.tap() }
        XCTAssertEqual(end.value as? String, TimingUITests.shifted(shown, by: -30))
        XCTAssertEqual(element("timing.segment1.end.hint", in: app).label, "Dress: 4:30")
        XCTAssertEqual(element("timing.segment2.end.hint", in: app).label, "Breakfast: 1:30")
        // The total is the form's last row: scrolled to, as the list loads rows lazily.
        let total = element("timing.total", in: app)
        scrollTo(total, in: app)
        XCTAssertEqual(total.label, "Total, 13:00", "the run's end didn't move")
        app.buttons["timing.save"].tap()

        XCTAssertTrue(toast("Times updated", in: app).waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["timing.save"].exists, "the sheet closes")
        XCTAssertEqual(element("entry.timing.segment.1", in: app).label, "Dress, 4 minutes 30 seconds")
        XCTAssertEqual(element("entry.timing.segment.2", in: app).label, "Breakfast, 1 minute 30 seconds")
        XCTAssertEqual(element("entry.timing.total", in: app).label, "Total 13 minutes")

        app.navigationBars.buttons.element(boundBy: 0).tap()
        selectTopicTab("Overview", in: app)
        let after = element("overview.timing.step.dress", in: app)
        XCTAssertTrue(after.waitForExistence(timeout: 20))
        expectation(for: NSPredicate(format: "label CONTAINS 'median 4:30'"), evaluatedWith: after)
        waitForExpectations(timeout: 15)
    }

    /// At the largest accessibility size the whole time was cut to "2026-11-2…" (#350): Dress's end
    /// shows its date on a line of its own (`.date`) and the time of day in the field, which the
    /// steppers move and which takes typing, the date kept.
    @MainActor
    func testAtAccessibilitySizesTheTimeOfDayHasAFieldOfItsOwn() {
        let app = launch(
            open: "quickr://t/morning",
            extra: [
                "-QuickrSeedTimedTopic", "-UIPreferredContentSizeCategoryName",
                "UICTContentSizeCategoryAccessibilityXXXL",
            ])
        XCTAssertTrue(element("overview.timing.median", in: app).waitForExistence(timeout: 20))
        openEntry(app)
        let dress = element("entry.timing.segment.1", in: app)
        XCTAssertTrue(dress.waitForExistence(timeout: 15))
        for _ in 0..<6 where !dress.isHittable { app.swipeUp() }
        dress.tap()

        let time = app.textFields["timing.segment1.end"]
        let date = app.textFields["timing.segment1.end.date"]
        XCTAssertTrue(time.waitForExistence(timeout: 10))
        XCTAssertTrue(date.exists)
        let day = date.value as? String ?? ""
        let shown = time.value as? String ?? ""
        XCTAssertNotNil(day.wholeMatch(of: /\d{4}-\d{2}-\d{2}/), day)
        XCTAssertNotNil(shown.wholeMatch(of: /\d{2}:\d{2}:\d{2}/), shown)
        XCTAssertTrue(app.frame.contains(time.frame) && app.frame.contains(date.frame), "both on screen")

        let minus10 = app.buttons["timing.segment1.end.step.-10"]
        XCTAssertTrue(minus10.isHittable)
        minus10.tap()
        XCTAssertEqual(
            time.value as? String, TimingUITests.shifted("\(day) \(shown)", by: -10).map { String($0.suffix(8)) })
        XCTAssertEqual(date.value as? String, day)
        XCTAssertEqual(element("timing.segment1.end.hint", in: app).label, "Dress: 4:50")

        // Typed seconds land in the time: after the text, two back and "45" (or "15").
        let stepped = time.value as? String ?? ""
        let seconds = Int(stepped.suffix(2)) ?? 0
        let typed = seconds == 45 ? 15 : 45
        time.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
        time.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 2) + String(typed))
        XCTAssertEqual(time.value as? String, "\(stepped.prefix(6))\(typed)")
        XCTAssertEqual(date.value as? String, day)
        let dressSeconds = 290 + typed - seconds
        XCTAssertEqual(
            element("timing.segment1.end.hint", in: app).label,
            "Dress: \(dressSeconds / 60):\(String(format: "%02d", dressSeconds % 60))")
        app.buttons["timing.cancel"].tap()
    }

    /// The entries list's long-press "Edit times" opens the sheet; Breakfast's end (a minute after
    /// Dress's) goes −1 min onto Dress's end exactly, and no earlier: its earlier steppers are off.
    @MainActor
    func testTheListOpensEditTimesAndAStepperStopsAtTheNeighbour() {
        let app = launch(open: "quickr://t/morning", extra: ["-QuickrSeedTimedTopic"])
        XCTAssertTrue(element("overview.timing.step.dress", in: app).waitForExistence(timeout: 20))
        selectTopicTab("Entries", in: app)
        let row = element("entry.\(Self.entryId)", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.press(forDuration: 1.0)
        let menuItem = app.buttons["entry.contextEditTimes"]
        XCTAssertTrue(menuItem.waitForExistence(timeout: 5), "the long-press menu offers Edit times")
        menuItem.tap()

        let minus60 = app.buttons["timing.segment2.end.step.-60"]
        XCTAssertTrue(minus60.waitForExistence(timeout: 15), "the sheet opens straight away")
        scrollTo(minus60, in: app)
        XCTAssertTrue(minus60.isEnabled)
        minus60.tap()
        XCTAssertEqual(element("timing.segment2.end.hint", in: app).label, "Breakfast: 0:00")
        XCTAssertEqual(
            element("timing.segment2.end", in: app).value as? String,
            element("timing.segment1.end", in: app).value as? String, "onto Dress's end")
        XCTAssertFalse(app.buttons["timing.segment2.end.step.-1"].isEnabled, "−1 s is off at the neighbour")
        XCTAssertFalse(minus60.isEnabled)
        XCTAssertTrue(app.buttons["timing.segment2.end.step.+1"].isEnabled, "later still works")
        XCTAssertTrue(app.buttons["timing.save"].isEnabled, "a zero-length step is valid")
        app.buttons["timing.cancel"].tap()
    }

    /// Stop on TikTok saves at once; the toast offers Adjust times beside Resume, and it opens the
    /// run's entry with Edit all times… open.
    @MainActor
    func testTheStopToastAdjustsTheRunsTimes() {
        let app = XCUIApplication()
        app.launchArguments = ["-QuickrUITest", "-QuickrServer", "https://quickr.test", "-QuickrSeedTikTok"]
        app.launch()
        let start = element("tile.tiktok.run", in: app)
        XCTAssertTrue(start.waitForExistence(timeout: 20))
        start.tap()
        element("tile.tiktok", in: app).coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.2)).tap()
        let stop = element("run.stop", in: app)
        XCTAssertTrue(stop.waitForExistence(timeout: 10))
        // A run of a few seconds, so its lap has a length to adjust.
        Thread.sleep(forTimeInterval: 2)
        stop.tap()

        XCTAssertTrue(toast("Saved TikTok", in: app).waitForExistence(timeout: 10))
        let adjust = app.buttons["toast.secondaryAction"].firstMatch
        XCTAssertTrue(adjust.exists, "the toast offers Adjust times")
        XCTAssertEqual(adjust.label, "Adjust times")
        XCTAssertEqual(app.buttons["toast.action"].firstMatch.label, "Resume", "Resume stays")
        snap(app, "stop-toast-adjust-times")
        adjust.tap()

        let end = app.textFields["timing.segment0.end"]
        XCTAssertTrue(end.waitForExistence(timeout: 20), "Edit all times… opens once the run has synced")
        XCTAssertTrue(app.buttons["timing.segment0.end.step.-1"].exists)
        app.buttons["timing.cancel"].tap()
        XCTAssertTrue(element("entry.timing.total", in: app).waitForExistence(timeout: 5), "the entry under it")
    }

    // MARK: Helpers

    @MainActor
    private func openEntry(_ app: XCUIApplication) {
        selectTopicTab("Entries", in: app)
        let row = element("entry.\(Self.entryId)", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
    }

    @MainActor
    private func launch(open url: String, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-QuickrUITest", "-QuickrServer", "https://quickr.test", "-QuickrOpen", url] + extra
        app.launch()
        return app
    }

    @MainActor
    private func element(_ id: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    @MainActor
    private func toast(_ title: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "toast.text")
            .matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
    }

    /// Drags until `element` is whole on screen (bounded).
    @MainActor
    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<12 where !(element.exists && element.isHittable && app.frame.contains(element.frame)) {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
            start.press(
                forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)))
        }
    }

    @MainActor
    private func snap(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
