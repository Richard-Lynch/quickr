import XCTest

// lap-move.md §5.3 B (Phase B, moving a live boundary, D5), against the UI-test fake server's
// "TikTok" (`-QuickrSeedTikTok`: no steps, lap types Run and Rest). The run clock is moved 16
// minutes on (`-QuickrClockControl`) before the first lap, so Run 1 is long enough to move Rest 1's
// start 10 s earlier.
//
// Rows: `run.step.lap.1` is Run 1, which the start opened (nothing to move or remove: not a
// button); `lap.2` is Rest 1, opened by the first lap. The spec's walkthrough names "lap.1" for the
// first lapped row; here that is `lap.2`, since a stopwatch's first row is the run's own start.
extension RunUITests {
    private func moveLaunch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments =
            ["-QuickrUITest", "-QuickrServer", "https://quickr.test", "-QuickrSeedTikTok", "-QuickrClockControl"]
            + extra
        app.launch()
        return app
    }

    private func moveFind(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func moveWait(_ element: XCUIElement, _ format: String, _ text: String, timeout: TimeInterval = 10)
        -> Bool
    {
        let predicate = NSPredicate(format: format, text)
        return XCTWaiter().wait(for: [expectation(for: predicate, evaluatedWith: element)], timeout: timeout)
            == .completed
    }

    private func moveShot(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// The spoken duration at the end of a row's label ("Rest 1, done, 11 seconds"), in seconds.
    private func moveSeconds(_ label: String) -> Int? {
        func amount(_ unit: String) -> Int? {
            guard let range = label.range(of: #"\d+ \#(unit)"#, options: .regularExpression) else { return nil }
            return Int(label[range].split(separator: " ")[0])
        }
        let (h, m, s) = (amount("hour"), amount("minute"), amount("second"))
        guard h != nil || m != nil || s != nil else { return nil }
        return (h ?? 0) * 3600 + (m ?? 0) * 60 + (s ?? 0)
    }

    /// TikTok's run screen (`-QuickrOpen`), started; the clock 16 minutes on; then Lap twice:
    /// Run 1 and Rest 1 are done, Run 2 is open.
    private func moveLappedTwice(_ app: XCUIApplication) {
        let start = moveFind(app, "run.start")
        XCTAssertTrue(start.waitForExistence(timeout: 20), "the run screen's Start")
        start.tap()
        let primary = moveFind(app, "run.primary")
        XCTAssertTrue(primary.waitForExistence(timeout: 10))
        XCTAssertTrue(moveWait(moveFind(app, "run.step.lap.1"), "value == %@", "current"))
        moveFind(app, "debug.clockForward").tap()
        XCTAssertTrue(moveWait(moveFind(app, "debug.clockAhead"), "label CONTAINS %@", "16 min"))
        XCTAssertTrue(
            moveWait(moveFind(app, "run.segment"), "label CONTAINS %@", "16 minutes", timeout: 15),
            moveFind(app, "run.segment").label)
        // At the largest text size the hold pad pushes the primary under the debug clock strip,
        // which covers its left side: tap its lower right corner.
        let lap = primary.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.85))
        Thread.sleep(forTimeInterval: 0.6)  // past the tap cooldown
        lap.tap()
        XCTAssertTrue(moveWait(moveFind(app, "run.step.lap.2"), "value == %@", "current"))
        Thread.sleep(forTimeInterval: 0.6)
        lap.tap()
        XCTAssertTrue(moveWait(moveFind(app, "run.step.lap.2"), "value == %@", "done"))
        XCTAssertTrue(moveWait(moveFind(app, "run.step.lap.3"), "value == %@", "current"))
    }

    private var tikTokScreen: [String] { ["-QuickrOpen", "quickr://t/tiktok/run"] }

    /// §5.3 B: tap Rest 1's row → the boundary sheet → Move… → −10 s → confirm: Rest 1 is 10 s
    /// longer and Run 1, before it, 10 s shorter. Run 1's row (the run's start) opens nothing.
    func testMoveALiveBoundaryFromItsRow() {
        let app = moveLaunch(tikTokScreen)
        moveLappedTwice(app)
        let run1 = moveFind(app, "run.step.lap.1")
        let rest1 = moveFind(app, "run.step.lap.2")
        XCTAssertFalse(app.buttons["run.step.lap.1"].exists, "the run's start: not a button")
        XCTAssertTrue(app.buttons["run.step.lap.2"].exists, "a lapped row is navigation (isButton)")
        XCTAssertTrue(app.buttons["run.step.lap.3"].exists, "the open segment's row too")
        let before1 = moveSeconds(run1.label)
        let before2 = moveSeconds(rest1.label)
        XCTAssertNotNil(before1, run1.label)
        XCTAssertNotNil(before2, rest1.label)

        rest1.tap()
        let sheet = moveFind(app, "run.boundary")
        XCTAssertTrue(sheet.waitForExistence(timeout: 5), "the boundary sheet")
        XCTAssertTrue(moveFind(app, "run.boundary.title").label.hasPrefix("Rest 1 started at "))
        XCTAssertTrue(app.buttons["run.boundary.remove"].exists, "a lap's boundary can be removed")
        moveShot(app, "move-boundary-sheet")
        app.buttons["run.boundary.move"].firstMatch.tap()

        let adjust = moveFind(app, "adjustTime")
        XCTAssertTrue(adjust.waitForExistence(timeout: 5), "the adjust-time sheet")
        let value = moveFind(app, "adjustTime.value")
        XCTAssertTrue(value.label.hasPrefix("0:00 · "), value.label)
        let confirm = app.buttons["adjustTime.confirm"].firstMatch
        XCTAssertFalse(confirm.isEnabled, "disabled at the anchor")
        XCTAssertTrue(app.buttons["adjustTime.step.+30"].exists && app.buttons["adjustTime.step.-60"].exists)
        app.buttons["adjustTime.step.-10"].firstMatch.tap()
        XCTAssertTrue(value.label.hasPrefix("−0:10 · "), value.label)
        XCTAssertTrue(confirm.label.hasPrefix("Move to "), confirm.label)
        XCTAssertTrue(confirm.isEnabled)
        moveShot(app, "move-sheet-light")
        confirm.tap()

        XCTAssertTrue(adjust.waitForNonExistence(timeout: 10), "the sheet closes")
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
        let grown = (before2 ?? 0) + 10
        let moved = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in self.moveSeconds(rest1.label) == grown }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [moved], timeout: 10), .completed, "Rest 1 grew 10 s: \(rest1.label)")
        XCTAssertEqual(moveSeconds(run1.label), (before1 ?? 0) - 10, "Run 1 shrank 10 s: \(run1.label)")
        XCTAssertTrue(moveWait(moveFind(app, "run.step.lap.3"), "value == %@", "current"), "Run 2 still open")
        moveShot(app, "move-after-table")
    }

    /// §5.3 B: the boundary sheet's Remove… is the entry detail's confirm, now live: Rest 1's
    /// boundary goes, its time joins Run 1, and Run 2 is the second row.
    func testRemoveALiveLapFromTheBoundarySheet() {
        let app = moveLaunch(tikTokScreen)
        moveLappedTwice(app)
        let run1 = moveFind(app, "run.step.lap.1")
        let before = (moveSeconds(run1.label) ?? 0) + (moveSeconds(moveFind(app, "run.step.lap.2").label) ?? 0)
        moveFind(app, "run.step.lap.2").tap()
        XCTAssertTrue(moveFind(app, "run.boundary").waitForExistence(timeout: 5))
        app.buttons["run.boundary.remove"].firstMatch.tap()
        let alert = app.alerts["Remove this lap?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "the confirmation")
        alert.buttons["run.boundary.remove.confirm"].firstMatch.tap()

        XCTAssertTrue(moveFind(app, "run.step.lap.3").waitForNonExistence(timeout: 10), "one lap fewer")
        XCTAssertTrue(moveWait(moveFind(app, "run.step.lap.2"), "value == %@", "current"), "Run 2 is the open row")
        // Each part was truncated to whole seconds on its own: the merged one may read 1 s more.
        let merged = moveSeconds(run1.label) ?? 0
        XCTAssertTrue((before...(before + 1)).contains(merged), "Rest 1's time joined Run 1: \(run1.label)")
    }

    /// The evidence screenshots (lap-move.md §4.1): the move sheet in dark mode, and at the
    /// largest accessibility text size, where its chips wrap and stay on screen.
    func testMoveSheetAppearances() {
        defer { XCUIDevice.shared.appearance = .light }
        XCUIDevice.shared.appearance = .dark
        var app = moveLaunch(tikTokScreen)
        moveLappedTwice(app)
        moveFind(app, "run.step.lap.2").tap()
        app.buttons["run.boundary.move"].firstMatch.tap()
        XCTAssertTrue(moveFind(app, "adjustTime").waitForExistence(timeout: 5))
        app.buttons["adjustTime.step.-10"].firstMatch.tap()
        moveShot(app, "move-sheet-dark")
        app.terminate()

        XCUIDevice.shared.appearance = .light
        app = moveLaunch(
            ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] + tikTokScreen)
        moveLappedTwice(app)
        moveFind(app, "run.step.lap.2").tap()
        let move = app.buttons["run.boundary.move"].firstMatch
        XCTAssertTrue(move.waitForExistence(timeout: 5))
        moveShot(app, "move-boundary-sheet-xxxl")
        move.tap()
        XCTAssertTrue(moveFind(app, "adjustTime").waitForExistence(timeout: 5))
        let chips = ["-30", "-10", "-5", "+5", "+10", "+30", "-60", "+60"].map {
            app.buttons["adjustTime.step.\($0)"].firstMatch
        }
        XCTAssertTrue(chips.allSatisfy(\.exists), "every chip is there")
        let window = app.windows.firstMatch.frame
        XCTAssertTrue(
            chips.allSatisfy { $0.frame.minX >= window.minX - 1 && $0.frame.maxX <= window.maxX + 1 },
            "no chip runs off the side")
        app.buttons["adjustTime.step.-10"].firstMatch.tap()
        XCTAssertTrue(moveFind(app, "adjustTime.value").label.hasPrefix("−0:10"))
        moveShot(app, "move-sheet-xxxl")
    }
}
