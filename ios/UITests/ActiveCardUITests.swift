import XCTest

/// Home's "Active now" card (active-surfaces.md §3.2) against the UI-test fake server's Morning
/// (timed, steps): its Pause is a real button, and the topic's pages (entries, stats, the builder
/// and settings) stay reachable while the run is open, from the card and from the run screen.
@MainActor
final class ActiveCardUITests: XCTestCase {
    override nonisolated func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-QuickrUITest", "-QuickrServer", "https://quickr.test"] + extra
        app.launch()
        return app
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    /// Starts Morning from its tile and returns its "Active now" card.
    private func startMorning(_ app: XCUIApplication) -> XCUIElement {
        let start = element(app, "tile.morning.run")
        XCTAssertTrue(start.waitForExistence(timeout: 20))
        XCTAssertTrue(start.label.contains("Start"), start.label)
        start.tap()
        let active = element(app, "home.section.active")
        XCTAssertTrue(active.waitForExistence(timeout: 10))
        let card = element(app, "tile.morning")
        XCTAssertTrue(card.descendants(matching: .any)["tile.morning.stop"].firstMatch.waitForExistence(timeout: 10))
        // At the largest text size the list has scrolled on: back to the top, the card's title in view.
        for _ in 0..<4 where !active.isHittable { app.swipeDown() }
        return card
    }

