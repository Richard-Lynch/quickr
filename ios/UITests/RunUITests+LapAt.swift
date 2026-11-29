import XCTest

// lap-move.md §5.3 A (Phase A, "Lap earlier…"), against the UI-test fake server's "TikTok"
// (`-QuickrSeedTikTok`: no steps, lap types Run and Rest, so Lap is the primary). The run clock is
// moved 16 minutes on with `-QuickrClockControl` ("+16 min": the fake server's clock jumps ahead,
// and this device's offset follows), so the run is old enough to go 30 s back without waiting.
extension RunUITests {
    private func lapAtLaunch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments =
            ["-QuickrUITest", "-QuickrServer", "https://quickr.test", "-QuickrSeedTikTok", "-QuickrClockControl"]
            + extra
        app.launch()
        return app
    }

    private func lapAtFind(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func lapAtWait(_ element: XCUIElement, _ format: String, _ text: String, timeout: TimeInterval = 10)
        -> Bool
    {
        let predicate = NSPredicate(format: format, text)
        return XCTWaiter().wait(for: [expectation(for: predicate, evaluatedWith: element)], timeout: timeout)
            == .completed
    }

    private func lapAtShot(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// The spoken duration in `label` ("16 minutes 22 seconds", "30 seconds"), in seconds.
    private func lapAtSeconds(_ label: String) -> Int? {
        func amount(_ unit: String) -> Int? {
            guard let range = label.range(of: #"\d+ \#(unit)"#, options: .regularExpression) else { return nil }
            return Int(label[range].split(separator: " ")[0])
        }
        let (h, m, s) = (amount("hour"), amount("minute"), amount("second"))
        guard h != nil || m != nil || s != nil else { return nil }
        return (h ?? 0) * 3600 + (m ?? 0) * 60 + (s ?? 0)
    }

    /// Start TikTok on its tile, then open its run screen: Run 1 is open.
    private func lapAtOpenRun(_ app: XCUIApplication) {
        let tileButton = lapAtFind(app, "tile.tiktok.run")
        XCTAssertTrue(tileButton.waitForExistence(timeout: 20))
        XCTAssertTrue(lapAtWait(tileButton, "label CONTAINS %@", "Start"), tileButton.label)
        tileButton.tap()
        XCTAssertTrue(lapAtWait(tileButton, "label CONTAINS %@", "Lap"), tileButton.label)
        Thread.sleep(forTimeInterval: 0.6)  // past the tap cooldown
        lapAtFind(app, "tile.tiktok").coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.2)).tap()
        XCTAssertTrue(lapAtFind(app, "run.primary").waitForExistence(timeout: 10))
        XCTAssertTrue(lapAtWait(lapAtFind(app, "run.segment"), "label CONTAINS %@", "Run 1"))
        XCTAssertTrue(lapAtWait(lapAtFind(app, "run.step.lap.1"), "value == %@", "current"))
    }

    /// Launched on TikTok's run screen (`-QuickrOpen`): Start there. At accessibility sizes the
    /// home card's tap target moves, so the big-text launch starts on the screen itself.
    private func lapAtStartOnScreen(_ app: XCUIApplication) {
        let start = lapAtFind(app, "run.start")
        XCTAssertTrue(start.waitForExistence(timeout: 20), "the run screen's Start")
        start.tap()
        XCTAssertTrue(lapAtFind(app, "run.primary").waitForExistence(timeout: 10))
        XCTAssertTrue(lapAtWait(lapAtFind(app, "run.step.lap.1"), "value == %@", "current"))
    }

    /// The run clock 16 minutes on: the open segment reads 16 minutes and more.
    private func lapAtClockForward(_ app: XCUIApplication) {
        lapAtFind(app, "debug.clockForward").tap()
        XCTAssertTrue(lapAtWait(lapAtFind(app, "debug.clockAhead"), "label CONTAINS %@", "16 min"))
        let segment = lapAtFind(app, "run.segment")
        XCTAssertTrue(lapAtWait(segment, "label CONTAINS %@", "16 minutes", timeout: 15), segment.label)
    }

    /// §5.3 A: More → Lap earlier… → −30 s reads "30 s ago" → confirm: Run 1 closes 30 s back,
    /// Rest 1 is open and its clock already reads at least 0:30.
    func testLapEarlierFromTheMenu() {
        let app = lapAtLaunch()
        lapAtOpenRun(app)
        lapAtClockForward(app)

        lapAtFind(app, "run.menu").tap()
        let lapAt = app.buttons["run.lapAt"].firstMatch
        XCTAssertTrue(lapAt.waitForExistence(timeout: 5), "Lap earlier… in the menu")
        XCTAssertEqual(lapAt.label, "Lap earlier…")
        XCTAssertTrue(lapAt.isEnabled)
        XCTAssertFalse(app.buttons["run.nextAt"].exists, "no step is open: no Next earlier…")
        XCTAssertTrue(app.buttons["run.pauseAt"].exists, "Pause earlier… while running")
        lapAtShot(app, "lap-at-run-menu")
        lapAt.tap()

        let sheet = lapAtFind(app, "adjustTime")
        XCTAssertTrue(sheet.waitForExistence(timeout: 5), "the adjust-time sheet")
        let value = lapAtFind(app, "adjustTime.value")
        XCTAssertTrue(value.label.hasPrefix("Now"), value.label)
        let confirm = app.buttons["adjustTime.confirm"].firstMatch
        XCTAssertFalse(confirm.isEnabled, "disabled at the anchor")
        app.buttons["adjustTime.step.-30"].firstMatch.tap()
        XCTAssertTrue(value.label.hasPrefix("30 s ago · "), value.label)
        XCTAssertTrue(lapAtFind(app, "adjustTime.preview").label.contains("Rest 1 0:30"))
        XCTAssertEqual(confirm.label, "Lap 0:30 ago")
        XCTAssertTrue(confirm.isEnabled)
        lapAtShot(app, "lap-at-sheet")
        confirm.tap()

        XCTAssertTrue(sheet.waitForNonExistence(timeout: 10), "the sheet closes")
        XCTAssertTrue(lapAtWait(lapAtFind(app, "run.step.lap.1"), "value == %@", "done"))
        XCTAssertTrue(lapAtFind(app, "run.step.lap.1").exists)
        XCTAssertTrue(lapAtWait(lapAtFind(app, "run.step.lap.2"), "value == %@", "current"))
        let segment = lapAtFind(app, "run.segment")
        XCTAssertTrue(lapAtWait(segment, "label CONTAINS %@", "Rest 1"), segment.label)
        let seconds = lapAtSeconds(segment.label)
        XCTAssertNotNil(seconds, segment.label)
        XCTAssertGreaterThanOrEqual(seconds ?? 0, 30, "the new lap's clock starts at t: \(segment.label)")
        XCTAssertLessThan(seconds ?? .max, 120, "not at the start: \(segment.label)")
        lapAtShot(app, "lap-at-after")
    }

    /// §5.3 A: a long press on the primary (Lap) offers Lap earlier…, which opens the sheet;
    /// Cancel leaves the run as it was, and the long press tapped nothing.
    func testLongPressOnLapOpensTheSheetAndCancelChangesNothing() {
        let app = lapAtLaunch()
        lapAtOpenRun(app)
        let primary = lapAtFind(app, "run.primary")
        primary.press(forDuration: 1.0)
        let lapAt = app.buttons["run.lapAt"].firstMatch
        XCTAssertTrue(lapAt.waitForExistence(timeout: 5), "the long press's menu")
        XCTAssertFalse(lapAtFind(app, "run.step.lap.2").exists, "the long press didn't lap")
        lapAt.tap()
        let sheet = lapAtFind(app, "adjustTime")
        XCTAssertTrue(sheet.waitForExistence(timeout: 5), "the adjust-time sheet")
        app.buttons["adjustTime.cancel"].firstMatch.tap()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 10), "Cancel closes it")
        XCTAssertTrue(lapAtWait(lapAtFind(app, "run.step.lap.1"), "value == %@", "current"), "still in Run 1")
        XCTAssertFalse(lapAtFind(app, "run.step.lap.2").exists, "no lap was made")
        XCTAssertTrue(lapAtWait(lapAtFind(app, "run.segment"), "label CONTAINS %@", "Run 1"))

        // The plain tap is unchanged: one tap, one lap.
        Thread.sleep(forTimeInterval: 0.6)
        primary.tap()
        XCTAssertTrue(lapAtWait(lapAtFind(app, "run.step.lap.2"), "value == %@", "current"))
    }

    /// The evidence screenshots (lap-move.md §4.1): the sheet in dark mode, and at the largest
    /// accessibility text size, where the chips wrap and every control stays reachable.
    func testLapEarlierSheetAppearances() {
        defer { XCUIDevice.shared.appearance = .light }
        XCUIDevice.shared.appearance = .dark
        var app = lapAtLaunch()
        lapAtOpenRun(app)
        lapAtClockForward(app)
        lapAtFind(app, "run.primary").press(forDuration: 1.0)
        app.buttons["run.lapAt"].firstMatch.tap()
        XCTAssertTrue(lapAtFind(app, "adjustTime").waitForExistence(timeout: 5))
        app.buttons["adjustTime.step.-30"].firstMatch.tap()
        lapAtShot(app, "lap-at-sheet-dark")
        app.terminate()

        XCUIDevice.shared.appearance = .light
        app = lapAtLaunch([
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL", "-QuickrOpen",
            "quickr://t/tiktok/run",
        ])
        lapAtStartOnScreen(app)
        lapAtClockForward(app)
        lapAtFind(app, "run.menu").tap()
        app.buttons["run.lapAt"].firstMatch.tap()
        XCTAssertTrue(lapAtFind(app, "adjustTime").waitForExistence(timeout: 5))
        let chips = ["-300", "-60", "-30", "-10", "-5"].map { app.buttons["adjustTime.step.\($0)"].firstMatch }
        XCTAssertTrue(chips.allSatisfy(\.exists), "every chip is there")
        let rows = Set(chips.map { Int($0.frame.minY.rounded()) })
        XCTAssertGreaterThan(rows.count, 1, "the chips wrap at accessibility sizes")
        let window = app.windows.firstMatch.frame
        XCTAssertTrue(
            chips.allSatisfy { $0.frame.minX >= window.minX - 1 && $0.frame.maxX <= window.maxX + 1 },
            "no chip runs off the side")
        app.buttons["adjustTime.step.-30"].firstMatch.tap()
        XCTAssertTrue(lapAtFind(app, "adjustTime.value").label.hasPrefix("30 s ago"))
        lapAtShot(app, "lap-at-sheet-xxxl")
    }
}