    private func snap(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Light, dark and light at the largest accessibility size: (appearance, launch arguments, name).
    private static let modes: [(XCUIDevice.Appearance, [String], String)] = [
        (.light, [], "light"), (.dark, [], "dark"),
        (.light, AccessibilityLaunch.arguments(contentSize: AccessibilityLaunch.xxxl), "xxxl"),
    ]

    /// Drags the list by `points` (positive: content moves up), slowly, so it doesn't fling.
    private func drag(_ app: XCUIApplication, by points: CGFloat) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: points > 0 ? 0.8 : 0.3))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -points)))
    }

    /// Scrolls until `card` is on screen from its top (below the header) to its bottom, as far as
    /// it fits.
    private func reveal(_ card: XCUIElement, in app: XCUIApplication) {
        let window = app.windows.firstMatch.frame
        for _ in 0..<8 {
            if card.frame.minY < window.minY + 90 {
                drag(app, by: -min(200, window.minY + 110 - card.frame.minY))
            } else if card.frame.maxY > window.maxY - 10, card.frame.minY > window.minY + 120 {
                drag(app, by: min(200, card.frame.maxY - window.maxY + 30))
            } else {
                return
            }
        }
    }

    /// The card's states for the evidence (docs/evidence/active-card/), in light, dark and XXXL:
    /// Morning (blue, steps) running, then paused; TikTok (laps typed Run and Rest, Run with a
    /// 5 s alert) running its first typed lap with the alert line up.
    func testActiveCardScreenshots() {
        for (appearance, extra, name) in Self.modes {
            XCUIDevice.shared.appearance = appearance
            let app = launch(["-QuickrSeedAppearance", "-QuickrSeedTikTok", "-QuickrTikTokAlert"] + extra)
            let morning = startMorning(app)
            reveal(morning, in: app)
            snap(app, "active-card-running-\(name)")
            Thread.sleep(forTimeInterval: 0.6)  // past the run controls' tap cooldown (450 ms)
            morning.buttons["tile.morning.pause"].tap()
            XCTAssertTrue(morning.buttons["tile.morning.resume"].waitForExistence(timeout: 10))
            Thread.sleep(forTimeInterval: 0.8)  // the widths settle
            reveal(morning, in: app)
            snap(app, "active-card-paused-\(name)")

            // TikTok is further down the lazy list: scroll until it exists.
            let start = element(app, "tile.tiktok.run")
            for _ in 0..<8 where !(start.exists && start.isHittable) { drag(app, by: 250) }
            XCTAssertTrue(start.waitForExistence(timeout: 10))
            start.tap()
            let tiktok = element(app, "tile.tiktok")
            XCTAssertTrue(tiktok.buttons["tile.tiktok.stop"].waitForExistence(timeout: 10))
            reveal(tiktok, in: app)
            // Run's alert line ("Cue · in 0:03", then 10 s after it fires); a slow scroll at XXXL can
            // miss it, and the shot is evidence, not the check (testTheButtonRowFollowsTheRunState).
            _ = tiktok.descendants(matching: .any)["tile.tiktok.alert"].firstMatch.waitForExistence(timeout: 5)
            snap(app, "active-card-typed-\(name)")
            app.terminate()
        }
        XCUIDevice.shared.appearance = .light
    }

    /// The button row follows the run's state (§3.2): running, Lap (here Next), Stop and Pause in
    /// that order at 3 : 1 : 1; paused, the same three with Resume at 1 : 2 : 2. No status pill;
    /// the clock on the left, and on its right the step's label above the total.
    func testTheButtonRowFollowsTheRunState() {
        let app = launch()
        let card = startMorning(app)
        let find = { (id: String) in card.descendants(matching: .any)["tile.morning.\(id)"].firstMatch }
        let (next, stop, pause) = (find("run"), find("stop"), find("pause"))
        XCTAssertTrue(next.label.hasPrefix("Next"), next.label)
        XCTAssertTrue(stop.label.hasPrefix("Stop"), stop.label)
        XCTAssertFalse(card.descendants(matching: .any)["run.status"].exists, "no status pill")
        func row(_ buttons: [XCUIElement], _ weights: [CGFloat], _ state: String) {
            for pair in zip(buttons, buttons.dropFirst()) {
                XCTAssertEqual(pair.0.frame.midY, pair.1.frame.midY, accuracy: 1, "\(state): one row")
                XCTAssertLessThan(pair.0.frame.maxX, pair.1.frame.minX, "\(state): in order")
            }
            let unit = buttons[0].frame.width / weights[0]
            for (button, weight) in zip(buttons, weights) {
                XCTAssertEqual(button.frame.width, unit * weight, accuracy: 2, "\(state): \(button.identifier)")
                XCTAssertGreaterThanOrEqual(button.frame.height, 44)
                XCTAssertGreaterThanOrEqual(button.frame.width, 44)
            }
        }
        row([next, stop, pause], [3, 1, 1], "running")
        // VoiceOver's order (§7): the name with the time first, then Lap, Stop, Pause, then the "…".
        let order = card.descendants(matching: .any).allElementsBoundByAccessibilityElement.map(\.identifier)
        let at = { (id: String) in order.firstIndex(of: "tile.morning.\(id)") ?? -1 }
        // The combined summary carries its parts' identifiers joined ("…segment-…lap-…total").
        let summary = order.firstIndex { $0.hasPrefix("tile.morning.segment-") } ?? -1
        XCTAssertTrue(
            0 <= summary && summary < at("run") && at("run") < at("stop") && at("stop") < at("pause")
                && at("pause") < at("menu"), "\(order)")

        // The time block: the clock left, the step's label over the total on its right.
        let (clock, lap, total) = (find("segment"), find("lap"), find("total"))
        XCTAssertTrue(lap.label.contains("Shower"), lap.label)
        XCTAssertTrue(total.label.hasPrefix("total"), total.label)
        XCTAssertLessThan(clock.frame.maxX, lap.frame.minX, "the label is right of the clock")
        XCTAssertLessThan(clock.frame.maxX, total.frame.minX, "the total is right of the clock")
        XCTAssertLessThanOrEqual(lap.frame.maxY, total.frame.minY + 1, "the label above the total")
        XCTAssertLessThan(clock.frame.maxY, next.frame.minY, "the time above the buttons")

        Thread.sleep(forTimeInterval: 0.6)  // past the run controls' tap cooldown (450 ms)
        pause.tap()
        let resume = find("resume")
        XCTAssertTrue(resume.waitForExistence(timeout: 10), "Resume replaces Pause")
        XCTAssertFalse(pause.exists)
        Thread.sleep(forTimeInterval: 1)  // the widths settle
        row([next, stop, resume], [1, 2, 2], "paused")
        XCTAssertTrue(lap.label.contains("Paused"), "VoiceOver hears the state: \(lap.label)")
    }

    /// The running → paused → running transition as a frame sequence (the evidence's "jiggle"):
    /// screenshots every ~80 ms after each tap.
    func testTransitionFrames() {
        let app = launch()
        let card = startMorning(app)
        reveal(card, in: app)
        for (button, name) in [("pause", "pause"), ("resume", "resume")] {
            Thread.sleep(forTimeInterval: 0.6)
            card.buttons["tile.morning.\(button)"].tap()
            for frame in 0..<8 {
                snap(app, "active-card-\(name)-frame-\(frame)")
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
    }

    /// Pause is a real button (§3.2): a button element with a full 44 pt frame, clear of the
    /// clock; it pauses, and Resume takes its place. The "…" in the header is 44 pt too.
    func testPauseIsAButtonWithAFullTarget() {
        let app = launch()
        let card = startMorning(app)
        let pause = card.buttons["tile.morning.pause"]
        XCTAssertTrue(pause.exists, "Pause is a button element")
        XCTAssertTrue(pause.label.hasPrefix("Pause"), pause.label)
        XCTAssertGreaterThanOrEqual(pause.frame.height, 44 - 0.001)
        XCTAssertGreaterThanOrEqual(pause.frame.width, 44 - 0.001)
        let clock = card.descendants(matching: .any)["tile.morning.segment"].firstMatch
        XCTAssertFalse(pause.frame.intersects(clock.frame), "\(pause.frame) clear of the clock \(clock.frame)")
        let menu = card.buttons["tile.morning.menu"]
        XCTAssertTrue(menu.exists, "the topic's pages")
        XCTAssertGreaterThanOrEqual(menu.frame.height, 44 - 0.001)
        XCTAssertGreaterThanOrEqual(menu.frame.width, 44 - 0.001)
        XCTAssertFalse(menu.frame.intersects(pause.frame))

        Thread.sleep(forTimeInterval: 0.6)  // past the run controls' tap cooldown (450 ms)
        pause.tap()
        let resume = card.buttons["tile.morning.resume"]
        XCTAssertTrue(resume.waitForExistence(timeout: 10), "Resume replaces Pause")
        XCTAssertGreaterThanOrEqual(resume.frame.height, 44 - 0.001)
        snap(app, "active-card-paused")
    }

    /// Picks `page` (a `TopicPage` id) in the menu `menu` opens.
    private func open(_ page: String, from menu: String, in app: XCUIApplication) {
        let trigger = element(app, menu)
        XCTAssertTrue(trigger.waitForExistence(timeout: 10), menu)
        trigger.tap()
        let item = app.buttons["\(menu == "run.menu" ? "run.topic" : menu).\(page)"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "\(menu) offers \(page)")
        item.tap()
    }

    /// Checks the screen `page` opened, then goes back to the one before.
    private func checkAndReturn(_ page: String, in app: XCUIApplication) {
        switch page {
        case "entries":
            XCTAssertEqual(selectedTopicTab(in: app, timeout: 10), "Entries")
        case "stats":
            XCTAssertEqual(selectedTopicTab(in: app, timeout: 10), "Overview")
        case "edit":
            XCTAssertTrue(element(app, "editQuestions.q0.header").waitForExistence(timeout: 10), "the builder")
        default:
            XCTAssertTrue(element(app, "topicSettings.name").waitForExistence(timeout: 10), "the settings")
        }
        app.navigationBars.buttons.element(boundBy: 0).tap()
    }

    /// The card's "…" opens the topic's entries, stats, builder and settings while the run is
    /// open; back on home the card is still there.
    func testTheCardMenuOpensTheTopicsPages() {
        let app = launch()
        _ = startMorning(app)
        for page in ["entries", "stats", "edit", "settings"] {
            open(page, from: "tile.morning.menu", in: app)
            if page == "entries" { snap(app, "active-card-menu-entries") }
            checkAndReturn(page, in: app)
            XCTAssertTrue(element(app, "tile.morning.stop").waitForExistence(timeout: 10), "the run is still open")
        }
    }

    /// The run screen's More menu lists the topic's pages too, under the run's own items.
    func testTheRunScreenMenuOpensTheTopicsPages() {
        let app = launch()
        let card = startMorning(app)
        card.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.2)).tap()
        XCTAssertTrue(element(app, "run.state").waitForExistence(timeout: 10), "the run screen")
        for page in ["settings", "entries"] {
            open(page, from: "run.menu", in: app)
            checkAndReturn(page, in: app)
            XCTAssertTrue(element(app, "run.state").waitForExistence(timeout: 10), "back on the run screen")
        }
    }
}
